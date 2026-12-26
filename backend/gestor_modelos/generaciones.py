"""Galería de las generaciones guardadas, con borrado a la papelera y restauración.

- `generaciones listar --json-stdin`: lista las generaciones guardadas por tipo (imagen, vídeo, voz, música, 3D),
  con paginación por cursor, filtros (tipo, modo, motor, modelo, LoRA, fechas, benchmark) y, de cada una, su receta
  sin textos, sus métricas, la procedencia del modelo y de las LoRA, sus salidas y su miniatura. Con
  `ambito: "papelera"`, lista las generaciones borradas que siguen en la papelera.
- `generaciones borrar --json-stdin`: sin `confirmacion`, prepara y devuelve la huella. Con `confirmacion` (y la
  firma de Brida según `firmas`), mueve cada carpeta a la papelera del almacenamiento. Nunca borra de forma definitiva: si
  el volumen no tiene papelera, no borra.
- `generaciones restaurar --json-stdin`: devuelve desde la papelera a su carpeta de siempre lo que borró
  `generaciones borrar`, con el mismo patrón de preparar y confirmar. Su respuesta tiene la forma de
  `limpieza restaurar`.

El disco manda: una generación guardada es `GENERACIONES/<tipo>/<AAAA-MM-DD>/<job_id>/receta.json`, sin enlaces
simbólicos en ningún nivel y con el realpath dentro de GENERACIONES. Las efímeras (`.efimeras`), las entradas y las
carpetas ocultas de los motores nunca son de la galería. El registro de trabajos (que se poda) solo dice si un trabajo
sigue vivo.

Los textos de la receta (prompt, negativo, letra, instrucciones y texto de referencia) nunca salen en la lista. Solo
salen con `textos: true` y un único `job_id`: es lo que pide la ficha de una generación para repetirla.
"""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import re
import time

from . import cantidades, rutas, util
from gestor_modelos.almacenamiento_config import aviso_sin_almacen, nombre_visible, sin_elegir

VERSION_CONTRATO = 1
AMBITOS = ("galeria", "papelera")
ORDENES = ("reciente", "antigua")
LIMITE_DEFECTO, LIMITE_MAX = 50, 200
MAX_IDS = 200
MAX_RECETA_BYTES = 1024 * 1024
MAX_FACETAS = 200
FUENTE_BORRADO = "generaciones_borradas"
FUENTE_RESTAURADO = "generaciones_restauradas"
RE_FECHA = re.compile(r"\d{4}-\d{2}-\d{2}\Z")
RE_JOB = re.compile(r"[0-9a-f]{6,32}\Z")
RE_OP = re.compile(r"[0-9a-f]{16}\Z")
RE_CURSOR = re.compile(r"(\d{1,19}):([0-9a-f]{6,32})\Z")   # microsegundos enteros: exactos
# Lo que la receta congelada gana al terminar: sale aparte en cada elemento, no dentro de `receta`.
DE_EJECUCION = ("salidas", "metricas", "duracion_s", "terminada", "motor_version", "guion_partida")
IMAGENES = (".png", ".jpg", ".jpeg", ".webp")
CAMPOS_LISTAR = {"version_contrato", "ambito", "tipo", "modo", "motor", "modelo", "lora", "desde", "hasta",
                 "benchmark", "job_id", "textos", "incluir_sin_salida", "orden", "cursor", "limite"}


def tipos() -> tuple[str, ...]:
    from . import generar
    return (*generar.TIPOS_ETAPA, "otros")   # «otros»: el respaldo de `generar guardar` sin tipo


def _papelera() -> str | None:
    """La papelera del almacenamiento de este usuario, creándola si hace falta (solo al borrar)."""
    from . import limpieza
    return limpieza._papelera(rutas.GENERACIONES)


def _raiz_papelera() -> str:
    """Dónde está (o estaría) esa papelera, sin crear nada."""
    from . import limpieza
    return limpieza.ruta_papelera(rutas.GENERACIONES)


def _registro() -> str:
    from . import operaciones
    return operaciones._ruta()


def _cerrojo():
    return util.cerrojo(rutas.estado("generaciones.lock"))


# ── Lectura del disco ─────────────────────────────────────────────────────────────────────────────────────────
def _dentro(ruta: str, raiz: str) -> bool:
    real, base = os.path.realpath(ruta), os.path.realpath(raiz)
    return real.startswith(base + os.sep)


def _leer_receta(carpeta: str) -> dict | None:
    ruta = os.path.join(carpeta, "receta.json")
    try:
        st = os.lstat(ruta)
    except OSError:
        return None
    if not os.path.isfile(ruta) or os.path.islink(ruta) or st.st_size > MAX_RECETA_BYTES:
        return None
    d = util.leer_json(ruta, None)
    return d if isinstance(d, dict) else None


