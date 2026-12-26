#!/usr/bin/env python3
# portabilidad: fixture sintético — una carpeta personal de mentira, con un modelo y una cuenta de git que no existen.
"""Una tarea entera desde la pantalla, con el programa, el terminal y OMP de verdad y un modelo de mentira.

    App/scripts/tarea-real.py [--omp RUTA] [--terminal CARPETA] [--salida CARPETA] [--modelo ID --gestor PUERTO]

Con `--modelo` y `--gestor`, uno de verdad de este Mac, que ya tiene que estar encendido.

Hace falta `backend/rust/target/debug/brida` (cargo build -p brida-puerta), el terminal ya compilado (lo busca donde lo deja
`backend/terminal/compilar.sh`) y las pruebas de la app compiladas (swift build --build-tests). Monta una carpeta personal aparte,
pone el modelo en un puerto libre y pasa `TareaDePrincipioAFinTests`. Al acabar lo borra todo menos las capturas.
"""
from __future__ import annotations

import argparse
import ctypes
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

RAIZ = Path(__file__).resolve().parents[2]
FALSO = "falso"
ENCARGO = "Haz una página con mis recetas"
# El de mentira ya sabe qué se espera de él. Uno de verdad, no.
EXPLICADO = (" en un solo archivo, indice.html. Antes de escribir nada, usa la herramienta «preguntar» para saber qué receta va primero."
             " Cuando la tengas, usa «terminado».")


def texto(mensaje: dict) -> str:
    contenido = mensaje.get("content")
    if isinstance(contenido, str):
        return contenido
    return " ".join(p.get("text", "") for p in contenido or [] if isinstance(p, dict))


class Modelo(BaseHTTPRequestHandler):
    """Habla como la API de OpenAI. Pregunta qué receta va primero, escribe la página, la pinta de azul si se le pide y, al repasar,
    no ve nada mal."""

    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("content-length", "2")
        self.end_headers()
        self.wfile.write(b"{}")

    def do_POST(self):
        pedido = json.loads(self.rfile.read(int(self.headers.get("content-length") or 0)) or b"{}")
        mensajes = pedido.get("messages") or []
        nombres = [h["function"]["name"] for h in pedido.get("tools") or []]
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("connection", "close")
        self.end_headers()
        try:
            time.sleep(0.5)
            for delta, fin in self.contesta(mensajes, nombres):
                trozo = {"id": "x", "object": "chat.completion.chunk", "created": 1, "model": pedido.get("model"),
                         "choices": [{"index": 0, "delta": delta, "finish_reason": fin}]}
                self.wfile.write(b"data: " + json.dumps(trozo, ensure_ascii=False).encode() + b"\n\n")
            self.wfile.write(b"data: [DONE]\n\n")
        except (BrokenPipeError, ConnectionResetError):
            pass

    @staticmethod
    def contesta(mensajes: list[dict], nombres: list[str]) -> list[tuple[dict, str | None]]:
        def habla(dicho: str):
            return [({"role": "assistant", "content": dicho}, None), ({}, "stop")]

        def usa(nombre: str, datos: dict):
            llamada = {"index": 0, "id": f"c{len(mensajes)}", "type": "function",
                       "function": {"name": nombre, "arguments": json.dumps(datos, ensure_ascii=False)}}
            return [({"role": "assistant", "tool_calls": [llamada]}, None), ({}, "tool_calls")]

        def herramienta(final: str) -> str | None:
            return next((n for n in nombres if n.endswith(final)), None)

        ultimo = max((i for i, m in enumerate(mensajes) if m["role"] == "user"), default=None)
        if ultimo is None or not nombres:
            return habla("Página de recetas")
        # Quien repasa contesta con una forma fija, por su herramienta.
        if cede := herramienta("yield"):
            return usa(cede, {"data": {"resumen": "Hace lo que se pidió.", "pegas": []}})
        dicho = texto(mensajes[ultimo])
        hechos = sum(m["role"] == "tool" for m in mensajes[ultimo:])
        escribe, acaba = herramienta("write"), herramienta("terminado")
        if "azul" in dicho:
            pasos = [(escribe, {"path": "indice.html", "content": '<h1 style="color:blue">Recetas</h1>\n<p>Gazpacho</p>\n'}),
                     (acaba, {"resumen": "El título ya es azul."})]
        elif "Gazpacho" in dicho:
            pasos = [(escribe, {"path": "indice.html", "content": "<h1>Recetas</h1>\n<p>Gazpacho</p>\n"}),
                     (acaba, {"resumen": "He hecho la portada con el gazpacho.", "falta": "No lleva fotos."})]
        else:
            pasos = [(herramienta("preguntar"), {"pregunta": "¿Qué receta va primero?", "opciones": ["Gazpacho", "Tortilla"]})]
        if hechos < len(pasos) and pasos[hechos][0]:
            return usa(*pasos[hechos])
        return habla("Hecho.")


def inicio_de(pid: int) -> int:
    """Cuándo empezó un proceso, como lo cuenta `brida` para saber que sigue siendo el mismo."""
    datos = ctypes.create_string_buffer(512)
    if ctypes.CDLL("/usr/lib/libproc.dylib").proc_pid_rusage(pid, 0, datos) != 0:
        sys.exit("no se sabe cuándo empezó este proceso")
    return struct.unpack_from("<Q", datos.raw, 80)[0]


def ficha_de(nombre: str) -> dict:
    """La de un modelo de este Mac. Sin su servicio propio: se le habla por el gestor."""
    datos = json.loads((Path.home() / ".minimax/modelos-locales.json").read_text(encoding="utf-8"))
    ficha = dict(datos.get("modelos", datos)[nombre])
    ficha.pop("compartido", None)
    return ficha


