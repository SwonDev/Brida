"""Entorno aislado de instalación y fases de `motor instalar`: uv, Python gestionado, requisitos y locks,
atestaciones."""

from __future__ import annotations

import contextlib
import os
import re
import subprocess

from . import rutas
from . import cliente_github

from .motores_registro import PYTHON_ENTORNOS, SinMotor, _clave_version, registro, resolver
from .motores_destino import _exigir_destino, carpeta, en_raiz_nvme
from .motores_versiones import attestacion_pep740_esperada


def aislado_para(binario: str | None, raiz: str) -> dict:
    """Cachés aisladas (`entorno_aislado`) para un motor cuyo binario vive en la raíz de runtimes del volumen de
    datos: la generación y la prueba de humo usan así el mismo entorno, tanto durante la migración (antes del cambio)
    como después."""
    return entorno_aislado(raiz) if binario and en_raiz_nvme(binario) else {}


def _uvx() -> str:
    from . import base
    c = base.ejecutable("uvx")
    if c:
        return c
    raise SinMotor("no encuentro uvx para verificar la atestación PEP 740 de la rueda")


def _verificar_atestacion_github(repo: str, paquete: str) -> None:
    """La atestación de procedencia del archivo ya descargado, emitida para ese repositorio. Falla cerrado: sin
    `gh` o sin atestación verificable no se instala."""
    gh = cliente_github._gh()
    if not gh:
        raise SinMotor("no encuentro gh para comprobar la atestación de GitHub; no se instala")
    try:
        r = subprocess.run([gh, "attestation", "verify", paquete, "--repo", repo], capture_output=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise SinMotor(f"no se pudo comprobar la atestación de GitHub ({type(e).__name__}); no se instala") from e
    if r.returncode:
        raise SinMotor("la atestación de GitHub no se verificó; no se instala")


def _verificar_attestacion_pypi(m: dict, origen: dict, ruta: str, al_progreso=None) -> None:
    """MOTOR-RAPID: en la vía de instalación, verifica la atestación PEP 740 de la rueda ya descargada con
    `pypi-attestations verify pypi`, exigiendo la identidad esperada del repo oficial
    (`origen.attestacion_pep740.repositorio`). Falla cerrado: sin atestación verificable no hay instalación. La
    rueda ya se verificó contra el sha256 fijado, así que la atestación ata ESE artefacto al repo que lo publicó."""
    esperada = attestacion_pep740_esperada(origen, m.get("nombre", ""))
    if esperada is None:
        return
    if al_progreso:
        al_progreso("verificando la atestación PEP 740 de la rueda (pypi-attestations)")
    orden = [
        _uvx(),
        "--from",
        "pypi-attestations==0.0.32",
        "pypi-attestations",
        "verify",
        "pypi",
        ruta,
        "--repository",
        esperada["repositorio"],
    ]
    raiz = _RAIZ_CACHE or os.path.dirname(os.path.dirname(ruta))
    entorno = {**entorno_instalacion(), "UV_CACHE_DIR": os.path.join(raiz, "uv")}
    r = subprocess.run(orden, capture_output=True, text=True, timeout=600, env=entorno)
    if r.returncode != 0:
        raise SinMotor(
            f"{m.get('nombre', '')}: la atestación PEP 740 no se verificó "
            f"({(r.stderr or r.stdout).strip()[-300:]}); no se instala"
        )


_RAIZ_CACHE: str | None = None  # mientras se instala un runtime dedicado: su carpeta de cachés en el volumen de datos


def entorno_aislado(raiz: str) -> dict:
    """HOME, XDG, pip, uv, torch, HF y temporales bajo `raiz` (en el volumen de datos): nada de cachés bajo ~."""
    rutas_cache = {
        "HOME": "home",
        "XDG_CACHE_HOME": "cache",
        "XDG_CONFIG_HOME": "config",
        "XDG_DATA_HOME": "datos",
        "XDG_STATE_HOME": "estado",
        "PIP_CACHE_DIR": "pip",
        "UV_CACHE_DIR": "uv",
        "TORCH_HOME": "torch",
        "HF_HOME": "hf",
        "MPLCONFIGDIR": "matplotlib",
        "TMPDIR": "tmp",
    }
    env = {}
    for clave, sub in rutas_cache.items():
        env[clave] = os.path.join(raiz, sub)
        os.makedirs(env[clave], mode=0o700, exist_ok=True)
    return env


def entorno_instalacion(raiz_cache: str | None = None) -> dict:
    """Entorno mínimo para clonar e instalar: sin credenciales (ni HF_TOKEN ni las de git), sin preguntas de git y
    con las cachés de pesos en el volumen de datos, por si alguna dependencia descargara algo al importarse. Con `raiz_cache`
    (o durante la instalación de un runtime dedicado), TODAS las cachés y el HOME del proceso van ahí."""
    h = rutas.H
    env = {
        "PATH": f"/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:{h}/.local/bin",
        "HOME": h,
        "LANG": "C.UTF-8",
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_CONFIG_NOSYSTEM": "1",
        "HF_HUB_CACHE": rutas.HF_HUB,
        "HF_HUB_OFFLINE": "1",
        "TORCH_HOME": os.path.join(rutas.NVME, "torch"),
        "MAKEFLAGS": "-j2",
        "CMAKE_BUILD_PARALLEL_LEVEL": "2",
        "UV_NO_PROGRESS": "1",
        "UV_NO_CONFIG": "1",  # un uv.toml en la carpeta actual o en la del usuario no cambia de dónde se instala
        # Los entornos usan un Python que instala uv en el almacén de Brida, el mismo para todos los motores. Está fuera
        # de las cachés porque cada entorno enlaza a él: borrarlo los rompería.
        "UV_PYTHON_PREFERENCE": "only-managed",
        "UV_PYTHON_INSTALL_DIR": os.path.join(rutas.RUNTIMES, "uv-python"),
    }
    raiz = raiz_cache or _RAIZ_CACHE
    if raiz:
        env.update(entorno_aislado(raiz))
        # También la caché de pesos (el entorno base la dejaba en la real) y las herramientas propias de uv.
        env["HF_HUB_CACHE"] = os.path.join(raiz, "hf", "hub")
        env["UV_TOOL_DIR"] = os.path.join(raiz, "uv-tools")
    return env


def _raiz_fase(ident: str, catalogo: dict | None = None) -> str | None:
    """Carpeta de cachés de una fase de `motor instalar` para `ident`; `None` si no es un motor
    del registro."""
    entrada = (catalogo if catalogo is not None else registro()).get(ident) or {}
    if entrada.get("gestion") != "registro":
        return None
    if catalogo is not None:
        nombre = entrada.get("carpeta") if isinstance(entrada.get("carpeta"), str) else ident
        base = rutas.RUNTIMES_DEDICADOS if entrada.get("clase") == "runtime_dedicado" else rutas.RUNTIMES
        return os.path.join(base, nombre or ident, ".cache")
    _exigir_destino(ident, "las cachés de la fase solo van allí; no se escribe en ~")
    return os.path.join(carpeta(ident), ".cache")


@contextlib.contextmanager
def fase_motor(ident: str, *, catalogo: dict | None = None):
    """Fija las cachés de una fase de `motor instalar` (proponer, validar, instalar y humo) en la carpeta del motor.

    `_correr` y `_ayuda` construyen su entorno con `entorno_instalacion()`, que con `_RAIZ_CACHE` manda HOME, XDG,
    pip, uv, HF, torch y TMPDIR a `<carpeta del motor>/.cache` (en el volumen de datos para los dedicados): nada de
    `~/.cache` ni `~/Library/Caches`. Se usa en TODAS las fases, no solo al instalar; sin el volumen, falla cerrado.
    """
    global _RAIZ_CACHE
    anterior = _RAIZ_CACHE
    canonico = resolver(str(ident or ""))
    raiz = _raiz_fase(canonico, catalogo)
    if raiz:
        os.makedirs(raiz, mode=0o700, exist_ok=True)
    _RAIZ_CACHE = raiz
    try:
        yield raiz
    finally:
        _RAIZ_CACHE = anterior


def _uv() -> str:
    from . import base
    c = base.ejecutable("uv")
    if c:
        return c
    raise SinMotor("no encuentro uv para crear el entorno del motor")


def _correr(orden: list[str], cwd: str | None = None, timeout: int = 1800) -> str:
    r = subprocess.run(orden, cwd=cwd, env=entorno_instalacion(), capture_output=True, text=True, timeout=timeout)
    if r.returncode != 0:
        raise SinMotor(
            f"{os.path.basename(orden[0])} {orden[1] if len(orden) > 1 else ''} falló: "
            f"{(r.stderr or r.stdout).strip()[-300:]}"
        )
    return r.stdout


def python_gestionado(serie: str = PYTHON_ENTORNOS) -> str:
    """Ruta del Python `serie` del almacén de Brida, para lo que no crea su entorno con uv; lo instala si falta."""
    buscar = [_uv(), "python", "find", "--no-project", serie]
    try:
        return _correr(buscar, timeout=60).strip()
    except SinMotor:
        _correr([buscar[0], "python", "install", "--quiet", "--no-bin", serie], timeout=900)
        return _correr(buscar, timeout=60).strip()


_RE_EXTRA = re.compile(r"[a-z0-9][a-z0-9_-]{0,40}")


_RE_REQUISITO_ADICIONAL = re.compile(
    r"[A-Za-z0-9][A-Za-z0-9_.-]{0,80}(?:==|>=|~=)[0-9][A-Za-z0-9.+!-]{0,40}"
    r"(?:,<[0-9][A-Za-z0-9.+!-]{0,40})?"
)


def requisitos_lista(m: dict) -> list[str]:
    """`origen.requisitos_lista` del registro: requisitos de PyPI con versión fijada o acotada (sin URL, ni índices,
    ni opciones: nada que cambie de dónde se baja)."""
    lista = list((m.get("origen") or {}).get("requisitos_lista") or [])
    if not lista or not all(
        isinstance(r, str)
        and re.fullmatch(
            r"[A-Za-z0-9][A-Za-z0-9_.\-\[\],]{0,80}"
            r"(==|>=|~=)[0-9][A-Za-z0-9.+!-]{0,40}"
            r"(,<[0-9][A-Za-z0-9.+!-]{0,40})?",
            r,
        )
        for r in lista
    ):
        raise SinMotor("requisitos_lista: cada línea, un paquete con ==, >= o ~= y su versión")
    return lista


# El registro puede fijar un lock con hashes por arquitectura (`origen.lock_referencia`). Entonces `motor instalar`
# instala ESE entorno en vez de volver a resolver `requisitos_lista`, así que lo medido es lo que se instala.
LOCK_REGISTRO = re.compile(r"(?:[A-Za-z0-9][A-Za-z0-9._-]{0,40}/)*[A-Za-z0-9][A-Za-z0-9._-]{0,80}\.lock\Z")


# Junto al `requisitos.lock` de una versión: con ese entorno, el motor hizo su trabajo (`prueba_oficio`).
OFICIO = "oficio.json"
FIJADO = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*==[^\s;\\]+", re.MULTILINE)


def lock_del_registro(m: dict) -> str | None:
    """Ruta del lock con hashes del registro, si lo fija. La del registro es relativa a la raíz de la librería
    (`gestor_modelos/locks/…`). Una ruta absoluta, con `..` o que no esté en el árbol falla cerrado."""
    valor = (m.get("origen") or {}).get("lock_referencia")
    if valor is None:
        return None
    if not isinstance(valor, str) or not LOCK_REGISTRO.fullmatch(valor) or ".." in valor.split("/"):
        raise SinMotor(f"{m.get('nombre', '?')}: origen.lock_referencia no es una ruta relativa de lock válida")
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ruta = os.path.join(raiz, valor)
    if not os.path.isfile(ruta):
        raise SinMotor(f"{m.get('nombre', '?')}: el lock del registro no está en el árbol ({valor})")
    return ruta


def conjunto_probado(m: dict, etapa: str) -> str:
    """Las versiones de dependencias con las que el motor ya hizo su trabajo: las de la versión activa, si en este Mac pasó
    la prueba de su oficio, o las que Brida trae probadas (`origen.conjunto`). Vacío si no hay ninguna.

    Al resolver son una preferencia, no un límite: solo se mueve lo que pida la versión nueva del motor o tenga un aviso de
    seguridad. Así una versión mayor recién publicada de una dependencia no entra sin que nadie la haya probado."""
    activa = os.path.join(os.path.dirname(etapa), "actual")
    valor = (m.get("origen") or {}).get("conjunto")
    if valor is not None and (not isinstance(valor, str) or not LOCK_REGISTRO.fullmatch(valor)):
        raise SinMotor(f"{m.get('nombre', '?')}: origen.conjunto no es una ruta relativa de lock válida")
    rutas_ = [os.path.join(activa, "requisitos.lock")] if os.path.isfile(os.path.join(activa, OFICIO)) else []
    if valor:
        rutas_.append(os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), valor))
    for ruta in rutas_:
        with contextlib.suppress(OSError, UnicodeDecodeError), open(ruta, encoding="utf-8") as f:
            # Solo los paquetes de PyPI: la rueda del propio motor (oMLX) y lo que viene por git no son de otra versión.
            return "".join(f"{fijado}\n" for fijado in FIJADO.findall(f.read()))
    return ""