def carpetas() -> list[dict]:
    """Las carpetas de generación guardadas: `{job_id, tipo, fecha, carpeta}`, sin efímeras ni ocultas."""
    raiz = rutas.GENERACIONES
    sal = []
    if not os.path.isdir(raiz) or os.path.islink(raiz):
        return sal
    for tipo in tipos():
        base = os.path.join(raiz, tipo)
        if not os.path.isdir(base) or os.path.islink(base):
            continue
        for fecha in sorted(os.listdir(base)):
            dia = os.path.join(base, fecha)
            if not RE_FECHA.match(fecha) or os.path.islink(dia) or not os.path.isdir(dia):
                continue
            for jid in os.listdir(dia):
                carpeta = os.path.join(dia, jid)
                if RE_JOB.match(jid) and not os.path.islink(carpeta) and os.path.isdir(carpeta) \
                        and _dentro(carpeta, raiz):
                    sal.append({"job_id": jid, "tipo": tipo, "fecha": fecha, "carpeta": carpeta})
    return sal


def ultima_con_motor(motor: str, maximo: int = 500) -> int | None:
    """Cuándo se generó algo por última vez con ese motor, mirando las `maximo` generaciones más recientes."""
    for c in sorted(carpetas(), key=lambda c: c["fecha"], reverse=True)[:maximo]:
        receta = _leer_receta(c["carpeta"]) or {}
        if receta.get("motor_id") == motor:
            ts = _ts(receta.get("terminada")) or _ts(f"{c['fecha']} 00:00:00")
            return int(ts) if ts else None
    return None


def _ts(texto) -> float | None:
    try:
        return time.mktime(time.strptime(str(texto), "%Y-%m-%d %H:%M:%S"))
    except (ValueError, OverflowError):
        return None


def _registro_trabajos(tm) -> dict:
    from . import generar
    return {t.get("id"): t for t in tm.listar() if t.get("tipo") == generar.TIPO}


def _estado(jid: str, receta: dict, registro: dict, tm) -> tuple[str, dict | None]:
    """(estado, aplazado). Con registro, el de `generar estado`; sin él, por lo que dejó la receta."""
    from . import generar
    t = registro.get(jid)
    if t:
        if t.get("estado") in generar.ESTADOS_TERMINALES:
            return t["estado"], (t.get("meta") or {}).get("aplazado")
        e = generar.estado(jid, trabajos_mod=tm) or {}
        return e.get("estado") or "fallido", e.get("aplazado")
    return ("completado" if receta.get("terminada") else "sin_registro"), None


def _origen_de(ruta) -> str | None:
    """El job_id de la generación de la que sale una entrada, si es una salida guardada."""
    if not isinstance(ruta, str):
        return None
    rel = os.path.relpath(ruta, rutas.GENERACIONES) if ruta.startswith(rutas.GENERACIONES + os.sep) else None
    partes = rel.split(os.sep) if rel else []
    if len(partes) >= 4 and partes[0] in tipos() and RE_FECHA.match(partes[1]) and RE_JOB.match(partes[2]):
        return partes[2]
    return None


def _origen_entrada(entrada: dict) -> str | None:
    """Prefiere el origen declarado por una continuación; conserva la derivación de rutas antiguas."""
    origen = entrada.get("origen_job_id")
    if isinstance(origen, str) and RE_JOB.fullmatch(origen):
        return origen
    return _origen_de(entrada.get("ruta"))


def _procedencia(motor: str | None, recurso, cache: dict) -> dict | None:
    from . import generar
    if not isinstance(recurso, dict) or not isinstance(recurso.get("id"), str):
        return None
    clave = (motor, recurso["id"])
    if clave not in cache:
        try:
            cache[clave] = generar.procedencia({"motor": motor, "id": recurso["id"]})
        except Exception:   # noqa: BLE001 — una ficha rara no tumba la galería
            cache[clave] = None
    return cache[clave]


def _salidas(receta: dict, carpeta_original: str, carpeta_actual: str) -> list[dict]:
    sal = []
    for s in receta.get("salidas") or []:
        if not isinstance(s, dict) or not isinstance(s.get("ruta"), str):
            continue
        ruta = s["ruta"]
        if ruta.startswith(carpeta_original + os.sep):
            ruta = carpeta_actual + ruta[len(carpeta_original):]
        elif not ruta.startswith(carpeta_actual + os.sep):
            # Una receta guardada antes de que `generar guardar` reescribiera sus rutas apunta aún a `.efimeras`:
            # la salida es la del mismo nombre dentro de su carpeta (nunca fuera de ella).
            ruta = os.path.join(carpeta_actual, os.path.basename(ruta))
        existe = os.path.isfile(ruta) and not os.path.islink(ruta) and _dentro(ruta, carpeta_actual)
        sal.append({"ruta": ruta, "mime": s.get("mime"), "bytes": s.get("bytes"), "sha256": s.get("sha256"),
                    "existe": existe})
    return sal


def _miniatura(tipo: str, carpeta: str, salidas: list[dict]) -> dict | None:
    """Imagen para la rejilla: la última imagen de salida; en vídeo, su primer fotograma; en 3D, la imagen preparada."""
    candidatas = []
    if tipo == "video":
        candidatas.append((os.path.join(carpeta, "previas", "primer-fotograma.jpg"), "image/jpeg"))
    imagenes = [s for s in salidas if s["existe"] and str(s["ruta"]).lower().endswith(IMAGENES)]
    if imagenes:
        candidatas.append((imagenes[-1]["ruta"], imagenes[-1].get("mime") or "image/png"))
    if tipo == "3d":
        candidatas.append((os.path.join(carpeta, "entrada-preparada.png"), "image/png"))
    for ruta, mime in candidatas:
        if os.path.isfile(ruta) and not os.path.islink(ruta) and _dentro(ruta, carpeta):
            return {"ruta": ruta, "mime": mime, "bytes": os.path.getsize(ruta)}
    return None


