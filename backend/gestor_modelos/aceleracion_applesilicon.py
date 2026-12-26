"""Aceleración Apple Silicon para ComfyUI.

Excepción autorizada por el usuario a la política «sin nodos personalizados» del motor
`comfyui`: el paquete `ComfyUI-AppleSilicon-Optimized` se instala como nodo aislado dentro del
proceso aparte de ComfyUI, nunca se enlaza con Brida y su licencia GPL-3.0 se muestra aparte.

El módulo no ejecuta nada al importarse. Las lecturas (`estado`) son baratas y sin
red; la instalación y la retirada exigen preparar + confirmar con la huella que se
mostró. Todo va bajo un cerrojo por runtime, con respaldo previo y comprobación de
que torch/torchvision no cambian. Sin el almacenamiento de datos conectado no se escribe nada.

Contrato (app_api):
  aceleracion-applesilicon estado --json
  aceleracion-applesilicon preparar --json-stdin   {accion, sin_red?}
  aceleracion-applesilicon aplicar --json-stdin    {accion, huella, sin_red?}
"""

from __future__ import annotations

import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from pathlib import Path

from . import cantidades, motores, rutas, util
from .almacenamiento_config import nombre_visible
from .tabla_procesos import salida_ps

VERSION_CONTRATO = 1
MAX_STDIN = 16 * 1024
ACCIONES = ("activar", "desactivar")

REPO = "https://github.com/luix93/ComfyUI-AppleSilicon-Optimized.git"
# Versión fijada (no «main»): último commit estable, probado por su autor sobre un
# ComfyUI estable; nuestro perfil de torch 2.15.0 / torchvision 0.29.2 es el que el
# paquete declara como probado. La prueba de humo valida su carga sobre el runtime de
# ComfyUI fijado en el registro (motores.json), única fuente de su versión.
COMMIT = "2e388d9b731cd4ec1bc2c9949f6fb6a4aea3b718"
VERSION_PAQUETE = "1.1.0"
LICENCIA = "GPL-3.0"
LICENCIA_URL = "https://www.gnu.org/licenses/gpl-3.0.txt"
REPOSITORIO_URL = "https://github.com/luix93/ComfyUI-AppleSilicon-Optimized"
CARPETA_NODO = "ComfyUI-AppleSilicon-Optimized"
# Dependencias nativas del paquete, fijadas por versión y por SHA-256 del archivo
# exacto (rueda de PyPI). `requirements.txt` del upstream pide `>=`; Brida no deja
# que pip elija: descarga estas ruedas, comprueba tamaño y SHA-256 y las instala con
# `--no-index --no-deps --require-hashes`. `install.py` se ejecuta después sin red.
DEPENDENCIAS_FIJADAS = (
    {
        "nombre": "mtlflashattn",
        "version": "0.2.0",
        "archivo": "mtlflashattn-0.2.0-py3-none-any.whl",
        "sha256": "72c1ab4d23bbe3204e97035edde830ca716cbd6192f22f7b909bdcaadc65cbfc",
        "tamano": 27525,
        "url": "https://files.pythonhosted.org/packages/71/7f/e2a54049d783491591acc2d64e842946b0370296046c6d21fe3dba76f4e8/mtlflashattn-0.2.0-py3-none-any.whl",
    },
    {
        "nombre": "ninja",
        "version": "1.13.2",
        "archivo": "ninja-1.13.2-py3-none-macosx_10_9_universal2.whl",
        "sha256": "fd82e26c0706ad4ab88e5fdd26f3fab0a987a90f810160f6c322e752c6af298b",
        "tamano": 306611,
        "url": "https://files.pythonhosted.org/packages/b5/b8/90a9518f2264637084d6199bc20c2f3fb97fefc4c474d277720150c3bd6d/ninja-1.13.2-py3-none-macosx_10_9_universal2.whl",
    },
)
DEPENDENCIAS = tuple(d["nombre"] for d in DEPENDENCIAS_FIJADAS)
URL_PERMITIDA = "https://files.pythonhosted.org/packages/"
# SHA-256 del árbol del commit fijado, calculado sobre TODO el contenido (rutas,
# enlaces y bytes) salvo `.git` y el marcador `.brida-commit`. Cualquier archivo
# añadido, cambiado o enlazado —también un `__pycache__`— cambia la huella.
ARBOL_SHA256 = "a74fb761cf00a8af803bfc7d146b7bce521470fe97b554e92d1547c9f291b014"
MIN_MACOS = (27, 0)
TOPE_DISCO = 0.85
ARRANQUE_MAX_S = 30
INSTALACION_MAX_S = 900
ESTADO_ARCHIVO = "comfyui-aceleracion.json"
# Respaldos y cachés viven junto al trabajo de ComfyUI, nunca en el disco
# interno: el respaldo del entorno pesa lo que el entorno (se clona en APFS).
CACHE_CARPETA = "comfyui-aceleracion"

# Perfil que Brida activa. Una sola fuente: `generar_motores_imagen.py`, la prueba de humo y las
# mediciones A/B leen este diccionario, de modo que lo que se mide es lo que se activa.
# `ASFP8_NATIVE=0` evita la activación automática del paquete; cada kernel se enciende
# a mano y el enrutador de atención y el codificador de texto en MPS quedan fuera.
# `ASFP8_INT8_EXT` NO está aquí: con INT8 activado, YuE dio otra salida con la misma semilla
# y una optimización no puede cambiar el resultado en silencio. Vive aparte, apagada, en
# `OPCION_INT8_ENTORNO` y `entorno_perfil(int8_ext=True)`.
PERFIL_ENTORNO = {
    "ASFP8_NATIVE": "0",
    "ASFP8_FP8_EXT": "1",
    "ASFP8_FP8_SGEMM": "1",
    "ASFP8_DIT_EXT": "1",
    "ASFP8_CONV3D": "1",
    "ASFP8_DISABLE": "te_device_mps",
}

# Opción aparte, desactivada por defecto, con aviso visible.
OPCION_INT8_ENTORNO = {"ASFP8_INT8_EXT": "1"}
AVISO_INT8 = (
    "INT8 del paquete: con esa opción activada, YuE tardó un 68 % menos (2 muestras) pero dio "
    "otra salida con la misma semilla; cambia el resultado."
)
# Con el perfil por defecto, YuE no se ha medido.
TEXTO_YUE_PERFIL = "YuE no se ha medido con este perfil."


class ErrorAceleracion(RuntimeError):
    """Un fallo con mensaje ya escrito para la persona."""

    def __init__(self, codigo: str, mensaje: str, detalle: str | None = None) -> None:
        super().__init__(mensaje)
        self.codigo = codigo
        self.mensaje = mensaje
        self.detalle = detalle


# ── entorno y compatibilidad ─────────────────────────────────────────────────────────────────


def _ejecutar_sysctl(nombre: str) -> str:
    try:
        resultado = subprocess.run(
            ["/usr/sbin/sysctl", "-n", nombre],
            capture_output=True,
            text=True,
            timeout=5,
        )
        return (resultado.stdout or "").strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def chip() -> str:
    """Nombre real del chip («Apple M5 Max»); cadena vacía si no se puede leer."""
    return _ejecutar_sysctl("machdep.cpu.brand_string")


def _version_macos() -> tuple[int, ...]:
    crudo = platform.mac_ver()[0] or ""
    partes = []
    for trozo in crudo.split("."):
        try:
            partes.append(int(trozo))
        except ValueError:
            break
    return tuple(partes)


def _generacion_chip(nombre: str) -> tuple[int | None, str]:
    """(generación, nivel) de «Apple M5 Max» -> (5, 'Max'); base -> (5, '')."""
    limpio = (nombre or "").strip()
    if not limpio.startswith("Apple M"):
        return None, ""
    resto = limpio[len("Apple M") :]
    digitos = ""
    for caracter in resto:
        if caracter.isdigit():
            digitos += caracter
        else:
            break
    if not digitos:
        return None, ""
    nivel = resto[len(digitos) :].strip()
    return int(digitos), nivel


