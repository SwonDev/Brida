"""Estado del sistema para la app, sin secretos y sin efectos colaterales.

Solo lectura de fuentes locales acotadas; las únicas escrituras son `cuenta vincular`/`desvincular`,
que delegan en `credenciales` (nunca devuelven ni registran el token). Todas las fuentes se pueden
inyectar para que las pruebas no red, no abran puertos ni toquen el Llavero real.
"""

from __future__ import annotations

import datetime as _dt
import json
import os
import re
import time as _time

from . import (
    avisos_seguridad, credenciales, idioma, idioma_frases, motores as _motores, motores_situacion, procedencia,
    procesos as _proc, rutas, sucesos, util,
)
from .almacenamiento_config import inaccesible as _inaccesible

VERSION = 1
PROVEEDORES = ("hf", "civitai")
# Aviso de rendimiento por falta de memoria (MOTOR-SUSHI). Se muestra en la ficha del motor cuando el
# presupuesto dinámico (RAM disponible − 20 % de esa misma memoria) no llega al óptimo declarado por el
# modelo. «Libera» es descargar un modelo de la memoria, como en el resto del gestor; no es una descarga de red.
TEXTO_AVISO_MEMORIA = "Rinde mejor con más memoria libre: libera otros modelos"
_CAMPOS_CUENTA = ("vinculada", "usuario", "fecha")


def _iso() -> str:
    return _dt.datetime.now(_dt.timezone.utc).isoformat(timespec="seconds")


def _texto_o_none(valor) -> str | None:
    return (
        str(valor)
        if isinstance(valor, (str, int, float)) and str(valor).strip()
        else None
    )


def _aviso_memoria(
    ident: str,
    catalogo: dict,
    *,
    disponible_gib: float | None = None,
) -> str | None:
    """Aviso si el presupuesto dinámico del motor no llega a la memoria óptima de sus modelos instalados.

    Solo cuenta modelos con `memoria_optima_gib` cuyo pack (`ruta`) existe en disco: avisar de un modelo que no
    está instalado sería ruido. Sin medida de memoria no se inventa el aviso. El presupuesto sale de la MISMA
    función que usa el lanzador (`lanzador_sushi.presupuesto_ssd_gb`), para que el aviso y el arranque no puedan
    divergir.
    """
    from . import lanzador_sushi

    modelos = [
        m
        for m in catalogo.values()
        if isinstance(m, dict)
        and m.get("motor") == ident
        and m.get("memoria_optima_gib")
        and not _inaccesible(os.path.expanduser(str(m.get("ruta") or "")))
        and os.path.isdir(os.path.expanduser(str(m.get("ruta") or "")))
    ]
    if not modelos:
        return None
    optimo = min(float(m["memoria_optima_gib"]) for m in modelos)
    if disponible_gib is None:
        datos = _proc.memoria_disponible()
        if not datos:
            return None
        disponible_gib = datos.get("disponible_gib")
    if disponible_gib is None:
        return None
    try:
        presupuesto = lanzador_sushi.presupuesto_ssd_gb(disponible_gib, minimo=0)
    except RuntimeError:
        return None
    return TEXTO_AVISO_MEMORIA if presupuesto < optimo else None


# ── Cuentas: estado HF/Civitai sin secretos ────────────────────────────────────────────────────────
def cuentas(*, estado=None, origen=None, respaldo=None, archivo=None) -> dict:
    """Espejo sanitizado de `credenciales.estado()`: presencia, usuario, fecha y origen de la clave.

    Devuelve **siempre una fila por proveedor conocido** (Hugging Face y Civitai), con su `origen`
    (`llavero`, `archivo` o `sin_clave`): la app muestra las dos filas con su estado en vez de un
    vacío general que ocultaría qué le falta a cada cuenta. Se descarta cualquier campo extra, de
    modo que un token escrito por error en `cuentas.json` nunca llega a la app.
    `respaldo_activo` y `archivo_secretos` solo viajan cuando el archivo de secretos aún puede
    entregar una clave: sin ese aviso, «Desvincular» parecería haber retirado una credencial activa.
    """
    datos = (estado or credenciales.estado)()
    salida = {"error": None}
    if not isinstance(datos, dict):
        return salida
    consultar_origen = origen or credenciales.origen
    consultar_respaldo = respaldo or credenciales.respaldo_activo
    ruta = archivo or credenciales.ruta_respaldo
    for proveedor in PROVEEDORES:
        entrada = datos.get(proveedor)
        if not isinstance(entrada, dict):
            entrada = {}
        de_donde = consultar_origen(proveedor)
        respaldo_vivo = bool(consultar_respaldo(proveedor)) or de_donde == "archivo"
        fila = {
            "vinculada": de_donde == "llavero",
            "usuario": _texto_o_none(entrada.get("usuario")),
            "fecha": _texto_o_none(entrada.get("fecha")),
            "origen": de_donde,
        }
        if respaldo_vivo:
            fila["respaldo_activo"] = True
            camino = str(ruta() or "")
            if camino:
                fila["archivo_secretos"] = camino
        salida[proveedor] = fila
    return salida


# ── Motores: versiones instaladas/disponibles del registro local ───────────────────────────────────
def _leer_versiones() -> dict:
    return util.leer_json(rutas.estado("versiones.json"), {}) or {}


def _leer_estados() -> dict:
    return util.leer_json(rutas.estado("estado.json"), {}) or {}


def _leer_instalados() -> dict:
    return util.leer_json(rutas.estado("motores-instalados.json"), {}) or {}


def _catalogo() -> dict:
    from . import estado

    return estado.catalogo()


def _decidible(ident: str, reg: dict, estado_local: dict) -> dict:
    """Lo que frena al motor y lo que la persona decidió, para su ficha. `version_segura` solo viaja mientras se usa
    una versión vetada por decisión suya."""
    segura = estado_local.get("version_segura") if _motores.activa_autorizada(ident) else None
    return {"frenos": _motores.frenos(ident, reg), "version_segura": _texto_o_none(segura)}


def _bloqueados() -> dict:
    from . import estado

    return estado._motores_bloqueados()


# Procedencia de cada instalación (aditivo): los mantenedores dejan un ORIGEN.txt en la carpeta de la versión (repo,
# commit o asset y su SHA-256 verificado); runtimes-locales, que lleva llama.cpp y mlx-serve, lo deja desde y además
# anota en su registro cada comprobación.
RAIZ_RUNTIMES = os.path.expanduser("~/AI/runtimes")
REGISTRO_RUNTIMES = rutas.ruta_propia_aislada("runtimes-locales.log")
_SHA256 = re.compile(r"\b[0-9a-f]{64}\b")
_LINEA_RUNTIMES = re.compile(
    r"^\[(?P<fecha>\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\] (?P<id>[\w.-]+): (?P<texto>.+)$"
)


def _leer_origen(spec: dict, instalada: str | None = None) -> str | None:
    """El ORIGEN.txt de la versión instalada: desde la carpeta del binario hacia arriba, sin salir de ~/AI/runtimes;
    si no hay enlace «actual» (un motor bloqueado), en la carpeta de la versión instalada."""
    binario = spec.get("binario")
    if not isinstance(binario, str) or "/" not in binario:
        return None
    if _inaccesible(RAIZ_RUNTIMES) or _inaccesible(os.path.dirname(os.path.expanduser(binario))):
        return None
    raiz = os.path.realpath(RAIZ_RUNTIMES)
    d = os.path.realpath(os.path.dirname(os.path.expanduser(binario)))
    candidatas = []
    for _ in range(5):
        if not d.startswith(raiz + os.sep):
            break
        candidatas.append(os.path.join(d, "ORIGEN.txt"))
        d = os.path.dirname(d)
    rel = os.path.relpath(
        os.path.expanduser(binario), os.path.expanduser(RAIZ_RUNTIMES)
    )
    if (
        instalada
        and not rel.startswith("..")
        and "/" not in instalada
        and ".." not in instalada
    ):
        candidatas.append(
            os.path.join(raiz, rel.split(os.sep, 1)[0], instalada, "ORIGEN.txt")
        )
    for ruta in candidatas:
        if os.path.isfile(ruta):
            try:
                with open(ruta, encoding="utf-8", errors="replace") as f:
                    return f.read(2000)
            except OSError:
                return None
    return None


def _leer_registro_runtimes() -> list[str]:
    try:
        with open(REGISTRO_RUNTIMES, "rb") as f:
            f.seek(max(0, os.path.getsize(REGISTRO_RUNTIMES) - 512 * 1024))
            return f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return []


def _comprobacion_runtimes(
    lineas: list[str], ident: str, instalada: str | None
) -> dict:
    """La última comprobación de runtimes-locales para `ident`: fecha, versión publicada y resultado."""
    for linea in reversed(lineas):
        m = _LINEA_RUNTIMES.match(linea)
        if not m or m["id"] != ident:
            continue
        texto = m["texto"].strip()
        publicada = None
        if al_dia := re.fullmatch(r"al día \((?P<v>[^)]+)\)", texto):
            publicada, texto = al_dia["v"], "al día"
        elif cambio := re.match(r"\S+ → (?P<v>\S+)", texto):
            publicada = cambio["v"]
        verificada = bool(instalada) and any(
            f"✔ {instalada} verificada" in l or f"✔ v{instalada} verificada" in l
            for l in lineas
        )
        return {
            "comprobado": m["fecha"],
            "publicada": publicada,
            "resultado": texto,
            "verificada": verificada,
        }
    return {}


def _sin_v(version: str | None) -> str:
    return (version or "").strip().lower().removeprefix("v")


