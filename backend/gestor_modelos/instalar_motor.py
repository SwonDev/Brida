"""instalar/actualizar un motor como trabajo observable.

Reutiliza `motores.instalar` sin editarla: hash obligatorio, etapas bajo `~/AI/runtimes` (en el disco del Mac),
`--help`, prueba real en turno aparte y promoción solo si pasa. Añade el registro común de `trabajos.py`
(pid + inicio, progreso, cancelación segura), confirmación ligada a huella, techo `-j 2` y vuelta atrás.
"""
from __future__ import annotations

import contextlib
import fcntl
import hashlib
import json
import os
import re
from urllib.parse import urlparse

from . import decisiones_motores, idioma, rutas as _rutas, util

VERSION_CONTRATO = 1
MAX_JOBS = 2
ID_SEGURO = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}\Z")
SHA256 = re.compile(r"[0-9a-fA-F]{64}\Z")
COMMIT = re.compile(r"[0-9a-f]{40}\Z")
CORTE = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\Z")
# Orígenes instalables. `github-release`: un asset con `digest`; `github-tag`: el código de una etiqueta estable,
# verificado por su commit (ComfyUI); `pypi`: una rueda con el sha256 que publica PyPI (MFLUX). En los dos
# últimos las dependencias van en un lock con hashes y un corte de fecha, atados a la huella. La lista canónica
# vive en `motores.TIPOS_ORIGEN` para que el catálogo de `motores` y la app no tengan una segunda.
from .motores import TIPOS_ORIGEN, lleva_entorno, se_compila
POR_COMMIT = ("github-tag", "github-commit")      # la integridad es el commit (git rev-parse)
POLITICA_DEPENDENCIAS = "uv pip compile --generate-hashes --only-binary :all: --exclude-newer <corte>; uv pip install --require-hashes"
# ACE-Step: cuando el repo publica su propio uv.lock, se exporta con `--frozen` y se instala con sus hashes.
# El lock queda atado al commit de la etiqueta y no se resuelve nada nuevo en la instalación.
POLITICA_LOCK = "uv export --frozen del uv.lock del repo y uv pip install --require-hashes --only-binary :all:"
NOMBRE_SEGURO = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]{0,127}\Z")
# Aplicaciones de escritorio externas: Brida las detecta, prueba y mide, pero no las instala desde el registro.
APPS_EXTERNAS_NO_INSTALABLES = ("lmstudio", "lm-studio", "lms", "bionic")
OLLAMA_ASSET = r"^ollama-darwin\.tgz$"
OMLX_ASSET = r"^omlx-[0-9]+(\.[0-9]+)+-cp312-cp312-macosx_15_0_universal2\.whl$"
FASES = ("aceptado", "descargando", "verificando", "compilando", "probando",
         "promoviendo", "completado")
NO_CANCELABLES = ("probando", "promoviendo", "completado", "fallido", "cancelado",
                  "cancelando", "aplazada")


# Los motores que instala su propio actualizador, con la orden que lo hace desde cero.
MANTENEDORES = {
    "llamacpp": ("runtimes-locales", "--forzar", "--solo", "llamacpp"),
    "mlx-serve": ("runtimes-locales", "--forzar", "--solo", "mlx-serve"),
    "qwegn": ("qwegn-actualizar", "--manual"),
    "megakernel": ("megakernel-actualizar", "--manual"),
    "nanoattention": ("nanoattention-actualizar", "--instalar"),
    "magnitude": ("magnitude-actualizar", "--instalar"),
    "splash": ("splash-actualizar", "--forzar"),
}
# Los que su actualizador pone al día, pero no instala: a Strata lo trae su propio programa.
SOLO_AL_DIA = {"strata": ("strata-actualizar", "--manual")}


def orden_de(ident: str) -> tuple[str, ...] | None:
    """La orden del actualizador propio de un motor, o `None` si lo lleva el registro."""
    return MANTENEDORES.get(ident) or SOLO_AL_DIA.get(ident)


class VersionIlegible(RuntimeError):
    """No se pudo leer qué versión hay antes de empezar: sin saberlo no se cambia nada."""


class Cancelada(RuntimeError):
    """Cancelación solicitada mientras aún es seguro interrumpir."""


def _ollama_cli_registro(entrada: dict) -> bool:
    """Solo admite el tarball oficial del CLI/daemon, nunca un paquete de Ollama.app."""
    origen = entrada.get("origen") or {}
    limite = entrada.get("humo_maximo_bytes")
    return (
        entrada.get("nombre") == "Ollama"
        and entrada.get("tipo") == "chat"
        and entrada.get("clase") == "runtime_dedicado"
        and entrada.get("gestion") == "registro"
        and entrada.get("binario") == "ollama"
        and "actualizador" not in entrada
        and origen == {"tipo": "github-release", "repo": "ollama/ollama",
                       "asset": OLLAMA_ASSET, "verificacion": "digest"}
        and entrada.get("humo") == "ollama"
        and entrada.get("humo_modelo") == "qwen2.5:0.5b"
        and isinstance(limite, int) and 0 < limite < 1_000_000_000
        and not any(".app" in str(valor).lower() for valor in (entrada.get("nombre"), entrada.get("binario")))
    )


def _omlx_registro(entrada: dict) -> bool:
    """Solo la rueda cp312 de la release de oMLX, con la versión fijada y sin su app (.dmg)."""
    origen = entrada.get("origen") or {}
    return (
        entrada.get("nombre") == "oMLX"
        and entrada.get("tipo") == "chat"
        and entrada.get("clase") == "runtime_dedicado"
        and entrada.get("gestion") == "registro"
        and entrada.get("binario") == ".venv/bin/omlx"
        and "actualizador" not in entrada
        and origen.get("tipo") == "github-release"
        and origen.get("repo") == "jundot/omlx"
        and origen.get("asset") == OMLX_ASSET
        and origen.get("verificacion") == "digest"
        and origen.get("formato") == "rueda"
        and isinstance(origen.get("ultima_verificada") if origen.get("canal") == "ultima-estable-verificada"
                       else origen.get("version_fijada"), str)
        and entrada.get("humo") == "omlx"
        and not any(".app" in str(valor).lower() or ".dmg" in str(valor).lower()
                    for valor in (entrada.get("nombre"), entrada.get("binario"), origen.get("asset")))
    )


def _datos_procedencia_rapid(entrada: dict) -> bool:
    """MOTOR-RAPID: el registro debe fijar el sha256 de la rueda y la identidad de su atestación PEP 740 como
    datos validados; una nota descriptiva del catálogo no basta."""
    from . import motores
    origen = entrada.get("origen") or {}
    try:
        return (motores.sha256_rueda_fijada(origen, "Rapid-MLX") is not None
                and motores.attestacion_pep740_esperada(origen, "Rapid-MLX") is not None)
    except motores.SinMotor:
        return False


def _rapid_mlx_registro(entrada: dict) -> bool:
    """Solo el paquete oficial de Rapid-MLX en PyPI, con la huella de su versión verificada, atestación PEP 740 del
    repo oficial y el intérprete de su entorno (nunca el script `rapid-mlx`, cuyo envoltorio
    reinstala el paquete)."""
    origen = entrada.get("origen") or {}
    return (
        entrada.get("nombre") == "Rapid-MLX"
        and entrada.get("tipo") == "chat"
        and entrada.get("clase") == "runtime_dedicado"
        and entrada.get("gestion") == "registro"
        and entrada.get("binario") == ".venv/bin/python"
        and "actualizador" not in entrada
        and origen.get("tipo") == "pypi"
        and origen.get("paquete") == "rapid-mlx"
        and origen.get("repo") == "raullenchai/Rapid-MLX"
        and isinstance(origen.get("ultima_verificada"), str)
        and _datos_procedencia_rapid(entrada)
        and entrada.get("humo") == "rapid-mlx"
        and not any(".app" in str(valor).lower() or ".dmg" in str(valor).lower()
                    for valor in (entrada.get("nombre"), entrada.get("binario"), origen.get("paquete")))
    )