def leer_lock(texto: str) -> dict[str, tuple[str, list[str]]]:
    """El lock por paquete: `{nombre: (versión, [sha256…])}`. Exige versión exacta y al menos un hash por paquete:
    `--require-hashes` no admite otra cosa."""
    res: dict[str, tuple[str, list[str]]] = {}
    actual = None
    for linea in texto.splitlines():
        limpia = linea.strip()
        if not limpia or limpia.startswith("#"):
            continue
        if not linea[:1].isspace():
            partes = re.fullmatch(r"([A-Za-z0-9][A-Za-z0-9._-]*)==([0-9][A-Za-z0-9.+!-]*)\s*\\?", limpia)
            if not partes:
                raise SinMotor(f"el lock tiene una línea que no fija una versión exacta: {limpia[:80]}")
            actual = re.sub(r"[-_.]+", "-", partes.group(1)).lower()
            res[actual] = (partes.group(2), [])
        elif actual is not None and limpia.startswith("--hash=sha256:"):
            res[actual][1].append(limpia.split(":", 1)[1])
    sin_hash = sorted(n for n, (_, hashes) in res.items() if not hashes)
    if not res or sin_hash:
        raise SinMotor(f"el lock no sirve para --require-hashes (sin hash: {', '.join(sin_hash) or 'ningún paquete'})")
    return res