def _pendiente(
    instalada: str | None, disponible: str | None, resultado: str | None
) -> bool | None:
    """Si hay una actualización por instalar. Con dos versiones que se pueden comparar deciden ellas: una lectura vieja de
    lo publicado no convierte en novedad algo anterior a lo instalado. Si no, el veredicto del propio mantenedor."""
    if (posterior := _motores.es_posterior(disponible, instalada)) is not None:
        return posterior
    r = (resultado or "").lower()
    if "disponible" in r and not r.startswith("al día"):
        return True
    if r.startswith("al día"):
        return False
    if instalada and disponible:
        return _sin_v(instalada) != _sin_v(disponible)
    return None


def _canal(spec: dict, bloqueo: str | None) -> tuple[str, str | None]:
    """estable, experimental o bloqueado, con el motivo (un motor «sin probar todavía» sigue siendo experimental)."""
    if bloqueo and "sin probar" not in bloqueo:
        return "bloqueado", bloqueo
    if spec.get("experimental"):
        origen = spec.get("origen") if isinstance(spec.get("origen"), dict) else {}
        fijado = (
            f"commit fijado {str(origen['commit'])[:7]}"
            + (f" de la rama {origen['rama']}" if origen.get("rama") else "")
        ) if origen.get("commit") else None
        return "experimental", "; ".join(
            x for x in (bloqueo, fijado) if x
        ) or "experimental"
    return "estable", bloqueo


def _motivo_fijacion(spec: dict) -> str | None:
    """Por qué el motor se queda en una versión, o None si sigue la última; un registro mal escrito no tumba la vista."""
    try:
        return _motores.motivo_fijacion(spec)
    except _motores.SinMotor:
        return None


def _modelos_en_version_anterior(ident: str, spec: dict, cat: dict) -> list[str]:
    """Modelos que siguen con la compilación que había antes de que el registro instalara el motor."""
    if not spec.get("conserva_compilacion") or not spec.get("binario_legado"):
        return []
    raiz = _motores.ruta_registro(str(spec["binario_legado"]).split("/actual/")[0]) + os.sep
    nombres = []
    for mid, modelo in cat.items():
        if not isinstance(modelo, dict):
            continue
        variantes = modelo.get("motores") if isinstance(modelo.get("motores"), dict) else {}
        suyo = variantes.get(ident) or (modelo if modelo.get("motor") == ident else {})
        if os.path.expanduser(str(suyo.get("binario") or "")).startswith(raiz):
            nombres.append(str(modelo.get("nombre") or mid))
    return sorted(nombres)


def version_runtime(spec: dict) -> str | None:
    """Versión del RUNTIME de un motor de servicio, según `version_desde` del registro: el `dist-info` del paquete en
    su entorno, el `runtime` de su lock («laya-mlx==0.8.1» → 0.8.1) o el destino de su enlace «actual»."""
    import glob
    import json as _json
    import re as _re

    v = spec.get("version_desde") or {}
    try:
        # Cada fuente se mira solo si su almacenamiento responde; si no, la versión es desconocida.
        if v.get("dist_info"):
            patron = os.path.expanduser(v["dist_info"])
            if _inaccesible(os.path.dirname(_re.split(r"[*?\[]", patron, maxsplit=1)[0]) or "/"):
                return None
            for sitio in sorted(glob.glob(patron)):
                for nombre in os.listdir(sitio):
                    m = _re.fullmatch(
                        rf"{_re.escape(v['paquete'])}-([0-9][0-9A-Za-z.+-]*)\.dist-info",
                        nombre,
                    )
                    if m:
                        return m.group(1)
        if v.get("lock"):
            if _inaccesible(os.path.expanduser(v["lock"])):
                return None
            with open(os.path.expanduser(v["lock"]), encoding="utf-8") as f:
                texto = str(_json.load(f).get(v.get("clave") or "runtime") or "")
            return texto.split("==", 1)[1] if "==" in texto else (texto or None)
        # El enlace admite «~» y «{runtimes_dedicados}», como el resto de rutas del registro.
        enlace = _motores.ruta_registro(v["enlace"]) if v.get("enlace") else ""
        if enlace and _inaccesible(enlace, seguir_final=False):
            return None
        if enlace and os.path.islink(enlace):
            return os.path.basename(os.readlink(enlace).rstrip("/")) or None
    except (OSError, ValueError, IndexError):
        return None
    return None


def con_version_instalada(texto: str | None, spec: dict) -> str | None:
    """El texto del registro con la versión instalada leída del runtime (`version_desde`). Nunca una cifra
    fija del registro; sin runtime legible, el texto va tal cual."""
    version = version_runtime(spec) if texto else None
    return f"{texto} (versión instalada: {version})" if version else texto


CARPETAS_DE_MODELO = (
    "checkpoints",
    "diffusion_models",
    "upscale_models",
    "huggingface",
)
MODALIDADES_GENERACION = ("imagen", "video", "audio_voz", "musica", "3d")


def _plantillas_por_referencia() -> dict:
    """Referencia «id@vN» → plantilla, solo lectura (35 ficheros JSON como mucho)."""
    try:
        from . import generar

        return {f"{p['id']}@v{p['version']}": p for p in generar.plantillas().values()}
    except Exception:  # noqa: BLE001  (los modelos nunca fallan por no poder leer plantillas)
        return {}


def _modalidades_declaradas(recurso: dict, plantillas: dict) -> list[str]:
    """Modalidades que el backend declara para un recurso: el `tipo` de cada plantilla que lo usa, en orden."""
    vistas = []
    for referencia in recurso.get("plantillas") or []:
        tipo = (plantillas.get(referencia) or {}).get("tipo")
        if tipo in MODALIDADES_GENERACION and tipo not in vistas:
            vistas.append(tipo)
    return vistas


def _memoria_prevista_gib(recurso: dict) -> float | None:
    """Memoria que estima la puerta del Estudio para ejecutar el modelo con sus componentes."""
    bytes_ = (recurso.get("requisitos") or {}).get("memoria_estimada_bytes")
    return (
        round(bytes_ / 1073741824, 2)
        if isinstance(bytes_, (int, float)) and bytes_ > 0
        else None
    )


def modelos_instalados_de(
    ident: str, spec: dict, catalogo: dict, *, recursos=None, plantillas=None
) -> list[dict]:
    """Los modelos INSTALADOS que usa cada motor, sin red ni carga:
    - chat: el catálogo (motor elegido o alternativo), con `vision` declarada;
    - generación (cualquier motor): el inventario de `generar`, con la modalidad que declaran sus plantillas;
    - servicios: su modelo declarado, si está en disco;
    - runtimes con pesos propios: los modelos de su lista cerrada, si están en disco. Tener el motor no es tenerlos.
    Un modelo del catálogo sale aunque falten sus pesos, con `instalado: false`: la persona lo dio de alta.
    Cada fila lleva `modalidad` (la principal), `modalidades` (todas las declaradas) y el `repo` de sus pesos."""
    from . import generar, pesos_presentes
    from .recomendaciones import repo_de

    filas = []
    for mid, mspec in sorted(catalogo.items()):
        if isinstance(mspec, dict) and (
            mspec.get("motor") == ident or ident in (mspec.get("motores") or [])
        ):
            vision = bool(mspec.get("vision"))
            filas.append(
                {
                    "id": mid,
                    "nombre": mspec.get("nombre") or mid,
                    "modalidad": "texto",
                    "modalidades": ["texto"] + (["multimodal"] if vision else []),
                    "vision": vision,
                    "repo": repo_de(mspec),
                    "fuente": "catalogo",
                    "instalado": pesos_presentes.del_catalogo(mspec),
                }
            )
    por_ref = plantillas if plantillas is not None else _plantillas_por_referencia()
    try:
        for r in recursos if recursos is not None else generar.recursos():
            if r.get("motor") != ident or r.get("carpeta") not in CARPETAS_DE_MODELO:
                continue
            if "plantillas" in r:
                modalidades = _modalidades_declaradas(r, por_ref)
                if not modalidades:
                    # Pieza de otra plantilla (VAE, codificador, modelo de ruido bajo): no es un modelo suelto.
                    continue
            else:
                # Inventario sin enriquecer (pruebas y llamadas antiguas): la familia era la única pista.
                modalidades = ["video"] if r.get("familia") == "h3" else ["imagen"]
            filas.append(
                {
                    "id": r["id"],
                    "nombre": r["nombre"],
                    "modalidad": modalidades[0],
                    "modalidades": modalidades,
                    "familia": r.get("familia"),
                    "repo": generar.repo_de_recurso(r),
                    "fuente": "inventario",
                    "bytes": r.get("bytes"),
                    "memoria_gib": _memoria_prevista_gib(r),
                }
            )
    except Exception:  # noqa: BLE001
        pass
    if spec.get("gestion") == "servicio" and spec.get("modelo"):
        mod = spec["modelo"]
        if _motores.instalado(ident) and pesos_presentes.del_servicio(mod):
            modalidad = (spec.get("modalidades") or [None])[0]
            filas.append(
                {
                    "id": mod["id"],
                    "nombre": mod.get("nombre") or mod.get("repo") or mod["id"],
                    "modalidad": modalidad,
                    "modalidades": [modalidad] if modalidad else [],
                    "repo": mod.get("repo"),
                    "fuente": "servicio",
                }
            )
    if not filas and _motores.instalado(ident):
        # Runtimes que usan los modelos de su lista cerrada (IDOL para 3D, Haru para voz).
        bloques = {
            p.get("repo"): p for p in (spec.get("pesos") or []) if isinstance(p, dict)
        }
        for conocido in spec.get("modelos_conocidos") or []:
            if (
                isinstance(conocido, dict)
                and conocido.get("repo") in bloques
                and pesos_presentes.del_bloque(bloques[conocido["repo"]])
            ):
                modalidad = conocido.get("modalidad")
                filas.append(
                    {
                        "id": conocido["id"],
                        "nombre": conocido.get("nombre") or conocido["id"],
                        "modalidad": modalidad,
                        "modalidades": [modalidad] if modalidad else [],
                        "familia": None,
                        "repo": conocido.get("repo"),
                        "fuente": "motor",
                        "bytes": None,
                        "memoria_gib": None,
                    }
                )
    return filas