def _bytes_carpeta(carpeta: str) -> int:
    total = 0
    for raiz, dirs, nombres in os.walk(carpeta):
        dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(raiz, d))]
        for n in nombres:
            with contextlib.suppress(OSError):
                total += os.lstat(os.path.join(raiz, n)).st_size
    return total


def _elemento(c: dict, receta: dict, registro: dict, tm, cache: dict, *, carpeta_original: str | None = None,
              papelera: dict | None = None, textos: bool = False) -> dict:
    from . import generar
    jid, carpeta = c["job_id"], c["carpeta"]
    original = carpeta_original or carpeta
    salidas = _salidas(receta, original, carpeta)
    estado, aplazado = _estado(jid, receta, registro, tm)
    t = registro.get(jid) or {}
    motor = receta.get("motor_id") if isinstance(receta.get("motor_id"), str) else None
    publica = {k: v for k, v in receta.items() if k not in generar.TEXTOS and k not in DE_EJECUCION}
    publica["entradas"] = [{**e, "origen_job_id": _origen_entrada(e)} for e in receta.get("entradas") or []
                           if isinstance(e, dict)]
    modelo = receta.get("modelo") if isinstance(receta.get("modelo"), dict) else None
    loras = [x for x in receta.get("loras") or [] if isinstance(x, dict)]
    comps = receta.get("componentes") if isinstance(receta.get("componentes"), dict) else {}
    creada = t.get("creado") or _ts(receta.get("terminada")) or os.stat(carpeta).st_mtime
    hay = [k for k in generar.TEXTOS if isinstance(receta.get(k), str) and receta[k]]
    return {
        "job_id": jid, "tipo": c["tipo"], "modo": receta.get("modo"), "motor_id": motor,
        "motor_version": receta.get("motor_version"), "estado": estado, "aplazado": aplazado,
        "fecha": c["fecha"], "creada": time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(float(creada))),
        "terminada": receta.get("terminada"), "carpeta": carpeta, "bytes": _bytes_carpeta(carpeta),
        "salidas": salidas, "miniatura": _miniatura(c["tipo"], carpeta, salidas),
        "modelo": ({"id": modelo.get("id"), "sha256": modelo.get("sha256"), "familia": modelo.get("familia"),
                    "base": modelo.get("base"), "revision": modelo.get("revision"), "bytes": modelo.get("bytes")}
                   if modelo else None),
        "loras": [{"id": x.get("id"), "nombre": x.get("nombre"), "sha256": x.get("sha256"),
                   "peso_modelo": x.get("peso_modelo"), "peso_clip": x.get("peso_clip")} for x in loras],
        "procedencia": {"modelo": _procedencia(motor, modelo, cache),
                        "loras": [_procedencia(motor, x, cache) for x in loras],
                        "componentes": {k: _procedencia(motor, v, cache) for k, v in sorted(comps.items())}},
        "receta": publica, "metricas": receta.get("metricas"), "duracion_s": receta.get("duracion_s"),
        "benchmark": bool((t.get("meta") or {}).get("benchmark_multimedia")),
        "textos_disponibles": hay,
        "textos": {k: receta[k] for k in hay} if textos else None,
        "papelera": papelera,
        "_orden": int(round(float(creada) * 1_000_000)),
    }


# ── listar ────────────────────────────────────────────────────────────────────────────────────────────────────
def _salida_listar(**c) -> dict:
    sal = {"version_contrato": VERSION_CONTRATO, "ambito": "galeria", "elementos": [], "total": 0,
           "siguiente_cursor": None, "facetas": {"tipos": {}, "motores": {}, "modelos": [], "loras": [],
                                                 "fechas": {"desde": None, "hasta": None}},
           "papelera_disponible": None, "red": {"usa": False}, "lee_llavero": False, "error": None}
    sal.update(c)
    return sal


def _error_listar(mensaje: str, codigo: str = "entrada") -> dict:
    return _salida_listar(error={"codigo": codigo, "mensaje": mensaje})


def _como_lista(v) -> list[str] | None:
    if v is None:
        return None
    v = [v] if isinstance(v, str) else v
    if not isinstance(v, list) or not v or len(v) > 50 or not all(isinstance(x, str) and 0 < len(x) <= 500 for x in v):
        raise ValueError
    return v


def _filtros(datos: dict) -> dict:
    f = {}
    for k in ("tipo", "modo", "motor", "modelo", "lora"):
        f[k] = _como_lista(datos.get(k))
    if f["tipo"] and set(f["tipo"]) - set(tipos()):
        raise ValueError
    for k in ("desde", "hasta"):
        v = datos.get(k)
        if v is not None and not (isinstance(v, str) and RE_FECHA.match(v)):
            raise ValueError
        f[k] = v
    for k in ("benchmark",):
        v = datos.get(k)
        if v is not None and not isinstance(v, bool):
            raise ValueError
        f[k] = v
    return f


