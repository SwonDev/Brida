"""Instala un motor de Python inventado por el mismo camino que los de verdad, en un Mac sin Homebrew ni red.

Lo ejecuta `mac-limpio.sh` con el Python de la app: `mac-limpio-motor.py <backend>`. El motor es una rueda mínima que
sirve un índice de paquetes local. El Python de los entornos es una copia del de la app en el almacén de Brida, donde
lo dejaría uv al descargarlo; crear el entorno, resolver el lock, instalarlo y activarlo es lo que hace la app.
"""
import hashlib
import http.server
import importlib
import io
import json
import os
import platform
import shutil
import subprocess
import sys
import threading
import zipfile

sys.path.insert(0, sys.argv[1])
from gestor_modelos import motores, rutas  # noqa: E402
# Según la versión del backend, instalar y su entorno viven en motores o repartidos en estos módulos.
MODULOS = [motores]
for _nombre in ("motores_instalacion", "motores_construccion", "motores_entorno"):
    try:
        MODULOS.append(importlib.import_module("gestor_modelos." + _nombre))
    except ImportError:
        pass

IDENT, PAQUETE, VERSION = "motor-de-prueba", "motor_de_prueba", "1.0.0"
RUEDA = f"{PAQUETE}-{VERSION}-py3-none-any.whl"
SERIE = "%d.%d" % sys.version_info[:2]
# Imprime el Python con el que se ejecuta: así se comprueba de quién es.
PROGRAMA = "import sys\n\n\ndef principal():\n    print('usage:', sys.base_prefix)\n"


def rueda() -> bytes:
    info = f"{PAQUETE}-{VERSION}.dist-info"
    archivos = {
        f"{PAQUETE}.py": PROGRAMA,
        f"{info}/METADATA": f"Metadata-Version: 2.1\nName: {IDENT}\nVersion: {VERSION}\n",
        f"{info}/WHEEL": "Wheel-Version: 1.0\nGenerator: brida\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
        f"{info}/entry_points.txt": f"[console_scripts]\n{IDENT} = {PAQUETE}:principal\n",
    }
    archivos[f"{info}/RECORD"] = "".join(f"{nombre},,\n" for nombre in [*archivos, f"{info}/RECORD"])
    memoria = io.BytesIO()
    with zipfile.ZipFile(memoria, "w") as paquete:
        for nombre, texto in archivos.items():
            paquete.writestr(nombre, texto)
    return memoria.getvalue()


def servir(contenido: bytes) -> str:
    """Índice de paquetes local (PEP 691) con la rueda; devuelve su dirección."""
    suma = hashlib.sha256(contenido).hexdigest()
    pagina = {"meta": {"api-version": "1.1"}, "name": IDENT, "versions": [VERSION], "files": [
        {"filename": RUEDA, "url": f"/{RUEDA}", "hashes": {"sha256": suma}, "size": len(contenido),
         "upload-time": "2026-01-01T00:00:00Z"}]}

    class Indice(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            es_rueda = self.path == f"/{RUEDA}"
            cuerpo = contenido if es_rueda else json.dumps(pagina).encode()
            self.send_response(200 if es_rueda or self.path.strip("/") == f"simple/{IDENT}" else 404)
            self.send_header("Content-Type", "application/zip" if es_rueda else "application/vnd.pypi.simple.v1+json")
            self.send_header("Content-Length", str(len(cuerpo)))
            self.end_headers()
            if self.command == "GET":
                self.wfile.write(cuerpo)

        do_HEAD = do_GET

        def log_message(self, *_):
            pass

    servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Indice)
    threading.Thread(target=servidor.serve_forever, daemon=True).start()
    return f"http://127.0.0.1:{servidor.server_port}"


def main() -> None:
    contenido = rueda()
    direccion = servir(contenido)
    gestionados = os.path.join(rutas.RUNTIMES, "uv-python")
    shutil.copytree(sys.base_prefix, os.path.join(gestionados, f"cpython-{platform.python_version()}-macos-aarch64-none"),
                    symlinks=True)
    motor = {"nombre": "Motor de prueba", "tipo": "chat", "gestion": "registro", "clase": "motor",
             "binario": f".venv/bin/{IDENT}",
             "origen": {"tipo": "pypi", "paquete": IDENT, "python_binario": SERIE, "ayuda": "--help",
                        "espera_ayuda": "usage:"}}
    # Se parchean los dos módulos: donde instalar está definido es donde se resuelven registro y entorno.
    registro_falso = lambda: {IDENT: motor}
    entorno_instalacion = motores.entorno_instalacion
    entorno_con_indice = lambda *a: {**entorno_instalacion(*a), "UV_DEFAULT_INDEX": f"{direccion}/simple"}
    for modulo in MODULOS:
        if hasattr(modulo, "registro"):
            modulo.registro = registro_falso
        if hasattr(modulo, "entorno_instalacion"):
            modulo.entorno_instalacion = entorno_con_indice
    hecho = motores.instalar(IDENT, lambda ruta: ("ok", "arranca"), version={
        "version": VERSION, "asset": RUEDA, "url": f"{direccion}/{RUEDA}", "tam": len(contenido),
        "sha256": hashlib.sha256(contenido).hexdigest()})
    # Instalado, activo y en marcha con el Python del almacén, no con uno que hubiera en el Mac.
    activo = motores.binario_instalado(IDENT, motor, os.path.join(motores.carpeta(IDENT), "actual"))
    salida = subprocess.run([activo], capture_output=True, text=True, check=True, env={"PATH": "/usr/bin:/bin"}).stdout
    origen = os.path.realpath(salida.removeprefix("usage:").strip())
    assert hecho["version"] == VERSION, hecho
    assert origen.startswith(os.path.realpath(gestionados) + os.sep), origen
    print("motor instalado")


main()
