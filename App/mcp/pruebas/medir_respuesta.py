"""Mide cuánto tarda en contestar el Asistente, conversando a secas y con las herramientas de Brida.

    python3 -m pruebas.medir_respuesta --url http://127.0.0.1:8790/v1 --modelo <id> --omp <binario> --bun <carpeta>
        [--esfuerzo off] [--veces 3] [--peticiones carpeta]

Con el modelo ya cargado, hace las mismas tres preguntas —un saludo, una general y una de Brida— por los dos caminos y
anota cuándo llega la primera palabra y cuándo acaba. A secas va una conversación nueva por pregunta y otra seguida. Con
herramientas, igual, con el omp y el servidor de Brida de verdad: solo consultan, y su estado va a una carpeta temporal.
"""

import argparse
import http.client
import json
import os
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from statistics import median
from typing import NamedTuple

from brida_mcp.sesion_omp import PROVEEDOR_CON_NIVEL, argv_sesion, entorno_sesion, preparar_agente, servidor_brida

from .test_sesion_omp import SesionRpc

RAIZ_PAQUETE = Path(__file__).resolve().parent.parent
PREGUNTAS = {
    "saludo": "Hola",
    "general": "¿Por qué el cielo es azul? Contéstame en dos frases.",
    "brida": "¿Qué modelos tengo encendidos y cuánta memoria usan?",
}


class Medida(NamedTuple):
    camino: str
    pregunta: str
    turno: int
    primera_s: float | None   # primera palabra de la respuesta, sin contar el razonamiento
    piensa_s: float | None    # primer trozo de razonamiento, si lo hay
    total_s: float
    herramientas: tuple[str, ...]
    texto: str