def _claves(r: dict) -> set:
    """Por qué se puede filtrar un modelo o una LoRA: su id, su nombre de archivo, su sha256 o su nombre."""
    ident = r.get("id") if isinstance(r.get("id"), str) else None
    return {v for v in (ident, os.path.basename(ident) if ident else None, r.get("sha256"), r.get("nombre"))
            if isinstance(v, str) and v}


def _pasa(e: dict, f: dict) -> bool:
    if f["tipo"] and e["tipo"] not in f["tipo"]:
        return False
    if f["modo"] and e["modo"] not in f["modo"]:
        return False
    if f["motor"] and e["motor_id"] not in f["motor"]:
        return False
    if f["modelo"] and not (e["modelo"] and (_claves(e["modelo"]) & set(f["modelo"]))):
        return False
    if f["lora"] and not any(_claves(x) & set(f["lora"]) for x in e["loras"]):
        return False
    if f["desde"] and (e["fecha"] or "") < f["desde"]:
        return False
    if f["hasta"] and (e["fecha"] or "9999") > f["hasta"]:
        return False
    if f["benchmark"] is not None and e["benchmark"] != f["benchmark"]:
        return False
    return True


def _facetas(lista: list[dict]) -> dict:
    tipos_, motores, modelos, loras = {}, {}, {}, {}
    for e in lista:
        tipos_[e["tipo"]] = tipos_.get(e["tipo"], 0) + 1
        if e["motor_id"]:
            motores[e["motor_id"]] = motores.get(e["motor_id"], 0) + 1
        if e["modelo"] and e["modelo"]["id"]:
            m = modelos.setdefault(e["modelo"]["id"], {"id": e["modelo"]["id"], "familia": e["modelo"]["familia"],
                                                       "n": 0})
            m["n"] += 1
        for x in e["loras"]:
            if x["id"]:
                lo = loras.setdefault(x["id"], {"id": x["id"], "nombre": x["nombre"], "n": 0})
                lo["n"] += 1
    fechas = sorted(e["fecha"] for e in lista if e["fecha"])
    orden = lambda d: sorted(d.values(), key=lambda v: (-v["n"], v["id"]))[:MAX_FACETAS]   # noqa: E731
    return {"tipos": tipos_, "motores": motores, "modelos": orden(modelos), "loras": orden(loras),
            "fechas": {"desde": fechas[0] if fechas else None, "hasta": fechas[-1] if fechas else None}}


def _borrados() -> list[dict]:
    """Lo que `generaciones borrar` movió a la papelera y aún no se ha restaurado, de lo más reciente a lo más antiguo."""
    from . import operaciones
    filas = operaciones._jsonl(_registro(), maximo=10 ** 9)
    restaurados = {(d.get("operacion_id"), j) for d in filas if d.get("fuente") == FUENTE_RESTAURADO
                   for j in d.get("restaurados") or []}
    sal, vistos = [], set()
    for d in reversed(filas):
        if d.get("fuente") != FUENTE_BORRADO:
            continue
        for b in d.get("borrados") or []:
            jid = b.get("job_id")
            if (d.get("operacion_id"), jid) in restaurados or jid in vistos:
                continue
            vistos.add(jid)
            sal.append({**b, "operacion_id": d.get("operacion_id"), "borrada": d.get("fecha")})
    return sal


def _en_papelera(b: dict) -> tuple[bool, str | None]:
    """(restaurable, motivo) de una generación borrada."""
    p = b.get("papelera")
    if not isinstance(p, str) or not os.path.isdir(p) or os.path.islink(p):
        return False, "ya no está en la papelera (¿se vació?)"
    if not _dentro(p, _raiz_papelera()):   # el registro solo puede devolver lo que está en la papelera
        return False, f"no está en la papelera {nombre_visible('de')}"
    if os.path.lexists(b.get("ruta") or ""):
        return False, "su carpeta original está ocupada"
    return True, None


