"""Un motor nativo que solo publica su código: se compila aquí, con la cadena que fija el registro, encerrado y sin red.

La receta vive en `origen.compilacion`. La cadena se baja con su sha256 y se borra al acabar: en la carpeta del motor solo
queda su programa y sus licencias. La cadena de otros solo se ejecuta en el recinto de `aislamiento`: con salida por HTTPS para traer
las dependencias, que el proyecto ata a su commit, y sin red para compilar. El resultado tampoco sale de él.
"""
from __future__ import annotations

import contextlib
import os
import re
import shutil
import signal
import stat
import subprocess

from . import aislamiento
from .motores_construccion import _descargar, _extraer_tar, _traer_codigo
from .motores_registro import NOMBRE_SEGURO, SinMotor

_ARGUMENTO = re.compile(r"[A-Za-z0-9_./=-]{1,80}\Z")
_SUMA = re.compile(r"[0-9a-f]{64}\Z")
_VERSION = re.compile(r"\d+(?:\.\d+){1,3}\Z")
PLAZO_S = 1800


def cadena(origen: dict) -> dict:
    """La cadena de compilación del registro, validada: {nombre, version, url, sha256, bytes, programa}."""
    c = (origen.get("compilacion") or {}).get("cadena") or {}
    valida = (isinstance(c.get("nombre"), str) and _VERSION.fullmatch(str(c.get("version") or ""))
              and _SUMA.fullmatch(str(c.get("sha256") or "")) and isinstance(c.get("bytes"), int) and c["bytes"] > 0
              and NOMBRE_SEGURO.fullmatch(str(c.get("programa") or ""))
              and re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", str(c.get("repo") or ""))
              and NOMBRE_SEGURO.fullmatch(str(c.get("archivo") or "").replace("{version}", "0")))
    if not valida:
        raise SinMotor("el registro no fija bien la cadena de compilación; no se instala")
    archivo = c["archivo"].replace("{version}", c["version"])
    return {**c, "archivo": archivo,
            "url": f"https://github.com/{c['repo']}/releases/download/v{c['version']}/{archivo}"}


def _argumentos(receta: dict, clave: str) -> list[str]:
    lista = receta.get(clave) or []
    if not isinstance(lista, list) or not all(isinstance(a, str) and _ARGUMENTO.fullmatch(a) and ".." not in a
                                              for a in lista):
        raise SinMotor(f"la receta de compilación trae un argumento no permitido en «{clave}»; no se instala")
    return lista