def compatibilidad(
    chip_nombre: str | None = None, macos: tuple[int, ...] | None = None
) -> dict:
    """Clasifica el equipo: compatible (M5 Max/Ultra + macOS 27+), experimental u no compatible.

    El paquete declara M5 Max y M5 Ultra probados; M1–M4 y macOS anteriores usan
    rutas con reserva y no están validados, así que se ofrecen como experimentales.
    """
    nombre = chip() if chip_nombre is None else chip_nombre
    version = _version_macos() if macos is None else tuple(macos)
    generacion, nivel = _generacion_chip(nombre)
    es_apple = nombre.startswith("Apple")
    if not es_apple or generacion is None:
        return {
            "soporte": "no_compatible",
            "chip": nombre or "desconocido",
            "macos": ".".join(map(str, version)) or "desconocido",
            "aviso": "Este paquete necesita un Mac con Apple Silicon; este equipo no lo es.",
        }
    if generacion >= 5 and nivel in ("Max", "Ultra") and version >= MIN_MACOS:
        return {
            "soporte": "compatible",
            "chip": nombre,
            "macos": ".".join(map(str, version)),
            "aviso": None,
        }
    if generacion >= 5 and nivel in ("Max", "Ultra") and version < MIN_MACOS:
        return {
            "soporte": "experimental",
            "chip": nombre,
            "macos": ".".join(map(str, version)),
            "aviso": "El paquete se probó en macOS 27. En esta versión de macOS funciona "
            "con rutas de reserva: el soporte es experimental.",
        }
    if generacion >= 5:
        return {
            "soporte": "experimental",
            "chip": nombre,
            "macos": ".".join(map(str, version)),
            "aviso": "El paquete se probó en M5 Max y M5 Ultra. En este chip usa rutas "
            "de reserva: el soporte es experimental.",
        }
    return {
        "soporte": "experimental",
        "chip": nombre,
        "macos": ".".join(map(str, version)),
        "aviso": "El paquete se probó en M5 Max y M5 Ultra. En M1–M4 no está validado: "
        "el soporte es experimental.",
    }


# ── rutas del runtime ────────────────────────────────────────────────────────────────────────


def raiz_runtime() -> str:
    """Carpeta real de la versión activa de ComfyUI (`.../comfyui/actual` resuelto)."""
    return os.path.realpath(os.path.join(motores.carpeta("comfyui"), "actual"))


def _python_runtime(raiz: str | None = None) -> str:
    raiz = raiz or raiz_runtime()
    return os.path.join(raiz, ".venv", "bin", "python")


def _principal(raiz: str) -> str:
    principal = (motores.registro().get("comfyui") or {}).get(
        "principal"
    ) or "ComfyUI/main.py"
    return os.path.join(raiz, principal)


def ruta_nodo() -> str:
    """Carpeta efectiva del nodo: la que ComfyUI carga cuando se lanza con `--base-directory`.

    Brida no usa `ComfyUI/custom_nodes` del árbol del runtime: `generar_motores_imagen.py` pasa
    `--base-directory rutas.COMFYUI`, así que los nodos viven ahí. Instalar en el
    árbol del runtime los dejaría cargados solo a medias.
    """
    return os.path.join(rutas.COMFYUI, "custom_nodes", CARPETA_NODO)


def _ruta_estado() -> str:
    return rutas.estado(ESTADO_ARCHIVO)


def _ruta_cache() -> str:
    return os.path.join(rutas.COMFYUI, "cache", CACHE_CARPETA)


def _ruta_respaldos() -> str:
    return os.path.join(_ruta_cache(), "respaldos")


def _leer_estado() -> dict:
    datos = util.leer_json(_ruta_estado(), None)
    return datos if isinstance(datos, dict) else {}


def _guardar_estado(datos: dict) -> None:
    util.guardar_json(_ruta_estado(), datos, 0o600)


def _huella_arbol(raiz: str, *, sin_runtime: bool = False) -> str:
    """SHA-256 de TODO el contenido del árbol: rutas, enlaces y bytes.

    Solo se omiten `.git` y el marcador `.brida-commit` de la raíz (y `_runtime` de la
    raíz si `sin_runtime`, para comprobar un nodo después de que `install.py` escriba su
    diario). Un `__pycache__`, un `.pyc`, un enlace o cualquier archivo ajeno cambia la
    huella: no hay carpetas exentas a ninguna profundidad.
    """
    digest = hashlib.sha256()

    def anotar(rel: str, datos) -> None:
        digest.update(rel.encode("utf-8", "surrogateescape"))
        digest.update(b"\0")
        digest.update(datos)
        digest.update(b"\0")

    for base, carpetas, archivos in os.walk(raiz):
        en_raiz = os.path.samefile(base, raiz)
        omitir = {".git"} if en_raiz else set()
        if en_raiz and sin_runtime:
            omitir.add("_runtime")
        enlaces_carpeta = sorted(
            c for c in carpetas if os.path.islink(os.path.join(base, c)) and c not in omitir
        )
        carpetas[:] = sorted(
            c for c in carpetas if c not in omitir and not os.path.islink(os.path.join(base, c))
        )
        for nombre in sorted(archivos):
            if en_raiz and nombre == ".brida-commit":
                continue
            ruta = os.path.join(base, nombre)
            rel = os.path.relpath(ruta, raiz)
            if os.path.islink(ruta):
                anotar(rel, b"\x01enlace:" + os.readlink(ruta).encode("utf-8", "surrogateescape"))
                continue
            digest.update(rel.encode("utf-8", "surrogateescape"))
            digest.update(b"\0")
            try:
                with open(ruta, "rb") as fh:
                    for bloque in iter(lambda: fh.read(1 << 20), b""):
                        digest.update(bloque)
            except OSError:
                digest.update(b"<ilegible>")
            digest.update(b"\0")
        for nombre in enlaces_carpeta:
            ruta = os.path.join(base, nombre)
            anotar(
                os.path.relpath(ruta, raiz),
                b"\x01enlace:" + os.readlink(ruta).encode("utf-8", "surrogateescape"),
            )
    return digest.hexdigest()


def _escribir_marcador(raiz: str, commit: str | None) -> None:
    """Deja el commit junto a la copia; el árbol verificado no depende de .git."""
    if not commit:
        return
    try:
        with open(os.path.join(raiz, ".brida-commit"), "w", encoding="utf-8") as fh:
            fh.write(commit + "\n")
    except OSError:
        pass


def _commit_fuente(raiz: str) -> str | None:
    """Commit de una copia de la fuente; sin .git se lee el marcador que escribe este módulo."""
    marcador = os.path.join(raiz, ".brida-commit")
    try:
        with open(marcador, encoding="utf-8") as fh:
            valor = fh.readline().strip()
            return valor or None
    except OSError:
        pass
    if not os.path.isdir(os.path.join(raiz, ".git")) or not rutas.herramientas_desarrollo():
        return None
    try:
        resultado = subprocess.run(
            ["git", "-C", raiz, "rev-parse", "HEAD"],
            capture_output=True,
            text=True,
            timeout=10,
        )
        return (resultado.stdout or "").strip() or None
    except (OSError, subprocess.SubprocessError):
        return None


def _nodo_instalado(ruta: str | None = None) -> bool:
    ruta = ruta or ruta_nodo()
    return os.path.isfile(os.path.join(ruta, "install.py")) and os.path.isfile(
        os.path.join(ruta, "prestartup_script.py")
    )


def _venv(raiz: str | None = None) -> str:
    return os.path.join(raiz or raiz_runtime(), ".venv")


def _diagnostico(raiz: str | None = None) -> tuple[str, str | None]:
    """(estado, motivo) del complemento sobre `raiz`. Única fuente para `estado` y `activa`.

    «activa» exige el nodo, el registro de Brida, el `ready.json` del instalador y que el
    registro se hiciera sobre ESTE runtime: tras actualizar ComfyUI el nodo queda en la
    base de trabajo pero el entorno nuevo no tiene sus dependencias.
    """
    raiz = os.path.realpath(raiz or raiz_runtime())
    ruta = ruta_nodo()
    if not _nodo_instalado(ruta):
        return "desactivada", None
    registro = _leer_estado()
    if registro.get("instalada") is not True:
        return "error", "El complemento está en la carpeta de ComfyUI pero Brida no lo instaló; retíralo antes de continuar."
    if registro.get("commit") not in (None, COMMIT):
        return "error", "Hay una instalación del complemento de otro commit; retírala antes de continuar."
    if os.path.realpath(registro.get("runtime") or "") != raiz:
        return "error", (
            "El complemento se instaló sobre otra versión de ComfyUI. Retíralo y vuelve a "
            "activarlo para esta versión."
        )
    if not os.path.isfile(os.path.join(ruta, "_runtime", "setup", "ready.json")):
        return "error", "El complemento no terminó su preparación; retíralo y vuelve a activarlo."
    return "activa", None


def activa() -> bool:
    """¿El complemento está instalado y listo para ESTE runtime? Lectura barata para el lanzador."""
    try:
        return _diagnostico()[0] == "activa"
    except Exception:  # noqa: BLE001 — un estado ilegible no debe impedir generar
        return False