def _proceso_del_servicio(srv: dict) -> int | None:
    """El proceso que atiende un servicio: quien escucha en su puerto o tiene abierto su socket. 0 si no hay ninguno y `None`
    si no se puede saber."""
    from urllib.parse import urlsplit

    from . import procesos

    if srv.get("url"):
        puerto = urlsplit(srv["url"]).port
        pids = procesos.oyentes(puerto) if puerto else []
        return None if pids is None else next(iter(pids), 0)
    ruta = os.path.expanduser(srv.get("socket") or "")
    return procesos.dueno_del_socket(ruta) if ruta else 0


def _memoria_del_servicio(pid: int) -> float | None:
    """Lo que ocupa con todo lo que ha arrancado: el modelo suele estar en un hijo suyo."""
    from . import procesos

    return procesos.huella_arbol_gib(pid)


def modelos_servicio(
    *, registro=None, pedir=None, catalogo=None, recursos=None, plantillas=None,
    proceso=_proceso_del_servicio, medir=_memoria_del_servicio
) -> list[dict]:
    """Los modelos INSTALADOS del inventario, con la modalidad que declara el backend.

    Antes solo se publicaban los dos motores de gestión «servicio» (EmbeddingGemma 2 y
    Laya), de modo que las filas de uso de los modelos de chat no tenían modalidad
    declarada y los recuentos de la app salían a cero. Ahora se declaran todos los modelos
    del inventario (texto, multimodal, imagen, vídeo, voz, música, embeddings, decisión y
    3D) y se conserva la salud real de los servicios que la tienen. Solo lectura: la única
    petición de red es la salud en loopback (0,3 s), sin arrancar nada."""
    import json as _json
    import urllib.request

    from . import pesos_presentes

    reg = (registro or _motores.registro)()
    cat = (catalogo or _catalogo)()
    if recursos is None or plantillas is None:
        try:  # el mismo contrato enriquecido que usa `motores()` para el inventario
            from . import generar as _generar

            contrato = _generar.recursos_contrato()
            if recursos is None:
                recursos = contrato.get("recursos") or []
            if plantillas is None:
                plantillas = {
                    f"{p['id']}@v{p['version']}": p
                    for p in contrato.get("plantillas") or []
                }
        except Exception:  # noqa: BLE001  (un inventario sin plantillas nunca rompe el snapshot)
            recursos = recursos if recursos is not None else []
            plantillas = plantillas if plantillas is not None else {}

    por_modelo: dict = {}
    for ident, spec in sorted(reg.items()):
        if not isinstance(spec, dict):
            continue
        for declarado in modelos_instalados_de(
            ident, spec, cat, recursos=recursos, plantillas=plantillas
        ):
            mid = declarado["id"]
            modalidad = declarado.get("modalidad")
            fila = por_modelo.setdefault(
                mid,
                {
                    "id": mid,
                    "nombre": declarado.get("nombre") or mid,
                    "modalidad": modalidad,
                    "modalidades": list(
                        declarado.get("modalidades")
                        or ([modalidad] if modalidad else [])
                    ),
                    "subtipo": None,
                    "motor": ident,
                    "motores": [],
                    "repo": None,
                    "pesos": None,
                    "revision": None,
                    "dimension": None,
                    "instalado": declarado.get("instalado", True),
                    "activo": None,
                    "memoria_gib": None,
                    "servicio": None,
                    "fuente": declarado.get("fuente") or "inventario",
                },
            )
            fila["instalado"] = pesos_presentes.alguno(fila["instalado"], declarado.get("instalado", True))
            if ident not in fila["motores"]:
                fila["motores"].append(ident)
            fila["repo"] = fila["repo"] or declarado.get("repo")
            datos = cat.get(mid) if isinstance(cat.get(mid), dict) else None
            if datos:
                fila["pesos"] = fila["pesos"] or datos.get("pesos") or datos.get("ruta")
                elegido = datos.get("motor")
                if elegido in fila["motores"]:
                    fila["motor"] = elegido

    # Los servicios existentes además declaran subtipo, revisión y estado real.
    for ident, spec in sorted(reg.items()):
        if (
            not isinstance(spec, dict)
            or spec.get("gestion") != "servicio"
            or not spec.get("modelo")
        ):
            continue
        mod = spec["modelo"]
        modalidades = list(spec.get("modalidades") or [])
        fila = por_modelo.setdefault(
            mod["id"],
            {
                "id": mod["id"],
                "nombre": spec.get("nombre") or mod.get("repo") or mod["id"],
                "modalidad": (modalidades or [None])[0],
                "modalidades": modalidades,
                "subtipo": (spec.get("subtipos") or [None])[0],
                "motor": ident,
                "motores": [],
                "repo": mod.get("repo"),
                "pesos": mod.get("pesos") or mod.get("ruta"),
                "revision": None,
                "dimension": mod.get("dimension"),
                "instalado": False,
                "activo": None,
                "memoria_gib": None,
                "servicio": None,
                "fuente": "servicio-existente",
            },
        )
        if modalidades:
            fila["modalidad"], fila["modalidades"] = modalidades[0], modalidades
        if spec.get("subtipos"):
            fila["subtipo"] = spec["subtipos"][0]
        if ident not in fila["motores"]:
            fila["motores"].append(ident)
        fila["repo"] = fila["repo"] or mod.get("repo")
        fila["pesos"] = fila["pesos"] or mod.get("pesos") or mod.get("ruta")
        if mod.get("dimension"):
            fila["dimension"] = mod["dimension"]
        srv = spec.get("servicio") or {}
        if srv.get("url") and srv.get("salud"):
            fila["servicio"] = srv["url"]
            try:
                if pedir is not None:
                    datos = pedir(srv["url"] + srv["salud"])
                else:
                    with urllib.request.urlopen(
                        srv["url"] + srv["salud"], timeout=0.3
                    ) as r:
                        datos = _json.load(r)
                fila["activo"] = datos.get("status") == "ok"
                fila["revision"] = (
                    (datos.get("engine") or {}).get("worker") or {}
                ).get("revision")
            except Exception:  # noqa: BLE001
                fila["activo"] = False
        # Uno por socket se apaga solo al quedar en reposo: está en marcha mientras alguien lo tenga abierto.
        if fila["activo"] or srv.get("socket"):
            pid = proceso(srv)
            if srv.get("socket"):
                fila["activo"] = None if pid is None else pid > 0   # sin saberlo, ni encendido ni apagado
            fila["memoria_gib"] = medir(pid) if pid else None
        lock = os.path.expanduser(str(spec.get("bloqueo_lock") or ""))
        if lock and not _inaccesible(lock) and os.path.isfile(lock):
            try:
                with open(lock, encoding="utf-8") as f:
                    fila["revision"] = _json.load(f).get("revision") or fila["revision"]
            except (OSError, ValueError):
                pass
        # Uno en marcha los tiene, aunque los guarde donde Brida no mira. Con su disco sin contestar, no se sabe.
        fila["instalado"] = pesos_presentes.alguno(fila["instalado"], bool(fila["activo"]),
                                                   _motores.instalado(ident) and pesos_presentes.del_servicio(mod))
        # El motor de un servicio lo decide la preferencia declarada, no el orden
        # alfabético en que se recorrieron los motores que comparten el modelo.
        fila["motor"] = None

    for fila in por_modelo.values():
        elegido = fila.get("motor")
        orden = _motores.PREFERENCIA.get(fila.get("modalidad"), [])
        fila["motores"].sort(key=lambda m: orden.index(m) if m in orden else len(orden))
        fila["motor"] = (
            elegido
            if elegido in fila["motores"]
            else fila["motores"][0]
            if fila["motores"]
            else None
        )
        nombres = {
            "embeddinggemma-2": "EmbeddingGemma 2",
            "mistral-multimodal-embed-1b": "Mistral Multimodal Embed",
            "laya-multilingual": "Laya multilingual",
        }
        fila["nombre"] = nombres.get(fila["id"], fila["nombre"])
    return [por_modelo[mid] for mid in sorted(por_modelo)]


def estado_servicio(ident: str, spec: dict, *, pedir=None) -> tuple[str | None, str]:
    """(versión, estado) de un motor de gestión «servicio». No arranca nada."""
    import json as _json
    import urllib.request

    if not _motores.instalado(ident):
        # «No responde» no es «no instalado»: el usuario no debe ver (ni reinstalar) un motor que solo no responde.
        return None, ("su almacenamiento no responde" if _motores.sin_respuesta(ident) else "no instalado")
    version = version_runtime(spec)  # La del runtime, nunca el repo del modelo
    srv = spec.get("servicio") or {}
    if srv.get("url") and srv.get("salud"):
        try:
            if pedir is not None:
                datos = pedir(srv["url"] + srv["salud"])
            else:
                with urllib.request.urlopen(
                    srv["url"] + srv["salud"], timeout=0.5
                ) as r:
                    datos = _json.load(r)
            return version, (
                "activo" if datos.get("status") == "ok" else "instalado, sin salud"
            )
        except Exception:  # noqa: BLE001
            return version, "instalado, parado"
    return version, "instalado (se arranca bajo demanda)"