def _entorno(casa: str, *carpetas: str) -> dict[str, str]:
    """HOME y temporales propios, sin credenciales ni la configuración de git de la persona."""
    temporal = os.path.join(casa, "tmp")
    os.makedirs(temporal, mode=0o700, exist_ok=True)
    return {"HOME": casa, "TMPDIR": temporal, "LANG": "C.UTF-8", "PATH": os.pathsep.join((*carpetas, "/usr/bin", "/bin")),
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0"}


def _correr(orden: list[str], que: str, **opciones) -> None:
    """Ejecuta una fase y, acabe como acabe, no deja vivo a su grupo de procesos."""
    with subprocess.Popen(orden, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                          errors="replace", start_new_session=True, **opciones) as proceso:
        try:
            salida, _ = proceso.communicate(timeout=PLAZO_S)
        except subprocess.TimeoutExpired as e:
            raise SinMotor(f"{que} no terminó en {PLAZO_S // 60} minutos; no se instala") from e
        finally:
            with contextlib.suppress(ProcessLookupError, PermissionError):
                os.killpg(proceso.pid, signal.SIGKILL)
    if proceso.returncode != 0:
        raise SinMotor(f"{que} falló ({salida.strip()[-300:]}); no se instala")


def _recoger(codigo: str, nombre: str, destino: str) -> None:
    """Copia lo que dejó el compilador. Es código ajeno: pudo dejar un enlace, o un proceso que cambie los archivos mientras se
    miran, así que se comprueba y se copia del mismo descriptor, sin seguir enlaces."""
    try:
        carpeta = os.open(codigo, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            descriptor = os.open(nombre, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=carpeta)
        finally:
            os.close(carpeta)
    except OSError as e:
        raise SinMotor(f"la compilación no dejó {nombre}; no se instala") from e
    ficha = os.fstat(descriptor)
    if not stat.S_ISREG(ficha.st_mode) or ficha.st_nlink != 1:
        os.close(descriptor)
        raise SinMotor(f"la compilación no dejó {nombre}; no se instala")
    with open(descriptor, "rb") as origen, open(destino, "xb") as copia:
        shutil.copyfileobj(origen, copia)
    os.chmod(destino, 0o755 if ficha.st_mode & stat.S_IXUSR else 0o644)


def instalar(m: dict, info: dict, etapa: str, al_progreso=None) -> dict:
    """Deja en `etapa` el programa compilado y sus licencias. Devuelve lo que se anota en `motores-instalados.json`."""
    avisar = al_progreso or (lambda _texto: None)
    origen = m["origen"]
    receta, pieza = origen["compilacion"], cadena(origen)
    traer, compilar = _argumentos(receta, "dependencias"), _argumentos(receta, "orden")
    conserva = [m["binario"], *_argumentos(receta, "conserva")]
    if not compilar or any("/" in nombre for nombre in conserva):
        raise SinMotor("la receta de compilación está incompleta; no se instala")
    # Traer y compilar no comparten ninguna carpeta: lo que quedara vivo de la fase con red no llega a lo que se compila.
    trabajo = os.path.join(etapa, "compilacion")
    herramientas, traido, compilado = (os.path.join(trabajo, n) for n in ("cadena", "traido", "compilado"))
    os.makedirs(herramientas)
    os.makedirs(traido)

    def fase(raiz: str, argumentos: list[str], que: str, **opciones) -> None:
        recinto = aislamiento.orden(datos=raiz, lectura={"CADENA": herramientas}, **opciones)
        _correr([*recinto, programa, *argumentos], que, cwd=os.path.join(raiz, "codigo"),
                env=_entorno(os.path.join(raiz, "casa"), herramientas))

    try:
        avisar(f"descargando {pieza['nombre']} {pieza['version']}, que compila {m['nombre']}")
        archivo = os.path.join(trabajo, "cadena.tar.gz")
        _descargar(pieza["url"], archivo, pieza["sha256"], pieza["bytes"])
        _extraer_tar(archivo, herramientas)
        os.unlink(archivo)
        programa = os.path.join(herramientas, pieza["programa"])
        if not os.path.isfile(programa):
            raise SinMotor(f"la cadena no trae {pieza['programa']}; no se instala")
        _traer_codigo(m, origen, info, os.path.join(traido, "codigo"), al_progreso)
        if traer:
            avisar(f"descargando las dependencias de {m['nombre']}")
            fase(traido, traer, "la descarga de las dependencias", descarga=True)
        # Encerrada también: un enlace puesto a mitad de la copia no alcanza ningún archivo de la persona.
        os.makedirs(compilado)
        _correr([*aislamiento.orden(datos=compilado, lectura={"TRAIDO": traido}), "/bin/cp", "-Rp", f"{traido}/.", compilado],
                "la copia de lo descargado", cwd="/", env={"PATH": "/usr/bin:/bin"})
        avisar(f"compilando {m['nombre']} sin red")
        fase(compilado, compilar, "la compilación")
        codigo = os.path.join(compilado, "codigo")
        for nombre in conserva:
            _recoger(codigo, nombre, os.path.join(etapa, nombre))
    finally:
        shutil.rmtree(trabajo, ignore_errors=True)
    return {"commit": info.get("commit"), "compilado_con": f"{pieza['nombre']} {pieza['version']}",
            "cadena_sha256": pieza["sha256"]}


def ejecutar_encerrado(binario: str, argumentos: list[str], datos: str, plazo_s: float = 120) -> subprocess.CompletedProcess:
    """El programa ya compilado, sin red y con `datos` como única carpeta donde puede escribir."""
    return subprocess.run(
        [*aislamiento.orden(datos=datos, lectura={"MOTOR": os.path.dirname(os.path.abspath(binario))}), binario, *argumentos],
        capture_output=True, text=True, errors="replace", timeout=plazo_s, cwd=datos, env=_entorno(datos))