def _dir_trabajos(tm):
    try:
        return tm._dir_trabajos()
    except (AttributeError, TypeError):
        return _rutas.estado("trabajos")


@contextlib.contextmanager
def _cerrojo_job(job_id, tm):
    """Cerrojo compartido entre `iniciar` y `cancelar`; reentrante en el mismo hilo."""
    ruta = os.path.join(_dir_trabajos(tm), f".b9-{job_id}.lock")
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with util.cerrojo(ruta, no_bloqueante=True, plazo_s=30, reentrante=True) as cerrojo:
        if not cerrojo.adquirido:
            raise TimeoutError("cerrojo de instalación ocupado demasiado tiempo")
        yield


CAMPOS_HUELLA = ("motor", "version", "sha256_esperado", "origen_oficial",
                 "artefacto", "url_artefacto", "bytes_artefacto")


def huella(datos: dict) -> str:
    """Ata TODOS los datos que afectan a la descarga, no solo el hash visible."""
    destino = datos.get("destino")
    canon = {k: datos.get(k) for k in CAMPOS_HUELLA}
    canon["destino"] = destino.get("ruta") if isinstance(destino, dict) else destino
    canon["sha256_esperado"] = canon["sha256_esperado"] or datos.get("sha256")
    canon["origen_oficial"] = canon["origen_oficial"] or datos.get("origen")
    canon["url_artefacto"] = canon["url_artefacto"] or canon["origen_oficial"]
    canon["artefacto"] = canon["artefacto"] or datos.get("asset")
    canon["bytes_artefacto"] = int(canon["bytes_artefacto"] or datos.get("tam") or 0)
    # Solo si están (así la huella de los motores de siempre no cambia).
    for clave in ("commit_esperado", "dependencias", "veto", "rehacer", "repone_decision"):
        if datos.get(clave):
            canon[clave] = datos.get(clave)
    return hashlib.sha256(
        json.dumps(canon, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()
    ).hexdigest()


def _rmod(modulo=None):
    return modulo or _rutas


def _destino_canonico(ident, rmod, catalogo=None):
    """Carpeta del registro donde `motor instalar` instala `ident`, o None si ese destino no vale.

    La decisión de si el destino sirve NO se repite aquí. La ruta se compone con la raíz que corresponde al motor
    (la de los dedicados o la de los motores de siempre) y la disponibilidad la dicta `motores.destino_instalable`,
    la función única del producto. Antes esta función razonaba por su cuenta (`en_nvme`, `DEDICADOS_EN_MAC`,
    `realpath` sin sonda, `en_volumen_de_red`) y podía aceptar o rechazar destinos con un criterio distinto del de
    las guardas de arranque.

    La sonda tri-estado va delante de cualquier `realpath`/`islink`: con un montaje colgado no se toca nada y se
    devuelve None (fallo cerrado).
    """
    from . import motores
    from .almacenamiento_config import BUCLE, EXISTE, INACCESIBLE, contiene, estado_ruta, real_de_la_ruta

    entrada = (catalogo if catalogo is not None else motores.registro()).get(ident) or {}
    nombre = entrada.get("carpeta")   # El registro puede declarar su carpeta (convivencia con un árbol legado)
    if nombre is not None and (not isinstance(nombre, str) or not NOMBRE_SEGURO.fullmatch(nombre)
                               or ".." in nombre):
        return None
    nombre = nombre or ident
    if ".." in str(nombre).split("/"):
        return None
    dedicado = motores.en_nvme(ident)
    base = getattr(rmod, "RUNTIMES_DEDICADOS" if dedicado else "RUNTIMES", None)
    if not isinstance(base, str) or not base.startswith("/"):
        return None
    # 1) La raíz se prueba antes de resolverla: `lstat`/`readlink` de un montaje colgado bloquearían el hilo. Que
    #    aún no exista es normal (`motor instalar` la crea); lo que no vale es que no responda.
    estado_base, _ = estado_ruta(base, seguir_final=False)
    if estado_base == INACCESIBLE:
        return None
    estado_real, raiz = real_de_la_ruta(base)
    if estado_real in (INACCESIBLE, BUCLE) or not raiz:
        return None
    # 2) La raíz tiene que ser de este Mac o del volumen de datos; ni red ni una ruta suelta. Los motores de siempre
    #    también pueden vivir en el volumen de datos: es la raíz `runtimes` por defecto con biblioteca local.
    # La pertenencia se comprueba sobre la ruta configurada: si base contiene un enlace, raiz ya es su destino
    # físico y no empieza por el texto de la raíz configurada. La guarda única clasifica después ese destino real.
    if dedicado and not (contiene(getattr(rmod, "RUNTIMES", ""), base) or contiene(rmod.NVME, base)):
        return None
    # 3) La carpeta final, resuelta con la sonda (conserva el sufijo si aún no existe), sin salirse de la raíz.
    ruta = os.path.join(raiz, nombre)
    estado, resuelta = real_de_la_ruta(ruta)
    if estado in (INACCESIBLE, BUCLE) or resuelta is None:
        return None
    if not contiene(raiz, resuelta):
        return None
    # Esta guarda usa la ruta ya resuelta y confirma la identidad del montaje (incluido statfs) antes de cualquier
    # rechazo por enlace final. Así una ruta local enlazada a SMB/NFS se clasifica por el destino real.
    if not motores.destino_instalable(ruta, rmod=rmod):
        return None
    # La sonda y la resolución ya preceden a estas comprobaciones de lstat; nunca se sigue un enlace por islink.
    if estado_base == EXISTE and os.path.islink(base):
        return None   # no se instala a través de una raíz enlazada, aunque apunte a un disco local
    if os.path.islink(ruta):
        return None   # una carpeta enlazada bajo la raíz no se sobrescribe
    return ruta


def _url_oficial(url, repo, tipo="github-release", paquete=None):
    try:
        u = urlparse(str(url or ""))
    except ValueError:
        return False
    if u.scheme != "https" or u.username or u.password or "@" in str(url) or u.query or u.fragment or "\n" in str(url):
        return False
    if tipo == "pypi":
        # La rueda del paquete registrado en el almacén de PyPI; nada de otros hosts ni nombres.
        nombre = u.path.rsplit("/", 1)[-1]
        norma = re.sub(r"[-_.]+", "_", str(paquete or "")).lower()
        return (u.hostname == "files.pythonhosted.org" and u.path.startswith("/packages/") and bool(norma)
                and nombre.lower().startswith(f"{norma}-") and nombre.endswith(".whl"))
    if u.hostname not in ("github.com", "api.github.com"):
        return False
    prefijo = f"/{repo}/"
    if tipo == "github-commit":   # https://github.com/<repo>/commit/<40 hex>
        return u.hostname == "github.com" and bool(re.fullmatch(rf"/{re.escape(repo)}/commit/[0-9a-f]{{40}}", u.path))
    if tipo == "github-tag":      # Una etiqueta sin release se enlaza con /tree/<tag>; las demás, por su release
        return u.hostname == "github.com" and bool(
            re.fullmatch(rf"/{re.escape(repo)}/(?:releases/tag|tree)/[A-Za-z0-9][A-Za-z0-9._+-]{{0,127}}", u.path))
    return u.path.startswith(prefijo) and "/releases/" in u.path


def _integridad(tipo, info):
    """(sha256, commit, error): `github-tag` se verifica por commit; los demás, por SHA-256 publicado."""
    sha = str(info.get("sha256") or "").strip().lower()
    commit = str(info.get("commit") or "").strip().lower()
    if tipo in POR_COMMIT:
        if not COMMIT.fullmatch(commit):
            return None, None, ("hash", "sin commit verificable de la etiqueta; no se instala")
        return None, commit, None
    if not SHA256.fullmatch(sha):
        return None, None, ("hash", "sin SHA-256 publicado; no se instala")
    return sha, None, None


POLITICA_RUEDA = ("uv pip compile --generate-hashes con las dependencias VCS atadas a commit; "
                 "uv pip install del lock verificado")


def _politica(origen) -> str:
    """Cómo se fijan las dependencias: con el lock del propio repo o resolviendo un lock con corte de fecha.
    Una rueda de GitHub (oMLX) no admite `--require-hashes` porque sus forks van por git."""
    if (origen or {}).get("formato") == "rueda":
        return POLITICA_RUEDA
    return POLITICA_LOCK if (origen or {}).get("lock") else POLITICA_DEPENDENCIAS


def _compilacion(origen) -> dict:
    """Con qué se compila un motor nativo: entra en la huella que confirma la persona."""
    from .motores_compilacion import cadena
    pieza = cadena(origen)
    return {"politica": "compilado en este Mac, sin red, con una cadena fijada por sha256",
            "cadena": f"{pieza['nombre']} {pieza['version']}", "sha256": pieza["sha256"]}


class _Cancelacion:
    """Estado mutable en memoria: el manejador solo asigna campos (atómicos bajo el GIL)."""

    __slots__ = ("fase", "pendiente")

    def __init__(self):
        self.fase = "aceptado"
        self.pendiente = False


_ESTADOS: dict[str, _Cancelacion] = {}


def _estado_de(job_id):
    return _ESTADOS.get(str(job_id))


def _salida(motor, estado, error=None, **campos) -> dict:
    sal = {
        "version_contrato": VERSION_CONTRATO, "job_id": None, "motor": motor,
        "estado": estado, "version": None, "origen_oficial": None,
        "sha256_esperado": None, "sha256_verificado": False, "paso": None,
        "cancelable": False, "rollback": {"disponible": False, "estado": None},
        "red": {"usa": True, "proveedores": ["github"],
                "peticiones_estimadas": 2, "coste_conocido": None},
        "confirmacion": {"requerida": True, "huella": None, "confirmado": False},
        "destino": {"ruta": None, "staging_nvme": False},
        "compilacion": {"max_jobs": MAX_JOBS, "makeflags": "-j2",
                        "cmake_build_parallel_level": "2"},
        "prueba": {"turno_separado": True, "estado": None, "detalle": None},
        "progreso": {"fases": [], "pasos": []}, "requiere_confirmacion": True,
        # Aditivo: las notas de la release propuesta (GitHub), o null (PyPI, commit fijado).
        "notas": None,
        "error": None,
    }
    sal.update(campos)
    if error:
        sal["error"] = {"codigo": error[0], "mensaje": error[1]}
    return sal


def via(ident: str, entrada: dict, version=None) -> str | None:
    """Cómo instala Brida un motor que pide una persona: con su `mantenedor`, desde el `registro` o de ninguna forma. Sin
    red: también la usa quien solo quiere saber si ofrecerlo."""
    from . import motores

    if ident in MANTENEDORES or (ident in SOLO_AL_DIA and motores.instalado(ident)):
        return "mantenedor"
    return "registro" if entrada.get("gestion") == "registro" else None


def propuesta(ident, version=None, *, fuente=None, catalogo=None, rutas_mod=None, explicita=False) -> dict:
    """Propone un motor del catálogo con artefacto oficial y hash; no escribe ni descarga.

    Con `version` se propone esa etiqueta/versión concreta en vez de la última del canal; es la vía para elegir o
    reprobar una versión conocida. Si está vetada, la confirmación la prueba en staging: lo automático solo la
    rehabilita si pasa (un veto CVE no se rehabilita) y lo que acepta la persona se usa aunque no pase. `fuente`
    permite inyectar la consulta: `fuente(ident)` o, con versión, `fuente(ident, version)`.

    `explicita` es la elección de una persona: lo que tenga un veto se propone igualmente, con el bloque `veto`
    {causa, motivo, cves} que hay que enseñarle, y `iniciar` exige `usar_igualmente`. Sin ella (todo lo automático) un
    bloqueo o unos vetos ilegibles son un error."""
    from . import motores

    rmod = _rmod(rutas_mod)
    ident = str(ident or "")
    if not ID_SEGURO.fullmatch(ident):
        return _salida(ident, "error", ("entrada", "identificador de motor no permitido"))
    ident_min = ident.lower()
    if any(p in ident_min for p in APPS_EXTERNAS_NO_INSTALABLES):
        return _salida(ident, "error", ("entrada",
                                        "LM Studio es una aplicación de escritorio externa: Brida la detecta y la mide, pero no la instala"))
    if ident != "ollama" and "ollama" in ident_min:
        return _salida(ident, "error", ("entrada", "solo se permite el CLI/daemon oficial de Ollama, sin su app"))
    reg = catalogo if catalogo is not None else motores.registro()
    entrada = reg.get(ident) or {}
    camino = via(ident, entrada, version) if explicita else entrada.get("gestion")
    if camino == "mantenedor":
        return _propuesta_mantenedor(ident, entrada, version)
    if camino != "registro":
        return _salida(ident, "error", ("entrada", "motor no instalable desde el registro"))
    if entrada.get("desinstalado") and not explicita:
        return _salida(ident, "error", (motores.Desinstalado.codigo, str(motores.Desinstalado(ident, entrada.get("nombre")))))
    if entrada.get("bloqueo") and not explicita:
        # Un motor vetado no llega ni a proponerse; el motivo es el mismo que enseña su ficha.
        motivo = (entrada.get("bloqueo") or {}).get("motivo") or "bloqueado"
        return _salida(ident, "error", ("bloqueo", motivo))
    if ident == "ollama" and not _ollama_cli_registro(entrada):
        return _salida(ident, "error", ("entrada", "solo se permite el CLI/daemon oficial de Ollama, sin su app"))
    if ident == "omlx" and not _omlx_registro(entrada):
        return _salida(ident, "error", ("entrada", "solo se permite la rueda oficial de oMLX, con versión fijada y sin su app"))
    if ident == "rapid-mlx" and not _rapid_mlx_registro(entrada):
        return _salida(ident, "error", ("entrada", "solo se permite el paquete oficial de Rapid-MLX en PyPI, con versión fijada"))
    nombre_min = str(entrada.get("nombre") or "").lower()
    if any(p in nombre_min for p in APPS_EXTERNAS_NO_INSTALABLES):
        return _salida(ident, "error", ("entrada",
                                        "LM Studio es una aplicación de escritorio externa: Brida la detecta y la mide, pero no la instala"))
    if ident != "ollama" and "ollama" in nombre_min:
        return _salida(ident, "error", ("entrada", "solo se permite el CLI/daemon oficial de Ollama, sin su app"))
    version = None if version is None else str(version)
    if version is not None:
        if not NOMBRE_SEGURO.fullmatch(version) or ".." in version:
            return _salida(ident, "error", ("version", "versión no válida"))
    try:
        motores.exigir_herramientas_apple(entrada)
        with motores.fase_motor(ident, catalogo=reg):
            return _propuesta_verificada(ident, entrada, fuente, rmod, reg, version, explicita)
    except motores.SinMotor as e:
        # Un archivo de vetos ilegible es un error tipado propio (`vetos`), no un destino que no vale.
        return _salida(ident, "error", (getattr(e, "codigo", "destino"), str(e)))


def _propuesta_mantenedor(ident, entrada, version=None) -> dict:
    """La propuesta de un motor que instala su propio actualizador. La versión y su integridad las comprueba él al
    descargarla; lo que ata la confirmación es qué actualizador se va a ejecutar."""
    from . import actualizador_verificable, motores, motores_prueba, util

    orden = orden_de(ident)
    huella_orden = actualizador_verificable.huella(rutas_orden := _rutas.orden_propia(orden[0]))
    if huella_orden is None:
        return _salida(ident, "error", ("origen", f"{os.path.basename(rutas_orden)}: " + idioma.texto(
            "motivo_origen_no_permite")))
    try:
        motores.exigir_herramientas_apple(entrada)
    except motores.SinMotor as e:
        return _salida(ident, "error", (getattr(e, "codigo", "destino"), str(e)))
    previa = entrada.get("desinstalado") or {}
    anotado = (util.leer_json(motores_prueba.ESTADO, {}) or {}).get(ident) or {}
    if version and anotado.get("publicada") and motores._sin_v(version) != motores._sin_v(anotado["publicada"]):
        return _salida(ident, "error", ("version", idioma.texto(
            "motor_solo_ultima", nombre=entrada.get("nombre") or ident, version=anotado["publicada"])))
    # Su actualizador prueba lo que pone, así que solo se pregunta por lo que una prueba no ve.
    veto = motores.veto_vigente(ident, anotado.get("publicada"))
    con_veto = ({"veto": veto, "aviso": veto.get("motivo") or idioma.texto("motivo_bloqueado")}
                if veto and veto["causa"] in ("cve", "bloqueo") else {})
    repo = str((entrada.get("origen") or {}).get("repo") or "")
    sal = _salida(ident, "preparado", **con_veto,
                  version=str(anotado.get("publicada") or previa.get("version") or idioma.texto("motor_ultima_version")),
                  origen_oficial=f"https://github.com/{repo}", url_artefacto=f"https://github.com/{repo}",
                  sha256_esperado=huella_orden, artefacto=orden[0], bytes_artefacto=int(previa.get("bytes") or 0),
                  destino={"ruta": actualizador_verificable.raiz_de(ident) or motores.carpeta(ident),
                           "staging_nvme": False}, vetada=bool(con_veto), bytes_instalado=previa.get("bytes"))
    sal["confirmacion"]["huella"] = huella(sal)
    return sal


def _revalidar_mantenedor(datos):
    from . import motores

    ident = str(datos.get("motor") or "")
    actual = _propuesta_mantenedor(ident, motores.registro().get(ident) or {})
    if actual["estado"] != "preparado":
        return None, (actual["error"]["codigo"], actual["error"]["mensaje"])
    if huella(actual) != huella(datos):
        return None, ("origen", idioma.texto("motor_veto_cambio"))
    if error := _error_veto(datos, actual.get("veto")):
        return None, error
    return {"version": actual["version"], "sha256": actual["sha256_esperado"], "url": actual["url_artefacto"],
            "asset": actual["artefacto"], "tam": actual["bytes_artefacto"]}, None


def _con_mantenedor(ident, _probar, version=None, al_progreso=None, **_opciones) -> dict:
    """El «instalador» de un motor con actualizador propio: descarga, comprueba, prueba y activa él. Devuelve la versión que
    queda y qué ha pasado; si no la ha puesto, lanza con lo que dijo él."""
    from . import mantenedores, motores, procedencia

    al_progreso(f"descargando {(motores.registro().get(ident) or {}).get('nombre') or ident}")
    procedencia.como_enlace(procedencia.raiz_de(ident))
    hecho = mantenedores.poner_al_dia(ident, orden_de(ident), pedido=True)
    motivo = hecho.get("motivo") or idioma.texto("motivo_origen_no_permite")
    if hecho["estado"] == "aplazado":
        raise motores.Aplazada(motivo)
    if hecho["estado"] not in ("completado", "al_dia") or not motores.instalado(ident) or procedencia.motivo_de(ident):
        raise motores.SinMotor(motivo)
    return {"version": hecho.get("a"), "paso": hecho.get("motivo")}


def _con_aviso(veto: dict) -> dict:
    """El veto tal cual, que ata la huella, y lo que se le cuenta a la persona."""
    motivo = veto.get("motivo") or idioma.texto(
        "motor_vetos_ilegibles" if veto["causa"] == "ilegible" else "motivo_bloqueado")
    return {"veto": veto, "aviso": idioma.texto("motor_aviso_aceptar", motivo=motivo.rstrip("."),
                                                riesgo=idioma.texto("motor_riesgo_bloqueo"))}


def _avisos_retenidos(ident, version) -> dict | None:
    """Los avisos de seguridad con los que Brida no quiso poner esa versión, con la forma de un veto: así la persona los ve y
    puede aceptarlos. No es un veto: nada automático los acepta."""
    import motores_prueba

    from . import avisos_seguridad

    fallo = motores_prueba.fallo_de(ident, version) or {}
    avisos = [a for a in fallo.get("avisos") or [] if isinstance(a, str)] if fallo.get("causa") == "seguridad" else []
    return {"causa": "cve", "motivo": str(fallo.get("motivo") or "; ".join(avisos)),
            "cves": avisos_seguridad.identificadores(avisos)} if avisos else None


def _resolver_version(ident, version, fuente, explicita) -> dict:
    """La versión que se propone. Si la persona pide instalar y el canal no tiene ninguna sin vetar (o no se puede
    leer cuáles lo están), se resuelve la que habría sin vetos: el veto viaja en la propuesta y decide ella."""
    from . import motores

    if version is not None:
        return dict(fuente(ident, version) if fuente else motores.version_exacta(ident, version))
    try:
        return dict((fuente or motores.ultima_version)(ident))
    except motores.SinMotor:
        if not explicita or fuente or not _hay_vetos(ident):
            raise
        return dict(motores.ultima_version(ident, malos=set()))


def _hay_vetos(ident) -> bool:
    from . import motores

    try:
        return bool(motores.vetos(ident))
    except motores.VetosIlegibles:
        return True


def _propuesta_verificada(ident, entrada, fuente, rmod, reg, version=None, explicita=False) -> dict:
    from . import motores

    origen = entrada.get("origen") or {}
    tipo = origen.get("tipo")
    if tipo not in TIPOS_ORIGEN:
        return _salida(ident, "error", ("origen", "sin origen oficial verificable"))
    try:
        info = _resolver_version(ident, version, fuente, explicita)
    except Exception as e:   # noqa: BLE001
        # Un límite de consultas o un fallo de red es pasajero, no un origen sin release: se dice para que se reintente
        # (la API de GitHub sin autenticar, 60 consultas por hora, dio 403 «rate limit exceeded»).
        import urllib.error

        from . import cliente_github
        if isinstance(e, motores.VetosIlegibles):
            return _salida(ident, "error", (e.codigo, str(e)))
        if isinstance(e, motores.SinMotor):
            return _salida(ident, "error", ("version" if version is not None else "origen", str(e)))
        if isinstance(e, cliente_github.LimiteAgotado):
            return _salida(ident, "error", ("red_temporal", str(e)))
        if isinstance(e, urllib.error.HTTPError) and e.code in (403, 429):
            return _salida(ident, "error", ("red_temporal", "GitHub o PyPI limitan ahora las consultas; reintenta más tarde"))
        if isinstance(e, (urllib.error.URLError, TimeoutError, ConnectionError)) and not isinstance(e, urllib.error.HTTPError):
            return _salida(ident, "error", ("red_temporal", "no hay conexión con el origen oficial; reintenta más tarde"))
        return _salida(ident, "error", ("origen", "no hay release estable verificable"))
    sha, commit, error = _integridad(tipo, info)
    if error:
        return _salida(ident, "error", error)
    if tipo == "pypi":
        # MOTOR-RAPID: con un digest fijado en el registro, la propuesta falla cerrada si PyPI publica otro; el
        # pin viaja en la huella de la confirmación.
        from . import motores
        try:
            fijada = motores.sha256_rueda_fijada(origen, ident, info.get("version"))
        except motores.SinMotor as e:
            return _salida(ident, "error", ("origen", str(e)))
        if fijada is not None and sha != fijada:
            return _salida(ident, "error", ("origen", "el sha256 que publica PyPI no coincide con el fijado en "
                                                      "el registro; el pin está desfasado"))
    try:
        motores.exigir_pin_release(entrada, info)
    except motores.SinMotor as e:
        return _salida(ident, "error", ("origen", str(e)))
    url = str(info.get("url") or "")
    host = "https://files.pythonhosted.org/" if tipo == "pypi" else "https://github.com/"
    if not url.startswith(host) or "@" in url or "\n" in url:
        return _salida(ident, "error", ("origen", "artefacto no oficial; no se instala"))
    asset = str(info.get("asset") or "")
    if not NOMBRE_SEGURO.fullmatch(asset) or ".." in asset:
        return _salida(ident, "error", ("origen", "nombre de artefacto no válido"))
    version = str(info.get("version") or "")
    if not NOMBRE_SEGURO.fullmatch(version) or ".." in version:
        return _salida(ident, "error", ("version", "versión no válida"))
    repo = str(origen.get("repo") or "")
    if (not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo)
            or not _url_oficial(url, repo, tipo, origen.get("paquete"))):
        return _salida(ident, "error", ("origen", "release no oficial para el repo registrado"))
    destino = _destino_canonico(ident, rmod, reg)
    if destino is None:
        return _salida(ident, "error", ("destino", "ruta no permitida; sin staging en el almacenamiento"))
    extra = {}
    if se_compila(origen):
        try:
            compilacion = _compilacion(origen)
        except motores.SinMotor as e:
            return _salida(ident, "error", ("origen", str(e)))
        extra = {"commit_esperado": commit, "dependencias": compilacion,
                 "red": {"usa": True, "proveedores": ["github"], "peticiones_estimadas": None, "coste_conocido": None}}
    elif lleva_entorno(origen):
        # El corte fija qué dependencias se resolverán: la instalación confirmada usa ESTE, no el de su momento.
        import time as _time
        lock = str(origen.get("lock") or "")
        if lock and (not NOMBRE_SEGURO.fullmatch(lock) or ".." in lock):
            return _salida(ident, "error", ("origen", "lock no válido en el registro"))
        if lock and (origen.get("adicionales") or origen.get("requisitos_lista")
                     or origen.get("sdist_permitidos")):
            return _salida(ident, "error", ("origen", "el lock del repo no se mezcla con requisitos del registro"))
        dependencias = {"politica": _politica(origen),
                        "corte": _time.strftime("%Y-%m-%dT%H:%M:%SZ", _time.gmtime()), "python": "3.12"}
        if lock:
            dependencias["lock"] = lock
        try:
            if tipo == "pypi" and (origen.get("extras") or origen.get("adicionales")):
                # Extras y paquetes adicionales fijados, también en la huella.
                dependencias["requisitos"] = motores.requisitos_pypi(entrada, version)
            if origen.get("requisitos_lista"):
                dependencias["requisitos"] = motores.requisitos_lista(entrada)
            if origen.get("sdist_permitidos"):
                # «sdist permitido con hash»: la lista cerrada, con sus sha256, entra en la huella.
                dependencias["sdist_permitidos"] = motores.sdist_permitidos(entrada)
        except motores.SinMotor as e:
            return _salida(ident, "error", ("origen", str(e)))
        extra = {"commit_esperado": commit,
                 "dependencias": dependencias,
                 "red": {"usa": True,
                         "proveedores": (["github", "pypi"] if (tipo in POR_COMMIT or origen.get("formato") == "rueda"
                                                                  or origen.get("servidor"))
                                         else ["pypi"]),
                         "peticiones_estimadas": None, "coste_conocido": None}}
    if ocupara := (entrada.get("desinstalado") or {}).get("bytes"):
        extra["bytes_instalado"] = ocupara
    if explicita:
        veto = motores.veto_vigente(ident, version) or _avisos_retenidos(ident, version)
        vetada = veto is not None
        if veto:
            extra.update(_con_aviso(veto))
    else:
        vetada = motores._vetada(version, motores.versiones_malas(ident), ident)
    hv = huella({"motor": ident, "version": version, "sha256_esperado": sha,
                 "origen_oficial": url, "url_artefacto": url, "artefacto": asset,
                 "bytes_artefacto": int(info.get("tam") or 0), "destino": {"ruta": destino},
                 **{k: v for k, v in extra.items() if k != "red"}})
    return _salida(ident, "preparado", version=version, origen_oficial=url,
                   sha256_esperado=sha, destino={"ruta": destino, "staging_nvme": False}, vetada=vetada,
                   confirmacion={"requerida": True, "huella": hv, "confirmado": False},
                   artefacto=asset, url_artefacto=url, bytes_artefacto=int(info.get("tam") or 0),
                   notas=info.get("notas") if isinstance(info.get("notas"), dict) else None, **extra)


