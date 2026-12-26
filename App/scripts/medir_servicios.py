"""Mide la validación y la primera respuesta de gestores sin modelos, en una casa desechable."""
import argparse
import contextlib
import http.client
import json
import os
import plistlib
import shutil
import socket
import subprocess
import tempfile
import time
from pathlib import Path

from sello_servicios import sellar

AQUI = Path(__file__).resolve().parent
RAIZ = AQUI.parents[1]
INSTANCIAS = ("mcode", "omp", "gentle-shell", "programar", "dsh")


def preparar(app, python):
    contenido = app / "Contents"
    recursos = contenido / "Resources"
    (contenido / "MacOS").mkdir(parents=True)
    shutil.copyfile("/usr/bin/true", contenido / "MacOS/Brida")
    (contenido / "MacOS/Brida").chmod(0o755)
    (contenido / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleExecutable": "Brida", "CFBundleIdentifier": "dev.example.servicios",
        "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
    }))
    shutil.copytree(python, recursos / "python", symlinks=True)
    shutil.copytree(RAIZ / "backend", recursos / "backend", symlinks=True,
                    ignore=shutil.ignore_patterns("rust", "terminal", "pruebas", "__pycache__", "tmp"))
    # Los puertos efímeros no se deben comunicar a ninguna herramienta instalada.
    for orden in (recursos / "backend/bin").iterdir():
        if orden.name != "mcode-servidor" and not orden.is_dir():
            orden.unlink()
    shutil.copytree(RAIZ / "App/Sources/GestorModelos/Resources", recursos / "GestorModelos_GestorModelos.bundle")
    sellar(app)
    subprocess.run(["codesign", "-f", "-s", "-", str(app)], check=True)


def comprobar(orden, app):
    backend = app / "Contents/Resources/backend"
    # Confirma que el camino rápido no cae silenciosamente en la comprobación completa.
    icono = app / "Contents/Resources/GestorModelos_GestorModelos.bundle/adicional.png"
    icono.touch()
    try:
        subprocess.run(orden, check=True)
        if subprocess.run([*orden[:-1], "antes"]).returncode != 77:
            raise RuntimeError("La comparación completa no detectó el recurso añadido")
    finally:
        icono.unlink()
    for ruta in (backend / "bin/mcode-servidor", backend / "gestor_modelos/motores.json"):
        original = ruta.read_bytes()
        try:
            ruta.write_bytes(original[:-1] + bytes([original[-1] ^ 1]))
            if subprocess.run(orden).returncode != 77:
                raise RuntimeError(f"No se rechazó el cambio en {ruta.name}")
        finally:
            ruta.write_bytes(original)
        subprocess.run(orden, check=True)
        print(f"Cambio rechazado y restauración aceptada en {ruta.name}")
    # Ni siquiera recalcular un sello para los datos cambiados debe bastar sin volver a firmar.
    plist = app / "Contents/Info.plist"
    info = plist.read_bytes()
    try:
        ruta.write_bytes(original + b" ")
        sellar(app)
        if subprocess.run(orden).returncode != 77:
            raise RuntimeError("Se aceptó un sello sustituido en Info.plist")
    finally:
        ruta.write_bytes(original)
        plist.write_bytes(info)
    for enlace in (False, True):
        extra = backend / "gestor_modelos/extra.py"
        if enlace:
            extra.symlink_to("motores.json")
        else:
            extra.touch()
        try:
            if subprocess.run(orden).returncode != 77:
                raise RuntimeError("Se admitió un archivo añadido")
        finally:
            extra.unlink()
    if subprocess.run([orden[0], app, "dev.example.otra", "después"]).returncode != 77:
        raise RuntimeError("Se admitió otro identificador")


def cerrar(proceso):
    if proceso.poll() is None:
        proceso.terminate()
        try:
            proceso.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proceso.kill()
            proceso.wait()


