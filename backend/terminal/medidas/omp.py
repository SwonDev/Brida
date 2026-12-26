"""El mismo encargo con el mismo OMP en varios terminales: ¿cambian las peticiones, las fichas o el tiempo?

python3 -I omp.py --omp BINARIO --modelo ID --salida DIR [--pasadas N] [--casos a,b]

Cada caso abre OMP en un pseudoterminal con un HOME nuevo y las variables que pone ese terminal, escribe el encargo, espera a
que acabe el turno y cierra. Los casos se alternan para que ninguno se quede siempre con la caché caliente.
«terminal»: lo que ve OMP en Terminal de macOS. «tsp0»: Tern con su interfaz de texto. «tern»: con las variables de un panel de
Tern y contestando a su protocolo. «agente»: como «tern», con la nota que Tern añade a los bloques de agente.
"""

import argparse
import fcntl
import json
import os
import pathlib
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

NOTA = pathlib.Path(__file__).with_name("nota-de-tern.txt")
TERN = {"TERM": "xterm-kitty", "TERM_PROGRAM": "tern", "TERM_PROGRAM_VERSION": "1.0.4"}
CASOS = {
    "terminal": ({"TERM": "xterm-256color", "TERM_PROGRAM": "Apple_Terminal", "TERM_PROGRAM_VERSION": "480"}, False, False),
    "tsp0": ({**TERN, "TERN_TSP": "0"}, False, False),
    "tern": ({**TERN, "TERN_PANE": "1", "TERN_PANE_SOCKET": "/nonexistent/tern.sock"}, True, False),
    "agente": ({**TERN, "TERN_PANE": "1", "TERN_PANE_SOCKET": "/nonexistent/tern.sock"}, True, True),
}
SALUDO = {"r": "hello", "v": 1, "term": "tern", "ver": "1.0.4", "features": ["blobs", "settle", "adopt", "dock", "scroll", "styles",
          "flow", "font", "pace", "inline"], "apc": 65536, "credits": 2, "cols": 120, "cell": {"w": 16, "h": 34}, "dark": True,
          "hour12": False}


def preparar(hogar, puerto, modelo):
    agente = hogar / ".omp" / "agent"
    agente.mkdir(parents=True)
    (agente / "config.yml").write_text("startup:\n  setupWizard: false\n  checkUpdate: false\n", encoding="utf-8")
    (agente / "models.yml").write_text(
        "providers:\n  brida:\n    baseUrl: http://127.0.0.1:%d/v1\n    api: openai-completions\n    auth: none\n    models:\n"
        "      - id: %s\n        name: Local\n        reasoning: true\n        input: [text]\n        contextWindow: 131072\n"
        "        maxTokens: 8192\n        cost: {input: 0, output: 0, cacheRead: 0, cacheWrite: 0}\n" % (puerto, modelo), encoding="utf-8")


class Terminal:
    """Contesta a lo que pregunta OMP al arrancar y, si habla TSP, confirma los fotogramas como haría Tern."""

    def __init__(self, fd, tsp):
        self.fd, self.tsp, self.resto, self.bytes = fd, tsp, b"", 0

    def leer(self, segundos):
        fin = time.time() + segundos
        while (queda := fin - time.time()) > 0:
            if not select.select([self.fd], [], [], queda)[0]:
                return
            try:
                trozo = os.read(self.fd, 65536)
            except OSError:
                return
            self.bytes += len(trozo)
            self.contestar(self.resto + trozo)

    def contestar(self, datos):
        corte = datos.rfind(b"\x1b")
        pendiente = datos[corte:] if corte >= 0 and datos.rfind(b"\x1b_") > datos.rfind(b"\x1b\\") else b""
        self.resto = pendiente[-1_000_000:]
        ya = datos[: len(datos) - len(pendiente)] if pendiente else datos
        for m in re.finditer(rb"\x1b_tsp;([a-z]);(.*?)\x1b\\|\x1b\[(>|=)?0?c|\x1b\[6n|\x1b\[\?u", ya, re.S):
            if m[1] and self.tsp:
                try:
                    cuerpo = json.loads(m[2])
                except ValueError:
                    continue
                if m[1] == b"q" and cuerpo.get("q") == "hello":
                    self.enviar(b"\x1b_tsp;r;" + json.dumps(SALUDO).encode() + b"\x1b\\")
                elif m[1] == b"f":
                    self.enviar(b"\x1b_tsp;e;" + json.dumps({"ev": "ack", "sf": cuerpo["sf"], "s": cuerpo["s"]}).encode() + b"\x1b\\")
            elif m[0].endswith(b"c") and not m[1]:
                self.enviar(b"\x1b[?62;52;c")
            elif m[0].endswith(b"6n"):
                self.enviar(b"\x1b[1;1R")

    def enviar(self, datos):
        os.write(self.fd, datos)