def listar(datos, *, trabajos_mod=None) -> dict:
    """`generaciones listar --json-stdin`."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or set(datos) - CAMPOS_LISTAR or datos.get("version_contrato") != VERSION_CONTRATO:
        return _error_listar("campos: " + ", ".join(sorted(CAMPOS_LISTAR)))
    ambito = datos.get("ambito", "galeria")
    orden = datos.get("orden", "reciente")
    limite = datos.get("limite", LIMITE_DEFECTO)
    jid = datos.get("job_id")
    textos = datos.get("textos", False)
    incluir_sin_salida = datos.get("incluir_sin_salida", False)
    cursor = datos.get("cursor")
    try:
        f = _filtros(datos)
    except ValueError:
        return _error_listar(f"filtros: tipo ⊆ {list(tipos())}; modo, motor, modelo y lora como texto o lista; "
                             "desde y hasta AAAA-MM-DD; benchmark booleano")
    if ambito not in AMBITOS or orden not in ORDENES or isinstance(limite, bool) or not isinstance(limite, int) \
            or not 1 <= limite <= LIMITE_MAX or not isinstance(textos, bool) or not isinstance(incluir_sin_salida, bool):
        return _error_listar(f"ambito {list(AMBITOS)}, orden {list(ORDENES)}, limite 1..{LIMITE_MAX}; "
                             "textos e incluir_sin_salida booleanos")
    if jid is not None and not (isinstance(jid, str) and RE_JOB.match(jid)):
        return _error_listar("job_id no válido")
    if textos and jid is None:
        return _error_listar("textos: solo con un job_id (la ficha de una generación)")
    m = RE_CURSOR.match(cursor) if isinstance(cursor, str) else None
    if cursor is not None and not m:
        return _error_listar("cursor no válido: usa el siguiente_cursor de la página anterior")
    if sin_elegir():   # quien estrena Brida no ha creado nada aún
        return _salida_listar()
    if not os.path.isdir(rutas.NVME):
        return _error_listar(aviso_sin_almacen(), "nvme")
    registro, cache = _registro_trabajos(tm), {}
    todos = []
    if ambito == "galeria":
        for c in carpetas():
            if jid is not None and c["job_id"] != jid:
                continue
            receta = _leer_receta(c["carpeta"])
            if receta is None:
                continue
            e = _elemento(c, receta, registro, tm, cache, textos=textos)
            if incluir_sin_salida or any(s["existe"] for s in e["salidas"]):
                todos.append(e)
    else:
        for b in _borrados():
            if jid is not None and b.get("job_id") != jid:
                continue
            p = b.get("papelera")
            if not isinstance(p, str) or not os.path.isdir(p) or os.path.islink(p) or not _dentro(p, _raiz_papelera()):
                continue   # se vació la papelera: ya no hay nada que mostrar ni restaurar
            receta = _leer_receta(p)
            if receta is None:
                continue
            restaurable, motivo = _en_papelera(b)
            c = {"job_id": b["job_id"], "tipo": b.get("tipo"), "fecha": b.get("fecha"), "carpeta": p}
            todos.append(_elemento(c, receta, registro, tm, cache, carpeta_original=b.get("ruta"), textos=textos,
                                   papelera={"operacion_id": b.get("operacion_id"), "borrada": b.get("borrada"),
                                             "ruta_original": b.get("ruta"), "restaurable": restaurable,
                                             "motivo": motivo}))
    facetas = _facetas(todos)
    filtrados = [e for e in todos if _pasa(e, f)]
    inversa = orden == "reciente"
    filtrados.sort(key=lambda e: (e["_orden"], e["job_id"]), reverse=inversa)
    if m:
        clave = (int(m.group(1)), m.group(2))
        filtrados_pag = [e for e in filtrados if ((e["_orden"], e["job_id"]) < clave if inversa
                                                  else (e["_orden"], e["job_id"]) > clave)]
    else:
        filtrados_pag = filtrados
    pagina = filtrados_pag[:limite]
    siguiente = f"{pagina[-1]['_orden']}:{pagina[-1]['job_id']}" if len(filtrados_pag) > limite else None
    for e in pagina:
        del e["_orden"]
    return _salida_listar(ambito=ambito, elementos=pagina, total=len(filtrados), siguiente_cursor=siguiente,
                          facetas=facetas, papelera_disponible=_papelera_disponible())


def _papelera_disponible() -> bool:
    """La papelera del almacenamiento existe para este usuario y se puede escribir en ella. Sin `access()` (se cuelga
    en smbfs): un temporal propio con plazo; si el almacenamiento no contesta a tiempo, no está disponible."""
    propia = _raiz_papelera()
    return os.path.isdir(propia) and rutas.sonda_escritura(propia) == rutas.SI


# ── borrar y restaurar: salida común (la forma de `limpieza restaurar`) ──────────────────────────────────────
def _salida(estado: str, **c) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "estado": estado, "operacion_id": None, "elementos": [],
            "bloqueados": [], "no_restaurables": [], "bytes": 0, "efectos": [], "confirmacion": None,
            "borrados": [], "restaurados": [], "fallos": [], "restaurable": False,
            "red": {"usa": False}, "lee_llavero": False, "error": None}
    base.update(c)
    return base


def _n(n: int, singular: str, plural: str) -> str:
    return f"{n} {singular if n == 1 else plural}"


def _huella(obj) -> str:
    return "sha256:" + hashlib.sha256(json.dumps(obj, sort_keys=True, ensure_ascii=False).encode()).hexdigest()


def _identidad(carpeta: str) -> list:
    st = os.lstat(carpeta)
    return [st.st_dev, st.st_ino]


def _confirmado(conf, huella: str, accion: str) -> dict | None:
    if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != huella:
        return {"codigo": "confirmacion", "mensaje": "hace falta la confirmación con la huella preparada"}
    from . import firmas
    return firmas.verificar(conf, accion=accion, huella=huella)


def _ids(v) -> list[str] | None:
    if not isinstance(v, list) or not v or len(v) > MAX_IDS or len(set(map(str, v))) != len(v) \
            or not all(isinstance(x, str) and RE_JOB.match(x) for x in v):
        return None
    return list(v)


def _entradas_vivas(registro: dict, tm) -> dict[str, list[str]]:
    """job_id de origen → los trabajos de `generar` aún sin terminar que lo usan como entrada."""
    from . import generar
    usos: dict[str, list[str]] = {}
    for jid, t in registro.items():
        if t.get("estado") in generar.ESTADOS_TERMINALES:
            continue
        if t.get("estado") in ("en_curso", "cancelando") and not tm.vivo(t):
            continue
        for e in ((t.get("meta") or {}).get("receta") or {}).get("entradas") or []:
            origen = _origen_de((e or {}).get("ruta"))
            if origen:
                usos.setdefault(origen, []).append(jid)
    return usos


def _preparar_borrado(ids: list[str], tm) -> dict:
    from . import generar
    if not os.path.isdir(rutas.NVME):
        return _salida("error", error={"codigo": "nvme", "mensaje": aviso_sin_almacen()})
    registro = _registro_trabajos(tm)
    por_id = {c["job_id"]: c for c in carpetas()}
    usos = _entradas_vivas(registro, tm)
    hijas: dict[str, int] = {}
    for c in por_id.values():   # generaciones guardadas que usan otra como entrada
        if c["job_id"] in ids:
            continue
        for e in (_leer_receta(c["carpeta"]) or {}).get("entradas") or []:
            origen = _origen_de((e or {}).get("ruta"))
            if origen in ids:
                hijas[origen] = hijas.get(origen, 0) + 1
    elementos, bloqueados = [], []
    for jid in ids:
        c = por_id.get(jid)
        if c is None or _leer_receta(c["carpeta"]) is None:
            bloqueados.append({"id": jid, "tipo": None, "bytes": None, "motivo": "no es una generación guardada"})
            continue
        t = registro.get(jid)
        if t and t.get("estado") not in generar.ESTADOS_TERMINALES and \
                (t.get("estado") == "preparado" or tm.vivo(t)):
            bloqueados.append({"id": jid, "tipo": c["tipo"], "bytes": None, "motivo": "la generación sigue en curso"})
            continue
        if usos.get(jid):
            bloqueados.append({"id": jid, "tipo": c["tipo"], "bytes": None,
                               "motivo": f"la usa como entrada una generación en curso ({', '.join(usos[jid][:3])})"})
            continue
        elementos.append({"id": jid, "job_id": jid, "tipo": c["tipo"], "fecha": c["fecha"], "ruta": c["carpeta"],
                          "bytes": _bytes_carpeta(c["carpeta"]), "identidad": _identidad(c["carpeta"]),
                          "motivo": None})
    if not elementos:
        return _salida("no_disponible", bloqueados=bloqueados,
                       error={"codigo": "nada", "mensaje": "ninguna de esas generaciones se puede borrar"})
    if not _papelera_disponible():
        return _salida("no_disponible", bloqueados=bloqueados,
                       error={"codigo": "papelera", "mensaje": f"{nombre_visible('inicio')} no tiene papelera disponible: no se borra "
                                                               "nada de forma definitiva"})
    h = _huella({"accion": "generaciones.borrar",
                 "elementos": sorted((e["id"], e["ruta"], e["identidad"], e["bytes"]) for e in elementos)})
    total = sum(e["bytes"] for e in elementos)
    efectos = [f"mueve {_n(len(elementos), 'generación', 'generaciones')} ({cantidades.disco(total)}) a la papelera {nombre_visible('de')}",
               "se pueden restaurar con «generaciones restaurar» mientras no se vacíe la papelera",
               "el espacio no se libera hasta vaciar la papelera"]
    n_hijas = sum(hijas.get(e["id"], 0) for e in elementos)
    if n_hijas:
        efectos.append(f"{_n(n_hijas, 'generación guardada la usa', 'generaciones guardadas las usan')} como entrada: "
                       "su receta conserva la huella, pero dejará de verse la miniatura de esa entrada")
    return _salida("preparado", elementos=[{k: e[k] for k in ("id", "job_id", "tipo", "fecha", "bytes", "motivo")}
                                           for e in elementos],
                   bloqueados=bloqueados, bytes=total, efectos=efectos,
                   confirmacion={"requerida": True, "huella": h, "confirmado": False}, restaurable=True,
                   _internos=elementos)


def borrar(datos, *, trabajos_mod=None, papelera=None) -> dict:
    """`generaciones borrar --json-stdin` `{version_contrato, job_ids, confirmacion?}`."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "job_ids", "confirmacion"}:
        return _salida("error", error={"codigo": "entrada", "mensaje": "campos: version_contrato, job_ids, confirmacion?"})
    ids = _ids(datos.get("job_ids"))
    if ids is None:
        return _salida("error", error={"codigo": "entrada", "mensaje": f"job_ids: de 1 a {MAX_IDS} job_id distintos"})
    with _cerrojo():
        prep = _preparar_borrado(ids, tm)
        internos = prep.pop("_internos", [])
        if prep["estado"] != "preparado" or "confirmacion" not in datos:
            return prep
        if error := _confirmado(datos["confirmacion"], prep["confirmacion"]["huella"], "generaciones.borrar"):
            return {**prep, "estado": "error", "error": error}
        destino = papelera or _papelera()
        if not destino:
            return {**prep, "estado": "error", "error": {"codigo": "papelera", "mensaje": f"la papelera {nombre_visible('de')} "
                                                                                       "no está disponible"}}
        from . import operaciones
        hechos, fallos = [], []
        for e in internos:
            try:
                if not _dentro(e["ruta"], rutas.GENERACIONES) or os.path.islink(e["ruta"]) \
                        or _identidad(e["ruta"]) != e["identidad"]:
                    raise OSError("la carpeta cambió desde que se preparó")
                final = _a_papelera(e, destino)
                hechos.append({"job_id": e["id"], "tipo": e["tipo"], "fecha": e["fecha"], "ruta": e["ruta"],
                               "papelera": final, "bytes": e["bytes"]})
            except OSError as ex:
                fallos.append({"id": e["id"], "tipo": e["tipo"], "bytes": e["bytes"],
                               "motivo": (ex.strerror or str(ex) or type(ex).__name__)[:200]})
        operacion_id = None
        if hechos:
            import uuid
            operacion_id = uuid.uuid4().hex[:16]
            operaciones._anotar({"fecha": time.strftime("%F %T"), "fuente": FUENTE_BORRADO,
                                 "operacion_id": operacion_id, "borrados": hechos})
            _marcar(tm, [h["job_id"] for h in hechos], operacion_id)
    return {**prep, "estado": "completado" if not fallos else ("parcial" if hechos else "error"),
            "operacion_id": operacion_id, "borrados": [h["job_id"] for h in hechos], "fallos": fallos,
            "restaurable": bool(hechos), "confirmacion": {**prep["confirmacion"], "confirmado": True},
            "error": None if hechos else {"codigo": "fallos", "mensaje": "no se pudo mover ninguna"}}