def medir(orden, casa, cantidad, servicios):
    with contextlib.ExitStack() as pila:
        entorno = {"HOME": str(casa), "PATH": "/usr/bin:/bin", "BRIDA_TMP": str(casa),
                   "GESTOR_PRUEBA": str(casa / "pruebas-gestor"), "BRIDA_PUERTA": "",
                   "GESTOR_PRUEBA_RAIZ": str(casa / "pruebas-gestor/datos")}
        configuracion = casa / ".config/modelos-locales"
        configuracion.mkdir(parents=True)
        Path(entorno["GESTOR_PRUEBA_RAIZ"]).mkdir(parents=True)
        registro = {}
        with contextlib.ExitStack() as reservas:
            for nombre in INSTANCIAS[:cantidad]:
                fila = registro[nombre] = {}
                for clave in ("puerto", "backend"):
                    reserva = reservas.enter_context(socket.socket())
                    reserva.bind(("127.0.0.1", 0))
                    fila[clave] = reserva.getsockname()[1]
            (configuracion / "instancias.json").write_text(json.dumps(registro))
        inicio = time.monotonic()
        validadores = [subprocess.Popen(orden, env=entorno) for _ in registro]
        for proceso in validadores:
            pila.callback(cerrar, proceso)
        for proceso in validadores:
            if proceso.wait(timeout=180):
                raise RuntimeError("Firma rechazada")
        firma = time.monotonic() - inicio
        if not servicios:
            return firma, None
        programa = orden[1] / "Contents/Resources/backend/bin/mcode-servidor"
        for nombre in registro:
            proceso = subprocess.Popen([programa, "--instancia", nombre], env=entorno, cwd=casa)
            pila.callback(cerrar, proceso)
            registro[nombre]["proceso"] = proceso
        for nombre, fila in registro.items():
            while True:
                if fila["proceso"].poll() is not None or time.monotonic() - inicio > firma + 15:
                    raise RuntimeError(f"No arrancó {nombre}")
                conexion = http.client.HTTPConnection("127.0.0.1", fila["puerto"], timeout=2)
                try:
                    conexion.request("GET", "/health")
                    salud = json.load(conexion.getresponse())
                    if salud.get("instancia") != nombre or salud.get("status") != "ok":
                        raise RuntimeError("Respuesta de otro gestor")
                    break
                except ConnectionRefusedError:
                    time.sleep(0.01)
                finally:
                    conexion.close()
        return firma, time.monotonic() - inicio


def main():
    analizador = argparse.ArgumentParser(description=__doc__)
    origen = analizador.add_mutually_exclusive_group(required=True)
    origen.add_argument("--python", type=Path, help="Carpeta del intérprete preparado con App/python/preparar.sh")
    origen.add_argument("--app", type=Path, help="Solo lectura. Mide únicamente la firma de una app ya sellada")
    opciones = analizador.parse_args()
    with tempfile.TemporaryDirectory(dir="/private/tmp", prefix="servicios-") as carpeta:
        base = Path(carpeta)
        os.environ.update(HOME=carpeta, TMPDIR=carpeta)
        banco = base / "verificar"
        subprocess.run(["/usr/bin/clang", "-O2", "-Wall", "-Wextra", "-Werror", "-framework", "Security",
                        "-framework", "CoreFoundation", AQUI / "prueba_sello.c", "-o", banco], check=True)
        app = opciones.app.resolve() if opciones.app else base / "Brida.app"
        if opciones.python:
            preparar(app, opciones.python)
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        if "BridaSelloServicios" not in info:
            raise RuntimeError("Esta versión aún no lleva el sello de los servicios")
        for modo in ("antes", "después"):
            orden = [banco, app, info["CFBundleIdentifier"], modo]
            for caso, cantidad in (("primera", 1), ("caliente", 1), ("cinco", 5)):
                firma, total = medir(orden, base / (modo + caso), cantidad, bool(opciones.python))
                print(modo, caso, f"firma {firma:.3f} s", f"salud {total:.3f} s" if total else "", flush=True)
        if opciones.python:
            comprobar(orden, app)


if __name__ == "__main__":
    main()