def recoger(hogar):
    """OMP deja un demonio suyo por cada HOME. Solo se paran los de este, reconocidos por su entorno."""
    lista = subprocess.run(["ps", "-axEww", "-o", "pid=,command="], capture_output=True, text=True, errors="replace").stdout
    for linea in lista.splitlines():
        if f"HOME={hogar}" in linea and int(linea.split()[0]) != os.getpid():
            try:
                os.kill(int(linea.split()[0]), signal.SIGTERM)
            except ProcessLookupError:
                pass


def pasada(caso, a, puerto, registro):
    variables, tsp, nota = CASOS[caso]
    # Siempre la misma ruta: OMP se la dice al modelo, y con otra las peticiones no se podrían comparar.
    hogar = pathlib.Path(tempfile.gettempdir()).resolve() / "omp-medida-hogar"
    recoger(hogar)
    shutil.rmtree(hogar, ignore_errors=True)
    hogar.mkdir()
    trabajo = hogar / "proyecto"
    trabajo.mkdir()
    (trabajo / "notas.txt").write_text("El faro de Maspalomas mide 55 metros.\n", encoding="utf-8")
    preparar(hogar, puerto, a.modelo)
    entorno = {"HOME": str(hogar), "PATH": "/usr/bin:/bin", "LANG": "es_ES.UTF-8", "SHELL": "/bin/zsh", "COLORTERM": "truecolor", **variables}
    orden = [a.omp, "--model", f"brida/{a.modelo}"] + (["--append-system-prompt", NOTA.read_text(encoding="utf-8").strip()] if nota else [])
    antes = len(registro.read_text().splitlines()) if registro.exists() else 0
    empieza = time.time()
    maestro, esclavo = pty.openpty()
    fcntl.ioctl(maestro, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 1920, 1360))
    proceso = subprocess.Popen(orden, cwd=trabajo, env=entorno, stdin=esclavo, stdout=esclavo, stderr=esclavo, start_new_session=True)
    os.close(esclavo)
    terminal = Terminal(maestro, tsp)
    terminal.leer(a.arranque)
    enviado = time.time()
    terminal.enviar(a.encargo.encode())
    terminal.leer(0.5)
    terminal.enviar(b"\r")
    filas, quietas = [], 0
    while time.time() - enviado < a.tope and quietas < 4:
        terminal.leer(1)
        nuevas = [json.loads(x) for x in registro.read_text().splitlines()[antes:]] if registro.exists() else []
        quietas = quietas + 1 if nuevas and len(nuevas) == len(filas) else 0
        filas = nuevas
    # Al salir OMP restaura la pantalla: hay que seguir leyendo o se queda bloqueado escribiendo.
    os.killpg(proceso.pid, signal.SIGTERM)
    terminal.leer(2)
    os.close(maestro)
    try:
        proceso.wait(timeout=5)
    except subprocess.TimeoutExpired:
        os.killpg(proceso.pid, signal.SIGKILL)
        proceso.wait()
    recoger(hogar)
    shutil.rmtree(hogar, ignore_errors=True)
    return {"caso": caso, "peticiones": filas, "bytes_dibujo": terminal.bytes, "carga": os.getloadavg()[0],
            "segundos": round(max((f["cuando"] + f["total_s"] for f in filas), default=enviado) - enviado, 2)}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--omp", required=True)
    p.add_argument("--modelo", required=True)
    p.add_argument("--salida", type=pathlib.Path, required=True)
    p.add_argument("--pasadas", type=int, default=3)
    p.add_argument("--casos", default="terminal,tsp0,tern,agente")
    p.add_argument("--puerto", type=int, default=18790)
    p.add_argument("--destino", default="127.0.0.1:8790")
    p.add_argument("--arranque", type=float, default=6)
    p.add_argument("--tope", type=float, default=180)
    p.add_argument("--encargo", default="Lee notas.txt y dime en una frase cuánto mide el faro.")
    a = p.parse_args()
    a.salida.mkdir(parents=True, exist_ok=True)
    registro = a.salida / "peticiones.jsonl"
    proxy = subprocess.Popen([sys.executable, "-I", str(pathlib.Path(__file__).with_name("proxy.py")), str(a.puerto), str(registro), a.destino])
    resultados = []
    try:
        time.sleep(1)
        casos = a.casos.split(",")
        for n in range(a.pasadas):
            for caso in casos[n % len(casos):] + casos[: n % len(casos)]:
                r = pasada(caso, a, a.puerto, registro)
                resultados.append(r)
                primera = next((f for f in r["peticiones"] if f["cuantas_herramientas"]), {})
                print(n, caso, f"{r['segundos']}s", f"peticiones={len(r['peticiones'])}", f"dibujo={r['bytes_dibujo']}B", "sistema=" + str(primera.get("sistema")),
                      "herramientas=" + str(primera.get("herramientas")), "uso=" + json.dumps(primera.get("uso")), flush=True)
    finally:
        proxy.terminate()
        (a.salida / "resultados.json").write_text(json.dumps(resultados, ensure_ascii=False, indent=1), encoding="utf-8")


main()