@contextlib.contextmanager
def _techo_compilacion():
    """Como máximo `-j 2`, también para herramientas que lean variables de entorno."""
    claves = ("MAKEFLAGS", "CMAKE_BUILD_PARALLEL_LEVEL")
    anterior = {k: os.environ.get(k) for k in claves}
    os.environ.update({"MAKEFLAGS": "-j2", "CMAKE_BUILD_PARALLEL_LEVEL": "2"})
    try:
        yield
    finally:
        for clave, valor in anterior.items():
            if valor is None:
                os.environ.pop(clave, None)
            else:
                os.environ[clave] = valor


def _turno_real(motor, binario, modelo=None):
    """Prueba real en su turno: `motores_prueba` toma el cerrojo TURNO compartido. Los motores de generación
    (ComfyUI, MFLUX) se instalan antes de tener modelos; su prueba verifica el motor (`humo_motores`)."""
    from . import motores
    if (motores.registro().get(motor) or {}).get("humo"):
        from . import humo_motores
        return humo_motores.probar(motor, binario)
    import motores_prueba
    return motores_prueba.probar(motor, binario, modelo)[:2]


def _version_actual(motor):
    from . import motores
    return motores.version_instalada(motor)


def _revalidar(datos, *, fuente, catalogo, rutas_mod):
    """Vuelve a resolver la release oficial y compara todo lo que se va a descargar."""
    from . import motores
    motor = str(datos.get("motor") or "")
    try:
        with motores.fase_motor(motor, catalogo=catalogo):
            return _revalidar_activo(datos, fuente=fuente, catalogo=catalogo, rutas_mod=rutas_mod)
    except motores.SinMotor as e:
        # Un archivo de vetos ilegible conserva su código tipado («vetos») también al confirmar: es lo que le
        # dice al usuario que tiene que restaurar los vetos, no que el destino no vale.
        return None, (e.codigo if isinstance(e, motores.VetosIlegibles) else "destino", str(e))


