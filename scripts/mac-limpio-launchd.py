"""Un launchd de mentira para `mac-limpio.sh`: guarda las tareas en una carpeta y lanza sus procesos de verdad.

    mac-limpio-launchd.py <carpeta de estado> <orden de launchctl> [argumentos…]
    mac-limpio-launchd.py <carpeta de estado> terminar-todo

El de verdad registraría estas tareas en la sesión de quien ejecuta la prueba. Este entiende las órdenes que usa Brida,
con sus códigos de salida, y no hace nada por su cuenta: ni horarios ni carpetas vigiladas (se piden con `kickstart`).
"""
import json
import os
import plistlib
import signal
import subprocess
import sys
import time

ESTADO = sys.argv[1]
NO_CARGADA, YA_CARGADA = 113, 37


def ficha(etiqueta: str) -> str:
    return os.path.join(ESTADO, etiqueta + ".json")


def leer(etiqueta: str) -> dict | None:
    try:
        with open(ficha(etiqueta), encoding="utf-8") as archivo:
            return json.load(archivo)
    except FileNotFoundError:
        return None


def guardar(etiqueta: str, datos: dict) -> None:
    temporal = f"{ficha(etiqueta)}.{os.getpid()}"
    with open(temporal, "w", encoding="utf-8") as archivo:
        json.dump(datos, archivo)
    os.replace(temporal, ficha(etiqueta))


def vivo(pid: int | None) -> bool:
    if not pid:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def parar(datos: dict) -> None:
    """Para el proceso y lo que haya lanzado: cada tarea tiene su propio grupo."""
    for senal, plazo in ((signal.SIGTERM, 15), (signal.SIGKILL, 5)):
        if not vivo(datos.get("pid")):
            return
        os.killpg(datos["pid"], senal)
        limite = time.monotonic() + plazo
        while vivo(datos["pid"]) and time.monotonic() < limite:
            time.sleep(0.05)


def lanzar(etiqueta: str, datos: dict) -> None:
    with open(datos["ruta"], "rb") as archivo:
        tarea = plistlib.load(archivo)
    entorno = {clave: os.environ[clave] for clave in ("HOME", "TMPDIR", "USER", "LOGNAME", "LANG")}
    entorno.update(tarea.get("EnvironmentVariables") or {})
    with open(tarea.get("StandardOutPath") or os.devnull, "ab") as registro:
        proceso = subprocess.Popen(tarea["ProgramArguments"], env=entorno, cwd="/", stdin=subprocess.DEVNULL,
                                   stdout=registro, stderr=registro, start_new_session=True)
    guardar(etiqueta, {**datos, "pid": proceso.pid})


def main(orden: str, argumentos: list[str]) -> int:
    os.makedirs(ESTADO, exist_ok=True)
    if orden == "terminar-todo":
        for nombre in os.listdir(ESTADO):
            if nombre.endswith(".json"):
                parar(leer(nombre.removesuffix(".json")) or {})
        return 0
    if orden == "bootstrap":
        # Desde macOS 27, uno con la marca de lo bajado de Internet no se carga.
        marcas = subprocess.run(["/usr/bin/xattr", argumentos[1]], capture_output=True, text=True, check=False)
        if "com.apple.quarantine" in marcas.stdout.split():
            print("Bootstrap failed: 5: Input/output error", file=sys.stderr)
            return 5
        with open(argumentos[1], "rb") as archivo:
            tarea = plistlib.load(archivo)
        if leer(tarea["Label"]) is not None:
            print("Bootstrap failed: 37: Operation already in progress", file=sys.stderr)
            return YA_CARGADA
        datos = {"ruta": argumentos[1], "pid": None}
        guardar(tarea["Label"], datos)
        if tarea.get("RunAtLoad"):
            lanzar(tarea["Label"], datos)
        return 0
    if orden not in ("bootout", "print", "list", "kickstart", "kill"):
        print(f"launchctl de prueba: orden sin preparar «{orden}»", file=sys.stderr)
        return 64
    etiqueta = argumentos[-1].rsplit("/", 1)[-1]
    datos = leer(etiqueta)
    if datos is None:
        print(f'Could not find service "{etiqueta}" in domain for port', file=sys.stderr)
        return NO_CARGADA
    if orden == "print":
        print(f"{argumentos[-1]} = {{\n\tpath = {datos['ruta']}")
        print(f"\tstate = running\n\tpid = {datos['pid']}\n}}" if vivo(datos["pid"]) else "\tstate = not running\n}")
    elif orden == "list":
        print("{\n" + (f'\t"PID" = {datos["pid"]};\n' if vivo(datos["pid"]) else "") + f'\t"Label" = "{etiqueta}";\n}};')
    elif orden == "bootout":
        parar(datos)
        os.unlink(ficha(etiqueta))
    elif orden == "kill" and vivo(datos["pid"]):
        nombre = argumentos[0].removeprefix("SIG")
        os.kill(datos["pid"], int(nombre) if nombre.isdigit() else signal.Signals["SIG" + nombre])
    elif orden == "kickstart":
        if "-k" in argumentos:
            parar(datos)
        if not vivo(datos["pid"]):
            lanzar(etiqueta, datos)
    return 0


sys.exit(main(sys.argv[2], sys.argv[3:]))