def _razon_legible(r):
    """Una razón como cadena: tolera el formato nuevo ({codigo, detalle}) y el viejo (cadena suelta)."""
    if isinstance(r, dict):
        codigo = str(r.get("codigo") or "").strip()
        detalle = str(r.get("detalle") or "").strip()
        if detalle and codigo:
            return f"{codigo}: {detalle}"
        return detalle or codigo or ""
    return str(r).strip() if r is not None else ""


def _entornos_mlx(lista) -> list:
    """Copia de los entornos de MLX con `razones` legibles como cadenas (lo que la app consume)."""
    salida = []
    for e in lista if isinstance(lista, list) else []:
        if not isinstance(e, dict):
            continue
        copia = dict(e)
        razones = e.get("razones")
        if isinstance(razones, list):
            copia["razones"] = [_razon_legible(r) for r in razones]
        elif razones is not None:
            copia["razones"] = [_razon_legible(razones)]
        salida.append(copia)
    return salida


def _resumen_mlx(leer_estado=None) -> dict:
    """MLX por entorno y mejoras seguidas, tal como lo dejó la última pasada de `mlx_entornos` (solo lectura)."""
    try:
        from . import mlx_entornos

        estado = (leer_estado or mlx_entornos.leer_estado)()
    except Exception:  # noqa: BLE001 — sin estado todavía, Brida muestra «sin datos»
        estado = {}
    if not isinstance(estado, dict):
        estado = {}
    return {
        "estado": estado.get("estado", "sin datos"),
        "generado": estado.get("generado"),
        "motivo": estado.get("motivo"),
        "entornos": _entornos_mlx(estado.get("entornos")),
        "mejoras": _entornos_mlx(estado.get("mejoras")),
    }


def _repone_su_mantenedor(ident: str, instalada: str | None, propia: bool) -> bool:
    """¿Es un motor que instala su propio actualizador y falta, o cuya versión es de la persona?"""
    from .instalar_motor import MANTENEDORES

    return ident in MANTENEDORES and (not instalada or propia)


def _desinstalacion(ident: str, spec: dict, instalada: str | None) -> dict:
    from . import desinstalar_motor

    fila = spec.get("desinstalado")
    motivo = desinstalar_motor.motivo_no_desinstalable(ident, spec) if instalada else None
    return {"desinstalable": bool(instalada) and motivo is None, "motivo_no_desinstalable": motivo,
            "desinstalado": {"fecha": fila.get("fecha"), "bytes": fila.get("bytes"), "estado": fila.get("estado")}
            if isinstance(fila, dict) else None}


def _en_marcha() -> dict[str, list[tuple[str, str]]]:
    """{motor: [(modelo encendido, versión con la que está corriendo)]}."""
    from . import convivencia
    salida: dict[str, list[tuple[str, str]]] = {}
    for modelo, carga in sorted(convivencia.vivas().items()):
        motor, version = (carga.get("configuracion") or {}).get("motor"), _proc.version_en_marcha(carga.get("pid"))
        # Un modelo puede ir con una compilación suya del mismo programa: su versión no dice nada de la del motor.
        if motor and version and _proc.carpeta_en_marcha(carga["pid"]) == os.path.basename(_motores.carpeta(motor)):
            salida.setdefault(motor, []).append((modelo, version))
    return salida


def motores(
    *,
    ahora=None,
    registro=None,
    versiones=None,
    estados=None,
    instalados=None,
    version_instalada=None,
    version_en_disco=None,
    programa=None,
    en_marcha=None,
    catalogo=None,
    bloqueados=None,
    leer_origen=None,
    registro_runtimes=None,
    resumen_mlx=None,
    disponible_gib=None,
    lmstudio=None,
) -> dict:
    """Inventario de motores. Solo lee ficheros locales; nunca consulta una release por red."""
    reg = (registro or _motores.registro)()
    ver = (versiones or _leer_versiones)()
    est = (estados or _leer_estados)()
    ins = (instalados or _leer_instalados)()
    vi = version_instalada or _motores.version_instalada
    ved = version_en_disco or _motores.version_en_disco
    # Con la versión puesta a mano no hay ningún motor de verdad que mirar.
    esta = programa or ((lambda _ident: "instalado") if version_instalada else _motores.estado_programa)
    corren = _en_marcha() if en_marcha is None else en_marcha
    cat = (catalogo or _catalogo)()
    blq = (bloqueados or _bloqueados)()
    origen_de = leer_origen or _leer_origen
    lineas_rt = (registro_runtimes or _leer_registro_runtimes)()
    try:  # El inventario enriquecido de `generar`, una sola vez para todos los motores
        from . import generar as _generar

        contrato = _generar.recursos_contrato()
        recursos_generar = contrato.get("recursos") or []
        plantillas_generar = {
            f"{p['id']}@v{p['version']}": p for p in contrato.get("plantillas") or []
        }
    except Exception:  # noqa: BLE001
        recursos_generar, plantillas_generar = [], {}
    lista = []
    for ident, spec in sorted(reg.items()):
        if not isinstance(spec, dict):
            continue
        estado_local = est.get(ident) if isinstance(est.get(ident), dict) else {}
        instalada = _texto_o_none(vi(ident)) or _texto_o_none(ver.get(ident))
        if (
            instalada and "/" in instalada
        ):  # algunos mantenedores apuntan a la carpeta de la versión
            instalada = os.path.basename(instalada.rstrip("/")) or instalada
        origen = spec.get("origen") if isinstance(spec.get("origen"), dict) else {}
        rt = (
            _comprobacion_runtimes(lineas_rt, ident, instalada)
            if origen.get("mantenedor") == "runtimes-locales"
            or spec.get("actualizador") == "runtimes-locales"
            else {}
        )
        resultado = _texto_o_none(estado_local.get("resultado")) or _texto_o_none(
            rt.get("resultado")
        )
        if spec.get("gestion") == "servicio":
            # Servicios que ya existen fuera del gestor (EmbeddingGemma 2, Laya). Versión y estado reales, sin
            # arrancarlos: la salud HTTP si la tienen (0,5 s como mucho) o, si no, que estén instalados.
            instalada, resultado = estado_servicio(ident, spec)
        if ident in _motores.SIN_FRENOS and (resultado or "").startswith("bloqueado"):
            resultado = None   # lo anotó una Brida anterior, que lo retenía
        if (spec.get("desinstalado") or {}).get("estado") in ("borrando", "desinstalado"):
            instalada = resultado = None   # lo que anotó su actualizador ya no vale
        disponible = _texto_o_none(estado_local.get("publicada")) or _texto_o_none(
            rt.get("publicada")
        )
        if not disponible and instalada and (resultado or "").startswith("al día"):
            disponible = (
                instalada  # el mantenedor acaba de comprobar que no hay nada más nuevo
            )
        texto_origen = origen_de(spec, instalada) if instalada else None
        sha_origen = _SHA256.search(texto_origen or "")
        if texto_origen:
            verificacion = " ".join(texto_origen.split())[:400]
        elif rt.get("verificada"):
            verificacion = (
                "huella comprobada al instalar (esta no se guardó; las de las versiones nuevas, sí)"
            )
        else:
            verificacion = None
        canal, canal_motivo = _canal(spec, blq.get(ident))
        compatibles = sorted(
            mid
            for mid, mspec in cat.items()
            if isinstance(mspec, dict)
            and (mspec.get("motor") == ident or ident in (mspec.get("motores") or []))
        )
        modelos = modelos_instalados_de(
            ident, spec, cat, recursos=recursos_generar, plantillas=plantillas_generar
        )
        if spec.get("gestion") != "servicio" and not compatibles and modelos:
            compatibles = sorted(m["id"] for m in modelos)
        propia = bool(procedencia.motivo_de(ident, reg))
        puede_instalar = _motores.instalable(ident, reg) or _repone_su_mantenedor(ident, instalada, propia)
        en_disco = None if instalada or spec.get("gestion") == "servicio" else ved(ident)
        pendiente = _pendiente(instalada, disponible, resultado) if instalada else None
        if _motores.es_posterior(instalada, disponible):   # lo publicado se leyó antes de instalar esta: ya no dice nada
            disponible = None
        situacion, porque = motores_situacion.de(instalada, en_disco, pendiente, resultado, esta(ident) if instalada else "")
        # Al actualizar un motor, lo que ya estaba encendido sigue con la versión que tenía.
        otras = [(m, v) for m, v in corren.get(ident, []) if instalada and v.lstrip("v") != instalada.rsplit("/", 1)[-1].lstrip("v")]
        if otras and situacion != motores_situacion.PROBLEMA:
            from .estado import nombre_dicho
            porque = idioma.texto("situacion_sigue_con", modelo=nombre_dicho(otras[0][0]), version=otras[0][1])
        lista.append(
            {
                "id": ident,
                "version_instalada": instalada,
                # Aditivo: lo que hay en su carpeta cuando ninguna versión está activa.
                "version_en_disco": en_disco,
                "version_disponible": disponible,
                "origen_oficial": _texto_o_none(
                    origen.get("repo") or origen.get("paquete")
                ),
                "sha256": (
                    _texto_o_none((ins.get(ident) or {}).get("sha256"))
                    if isinstance(ins.get(ident), dict)
                    else None
                )
                or (sha_origen.group(0) if sha_origen else None),
                "estado": resultado or ("instalado" if instalada else "no instalado"),
                # Aditivos: la situación en una palabra de una lista corta, y por qué. `estado` es para el registro.
                "situacion": situacion,
                "situacion_detalle": porque,
                "salud": _texto_o_none(spec.get("salud")) if instalada else None,
                "modelos_compatibles": compatibles,
                # Aditivo: qué modalidades sirve el motor (registro o, si no, su tipo).
                "modalidades": list(spec.get("modalidades") or _motores.MODALIDADES_POR_TIPO.get(spec.get("tipo"), [])),
                # Aditivos: qué clase de pieza es, sus ids anteriores y sus modelos.
                "tipo": spec.get("clase") or "motor",
                "alias": list(spec.get("alias") or []),
                "modelos": modelos,
                "modelos_conocidos": list(spec.get("modelos_conocidos") or []),
                # Aditivo: canal, procedencia y última comprobación del mantenedor.
                "canal": canal,
                "canal_motivo": canal_motivo,
                "motivo_fijacion": _motivo_fijacion(spec),
                # Aditivo: por qué se puede instalar pero todavía no sirve para conversar. Solo el motor que lo declara.
                **({"sin_servidor": motivo} if (motivo := _motores.sin_servidor(spec)) else {}),
                "modelos_en_version_anterior": _modelos_en_version_anterior(ident, spec, cat),
                # Aditivo: los modelos encendidos que aún van con otra versión de este motor, y con cuál.
                "siguen_con": [{"modelo": m, "version": v} for m, v in otras],
                "verificacion": verificacion,
                "comprobado": _texto_o_none(estado_local.get("comprobado"))
                or _texto_o_none(rt.get("comprobado")),
                # Estado de `modelos-servicios` con la versión leída del runtime; solo el motor que lo
                # declara.
                **({"estado_b21": con_version_instalada(_texto_o_none(spec.get("estado_b21")), spec)}
                   if spec.get("estado_b21") else {}),
                "actualizacion_pendiente": pendiente,
                # Aditivo: el gestor declara si puede instalar el motor; la app no ofrece una propuesta que el
                # backend vaya a rechazar. El motivo solo viaja cuando no se puede.
                "instalable": puede_instalar,
                "motivo_no_instalable": None
                if puede_instalar
                else _motores.motivo_no_instalable(ident, reg),
                # Aditivo: rendimiento previsto bajo por falta de memoria para los modelos instalados.
                "aviso_memoria": _aviso_memoria(ident, cat, disponible_gib=disponible_gib),
                # Aditivo: avisos OSV del entorno resuelto, anotados al instalar (motores-instalados.json);
                # visibles en la ficha del motor.
                "avisos_seguridad": avisos_seguridad.textos_avisos(
                    ins.get(ident) if isinstance(ins.get(ident), dict) else None,
                    ident=ident,
                    nombre=_texto_o_none(spec.get("nombre")) or ident,
                ),
                **_decidible(ident, reg, estado_local),
                # Aditivo: la versión en uso la puso la persona; Brida no la cambia si ella no lo pide.
                "version_propia": propia,
                # Aditivos: si la persona lo puede desinstalar, por qué no y, si lo desinstaló, cuándo y lo que ocupaba.
                **_desinstalacion(ident, spec, instalada),
            }
        )
    # LM Studio (Bionic) es un motor externo secundario soportado, no prioritario en Mac; el
    # recomendador puede elegirlo si supera a los demás. Solo aporta fila si está instalado;
    # si no, la lista queda como estaba. No arranca nada y no consulta nada fuera de
    # loopback.
    try:
        from . import lmstudio as _lmstudio

        detalle_lmstudio = lmstudio() if callable(lmstudio) else lmstudio
        if detalle_lmstudio is None:
            detalle_lmstudio = _lmstudio.estado(troncal=rutas.NVME)
        fila_lmstudio = _lmstudio.fila(detalle_lmstudio, ahora=(ahora or _iso)())
    except Exception:  # noqa: BLE001 — la detección externa nunca rompe el inventario
        fila_lmstudio = None
    if fila_lmstudio:
        lista.append(fila_lmstudio)
    return {
        "version_contrato": VERSION,
        "capturado": (ahora or _iso)(),
        "motores": lista,
        "mlx": (resumen_mlx or _resumen_mlx)(),
        "error": None,
    }