def _a_papelera(e: dict, papelera: str) -> str:
    """Renombra la carpeta dentro de la papelera (mismo volumen: instantáneo) con un nombre que se entiende en el
    Finder; si ya existe, con la hora."""
    destino = os.path.join(papelera, f"generación {e['tipo']} {e['fecha']} {e['id']}")
    if os.path.lexists(destino):
        destino = f"{destino} {time.strftime('%Y-%m-%d %H.%M.%S')}"
    if os.path.lexists(destino):
        raise OSError("ya hay algo con ese nombre en la papelera")
    os.rename(e["ruta"], destino)
    return destino


def _sin_enlaces(ruta: str) -> bool:
    """Ni la carpeta del tipo ni la del día de una ruta de generación son enlaces simbólicos, y caen en GENERACIONES."""
    dia = os.path.dirname(ruta)
    tipo_ = os.path.dirname(dia)
    return not os.path.islink(tipo_) and not os.path.islink(dia) and _dentro(os.path.join(dia, "x"), rutas.GENERACIONES)


def _marcar(tm, ids: list[str], operacion_id: str | None) -> None:
    """En el registro de trabajos (si aún los tiene): borrada y por qué operación; None la quita al restaurar."""
    for jid in ids:
        with contextlib.suppress(Exception):
            t = tm.leer(jid)
            if not t:
                continue
            meta = dict(t.get("meta") or {})
            if operacion_id:
                meta.update(borrada=time.strftime("%F %T"), borrada_operacion=operacion_id)
            else:
                meta.pop("borrada", None)
                meta.pop("borrada_operacion", None)
            tm.actualizar(jid, meta=meta)


