"""SherryOmni como modelo del Asistente mientras se habla: el mismo Qwen4 oye, llama a las herramientas y contesta.

El Asistente (omp) solo sabe de texto. Aquí se le da la transcripción literal que Sherry hace del turno y, cuando omp la manda
al modelo dentro de su conversación —con sus indicaciones, sus herramientas y su historial—, se pone en su sitio el audio y la
cita ya hecha. El modelo decide con lo que ha oído, no con una transcripción suelta, y Brida no pierde nada: quien ejecuta, pide
permiso y guarda sigue siendo el Asistente.

Que conteste deprisa depende de no releer lo ya leído, que con las herramientas son miles de tokens:
- la cita se escribe dentro de la propia conversación, antes de que omp la pida: cuando llega su petición, casi todo está leído;
- el nivel de razonamiento, que la plantilla pone al principio, no cambia nunca;
- las herramientas de un área que se abre no van a la cabecera, que obligaría a releerlo todo, sino en el resultado de abrirla.

Con «no, espera» no se empieza nada: mientras alguien habla, las llamadas a herramientas no salen de aquí hasta saber si era para el
Asistente. Si solo era un ruido, siguen; si ha pedido otra cosa, se pierden con el turno al que pertenecían.

Un servidor HTTP compatible con el de OpenAI, solo en 127.0.0.1. omp no manda claves, así que la lleva la dirección.
"""
from __future__ import annotations

import collections
import contextlib
import hmac
import http.client
import json
import re
import select
import socket
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ID = "sherryomni"
# omp resume la conversación al llenarse, y eso son diez segundos callado: con 32K llegaba a los seis turnos. Este gasta 2 GB más.
CONTEXTO = 131072
TURNOS = 64                      # los que se recuerdan con su audio; de los anteriores queda el texto
RESULTADOS = 64
CUERPO_MAXIMO = 64 << 20
# Dos conversaciones a la vez: si el Asistente está trabajando cuando se oye algo, se cita aparte y no espera a que acabe.
HUECO_ASISTENTE, HUECO_CITA = 0, 1
PASO_ESPERA_S, ESPERA_CORTE_S = 0.03, 3.0
# Tras consultar algo, el modelo tiende a contarlo y dar por hecho lo que se le pidió. Con el encargo a la vista sigue: de 62 a 68
# aciertos en las 80 peticiones de `pruebas/eleccion.py` dichas en voz alta.
ENCARGO = "La persona ha pedido: «{}». Si con esto aún no está hecho, sigue ahora con la herramienta que lo hace."
CITA = "Transcripción literal del audio: «"
# Sin esto, a un «no, espera» el modelo responde acabando lo que tenía a medias: medido, en 14 de 40 interrupciones.
# Y si solo se le dice que no actúe, tampoco consulta ni hace lo nuevo que se le pida.
INTERRUMPE = ("(Te ha interrumpido. Olvida lo que te pidió antes: ya no hay que hacerlo. Si ahora pide o pregunta algo, hazlo con tus "
              "herramientas, como siempre. Si no pide nada, contéstale sin usar ninguna.)")


def plantilla(t: str) -> str:
    """La de Sherry con cuatro cambios: el audio llega con la marca de llama.cpp, el razonamiento puede empezar por la cita
    (`dicho: true`) o traerla hecha (`dicho: "…"`), puede saltarse (`directo`) y hay herramientas que no van en la cabecera
    (`aparte`). `RuntimeError` si no es la prevista: retocarla a ciegas cambiaría lo que lee el modelo."""
    audio = "            {%- elif audio and part.type in ['audio', 'audio_url', 'input_audio'] -%}"
    inicio = "    {{- '<|im_start|>assistant\\n<think>' + ('</think>' if effort == 'off' else '') -}}"
    abre = "    {%- for tool in tools -%}\n"
    cierra = "        {{- '\\n' -}}\n    {%- endfor -%}\n    {{- '</tools>"
    if any(t.count(x) != 1 for x in (audio, inicio, abre, cierra)):
        raise RuntimeError("la plantilla de Sherry no es la prevista")
    t = t.replace(audio, "            {%- elif audio and part.type == 'media_marker' -%}\n                {{- part.text -}}\n" + audio)
    t = t.replace(abre, abre + "        {%- if tool.get('function', tool).name not in (aparte | default([])) -%}\n")
    t = t.replace(cierra, cierra.replace("    {%- endfor", "        {%- endif -%}\n    {%- endfor", 1))
    return t.replace(inicio, "    {{- '<|im_start|>assistant\\n<think>' + ('</think>' if effort == 'off' or directo | default(false) else "
                             "('' if not dicho | default(false) or messages[-1].role != 'user' "
                             f"else '{CITA}' if dicho is boolean else '{CITA}' + dicho + '»</think>')) -}}}}")