# ── Harnesses: instancias locales, PID validado, slots y procedencia ───────────────────────────────
_SUFIJOS = {"pid": ".pid", "socket": ".sock", "log": ".log"}


def _raices_conocidas() -> tuple[str, ...]:
    h = os.path.expanduser("~")
    return (
        os.path.join(h, ".minimax"),
        os.path.join(h, ".omp"),
        os.path.join(h, ".gentle-shell"),
        os.path.join(h, ".config", "modelos-locales"),
        rutas.ESTADO,
    )


def _validar_ruta(ruta, tipo: str, *, raices=None) -> str | None:
    """Canonicaliza contra raíces conocidas; nunca abre ni sigue una ruta arbitraria del JSON."""
    if not isinstance(ruta, str) or not os.path.isabs(ruta):
        return None
    sufijo = _SUFIJOS.get(tipo)
    if sufijo and not ruta.endswith(sufijo):
        return None
    raices = raices if raices is not None else _raices_conocidas()
    if _inaccesible(ruta):
        return None
    real = os.path.realpath(ruta)
    for raiz in raices:
        if _inaccesible(raiz):
            continue
        permitida = os.path.realpath(raiz)
        if real == permitida or real.startswith(permitida + os.sep):
            return ruta
    return None


def _resolver_pid(ruta: str | None) -> int | None:
    """El PID sale del contenido del fichero validado; la ruta guardada nunca se interpreta como número."""
    if not ruta:
        return None
    try:
        with open(ruta, encoding="utf-8") as f:
            valor = int(f.read().strip())
    except (OSError, ValueError):
        return None
    return valor if valor > 0 else None


def _leer_instancias() -> dict:
    return util.leer_json(rutas.INSTANCIAS, {}) or {}


def _http(puerto: int, ruta: str, espera=None):
    from . import procesos as _proc

    return (
        _proc.http_json(puerto, ruta, espera)
        if espera
        else _proc.http_json(puerto, ruta)
    )


def _http_plazo(puerto: int, ruta: str, deadline: float, reloj=None):
    """GET a 127.0.0.1 con deadline absoluto: recalcula el timeout antes de connect/sendall/recv.

    El reloj se inyecta para probar el plazo sin dormir. Sin SIGALRM ni hilos que bloqueen la salida.
    """
    import socket

    from . import claves_motor

    reloj = reloj or _time
    if not isinstance(puerto, int):
        return None
    restante = deadline - reloj.monotonic()
    if restante <= 0:
        return None
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(min(restante, 0.2))
    try:
        s.connect(("127.0.0.1", puerto))
        restante = deadline - reloj.monotonic()
        if restante <= 0:
            return None
        s.settimeout(min(restante, 0.2))  # el connect pudo consumir parte del plazo
        s.sendall(
            f"GET {ruta} HTTP/1.1\r\nHost: 127.0.0.1:{puerto}\r\nAccept: application/json\r\n"
            f"{claves_motor.cabecera(puerto)}Connection: close\r\n\r\n".encode()
        )
        partes = []
        while True:
            restante = deadline - reloj.monotonic()
            if restante <= 0:
                return None
            s.settimeout(min(restante, 0.2))
            bloque = s.recv(65536)
            if not bloque:
                break
            partes.append(bloque)
            if sum(map(len, partes)) > 1_000_000:
                return None
        cabecera, _, cuerpo = b"".join(partes).partition(b"\r\n\r\n")
        lineas = cabecera.split(b"\r\n")
        try:
            codigo = int(lineas[0].split()[1])
        except (IndexError, ValueError):
            return None
        if not 200 <= codigo < 300:
            return None
        if any(
            l.lower().startswith(b"transfer-encoding:") and b"chunked" in l.lower()
            for l in lineas[1:]
        ):
            datos, resto = b"", cuerpo
            while resto:
                tam, _, resto = resto.partition(b"\r\n")
                try:
                    n = int(tam.split(b";")[0], 16)
                except ValueError:
                    return None
                if n == 0:
                    break
                datos, resto = datos + resto[:n], resto[n + 2 :]
            cuerpo = datos
        return json.loads(cuerpo.decode("utf-8", "replace"))
    except (OSError, ValueError):
        return None
    finally:
        s.close()


def _health(puerto: int, ident=None, espera=None, deadline=None, reloj=None):
    return (
        _http_plazo(puerto, "/health", deadline, reloj)
        if deadline is not None
        else _http(puerto, "/health", espera)
    )


def _slots(puerto: int, ident=None, espera=None, deadline=None, reloj=None):
    datos = (
        _http_plazo(puerto, "/slots", deadline, reloj)
        if deadline is not None
        else _http(puerto, "/slots", espera)
    )
    return datos if isinstance(datos, list) else None


def _backend(valor) -> str | None:
    """El contrato declara `backend` como cadena (o null), nunca como entero."""
    if isinstance(valor, bool) or valor is None:
        return None
    if isinstance(valor, int):
        return str(valor)
    if isinstance(valor, str):
        return re.sub(r"[^0-9A-Za-z_.:-]", "", valor).strip()[:40] or None
    return None