def _preparar_restauracion(operacion_id: str | None, ids: list[str] | None) -> dict:
    borrados = [b for b in _borrados() if (operacion_id is None or b.get("operacion_id") == operacion_id)
                and (ids is None or b.get("job_id") in ids)]
    if not borrados:
        return _salida("no_disponible", operacion_id=operacion_id,
                       error={"codigo": "nada", "mensaje": "no hay nada borrado por generaciones que restaurar ahí"})
    elementos, no = [], []
    for b in borrados:
        ok, motivo = _en_papelera(b)
        if not ok:
            no.append({"id": b.get("job_id"), "tipo": b.get("tipo"), "bytes": b.get("bytes"), "motivo": motivo})
        elif not _dentro(b.get("ruta") or "", rutas.GENERACIONES) or not _ruta_de_generacion(b):
            no.append({"id": b.get("job_id"), "tipo": b.get("tipo"), "bytes": b.get("bytes"),
                       "motivo": "su ruta original no es de la galería"})
        else:
            elementos.append(b)
    if not elementos:
        return _salida("no_disponible", operacion_id=operacion_id, no_restaurables=no,
                       error={"codigo": "nada", "mensaje": "no queda nada que restaurar"})
    h = _huella({"accion": "generaciones.restaurar",
                 "elementos": sorted((b["job_id"], b["ruta"], b["papelera"], b["operacion_id"],
                                      _identidad(b["papelera"])) for b in elementos)})
    total = sum(int(b.get("bytes") or 0) for b in elementos)
    return _salida("preparado", operacion_id=operacion_id,
                   elementos=[{"id": b["job_id"], "job_id": b["job_id"], "tipo": b.get("tipo"), "fecha": b.get("fecha"),
                               "bytes": b.get("bytes"), "motivo": None} for b in elementos],
                   no_restaurables=no, bytes=total,
                   efectos=[f"devuelve {_n(len(elementos), 'generación', 'generaciones')} de la papelera {nombre_visible('de')} "
                            "a su carpeta"],
                   confirmacion={"requerida": True, "huella": h, "confirmado": False}, _internos=elementos)