def _texto(contenido) -> str:
    if isinstance(contenido, list):
        return "\n".join(str(p.get("text") or "") for p in contenido if isinstance(p, dict) and p.get("type") == "text")
    return contenido if isinstance(contenido, str) else ""


def _nombre(herramienta: dict) -> str:
    return str((herramienta.get("function") or herramienta).get("name") or "")


class ModeloHablado:
    def __init__(self, url: str, clave: str, camino: str, *, puerto: int = 0):
        partes = urllib.parse.urlsplit(url)
        self._motor, self._clave, self._camino = (partes.hostname, partes.port), clave, camino
        self._turnos: collections.OrderedDict[str, list[dict]] = collections.OrderedDict()
        self._de_cabecera: set[str] = set()                # las herramientas que lee al principio de la conversación
        # Resultado de abrir un área → las herramientas que trajo: sus nombres y cómo las lee el modelo.
        self._abiertas: collections.OrderedDict[str, tuple[set[str], str]] = collections.OrderedDict()
        # Lo que el motor ya ha leído: las indicaciones y herramientas del Asistente y, desde que contesta, toda la conversación.
        self._seguida: dict | None = None
        self._trabajando = 0
        self._sesion = None                                # la conversación en marcha: si alguien habla y por qué turno va
        self._cerrojo = threading.Lock()
        self._servidor = ThreadingHTTPServer(("127.0.0.1", puerto), self._manejador())
        self._servidor.daemon_threads = True
        threading.Thread(target=self._servidor.serve_forever, daemon=True).start()

    @property
    def direccion(self) -> str:
        return f"http://127.0.0.1:{self._servidor.server_address[1]}/{self._camino}/v1"

    def cerrar(self) -> None:
        self._servidor.shutdown()
        self._servidor.server_close()

    # --- lo que se oye -------------------------------------------------------------------------------------------------

    def atiende(self, sesion) -> None:
        self._sesion = sesion

    def _deja_actuar(self, turno: int | None, cliente: socket.socket) -> bool:
        """Espera a que nadie esté hablando. `False` si entre tanto se ha pedido otra cosa o se ha dejado de hablar: lo que se iba a
        hacer ya no vale."""
        if (sesion := self._sesion) is None:
            return True
        while sesion.hablan and sesion.numero == turno and not sesion.cerrada:
            time.sleep(PASO_ESPERA_S)
        if sesion.numero == turno and not sesion.cerrada:
            return True
        # La app está parando a omp. Si se cortara antes, omp lo tomaría por un fallo y volvería a pedirlo.
        limite = time.monotonic() + ESPERA_CORTE_S
        with contextlib.suppress(OSError):
            while time.monotonic() < limite:
                if select.select([cliente], [], [], PASO_ESPERA_S)[0] and not cliente.recv(1, socket.MSG_PEEK):
                    break
        return False

    def recuerda(self, dicho: str, audio: list[dict], *, interrumpe: bool = False) -> None:
        """`audio`: las partes `input_audio` del turno que se ha transcrito como `dicho`. `interrumpe`: ha parado lo que se hacía. Lo ya enviado no puede cambiar, porque obliga a
        releer desde ahí: si se repite una frase vale su primer audio, y se olvida de una vez la mitad, lo que hace más que no se dice."""
        with self._cerrojo:
            self._turnos.setdefault(dicho, [*audio, {"type": "text", "text": INTERRUMPE}] if interrumpe else audio)
            self._turnos.move_to_end(dicho)
            if len(self._turnos) > TURNOS:
                for viejo in list(self._turnos)[:TURNOS // 2]:
                    del self._turnos[viejo]

    def para_citar(self, turno: dict, suelto: list[dict]) -> dict:
        """La petición con que se cita un turno: dentro de la conversación del Asistente si está libre, y si no, `suelto`."""
        with self._cerrojo:
            seguida = None if self._trabajando else self._seguida
        if seguida is None:
            return {"messages": suelto, "id_slot": HUECO_CITA}
        return {**seguida, "messages": [*seguida["messages"], turno]}

    # --- lo que pide omp -----------------------------------------------------------------------------------------------

    def prepara(self, cuerpo: dict) -> dict:
        """La petición de omp con el audio en el sitio de cada transcripción y las herramientas donde no estorban."""
        herramientas = [h for h in cuerpo.get("tools") or [] if isinstance(h, dict)]
        mensajes = [m for m in cuerpo.get("messages") or [] if isinstance(m, dict)]
        with self._cerrojo:
            turnos = dict(self._turnos)
            if sum(m.get("role") == "user" for m in mensajes) <= 1 and mensajes[-1:] and mensajes[-1].get("role") == "user":
                self._de_cabecera = {_nombre(h) for h in herramientas}    # empieza una conversación
                self._abiertas.clear()
                self._seguida = {"tools": herramientas, "id_slot": HUECO_ASISTENTE, "cache_prompt": True, "parallel_tool_calls": False,
                                 "messages": [m for m in mensajes if m.get("role") in ("system", "developer")], "aparte": []}
            aparte = [h for h in herramientas if _nombre(h) not in self._de_cabecera]
            ultimo = mensajes[-1] if mensajes else {}
            if aparte and ultimo.get("role") == "tool" and ultimo.get("tool_call_id") not in self._abiertas:
                escritas = {n for nombres, _ in self._abiertas.values() for n in nombres}
                if nuevas := [h for h in aparte if _nombre(h) not in escritas]:
                    self._abiertas[str(ultimo.get("tool_call_id"))] = (
                        {_nombre(h) for h in nuevas}, "\n".join(json.dumps(h, ensure_ascii=False) for h in nuevas))
                    while len(self._abiertas) > RESULTADOS:
                        self._abiertas.popitem(last=False)
            abiertas = dict(self._abiertas)
        escritas = {n for nombres, _ in abiertas.values() for n in nombres}
        cita, encargo, sal = None, None, []
        for m in mensajes:
            cita = None
            if m.get("role") == "user":
                texto = _texto(m.get("content")).rstrip()
                # omp pone delante la fecha y, al retomar una conversación, lo anterior: lo dicho es siempre el final.
                cita = max((t for t in turnos if texto.endswith(t)), key=len, default=None)
                encargo = cita
                if cita:
                    antes = texto[:-len(cita)]
                    m = {**m, "content": ([{"type": "text", "text": antes}] if antes else []) + turnos[cita]}
            elif m.get("role") == "tool":
                partes = [_texto(m.get("content"))]
                if suyas := abiertas.get(str(m.get("tool_call_id"))):
                    partes.append(f"<tools>\n{suyas[1]}\n</tools>")
                if encargo:
                    partes.append("\n" + ENCARGO.format(encargo))
                m = {**m, "content": "\n".join(partes)}
            sal.append(m)
        return {**{k: v for k, v in cuerpo.items() if k not in ("messages", "reasoning_effort", "chat_template_kwargs")},
                "messages": sal, "cache_prompt": True, "id_slot": HUECO_ASISTENTE, "parallel_tool_calls": False,
                "reasoning_effort": "low",
                # Con la cita delante, o tras una herramienta, a contestar: la persona está esperando.
                "chat_template_kwargs": {"aparte": sorted(n for n in map(_nombre, aparte) if n in escritas),
                                         **({"dicho": cita} if cita else {"directo": True})}}

    def _acaba(self, pedido: dict, respuesta: bytes) -> None:
        """Guarda la conversación con lo que se acaba de contestar, para citar encima el turno siguiente."""
        texto = razona = ""
        for linea in respuesta.splitlines():
            if not linea.startswith(b"data: {"):
                continue
            for opcion in json.loads(linea[6:]).get("choices") or []:
                delta = opcion.get("delta") or {}
                if delta.get("tool_calls"):                # sigue omp, con el resultado: aún no le toca a la persona
                    return
                texto, razona = texto + (delta.get("content") or ""), razona + (delta.get("reasoning_content") or "")
        # Con «.» la app solo hace que se lean las indicaciones: la conversación de verdad empieza después, sin ese mensaje.
        if texto and _texto(pedido["messages"][-1].get("content")).split("\n")[-1].strip() != ".":
            guardado = {k: v for k, v in pedido.items() if k in ("tools", "id_slot", "cache_prompt", "parallel_tool_calls")}
            contestado = {"role": "assistant", "content": texto, **({"reasoning_content": razona} if razona else {})}
            with self._cerrojo:
                self._seguida = {**guardado, "messages": [*pedido["messages"], contestado],
                                 "aparte": pedido["chat_template_kwargs"]["aparte"]}

    def _manejador(self):
        dueno = self

        class Manejador(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.0"

            def log_message(self, *_):
                pass

            def _ruta(self) -> str | None:
                """Lo que se pide, si trae la clave en la dirección y viene de este Mac."""
                anfitrion = str(self.headers.get("Host") or "").rsplit(":", 1)[0]
                camino, _, resto = self.path.lstrip("/").partition("/")
                vale = hmac.compare_digest(camino.encode(), dueno._camino.encode()) and anfitrion in ("127.0.0.1", "localhost")
                return resto if vale else None

            def _json(self, estado: int, dato: dict) -> None:
                datos = json.dumps(dato).encode()
                self.send_response(estado)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(datos)))
                self.end_headers()
                self.wfile.write(datos)

            def do_GET(self):
                if self._ruta() != "v1/models":
                    return self._json(404, {"error": {"message": "not found"}})
                self._json(200, {"object": "list", "data": [{"id": ID, "object": "model"}]})

            def do_POST(self):
                largo = self.headers.get("Content-Length") or ""
                if self._ruta() != "v1/chat/completions":
                    return self._json(404, {"error": {"message": "not found"}})
                if not re.fullmatch(r"[0-9]{1,9}", largo) or int(largo) > CUERPO_MAXIMO:
                    return self._json(413, {"error": {"message": "too large"}})
                try:
                    pedido = dueno.prepara(json.loads(self.rfile.read(int(largo))))
                    datos = json.dumps(pedido).encode()
                except (ValueError, TypeError, AttributeError):
                    return self._json(400, {"error": {"message": "bad request"}})
                with dueno._cerrojo:
                    dueno._trabajando += 1
                try:
                    if recibido := self._pasa(datos):
                        dueno._acaba(pedido, recibido)
                finally:
                    with dueno._cerrojo:
                        dueno._trabajando -= 1

            def _pasa(self, datos: bytes) -> bytes | None:
                """La respuesta del motor según llega. La devuelve si ha llegado entera."""
                turno = getattr(dueno._sesion, "numero", None)
                conexion = http.client.HTTPConnection(*dueno._motor, timeout=600)
                todo = bytearray()
                try:
                    conexion.request("POST", "/v1/chat/completions", datos, {
                        "Content-Type": "application/json", "Authorization": f"Bearer {dueno._clave}"})
                    respuesta = conexion.getresponse()
                    self.send_response(respuesta.status)
                    self.send_header("Content-Type", respuesta.headers.get("Content-Type", "application/json"))
                    self.end_headers()
                    while trozo := respuesta.read1(65536):
                        if b'"tool_calls"' in trozo and not dueno._deja_actuar(turno, self.connection):
                            return None
                        todo += trozo
                        self.wfile.write(trozo)
                        self.wfile.flush()
                    return bytes(todo) if respuesta.status == 200 and todo.rstrip().endswith(b"[DONE]") else None
                except (OSError, http.client.HTTPException):
                    return None                             # omp ha cortado, o el motor: al cerrar, deja de escribir
                finally:
                    conexion.close()
        return Manejador