def _revalidar_activo(datos, *, fuente, catalogo, rutas_mod):
    from . import motores

    motor = str(datos.get("motor") or "")
    entrada = (catalogo or {}).get(motor) or {}
    origen = entrada.get("origen") or {}
    repo = str(origen.get("repo") or "")
    url = str(datos.get("url_artefacto") or datos.get("origen_oficial") or "")
    tipo = origen.get("tipo")
    if (not entrada or entrada.get("gestion") != "registro"
            or tipo not in TIPOS_ORIGEN or not _url_oficial(url, repo, tipo, origen.get("paquete"))):
        return None, ("origen", "origen oficial no verificado para este motor")
    elegida = str(datos.get("version") or "")
    try:
        if elegida:
            # Se revalida LA versión elegida (no la última del canal). Si la fuente inyectada no acepta la
            # versión, se usa la del canal solo como compatibilidad de los dobles antiguos.
            try:
                oficial = dict(fuente(motor, elegida)) if fuente else dict(motores.version_exacta(motor, elegida))
            except TypeError:
                # Una fuente antigua de un solo argumento puede seguir sirviendo si devuelve justo la versión
                # elegida (dobles de pruebas); si devuelve la última del canal, se resuelve la exacta por la vía
                # canónica, que es la que conserva la elección del usuario.
                candidato = dict(fuente(motor))
                oficial = candidato if motores._sin_v(candidato.get("version")) == motores._sin_v(elegida) \
                    else dict(motores.version_exacta(motor, elegida))
        else:
            oficial = dict(fuente(motor))
    except Exception as exc:
        # La reconciliación ya traduce los fallos de origen a códigos de contrato reintentables.
        from .motores_reconciliar import _red_o_origen
        error = _red_o_origen({}, None, exc).get("error") or {}
        return None, (error.get("codigo", "origen"),
                      error.get("mensaje", "no se pudo revalidar la release oficial"))
    if error := _error_veto(datos, motores.veto_vigente(motor, str(oficial.get("version") or ""))):
        return None, error
    esperado = {
        "version": str(oficial.get("version") or ""),
        "sha256_esperado": str(oficial.get("sha256") or "").lower(),
        "artefacto": str(oficial.get("asset") or ""),
        "url_artefacto": str(oficial.get("url") or ""),
        "origen_oficial": str(oficial.get("url") or ""),
        "bytes_artefacto": int(oficial.get("tam") or oficial.get("size") or 0),
    }
    if tipo in POR_COMMIT:
        esperado["sha256_esperado"] = "None"          # sin sha256: la integridad es el commit
        if str(datos.get("commit_esperado") or "") != str(oficial.get("commit") or "").lower():
            return None, ("origen", "el commit de la etiqueta cambió desde la propuesta")
    if se_compila(origen) and datos.get("dependencias") != _compilacion(origen):
        return None, ("origen", "la cadena de compilación cambió desde la propuesta")
    if lleva_entorno(origen):
        dep = datos.get("dependencias") or {}
        if dep.get("politica") != _politica(origen) or not CORTE.fullmatch(str(dep.get("corte") or "")):
            return None, ("origen", "la propuesta no fija las dependencias")
        if origen.get("lock") != dep.get("lock"):
            return None, ("origen", "el lock del repo cambió desde la propuesta")
        if origen.get("lock") and (origen.get("requisitos_lista") or origen.get("sdist_permitidos")):
            return None, ("origen", "el lock del repo no se mezcla con requisitos del registro")
        if dep.get("requisitos") or origen.get("adicionales") or origen.get("requisitos_lista") or (
                origen.get("extras") and not origen.get("lock")):
            from . import motores as _m
            try:
                actuales = (_m.requisitos_lista(entrada) if origen.get("requisitos_lista") else
                            _m.requisitos_pypi(entrada, str(oficial.get("version") or "")))
            except _m.SinMotor:
                actuales = None
            if dep.get("requisitos") != actuales:
                return None, ("origen", "los paquetes que se instalarán cambiaron desde la propuesta")
        if dep.get("sdist_permitidos") or origen.get("sdist_permitidos"):
            from . import motores as _m
            try:
                permitidos = _m.sdist_permitidos(entrada)
            except _m.SinMotor:
                permitidos = None
            if dep.get("sdist_permitidos") != permitidos:
                return None, ("origen", "la lista de sdist permitidos cambió desde la propuesta")
        oficial["corte"] = dep["corte"]
    if any((int(datos.get(k)) if k == "bytes_artefacto" else str(datos.get(k))) != v
           for k, v in esperado.items()):
        return None, ("origen", "la propuesta no coincide con la release oficial actual")
    destino = _destino_canonico(motor, rutas_mod, catalogo)
    if destino is None or (datos.get("destino") or {}).get("ruta") != destino:
        return None, ("destino", "ruta de instalación no permitida")
    oficial["sha256"] = None if tipo in POR_COMMIT else esperado["sha256_esperado"]
    official = {**oficial, "tam": esperado["bytes_artefacto"]}
    return official, None


