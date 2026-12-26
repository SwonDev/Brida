"""runtimes-al-almacenamiento: migración por el Autopiloto de ComfyUI, MFLUX y mlx-audio de `~/AI/runtimes` a `<raíz>/runtimes`, con
cachés aisladas. Plan con huella, prueba en seco obligatoria, una sola confirmación del usuario y vuelta atrás.

Orden: primero se comprueba y después se conmuta.
1. Por motor: copia a `<destino>.incoming` sin seguir enlaces y con permisos y fechas (los `.pyc` siguen valiendo), contenido
   idéntico (sha256 de cada archivo) y árbol idéntico, renombrado a la ruta final y prueba de humo de `motor instalar` con ESE
   binario. Nada usa todavía esa copia: la ubicación activa sigue siendo la antigua.
2. Solo si los tres pasan, a la vez: el estado de ubicación (`motores.en_nvme`) pasa al almacenamiento y cada origen se
   renombra a `<id>.antes-nvme-<fecha>`. Si algo apuntara a la ruta vieja, fallaría a la vista en vez de seguir
   usándola sin que se note.
3. Comprobación del Autopiloto y una generación pequeña por motor en cuanto nadie use un modelo. Si una falla, la
   vuelta atrás es automática.

Mientras dura, el trabajo tiene los cerrojos de generación de los tres motores y el de la migración: no empieza ninguna
generación con ellos, `voz-servicio` no arranca y `motor instalar` y las medidas no prueban nada. Su propia prueba de humo ignora
solo esos cerrojos propios.

No se borra nada del usuario. Solo se quitan las copias propias de una ejecución que no llegó a conmutar, como hace `motor
instalar` con sus etapas. El origen conservado en el disco del Mac solo se borra con otra confirmación (no lo hace este módulo).
"""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import shutil
import stat
import subprocess
import time

from . import cantidades, motores, rutas, util
from .almacenamiento_config import aviso_sin_almacen, nombre_visible
from .tabla_procesos import salida_ps, visible

ID = "runtimes-a-nvme"
TAREA = "runtimes-al-almacenamiento"
CERROJO = "migracion-runtimes.lock"
VIGENCIA_S = 24 * 3600            # el plan y su ensayo valen un día: ejecutar lo revalida todo igualmente
ESPERA_TURNO_S = 3600
ESPERA_FUNCIONAL_S = 6 * 3600
ESPERA_HUMO_S = 1800              # la prueba de humo se aplaza si alguien usa un modelo: se reintenta hasta este plazo
MAX_TEXTO = 2 * 1024 ** 2
PAQUETE_COMPROBACION = {"comfyui": "torch"}   # sin rueda propia (se instala desde su código): la dependencia clave


class Aplazada(Exception):
    pass


class _Cancelado(Exception):
    pass


def motores_de() -> list[str]:
    """Los motores de la tarea runtimes-al-almacenamiento en el registro (`migracion.tarea`), instalados por `motor instalar` y
    no dedicados."""
    reg = motores.registro()
    return sorted(k for k, m in reg.items() if isinstance(m, dict) and (m.get("migracion") or {}).get("tarea") == TAREA
                  and m.get("gestion") == "registro" and not motores.es_dedicado(k))


def origen(ident: str) -> str:
    return os.path.join(rutas.RUNTIMES, ident)


def destino(ident: str) -> str:
    return os.path.join(rutas.RUNTIMES_DEDICADOS, ident)


def _mismo_destino(o: str, d: str) -> bool:
    """¿El origen y el destino son la misma carpeta? Con troncal de red, `RUNTIMES_DEDICADOS` es `~/AI/runtimes`, así
    que no hay nada que migrar. Solo compara texto: ni `realpath` ni `lstat`, que entrarían en un montaje que no
    responde."""
    return os.path.normpath(o) == os.path.normpath(d)


# ── Árbol, contenido y reubicación ────────────────────────────────────────────────────────────────────────────
def arbol(raiz: str) -> dict:
    """Huella de la estructura (ruta, tipo, permisos, tamaño y destino de cada enlace), sin seguir enlaces."""
    entradas, total, archivos, raros = [], 0, 0, []
    for dirpath, dirnames, filenames in os.walk(raiz, followlinks=False):
        dirnames.sort()
        for nombre in sorted(dirnames + filenames):
            ruta = os.path.join(dirpath, nombre)
            rel = os.path.relpath(ruta, raiz)
            st = os.lstat(ruta)
            if stat.S_ISLNK(st.st_mode):
                entradas.append([rel, "l", os.readlink(ruta)])
            elif stat.S_ISDIR(st.st_mode):
                entradas.append([rel, "d", stat.S_IMODE(st.st_mode)])
            elif stat.S_ISREG(st.st_mode):
                entradas.append([rel, "f", stat.S_IMODE(st.st_mode), st.st_size])
                total += st.st_size
                archivos += 1
            else:
                raros.append(rel)
                entradas.append([rel, "otro"])
    entradas.sort()
    huella = "sha256:" + hashlib.sha256(json.dumps(entradas, separators=(",", ":")).encode()).hexdigest()
    return {"huella": huella, "bytes": total, "archivos": archivos, "entradas": len(entradas), "raros": raros[:20]}