class Espia:
    """Deja pasar las peticiones de omp al modelo y guarda qué se envió y cuánto tardó cada una."""

    def __init__(self, destino: str, carpeta: Path | None):
        partes = urllib.parse.urlsplit(destino)
        self._anfitrion, self._puerto, self._base = partes.hostname, partes.port, partes.path
        self._carpeta, self.peticiones = carpeta, []
        self._servidor = ThreadingHTTPServer(("127.0.0.1", 0), self._manejador())
        threading.Thread(target=self._servidor.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self._servidor.server_address[1]}{self._base}"

    def cerrar(self) -> None:
        self._servidor.shutdown()
        self._servidor.server_close()

    def _manejador(espia):
        class Manejador(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.0"

            def log_message(self, *_):
                pass

            def do_GET(self):
                self._pasar(None)

            def do_POST(self):
                self._pasar(self.rfile.read(int(self.headers.get("Content-Length") or 0)))

            def _pasar(self, cuerpo):
                empieza = time.monotonic()
                conexion = http.client.HTTPConnection(espia._anfitrion, espia._puerto, timeout=900)
                conexion.request(self.command, self.path, cuerpo, {"Content-Type": "application/json"})
                respuesta = conexion.getresponse()
                self.send_response(respuesta.status)
                self.send_header("Content-Type", respuesta.headers.get("Content-Type", "application/json"))
                self.end_headers()
                primero, uso = None, None
                try:
                    for linea in respuesta:
                        if linea.startswith(b"data: {"):
                            trozo = json.loads(linea[6:])
                            uso = trozo.get("usage") or uso
                            delta = (trozo.get("choices") or [{}])[0].get("delta") or {}
                            if primero is None and any(delta.get(c) for c in ("content", "reasoning_content", "reasoning",
                                                                             "tool_calls")):
                                primero = time.monotonic() - empieza
                        self.wfile.write(linea)
                        self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    pass   # omp ha cortado la respuesta: al cerrar, el modelo deja de escribirla
                finally:
                    conexion.close()
                if cuerpo:
                    espia._anotar(json.loads(cuerpo), empieza, primero, time.monotonic() - empieza, uso)
        return Manejador

    def _anotar(self, peticion: dict, empieza: float, primero: float | None, total: float, uso: dict | None) -> None:
        self.peticiones.append({"empieza": empieza, "primero_s": primero, "total_s": total, "uso": uso,
                                "herramientas": len(peticion.get("tools") or [])})
        if self._carpeta:
            self._carpeta.mkdir(parents=True, exist_ok=True)
            (self._carpeta / f"{len(self.peticiones):03}.json").write_text(
                json.dumps(peticion, ensure_ascii=False, indent=1), encoding="utf-8")


def a_secas(url: str, modelo: str, esfuerzo: str, historial: list[dict], pregunta: str) -> Medida:
    """Como «Solo conversar»: el historial y nada más."""
    mensajes = [*historial, {"role": "user", "content": PREGUNTAS[pregunta]}]
    cuerpo = {"model": modelo, "messages": mensajes, "stream": True, "max_tokens": 4096,
              "reasoning_effort": "none" if esfuerzo in ("auto", "off") else esfuerzo}
    empieza = time.monotonic()
    primera = piensa = None
    texto = ""
    peticion = urllib.request.Request(f"{url}/chat/completions", json.dumps(cuerpo).encode(),
                                      {"Content-Type": "application/json"})
    with urllib.request.urlopen(peticion, timeout=900) as respuesta:
        for linea in respuesta:
            if not linea.startswith(b"data: {"):
                continue
            delta = (json.loads(linea[6:]).get("choices") or [{}])[0].get("delta") or {}
            if piensa is None and (delta.get("reasoning_content") or delta.get("reasoning")):
                piensa = time.monotonic() - empieza
            if delta.get("content"):
                primera = primera or time.monotonic() - empieza
                texto += delta["content"]
    historial[:] = [*mensajes, {"role": "assistant", "content": texto}]
    return Medida("a secas", pregunta, len(historial) // 2, primera, piensa, time.monotonic() - empieza, (), texto)


def con_herramientas(sesion: SesionRpc, pregunta: str, turno: int) -> Medida:
    empieza = time.monotonic()
    sesion.enviar_prompt(PREGUNTAS[pregunta])
    primera = piensa = None
    texto, usadas = "", []
    while True:
        marco = sesion._cola.get(timeout=900)
        if marco is None:
            raise RuntimeError("omp terminó a mitad de la respuesta")
        ahora = time.monotonic() - empieza
        evento = marco.get("assistantMessageEvent") or {}
        if evento.get("type") == "text_delta" and evento.get("delta"):
            primera = primera or ahora
            texto += evento["delta"]
        elif evento.get("type") == "thinking_delta" and piensa is None:
            piensa = ahora
        elif marco.get("type") == "tool_execution_start":
            usadas.append(marco["toolName"].removeprefix("mcp__brida_"))
        elif marco.get("type") == "agent_end" and marco.get("isTerminal", True):
            return Medida("con herramientas", pregunta, turno, primera, piensa, ahora, tuple(usadas), texto)


def abrir_sesion(opciones: argparse.Namespace, url: str, carpeta: Path) -> tuple[SesionRpc, float]:
    entorno = {"HOME": os.environ["HOME"], "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "PYTHONDONTWRITEBYTECODE": "1",
               "BRIDA_ASISTENTE_DIR": str(carpeta / "datos"), "BRIDA_MODELOS_CONTROL": opciones.control}
    agente = carpeta / "agente"
    preparar_agente(agente, servidor=servidor_brida(sys.executable, RAIZ_PAQUETE, entorno), url_modelo=url,
                    modelo=opciones.modelo, contexto=opciones.contexto, vision=True, razona=True)
    empieza = time.monotonic()
    sesion = SesionRpc(argv_sesion(opciones.omp, str(agente), f"brida/{opciones.modelo}"),
                       entorno_sesion(os.environ, agente_dir=agente, carpeta_omp=carpeta / "omp", dir_bun=opciones.bun))
    while not any("mcp__brida_" in h["name"] for m in sesion.estado()
                  for h in (m.get("data") or {}).get("dumpTools") or []):
        time.sleep(0.05)
    if opciones.esfuerzo != "auto":
        sesion.enviar({"type": "set_model", "provider": PROVEEDOR_CON_NIVEL, "modelId": opciones.modelo})
        sesion.enviar({"type": "set_thinking_level", "level": opciones.esfuerzo})
    return sesion, time.monotonic() - empieza


def main() -> int:
    analizador = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    analizador.add_argument("--url", required=True, help="raíz de la API de OpenAI del modelo, acabada en /v1")
    analizador.add_argument("--modelo", required=True)
    analizador.add_argument("--omp", required=True)
    analizador.add_argument("--bun", required=True, help="carpeta donde está bun")
    analizador.add_argument("--control", default=str(Path.home() / "Applications/Brida.app/Contents/Resources/backend/bin/modelos-control"))
    analizador.add_argument("--esfuerzo", default="auto", choices=("auto", "off", "low", "medium", "high"))
    analizador.add_argument("--contexto", type=int, default=131_072)
    analizador.add_argument("--veces", type=int, default=1)
    analizador.add_argument("--peticiones", type=Path, help="carpeta donde guardar lo que omp envía al modelo")
    opciones = analizador.parse_args()

    a_secas(opciones.url, opciones.modelo, opciones.esfuerzo, [], "saludo")   # carga el modelo
    medidas: list[Medida] = []
    espia = Espia(opciones.url, opciones.peticiones)
    try:
        for _ in range(opciones.veces):
            for pregunta in PREGUNTAS:
                medidas.append(a_secas(opciones.url, opciones.modelo, opciones.esfuerzo, [], pregunta))
            seguida: list[dict] = []
            medidas += [a_secas(opciones.url, opciones.modelo, opciones.esfuerzo, seguida, p) for p in PREGUNTAS][1:]
            for grupo in (*((p,) for p in PREGUNTAS), tuple(PREGUNTAS)):
                with tempfile.TemporaryDirectory() as carpeta:
                    sesion, arranque = abrir_sesion(opciones, espia.url, Path(carpeta))
                    try:
                        suyas = [con_herramientas(sesion, p, n) for n, p in enumerate(grupo, 1)]
                    finally:
                        sesion.cerrar()
                    medidas += suyas if len(grupo) == 1 else suyas[1:]
                    print(f"arranque de omp: {arranque:.2f} s", file=sys.stderr, flush=True)
    finally:
        espia.cerrar()
    print(f"{'':<18}{'pregunta':<10}{'turno':<7}{'1.ª palabra':>12}{'piensa':>9}{'entera':>9}  herramientas")
    for clave in dict.fromkeys((m.camino, m.pregunta, m.turno > 1) for m in medidas):
        suyas = [m for m in medidas if (m.camino, m.pregunta, m.turno > 1) == clave]
        primera = [m.primera_s for m in suyas if m.primera_s is not None]
        piensa = [m.piensa_s for m in suyas if m.piensa_s is not None]
        print(f"{clave[0]:<18}{clave[1]:<10}{'otro' if clave[2] else 'primero':<7}"
              f"{f'{median(primera):.2f} s' if primera else '—':>12}{f'{median(piensa):.2f} s' if piensa else '—':>9}"
              f"{f'{median(m.total_s for m in suyas):.2f} s':>9}  {' / '.join(sorted({' '.join(m.herramientas) for m in suyas}))}")
    for peticion in espia.peticiones[:4]:
        print(json.dumps({k: v for k, v in peticion.items() if k != "empieza"}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