def _conexiones_local(ident: str) -> int | None:
    """Fuente local configurada: `conexiones.json` con un entero por instancia; ausencia = desconocido."""
    datos = util.leer_json(rutas.estado("conexiones.json"), {})
    if not isinstance(datos, dict):
        return None
    valor = datos.get(ident)
    return valor if isinstance(valor, int) and valor >= 0 else None


def _instancia_desconocida(ident, cfg, registro) -> dict:
    """Plantilla estática: no valida rutas, no resuelve PID ni consulta fuentes locales."""
    return {
        "id": ident,
        "backend": _backend(cfg.get("backend")),
        "puerto": cfg.get("puerto") if isinstance(cfg.get("puerto"), int) else None,
        "pid": None,
        "pid_archivo": None,
        "socket": None,
        "log": None,
        "estado": "desconocido",
        "modelo": None,
        "trabajando": None,
        "slots_activos": None,
        "conexiones": None,
        "registro_mtime": registro,
        "ultima_actividad": None,
        "actividad_fuente": None,
        "ultimo_modelo": None,
    }


def _gestor_vivo(pid, ident, puerto=None) -> bool:
    """El PID del fichero validado (o un descendiente suyo) es quien escucha en el puerto de la instancia.

    Nunca se señaliza al proceso ni se leen su entorno ni su línea de órdenes."""
    from . import procesos as _proc

    if not isinstance(pid, int) or not isinstance(puerto, int):
        return False
    return _proc.escucha_el_proceso(puerto, pid) is True


def _ultimas_peticiones(ruta=None, max_bytes=512 * 1024) -> dict:
    """Última petición por instancia del registro que escribe el proxy de cada gestor (sin texto):
    {instancia: {"ts": epoch, "modelo": id}}. Solo se lee la cola del fichero."""
    ruta = ruta or rutas.estado("peticiones.jsonl")
    try:
        with open(ruta, "rb") as f:
            f.seek(0, os.SEEK_END)
            tam = f.tell()
            f.seek(max(0, tam - max_bytes))
            cola = f.read()
    except OSError:
        return {}
    ultimas = {}
    for linea in cola.splitlines()[1 if len(cola) >= max_bytes else 0 :]:
        try:
            d = json.loads(linea)
        except ValueError:
            continue
        if not isinstance(d, dict) or not isinstance(d.get("instancia"), str):
            continue
        ts = d.get("ts")
        if isinstance(ts, (int, float)) and ts > (
            ultimas.get(d["instancia"]) or {}
        ).get("ts", 0):
            modelo = d.get("modelo") if isinstance(d.get("modelo"), str) else None
            ultimas[d["instancia"]] = {"ts": ts, "modelo": modelo}
    return ultimas


def _sonda(
    puerto,
    ident,
    cfg,
    ping,
    sana,
    ranuras_fn,
    deadline,
    cancelar,
    reloj=None,
    validar=None,
    resolver=None,
    conexiones=None,
    registro=None,
    peticion=None,
    gestor_vivo=None,
    ahora=None,
) -> dict:
    """Sonda con DTO completo: revalida el plazo antes de cada paso y nunca trabaja fuera de él.

    «activo» exige evidencia de más de una fuente (nunca `/health` solo): ranuras o conexiones activas, o bien las
    tres a la vez: el puerto escucha, `/health` responde «ok» con el nombre de ESTA instancia y el PID del fichero
    validado está vivo y es un gestor. La última actividad real sale de la última petición de la instancia en
    `peticiones.jsonl` (o es «ahora» si hay peticiones en vuelo), nunca de la fecha de `instancias.json`."""
    reloj = reloj or _time
    peticion = peticion if isinstance(peticion, dict) else {}
    ultima_peticion = _marca(peticion.get("ts"))
    extra = {
        "ultima_actividad": ultima_peticion,
        "actividad_fuente": "peticion" if ultima_peticion else None,
        "ultimo_modelo": peticion.get("modelo")
        if isinstance(peticion.get("modelo"), str)
        else None,
    }
    desconocida = lambda: {**_instancia_desconocida(ident, cfg, registro), **extra}

    def en_plazo() -> bool:
        return not cancelar.is_set() and reloj.monotonic() < deadline

    try:
        if not en_plazo():
            return desconocida()
        vivo = bool(puerto and ping(puerto))
        if not vivo:
            return {**desconocida(), "estado": "inactivo"}

        def leer(fn):
            restante = deadline - reloj.monotonic()
            if cancelar.is_set() or restante <= 0:
                return None
            try:
                return fn(puerto, ident, espera=min(restante, 0.2))
            except TypeError:
                return fn(puerto, ident)

        if not en_plazo():
            return desconocida()
        salud = leer(sana)
        if not en_plazo():
            return desconocida()
        ranuras = leer(ranuras_fn)
        if not en_plazo():
            return desconocida()
        pid_archivo = (validar or _validar_ruta)(cfg.get("pid"), "pid")
        if not en_plazo():
            return desconocida()
        socket = (validar or _validar_ruta)(cfg.get("socket"), "socket")
        if not en_plazo():
            return desconocida()
        log = (validar or _validar_ruta)(cfg.get("log"), "log")
        if not en_plazo():
            return desconocida()
        pid = (resolver or _resolver_pid)(pid_archivo)
        if not en_plazo():
            return desconocida()
        n_conexiones = (
            conexiones(puerto, ident)
            if conexiones and puerto
            else (_conexiones_local(ident) if puerto else None)
        )
        if not en_plazo():
            return desconocida()
        confirmado = (
            isinstance(salud, dict)
            and salud.get("status") == "ok"
            and salud.get("instancia") == ident
            and pid is not None
            and en_plazo()
            and (_seguro(gestor_vivo, pid, ident) if gestor_vivo else _seguro(_gestor_vivo, pid, ident, puerto))
        )
        en_vuelo = salud.get("en_vuelo") if isinstance(salud, dict) else None
        en_vuelo = (
            en_vuelo
            if isinstance(en_vuelo, int) and not isinstance(en_vuelo, bool)
            else None
        )
        activas = (
            len(ranuras)
            if isinstance(ranuras, list)
            else (en_vuelo if confirmado else None)
        )
        if n_conexiones is None and confirmado:
            sesiones = salud.get("sesiones")
            if (
                isinstance(sesiones, int)
                and not isinstance(sesiones, bool)
                and sesiones >= 0
            ):
                n_conexiones = (
                    sesiones  # sesiones abiertas por los harnesses en este gestor
                )
        modelo = salud.get("modelo") if isinstance(salud, dict) else None
        trabajando = (
            any(isinstance(s, dict) and s.get("is_processing") for s in ranuras)
            if isinstance(ranuras, list)
            else (bool(salud.get("en_vuelo")) if isinstance(salud, dict) else None)
        )
        if (
            confirmado
            or (activas or 0) > 0
            or (isinstance(n_conexiones, int) and n_conexiones > 0)
        ):
            estado = "activo"
        else:
            estado = "desconocido"
        ultima, fuente = _ultima_actividad(salud, ranuras, None), None
        if ultima:
            fuente = "gestor"
        if ultima_peticion and (not ultima or ultima_peticion > ultima):
            ultima, fuente = ultima_peticion, "peticion"
        if trabajando and ahora:
            ultima, fuente = ahora, "en_curso"
        return {
            **desconocida(),
            "pid": pid,
            "pid_archivo": pid_archivo,
            "socket": socket,
            "log": log,
            "estado": estado,
            "modelo": modelo,
            "trabajando": trabajando,
            "slots_activos": activas,
            "conexiones": n_conexiones if isinstance(n_conexiones, int) else None,
            "ultima_actividad": ultima,
            "actividad_fuente": fuente,
        }
    except Exception:
        return desconocida()


def _seguro(fn, *args) -> bool:
    try:
        return bool(fn(*args))
    except Exception:
        return False


def _marca(valor) -> str | None:
    if isinstance(valor, (int, float)):
        try:
            return _dt.datetime.fromtimestamp(valor, _dt.timezone.utc).isoformat(
                timespec="seconds"
            )
        except (ValueError, OverflowError, OSError):
            return None
    if isinstance(valor, str) and valor.strip():
        try:
            return (
                _dt.datetime.fromisoformat(valor.strip().replace("Z", "+00:00"))
                .astimezone(_dt.timezone.utc)
                .isoformat(timespec="seconds")
            )
        except ValueError:
            return None
    return None


def _mtime() -> str | None:
    try:
        return _marca(os.path.getmtime(rutas.INSTANCIAS))
    except OSError:
        return None


def _ultima_actividad(salud, ranuras, registro) -> str | None:
    marcas = []
    for dato in [salud] + (ranuras if isinstance(ranuras, list) else []):
        if isinstance(dato, dict):
            for clave in ("ultima_actividad", "fecha", "actualizado", "timestamp"):
                marca = _marca(dato.get(clave))
                if marca:
                    marcas.append(marca)
    return max(marcas) if marcas else registro