def _ruta_de_generacion(b: dict) -> bool:
    """La ruta original tiene la forma `GENERACIONES/<tipo>/<fecha>/<job_id>` de su propio job_id."""
    rel = os.path.relpath(b["ruta"], rutas.GENERACIONES).split(os.sep)
    return len(rel) == 3 and rel[0] in tipos() and bool(RE_FECHA.match(rel[1])) and rel[2] == b.get("job_id")


def restaurar(datos, *, trabajos_mod=None) -> dict:
    """`generaciones restaurar --json-stdin` `{version_contrato, operacion_id?, job_ids?, confirmacion?}`."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "operacion_id", "job_ids", "confirmacion"}:
        return _salida("error", error={"codigo": "entrada",
                                       "mensaje": "campos: version_contrato, operacion_id?, job_ids?, confirmacion?"})
    op, ids = datos.get("operacion_id"), None
    if op is not None and not (isinstance(op, str) and RE_OP.match(op)):
        return _salida("error", error={"codigo": "entrada", "mensaje": "operacion_id no válido"})
    if "job_ids" in datos and (ids := _ids(datos.get("job_ids"))) is None:
        return _salida("error", error={"codigo": "entrada", "mensaje": f"job_ids: de 1 a {MAX_IDS} job_id distintos"})
    if op is None and ids is None:
        return _salida("error", error={"codigo": "entrada", "mensaje": "hace falta operacion_id o job_ids"})
    with _cerrojo():
        prep = _preparar_restauracion(op, ids)
        internos = prep.pop("_internos", [])
        if prep["estado"] != "preparado" or "confirmacion" not in datos:
            return prep
        if error := _confirmado(datos["confirmacion"], prep["confirmacion"]["huella"], "generaciones.restaurar"):
            return {**prep, "estado": "error", "error": error}
        from . import operaciones
        hechos, fallos, por_op = [], [], {}
        for b in internos:
            try:
                if os.path.lexists(b["ruta"]):
                    raise OSError("su carpeta original está ocupada")
                if not _sin_enlaces(b["ruta"]):   # antes de crear nada y otra vez después
                    raise OSError("su carpeta de destino no es de la galería")
                os.makedirs(os.path.dirname(b["ruta"]), mode=0o755, exist_ok=True)
                if not _sin_enlaces(b["ruta"]):
                    raise OSError("su carpeta de destino no es de la galería")
                os.rename(b["papelera"], b["ruta"])
                hechos.append(b["job_id"])
                por_op.setdefault(b["operacion_id"], []).append(b["job_id"])
            except OSError as ex:
                fallos.append({"id": b["job_id"], "tipo": b.get("tipo"), "bytes": b.get("bytes"),
                               "motivo": (ex.strerror or str(ex) or type(ex).__name__)[:200]})
        for o, js in por_op.items():
            operaciones._anotar({"fecha": time.strftime("%F %T"), "fuente": FUENTE_RESTAURADO, "operacion_id": o,
                                 "restaurados": js})
        _marcar(tm, hechos, None)
    return {**prep, "estado": "completado" if not fallos else ("parcial" if hechos else "error"),
            "restaurados": hechos, "fallos": fallos, "confirmacion": {**prep["confirmacion"], "confirmado": True},
            "error": None if hechos else {"codigo": "fallos", "mensaje": "no se pudo restaurar ninguna"}}


def historial() -> list[dict]:
    """Las entradas de `historial-operaciones`: cada borrado, con su vuelta atrás mientras se pueda."""
    from . import operaciones, sucesos
    filas = operaciones._jsonl(_registro(), maximo=10 ** 9)
    restaurados: dict[str, set] = {}
    for d in filas:
        if d.get("fuente") == FUENTE_RESTAURADO:
            restaurados.setdefault(d.get("operacion_id"), set()).update(d.get("restaurados") or [])
    sal = []
    for d in filas:
        if d.get("fuente") != FUENTE_BORRADO:
            continue
        op, borrados = d.get("operacion_id"), d.get("borrados") or []
        vueltos = restaurados.get(op, set())
        quedan = [b for b in borrados if b.get("job_id") not in vueltos and _en_papelera(b)[0]]
        tipos_ = sorted({str(b.get("tipo")) for b in borrados})
        sal.append(operaciones._entrada(
            id=f"generaciones:{op}", fecha=operaciones._fecha(d.get("fecha")), tipo="generacion",
            titulo="Generaciones a la papelera",
            objeto=f"{_n(len(borrados), 'generación', 'generaciones')} ({', '.join(tipos_)})",
            resultado="completado", fuente="generaciones", frase=sucesos.creaciones_a_la_papelera(len(borrados)),
            detalle=f"{cantidades.disco(sum(int(b.get('bytes') or 0) for b in borrados))} a la papelera {nombre_visible('de')}"
                    + (f"; restauradas: {len(vueltos)}" if vueltos else ""),
            reversible={"verbo": "generaciones restaurar", "requiere_confirmacion": True,
                        "entrada": {"version_contrato": 1, "operacion_id": op},
                        "descripcion": f"devuelve {_n(len(quedan), 'generación', 'generaciones')} de la papelera"}
            if quedan else None))
    return sal