def _versiones_dist_info(venv: str, nombres=None) -> dict:
    """Versiones de los paquetes del entorno leyendo `*.dist-info`, sin arrancar Python ni importar torch."""
    versiones: dict[str, str] = {}
    for base in _site_packages(venv):
        try:
            entradas = os.listdir(base)
        except OSError:
            continue
        for entrada in entradas:
            if not entrada.endswith(".dist-info"):
                continue
            nombre, _, version = entrada[: -len(".dist-info")].rpartition("-")
            if not nombre:
                continue
            clave = nombre.replace("_", "-").lower()
            if nombres is None or clave in nombres:
                versiones[clave] = version
    return versiones


def _version_python(venv: str) -> str:
    """Versión menor de Python del venv (`lib/python3.12` → «3.12»); vacío si no se puede leer."""
    for base in _site_packages(venv):
        return os.path.basename(os.path.dirname(base)).removeprefix("python")
    return ""


def _site_packages(venv: str) -> list[str]:
    lib = os.path.join(venv, "lib")
    try:
        carpetas = sorted(os.listdir(lib))
    except OSError:
        return []
    return [
        os.path.join(lib, c, "site-packages")
        for c in carpetas
        if c.startswith("python") and os.path.isdir(os.path.join(lib, c, "site-packages"))
    ]


def _versiones_venv(python: str, nombres=DEPENDENCIAS) -> dict:
    """Versiones instaladas en el venv de ComfyUI, sin importar torch en este proceso."""
    if not os.path.isfile(python):
        return {}
    codigo = (
        "import importlib.metadata as m, json, sys\n"
        "d={}\n"
        "for n in sys.argv[1:]:\n"
        "    try: d[n]=m.version(n)\n"
        "    except m.PackageNotFoundError: pass\n"
        "print(json.dumps(d))\n"
    )
    try:
        resultado = subprocess.run(
            [python, "-P", "-c", codigo, *nombres], capture_output=True, text=True, timeout=30,
            cwd=rutas.cwd_seguro()
        )
        return json.loads((resultado.stdout or "").strip().splitlines()[-1])
    except (OSError, ValueError, IndexError, subprocess.SubprocessError):
        return {}


def _torch_venv(python: str) -> dict:
    if not os.path.isfile(python):
        return {}
    codigo = (
        "import json\n"
        "import platform\n"
        "d={'python': platform.python_version()}\n"
        "try:\n"
        " import torch\n"
        " d['torch']=torch.__version__\n"
        " d['torch_git']=getattr(torch.version,'git_version',None)\n"
        " d['mps']=bool(torch.backends.mps.is_available())\n"
        "except Exception as e: d['torch_error']=type(e).__name__\n"
        "try:\n"
        " import torchvision\n"
        " d['torchvision']=torchvision.__version__\n"
        "except Exception as e: d['torchvision_error']=type(e).__name__\n"
        "print(json.dumps(d))\n"
    )
    try:
        resultado = subprocess.run(
            [python, "-P", "-c", codigo], capture_output=True, text=True, timeout=60,
            cwd=rutas.cwd_seguro()
        )
        return json.loads((resultado.stdout or "").strip().splitlines()[-1])
    except (OSError, ValueError, IndexError, subprocess.SubprocessError):
        return {}