def harnesses(
    *,
    ahora=None,
    instancias=None,
    validar_ruta=None,
    resolver_pid=None,
    health=None,
    slots=None,
    conexiones=None,
    mtime=None,
    escucha=None,
    presupuesto=1.2,
    max_instancias=12,
    reloj=None,
    peticiones=None,
    gestor_vivo=None,
) -> dict:
    """Cada sonda escribe su propio objeto; solo se copian las terminadas antes del plazo."""
    import threading

    from . import procesos as _proc

    reloj = reloj or _time
    capturado = (ahora or _iso)()
    reg = (instancias or _leer_instancias)()
    try:
        ultimas = (peticiones or _ultimas_peticiones)() or {}
    except Exception:
        ultimas = {}
    validar = validar_ruta or _validar_ruta
    resolver = resolver_pid or _resolver_pid
    ping = escucha or _proc.escucha
    registro = (mtime or _mtime)()
    deadline = reloj.monotonic() + presupuesto
    sana = health or (
        lambda p, i=None, espera=None: _health(p, i, deadline=deadline, reloj=reloj)
    )
    ranuras_fn = slots or (
        lambda p, i=None, espera=None: _slots(p, i, deadline=deadline, reloj=reloj)
    )
    items = [(i, c) for i, c in sorted(reg.items()) if isinstance(c, dict)]
    elegidos = items[:max_instancias]
    cajas = {
        ident: {"listo": threading.Event(), "sonda": None, "fin": None}
        for ident, _ in elegidos
    }
    cancelar = threading.Event()

    def trabajar(ident, cfg):
        caja = cajas[ident]  # objeto propio: una sonda tardía nunca toca el agregado
        puerto = cfg.get("puerto") if isinstance(cfg.get("puerto"), int) else None
        try:
            dto = _sonda(
                puerto,
                ident,
                cfg,
                ping,
                sana,
                ranuras_fn,
                deadline,
                cancelar,
                reloj,
                validar,
                resolver,
                conexiones,
                registro,
                ultimas.get(ident),
                gestor_vivo,
                capturado,
            )
        except Exception:
            dto = _instancia_desconocida(ident, cfg, registro)
        caja["sonda"] = dto
        caja["fin"] = reloj.monotonic()
        caja["listo"].set()

    hilos = []
    for ident, cfg in elegidos:
        hilo = threading.Thread(
            target=trabajar, args=(ident, cfg), name=f"b6-sonda-{ident}", daemon=True
        )
        hilos.append(hilo)
        hilo.start()
    while any(h.is_alive() for h in hilos) and reloj.monotonic() < deadline:
        reloj.sleep(0.005)
    cancelar.set()

    sondeos = {}  # instantánea congelada: no se vuelve a copiar nada tras el plazo
    for ident, _ in elegidos:
        caja = cajas[ident]
        if (
            caja["listo"].is_set()
            and caja["fin"] is not None
            and caja["fin"] <= deadline
        ):
            sondeos[ident] = caja["sonda"]

    # El agregador solo copia DTOs ya construidos dentro del plazo: sin validar, resolver ni leer fuentes.
    def tarde(ident, cfg):
        ultima = _marca((ultimas.get(ident) or {}).get("ts"))
        return {
            **_instancia_desconocida(ident, cfg, registro),
            "ultima_actividad": ultima,
            "actividad_fuente": "peticion" if ultima else None,
            "ultimo_modelo": (ultimas.get(ident) or {}).get("modelo"),
        }

    lista = [
        sondeos[ident] if ident in sondeos else tarde(ident, cfg)
        for ident, cfg in elegidos
    ]
    return {
        "version_contrato": VERSION,
        "capturado": capturado,
        "instancias": lista,
        "error": None,
    }


# ── Actividad: eventos locales con redacción antes de serializar ───────────────────────────────────
_REGEX_SECRETOS = (
    re.compile(r"hf_[A-Za-z0-9]{8,}", re.I),
    re.compile(r"\b(?:sk|pk)-[A-Za-z0-9_-]{8,}\b", re.I),
    re.compile(r"(?i)\bbearer\s+\S+"),
    re.compile(
        r"(?i)\b(?:prompt|token|api[_-]?key|clave|password|contraseña)\s*[:=][^\n,;]{1,200}"
    ),
    re.compile(r"\b[A-Za-z0-9]{20,64}\b"),  # clave Civitai sin etiqueta
    re.compile(r"https?://\S+"),
)


def redactar_texto(texto, limite: int = 500) -> str | None:
    """Elimina credenciales, prompts y URLs antes de que el texto salga del productor."""
    if not isinstance(texto, str):
        return None
    valor = texto
    for patron in _REGEX_SECRETOS:
        valor = patron.sub("[redactado]", valor)
    valor = " ".join(valor.split())[:limite]
    return valor or None


MAX_ID_EVENTO = 160   # el de un aviso lleva dentro el caso o el chat que hay que resolver


def _segmento(valor, defecto: str = "desconocido", maximo: int = 80) -> str:
    if not isinstance(valor, str):
        return defecto
    return re.sub(r"[^A-Za-z0-9_.:-]", "", valor).strip("._:-")[:maximo] or defecto


def _salio_bien_despues(fallida: dict, entradas: list[dict]) -> bool:
    """Si lo mismo que falló se hizo bien más tarde: el fallo queda en la actividad, pero ya no pide atención."""
    return any(e.get("resultado") in ("completado", "aplicado") and str(e.get("fecha") or "") > str(fallida.get("fecha") or "")
               and all(e.get(c) == fallida.get(c) for c in ("tipo", "objeto")) for e in entradas)


def _fallo_del_autopiloto(ident: str, causa) -> str:
    from . import estado, idioma
    nombre = estado.nombre_dicho(ident)
    if not causa:
        return idioma.texto("autopiloto_no_pudo", modelo=nombre)
    return idioma.texto("autopiloto_no_pudo_por", modelo=nombre, causa=str(causa).rstrip("."))


def _fuentes_actividad_locales() -> list[dict]:
    """Lector acotado de los ficheros de estado permitidos; nunca abre rutas del JSON."""
    from . import avisos as _avisos

    crudos = []
    avisos_vigilante = []
    # Los avisos se guardan en el volumen del estado: si es él quien falta, su aviso solo puede salir de aquí.
    if causa := rutas.volumen_caido(rutas.estado("vigilante.json")):
        return [{"id": "volumen:estado", "fecha": None, "ahora": True, "fuente": "vigilante", "severidad": "error",
                 "tipo": "volumen", "resumen": causa, "detalle": None}]
    for nombre in ("estado.json", "vigilante.json"):
        datos = util.leer_json(rutas.estado(nombre), {})
        if not isinstance(datos, dict) or not datos:
            continue
        if nombre == "estado.json":
            registro = _motores.registro()
            # Lo último que le pasó a cada uno, con su hora. Los que solo se han mirado no son un suceso.
            pasados = [(ident, info) for ident, info in sorted(datos.items())
                       if isinstance(info, dict) and isinstance(info.get("resultado_en"), str)]
            # Las fechas nuevas llevan zona (UTC) y las antiguas son locales sin zona: se ordenan por
            # instante y no como texto, con el texto y el ident como desempate para que sea determinista.
            pasados.sort(key=lambda x: x[0])
            pasados.sort(key=lambda x: x[1]["resultado_en"], reverse=True)
            pasados.sort(key=lambda x: (util.instante_de_fecha(x[1]["resultado_en"]) is None,
                                        -(util.instante_de_fecha(x[1]["resultado_en"]) or 0.0)))
            for ident, info in pasados[:10]:
                suceso = info.get("suceso") or info.get("resultado")   # el resultado puede ser ya otro: «al día»
                crudos.append(
                    {
                        "id": f"motor-{ident}",
                        "fecha": info["resultado_en"],
                        "fuente": nombre,
                        "severidad": "info",
                        "tipo": "motor",
                        "resumen": suceso or "estado de motor",
                        "detalle": info.get("prueba"),
                        "frase": sucesos.motor((registro.get(ident) or {}).get("nombre") or ident, suceso),
                    }
                )
        else:
            avisos = datos.get("avisos")
            for clave, aviso in sorted(avisos.items() if isinstance(avisos, dict) else ()):
                if not isinstance(aviso, dict):
                    continue
                normalizado = _avisos.clasificar(clave, aviso)
                avisos_vigilante.append({
                    "id": clave,
                    "ahora": True,
                    "fecha": normalizado["desde"],
                    "fuente": normalizado["origen"],
                    "severidad": normalizado["severidad"],
                    "tipo": clave.split(":", 2)[1] if ":" in clave else "aviso",
                    "resumen": normalizado["texto"],
                    "detalle": None,
                    "frase": sucesos.aviso(clave, normalizado["texto"]),
                })
            historial = datos.get("historial_avisos") or []
            if isinstance(historial, list):
                entradas = [entrada for entrada in historial if isinstance(entrada, dict)]
                for aviso in sorted(entradas, key=lambda entrada: float(entrada.get("desde") or 0), reverse=True)[:50]:
                    avisos_vigilante.append({
                        "id": aviso.get("id"),
                        "fecha": aviso.get("desde"),
                        "fuente": aviso.get("origen") or "vigilante",
                        "severidad": "info",
                        "tipo": aviso.get("tipo") or "actividad",
                        "resumen": aviso.get("texto"),
                        "detalle": None,
                        "frase": sucesos.aviso(str(aviso.get("id") or ""), aviso.get("texto")),
                    })
    # El historial aporta hechos de trabajos reales; su operacion_id se conserva sin
    # inferirlo.
    historial_operaciones = []
    try:
        from . import operaciones
        entradas = [e for e in operaciones.historial(limite=50).get("entradas", []) if isinstance(e, dict)]
        for entrada in entradas:
            objeto = entrada.get("objeto")
            fuente = _segmento(objeto, defecto="trabajo") if objeto and entrada.get("fuente") != "operador" else _segmento(entrada.get("fuente"), defecto="trabajo")
            titulo = entrada.get("titulo") or entrada.get("tipo") or "Operación"
            resultado_legible = entrada.get("resultado")
            resumen = f"{idioma_frases.dicho(titulo)}: {idioma_frases.dicho(resultado_legible.replace('_', ' '))}" if resultado_legible else idioma_frases.dicho(titulo)
            fallida = resultado_legible == "fallido"
            if fallida and entrada.get("tipo") == "autopiloto" and objeto:
                resumen = _fallo_del_autopiloto(str(objeto), entrada.get("detalle"))
            historial_operaciones.append({
                "id": entrada.get("id") or entrada.get("job_id") or "trabajo",
                "operacion_id": entrada.get("operacion_id"),
                "fecha": entrada.get("fecha"),
                "fuente": fuente,
                "severidad": "error" if fallida and not _salio_bien_despues(entrada, entradas) else "info",
                "resultado": resultado_legible,
                "tipo": entrada.get("tipo") or "trabajo",
                "resumen": resumen,
                "detalle": entrada.get("detalle"),
                "frase": entrada.get("frase"),
            })
    except Exception:  # noqa: BLE001 — la actividad local sigue disponible sin el historial S94
        historial_operaciones = []
    return avisos_vigilante + crudos + historial_operaciones