def _veto_aceptado(datos) -> dict | None:
    """El veto que aceptó la persona: el que confirma ahora o, si solo se repone lo que ya usaba, el de entonces."""
    if datos.get("repone_decision") is True:
        return decisiones_motores.vigente(datos["motor"], datos.get("version"))
    return datos.get("veto") if datos.get("usar_igualmente") is True else None


def _error_veto(datos, veto):
    """El error si lo que se confirma tiene un veto que la persona no aceptó; None si no lo tiene o lo aceptó. Si la
    causa cambió o hay avisos de seguridad nuevos desde la propuesta, hay que volver a explicársela. Reponer lo que
    ya usaba no pide nada: el aviso posterior sigue pendiente en la ficha."""
    if veto is None:
        return None
    codigo = {"bloqueo": "bloqueo", "ilegible": "vetos"}.get(veto["causa"], "vetada")
    aceptado = _veto_aceptado(datos)
    if not isinstance(aceptado, dict):
        return codigo, idioma.texto("motor_veto_sin_aceptar", motivo=veto.get("motivo") or idioma.texto(
            "motor_vetos_ilegibles" if codigo == "vetos" else "motivo_bloqueado"))
    if datos.get("repone_decision") is not True and not decisiones_motores.cubre(aceptado, veto):
        return codigo, idioma.texto("motor_veto_cambio")
    return None