def contenido(raiz: str, cancelado=None) -> str:
    """sha256 del contenido de cada archivo regular, en orden: lo que prueba que la copia es idéntica."""
    h = hashlib.sha256()
    for dirpath, dirnames, filenames in os.walk(raiz, followlinks=False):
        dirnames.sort()
        for nombre in sorted(filenames):
            ruta = os.path.join(dirpath, nombre)
            if not stat.S_ISREG(os.lstat(ruta).st_mode):
                continue
            if cancelado and cancelado():
                raise _Cancelado()
            f_h = hashlib.sha256()
            with open(ruta, "rb") as f:
                for trozo in iter(lambda: f.read(1 << 20), b""):
                    f_h.update(trozo)
            h.update(os.path.relpath(ruta, raiz).encode() + b"\0" + f_h.digest())
    return "sha256:" + h.hexdigest()


def reubicable(raiz: str) -> dict:
    """¿Funciona el árbol en otra ruta? Bloquea un entorno sin `relocatable = true`, un enlace que apunte dentro del
    origen por ruta absoluta o que salga del árbol, y la ruta del origen escrita en lo que usa Python al arrancar
    (bin del entorno, `.pth`, `pyvenv.cfg`, `direct_url.json`). La ruta en los comentarios de un lock solo es aviso."""
    raiz_real = os.path.realpath(raiz)
    marcas = {raiz_real.encode(), os.path.abspath(raiz).encode()}
    bloqueos, avisos = [], []
    versiones = [d for d in sorted(os.listdir(raiz)) if os.path.isdir(os.path.join(raiz, d))
                 and not os.path.islink(os.path.join(raiz, d))]
    for v in versiones:
        cfg = os.path.join(raiz, v, ".venv", "pyvenv.cfg")
        if os.path.isfile(cfg):
            lineas = {l.split("=", 1)[0].strip(): l.split("=", 1)[1].strip()
                      for l in open(cfg, encoding="utf-8", errors="replace") if "=" in l}
            if lineas.get("relocatable", "").lower() != "true":
                bloqueos.append(f"{v}/.venv no es reubicable (pyvenv.cfg sin relocatable = true)")
    for dirpath, dirnames, filenames in os.walk(raiz, followlinks=False):
        for nombre in dirnames + filenames:
            ruta = os.path.join(dirpath, nombre)
            rel = os.path.relpath(ruta, raiz)
            if os.path.islink(ruta):
                t = os.readlink(ruta)
                if os.path.isabs(t):
                    if os.path.commonpath([os.path.realpath(t) if os.path.exists(t) else t, raiz_real]) == raiz_real \
                            or t.startswith(os.path.abspath(raiz) + os.sep):
                        bloqueos.append(f"enlace absoluto dentro del origen: {rel} → {t}")
                else:
                    final = os.path.normpath(os.path.join(os.path.dirname(ruta), t))
                    if os.path.commonpath([os.path.abspath(final), os.path.abspath(raiz)]) != os.path.abspath(raiz):
                        bloqueos.append(f"enlace relativo que sale del árbol: {rel} → {t}")
                continue
            arranque = ("/.venv/bin/" in "/" + rel and os.path.dirname(rel).endswith(".venv/bin")) \
                or nombre.endswith(".pth") or nombre in ("pyvenv.cfg", "direct_url.json")
            if not (arranque or nombre.endswith(".lock")) or not os.path.isfile(ruta):
                continue
            try:
                if os.path.getsize(ruta) > MAX_TEXTO:
                    continue
                datos = open(ruta, "rb").read()
            except OSError:
                continue
            if any(m in datos for m in marcas):
                (bloqueos if arranque else avisos).append(f"la ruta del origen aparece en {rel}")
    return {"reubicable": not bloqueos, "bloqueos": bloqueos[:20], "avisos": avisos[:20]}


def _actual(raiz: str) -> str | None:
    enlace = os.path.join(raiz, "actual")
    return os.readlink(enlace) if os.path.islink(enlace) else None


# ── En uso y cerrojos ─────────────────────────────────────────────────────────────────────────────────────────
def en_curso() -> bool:
    ruta = rutas.estado(CERROJO)
    if not os.path.exists(ruta):
        return False
    with util.cerrojo(ruta, no_bloqueante=True, plazo_s=0.05) as cerrojo:
        return not cerrojo.adquirido


@contextlib.contextmanager
def cerrojo_de_arranque(espera_s: float = 0.05):
    """Para quien arranca un motor de la migración fuera de una generación (voz-servicio): cede True si no hay
    migración y la impide mientras dura el arranque; False si hay una migración en curso."""
    ruta = rutas.estado(CERROJO)
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with util.cerrojo(ruta, no_bloqueante=True, plazo_s=espera_s) as cerrojo:
        yield cerrojo.adquirido