def montar(raiz: Path, nombre: str, puerto: int, omp: Path, terminal: Path, sesiones: Path, salida: Path) -> Path:
    casa, prueba = raiz / "casa", raiz / "tmp/pruebas-gestor/p"
    modelo = ({"nombre": "Falso", "motor": "splash", "contexto": 262_144, "parallel_slots": 2, "razonamiento_plantilla": {}}
              if nombre == FALSO else ficha_de(nombre))
    carga = {"pid": os.getpid(), "inicio": inicio_de(os.getpid()), "puerto": puerto, "gib": 1.0, "configuracion": modelo}
    for ruta, datos in {
        prueba / "minimax/modelos-locales.json": {nombre: modelo},
        prueba / "catalogo.json": {nombre: modelo},
        casa / ".minimax/modelos-locales.json": {nombre: modelo},
        casa / ".config/modelos-locales/instancias.json": {"omp": {"puerto": puerto, "backend": puerto}},
        prueba / "estado/cargas.json": {"cargas": {nombre: carga}, "esperas": {}},
    }.items():
        ruta.parent.mkdir(parents=True, exist_ok=True)
        ruta.write_text(json.dumps(datos), encoding="utf-8")
    (prueba / "datos").mkdir()
    web = casa / "recetas-web"
    web.mkdir()
    (web / "notas.txt").write_text("gazpacho\ntortilla\n", encoding="utf-8")
    (web / ".gitignore").write_text("*.sqlite\n", encoding="utf-8")
    for orden in (["init", "-q", "-b", "main"], ["config", "user.name", "Prueba"], ["config", "user.email", "prueba@example.com"],
                  ["add", "-A"], ["commit", "-qm", "Primero"]):
        subprocess.run(["/usr/bin/git", "-C", str(web), *orden], check=True, env={"HOME": str(casa), "PATH": "/usr/bin:/bin"})
    programa = casa / ".local/bin/omp"
    programa.parent.mkdir(parents=True)
    # Un clon no ocupa, y el recinto no deja leer donde lo tiene la persona.
    subprocess.run(["/bin/cp", "-c", str(omp.resolve()), str(programa)], check=True)
    app = raiz / "Brida.app/Contents"
    for carpeta, pieza in (("Frameworks", "libbrida_terminal.dylib"), ("Helpers", "brida-terminal-sesion")):
        (app / carpeta).mkdir(parents=True)
        shutil.copy2(terminal / pieza, app / carpeta)
    caso = raiz / "caso.json"
    caso.write_text(json.dumps({
        "brida": str(RAIZ / "backend/rust/target/debug/brida"), "app": str(app.parent), "carpeta": str(web), "sesiones": str(sesiones),
        "salida": str(salida), "modelo": nombre, "encargo": ENCARGO if nombre == FALSO else ENCARGO + EXPLICADO,
        "entorno": {"HOME": str(casa), "PATH": "/usr/bin:/bin", "BRIDA_IDIOMA_ORDEN": "es", "BRIDA_TMP": str(raiz / "tmp"),
                    "BRIDA_PRESION_PRUEBA": "1", "GESTOR_BIN": str(raiz / "sin-ordenes"), "GESTOR_PRUEBA_RAIZ": str(prueba / "datos"),
                    "GESTOR_PRUEBA": str(prueba)},
    }), encoding="utf-8")
    return caso


def main() -> int:
    opciones = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    opciones.add_argument("--omp", type=Path, default=shutil.which("omp", path="/opt/homebrew/bin:/usr/local/bin"))
    opciones.add_argument("--terminal", type=Path)
    opciones.add_argument("--salida", type=Path)
    opciones.add_argument("--modelo", default=FALSO)
    opciones.add_argument("--gestor", type=int)
    pedido = opciones.parse_args()
    hechos = sorted((Path.home() / "Library/Caches/Brida/empaquetado").glob("terminal-*/SUMAS"), key=lambda s: s.stat().st_mtime)
    terminal = pedido.terminal or (hechos[-1].parent if hechos else None)
    if not pedido.omp or not terminal:
        opciones.error("falta OMP o el terminal compilado")
    if (pedido.modelo == FALSO) != (pedido.gestor is None):
        opciones.error("--modelo y --gestor van juntos")
    salida = (pedido.salida or Path(tempfile.mkdtemp(prefix="tarea-real-"))).resolve()
    salida.mkdir(parents=True, exist_ok=True)
    servidor = ThreadingHTTPServer(("127.0.0.1", 0), Modelo)
    threading.Thread(target=servidor.serve_forever, daemon=True).start()
    # En la carpeta de compilación, que está dentro de la personal: los temporales del sistema el recinto no los enseña. La de las
    # sesiones, en cambio, tiene que ser corta: un socket no admite una ruta larga.
    destino = RAIZ / "backend/rust/target/tmp"
    destino.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destino, prefix="tarea-") as raiz, tempfile.TemporaryDirectory(dir="/private/tmp", prefix="t-") as sesiones:
        caso = montar(Path(raiz), pedido.modelo, pedido.gestor or servidor.server_port, pedido.omp, terminal, Path(sesiones), salida)
        hecho = subprocess.run(["swift", "test", "--skip-build", "--filter", "TareaDePrincipioAFinTests"], cwd=RAIZ / "App",
                               env={**os.environ, "BRIDA_TAREA_REAL": str(caso)})
    print(f"capturas en {salida}")
    return hecho.returncode


if __name__ == "__main__":
    sys.exit(main())