def _proceso_comfyui_vivo(raiz: str | None = None) -> int | None:
    """PID de un ComfyUI del runtime indicado, si lo hay; nunca mata nada."""
    raiz = os.path.realpath(raiz or raiz_runtime())
    try:   # exacta: la ruta del runtime se compara byte a byte (bytes no UTF-8 en la orden, tabla_procesos)
        texto = salida_ps(["/bin/ps", "-axo", "pid=,command="], exacta=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return None
    for linea in texto.splitlines():
        campos = linea.strip().split(None, 1)
        if len(campos) != 2 or "main.py" not in campos[1]:
            continue
        if raiz in campos[1] or os.path.join(raiz, "ComfyUI", "main.py") in campos[1]:
            try:
                return int(campos[0])
            except ValueError:
                continue
    return None


def _disco_lleno(ruta: str) -> tuple[bool, str]:
    try:
        uso = shutil.disk_usage(ruta)
    except OSError:
        return False, ""
    proporcion = uso.used / uso.total if uso.total else 0
    return (
        proporcion >= TOPE_DISCO,
        f"{proporcion * 100:.1f} % usado, {cantidades.disco(uso.free)} libres",
    )


# ── fuente del paquete ──────────────────────────────────────────────────────────────────────


def _ruta_fuente_cache() -> str:
    return os.path.join(_ruta_cache(), "fuente", COMMIT[:12])


_IGNORAR_COPIA = shutil.ignore_patterns(".git", "_runtime", "__pycache__", "*.pyc")
_OBLIGATORIOS = ("install.py", "prestartup_script.py", "__init__.py", "requirements.txt", "LICENSE")


def _verificar_fuente(destino: str) -> str:
    """Comprueba commit y árbol de una copia YA hecha en `destino`; devuelve la huella del árbol.

    Se llama para TODAS las orígenes (caché, copia local y git). El marcador `.brida-commit`
    es una afirmación que cualquiera con escritura puede falsificar: la garantía real es el
    SHA-256 del contenido (`ARBOL_SHA256`). La comprobación se hace sobre la copia, no
    sobre el origen, para que nadie pueda cambiarlo entre la comprobación y el uso.
    """
    commit = _commit_fuente(destino)
    if commit != COMMIT:
        raise ErrorAceleracion(
            "integridad",
            "La copia del paquete no es el commit fijado.",
            f"esperado {COMMIT}, obtenido {commit or 'sin commit'}",
        )
    for obligatorio in _OBLIGATORIOS:
        if not os.path.isfile(os.path.join(destino, obligatorio)):
            raise ErrorAceleracion(
                "integridad",
                "La copia del paquete está incompleta.",
                f"falta {obligatorio}",
            )
    arbol = _huella_arbol(destino)
    if not ARBOL_SHA256 or arbol != ARBOL_SHA256:
        raise ErrorAceleracion(
            "integridad",
            "El contenido del paquete no coincide con el commit fijado.",
            f"árbol {arbol[:12]}… distinto de {(ARBOL_SHA256 or 'sin huella fijada')[:12]}…",
        )
    return arbol


def _copiar_y_verificar(origen: str, destino: str, commit_origen: str | None) -> str:
    shutil.rmtree(destino, ignore_errors=True)
    shutil.copytree(origen, destino, symlinks=True, ignore=_IGNORAR_COPIA)
    _escribir_marcador(destino, commit_origen)
    try:
        return _verificar_fuente(destino)
    except BaseException:
        shutil.rmtree(destino, ignore_errors=True)
        raise


def _guardar_fuente_cache(verificada: str) -> None:
    """Guarda una copia ya verificada para reinstalar sin red. Nunca falla la instalación."""
    cache = _ruta_fuente_cache()
    temporal = f"{cache}.nuevo-{os.getpid()}"
    try:
        os.makedirs(os.path.dirname(cache), mode=0o700, exist_ok=True)
        shutil.rmtree(temporal, ignore_errors=True)
        shutil.copytree(verificada, temporal, symlinks=True)
        shutil.rmtree(cache, ignore_errors=True)
        os.replace(temporal, cache)
    except OSError:
        shutil.rmtree(temporal, ignore_errors=True)


def _clonar_commit(temporal: str) -> str | None:
    if not rutas.herramientas_desarrollo():
        try:
            motores.descargar_codigo(REPO.removeprefix("https://github.com/").removesuffix(".git"), COMMIT, temporal)
        except (motores.SinMotor, OSError, ValueError) as exc:
            raise ErrorAceleracion("red", "No se pudo descargar el paquete fijado.", str(exc)) from exc
        return COMMIT
    entorno = {
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": os.environ.get("TMPDIR", "/tmp"),
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_CONFIG_NOSYSTEM": "1",
        "LC_ALL": "C",
    }
    shutil.rmtree(temporal, ignore_errors=True)
    ordenes = [
        ["git", "clone", "--filter=blob:none", "--no-checkout", REPO, temporal],
        ["git", "-C", temporal, "fetch", "--depth", "1", "origin", COMMIT],
        ["git", "-C", temporal, "checkout", "--detach", COMMIT],
    ]
    for orden in ordenes:
        try:
            resultado = subprocess.run(
                orden, capture_output=True, text=True, timeout=300, env=entorno
            )
        except (OSError, subprocess.SubprocessError) as exc:
            shutil.rmtree(temporal, ignore_errors=True)
            raise ErrorAceleracion(
                "red", "No se pudo descargar el paquete fijado.", str(exc)
            ) from exc
        if resultado.returncode != 0:
            shutil.rmtree(temporal, ignore_errors=True)
            raise ErrorAceleracion(
                "red",
                "No se pudo descargar el paquete fijado.",
                " ".join((resultado.stderr or "").split())[:300],
            )
    return _commit_fuente(temporal)


def _obtener_fuente(destino: str, *, sin_red: bool = False) -> dict:
    """Deja en `destino` una copia verificada del commit fijado (caché, copia local o git).

    Ningún origen se acepta sin pasar por `_verificar_fuente`: un origen que falla se
    descarta y se prueba el siguiente. La única red posible es la clonación en tiempo de
    INSTALACIÓN; en ejecución el paquete nunca descarga nada.
    """
    rechazos: list[str] = []
    candidatas = []
    cache = _ruta_fuente_cache()
    if os.path.isdir(cache):
        candidatas.append(("cache", cache))
    local = os.environ.get("BRIDA_COMFY_AS_SOURCE")
    if local and os.path.isdir(local):
        candidatas.append(("local", local))
    for origen_nombre, origen in candidatas:
        try:
            arbol = _copiar_y_verificar(origen, destino, _commit_fuente(origen))
        except (ErrorAceleracion, OSError) as exc:
            detalle = exc.detalle if isinstance(exc, ErrorAceleracion) else str(exc)
            rechazos.append(f"{origen_nombre}: {detalle or exc}")
            if origen_nombre == "cache":
                # Una caché que no verifica no se reutiliza ni se conserva.
                shutil.rmtree(origen, ignore_errors=True)
            continue
        if origen_nombre != "cache":
            _guardar_fuente_cache(destino)
        return {"origen": origen_nombre, "commit": COMMIT, "arbol_sha256": arbol}
    if sin_red:
        if rechazos:
            raise ErrorAceleracion(
                "integridad",
                "Las copias locales del paquete no coinciden con el commit fijado y la instalación está en modo sin red.",
                "; ".join(rechazos)[:400],
            )
        raise ErrorAceleracion(
            "red",
            "No hay una copia local del paquete y la instalación está en modo sin red. "
            "Desactiva el modo sin red o copia el repositorio en BRIDA_COMFY_AS_SOURCE.",
        )
    temporal = destino + ".git"
    try:
        commit_origen = _clonar_commit(temporal)
        arbol = _copiar_y_verificar(temporal, destino, commit_origen)
    finally:
        shutil.rmtree(temporal, ignore_errors=True)
    _guardar_fuente_cache(destino)
    return {"origen": "git", "commit": COMMIT, "arbol_sha256": arbol}


# ── estado visible ──────────────────────────────────────────────────────────────────────────


def _modos_aproximados() -> dict:
    """Los modos que cambian el resultado: siempre apagados por defecto."""
    return {
        "cache": False,
        "atencion_dispersa": False,
        "int8_atencion": False,
        "int8_ext": False,
        "aviso_int8": AVISO_INT8,
        "detalle": "La caché de cálculo, la atención dispersa y la atención en 8 bits son opciones del paquete que "
        "ganan velocidad y pierden exactitud. Brida no las activa. " + AVISO_INT8 + " Queda fuera del perfil.",
    }


# Texto honesto del perfil. Las cifras son mediciones propias: mediana y rango de
# varias repeticiones.
PERFIL_DETALLE = (
    "Perfil conservador: acelera los modelos con pesos FP8 (números de 8 bits que ocupan "
    "la mitad de memoria), los modelos DiT (transformadores de difusión, la base de los "
    "modelos recientes de imagen y vídeo) y las convoluciones 3D (Conv3D) del decodificador "
    "de vídeo. El codificador de texto sigue en CPU y la atención es la de ComfyUI. "
    "SDXL, SD 1.5, el reescalado y ACE-Step salen idénticos byte a byte. No lo son el "
    "vídeo (hasta 7/255 de diferencia por fotograma). " + TEXTO_YUE_PERFIL + " La primera "
    "ejecución prepara las rutas aceleradas y tarda más. El INT8 del paquete queda fuera "
    "del perfil. Medido con repeticiones intercaladas, mediana y rango."
)
_RENDIMIENTO_COMUN = (
    "En SDXL y SD 1.5 la ganancia es marginal (cerca de un 8 % en la mediana, con rangos "
    "que se solapan) y en el reescalado no hay diferencia. En vídeo no hay ganancia fiable "
    "y en clips largos va algo más lento (cerca de un 6 %). En ACE-Step los bytes salen "
    "idénticos, pero el tiempo medido en frío pasó de 14,12 s a 18,19 s (+28,8 %): es una "
    "señal incierta, con pocas muestras y rangos que se solapan. "
)
RENDIMIENTO_ACTIVA = (
    "Activa a petición tuya. " + _RENDIMIENTO_COMUN
    + "Puedes retirarla cuando quieras; se restaura el entorno como estaba."
)
RENDIMIENTO = (
    "Apagado por defecto. " + _RENDIMIENTO_COMUN
    + "Actívalo solo para probarlo; se retira y deja el entorno como estaba."
)


def estado(raiz: str | None = None) -> dict:
    """Estado real del complemento sobre el runtime activo (lectura barata, sin red ni torch)."""
    try:
        raiz = os.path.realpath(raiz or raiz_runtime())
    except Exception as exc:  # noqa: BLE001 — el runtime puede no estar instalado
        return _respuesta(
            estado="error", mensaje=f"No se pudo localizar el entorno de ComfyUI: {exc}"
        )
    python = _python_runtime(raiz)
    registro = _leer_estado()
    ruta = ruta_nodo()
    comp = compatibilidad()
    versiones = _versiones_dist_info(_venv(raiz), {"torch", "torchvision"})
    torch = {
        "python": (registro.get("torch_despues") or {}).get("python"),
        "torch": versiones.get("torch"),
        "torchvision": versiones.get("torchvision"),
        "mps": (registro.get("torch_despues") or {}).get("mps"),
    }
    if not os.path.isfile(_principal(raiz)):
        return _respuesta(
            estado="error",
            mensaje="El entorno de ComfyUI no está instalado o está incompleto.",
            comp=comp,
            raiz=raiz,
            python=python,
            torch=torch,
        )
    instalada = _nodo_instalado(ruta)
    codigo_estado, motivo = _diagnostico(raiz)
    if codigo_estado == "desactivada" and comp["soporte"] == "no_compatible":
        codigo_estado = "no_compatible"
    aviso = motivo or comp["aviso"]
    return _respuesta(
        estado=codigo_estado,
        mensaje=aviso,
        comp=comp,
        raiz=raiz,
        python=python,
        torch=torch,
        instalada=instalada,
        ruta=ruta,
        commit_instalado=(registro.get("commit") if instalada else None),
        respaldo=(registro.get("respaldo") if instalada else None),
    )


def _respuesta(
    *,
    estado: str,
    mensaje: str | None = None,
    comp: dict | None = None,
    raiz: str = "",
    python: str = "",
    torch: dict | None = None,
    instalada: bool = False,
    ruta: str = "",
    commit_instalado: str | None = None,
    respaldo: str | None = None,
) -> dict:
    comp = comp or compatibilidad()
    torch = torch or {}
    datos = {
        "estado": estado,
        "soporte": comp["soporte"],
        "chip": comp["chip"],
        "macos": comp["macos"],
        "macos_minimo": ".".join(map(str, MIN_MACOS)),
        "commit": COMMIT,
        "version": VERSION_PAQUETE,
        "licencia": LICENCIA,
        "licencia_url": LICENCIA_URL,
        "repositorio": REPOSITORIO_URL,
        "instalada": instalada,
        "ruta": ruta or ruta_nodo(),
        "runtime": raiz,
        "python": torch.get("python") or _version_python(_venv(raiz)),
        "python_ruta": python,
        "torch": torch.get("torch"),
        "torchvision": torch.get("torchvision"),
        "torch_mps": torch.get("mps"),
        "commit_instalado": commit_instalado,
        "respaldo": respaldo,
        "modos_aproximados": _modos_aproximados(),
        "perfil": "conservador",
        "perfil_detalle": PERFIL_DETALLE,
        "rendimiento": RENDIMIENTO_ACTIVA if instalada else RENDIMIENTO,
        "activada_por_defecto": False,
        "dependencias": [
            {"nombre": d["nombre"], "version": d["version"], "sha256": d["sha256"]}
            for d in DEPENDENCIAS_FIJADAS
        ],
        "puede_activar": comp["soporte"] != "no_compatible" and not instalada,
        "puede_desactivar": instalada,
        "aviso": mensaje,
    }
    return {
        "version_contrato": VERSION_CONTRATO,
        "estado": "ok",
        "error": None,
        "aceleracion": datos,
    }


# ── preparar / aplicar ──────────────────────────────────────────────────────────────────────


def _host(url: str) -> str:
    return urllib.parse.urlsplit(url).hostname or ""


def _hosts_de_instalacion() -> list[str]:
    """Hosts que la instalación contacta, leídos de las constantes (repo clonado y ruedas fijadas), nunca literales."""
    candidatos = [_host(REPO), _host(URL_PERMITIDA), *(_host(d["url"]) for d in DEPENDENCIAS_FIJADAS)]
    return list(dict.fromkeys(h for h in candidatos if h))


def _red_para(accion: str, sin_red: bool) -> dict:
    if accion != "activar":
        return {"usa": False, "proveedores": [], "detalle": "La retirada no usa red."}
    if sin_red:
        return {
            "usa": False,
            "proveedores": [],
            "detalle": "Modo sin red: hace falta una copia local verificada del paquete y de las dos ruedas en la caché de Brida.",
        }
    return {
        "usa": True,
        "proveedores": _hosts_de_instalacion(),
        "detalle": "Solo durante la instalación: descarga una versión fija del código, y "
        f"mtlflashattn y ninja desde {_host(URL_PERMITIDA)}, y comprueba la huella de cada paquete. "
        "Nunca mientras se usa.",
    }


def _plan(accion: str, sin_red: bool, raiz: str, comp: dict) -> dict:
    ruta = ruta_nodo()
    return {
        "accion": accion,
        "commit": COMMIT,
        "version": VERSION_PAQUETE,
        "licencia": LICENCIA,
        "ruta": ruta,
        "runtime": raiz,
        "soporte": comp["soporte"],
        "aviso": comp["aviso"],
        "sin_red": bool(sin_red),
        "red": _red_para(accion, sin_red),
        "estado_actual": "activa" if _nodo_instalado(ruta) else "desactivada",
        "dependencias": [
            {"nombre": d["nombre"], "version": d["version"], "sha256": d["sha256"]}
            for d in DEPENDENCIAS_FIJADAS
        ],
        "respaldo": "Copia completa del entorno de ComfyUI antes de instalar; la retirada "
        "(y cualquier fallo) lo restaura tal cual estaba.",
    }


def _huella(plan: dict) -> str:
    limpio = {k: v for k, v in plan.items() if k != "huella"}
    return hashlib.sha256(
        json.dumps(
            limpio, sort_keys=True, ensure_ascii=False, separators=(",", ":")
        ).encode()
    ).hexdigest()


def preparar(datos: dict) -> dict:
    """Valida y describe exactamente lo que hará `aplicar`; no muta nada."""
    try:
        accion = _accion(datos)
        sin_red = datos.get("sin_red") is True
        raiz = raiz_runtime()
        comp = compatibilidad()
        if comp["soporte"] == "no_compatible":
            raise ErrorAceleracion(
                "compatible", comp["aviso"] or "Este equipo no es compatible."
            )
        if accion == "activar":
            _comprobar_puede_activar(raiz)
        else:
            if not _nodo_instalado(ruta_nodo()):
                raise ErrorAceleracion(
                    "estado",
                    "El complemento no está instalado; no hay nada que retirar.",
                )
            _comprobar_runtime_libre(raiz)
        plan = _plan(accion, sin_red, raiz, comp)
        plan["huella"] = _huella(plan)
        return {
            "version_contrato": VERSION_CONTRATO,
            "estado": "ok",
            "error": None,
            "preparacion": plan,
        }
    except ErrorAceleracion as exc:
        return _error(exc.codigo, exc.mensaje, exc.detalle)


def aplicar(datos: dict) -> dict:
    """Ejecuta el plan confirmado. La huella debe coincidir con lo que se mostró."""
    try:
        accion = _accion(datos)
        sin_red = datos.get("sin_red") is True
        huella = str(datos.get("huella") or "")
        with util.cerrojo(os.path.join(rutas.estado("comfyui-aceleracion.lock"))):
            raiz = raiz_runtime()
            comp = compatibilidad()
            if comp["soporte"] == "no_compatible":
                raise ErrorAceleracion(
                    "compatible", comp["aviso"] or "Este equipo no es compatible."
                )
            if accion == "activar":
                _comprobar_puede_activar(raiz)
            else:
                _comprobar_runtime_libre(raiz)
                if not _nodo_instalado(ruta_nodo()):
                    raise ErrorAceleracion(
                        "estado", "El complemento ya no está instalado."
                    )
            plan = _plan(accion, sin_red, raiz, comp)
            esperada = _huella(plan)
            if not huella or huella != esperada:
                raise ErrorAceleracion(
                    "confirmacion",
                    "La confirmación no coincide con lo que se mostró. Vuelve a preparar la acción.",
                )
            if accion == "activar":
                resultado = _activar(raiz, sin_red=sin_red)
            else:
                resultado = _desactivar(raiz)
        return {
            "version_contrato": VERSION_CONTRATO,
            "estado": "ok",
            "error": None,
            "resultado": resultado,
            "aceleracion": estado(raiz)["aceleracion"],
        }
    except ErrorAceleracion as exc:
        return _error(exc.codigo, exc.mensaje, exc.detalle)
    except OSError as exc:
        return _error("sistema", "Error del sistema al aplicar el cambio.", str(exc))


def _accion(datos: dict) -> str:
    if not isinstance(datos, dict):
        raise ErrorAceleracion("entrada", "La entrada debe ser un objeto JSON.")
    if datos.get("version_contrato") not in (None, VERSION_CONTRATO):
        raise ErrorAceleracion("entrada", "La versión del contrato no es compatible.")
    accion = datos.get("accion")
    if accion not in ACCIONES:
        raise ErrorAceleracion(
            "entrada", "La acción debe ser «activar» o «desactivar»."
        )
    return accion


def _error(codigo: str, mensaje: str, detalle: str | None = None) -> dict:
    error = {"codigo": codigo, "mensaje": mensaje}
    if detalle:
        error["detalle"] = detalle
    return {"version_contrato": VERSION_CONTRATO, "estado": "error", "error": error}


# ── comprobaciones previas ─────────────────────────────────────────────────────────────────


def _comprobar_puede_activar(raiz: str) -> None:
    if not os.path.isfile(_principal(raiz)):
        raise ErrorAceleracion(
            "runtime", "El entorno de ComfyUI no está instalado o está incompleto."
        )
    if _nodo_instalado(ruta_nodo()):
        raise ErrorAceleracion(
            "estado", "El complemento ya está instalado. Reinicia ComfyUI para usarlo."
        )
    _comprobar_runtime_libre(raiz)
    lleno, detalle = _disco_lleno(rutas.NVME)
    if lleno:
        raise ErrorAceleracion(
            "disco",
            f"{nombre_visible('inicio')} está por encima del 85 %; libera espacio antes de instalar.",
            detalle,
        )
    if not os.path.isdir(rutas.COMFYUI):
        raise ErrorAceleracion("runtime", "La carpeta de trabajo de ComfyUI no existe.")


def _comprobar_runtime_libre(raiz: str) -> None:
    pid = _proceso_comfyui_vivo(raiz)
    if pid is not None:
        raise ErrorAceleracion(
            "en_marcha",
            "ComfyUI está en marcha. Ciérralo desde la app y vuelve a intentarlo.",
            f"pid {pid}",
        )


# ── respaldo y restauración del entorno ───────────────────────────────────────────────────


def entorno_perfil(int8_ext: bool = False) -> dict:
    """Variables que `generar_motores_imagen.py` aplica a ComfyUI cuando el complemento está activo.

    La prueba de humo y las mediciones A/B llaman a esta misma función: lo que se mide
    es exactamente lo que se activa.
    """
    return {
        "ASFP8_AUTOFIX": "0",
        "ASFP8_SETUP_KEEP_TORCH": "1",
        "PIP_NO_INDEX": "1",
        **PERFIL_ENTORNO,
        **(OPCION_INT8_ENTORNO if int8_ext else {}),
    }


def huella_perfil(int8_ext: bool = False) -> str:
    return hashlib.sha256(
        json.dumps(entorno_perfil(int8_ext), sort_keys=True, separators=(",", ":")).encode()
    ).hexdigest()


def _manifiesto_venv(venv: str) -> dict:
    """Huella barata y comparable del entorno: rutas, tamaños, enlaces y los METADATA/RECORD.

    Ignora `__pycache__` y `.pyc` (Python los regenera al importar). Dos entornos con la
    misma huella tienen los mismos archivos con los mismos tamaños y los mismos paquetes
    instalados con la misma lista de archivos firmada.
    """
    digest = hashlib.sha256()
    archivos = 0
    total = 0
    for base, carpetas, nombres in os.walk(venv):
        carpetas[:] = sorted(c for c in carpetas if c != "__pycache__")
        entradas = sorted(
            [(n, False) for n in nombres]
            + [(c, True) for c in carpetas if os.path.islink(os.path.join(base, c))]
        )
        for nombre, es_carpeta_enlace in entradas:
            if nombre.endswith(".pyc"):
                continue
            ruta = os.path.join(base, nombre)
            rel = os.path.relpath(ruta, venv).encode("utf-8", "surrogateescape")
            if os.path.islink(ruta):
                digest.update(rel + b"\0>" + os.readlink(ruta).encode("utf-8", "surrogateescape") + b"\0")
                archivos += 1
                continue
            try:
                tamano = os.path.getsize(ruta)
            except OSError:
                tamano = -1
            digest.update(rel + b"\0" + str(tamano).encode() + b"\0")
            archivos += 1
            total += max(tamano, 0)
            if os.path.basename(base).endswith(".dist-info") and nombre in ("RECORD", "METADATA"):
                try:
                    with open(ruta, "rb") as fh:
                        digest.update(hashlib.sha256(fh.read()).digest())
                except OSError:
                    digest.update(b"<ilegible>")
    return {
        "huella": digest.hexdigest(),
        "archivos": archivos,
        "bytes": total,
        "paquetes": _versiones_dist_info(venv),
    }


def _clonar(origen: str, destino: str) -> str:
    """Copia `origen` en `destino` conservando enlaces. APFS: clon instantáneo; si no, copia completa.

    Devuelve «clon» o «copia». Si no cabe, falla en voz alta: no hay respaldo a medias.
    """
    resultado = subprocess.run(
        ["/bin/cp", "-Rc", origen, destino], capture_output=True, text=True, timeout=1800
    )
    if resultado.returncode == 0:
        return "clon"
    shutil.rmtree(destino, ignore_errors=True)
    tamano = _manifiesto_venv(origen)["bytes"]
    libre = shutil.disk_usage(os.path.dirname(destino)).free
    if libre < tamano * 1.5:
        raise ErrorAceleracion(
            "respaldo",
            "No hay espacio para respaldar el entorno de ComfyUI; no se instala nada.",
            f"hacen falta {cantidades.disco(tamano * 1.5)} y hay {cantidades.disco(libre)}",
        )
    resultado = subprocess.run(
        ["/bin/cp", "-Rp", origen, destino], capture_output=True, text=True, timeout=3600
    )
    if resultado.returncode != 0:
        shutil.rmtree(destino, ignore_errors=True)
        raise ErrorAceleracion(
            "respaldo",
            "No se pudo copiar el entorno de ComfyUI al respaldo.",
            " ".join((resultado.stderr or "").split())[:300],
        )
    return "copia"


def _respaldar_venv(venv: str, respaldo: str, manifiesto: dict) -> str:
    """Copia el entorno entero a `respaldo/venv` y comprueba que es idéntico."""
    destino = os.path.join(respaldo, "venv")
    modo = _clonar(venv, destino)
    copia = _manifiesto_venv(destino)
    if copia["huella"] != manifiesto["huella"]:
        shutil.rmtree(destino, ignore_errors=True)
        raise ErrorAceleracion(
            "respaldo",
            "El respaldo del entorno no coincide con el original; no se instala nada.",
        )
    util.guardar_json(
        os.path.join(respaldo, "manifiesto-antes.json"),
        {"version_esquema": 1, "modo": modo, "venv": venv, "manifiesto": manifiesto},
        0o600,
    )
    return modo


def _restaurar_venv(venv: str, respaldo: str, esperado: dict) -> None:
    """Sustituye el entorno actual por el respaldo y exige que quede como `esperado`.

    El entorno actual se aparta, no se borra, hasta comprobar la restauración; si algo
    falla se devuelve a su sitio y el error sube: nada de «mejor esfuerzo» silencioso.
    """
    origen = os.path.join(respaldo, "venv")
    if not os.path.isdir(origen):
        raise ErrorAceleracion(
            "restauracion", "El respaldo no contiene el entorno de ComfyUI.", origen
        )
    apartado = f"{venv}.apartado-{os.getpid()}"
    shutil.rmtree(apartado, ignore_errors=True)
    os.rename(venv, apartado)
    try:
        _clonar(origen, venv)
        ahora = _manifiesto_venv(venv)
        if ahora["huella"] != esperado["huella"]:
            raise ErrorAceleracion(
                "restauracion",
                "El entorno restaurado no coincide con el que había antes de instalar.",
            )
    except BaseException:
        shutil.rmtree(venv, ignore_errors=True)
        os.rename(apartado, venv)
        raise
    shutil.rmtree(apartado, ignore_errors=True)


def _respaldo_nuevo() -> str:
    base = _ruta_respaldos()
    os.makedirs(base, mode=0o700, exist_ok=True)
    marca = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    destino = os.path.join(base, marca)
    sufijo = 1
    while os.path.exists(destino):
        destino = os.path.join(base, f"{marca}-{sufijo}")
        sufijo += 1
    os.makedirs(destino, mode=0o700)
    return destino


def _respaldo_propio(respaldo: str | None) -> str | None:
    """El respaldo del registro solo vale si está dentro de la carpeta de respaldos de Brida."""
    if not respaldo:
        return None
    real = os.path.realpath(respaldo)
    base = os.path.realpath(_ruta_respaldos())
    try:
        if os.path.commonpath((real, base)) == base and real != base:
            return real
    except ValueError:
        pass
    return None


# ── dependencias fijadas ───────────────────────────────────────────────────────────────────


def _sha256_archivo(ruta: str) -> str:
    digest = hashlib.sha256()
    with open(ruta, "rb") as fh:
        for bloque in iter(lambda: fh.read(1 << 20), b""):
            digest.update(bloque)
    return digest.hexdigest()


def _rueda_valida(ruta: str, pin: dict) -> bool:
    try:
        return (
            os.path.isfile(ruta)
            and not os.path.islink(ruta)
            and os.path.getsize(ruta) == pin["tamano"]
            and _sha256_archivo(ruta) == pin["sha256"]
        )
    except OSError:
        return False


def _descargar_rueda(pin: dict, destino: str) -> None:
    """Descarga UNA rueda de la lista fija; el tamaño y el SHA-256 se comprueban después."""
    url = pin["url"]
    if not url.startswith(URL_PERMITIDA):
        raise ErrorAceleracion("red", "La dirección de la dependencia no está permitida.", url)
    peticion = urllib.request.Request(url, headers={"User-Agent": "Brida"})
    try:
        with urllib.request.urlopen(peticion, timeout=60) as respuesta:  # noqa: S310 — https fijo y comprobado
            datos = respuesta.read(pin["tamano"] + 1)
    except (OSError, ValueError) as exc:
        raise ErrorAceleracion(
            "red", f"No se pudo descargar {pin['nombre']}.", str(exc)
        ) from exc
    if len(datos) != pin["tamano"]:
        raise ErrorAceleracion(
            "integridad", f"{pin['nombre']} no tiene el tamaño esperado.", f"{len(datos)} bytes"
        )
    with open(destino, "wb") as fh:
        fh.write(datos)


def _preparar_ruedas(carpeta: str, *, sin_red: bool) -> str:
    """Deja en `carpeta` las ruedas fijadas, verificadas por tamaño y SHA-256.

    La caché solo se acepta si la rueda verifica; una que no, se borra y se vuelve a
    descargar (o falla en modo sin red). Lo descargado se verifica antes de guardarse.
    """
    cache = os.path.join(_ruta_cache(), "ruedas")
    os.makedirs(cache, mode=0o700, exist_ok=True)
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    for pin in DEPENDENCIAS_FIJADAS:
        en_cache = os.path.join(cache, pin["archivo"])
        destino = os.path.join(carpeta, pin["archivo"])
        if os.path.lexists(en_cache):
            if _rueda_valida(en_cache, pin):
                shutil.copyfile(en_cache, destino)
                if _rueda_valida(destino, pin):
                    continue
            os.remove(en_cache) if os.path.lexists(en_cache) else None
        if sin_red:
            raise ErrorAceleracion(
                "red",
                f"Falta {pin['nombre']} verificado en la caché y la instalación está en modo sin red.",
                "Prepara la instalación con red una vez.",
            )
        _descargar_rueda(pin, destino)
        if not _rueda_valida(destino, pin):
            os.remove(destino)
            raise ErrorAceleracion(
                "integridad",
                f"La rueda de {pin['nombre']} no coincide con el SHA-256 fijado.",
                pin["archivo"],
            )
        shutil.copyfile(destino, en_cache)
    return carpeta


def _comando_pip(python: str, auxiliar: str) -> list[str]:
    """pip de un entorno auxiliar desechable que apunta al Python de ComfyUI (el venv no trae pip)."""
    if not os.path.isfile(os.path.join(auxiliar, "bin", "python")):
        resultado = subprocess.run(
            rutas.orden_python("venv", auxiliar, interprete=python),
            capture_output=True,
            text=True,
            timeout=180,
            cwd=rutas.cwd_seguro(),
        )
        if resultado.returncode != 0:
            raise ErrorAceleracion(
                "instalacion",
                "No se pudo preparar pip para instalar las dependencias.",
                " ".join((resultado.stderr or "").split())[-300:],
            )
    return rutas.orden_python("pip", "--python", python, "--disable-pip-version-check",
                              interprete=os.path.join(auxiliar, "bin", "python"))


def _instalar_dependencias(python: str, ruedas: str, auxiliar: str, entorno: dict) -> None:
    """Instala SOLO las ruedas fijadas: sin índice, sin dependencias, exigiendo el hash."""
    os.makedirs(auxiliar, mode=0o700, exist_ok=True)
    requisitos = os.path.join(auxiliar, "requisitos-fijados.txt")
    with open(requisitos, "w", encoding="utf-8") as fh:
        for pin in DEPENDENCIAS_FIJADAS:
            fh.write(f"{pin['nombre']}=={pin['version']} --hash=sha256:{pin['sha256']}\n")
    orden = _comando_pip(python, auxiliar) + [
        "install",
        "--no-index",
        "--find-links",
        ruedas,
        "--no-deps",
        "--only-binary=:all:",
        "--require-hashes",
        "--no-input",
        "--no-cache-dir",
        "-r",
        requisitos,
    ]
    resultado = subprocess.run(
        orden, capture_output=True, text=True, timeout=300, env=entorno, cwd=rutas.cwd_seguro()
    )
    if resultado.returncode != 0:
        raise ErrorAceleracion(
            "dependencias",
            "No se pudieron instalar las dependencias fijadas.",
            " ".join(((resultado.stderr or "") + (resultado.stdout or "")).split())[-400:],
        )


def _entorno_instalador(tmp: str) -> dict:
    return {
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "HOME": tmp,
        "TMPDIR": tmp,
        "LANG": "es_ES.UTF-8",
        "LC_ALL": "es_ES.UTF-8",
        "PYTHONUNBUFFERED": "1",
        "PYTHONDONTWRITEBYTECODE": "1",
        "PIP_DISABLE_PIP_VERSION_CHECK": "1",
        "PIP_NO_INPUT": "1",
        "PIP_NO_CACHE_DIR": "1",
        # Sin red en `install.py`: con las dependencias ya instaladas no descarga nada, y si
        # intentara hacerlo falla en vez de traer lo que pip quiera.
        "PIP_NO_INDEX": "1",
        "ASFP8_SETUP_KEEP_TORCH": "1",
        "ASFP8_AUTOFIX": "0",
        "TORCH_EXTENSIONS_DIR": os.path.join(rutas.COMFYUI, "cache", "torch_extensions"),
    }


# ── activación ─────────────────────────────────────────────────────────────────────────────


def _activar(raiz: str, *, sin_red: bool) -> dict:
    python = _python_runtime(raiz)
    venv = _venv(raiz)
    if not os.path.isfile(python):
        raise ErrorAceleracion(
            "runtime", "El entorno de ComfyUI no tiene un intérprete válido."
        )
    respaldo = _respaldo_nuevo()
    ruta = ruta_nodo()
    base_nodos = os.path.dirname(ruta)
    os.makedirs(base_nodos, mode=0o700, exist_ok=True)
    temporal = os.path.join(base_nodos, f".{CARPETA_NODO}.instalando-{os.getpid()}")
    tmp = os.path.join(rutas.COMFYUI, "tmp", f"comfy-as-install-{os.getpid()}")
    shutil.rmtree(temporal, ignore_errors=True)
    shutil.rmtree(tmp, ignore_errors=True)
    os.makedirs(tmp, mode=0o700)
    try:
        manifiesto_antes = _manifiesto_venv(venv)
        torch_antes = _torch_venv(python)
        deps_antes = _versiones_venv(python)
        modo_respaldo = _respaldar_venv(venv, respaldo, manifiesto_antes)
    except BaseException:
        shutil.rmtree(respaldo, ignore_errors=True)
        shutil.rmtree(tmp, ignore_errors=True)
        raise
    try:
        fuente = _obtener_fuente(temporal, sin_red=sin_red)
        ruedas = _preparar_ruedas(os.path.join(tmp, "ruedas"), sin_red=sin_red)
        entorno = _entorno_instalador(tmp)
        auxiliar = os.path.join(tmp, "pip-auxiliar")
        _instalar_dependencias(python, ruedas, auxiliar, entorno)
        _instalar_paquete(python, temporal, entorno)
        despues = _torch_venv(python)
        for nombre in ("torch", "torchvision"):
            if torch_antes.get(nombre) != despues.get(nombre):
                raise ErrorAceleracion(
                    "torch",
                    f"El instalador cambió {nombre}; se cancela y se restaura el entorno.",
                    f"antes {torch_antes.get(nombre)}, después {despues.get(nombre)}",
                )
        deps_despues = _versiones_venv(python)
        for pin in DEPENDENCIAS_FIJADAS:
            if deps_despues.get(pin["nombre"]) != pin["version"]:
                raise ErrorAceleracion(
                    "dependencias",
                    "El complemento no quedó con las dependencias fijadas.",
                    f"{pin['nombre']}: esperado {pin['version']}, hay {deps_despues.get(pin['nombre'])}",
                )
        if _huella_arbol(temporal, sin_runtime=True) != ARBOL_SHA256:
            raise ErrorAceleracion(
                "integridad",
                "El instalador modificó el paquete; se cancela y se restaura el entorno.",
            )
        with open(os.path.join(temporal, ".brida-commit"), "w", encoding="utf-8") as fh:
            fh.write(COMMIT + "\n")
        manifiesto_despues = _manifiesto_venv(venv)
        os.replace(temporal, ruta)
        registro = {
            "version_esquema": 2,
            "instalada": True,
            "commit": COMMIT,
            "version": VERSION_PAQUETE,
            "licencia": LICENCIA,
            "ruta": ruta,
            "runtime": raiz,
            "respaldo": respaldo,
            "respaldo_modo": modo_respaldo,
            "fuente": fuente,
            "perfil_sha256": huella_perfil(),
            "torch_antes": torch_antes,
            "torch_despues": despues,
            "dependencias_antes": deps_antes,
            "dependencias_despues": deps_despues,
            "dependencias_fijadas": [
                {k: d[k] for k in ("nombre", "version", "sha256")} for d in DEPENDENCIAS_FIJADAS
            ],
            "venv_antes": manifiesto_antes,
            "venv_despues": manifiesto_despues,
            "instalada_en": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        }
        _guardar_estado(registro)
    except BaseException as fallo:
        shutil.rmtree(temporal, ignore_errors=True)
        _revertir_activacion(venv, respaldo, manifiesto_antes, fallo)
        raise
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return {
        "accion": "activar",
        "cambio": True,
        "mensaje": "Aceleración Apple Silicon instalada. Reinicia ComfyUI para usarla.",
        "commit": COMMIT,
        "version": VERSION_PAQUETE,
        "respaldo": respaldo,
    }


def _revertir_activacion(venv: str, respaldo: str, antes: dict, fallo: BaseException) -> None:
    """Deja el entorno como estaba. Si no puede, lo dice con el respaldo a mano (no se borra)."""
    try:
        if _manifiesto_venv(venv)["huella"] != antes["huella"]:
            _restaurar_venv(venv, respaldo, antes)
    except BaseException as exc:
        raise ErrorAceleracion(
            "restauracion",
            "La instalación falló y el entorno de ComfyUI no se pudo restaurar solo. "
            "El respaldo sigue intacto para restaurarlo a mano.",
            f"{respaldo}: {exc}; fallo original: {fallo}",
        ) from fallo
    shutil.rmtree(respaldo, ignore_errors=True)


def _instalar_paquete(python: str, ruta: str, entorno: dict) -> None:
    """Ejecuta el instalador del paquete con torch congelado y sin red.

    Las dependencias ya están instaladas (fijadas y con hash), así que `install.py`
    solo escribe su registro de «listo». Con `PIP_NO_INDEX=1` no puede traer nada más.
    """
    orden = [python, "-E", "-s", os.path.join(ruta, "install.py"), "--keep-torch"]
    try:
        resultado = subprocess.run(
            orden,
            cwd=ruta,
            env=entorno,
            capture_output=True,
            text=True,
            timeout=INSTALACION_MAX_S,
        )
    except subprocess.TimeoutExpired as exc:
        raise ErrorAceleracion(
            "instalacion", "El instalador tardó demasiado y se canceló."
        ) from exc
    except OSError as exc:
        raise ErrorAceleracion(
            "instalacion",
            "No se pudo ejecutar el instalador del complemento.",
            str(exc),
        ) from exc
    if resultado.returncode != 0:
        cola = " ".join(
            ((resultado.stderr or "") + " " + (resultado.stdout or "")).split()
        )[-400:]
        raise ErrorAceleracion(
            "instalacion", "El instalador del complemento falló.", cola
        )
    try:
        comprobacion = subprocess.run(
            [python, "-E", "-s", os.path.join(ruta, "install.py"), "--check"],
            cwd=ruta,
            env=entorno,
            capture_output=True,
            text=True,
            timeout=120,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise ErrorAceleracion(
            "instalacion", "No se pudo verificar la instalación.", str(exc)
        ) from exc
    if comprobacion.returncode != 0:
        raise ErrorAceleracion(
            "instalacion",
            "El complemento no quedó listo tras instalarlo.",
            " ".join((comprobacion.stdout or "").split())[-300:],
        )


# ── retirada ───────────────────────────────────────────────────────────────────────────────


def _retirar_dependencias_sueltas(python: str, venv: str, respaldo: str, antes: dict) -> list[str]:
    """Retirada quirúrgica cuando el entorno cambió después de activar: solo las dependencias del paquete.

    Quita las que no existían y, si ya estaban en otra versión, repone sus archivos desde el
    respaldo con la lista `RECORD` de aquella versión. Devuelve lo que hizo, para el informe.
    """
    hecho: list[str] = []
    os.makedirs(os.path.join(rutas.COMFYUI, "tmp"), mode=0o700, exist_ok=True)
    auxiliar = tempfile.mkdtemp(prefix="comfy-as-retirada-", dir=os.path.join(rutas.COMFYUI, "tmp"))
    try:
        ahora = _versiones_venv(python)
        for nombre in DEPENDENCIAS:
            previa = antes.get(nombre)
            actual = ahora.get(nombre)
            if actual is None or actual == previa:
                continue
            resultado = subprocess.run(
                _comando_pip(python, auxiliar) + ["uninstall", "--yes", nombre],
                capture_output=True,
                text=True,
                timeout=180,
                env=_entorno_instalador(auxiliar),
                cwd=rutas.cwd_seguro(),
            )
            if resultado.returncode != 0:
                raise ErrorAceleracion(
                    "retirada",
                    f"No se pudo retirar {nombre} del entorno.",
                    " ".join((resultado.stderr or "").split())[-300:],
                )
            hecho.append(f"retirado {nombre} {actual}")
            if previa is not None:
                _reponer_paquete(os.path.join(respaldo, "venv"), venv, nombre, previa)
                hecho.append(f"repuesto {nombre} {previa}")
    finally:
        shutil.rmtree(auxiliar, ignore_errors=True)
    return hecho


def _reponer_paquete(venv_respaldo: str, venv: str, nombre: str, version: str) -> None:
    """Copia los archivos de una versión previa de `nombre` desde el respaldo (según su RECORD)."""
    for base in _site_packages(venv_respaldo):
        for entrada in os.listdir(base):
            minus = entrada.lower().replace("_", "-")
            if not (minus.startswith(f"{nombre}-") and minus.endswith(".dist-info")):
                continue
            if not minus[: -len(".dist-info")].endswith(f"-{version}"):
                continue
            destino_base = os.path.join(venv, os.path.relpath(base, venv_respaldo))
            with open(os.path.join(base, entrada, "RECORD"), encoding="utf-8") as fh:
                lineas = [linea.split(",", 1)[0] for linea in fh if linea.strip()]
            for rel in lineas:
                origen = os.path.normpath(os.path.join(base, rel))
                if not origen.startswith(os.path.normpath(base) + os.sep):
                    continue
                destino = os.path.normpath(os.path.join(destino_base, rel))
                if not destino.startswith(os.path.normpath(destino_base) + os.sep):
                    continue
                if os.path.isfile(origen):
                    os.makedirs(os.path.dirname(destino), exist_ok=True)
                    shutil.copy2(origen, destino)
            return
    raise ErrorAceleracion(
        "restauracion", f"El respaldo no contiene {nombre} {version}.", venv_respaldo
    )


def _desactivar(raiz: str) -> dict:
    python = _python_runtime(raiz)
    venv = _venv(raiz)
    ruta = ruta_nodo()
    registro = _leer_estado()
    respaldo = _respaldo_propio(registro.get("respaldo"))
    if respaldo is None or not os.path.isdir(os.path.join(respaldo, "venv")):
        raise ErrorAceleracion(
            "respaldo",
            "No se encuentra el respaldo del entorno de ComfyUI; no se retira nada.",
            "El complemento sigue instalado. Revisa la carpeta de respaldos de Brida.",
        )
    antes = registro.get("venv_antes") or {}
    despues = registro.get("venv_despues") or {}
    destino = os.path.join(respaldo, "nodo-retirado")
    sufijo = 1
    while os.path.exists(destino):
        destino = os.path.join(respaldo, f"nodo-retirado-{sufijo}")
        sufijo += 1
    try:
        shutil.move(ruta, destino)
    except OSError as exc:
        raise ErrorAceleracion(
            "retirada", "No se pudo retirar la carpeta del complemento.", str(exc)
        ) from exc
    try:
        if _manifiesto_venv(venv)["huella"] == despues.get("huella") and antes.get("huella"):
            _restaurar_venv(venv, respaldo, antes)
            restauracion = "completa"
            hecho = ["entorno restaurado completo desde el respaldo"]
        else:
            hecho = _retirar_dependencias_sueltas(
                python, venv, respaldo, registro.get("dependencias_antes") or {}
            )
            restauracion = "parcial"
    except BaseException:
        # El entorno no se pudo dejar bien: el nodo vuelve a su sitio y el complemento sigue activo.
        if os.path.isdir(destino) and not os.path.exists(ruta):
            shutil.move(destino, ruta)
        raise
    if restauracion == "completa":
        shutil.rmtree(os.path.join(respaldo, "venv"), ignore_errors=True)
    registro.update(
        {
            "instalada": False,
            "retirada_en": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "respaldo_retirada": respaldo,
            "restauracion": restauracion,
        }
    )
    _guardar_estado(registro)
    return {
        "accion": "desactivar",
        "cambio": True,
        "mensaje": "Aceleración Apple Silicon retirada. El entorno vuelve a su estado anterior."
        if restauracion == "completa"
        else "Aceleración retirada. El entorno cambió después de activarla: solo se retiraron "
        "las dependencias del complemento.",
        "respaldo": respaldo,
        "restauracion": restauracion,
        "detalle": hecho,
    }


def despachar(argv: list[str], stdin=None) -> dict:
    """Puerta de `app_api` para las tres formas de la orden."""
    try:
        resto = argv[1:]
        if resto == ["estado", "--json"]:
            return estado()
        if resto == ["preparar", "--json-stdin"]:
            return preparar(_leer_json(stdin))
        if resto == ["aplicar", "--json-stdin"]:
            return aplicar(_leer_json(stdin))
        raise ErrorAceleracion(
            "entrada", "forma no admitida: usa estado, preparar o aplicar"
        )
    except ErrorAceleracion as exc:
        return _error(exc.codigo, exc.mensaje, exc.detalle)
    except ValueError as exc:
        return _error("entrada", str(exc))


def _leer_json(stdin) -> dict:
    if stdin is None:
        return {}
    try:
        texto = stdin.read(MAX_STDIN) if hasattr(stdin, "read") else str(stdin)
    except OSError as exc:
        raise ErrorAceleracion(
            "entrada", "No se pudo leer la entrada.", str(exc)
        ) from exc
    if len(texto) > MAX_STDIN:
        raise ErrorAceleracion("entrada", f"La entrada supera {MAX_STDIN} bytes.")
    if not texto.strip():
        return {}
    try:
        datos = json.loads(texto)
    except json.JSONDecodeError as exc:
        raise ErrorAceleracion("entrada", "La entrada no es un JSON válido.") from exc
    if not isinstance(datos, dict):
        raise ErrorAceleracion("entrada", "La entrada debe ser un objeto JSON.")
    return datos