def procesos_con(raices: list[str]) -> list[str]:
    """Procesos cuya orden contiene la ruta de un origen (un motor en marcha desde ~/AI/runtimes).

    La salida de `ps` no es siempre UTF-8 (una orden con bytes de otra codificación la rompe): se decodifica con
    `errors="replace"` para que un proceso ajeno no tumbe la migración entera.
    """
    try:
        # Bytes no UTF-8 en la orden (tabla_procesos): se comparan con surrogateescape para que la ruta del origen
        # case byte a byte; lo que se devuelve pasa por `visible` antes de llegar a un mensaje.
        ps = salida_ps(["ps", "-axo", "pid=,command="], exacta=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return ["no se pueden listar los procesos"]
    propio = str(os.getpid())
    res = []
    for linea in ps.splitlines():
        pid = linea.strip().split(None, 1)[0] if linea.strip() else ""
        if pid != propio and any(r + os.sep in linea for r in raices):
            res.append(visible(linea.strip()[:160]))
    return res[:10]


def en_uso(idents: list[str], *, ignorar=frozenset()) -> list[str]:
    from . import generar, voz_servicio
    res = [f"generación con {m}" for m in idents if m not in ignorar and generar.motor_ocupado(m)]
    if "mlx-audio" in idents and "mlx-audio" not in ignorar and voz_servicio.estado().get("estado") == "activo":
        res.append("el servicio de voz (mlx-audio) está activo")
    res += [f"proceso en marcha: {p}" for p in procesos_con([os.path.realpath(origen(m)) for m in idents])]
    return res


@contextlib.contextmanager
def cerrojos(idents: list[str], espera_s: float = 0, dormir=time.sleep, cancelado=None):
    """Cerrojo de la migración y los de generación de cada motor, sin bloquear (con un plazo). Cede True si los tiene
    todos y False si no llegaron en el plazo."""
    from . import generar
    rutas_c = [rutas.estado(CERROJO)] + [generar._cerrojo_motor(m) for m in idents]
    cerrojos, limite = [], time.monotonic() + espera_s
    try:
        for ruta in rutas_c:
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            while True:
                cerrojo = util.cerrojo(ruta, no_bloqueante=True,
                                       plazo_s=min(0.05, max(0.0, limite - time.monotonic())))
                cerrojo.__enter__()
                if cerrojo.adquirido:
                    cerrojos.append(cerrojo)
                    break
                if time.monotonic() >= limite or (cancelado and cancelado()):
                    yield False
                    return
                dormir(5)
        yield True
    finally:
        for cerrojo in reversed(cerrojos):
            cerrojo.__exit__(None, None, None)


# ── Plan ──────────────────────────────────────────────────────────────────────────────────────────────────────
def _elementos() -> tuple[list[dict], list[dict], list[str]]:
    elementos, bloqueos, avisos = [], [], []
    from .autopiloto import _bloqueo
    from .almacenamiento_config import inaccesible

    anotadas = motores.ubicaciones()
    for ident in motores_de():
        o, d = origen(ident), destino(ident)
        clave = f"motor:{ident}"
        # Un motor cuya ubicación ya está anotada como `nvme` está migrado: no hay nada que planificar, y no se toca
        # su carpeta ni el destino (una migración real quedaba «pendiente para siempre»).
        if (anotadas.get(ident) or {}).get("ubicacion") == "nvme":
            avisos.append(f"{ident} ya está {nombre_visible('en')}")
            continue
        # Con troncal de red `RUNTIMES_DEDICADOS` es `~/AI/runtimes`: origen y destino son la misma carpeta y no hay
        # nada que migrar. Antes solo se consultaba la clase del motor, así que este caso caía en «faltante» o en «ya
        # existe».
        if _mismo_destino(o, d):
            avisos.append(f"{ident} ya está {nombre_visible('en')}")
            continue
        # La sonda va delante de `islink`/`isdir`: con un montaje colgado no se toca y se informa, no se bloquea
        # por «faltante» un motor que solo no responde.
        if inaccesible(o) or inaccesible(d):
            bloqueos.append(_bloqueo("faltante", clave,
                                     f"{ident}: su almacenamiento no responde; no se planifica su migración"))
            continue
        if os.path.islink(o) or not os.path.isdir(o):
            if motores.en_nvme(ident) and os.path.isdir(d):
                avisos.append(f"{ident} ya está {nombre_visible('en')}")
                continue
            bloqueos.append(_bloqueo("faltante", clave, f"{ident} no está instalado en {o}"))
            continue
        a = arbol(o)
        r = reubicable(o)
        actual = _actual(o)
        el = {"id": clave, "tipo": "motor", "version": actual, "reutilizado": False, "estimado": False,
              "bytes_descarga": 0, "bytes_instalados": a["bytes"],
              "origen": {"ruta": o, "huella_arbol": a["huella"], "archivos": a["archivos"], "entradas": a["entradas"],
                         "actual": actual, "versiones": sorted(x for x in os.listdir(o)
                                                               if os.path.isdir(os.path.join(o, x))
                                                               and not os.path.islink(os.path.join(o, x)))},
              "destino": d, "destino_libre": not os.path.lexists(d) and not os.path.lexists(d + ".incoming"),
              "reubicable": r["reubicable"], "avisos": r["avisos"]}
        elementos.append(el)
        if a["raros"]:
            bloqueos.append(_bloqueo("incompatible", clave, f"hay archivos especiales: {', '.join(a['raros'][:3])}"))
        if not r["reubicable"]:
            bloqueos.append(_bloqueo("incompatible", clave, "; ".join(r["bloqueos"][:3])))
        if not el["destino_libre"]:
            bloqueos.append(_bloqueo("incompatible", clave, f"ya existe {d} (o su etapa): no se sobrescribe"))
        if not actual:
            bloqueos.append(_bloqueo("roto", clave, f"{ident} no tiene enlace «actual»"))
    return elementos, bloqueos, avisos


def _pasos(elementos: list[dict]) -> list[dict]:
    pasos = []
    for e in elementos:
        pasos += [{"accion": "copiar", "via": "B25", "elemento": e["id"]},
                  {"accion": "verificar_copia", "via": "B25", "elemento": e["id"]},
                  {"accion": "probar_motor", "via": "B9", "elemento": e["id"]}]
    pasos += [{"accion": "conmutar", "via": "B25", "elemento": None},
              {"accion": "comprobar", "via": "B25", "elemento": None}]
    pasos += [{"accion": "probar_funcional", "via": "B20", "elemento": e["id"]} for e in elementos]
    for i, p in enumerate(pasos, 1):
        p["orden"] = i
    return pasos


def canonico(objetivo: dict) -> tuple[dict, list[dict], list[dict], list[str]]:
    elementos, bloqueos, avisos = _elementos()
    pasos = _pasos(elementos)
    from .autopiloto import VERSION_CONTRATO
    canon = {"version_contrato": VERSION_CONTRATO, "objetivo": objetivo, "accion": "migrar",
             "elementos": sorted([{k: v for k, v in e.items() if k != "avisos"} for e in elementos], key=lambda e: e["id"]),
             "bloqueos": sorted(bloqueos, key=lambda b: (b["codigo"], b["elemento"])), "pasos": pasos}
    return canon, elementos, bloqueos, avisos


def _precondiciones(elementos: list[dict], *, ignorar=frozenset()) -> list[dict]:
    from .autopiloto import RESERVA_FIJA
    montado = motores.nvme_montado()
    libres = shutil.disk_usage(rutas.NVME).free if montado else 0
    necesita = sum(int(e["bytes_instalados"]) for e in elementos) + RESERVA_FIJA
    uso = en_uso([e["id"][len("motor:"):] for e in elementos], ignorar=ignorar)
    return [{"codigo": "volumen", "cumple": montado, "detalle": f"{nombre_visible('inicio')} conectado" if montado else aviso_sin_almacen()},
            {"codigo": "espacio", "cumple": libres >= necesita,
             "detalle": f"hacen falta {cantidades.disco(necesita)} con la reserva; hay {cantidades.disco(libres)} libres"},
            {"codigo": "en_uso", "cumple": not uso, "detalle": "; ".join(uso) if uso else "ningún motor de la migración está en uso"},
            {"codigo": "sin_migracion_en_curso", "cumple": "migracion" in ignorar or not en_curso(),
             "detalle": "no hay otra migración en curso"}]


def plan(datos, objetivo: dict) -> dict:
    from . import autopiloto as ap
    import uuid
    if set(datos) - {"version_contrato", "objetivo", "accion"} or datos.get("accion", "migrar") != "migrar":
        return ap._salida_plan("error", objetivo=objetivo, accion="migrar",
                               error={"codigo": "entrada", "mensaje": "accion: migrar; campos: version_contrato, objetivo, accion"})
    if not motores.nvme_montado():
        return ap._salida_plan("bloqueado", objetivo=objetivo, accion="migrar",
                               bloqueos=[ap._bloqueo("volumen_no_montado", ID, aviso_sin_almacen())],
                               error={"codigo": "volumen_no_montado", "mensaje": aviso_sin_almacen()})
    canon, elementos, bloqueos, avisos = canonico(objetivo)
    pre = _precondiciones(elementos)
    for p in pre:
        if not p["cumple"] and p["codigo"] == "espacio":
            bloqueos.append(ap._bloqueo("sin_espacio", ID, p["detalle"]))
    if not elementos and not bloqueos:
        bloqueos.append(ap._bloqueo("incompatible", ID, "no queda ningún motor por migrar"))
    estado = "bloqueado" if bloqueos else "listo"
    h = ap.huella(canon)
    plan_id = uuid.uuid4().hex[:16]
    total = sum(int(e["bytes_instalados"]) for e in elementos)
    efectos = []
    for e in elementos:
        ident = e["id"][len("motor:"):]
        efectos.append(f"copia {ident} ({cantidades.disco(e['bytes_instalados'])}, {e['origen']['archivos']} archivos) de "
                       f"{e['origen']['ruta']} a {e['destino']}, lo verifica y lo prueba sin cambiar nada todavía")
    if elementos:
        efectos.append(f"con los tres probados, a la vez: la ubicación activa pasa {nombre_visible('a')} y cada origen se renombra a "
                       "<id>.antes-nvme-<fecha> (se conserva en el disco del Mac; borrarlo pide otra confirmación)")
        efectos.append("después, en cuanto nadie use un modelo, una generación pequeña por motor; si falla, vuelta atrás sola")
    sal = ap._salida_plan(estado, plan_id=plan_id, huella=h, objetivo=objetivo, accion="migrar", elementos=elementos,
                          pasos=canon["pasos"], efectos=efectos, precondiciones=pre, bloqueos=bloqueos,
                          bytes={"descarga": 0, "instalacion": total, "temporales_maximos": max(
                              [int(e["bytes_instalados"]) for e in elementos] or [0]),
                              "libres": shutil.disk_usage(rutas.NVME).free, "reserva": ap.RESERVA_FIJA, "estimados": False},
                          requiere_confirmacion=estado == "listo", reversible=True,
                          error={"codigo": bloqueos[0]["codigo"], "mensaje": bloqueos[0]["detalle"]} if bloqueos else None)
    sal.update(requiere_ensayo=True, ensayo={"estado": "pendiente", "huella": None, "fecha": None, "motores": {}},
               avisos=avisos, vigencia_s=VIGENCIA_S)
    util.guardar_json(ap._dir("planes", f"{plan_id}.json"),
                      {"plan": sal, "canonico": canon, "expira": time.time() + VIGENCIA_S, "ensayo": None}, 0o600)
    return sal


# ── Ensayo (prueba en seco) ───────────────────────────────────────────────────────────────────────────────────
def _carpeta_ensayo(plan_id: str) -> str:
    return os.path.join(rutas.NVME, "pruebas-gestor", f"ensayo-migracion-{plan_id}")


def _copiar(o: str, d: str, cancelado=None) -> None:
    def copiar(src, dst, *, follow_symlinks=True):
        if cancelado and cancelado():
            raise _Cancelado()
        return shutil.copy2(src, dst, follow_symlinks=follow_symlinks)
    shutil.copytree(o, d, symlinks=True, copy_function=copiar)


def comprobar_entorno(raiz_copia: str, ident: str) -> dict:
    """Desde la copia, sin importar torch ni MLX: el Python del entorno arranca, su prefijo y su site-packages son los
    de la copia (no los del origen) y el paquete clave se encuentra por sus metadatos."""
    m = motores.registro().get(ident) or {}
    paquete = PAQUETE_COMPROBACION.get(ident) or (m.get("origen") or {}).get("paquete") or ident
    python = os.path.join(raiz_copia, "actual", ".venv", "bin", "python")
    codigo = ("import sys, json, importlib.metadata as m\n"
              "print(json.dumps({'prefijo': sys.prefix, 'rutas': [p for p in sys.path if 'site-packages' in p],"
              " 'version': m.version(sys.argv[1])}))")
    base = os.path.join(raiz_copia, ".comprobacion")
    os.makedirs(base, exist_ok=True)
    try:
        r = subprocess.run([python, "-I", "-c", codigo, paquete], capture_output=True, text=True, timeout=120,
                           env={"PATH": "/usr/bin:/bin", "HOME": base, "TMPDIR": base, "LANG": "C.UTF-8"}, cwd=rutas.cwd_seguro())
    except (OSError, subprocess.TimeoutExpired) as e:
        return {"ok": False, "detalle": f"el Python del entorno no arrancó ({type(e).__name__})"}
    finally:
        shutil.rmtree(base, ignore_errors=True)
    if r.returncode != 0:
        return {"ok": False, "detalle": (r.stderr or r.stdout).strip()[-300:]}
    try:
        x = json.loads(r.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        return {"ok": False, "detalle": "salida ilegible"}
    copia = os.path.realpath(raiz_copia)
    dentro = lambda p: os.path.commonpath([os.path.realpath(p), copia]) == copia   # noqa: E731
    ok = dentro(x["prefijo"]) and bool(x["rutas"]) and all(dentro(p) for p in x["rutas"])
    return {"ok": ok, "paquete": paquete, "version": x.get("version"),
            "detalle": "prefijo y site-packages de la copia" if ok else f"el entorno usa rutas fuera de la copia: {x}"}


def ensayar_trabajo(jid: str, tm, cancelado) -> dict:
    from . import autopiloto as ap
    t = tm.leer(jid) or {}
    meta = dict(t.get("meta") or {})
    ruta_plan = ap._dir("planes", f"{meta['plan_id']}.json")
    reg = util.leer_json(ruta_plan, None) or {}
    canon, elementos, _, _ = canonico(meta["objetivo"])
    resultado = {"estado": "fallido", "huella": meta["huella"], "fecha": ap._ahora(), "motores": {}}
    base = _carpeta_ensayo(meta["plan_id"])

    def publicar(**c):
        meta.update(c)
        tm.actualizar(jid, meta=dict(meta), paso=c.get("paso", meta.get("paso")))
    try:
        if ap.huella(canon) != meta["huella"]:
            raise RuntimeError("los runtimes cambiaron desde el plan: hay que revisarlo")
        os.makedirs(base, exist_ok=True)
        for i, e in enumerate(elementos, 1):
            ident = e["id"][len("motor:"):]
            publicar(fase="ejecutando", paso=f"ensayo {i} de {len(elementos)}: copia y comprobación de {ident}",
                     progreso={"hechos": i - 1, "total": len(elementos), "unidad": "motores"})
            inicio = time.time()
            copia = os.path.join(base, ident)
            _copiar(e["origen"]["ruta"], copia, cancelado)
            igual_arbol = arbol(copia)["huella"] == e["origen"]["huella_arbol"]
            igual_contenido = contenido(e["origen"]["ruta"], cancelado) == contenido(copia, cancelado)
            entorno = comprobar_entorno(copia, ident)
            ok = igual_arbol and igual_contenido and entorno["ok"]
            resultado["motores"][ident] = {"estado": "ok" if ok else "fallido", "arbol_identico": igual_arbol,
                                           "contenido_identico": igual_contenido, "entorno": entorno,
                                           "bytes": e["bytes_instalados"], "archivos": e["origen"]["archivos"],
                                           "segundos": round(time.time() - inicio, 1)}
            shutil.rmtree(copia, ignore_errors=True)          # la copia es de la propia prueba
            if not ok:
                raise RuntimeError(f"el ensayo de {ident} falló: árbol {igual_arbol}, contenido {igual_contenido}, "
                                   f"entorno {entorno['detalle'][:160]}")
        resultado["estado"] = "ok"
        return resultado
    finally:
        shutil.rmtree(base, ignore_errors=True)
        reg["ensayo"] = resultado
        util.guardar_json(ruta_plan, reg, 0o600)


# ── Ejecución ─────────────────────────────────────────────────────────────────────────────────────────────────
def comprobar_ejecucion(reg: dict, h: str, *, ignorar=frozenset()) -> dict | None:
    """El error que impide ejecutar el plan ahora, o None."""
    from . import autopiloto as ap
    ensayo = reg.get("ensayo") or {}
    if ensayo.get("estado") != "ok" or ensayo.get("huella") != h:
        return {"codigo": "sin_ensayo", "mensaje": "falta un ensayo correcto de este mismo plan (autopiloto ensayar)"}
    canon, elementos, _, _ = canonico(reg["plan"]["objetivo"])
    if ap.huella(canon) != h:
        return {"codigo": "obsoleto", "mensaje": "los runtimes cambiaron desde el plan: hay que revisarlo"}
    fallan = [p for p in _precondiciones(elementos, ignorar=ignorar) if not p["cumple"]]
    if fallan:
        return {"codigo": {"espacio": "sin_espacio", "volumen": "volumen_no_montado"}.get(fallan[0]["codigo"], "en_uso"),
                "mensaje": fallan[0]["detalle"]}
    return None


def _guardar_ubicaciones(cambios: dict) -> None:
    actual = motores.ubicaciones()
    for k, v in cambios.items():
        if v is None:
            actual.pop(k, None)
        else:
            actual[k] = v
    util.guardar_json(rutas.estado(motores.UBICACIONES), actual, 0o600)


def conmutar(idents: list[str], jid: str) -> dict:
    """Los tres a la vez: ubicación al almacenamiento y cada origen renombrado. Si algo falla a medias, se deshace."""
    sello = time.strftime("%Y%m%d-%H%M%S")
    hechos = []
    try:
        for ident in idents:
            conservado = f"{origen(ident)}.antes-nvme-{sello}"
            os.rename(origen(ident), conservado)
            hechos.append((ident, conservado))
        _guardar_ubicaciones({i: {"ubicacion": "nvme", "desde": time.strftime("%F %T"), "job_id": jid,
                                  "origen_conservado": c} for i, c in hechos})
    except Exception:
        _guardar_ubicaciones({i: None for i, _ in hechos})
        for ident, conservado in reversed(hechos):
            with contextlib.suppress(OSError):
                os.rename(conservado, origen(ident))
        raise
    return {i: c for i, c in hechos}


def deshacer(idents: list[str]) -> dict:
    """Vuelta atrás: la ubicación vuelve a ~/AI/runtimes, el origen conservado recupera su nombre y la copia del
    almacenamiento se renombra a `<id>.revertido-<fecha>` (no se borra)."""
    sello = time.strftime("%Y%m%d-%H%M%S")
    ub = motores.ubicaciones()
    res = {}
    for ident in idents:
        conservado = (ub.get(ident) or {}).get("origen_conservado")
        if not conservado or not os.path.isdir(conservado) or os.path.lexists(origen(ident)):
            res[ident] = "sin origen conservado o con la ruta original ocupada: no se toca"
            continue
        _guardar_ubicaciones({ident: None})
        os.rename(conservado, origen(ident))
        if os.path.isdir(destino(ident)):
            os.rename(destino(ident), f"{destino(ident)}.revertido-{sello}")
        res[ident] = "revertido"
    return res


def _peticion_funcional(ident: str) -> dict | None:
    """Una generación pequeña con un modelo ya instalado del motor (lo más ligero que haya)."""
    from . import generar
    recs = generar.recursos()
    plantillas = generar.plantillas()
    if ident == "comfyui":
        for plantilla_id, familia, carpeta in (
            ("krea2-txt2img", "krea2", "diffusion_models"),
            ("sdxl-txt2img", "sdxl", "checkpoints"),
        ):
            plantilla = plantillas.get((plantilla_id, 1))
            if not plantilla:
                continue
            compatibles = [r for r in recs if r.get("motor") == "comfyui" and r.get("familia") == familia
                           and r.get("carpeta") == carpeta
                           and plantilla_id + "@v1" in (r.get("plantillas") or [])
                           and isinstance(r.get("sha256"), str) and len(r["sha256"]) == 64
                           and all(c in "0123456789abcdefABCDEF" for c in r["sha256"])]
            if not compatibles or not _componentes_completos(plantilla, recs):
                continue
            r = sorted(compatibles, key=lambda x: x["id"])[0]
            return {"version_contrato": 1, "tipo": "imagen", "modo": "txt2img", "motor_id": "comfyui",
                    "plantilla": {"id": plantilla_id, "version": 1},
                    "modelo": {"id": r["id"], "sha256": r["sha256"]},
                    "prompt": "a small red cube on a wooden table, studio light", "negativo": "",
                    "parametros": {"ancho": 512, "alto": 512, "pasos": 4, "cfg": 2.0, "seed": 7}}
    if ident == "mflux":
        r = next((x for x in recs if x["motor"] == "mflux" and x.get("familia") == "flux2"), None)
        return r and {"version_contrato": 1, "tipo": "imagen", "modo": "txt2img", "motor_id": "mflux",
                      "plantilla": {"id": "mflux-flux2", "version": 1},
                      "modelo": {"id": r["id"], "revision": r.get("revision")},
                      "prompt": "a small red cube on a wooden table, studio light", "negativo": "",
                      "parametros": {"ancho": 512, "alto": 512, "pasos": 4, "seed": 7}}
    if ident == "mlx-audio":
        r = next((x for x in recs if x["motor"] == "mlx-audio" and x.get("familia") == "qwen3_tts_custom"
                  and "qwen3tts-tts@v1" in (x.get("plantillas") or [])), None)
        return r and {"version_contrato": 1, "tipo": "audio_voz", "modo": "tts", "motor_id": "mlx-audio",
                      "plantilla": {"id": "qwen3tts-tts", "version": 1},
                      "modelo": {"id": r["id"], "revision": r.get("revision")},
                      "prompt": f"Prueba del gestor tras mover el motor {nombre_visible('a')}.", "negativo": ""}
    return None


def _componentes_completos(plantilla: dict, inventario: list[dict]) -> bool:
    """Solo confirma piezas que el inventario instalado resuelve; las equivalencias usan la caché existente."""
    reglas = plantilla.get("componentes") or {}
    if not reglas:
        return True
    from . import componentes as comp
    return all(comp.candidatos(regla, inventario, detectar_fn=comp.deteccion_en_cache) for regla in reglas.values())


def probar_funcional(ident: str, cancelado, *, generar_mod=None, esperar_s: float = 1800) -> dict:
    from . import generar
    g = generar_mod or generar
    datos = _peticion_funcional(ident)
    if not datos:
        return {"estado": "sin_modelo", "detalle": f"no hay un modelo pequeño instalado para {ident}"}
    sal = g.iniciar(datos)
    if not sal.get("job_id"):
        return {"estado": "fallido", "detalle": str((sal.get("error") or {}).get("mensaje"))[:200]}
    inicio = time.time()
    while time.time() - inicio < esperar_s:
        if cancelado():
            raise _Cancelado()
        e = g.estado(sal["job_id"]) or {}
        if e.get("estado") in ("completado", "fallido", "cancelado"):
            if e.get("estado") == "completado" and e.get("aplazado"):
                return {"estado": "aplazado", "job_id": sal["job_id"], "detalle": str(e.get("aplazado"))[:200]}
            return {"estado": "ok" if e.get("estado") == "completado" else "fallido", "job_id": sal["job_id"],
                    "detalle": str((e.get("error") or {}).get("mensaje") or "")[:200],
                    "salidas": [s.get("ruta") for s in e.get("salidas") or []][:3]}
        time.sleep(5)
    return {"estado": "fallido", "job_id": sal["job_id"], "detalle": "superó el plazo"}


def migrar_trabajo(jid: str, tm, cancelado, *, probar=None, generar_mod=None, ocioso=None, diagnosticar=None,
                   dormir=time.sleep, espera_turno_s: float = ESPERA_TURNO_S,
                   espera_funcional_s: float = ESPERA_FUNCIONAL_S, espera_humo_s: float = ESPERA_HUMO_S) -> dict:
    """Cuerpo del trabajo: devuelve {estado: completado|fallido|cancelado, aplazado?, error?, meta}."""
    from . import autopiloto as ap, humo_motores
    t = tm.leer(jid) or {}
    meta = dict(t.get("meta") or {})
    reg = util.leer_json(ap._dir("planes", f"{meta['plan_id']}.json"), None) or {}
    canon, elementos, _, _ = canonico(meta["objetivo"])
    idents = [e["id"][len("motor:"):] for e in elementos]
    propios = frozenset(idents) | {"migracion"}
    copias = []

    def publicar(**c):
        meta.update(c)
        tm.actualizar(jid, meta=dict(meta), paso=c.get("paso", meta.get("paso")))

    def quitar_copias():
        for c in copias:
            shutil.rmtree(c, ignore_errors=True)        # copias propias de una ejecución que no conmutó

    conmutado = False
    try:
        publicar(fase="esperando", paso="esperando a que ninguno de los tres motores esté en uso")
        with cerrojos(idents, espera_s=espera_turno_s, dormir=dormir, cancelado=cancelado) as tengo:
            if not tengo:
                raise Aplazada("un motor de la migración siguió en uso durante el plazo; no se cambió nada")
            error = comprobar_ejecucion(reg, meta["huella"], ignorar=propios)
            if error:
                if error["codigo"] == "en_uso":
                    raise Aplazada(error["mensaje"])
                raise RuntimeError(error["mensaje"])
            pruebas = {}
            for i, e in enumerate(elementos, 1):
                ident = e["id"][len("motor:"):]
                if cancelado():
                    raise _Cancelado()
                publicar(fase="ejecutando", paso=f"motor {i} de {len(elementos)}: copia de {ident} {nombre_visible('a')}",
                         progreso={"hechos": i - 1, "total": len(elementos) + 2, "unidad": "pasos"})
                etapa = destino(ident) + ".incoming"
                os.makedirs(os.path.dirname(etapa), exist_ok=True)
                copias.append(etapa)
                _copiar(origen(ident), etapa, cancelado)
                if arbol(etapa)["huella"] != e["origen"]["huella_arbol"] or \
                        contenido(origen(ident), cancelado) != contenido(etapa, cancelado):
                    raise RuntimeError(f"la copia de {ident} no es idéntica al origen")
                os.rename(etapa, destino(ident))
                copias[-1] = destino(ident)
                binario = os.path.join(destino(ident), "actual", (motores.registro().get(ident) or {}).get("binario") or "")
                publicar(paso=f"motor {i} de {len(elementos)}: prueba de {ident} desde {nombre_visible('frase')}")
                limite_humo = time.monotonic() + espera_humo_s
                while True:
                    with humo_motores.cerrojos_propios(propios):
                        estado, detalle = (probar or humo_motores.probar)(ident, binario)
                    if estado != "aplazada" or time.monotonic() >= limite_humo or cancelado():
                        break
                    publicar(paso=f"motor {i} de {len(elementos)}: esperando a que nadie use un modelo para probar "
                                  f"{ident} ({str(detalle)[:80]})")
                    dormir(60)
                pruebas[ident] = {"estado": estado, "detalle": str(detalle)[:300]}
                if estado == "aplazada":
                    raise Aplazada(f"la prueba de {ident} se aplazó: {detalle}")
                if estado != "ok":
                    raise RuntimeError(f"la prueba de {ident} desde {nombre_visible('frase')} falló: {str(detalle)[:200]}")
            meta["pruebas_motor"] = pruebas
            publicar(paso="los tres probados: cambio de ubicación")
            meta["origenes_conservados"] = conmutar(idents, jid)
            conmutado = True
            copias.clear()
        d = {i: (diagnosticar or ap.diagnosticar)({"version_contrato": ap.VERSION_CONTRATO,
                                                   "objetivo": {"tipo": "motor", "id": i}})["estado"] for i in idents}
        meta["comprobacion"] = d
        malos = [i for i, x in d.items() if x != "correcto"]
        if malos:
            raise RuntimeError(f"tras el cambio, el diagnóstico de {', '.join(malos)} no es correcto")
        funcional, inicio = {}, time.time()
        for ident in idents:
            while True:
                if cancelado():
                    raise _Cancelado()
                if (ocioso or _ocioso)():
                    publicar(paso=f"generación de prueba con {ident}")
                    r = probar_funcional(ident, cancelado, generar_mod=generar_mod)
                    if r["estado"] != "aplazado":
                        break
                if time.time() - inicio > espera_funcional_s:
                    r = {"estado": "pendiente", "detalle": "nadie dejó libre un modelo en el plazo; el motor ya pasó su prueba"}
                    break
                publicar(paso=f"esperando a que nadie use un modelo para probar {ident}")
                dormir(60)
            funcional[ident] = r
            meta["funcional"] = dict(funcional)
            if r["estado"] == "fallido":
                with cerrojos(idents, espera_s=espera_turno_s, dormir=dormir) as tengo:
                    meta["vuelta_atras"] = deshacer(idents) if tengo else "no se pudo tomar el turno para deshacer"
                raise RuntimeError(f"la generación de prueba con {ident} falló tras el cambio ({r['detalle'][:160]}); "
                                   f"se volvió atrás")
        publicar(fase="completado", paso="completado")
        return {"estado": "completado", "meta": meta}
    except Aplazada as e:
        quitar_copias()
        return {"estado": "completado", "aplazado": {"motivo": str(e)[:300]}, "meta": meta}
    except _Cancelado:
        if not conmutado:
            quitar_copias()
        meta["cancelado_tras_conmutar"] = conmutado
        return {"estado": "cancelado", "meta": meta}
    except Exception as e:   # noqa: BLE001
        if not conmutado:
            quitar_copias()
        return {"estado": "fallido", "error": {"codigo": "ejecucion", "mensaje": str(e)[:400]
                                                if isinstance(e, (RuntimeError, OSError)) else type(e).__name__},
                "meta": meta}


def _ocioso() -> bool:
    from . import generar
    import motores_prueba
    libre, _ = motores_prueba.nadie_trabajando()
    return libre and not generar.en_uso()


# ── Vuelta atrás a petición del usuario ──────────────────────────────────────────────────────────────────────
def revertir(datos) -> dict:
    from . import autopiloto as ap, trabajos
    base = {"version_contrato": ap.VERSION_CONTRATO, "estado": "error", "motores": {}, "error": None}
    if not isinstance(datos, dict) or set(datos) - {"version_contrato", "job_id", "confirmacion"} \
            or datos.get("version_contrato") != ap.VERSION_CONTRATO:
        return {**base, "error": {"codigo": "entrada", "mensaje": "campos: version_contrato, job_id, confirmacion"}}
    t = trabajos.leer(str(datos.get("job_id") or "")) or {}
    meta = t.get("meta") or {}
    conf = datos.get("confirmacion") or {}
    if t.get("tipo") != ap.TIPO or meta.get("modo") != "migrar" or not meta.get("origenes_conservados"):
        return {**base, "error": {"codigo": "trabajo", "mensaje": "no es una migración que llegara a cambiar la ubicación"}}
    if conf.get("confirmado") is not True or conf.get("huella") != meta.get("huella"):
        return {**base, "error": {"codigo": "confirmacion", "mensaje": "hace falta la confirmación con la huella del plan"}}
    from . import firmas
    if error := firmas.verificar(conf, accion="autopiloto.revertir", huella=meta.get("huella")):
        return {**base, "error": error}
    idents = sorted(meta["origenes_conservados"])
    uso = en_uso(idents)
    if uso:
        return {**base, "estado": "aplazado", "error": {"codigo": "en_uso", "mensaje": "; ".join(uso)[:300]}}
    with cerrojos(idents) as tengo:
        if not tengo:
            return {**base, "estado": "aplazado", "error": {"codigo": "en_uso", "mensaje": "un motor está en uso"}}
        res = deshacer(idents)
    ap._registrar({"plan_id": meta.get("plan_id"), "huella": meta.get("huella"), "objetivo": meta.get("objetivo"),
                   "actor": "usuario", "resultado": "revertido", "motores": res, "fin": time.time()})
    return {**base, "estado": "revertido" if all(v == "revertido" for v in res.values()) else "parcial", "motores": res}


def estado_ubicaciones() -> dict:
    """`nvme` si el motor ya está en su destino real (o el estado de la migración dice que sí), `mac` si no.

    No basta con comparar el TEXTO de origen y destino, porque una migración REAL (con `RUNTIMES` y
    `RUNTIMES_DEDICADOS` distintos) salía siempre «mac» y `_diag_migracion` la daba por pendiente para siempre.
    Ahora:

    - `nvme` si el estado de ubicación del motor (`motores.ubicaciones`) ya dice `nvme`: la migración se completó y
      lo anotó, y esa anotación es el interruptor de la vuelta atrás;
    - `nvme` si origen y destino son la misma carpeta por texto (con troncal de red no hay nada que migrar);
    - `mac` en los demás casos.

    No se toca ningún volumen: `ubicaciones()` lee un JSON de estado y la comparación es de texto.
    """
    anotadas = motores.ubicaciones()
    salida = {}
    for ident in motores_de() + sorted(anotadas):
        if (anotadas.get(ident) or {}).get("ubicacion") == "nvme":
            salida[ident] = "nvme"
        else:
            salida[ident] = "nvme" if _mismo_destino(origen(ident), destino(ident)) else "mac"
    return salida