def _revertir_productivo(ident, anterior, *, motores_mod, instalador=None, version_actual=None):
    """Vuelta atrás real: reactiva la versión previa o retire el enlace de una primera instalación."""
    leer = version_actual or motores_mod.version_instalada
    if leer(ident) == anterior:
        return True
    if anterior:
        inst = motores_mod.instalar(
            ident,
            lambda binario: ("ok", "restauración sin nueva prueba; versión ya verificada"),
            version={"version": anterior, "asset": anterior + ".zip",
                     "url": "", "sha256": "", "tam": 0},
        )
        if inst.get("version") != anterior or leer(ident) != anterior:
            return False
        return True
    base = motores_mod.carpeta(ident)
    enlace = os.path.join(base, "actual")
    if os.path.islink(enlace):
        os.unlink(enlace)
    return leer(ident) is None


def _causa(error, prueba: dict, aplazada) -> tuple[str, str]:
    """El código del contrato y el motivo real. Lo deciden el tipo del error y lo que dijo la prueba, nunca su texto: una
    retención por seguridad salía como «no se pudo leer la versión instalada» porque su frase decía «versión»."""
    from . import motores
    from .hf import ocultar_credenciales

    motivo = ocultar_credenciales(str(error).strip() or type(error).__name__)[:500]
    if isinstance(error, (Cancelada, SystemExit)):
        return "cancelado", "cancelación segura antes de promover"
    if isinstance(error, VersionIlegible):
        return "version", f"no se pudo leer la versión instalada: {motivo}"
    codigo = error.codigo if isinstance(error, motores.SinMotor) and hasattr(error, "codigo") else None
    if isinstance(error, aplazada) or (codigo is None and prueba.get("estado") == "aplazada"):
        codigo = "aplazada"
    elif codigo is None and prueba.get("estado") not in (None, "ok"):
        codigo = "prueba"
    if codigo == "aplazada":
        return codigo, f"se aplazó y no se cambió la versión: {motivo}"
    if codigo == "prueba":
        return codigo, f"la prueba real no pasó; no se promovió la versión: {prueba.get('detalle') or motivo}"
    if codigo or isinstance(error, motores.SinMotor):   # ya es una frase para la persona
        return codigo or "instalacion", motivo
    return "instalacion", f"la instalación no se pudo completar: {motivo}"


