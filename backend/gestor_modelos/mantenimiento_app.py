"""Verificación, refresco y altas pendientes como trabajos observables.

Las tres operaciones usan el registro común de `trabajos.py` (id, PID y marca de inicio), declaran
red/Llavero y coste, informan progreso y solo permiten cancelación en etapas seguras. La aceptación
devuelve el `job_id` de inmediato y lanza un hijo controlado (argv, PID y marca de inicio en el registro,
grupo propio): no hay proceso detached opaco. Nunca se abre UI externa ni se invoca `sincronizar`. La
cancelación se diferencia hasta cerrar la escritura atómica del override y detiene, con PID/inicio
verificados y solo si es líder de grupo, la prueba de motor aislada marcada en `prueba-en-curso.json`.
`probar_pendientes` se trata como `plan ejecutar`: confirmación ligada al conjunto de pendientes y
propagación `desconocido` mientras no haya señal verificable de la automatización.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import signal
import sys
import time

from . import bibliotecas, equipo_remoto, rutas
from .trabajos import Cancelada

VERSION_CONTRATO = 1
TIPOS = ("verificar_modelo", "refrescar_recomendaciones", "probar_pendientes", "benchmark",
         "verificar_duplicados")
# Benchmark-ejecutar. Medidas que se pueden pedir y motores que solo se miden sin nada cargado.
MEDIDAS_BENCHMARK = ("ttft", "prefill", "decode", "memoria")
MOTORES_EXCLUSIVOS = frozenset({"ollama", "atomic", "megakernel", "nanoattention"})
ID_MOTOR = re.compile(r"[a-z0-9][a-z0-9._-]{0,39}\Z")
RESULTADO_VACIO = {"ttft_s": None, "prefill_tok_s": None, "prefill_por_longitud": {}, "decode_tok_s": None,
                   "memoria_gib": None, "carga_s": None}
ID_MODELO = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}\Z")
TROZO = 1024 * 1024
MARCA_PRUEBA = rutas.estado("prueba-en-curso.json")
AUTOMATIZACION = "ai.gestor-modelos-app.modelos-autodetectar → modelos-sincronizar"
NO_PROPAGA = {
    "automatizacion": None,
    "estado": "no_aplica",
    "destinos": [],
    "iniciada_por_app": False,
}


def _propagacion_desconocida() -> dict:
    return {
        "automatizacion": AUTOMATIZACION,
        "estado": "desconocido",
        "destinos": equipo_remoto.destinos(),
        "iniciada_por_app": False,
    }


# La prueba aplazada ya se reintenta sola: `modelos-vigilante` relanza `modelos-descargas --pendientes` como
# mucho cada 10 min y solo con todos los modelos ociosos. Aquí solo se declara; no hay máquina nueva.
REINTENTO = {
    "automatico": True,
    "quien": "modelos-vigilante",
    "cada_s": 600,
    "condicion": "ningún modelo respondiendo",
}
DECLARACION = {
    "verificar_modelo": {
        "red": {
            "usa": True,
            "proveedores": ["huggingface"],
            "peticiones_estimadas": 1,
            "coste_conocido": "1 petición de metadatos; sin coste de API",
        },
        "lee_llavero": True,
        "propagacion": NO_PROPAGA,
    },
    "refrescar_recomendaciones": {
        "red": {
            "usa": True,
            "proveedores": ["huggingface"],
            "peticiones_estimadas": 55,
            "peticiones_hf_estimadas": 55,
            "coste_conocido": "hasta ~55 peticiones HF (según su cupo); sin coste por llamada declarado",
        },
        "lee_llavero": True,
        "propagacion": NO_PROPAGA,
    },
    "probar_pendientes": {   # `_declaracion` añade a dónde llega, que depende de si hay un segundo equipo
        "red": {
            "usa": True,
            "proveedores": [],
            "peticiones_estimadas": None,
            "coste_conocido": None,
        },
        "lee_llavero": False,
        "propagacion": NO_PROPAGA,
    },
    "verificar_duplicados": {   # SHA-256 local de los candidatos a duplicado; sin red
        "red": {"usa": False, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": "local"},
        "lee_llavero": False,
        "propagacion": NO_PROPAGA,
    },
    "benchmark": {
        "red": {
            "usa": False,
            "proveedores": [],
            "peticiones_estimadas": 0,
            "coste_conocido": "local: sin red ni coste de API",
        },
        "lee_llavero": False,
        "propagacion": NO_PROPAGA,
    },
}
EFECTOS_BENCHMARK = (
    "carga temporal del modelo en un puerto de prueba; se descarga al terminar",
    "se aplaza si hay modelos en uso, si no cabe sin desplazar a otro o (Ollama, Atomic, megakernel) si hay algo cargado",
    "registro local de la medida en medidas.jsonl",
)


def _catalogo_real():
    from . import rutas, util

    return util.leer_json(rutas.CATALOGO, {}) or {}


def _info_real(repo, commit, token):
    from . import hf

    return hf.info_modelo(repo, commit, token)


def _credencial_real(proveedor):
    from . import credenciales

    return credenciales.leer(proveedor)


def _refrescar_real(al_progreso=None):
    from . import recomendaciones

    return recomendaciones.calcular(al_progreso=al_progreso)


def _medir_real(*a, **kw):
    from . import medidas

    return medidas.medir(*a, **kw)


def _cargados_real() -> str | None:
    """Qué hay cargado ahora (modelos con memoria o procesos sueltos), o None si nada."""
    from . import estado

    e = estado.estado_menu()
    cargados = [m.get("id") for m in e.get("modelos") or [] if m.get("cargado") or m.get("ram_gib") or m.get("activo")]
    if cargados:
        return "cargado: " + ", ".join(str(x) for x in cargados[:4])
    if e.get("sueltos"):
        return "hay procesos de modelos sueltos"
    return None


def _pendientes_real():
    from . import rutas, util

    return util.leer_json(rutas.estado("pendientes.json"), {}) or {}


def _reintentar_real(pendientes, al_progreso=None):
    """Reintenta SOLO la instantánea confirmada: `alta.reintentar_pendientes` releería el archivo.

    Lo confirmado es probar: si falta el motor, no se descarga aquí; `motor-instalar` dice antes qué baja y cuánto."""
    from . import alta

    return [alta.reintentar(ident, p, al_progreso=al_progreso, instalar_motor=False)
            for ident, p in sorted((pendientes or {}).items())]


def _lanzar_trabajador(argv):
    """Hijo controlado: argv explícito, sin shell, grupo propio y registro con PID/inicio."""
    import subprocess

    from . import rutas

    entorno = {**os.environ, "PATH": rutas.PATH_COMPLETO}
    # El hijo necesita el paquete por PYTHONPATH explícito; -P evita que el cwd o el directorio del
    # ejecutable adelanten módulos plantados y cwd_seguro le da una carpeta privada.
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    entorno["PYTHONPATH"] = os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)
    return subprocess.Popen(
        argv,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        cwd=rutas.cwd_seguro(),
        env=entorno,
        start_new_session=True,
    )


def _leer_marca(ruta):
    from . import util

    return util.leer_json(ruta, None)


class Deps:
    """Costuras explícitas: todo lo que toca red, Llavero o archivos se puede sustituir."""

    def __init__(
        self,
        catalogo=None,
        info=None,
        credencial=None,
        abrir=None,
        refrescar=None,
        pendientes=None,
        reintentar=None,
        reloj=None,
        procesos=None,
        cache=None,
        lanzador=None,
        marca_prueba=None,
        leer_marca=None,
        killpg=None,
        es_grupo=None,
        esperar=None,
        modulo_prueba=None,
        modulo_hf=None,
        barrera=None,
        existe=None,
        medir=None,
        cargados=None,
        prevision=None,
        registrar=None,
    ):
        self.catalogo = catalogo or _catalogo_real
        self.medir = medir or _medir_real
        self.cargados = cargados or _cargados_real
        self.prevision = prevision or prevision_benchmark   # Previsión antes de confirmar
        self.registrar = registrar or _registrar_real
        # Qué archivos del repo están en la caché local. Con un `abrir` inyectado decide el propio abridor.
        self.existe = existe or (os.path.lexists if abrir is None else (lambda ruta: True))
        self.info = info or _info_real
        self.credencial = credencial or _credencial_real
        self.abrir = abrir or (lambda ruta: open(ruta, "rb"))
        self.refrescar = refrescar or _refrescar_real
        self.pendientes = pendientes or _pendientes_real
        self.reintentar = reintentar or _reintentar_real
        self.reloj = reloj or time.time
        self.procesos = procesos
        self.lanzador = lanzador or _lanzar_trabajador
        self.marca_prueba = marca_prueba or MARCA_PRUEBA
        self.leer_marca = leer_marca or (lambda: _leer_marca(self.marca_prueba))
        self.killpg = killpg or os.killpg
        self.es_grupo = es_grupo or (lambda pid: os.getpgid(pid) == pid)
        self.esperar = esperar or time.sleep
        self.modulo_prueba = modulo_prueba
        self.modulo_hf = modulo_hf
        self.barrera = barrera or _cerrojo_trabajos
        self.cache = cache   # sin ella, la de la biblioteca que tiene cada modelo


def _salida(tipo=None, estado="fallido", incluir_radar_loras=False, **campos) -> dict:
    decl = _declaracion(tipo, incluir_radar_loras=incluir_radar_loras)
    sal = {
        "version_contrato": VERSION_CONTRATO,
        "job_id": None,
        "tipo": tipo,
        "estado": estado,
        "progreso": {"hechos": None, "total": None, "unidad": None},
        "red": {
            k: (list(v) if isinstance(v, list) else v)
            for k, v in decl.get(
                "red",
                {
                    "usa": False,
                    "proveedores": [],
                    "peticiones_estimadas": None,
                    "coste_conocido": None,
                },
            ).items()
        },
        "lee_llavero": bool(decl.get("lee_llavero", False)),
        "propagacion": {
            k: (list(v) if isinstance(v, list) else v)
            for k, v in decl.get("propagacion", NO_PROPAGA).items()
        },
        "cancelable": False,
        "error": None,
    }
    sal.update(campos)
    return sal


def _declaracion(tipo, *, incluir_radar_loras=False) -> dict:
    """Declara Civitai solo ante petición explícita del usuario y una base instalada."""
    decl = DECLARACION.get(tipo, {})
    red = dict(decl.get("red") or {})
    if tipo == "probar_pendientes":
        propagacion = _propagacion_desconocida()
        return {**decl, "red": {**red, "proveedores": propagacion["destinos"]}, "propagacion": propagacion}
    if tipo == "refrescar_recomendaciones" and incluir_radar_loras:
        try:
            from . import recomendaciones

            civitai = bool(recomendaciones.bases_lora_instaladas())
        except Exception:  # noqa: BLE001 — sin una base verificable no se anuncia ni consulta Civitai
            civitai = False
        red["proveedores"] = ["huggingface", "civitai"] if civitai else ["huggingface"]
        red["peticiones_estimadas"] = red.get("peticiones_hf_estimadas", 55) + (2 if civitai else 0)
        coste = "hasta ~55 peticiones HF (según su cupo)"
        if civitai:
            coste += " y hasta 2 a Civitai para las bases instaladas"
        red["coste_conocido"] = f"{coste}; sin coste por llamada declarado"
    return {**decl, "red": red, "propagacion": dict(decl.get("propagacion") or NO_PROPAGA)}


def huella_pendientes(pendientes) -> str:
    """La confirmación queda ligada a qué modelos se van a dar de alta, no a texto libre."""
    canon = json.dumps(
        pendientes or {},
        sort_keys=True,
        ensure_ascii=False,
        separators=(",", ":"),
        default=str,
    )
    return hashlib.sha256(canon.encode("utf-8")).hexdigest()


def _cerrojo_trabajos():
    """Serializa lectura+escritura del registro entre el hijo y quien cancela."""
    from . import rutas, util

    return util.cerrojo(rutas.estado("trabajos.lock"))


def _avanzar(tm, jid, meta, sal, unidad):
    def avanzar(hechos=None, total=None, fase=None):
        if fase is not None:
            meta["fase"] = str(fase)[:80]
        prog = {"hechos": hechos, "total": total, "unidad": unidad}
        meta["progreso"] = dict(prog)
        sal["progreso"] = dict(prog)
        with _cerrojo_trabajos():
            actual = tm.leer(jid) or {}
            publicado = actual.get("meta") or {}
            pedida = (
                actual.get("estado") in ("cancelando", "cancelado")
                or bool(publicado.get("cancelacion_solicitada"))
                or bool(publicado.get("cancelacion_diferida"))
            )
            estado = "cancelando" if pedida else "en_curso"
            campos = dict(meta)
            for clave in (
                "cancelacion_solicitada",
                "cancelacion_diferida",
                "prueba_motor",
                "error",
            ):
                if clave in publicado:
                    campos[clave] = publicado[clave]
            tm.actualizar(jid, estado=estado, meta=campos)

    return avanzar


def _comprobar(tm, jid, señal):
    """Se llama entre trozos: ni un byte más después de pedir cancelación."""
    if señal.is_set() or (tm.leer(jid) or {}).get("estado") in (
        "cancelando",
        "cancelado",
    ):
        raise Cancelada()


def _ruta_rel(valor) -> str | None:
    texto = str(valor or "")
    if not re.fullmatch(r"[A-Za-z0-9_./-]{1,200}", texto) or ".." in texto:
        return None
    return texto


def _correr_verificar(sal, meta, tm, jid, d, datos, avanzar, comprobar):
    origen = (d.catalogo().get(str(datos.get("modelo_id") or "")) or {}).get(
        "origen_descarga"
    ) or {}
    if origen.get("fuente") != "huggingface":
        sal["error"] = {
            "codigo": "entrada",
            "mensaje": "modelo sin origen HF verificable",
        }
        return
    repo, commit = str(origen.get("repo") or ""), str(origen.get("commit") or "")
    if not re.fullmatch(
        r"[A-Za-z0-9_.-]{1,120}/[A-Za-z0-9_.-]{1,120}", repo
    ) or not re.fullmatch(r"[0-9a-f]{40}", commit):
        sal["error"] = {
            "codigo": "entrada",
            "mensaje": "repositorio o revisión no válidos",
        }
        return
    token = d.credencial("hf")
    info = d.info(repo, commit, token)
    archivos = [a for a in (info.get("archivos") or []) if a.get("sha256")]
    if not archivos:
        sal["error"] = {
            "codigo": "proveedor",
            "mensaje": "sin huellas publicadas para comparar",
        }
        return
    cache = d.cache or bibliotecas.hub_de(repo, commit)
    carpeta = os.path.join(
        cache, "models--" + repo.replace("/", "--"), "snapshots", commit
    )
    # Un repo puede publicar muchos archivos (p. ej. 9 cuantizaciones GGUF) y el alta solo descarga los suyos; se
    # verifica lo que hay en la instantánea local y lo demás se cuenta como no descargado, no como fallo.
    presentes = [a for a in archivos
                 if _ruta_rel(a.get("ruta")) is None
                 or d.existe(os.path.join(carpeta, *_ruta_rel(a.get("ruta")).split("/")))]
    no_descargados = len(archivos) - len(presentes)
    archivos = presentes
    if not archivos:
        sal["error"] = {"codigo": "entrada", "mensaje": "ningún archivo del modelo está en la caché local"}
        return
    total = sum(int(a.get("tam") or 0) for a in archivos)
    hechos, problemas, buenos = 0, [], 0
    avanzar(0, total or None, fase="leyendo")
    for a in archivos:
        rel = _ruta_rel(a.get("ruta"))
        if rel is None:
            problemas.append("nombre de archivo no válido")
            continue
        ruta = os.path.realpath(os.path.join(carpeta, *rel.split("/")))
        raiz = os.path.realpath(cache)
        try:
            dentro = os.path.commonpath([ruta, raiz]) == raiz
        except ValueError:
            dentro = False
        if not dentro:  # ningún symlink saca la lectura de la caché autorizada
            problemas.append(f"{os.path.basename(rel)}: ruta fuera de la caché")
            continue
        h = hashlib.sha256()
        try:
            with d.abrir(ruta) as f:
                while True:
                    trozo = f.read(TROZO)
                    if not trozo:
                        break
                    h.update(trozo)
                    hechos += len(trozo)
                    avanzar(hechos, total or None, fase=f"leyendo {rel}")
                    comprobar()
        except OSError:
            problemas.append(f"{os.path.basename(rel)}: no se pudo leer")
            continue
        if h.hexdigest().lower() != str(a["sha256"]).lower():
            problemas.append(f"{os.path.basename(rel)}: su huella no es la publicada")
        else:
            buenos += 1
    meta["verificacion"] = {
        "archivos": len(archivos),
        "verificados": buenos,
        "bytes_leidos": hechos,
        "no_descargados": no_descargados,   # aditivo: publicados en el repo pero no usados por el alta
    }
    if problemas:
        sal["estado"] = "fallido"
        sal["error"] = {"codigo": "hash", "mensaje": "; ".join(problemas[:5])}
    else:
        sal["estado"] = "completado"
    sal["verificacion"] = dict(meta["verificacion"])


def _correr_refrescar(sal, meta, tm, jid, d, datos, avanzar, comprobar):
    def aviso(hechos=None, total=None):
        if isinstance(hechos, (int, float)):
            avanzar(int(hechos), total, fase="refrescando")
            comprobar()

    total_hf = DECLARACION["refrescar_recomendaciones"]["red"]["peticiones_hf_estimadas"]
    total = sal.get("red", {}).get("peticiones_estimadas") or total_hf
    avanzar(None, total, fase="refrescando")
    modulo = d.modulo_hf
    if modulo is None:
        from . import hf as modulo
    originales = {}

    def contar(nombre):
        original = getattr(modulo, nombre, None)
        originales[nombre] = original

        def llamada(*a, **kw):
            resultado = original(*a, **kw) if original else None
            meta["llamadas_hf"] = meta.get("llamadas_hf", 0) + 1
            avanzar(min(meta["llamadas_hf"], total_hf), total, fase=f"HF {nombre}")
            comprobar()
            return resultado

        return llamada

    for nombre in ("listar", "info_modelo", "leer_archivo"):
        if hasattr(modulo, nombre):
            setattr(modulo, nombre, contar(nombre))
    try:
        res = d.refrescar(al_progreso=aviso) or {}
    finally:
        for nombre, original in originales.items():
            setattr(modulo, nombre, original)
    comprobar()
    radar_estado = None
    if datos.get("incluir_radar_loras") is True:
        from . import recomendaciones

        radar = recomendaciones.actualizar_radar_loras()
        radar_estado = radar.get("estado")
        meta["radar_estado"] = radar_estado
        sal["radar_estado"] = radar_estado
        if radar.get("bases_instaladas"):
            avanzar(total, total, fase="radar Civitai")
    meta["refresco"] = {
        "candidatos": len(res.get("candidatos") or []),
        "fecha": res.get("fecha"),
        "llamadas_hf": meta.get("llamadas_hf", 0),
    }
    if radar_estado:
        meta["refresco"]["radar_estado"] = radar_estado
    sal["refresco"] = dict(meta["refresco"])
    sal["estado"] = "completado"


def _efectos_pendientes() -> list[str]:
    return [
        "prueba local de los modelos pendientes",
        "escritura de overrides locales (puede activar la automatización existente)",
        f"propagación a {' y '.join(equipo_remoto.destinos())} sin señal verificable: desconocido",
    ]


FASE_NO_CANCELABLE = ("escribiendo_override", "publicando")


def _inicio_de(d, pid):
    if d.procesos is not None:
        return d.procesos.inicio(pid)
    from . import procesos

    return procesos.inicio(pid)


def _vigilar_prueba(tm, jid, d, parar, intervalo=0.25):
    """Publica en el registro el grupo de la prueba de motor aislada en cuanto aparece su marca."""
    while not parar.is_set():
        try:
            marca = d.leer_marca()
        except Exception:
            marca = None
        if isinstance(marca, dict) and isinstance(marca.get("grupo"), int):
            t = tm.leer(jid) or {}
            actual = (t.get("meta") or {}).get("prueba_motor") or {}
            if not actual.get("pid"):
                inicio = _inicio_de(d, marca["grupo"])
                if inicio is not None:
                    with _cerrojo_trabajos():
                        meta = dict((tm.leer(jid) or {}).get("meta") or {})
                        meta["prueba_motor"] = {
                            "pid": marca["grupo"],
                            "inicio": inicio,
                            "cierre": "pendiente",
                        }
                        tm.actualizar(jid, meta=meta)
        parar.wait(intervalo)


def _detener_prueba_motor(tm, jid, d, esperar_cierre=True) -> bool:
    """killpg SOLO al grupo marcado, con PID+inicio verificados y si ese PID es líder."""
    t = tm.leer(jid) or {}
    marca = (t.get("meta") or {}).get("prueba_motor") or {}
    pid, inicio = marca.get("pid"), marca.get("inicio")
    if not isinstance(pid, int) or inicio is None or _inicio_de(d, pid) != inicio:
        return False
    if not d.es_grupo(pid):
        return False
    try:
        d.killpg(pid, signal.SIGTERM)
    except OSError:
        return False
    cerrado = False
    if esperar_cierre:
        for _ in range(40):
            actual = d.leer_marca()
            if (
                not isinstance(actual, dict)
                or actual.get("grupo") != pid
                or _inicio_de(d, pid) != inicio
            ):
                cerrado = True
                break
            d.esperar(0.25)
    meta = dict(t.get("meta") or {})
    meta["prueba_motor"] = {**marca, "cierre": "confirmado" if cerrado else "pendiente"}
    tm.actualizar(jid, meta=meta)
    return cerrado


def _correr_pendientes(sal, meta, tm, jid, d, datos, avanzar, comprobar):
    snapshot = meta.get("pendientes") or {}
    if huella_pendientes(d.pendientes() or {}) != meta.get("huella"):
        sal["estado"] = "fallido"
        sal["error"] = {
            "codigo": "pendientes",
            "mensaje": "el conjunto confirmado cambió; reconfirme",
        }
        return
    total = len(snapshot)
    hechos = [0]

    def aviso(mensaje):
        hechos[0] += 1
        avanzar(min(hechos[0], total or 1), total or None, fase="probando")
        if "escribiendo_override" not in str(meta.get("fase") or ""):
            comprobar()

    modulo = d.modulo_prueba
    if modulo is None:
        # Es el módulo de nivel superior `~/.local/lib/motores_prueba.py`, el MISMO objeto que importa
        # `alta.dar_de_alta`; con `from . import` fallaba (ImportError) y el envoltorio no interceptaría nada.
        import motores_prueba as modulo
    originales = {nombre: getattr(modulo, nombre) for nombre in ("probar_spec", "probar_imagen_spec")
                  if hasattr(modulo, nombre)}

    def envolver(original):
        def probar(*a, **kw):
            avanzar(None, total or None, fase="probando_motor")
            comprobar()
            res = original(*a, **kw)
            bien = isinstance(res, (tuple, list)) and res and res[0] == "ok"
            if not bien:
                comprobar()   # si fue la cancelación la que paró el servidor de prueba, manda la cancelación
            avanzar(None, total or None, fase="escribiendo_override" if bien else "probando")   # ANTES de escribir el override
            return res
        return probar

    for nombre, original in originales.items():
        setattr(modulo, nombre, envolver(original))
    try:
        res = d.reintentar(snapshot, al_progreso=aviso) or []
    finally:
        for nombre, original in originales.items():
            setattr(modulo, nombre, original)
    comprobar()
    estados = {}
    for r in res:
        if isinstance(r, dict):
            estado = str(r.get("estado") or "desconocido")
            estados[estado] = estados.get(estado, 0) + 1
    meta["altas"] = estados
    sal["altas"] = dict(estados)
    # Un modelo cuya prueba se aplazó (memoria ocupada por otro modelo en uso) no es un fallo: queda en
    # pendientes.json y el vigilante lo reintenta solo. El trabajo termina «completado» con `aplazadas` y el motivo.
    aplazadas = [
        {"ident": r.get("ident"), "motivo": r.get("detalle")}
        for r in res
        if isinstance(r, dict) and r.get("estado") == "pendiente"
    ]
    meta["aplazadas"] = sal["aplazadas"] = len(aplazadas)
    meta["aplazadas_detalle"] = sal["aplazadas_detalle"] = aplazadas
    meta["reintento"] = sal["reintento"] = dict(REINTENTO) if aplazadas else None
    sal["estado"] = (
        "fallido" if estados.get("fallo") and not estados.get("ok") else "completado"
    )
    if sal["estado"] == "fallido":
        sal["error"] = {
            "codigo": "alta",
            "mensaje": "ninguna alta pendiente se pudo completar",
        }
    # El backend solo sabe que escribió el override: nunca promete propagación completada.
    sal["propagacion"] = _propagacion_desconocida()
    meta["propagacion"] = _propagacion_desconocida()


def _correr_duplicados(sal, meta, tm, jid, d, datos, avanzar, comprobar):
    from . import limpieza
    res = limpieza.verificar_duplicados(al_progreso=lambda h, t: avanzar(h, t, fase="hasheando"),
                                        comprobar=comprobar)
    sal["duplicados"] = meta["duplicados"] = res
    sal["estado"] = "completado"


def _benchmark_vivo(tm) -> bool:
    return any(t.get("tipo") == "benchmark" and t.get("estado") in ("preparado", "en_curso", "cancelando")
               and tm.vivo(t) for t in tm.listar())


def huella_benchmark(modelo, motor, medidas, opciones=None) -> str:
    """La confirmación queda ligada a qué se mide: modelo, motor, medidas (en orden canónico) y, si se dan, el perfil,
    las longitudes y las profundidades (sin ellas la huella es la de siempre)."""
    datos = {"tipo": "benchmark", "modelo": modelo, "motor": motor, "medidas": sorted(medidas or [])}
    datos.update({k: v for k, v in (opciones or {}).items() if v is not None})
    canon = json.dumps(datos, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(canon.encode("utf-8")).hexdigest()


def _resultado_benchmark(entradas, pedidas) -> dict:
    por = {e.get("tipo"): e for e in entradas if isinstance(e, dict)}
    e1, pre, mem = por.get("benchmark") or {}, por.get("prefill") or {}, por.get("memoria") or {}
    resumen = pre.get("resumen") if isinstance(pre.get("resumen"), dict) else {}
    largos = sorted(int(k) for k in resumen if str(k).isdigit())
    tok = lambda n: (resumen.get(str(n)) or {}).get("prefill_frio_tok_s")
    res = dict(RESULTADO_VACIO)
    res["carga_s"] = next((e.get("carga_s") for e in entradas if isinstance(e, dict) and e.get("carga_s") is not None),
                          None)
    if "ttft" in pedidas:
        res["ttft_s"] = e1.get("ttft_visible_mediana_s")
    if "decode" in pedidas:
        res["decode_tok_s"] = e1.get("tok_s_mediana")
    if "prefill" in pedidas:
        res["prefill_tok_s"] = tok(largos[-1]) if largos else None
        res["prefill_por_longitud"] = {str(n): tok(n) for n in largos}
    if "memoria" in pedidas:
        res["memoria_gib"] = mem.get("memoria_gib")
    return res


def _aplazar_benchmark(sal, meta, motivo) -> None:
    """Un aplazamiento no es un estado final nuevo; termina «completado» con `aplazado`."""
    sal["estado"] = "completado"
    sal["aplazado"] = meta["aplazado"] = {"motivo": str(motivo)[:300]}
    sal["resultado"] = meta["resultado"] = dict(RESULTADO_VACIO)
    sal["medidas_registradas"] = meta["medidas_registradas"] = []


PERFILES_BENCHMARK = ("rapido", "completo")
LONGITUDES_PERMITIDAS = (1024, 8192, 32768, 131072)          # = medidas.LONGITUDES_PREFILL
PROFUNDIDADES_PERMITIDAS = (0, 8192, 32768, 131072, 245760)   # = medidas.PROFUNDIDADES_DECODE
LONGITUDES_RAPIDO = (1024, 8192)
PREVISION_VACIA = {"duracion_estimada_s": None, "memoria_estimada_gib": None, "necesita_carga": True,
                   "procedencia": {"duracion": None, "memoria": None,
                                   "carga": "arranca su propio servidor en un puerto de prueba"}}


def _opciones_benchmark(datos) -> dict:
    """Perfil, longitudes y profundidades opcionales, en listas cerradas. Solo las que vienen."""
    opciones = {}
    perfil = datos.get("perfil")
    if perfil is not None:
        if perfil not in PERFILES_BENCHMARK:
            raise ValueError("perfil: rapido o completo")
        opciones["perfil"] = perfil
    for campo, permitidos in (("longitudes_prompt", LONGITUDES_PERMITIDAS),
                              ("profundidades_generacion", PROFUNDIDADES_PERMITIDAS)):
        v = datos.get(campo)
        if v is None:
            continue
        if (not isinstance(v, list) or not v or len(v) > len(permitidos)
                or any(isinstance(x, bool) or x not in permitidos for x in v)):
            raise ValueError(f"{campo}: lista no vacía de {', '.join(map(str, permitidos))}")
        opciones[campo] = sorted(set(v))
    concurrente = datos.get("concurrente")
    if concurrente is not None:   # E2E: medir aunque otro modelo esté respondiendo, con la marca
        if not isinstance(concurrente, bool):
            raise ValueError("concurrente: true o false")
        if concurrente:
            opciones["concurrente"] = True
    contexto = datos.get("contexto")
    if contexto is not None:
        if isinstance(contexto, bool) or not isinstance(contexto, int) or not 1024 <= contexto <= 1_048_576:
            raise ValueError("contexto: entero entre 1024 y 1048576")
        opciones["contexto"] = contexto
    return opciones


def revision_de(spec: dict) -> str | None:
    commit = str((spec.get("origen_descarga") or {}).get("commit") or "")
    if re.fullmatch(r"[0-9a-f]{40}", commit):
        return commit
    m = re.search(r"/snapshots/([0-9a-f]{40})(/|$)", str(spec.get("ruta") or ""))
    return m.group(1) if m else None


def cuantizacion_de(spec: dict) -> str | None:
    """De los datos que ya hay: `quantization` del config.json (MLX), la del nombre del GGUF o la del repo. Sin
    ninguno, null; no se adivina."""
    ruta = str(spec.get("ruta") or "")
    cfg = os.path.join(ruta, "config.json") if os.path.isdir(ruta) else None
    if cfg and os.path.isfile(cfg):
        try:
            with open(cfg, encoding="utf-8") as f:
                q = (json.load(f) or {}).get("quantization") or {}
            if isinstance(q, dict) and q.get("bits"):
                return f"{q['bits']}bit" + (f" g{q['group_size']}" if q.get("group_size") else "")
        except (OSError, ValueError):
            pass
    nombre = " ".join(filter(None, [os.path.basename(ruta), str((spec.get("origen_descarga") or {}).get("repo") or ""),
                                    ruta]))
    m = re.search(r"(?<![A-Za-z0-9])((?:UD-)?(?:IQ[1-4]_[A-Z0-9]+|Q[2-8]_(?:K(?:_[A-Z]+)?|[01]))|MXFP4|NVFP4|BF16|F16|"
                  r"oQ\d+[a-z]*|\d+-?bit)(?![A-Za-z0-9])", nombre, re.I)
    return m.group(1) if m else None


def prevision_benchmark(modelo, motor, pedidas, opciones, spec, *, leer=None, prever=None) -> dict:
    """Previsión antes de confirmar, sin cargar nada: duración por ejecuciones anteriores iguales (mediana), memoria
    por la última medida o la cota de la guardia (`prever-memoria`, solo lectura). Lo que no se sabe, null."""
    from . import medidas as _medidas
    sal = json.loads(json.dumps(PREVISION_VACIA))
    perfil = (opciones or {}).get("perfil") or "completo"
    filas = (leer or _medidas.leer)()
    previas = [f for f in filas if f.get("tipo") == "ejecucion" and f.get("estado") == "completado"
               and f.get("modelo") == modelo and f.get("motor") == motor and (f.get("perfil") or "completo") == perfil
               and sorted(f.get("medidas_pedidas") or []) == sorted(pedidas)
               and f.get("longitudes_prompt") == (opciones or {}).get("longitudes_prompt")
               and f.get("profundidades_generacion") == (opciones or {}).get("profundidades_generacion")
               and isinstance(f.get("duracion_s"), (int, float))]
    if previas:
        d = sorted(f["duracion_s"] for f in previas)[len(previas) // 2]
        sal["duracion_estimada_s"] = round(d, 1)
        sal["procedencia"]["duracion"] = f"mediana de {len(previas)} ejecuciones iguales (la última, {previas[-1].get('fecha')})"
    mem = [f for f in filas if f.get("tipo") == "memoria" and f.get("modelo") == modelo and f.get("motor") == motor
           and isinstance(f.get("memoria_gib"), (int, float))]
    if mem:
        sal["memoria_estimada_gib"] = round(mem[-1]["memoria_gib"], 2)
        sal["procedencia"]["memoria"] = f"medida del {mem[-1].get('fecha')}"
    elif prever is not None or not __import__("gestor_modelos.rutas", fromlist=["x"]).aislado():
        try:
            from . import sondas
            p = (prever or sondas.prever_memoria)({"modelo": modelo, "motor": motor})
            ev = next((e for e in p.get("evaluaciones") or [] if e.get("configurado")), None) or \
                 (p.get("evaluaciones") or [None])[0]
            if ev and isinstance(ev.get("pedira_gib"), (int, float)):
                sal["memoria_estimada_gib"] = ev["pedira_gib"]
                sal["procedencia"]["memoria"] = f"guardia de memoria (prever, {ev.get('origen') or 'estimado'})"
        except Exception:   # noqa: BLE001
            pass
    return sal


def _registrar_real(entrada: dict) -> dict:
    from . import medidas
    return medidas.registrar(entrada)


def hardware_benchmark() -> dict:
    """Chip, RAM y macOS de ESTA máquina, con la caché de 24 h de `hardware.py`.

    Es contexto de la medición, no una métrica: si el perfil no se puede leer,
    los tres campos quedan en null y el esquema los publica como «sin dato».
    """
    from . import hardware
    try:
        perfil = hardware.perfil()
    except Exception:   # noqa: BLE001  (el hardware nunca tumba una medida)
        perfil = {}
    return {clave: perfil.get(clave) for clave in ("chip", "ram_gib", "macos")}


def _registrar_ejecucion(d, ejecucion: dict, inicio: float, extra: dict, **campos) -> None:
    """Una fila `ejecucion` por benchmark en medidas.jsonl: el historial persistente (benchmark-historial)."""
    from . import medidas as _medidas
    try:
        d.registrar({**ejecucion, **campos, "duracion_s": round(time.time() - inicio, 1),
                     "estado_termico": {"inicio": extra.get("estado_termico"), "fin": _medidas.estado_termico()}})
    except Exception:   # noqa: BLE001  (el historial nunca tumba la medida)
        pass


TIPOS_HISTORIAL_BENCHMARK = frozenset({"benchmark", "benchmark_multimedia", "benchmark_ab", "generar",
                                       "probar_modelo"})


def _en_historial(t: dict) -> bool:
    """Si el job pertenece al historial de benchmarks.

    Las generaciones internas de una medida multimedia (`generar` marcado con
    `meta.benchmark_multimedia`) no son trabajos aparte: la medida padre ya las
    representa y las cuenta en `hijos`. Publicarlas duplicaría cada medida.
    """
    if t.get("tipo") not in TIPOS_HISTORIAL_BENCHMARK:
        return False
    return not (t.get("tipo") == "generar" and (t.get("meta") or {}).get("benchmark_multimedia"))


def _trabajo_historial(t: dict) -> dict:
    """Un job del registro común traducido a la fila del historial de benchmarks.

    No todos los trabajos son medidas: se publican también los fallidos,
    cancelados y aplazados, con su tipo y modalidad reales.
    """
    tipo = str(t.get("tipo") or "")
    meta = t.get("meta") or {}
    modalidad = modelo = motor = None
    if tipo == "benchmark":
        b = meta.get("benchmark") or {}
        modalidad, modelo, motor = "texto", b.get("modelo"), b.get("motor")
    elif tipo in ("benchmark_multimedia", "benchmark_ab"):   # La prueba A/B de MFLUX
        peticion = meta.get("peticion") or {}
        modalidad = peticion.get("tipo")
        modelo = (peticion.get("modelo") or {}).get("id")
        motor = peticion.get("motor_id")
    elif tipo == "generar":
        receta = meta.get("receta") or {}
        modalidad = receta.get("tipo")
        modelo = (receta.get("modelo") or {}).get("id")
        motor = receta.get("motor_id")
    elif tipo == "probar_modelo":
        prueba = meta.get("prueba") or {}
        modalidad, modelo, motor = prueba.get("tipo"), prueba.get("modelo"), prueba.get("motor_id")
    aplazado = meta.get("aplazado")
    if isinstance(aplazado, dict):
        aplazado = aplazado.get("motivo")
    marca = float(t.get("actualizado") or t.get("creado") or 0)
    return {
        "job_id": t.get("id"), "tipo": tipo, "estado": str(t.get("estado") or ""),
        "modalidad": modalidad, "modelo": modelo, "motor": motor,
        "fecha": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(marca)) if marca else None,
        "paso": meta.get("paso"), "aplazado": aplazado if isinstance(aplazado, str) else None,
        "hijos": len(meta.get("hijos") or []),
        "error": meta.get("error"),
    }


def historial_benchmark(*, modelo=None, motor=None, limite=50, leer=None, trabajos_mod=None) -> dict:
    """`benchmark-historial --json`: medidas de `benchmark-ejecutar` y jobs de
    todas las modalidades.

    Las ejecuciones son la medida de texto de `benchmark-ejecutar`; `trabajos`
    es el registro común filtrado a benchmarks y generaciones, para que el
    historial no esconda los fallidos, cancelados ni las modalidades multimedia.
    """
    from . import medidas as _medidas
    from . import trabajos as _trabajos
    if modelo is not None and not ID_MODELO.fullmatch(str(modelo)):
        raise ValueError("modelo no válido")
    if motor is not None and not ID_MOTOR.fullmatch(str(motor)):
        raise ValueError("motor no válido")
    if isinstance(limite, bool) or not isinstance(limite, int) or not 1 <= limite <= 200:
        raise ValueError("limite: entero entre 1 y 200")
    filas = [f for f in (leer or _medidas.leer)() if f.get("tipo") == "ejecucion"
             and (modelo is None or f.get("modelo") == modelo) and (motor is None or f.get("motor") == motor)]
    ejecuciones = []
    for f in reversed(filas[-limite:] if len(filas) > limite else filas):
        termico = f.get("estado_termico") or {}
        ejecuciones.append({
            "job_id": f.get("job_id"), "fecha": f.get("fecha"), "estado": f.get("estado"), "modelo": f.get("modelo"),
            "motor": f.get("motor"), "version": f.get("version_motor"), "revision": f.get("revision"),
            "cuantizacion": f.get("cuantizacion"), "contexto": f.get("contexto"), "perfil": f.get("perfil"),
            "longitudes_prompt": f.get("longitudes_prompt"), "profundidades_generacion": f.get("profundidades_generacion"),
            "chip": f.get("chip"), "ram_gib": f.get("ram_gib"), "macos": f.get("macos"),
            "concurrente": f.get("concurrente_pedido"),
            "cache": "mixta" if "prefill" in (f.get("medidas_pedidas") or []) else "fria",
            "estado_termico": {"inicio": termico.get("inicio"), "fin": termico.get("fin")},
            "duracion_s": f.get("duracion_s"), "medidas_pedidas": f.get("medidas_pedidas") or [],
            "medidas_registradas": f.get("medidas_registradas") or [],
            "resultado": f.get("resultado") or dict(RESULTADO_VACIO), "aplazado": f.get("aplazado"),
            "error": f.get("error")})
    trabajos = [t for t in (trabajos_mod or _trabajos).listar() if _en_historial(t)]
    trabajos.sort(key=lambda t: float(t.get("actualizado") or t.get("creado") or 0), reverse=True)
    return {"version_contrato": VERSION_CONTRATO, "ejecuciones": ejecuciones,
            "trabajos": [_trabajo_historial(t) for t in trabajos[:limite]], "total": len(filas),
            "total_trabajos": len(trabajos),
            "nota_cache": "cache «mixta»: el prefill mide en frío (nonce nuevo), en caliente y en incremental; el "
                          "detalle por fila está en la entrada «prefill» de medidas", "error": None}


def _correr_benchmark(sal, meta, tm, jid, d, datos, avanzar, comprobar):
    from . import medidas as _medidas

    b = dict(meta.get("benchmark") or {})
    ident, motor, pedidas = b.get("modelo"), b.get("motor"), list(b.get("medidas") or [])
    sal["benchmark"] = b
    sal["aplazado"] = None
    comprobar()
    if motor in MOTORES_EXCLUSIVOS:
        motivo = d.cargados()
        if motivo:
            _aplazar_benchmark(sal, meta, f"{motor} solo se mide sin nada cargado ({motivo})")
            return
    avanzar(0, len(pedidas), fase="midiendo")
    medir_e1 = bool({"ttft", "decode"} & set(pedidas))
    spec = (d.catalogo() or {}).get(ident) or {}
    perfil = b.get("perfil") or "completo"
    longitudes = b.get("longitudes_prompt") or (LONGITUDES_RAPIDO if perfil == "rapido" else None)
    profundidades = b.get("profundidades_generacion")
    contexto = b.get("contexto") or spec.get("contexto")
    # Lo que identifica la ejecución en medidas.jsonl (historial persistente). El contexto del servidor de prueba es
    # el elegido o el del catálogo; sin él, la calibración del relleno no podía descartar lo que no cabe.
    extra = {"job_id": jid, "perfil": perfil, "revision": revision_de(spec), "cuantizacion": cuantizacion_de(spec),
             "estado_termico": _medidas.estado_termico(), **hardware_benchmark()}
    kw = {"concurrente": True} if b.get("concurrente") else {}
    extra["concurrente_pedido"] = bool(b.get("concurrente"))
    if longitudes or profundidades or perfil == "rapido" or contexto:
        kw.update({"longitudes": tuple(longitudes) if longitudes else None,
                   "profundidades": tuple(profundidades) if profundidades else None,
                   "repeticiones": 1 if perfil == "rapido" else 3, "extra": extra, "contexto": contexto})
    else:
        kw["extra"] = extra
    inicio = time.time()
    ejecucion = {"tipo": "ejecucion", "job_id": jid, "modelo": ident, "motor": motor, "perfil": perfil,
                 "medidas_pedidas": pedidas, "longitudes_prompt": b.get("longitudes_prompt"),
                 "profundidades_generacion": profundidades, "contexto": contexto, **{k: extra[k] for k in
                                                                                       ("revision", "cuantizacion",
                                                                                        "concurrente_pedido", "chip",
                                                                                        "ram_gib", "macos")}}
    try:
        entradas = d.medir(ident, motor, largo=False, greedy=False, prefill="prefill" in pedidas,
                           decode=bool(profundidades), memoria="memoria" in pedidas,
                           saltar=frozenset() if medir_e1 else frozenset({"benchmark"}), **kw)
    except _medidas.Aplazada as e:
        comprobar()   # si fue la cancelación la que paró el servidor de prueba, manda la cancelación
        _aplazar_benchmark(sal, meta, e)
        _registrar_ejecucion(d, ejecucion, inicio, extra, estado="aplazado", aplazado=sal.get("aplazado"))
        return
    except Exception as e:
        comprobar()
        _registrar_ejecucion(d, ejecucion, inicio, extra, estado="fallido",
                             error={"codigo": "ejecucion", "mensaje": type(e).__name__})
        raise
    comprobar()
    entradas = [e for e in entradas or [] if isinstance(e, dict)]
    sal["resultado"] = meta["resultado"] = _resultado_benchmark(entradas, pedidas)
    sal["medidas_registradas"] = meta["medidas_registradas"] = [e.get("tipo") for e in entradas]
    _registrar_ejecucion(d, ejecucion, inicio, extra, estado="completado", resultado=sal["resultado"],
                         medidas_registradas=sal["medidas_registradas"],
                         version_motor=next((e.get("version_motor") for e in entradas if e.get("version_motor")), None))
    avanzar(len(pedidas), len(pedidas), fase="registrado")
    sal["estado"] = "completado"


CORREDORES = {
    "verificar_modelo": _correr_verificar,
    "refrescar_recomendaciones": _correr_refrescar,
    "probar_pendientes": _correr_pendientes,
    "benchmark": _correr_benchmark,
    "verificar_duplicados": _correr_duplicados,
}
UNIDADES = {
    "verificar_modelo": "bytes",
    "refrescar_recomendaciones": "llamadas",
    "probar_pendientes": "modelos",
    "benchmark": "medidas",
    "verificar_duplicados": "bytes",
}


def _cancelable(meta, sal) -> bool:
    if str(meta.get("fase") or "") in FASE_NO_CANCELABLE:
        return False
    return sal.get("estado") not in ("completado", "fallido", "cancelado", "cancelando")


def iniciar(datos, *, deps=None, trabajos_mod=None) -> dict:
    """Acepta, registra y lanza el hijo controlado; devuelve el `job_id` sin esperar al resultado."""
    from . import trabajos

    tm = trabajos_mod or trabajos
    d = deps or Deps()
    tipo = datos.get("tipo") if isinstance(datos, dict) else None
    incluir_radar_loras = isinstance(datos, dict) and datos.get("incluir_radar_loras") is True
    sal = _salida(tipo, incluir_radar_loras=incluir_radar_loras)
    if (
        not isinstance(datos, dict)
        or datos.get("version_contrato") != VERSION_CONTRATO
        or tipo not in TIPOS
    ):
        sal["error"] = {
            "codigo": "entrada",
            "mensaje": "tipo o versión de contrato no permitidos",
        }
        return sal
    if tipo == "verificar_modelo" and not ID_MODELO.fullmatch(
        str(datos.get("modelo_id") or "")
    ):
        sal["error"] = {"codigo": "entrada", "mensaje": "falta un modelo_id válido"}
        return sal
    benchmark = None
    if tipo == "benchmark":
        modelo = datos.get("modelo_id") or datos.get("modelo")
        motor = datos.get("motor")
        pedidas = datos.get("medidas") if datos.get("medidas") is not None else list(MEDIDAS_BENCHMARK)
        if not ID_MODELO.fullmatch(str(modelo or "")) or not ID_MOTOR.fullmatch(str(motor or "")):
            sal["error"] = {"codigo": "entrada", "mensaje": "faltan un modelo y un motor válidos"}
            return sal
        if (not isinstance(pedidas, list) or not pedidas
                or any(not isinstance(x, str) or x not in MEDIDAS_BENCHMARK for x in pedidas)):
            sal["error"] = {"codigo": "entrada", "mensaje": "medidas: lista de ttft, prefill, decode o memoria"}
            return sal
        pedidas = [x for x in MEDIDAS_BENCHMARK if x in pedidas]
        spec = (d.catalogo() or {}).get(modelo)
        if not isinstance(spec, dict):
            sal["error"] = {"codigo": "modelo", "mensaje": "el modelo no está en el catálogo"}
            return sal
        if motor != spec.get("motor") and motor not in (spec.get("motores") or {}):
            sal["error"] = {"codigo": "motor", "mensaje": "ese modelo no tiene ese motor"}
            return sal
        if _benchmark_vivo(tm):   # respuesta rápida; la comprobación que manda va dentro del cerrojo
            sal["error"] = {"codigo": "ocupado", "mensaje": "ya hay un benchmark en marcha (cola de uno)"}
            return sal
        try:
            opciones = _opciones_benchmark(datos)
        except ValueError as e:
            sal["error"] = {"codigo": "entrada", "mensaje": str(e)}
            return sal
        benchmark = {"modelo": modelo, "motor": motor, "medidas": pedidas, **opciones}
        hv = huella_benchmark(modelo, motor, pedidas, opciones)
        conf = datos.get("confirmacion") or {}
        sal["confirmacion"] = {"requerida": True, "huella": hv, "confirmado": False}
        sal["efectos"] = list(EFECTOS_BENCHMARK)
        sal["benchmark"] = dict(benchmark)
        try:
            sal["prevision"] = d.prevision(modelo, motor, pedidas, opciones, spec)
        except Exception:   # noqa: BLE001  (la previsión nunca impide medir: sin dato, null)
            sal["prevision"] = dict(PREVISION_VACIA)
        if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != hv:
            sal["error"] = {"codigo": "confirmacion",
                            "mensaje": "confirme la carga temporal del modelo y la medida antes de empezar"}
            return sal
        from . import firmas
        if error_firma := firmas.verificar(conf, accion="benchmark.ejecutar", huella=hv):
            sal["error"] = error_firma
            return sal
        sal["confirmacion"]["confirmado"] = True
    meta_red = sal["red"]
    meta = {
        "fase": "aceptado",
        "progreso": dict(sal["progreso"]),
        "red": dict(meta_red),
        "lee_llavero": sal["lee_llavero"],
        "propagacion": dict(sal["propagacion"]),
        "datos": dict(datos),
    }
    if benchmark is not None:
        meta["prevision"] = sal.get("prevision")
        meta.update({"benchmark": benchmark, "huella": sal["confirmacion"]["huella"],
                     "confirmacion": dict(sal["confirmacion"]), "efectos": list(EFECTOS_BENCHMARK)})
    if tipo == "probar_pendientes":
        pendientes = dict(d.pendientes() or {})
        hv = huella_pendientes(pendientes)
        conf = datos.get("confirmacion") or {}
        sal["confirmacion"] = {"requerida": True, "huella": hv, "confirmado": False}
        sal["efectos"] = _efectos_pendientes()
        meta["efectos"] = _efectos_pendientes()
        sal["pendientes"] = sorted(str(k) for k in pendientes)
        sal["total_pendientes"] = len(pendientes)
        meta["pendientes"] = pendientes
        meta["huella"] = hv
        meta["total_pendientes"] = len(pendientes)
        if conf.get("confirmado") is not True or conf.get("huella") != hv:
            sal["error"] = {
                "codigo": "confirmacion",
                "mensaje": "confirme los efectos y la propagación antes de dar de alta",
            }
            return sal
        from . import firmas
        if error_firma := firmas.verificar(conf, accion="pendientes.probar", huella=hv):
            sal["error"] = error_firma
            return sal
        sal["confirmacion"]["confirmado"] = True
        meta["confirmacion"] = dict(sal["confirmacion"])
    jid = tm.nuevo_id()
    argv = [*rutas.orden_python("gestor_modelos.mantenimiento_app", "--job", jid)]
    meta["orden"] = argv
    # El hijo se bloquea en la misma cerradura: no puede actuar hasta que el registro
    # contenga PID e inicio. Todo el alta del trabajo ocurre bajo una sola posesión.
    with _cerrojo_trabajos():
        # La cola de uno se decide aquí, en el mismo cerrojo en que se registra el trabajo; fuera de él, dos
        # peticiones a la vez podían aceptarse las dos.
        if tipo == "benchmark" and _benchmark_vivo(tm):
            sal["error"] = {"codigo": "ocupado", "mensaje": "ya hay un benchmark en marcha (cola de uno)"}
            return sal
        proc = d.lanzador(argv)
        marca = _inicio_de(d, int(proc.pid))
        if marca is None:  # hijo recién creado, aún bloqueado: nunca queda sin control
            try:
                d.killpg(int(proc.pid), signal.SIGTERM)
            except OSError:
                pass
            sal["error"] = {
                "codigo": "control",
                "mensaje": "no se pudo registrar el inicio del hijo; no se ejecutó",
            }
            return sal
        tm.registrar(tipo, {**meta, "id": jid}, pid=int(proc.pid), inicio=marca)
        tm.iniciar(jid, pid=int(proc.pid), inicio=marca)
    sal["job_id"] = jid
    sal["estado"] = "aceptado"
    sal["cancelable"] = True
    sal["progreso"] = {"hechos": None, "total": None, "unidad": UNIDADES[tipo]}
    return sal


def _ejecutar_job(job_id, *, deps=None, trabajos_mod=None) -> dict:
    """Cuerpo del hijo controlado: lee la instantánea confirmada y publica cada avance."""
    import threading

    from . import trabajos

    tm = trabajos_mod or trabajos
    d = deps or Deps()
    jid = str(job_id)
    with d.barrera():  # el padre suelta la cerradura solo tras registrar PID e inicio
        t = tm.leer(jid) or {}
        if (
            not t
            or t.get("tipo") not in TIPOS
            or t.get("pid") is None
            or t.get("inicio") is None
        ):
            return _salida(
                job_id=jid,
                estado="fallido",
                error={
                    "codigo": "control",
                    "mensaje": "el trabajo no tiene PID e inicio registrados; no se ejecuta",
                },
            )
    meta = dict(t.get("meta") or {})
    tipo = t["tipo"]
    datos = meta.get("datos") or {}
    campos = {
        "job_id": jid,
        "progreso": meta.get("progreso")
        or {"hechos": None, "total": None, "unidad": None},
    }
    if isinstance(meta.get("red"), dict):
        campos["red"] = meta["red"]
    if isinstance(meta.get("propagacion"), dict):
        campos["propagacion"] = meta["propagacion"]
    sal = _salida(tipo, "ejecutando", **campos)
    for clave in ("confirmacion", "efectos", "pendientes", "total_pendientes"):
        if clave in meta:
            sal[clave] = meta[clave]
    señal, parar = threading.Event(), threading.Event()
    anterior = signal.getsignal(signal.SIGTERM)

    def al_terminar(signum, _frame):
        señal.set()

    def comprobar():
        actual = tm.leer(jid) or {}
        if actual.get("estado") in ("cancelando", "cancelado") or (
            actual.get("meta") or {}
        ).get("cancelacion_solicitada"):
            raise Cancelada()
        _comprobar(tm, jid, señal)

    avanzar = _avanzar(tm, jid, meta, sal, UNIDADES[tipo])
    vigilante = threading.Thread(
        target=_vigilar_prueba, args=(tm, jid, d, parar), daemon=True
    )
    vigilante.start()
    try:
        try:
            signal.signal(signal.SIGTERM, al_terminar)
        except (ValueError, OSError):
            pass
        CORREDORES[tipo](sal, meta, tm, jid, d, datos, avanzar, comprobar)
        publicado = dict((tm.leer(jid) or {}).get("meta") or {})
        meta.update(
            publicado
        )  # la cancelación pudo pedirse desde otro proceso durante la escritura
        if meta.get("cancelacion_diferida"):
            _detener_prueba_motor(tm, jid, d)
            meta["cancelacion_aplicada"] = True
            tm.actualizar(jid, estado="cancelado", meta=dict(meta))
            sal["estado"] = "cancelado"
            sal["error"] = {
                "codigo": "cancelado",
                "mensaje": "cancelación aplicada tras la escritura atómica",
            }
        elif sal["estado"] == "completado":
            tm.actualizar(jid, estado="completado", meta=dict(meta))
        elif sal["estado"] == "fallido" and sal.get("error"):
            meta["error"] = dict(sal["error"])
            tm.actualizar(jid, estado="fallido", meta=dict(meta))
    except Cancelada:
        _detener_prueba_motor(tm, jid, d)
        tm.actualizar(jid, estado="cancelado", meta=dict(meta))
        sal["estado"] = "cancelado"
        sal["error"] = {
            "codigo": "cancelado",
            "mensaje": "cancelación segura antes de continuar",
        }
    except Exception as e:
        # El tipo de la excepción (nunca su texto, que podría llevar rutas o datos) deja el fallo diagnosticable.
        sal["estado"] = "fallido"
        sal["error"] = {
            "codigo": "ejecucion",
            "mensaje": f"el trabajo no se pudo completar ({type(e).__name__})",
        }
        meta["error"] = dict(sal["error"])
        tm.actualizar(jid, estado="fallido", meta=dict(meta))
    finally:
        parar.set()
        vigilante.join(timeout=2)
        try:
            signal.signal(signal.SIGTERM, anterior)
        except (ValueError, OSError):
            pass
    sal["cancelable"] = False
    return sal


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    """Traduce el registro común al contrato `trabajo`; `None` si no es un trabajo."""
    from . import trabajos

    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") not in TIPOS:
        return None
    meta = t.get("meta") or {}
    if t.get("estado") == "cancelando":
        t = tm.confirmar_cancelacion(str(job_id), esperar=0) or t
    mapa = {
        "preparado": "aceptado",
        # El vocabulario de `estado` es cerrado; la fase interna va en `paso` (la suite de conformidad de la app vio
        # «leyendo <ruta>» como estado).
        "en_curso": "ejecutando",
        "cancelando": "cancelando",
        "cancelado": "cancelado",
        "completado": "completado",
        "fallido": "fallido",
        "hecho": "completado",
    }
    actual = mapa.get(t.get("estado"), "ejecutando")
    error = meta.get("error")
    if t.get("estado") == "en_curso" and not tm.vivo(t):
        # El proceso del trabajo ya no existe y no dejó resultado: no se presenta como si siguiera.
        actual = "fallido"
        error = error or {"codigo": "trabajador", "mensaje": "el proceso del trabajo terminó sin registrar su resultado"}
    campos = {
        "job_id": str(job_id),
        "error": error,
        "progreso": meta.get("progreso")
        or {"hechos": None, "total": None, "unidad": None},
    }
    if isinstance(meta.get("red"), dict):
        campos["red"] = meta["red"]
    if isinstance(meta.get("propagacion"), dict):
        campos["propagacion"] = meta["propagacion"]
    sal = _salida(t.get("tipo"), actual, **campos)
    sal["paso"] = meta.get("fase") if t.get("estado") == "en_curso" else sal.get("paso")
    if "lee_llavero" in meta:
        sal["lee_llavero"] = bool(meta["lee_llavero"])
    sal["cancelable"] = _cancelable(meta, sal)
    for clave in (
        "verificacion",
        "refresco",
        "altas",
        "aplazadas",
        "aplazadas_detalle",
        "reintento",
        "benchmark",
        "duplicados",
        "resultado",
        "aplazado",
        "medidas_registradas",
        "confirmacion",
        "efectos",
        "pendientes",
        "total_pendientes",
    ):
        if clave in meta:
            sal[clave] = meta[clave]
        elif clave in t:
            sal[clave] = t[clave]
    if t.get("tipo") == "benchmark":   # Claves siempre presentes, también en curso
        sal.setdefault("benchmark", meta.get("benchmark"))
        sal["prevision"] = meta.get("prevision") or dict(PREVISION_VACIA)
        sal.setdefault("resultado", dict(RESULTADO_VACIO))
        sal.setdefault("aplazado", None)
        sal.setdefault("medidas_registradas", [])
    return sal


def cancelar(job_id, *, trabajos_mod=None, deps=None) -> dict | None:
    """Difiere la cancelación durante la escritura atómica y detiene la prueba de motor antes de señalizar."""
    from . import trabajos

    tm = trabajos_mod or trabajos
    d = deps or Deps()
    with _cerrojo_trabajos():
        sal = estado(job_id, trabajos_mod=tm)
        if sal is None:
            return None
        t = tm.leer(str(job_id)) or {}
        meta = dict(t.get("meta") or {})
        fase = str(meta.get("fase") or "")
        if fase in FASE_NO_CANCELABLE and sal["estado"] not in (
            "completado",
            "fallido",
            "cancelado",
        ):
            meta["cancelacion_diferida"] = True
            meta["error"] = {
                "codigo": "cancelacion_diferida",
                "mensaje": "se aplicará al terminar la escritura atómica del override",
            }
            tm.actualizar(str(job_id), meta=meta)
            return estado(job_id, trabajos_mod=tm)
        if not sal["cancelable"]:
            sal["error"] = {"codigo": "terminal", "mensaje": "el trabajo ya terminó"}
            return sal
        meta["cancelacion_solicitada"] = True
        tm.actualizar(str(job_id), meta=meta)
        motor_detenido = _detener_prueba_motor(tm, str(job_id), d)
        if motor_detenido:
            # El grupo de prueba cerró: el hijo termina de forma cooperativa sin señalizar su grupo.
            actual = dict((tm.leer(str(job_id)) or {}).get("meta") or {})
            tm.actualizar(str(job_id), estado="cancelando", meta=actual)
        elif (tm.leer(str(job_id)) or {}).get("estado") not in (
            "cancelando",
            "cancelado",
        ):
            tm.cancelar(
                str(job_id)
            )  # valida PID/inicio antes de killpg al grupo del hijo
        return estado(job_id, trabajos_mod=tm)


if __name__ == "__main__":
    import argparse

    analizador = argparse.ArgumentParser(
        description="Trabajador controlado por el registro común"
    )
    analizador.add_argument("--job", required=True)
    argumentos = analizador.parse_args()
    resultado = _ejecutar_job(argumentos.job)
    print(
        json.dumps(
            {"job_id": argumentos.job, "estado": resultado["estado"]},
            ensure_ascii=False,
        )
    )


__all__ = [
    "VERSION_CONTRATO",
    "TIPOS",
    "Cancelada",
    "Deps",
    "huella_pendientes",
    "iniciar",
    "estado",
    "cancelar",
]