# De qué habla un suceso, por cómo empiezan sus palabras.
_ETAPAS = {"descarga": "descarga|baj", "instalacion": "instal|compilando", "carga": "carg|loaded",
           "generacion": "gener|token|inferenc"}


def _lo_que_cuenta(crudo: dict) -> dict:
    """Las etapas de un suceso y si es otro intento. La app no lo busca en el texto, que le llega traducido."""
    texto = " ".join(crudo[campo] for campo in ("resumen", "detalle") if isinstance(crudo.get(campo), str))
    return {"etapas": [etapa for etapa, inicios in _ETAPAS.items()
                       if re.search(rf"(?:^|[\W_])(?:{inicios})", texto, re.IGNORECASE)],
            "reintento": bool(re.search("reintent|retry", texto, re.IGNORECASE))}


def actividad(*, ahora=None, fuentes=None, redactar=None) -> dict:
    """Eventos locales acotados; el productor redacta TODOS los campos antes de serializar."""
    from .operaciones import RESULTADOS
    capturado = (ahora or _iso)()
    limpiar = redactar or redactar_texto
    crudos = (fuentes or _fuentes_actividad_locales)()
    if not isinstance(crudos, list) or not crudos:
        crudos = [
            {
                "id": "sin-fuentes",
                "ahora": True,
                "fuente": "local",
                "severidad": "aviso",
                "tipo": "sin_fuentes",
                "resumen": "sin fuentes de actividad locales disponibles",
                "detalle": None,
            }
        ]
    eventos = []
    for crudo in crudos:
        if not isinstance(crudo, dict):
            continue
        # Sin hora no se sabe cuándo pasó, y la de esta lectura lo daría por nuevo. `ahora`: lo que sigue ocurriendo.
        if not (fecha := _marca(crudo.get("fecha")) or (capturado if crudo.get("ahora") else None)):
            continue
        severidad = crudo.get("severidad")
        eventos.append(
            {
                "id": limpiar(_segmento(crudo.get("id"), maximo=MAX_ID_EVENTO)) or "evt",
                "operacion_id": (str(crudo.get("operacion_id")).lower() if isinstance(crudo.get("operacion_id"), str) and re.fullmatch(r"[0-9a-fA-F]{16}", crudo.get("operacion_id")) else None),
                "fecha": fecha,
                "fuente": limpiar(_segmento(crudo.get("fuente"))) or "local",
                "severidad": severidad
                if severidad in ("info", "aviso", "error")
                else "info",
                # Cómo acabó, solo si lo produjo una operación: un aviso o una lectura no acaban de ninguna manera.
                "resultado": crudo.get("resultado") if crudo.get("resultado") in RESULTADOS else None,
                "tipo": limpiar(_segmento(crudo.get("tipo"))) or "evento",
                "resumen": limpiar(crudo.get("resumen")) or "sin detalle",
                "detalle_redactado": limpiar(crudo.get("detalle")),
                # Qué pasó, a qué y cómo acabó. Sin ella, el resumen ya es una frase para la persona.
                "frase": limpiar(crudo.get("frase")),
                **_lo_que_cuenta(crudo),
            }
        )
    return {
        "version_contrato": VERSION,
        "capturado": capturado,
        "eventos": eventos,
        "error": None,
    }


# ── Cuentas: únicas escrituras del alcance `motores`, siempre por JSON y sin diálogo
# ──────────────────────
MAX_TOKEN = 4096
_MENSAJES = {
    "formato": "formato de credencial o proveedor no válido",
    "rechazada": "el proveedor rechazó la credencial o sigue presente",
    "red": "no se pudo contactar con el proveedor",
}


def _error(codigo: str) -> dict:
    """Códigos y mensajes fijos: nunca se propaga str(e) ni el token."""
    return {"codigo": codigo, "mensaje": _MENSAJES[codigo]}


def _codigo_red(error: Exception) -> str:
    return "red" if isinstance(error, (TimeoutError, OSError)) else "rechazada"


def cuenta_vincular(
    datos, *, vincular=None, estado=None, comprobar=None, validar_formato=None
) -> dict:
    """Vincula por JSON; usa solo funciones públicas y códigos fijos, sin diálogo ni secretos en salida."""
    sal = {
        "version_contrato": VERSION,
        "proveedor": None,
        "vinculada": False,
        "usuario": None,
        "fecha": None,
        "error": None,
    }
    if (
        not isinstance(datos, dict)
        or datos.get("version_contrato") != VERSION
        or datos.get("proveedor") not in PROVEEDORES
        or not isinstance(datos.get("token"), str)
        or not datos["token"].strip()
        or len(datos["token"]) > MAX_TOKEN
    ):
        sal["error"] = _error("formato")
        return sal
    proveedor, token = datos["proveedor"], datos["token"]
    sal["proveedor"] = proveedor
    try:
        (validar_formato or credenciales.validar_formato)(proveedor, token)
    except Exception:
        sal["error"] = _error("formato")
        return sal
    try:
        if vincular is not None:
            vincular(proveedor, comprobar, valor=token)
        else:
            if comprobar is None:
                from . import civitai as _civitai, hf as _hf

                comprobar = (
                    (lambda t: _hf.whoami(t).get("usuario"))
                    if proveedor == "hf"
                    else (lambda t: _civitai.me(t).get("usuario"))
                )
            credenciales.vincular(proveedor, comprobar, valor=token)
    except Exception as e:
        sal["error"] = _error(_codigo_red(e))
        return sal
    actual = (estado or credenciales.estado)().get(proveedor) or {}
    sal["vinculada"] = bool(actual.get("vinculada"))
    sal["usuario"] = _texto_o_none(actual.get("usuario"))
    sal["fecha"] = _texto_o_none(actual.get("fecha"))
    if not sal["vinculada"]:
        sal["error"] = _error("rechazada")
    return sal


def _guardar_cuentas(datos: dict) -> None:
    util.guardar_json(credenciales.CUENTAS_JSON, datos, modo=0o600)


def aviso_respaldo(proveedor, *, origen=None, respaldo=None, archivo=None) -> dict:
    """CRED-AVISO · Campos del contrato `motores` mientras el archivo de secretos siga dando una
    clave.

    Devuelve `{}` si no hay respaldo vivo o si consultar el origen falla: el aviso nunca
    tumba la operación. Nunca incluye el valor de la clave; solo el origen, el hecho de
    que el respaldo siga activo y la ruta del archivo.
    """
    try:
        de_donde = (origen or credenciales.origen)(proveedor)
        respaldo_vivo = bool((respaldo or credenciales.respaldo_activo)(proveedor)) or de_donde == "archivo"
    except Exception:  # noqa: BLE001 — el aviso nunca tumba la operación
        return {}
    if not respaldo_vivo:
        return {}
    aviso = {"origen": de_donde, "respaldo_activo": True}
    try:
        camino = str((archivo or credenciales.ruta_respaldo)() or "")
    except Exception:  # noqa: BLE001
        camino = ""
    if camino:
        aviso["archivo_secretos"] = camino
    return aviso


def cuenta_desvincular(
    proveedor, *, borrar=None, existe=None, estado=None, guardar=None, origen=None, respaldo=None, archivo=None
) -> dict:
    """Confirma primero la ausencia de la clave; solo entonces borra los metadatos.

    Si tras borrar el Llavero el archivo de secretos aún entrega una clave, la respuesta lo declara
    (`origen`, `respaldo_activo` y `archivo_secretos`) para que la app pueda avisar y ofrecer abrirlo.
    """
    sal = {
        "version_contrato": VERSION,
        "proveedor": proveedor,
        "vinculada": False,
        "error": None,
    }
    if proveedor not in PROVEEDORES:
        sal["error"] = _error("formato")
        return sal
    try:
        try:
            (borrar or credenciales.borrar)(proveedor)
        except Exception:
            pass  # idempotente: si ya no está, la comprobación de presencia lo confirma
        presente = (existe or credenciales.existe)(proveedor)
    except Exception as e:
        sal["error"] = _error(_codigo_red(e))
        return sal
    if presente:
        # No se toca `cuentas.json`: la clave sigue viva y los metadatos deben conservarse.
        sal["error"] = _error("rechazada")
        return sal
    actual = dict((estado or credenciales.estado)() or {})
    if proveedor in actual:
        actual.pop(proveedor)
        try:
            (guardar or _guardar_cuentas)(actual)
        except Exception as e:
            sal["error"] = _error(_codigo_red(e))
    sal.update(aviso_respaldo(proveedor, origen=origen, respaldo=respaldo, archivo=archivo))
    return sal