def iniciar(datos, *, instalador=None, turno=None, trabajos_mod=None, procesos=None,
            pid=None, version_actual=None, revertir=None, fuente=None, catalogo=None,
            rutas_mod=None, motores_mod=None, senales=None, pedido=False, _firma_verificada=False) -> dict:
    """Tras confirmación, revalida la release y ejecuta la instalación como trabajo observable.

    `pedido` dice que lo pide la persona: es lo único que instala un motor que ella desinstaló. La firma no lo dice,
    porque lo automático también firma."""
    from . import motores, trabajos

    tm = trabajos_mod or trabajos
    mm = motores_mod or motores
    rmod = rutas_mod or _rutas
    motor = datos.get("motor") if isinstance(datos, dict) else None
    if (not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO
            or datos.get("estado") != "preparado"
            or not (SHA256.fullmatch(str(datos.get("sha256_esperado") or ""))
                    or COMMIT.fullmatch(str(datos.get("commit_esperado") or "")))):
        return _salida(motor, "error", ("entrada", "propuesta no válida"))
    conf = datos.get("confirmacion") or {}
    if (conf.get("confirmado") is not True or conf.get("huella") != huella(datos)
            or conf.get("motor", motor) != motor):
        return _salida(motor, "error", ("confirmacion", "confirmación no ligada a esta propuesta"))
    from . import firmas
    if not _firma_verificada:
        if error_firma := firmas.verificar(conf, accion="motor.instalar", huella=huella(datos)):
            return _salida(motor, "error", ("firma", error_firma["mensaje"]))
    reg = catalogo if catalogo is not None else motores.registro()
    if (reg.get(motor) or {}).get("desinstalado") and not pedido:
        return _salida(motor, "error", (motores.Desinstalado.codigo,
                                        str(motores.Desinstalado(motor, reg[motor].get("nombre")))))
    veto_aceptado = _veto_aceptado(datos)
    mantenedor = orden_de(motor) is not None
    if mantenedor:
        oficial, error = _revalidar_mantenedor(datos)
    else:
        # Lo aceptado se revalida por su versión exacta: el canal no la ofrece justamente por estar vetada.
        oficial, error = _revalidar(datos, fuente=fuente or (None if veto_aceptado else motores.ultima_version),
                                    catalogo=reg, rutas_mod=rmod)
    if error:
        return _salida(motor, "error", error)
    url = str(datos.get("origen_oficial") or "")
    destino = (datos.get("destino") or {}).get("ruta")
    info = {
        "version": oficial["version"], "sha256": oficial["sha256"],
        "url": oficial["url"], "asset": oficial["asset"],
        "tam": int(oficial.get("size") or oficial.get("tam") or 0),
    }
    if oficial.get("commit") or oficial.get("corte"):   # Etiqueta (commit) y lock con corte de fecha
        info.update({"commit": oficial.get("commit"), "corte": oficial.get("corte"), "tipo": oficial.get("tipo")})
    pid_real = pid if pid is not None else os.getpid()
    reloj = procesos or tm.procesos
    marca = reloj.inicio(pid_real)
    meta = {"motor": motor, "version": info["version"], "sha256": info["sha256"], "commit": info.get("commit"),
            "fase": "aceptado", "progreso": {"fases": [], "pasos": []}, "max_jobs": MAX_JOBS,
            "destino": destino, "origen_oficial": url}
    jid = tm.registrar("instalar_motor", meta, pid=pid_real, inicio=marca)["id"]
    tm.iniciar(jid, pid=pid_real, inicio=marca)
    estado = _Cancelacion()
    estado.fase = "aceptado"
    _ESTADOS[jid] = estado
    sal = _salida(motor, "fallido", job_id=jid, version=info["version"],
                  origen_oficial=url, sha256_esperado=info["sha256"],
                  **({"commit_esperado": info["commit"], "dependencias": datos.get("dependencias")}
                     if info.get("commit") or info.get("corte") else {}),
                  confirmacion={**conf, "confirmado": True}, destino=datos["destino"],
                  red=datos["red"], compilacion=datos["compilacion"])

    def avanzar(mensaje):
        fase = str(mensaje).split()[0]
        if fase not in FASES:
            fase = "compilando"
        _consumir_senal()
        with _cerrojo_job(jid, tm):
            if estado.pendiente and fase not in NO_CANCELABLES:
                estado.pendiente = False
                raise Cancelada("cancelación pendiente aplicada en punto seguro")
            estado.fase = fase
            prog = meta["progreso"]
            if not prog["fases"] or prog["fases"][-1] != fase:
                prog["fases"].append(fase)
            prog["pasos"].append(mensaje)
            meta["fase"] = fase
            tm.actualizar(jid, estado="en_curso", paso=mensaje, meta=dict(meta))

    def probar(binario):
        with _cerrojo_job(jid, tm):
            if (tm.leer(jid) or {}).get("estado") in ("cancelando", "cancelado"):
                raise Cancelada("cancelación solicitada antes de la prueba")
            meta["fase"] = estado.fase = "probando"
            tm.actualizar(jid, meta=dict(meta))
        avanzar("probando en turno separado")
        resultado = (turno or _turno_real)(motor, binario)
        estado_prueba, detalle = resultado[0], resultado[1]
        meta["prueba"] = {"turno_separado": True, "estado": estado_prueba, "detalle": detalle}
        if estado_prueba == "ok":
            avanzar("promoviendo versión verificada")
        if estado.pendiente:
            estado.pendiente = False
            raise Cancelada("cancelación pendiente aplicada al salir de la fase protegida")
        return estado_prueba, detalle

    rollback = {"disponible": False, "estado": None}
    anterior = None
    leer = None
    senal_mod = senales or __import__("signal")
    anterior_senal = senal_mod.getsignal(senal_mod.SIGTERM)
    tuberia = None
    try:
        tuberia = os.pipe()
        fcntl.fcntl(tuberia[0], fcntl.F_SETFL,
                    fcntl.fcntl(tuberia[0], fcntl.F_GETFL) | os.O_NONBLOCK)
        fcntl.fcntl(tuberia[1], fcntl.F_SETFL,
                    fcntl.fcntl(tuberia[1], fcntl.F_GETFL) | os.O_NONBLOCK)
    except OSError:
        tuberia = None

    def _cancelar_cooperativamente(signum, _frame):
        # SOLO bandera + un byte en self-pipe: ni cerrojos, ni E/S de ficheros, ni excepciones.
        estado.pendiente = True
        if tuberia is not None:
            try:
                os.write(tuberia[1], b"1")
            except OSError:
                pass

    def _consumir_senal():
        if tuberia is None:
            return
        try:
            while os.read(tuberia[0], 4096):
                pass
        except (BlockingIOError, OSError):
            pass

    senal_mod.signal(senal_mod.SIGTERM, _cancelar_cooperativamente)
    try:
        leer = version_actual or (lambda: mm.version_instalada(motor))
        try:
            anterior = leer()
        except Exception as e:
            raise VersionIlegible(str(e)) from e
        rollback = {"disponible": True, "estado": "sin_cambios"}
        with _techo_compilacion():
            # Un fallo solo condena la versión si ya había un motor sano: en una primera instalación puede ser del
            # modelo de prueba o del Mac, y anotarla impediría reintentar.
            instalar = instalador or (_con_mantenedor if mantenedor else mm.instalar)
            opciones = {} if instalador else {"marcar_mala": mm.instalado(motor), "veto_aceptado": veto_aceptado}
            if pedido and not instalador and not mantenedor:
                opciones["pedido"] = True
            if datos.get("rehacer") is True and not instalador and not mantenedor:
                opciones["rehacer"] = True
            _consumir_senal()
            if estado.pendiente:
                # Punto seguro antes de tocar la etapa real.
                estado.pendiente = False
                raise Cancelada("SIGTERM: cancelación aplicada antes de la instalación")
            hecho = instalar(motor, probar, version=info, al_progreso=avanzar, **opciones)
        if pedido:
            from . import desinstalar_motor
            desinstalar_motor.al_instalar(motor)
        prueba = meta.get("prueba") or {}
        paso_ok = (idioma.texto("motor_usado_sin_prueba", detalle=prueba.get("detalle"))
                   if prueba.get("estado") not in (None, "ok") else meta["progreso"]["pasos"][-1])
        if mantenedor and isinstance(hecho, dict):   # la versión y lo que ha pasado los dice su actualizador
            sal["version"] = meta["version"] = hecho.get("version") or info["version"]
            paso_ok = hecho.get("paso") or paso_ok
        avanzar("completado")
        tm.actualizar(jid, estado="completado", paso=paso_ok, meta=dict(meta))
        sal.update({"estado": "completado", "paso": paso_ok, "sha256_verificado": True,
                    "rollback": rollback})
    except Exception as e:
        codigo, mensaje = _causa(e, meta.get("prueba") or {}, getattr(mm, "Aplazada", motores.Aplazada))
        if isinstance(e, motores.AvisosSinArreglo):   # al volver a pedirla, la propuesta enseña los avisos
            import motores_prueba
            motores_prueba.anotar_fallo(motor, info["version"], e)
        rollback = {"disponible": False, "estado": "manual"}
        if codigo == "version":
            rollback = {"disponible": False, "estado": "sin_cambios"}
        elif mantenedor and not instalador:
            rollback = {"disponible": False, "estado": "sin_cambios"}   # si había que volver, ha vuelto él
        elif leer is not None and leer() != anterior:
            restaurar = revertir or (lambda ident, version: _revertir_productivo(
                ident, version, motores_mod=mm,
                version_actual=lambda _ident: leer()))
            try:
                if restaurar(motor, anterior):
                    rollback = {"disponible": True, "estado": "restaurado"}
                else:
                    codigo = "rollback_requerido"
            except Exception:
                codigo = "rollback_requerido"
        if codigo == "rollback_requerido":
            mensaje = f"la versión cambió y no se pudo restaurar: {mensaje}"
        meta.update({"fase": codigo, "rollback": rollback,
                     "error": {"codigo": codigo, "mensaje": mensaje}})
        tm.actualizar(jid, estado=codigo if codigo == "cancelado" else "fallido",
                      paso=mensaje, meta=dict(meta))
        sal.update({"estado": codigo if codigo == "cancelado" else "fallido",
                    "paso": mensaje, "rollback": rollback, "error": meta["error"]})
    senal_mod.signal(senal_mod.SIGTERM, anterior_senal)
    if tuberia is not None:
        for extremo in tuberia:
            try:
                os.close(extremo)
            except OSError:
                pass
    _ESTADOS.pop(jid, None)
    sal.update({"progreso": meta["progreso"], "prueba": meta.get("prueba", sal["prueba"])})
    return sal