def _version_cumple(version: str, requisito: str) -> bool:
    """¿La versión del lock cumple la línea del registro (`==`, `>=` o `~=`, y el `<` opcional de la serie)?"""
    partes = re.fullmatch(
        r"([A-Za-z0-9][A-Za-z0-9_.\-\[\]]*)(==|>=|~=)([0-9][A-Za-z0-9.+!-]{0,40})"
        r"(,<([0-9][A-Za-z0-9.+!-]{0,40}))?",
        requisito,
    )
    if not partes:
        return False
    op, pedida, tope = partes.group(2), partes.group(3), partes.group(5)
    clave = _clave_version(version)
    if op == "==":
        return clave == _clave_version(pedida)
    if op == ">=":
        return clave >= _clave_version(pedida) and (not tope or clave < _clave_version(tope))
    return clave[:2] == _clave_version(pedida)[:2] and (not tope or clave < _clave_version(tope))  # ~=


def lock_cumple_requisitos(lock: dict[str, tuple[str, list[str]]], requisitos: list[str]) -> None:
    """El lock tiene que ser la resolución de `requisitos_lista`: cada línea, con una versión que la cumpla. Si no, el
    registro se contradice y no se instala nada (lo medido dejaría de ser lo instalado)."""
    for requisito in requisitos:
        partes = re.fullmatch(r"([A-Za-z0-9][A-Za-z0-9_.\-\[\]]*)(==|>=|~=).*", str(requisito))
        if not partes:
            raise SinMotor(f"requisitos_lista trae una línea que no sé contrastar con el lock: «{str(requisito)[:80]}»")
        nombre = re.sub(r"[-_.]+", "-", partes.group(1).split("[")[0]).lower()
        fila = lock.get(nombre)
        if fila is None:
            raise SinMotor(f"el lock del registro no fija «{nombre}», que pide requisitos_lista")
        if not _version_cumple(fila[0], requisito):
            raise SinMotor(
                f"el lock fija {nombre}=={fila[0]} y requisitos_lista pide «{requisito}»; "
                f"el registro se contradice y no se instala"
            )


def requisitos_pypi(m: dict, version: str) -> list[str]:
    """Lo que entra en `requisitos.in` de un motor de PyPI. El paquete con sus `extras` del registro
    (mlx-audio[server,stt,tts]) y sus `adicionales` estables fijados o acotados (`>=`, `~=`, `==`). Se resuelven en el
    mismo lock con hashes y solo ruedas; la propuesta de `motor instalar` los ata en su huella."""
    origen = m.get("origen") or {}
    extras = sorted(origen.get("extras") or [])
    adicionales = list(origen.get("adicionales") or [])
    if not all(isinstance(e, str) and _RE_EXTRA.fullmatch(e) for e in extras):
        raise SinMotor("extras no válidos en el registro")
    if not all(isinstance(a, str) and _RE_REQUISITO_ADICIONAL.fullmatch(a) for a in adicionales):
        raise SinMotor("los paquetes adicionales necesitan una versión exacta o un rango acotado y válido")
    principal = f"{origen['paquete']}[{','.join(extras)}]=={version}" if extras else f"{origen['paquete']}=={version}"
    return [principal, *adicionales]