def deshacer(ident, version) -> dict:
    """Retira la decisión de usar una versión vetada."""
    from . import motores

    base = {"version_contrato": VERSION_CONTRATO, "motor": str(ident), "version": str(version)}
    try:
        return {**base, **motores.deshacer_decision(str(ident), str(version)), "estado": "ok", "error": None}
    except (motores.SinMotor, OSError) as error:
        return {**base, "estado": "error", "error": {"codigo": "decision", "mensaje": str(error)}}


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    """Traduce el registro común al contrato `motor instalar`; `None` si no es job
    de instalación."""
    from . import trabajos

    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != "instalar_motor":
        return None
    if t.get("estado") == "cancelando":
        t = tm.confirmar_cancelacion(str(job_id), esperar=0) or t
    meta = t.get("meta") or {}
    fase = meta.get("fase") or "aceptado"
    mapa = {"preparado": "aceptado", "en_curso": fase, "cancelando": "cancelando",
            "cancelado": "cancelado", "completado": "completado",
            "fallido": "fallido", "hecho": "completado"}
    actual = mapa.get(t.get("estado"), fase)
    sal = _salida(meta.get("motor"), actual, job_id=str(job_id),
                  version=meta.get("version"), sha256_esperado=meta.get("sha256"),
                  sha256_verificado=actual == "completado", paso=t.get("paso"),
                  progreso=meta.get("progreso") or {"fases": [], "pasos": []},
                  prueba=meta.get("prueba", _salida(None, actual)["prueba"]),
                  rollback=meta.get("rollback", {"disponible": False, "estado": None}),
                  error=meta.get("error"))
    sal["cancelable"] = actual not in NO_CANCELABLES
    return sal


def cancelar(job_id, *, trabajos_mod=None, senales=None) -> dict | None:
    """Cancela con pid+inicio validados: killpg solo si el PID es líder del grupo; si no, kill."""
    import os

    from . import trabajos

    tm = trabajos_mod or trabajos
    senal_mod = senales or __import__("signal")
    with _cerrojo_job(str(job_id), tm):
        sal = estado(job_id, trabajos_mod=tm)
        if sal is None:
            return None
        if not sal["cancelable"]:
            sal["error"] = {"codigo": "cancelacion_no_segura",
                            "mensaje": "fase no cancelable sin riesgo; espere a que termine"}
            return sal
        t = tm.leer(str(job_id)) or {}
        if not tm.vivo(t):
            sal["error"] = {"codigo": "cancelacion_no_segura",
                            "mensaje": "la marca de inicio del proceso no coincide; no se señaliza"}
            return sal
        # Bajo el mismo cerrojo en que `iniciar` cambia a probando/promoviendo: sin carrera.
        estado_local = _estado_de(job_id)
        if estado_local is not None:
            estado_local.pendiente = True
        pid = int(t["pid"])
        try:
            lider = os.getpgid(pid) == pid
        except OSError:
            lider = False
        actual = tm.leer(str(job_id)) or {}
        if ((actual.get("meta") or {}).get("fase") or "") in NO_CANCELABLES:
            if estado_local is not None:
                estado_local.pendiente = False
            sal["error"] = {"codigo": "cancelacion_no_segura",
                            "mensaje": "la fase pasó a protegida antes de señalizar; no se envía SIGTERM"}
            return sal
    if lider:
        os.killpg(pid, senal_mod.SIGTERM)
    else:
        os.kill(pid, senal_mod.SIGTERM)
    tm.actualizar(str(job_id), estado="cancelando")
    # La cooperación la ejecuta el manejador de `iniciar` dentro del `finally` del instalador.
    tm.confirmar_cancelacion(str(job_id), esperar=0)
    return estado(job_id, trabajos_mod=tm)


__all__ = ["VERSION_CONTRATO", "Cancelada", "huella", "propuesta", "iniciar", "deshacer", "estado", "cancelar"]
