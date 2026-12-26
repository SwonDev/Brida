"""Motores de voz y música: mlx-audio por ejecutor fijo y ACE Music v1 Flash por su servicio nativo en loopback."""
from __future__ import annotations

import contextlib
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import urllib.error
import urllib.request

from . import atado, bibliotecas, motores, procesos, rutas, util
from .almacenamiento_config import nombre_visible
from .generar_procesos import (
    _apagar, _cola_redactada, _copiar_entradas, _lanzar_ejecutor, _puerto_alto, _redactar, entorno_generacion,
    entorno_mlx_audio,
)
from .generar_recursos import ACEMUSIC_REPO, RAM_STREAMED_GIB, _ram_total_gib
from .generar_reglas import REPO_HF, REVISION
from .generar_turno import _Trabajo

EJECUTOR_VOZ = os.path.join(os.path.dirname(os.path.abspath(__file__)), "voz_ejecutor.py")


def _mlx_audio(trabajo: _Trabajo, receta: dict, plantilla: dict, carpeta: str, entradas_ya: dict | None = None) -> list[dict]:
    """Voz con mlx-audio. El ejecutor fijo (`voz_ejecutor.py`) corre con el Python del entorno de mlx-audio en modo
    aislado (`-I`), sin red y con el modelo desde su instantánea; la receta (con el texto) va por stdin, nunca por
    argv, y los eventos vuelven por stdout. `entradas_ya`: entradas ya copiadas por quien llama (la comprobación
    previa de una conversión), que entonces las borra él."""
    binario = motores.binario("mlx-audio")
    python = os.path.join(os.path.dirname(binario or ""), "python")
    if not binario or not os.path.isfile(python):
        raise RuntimeError("mlx-audio no está instalado")
    repo = receta["modelo"]["id"][3:].split("@", 1)[0]
    if not REPO_HF.fullmatch(repo):
        raise RuntimeError("repo de mlx-audio no válido")
    snap = bibliotecas.snapshot(repo, receta["modelo"]["revision"])
    if not REVISION.fullmatch(str(receta["modelo"]["revision"] or "")) or not os.path.isdir(snap) \
            or not rutas.dentro_nvme(snap):
        raise RuntimeError(f"la instantánea del modelo no está en la caché de HF {nombre_visible('de')}")
    p = receta["parametros"]
    if entradas_ya is None:
        nombres = _copiar_entradas(receta, trabajo.jid)
        entradas = {rol: os.path.join(rutas.GENERACIONES, "entradas", n) for rol, n in nombres.items()}
    else:
        entradas = entradas_ya
    ej = {"modo": receta["modo"], "familia": receta["modelo"]["familia"], "modelo_ruta": snap, "salida": carpeta,
          "texto": receta.get("prompt") or "", "voz": p.get("voz"), "idioma": p.get("idioma"),
          "velocidad": p.get("velocidad"), "temperatura": p.get("temperatura"), "seed": p.get("seed"),
          "instrucciones": receta.get("instrucciones") or "", "texto_referencia": receta.get("texto_referencia") or "",
          "referencia": entradas.get("referencia"), "audio": entradas.get("audio"),
          "referencia_min_s": plantilla.get("referencia_min_s") or 3,
          "letra": receta.get("letra") or "", "duracion": p.get("duracion"), "pasos": p.get("pasos")}
    if receta["tipo"] == "musica":
        ej["modo"] = "musica"
    try:
        if ej["familia"] == "kokoro":
            voz = os.path.join(snap, "voices", f"{p.get('voz')}.safetensors")
            if not re.fullmatch(r"[A-Za-z0-9_-]{1,40}", str(p.get("voz") or "")) or not os.path.isfile(voz) \
                    or not rutas.dentro_nvme(os.path.realpath(voz)):
                raise RuntimeError("esa voz de Kokoro no está en el modelo instalado")
            ej["voz_ruta"] = voz
        env = entorno_mlx_audio(os.path.join(rutas.GENERACIONES, ".mlx-audio"), binario=python)
        trabajo.publicar(fase="generando", paso="cargando el modelo de voz")
        return _lanzar_ejecutor(trabajo, python, EJECUTOR_VOZ, ej, env, carpeta, receta,
                                {"stt": "transcribiendo", "txt2music": "componiendo la canción"}.get(receta["modo"],
                                                                                                  "generando la voz"))
    finally:
        if entradas_ya is None:
            shutil.rmtree(os.path.join(rutas.GENERACIONES, "entradas", trabajo.jid), ignore_errors=True)


ARRANQUE_SERVICIO_MAX_S = 600


class _ServicioACEMusic:
    """ACE Music: cliente del servicio nativo de ACE Music en loopback (solo esta máquina; sin login ni clave).
    GET lee y POST cambia; un error de la API es JSON con un solo campo «error», que se redacta con la receta
    antes de cortarlo: puede repetir la petición."""

    def __init__(self, puerto: int, receta: dict) -> None:
        self.puerto = puerto
        self.receta = receta

    def _url(self, ruta: str) -> str:
        return f"http://127.0.0.1:{self.puerto}{ruta}"

    @staticmethod
    def _json(r) -> dict:
        crudo = r.read()
        return json.loads(crudo) if crudo.strip() else {}

    def _error(self, e: urllib.error.HTTPError) -> RuntimeError:
        try:
            detalle = json.loads(e.read().decode("utf-8", "replace")).get("error")
        except (ValueError, OSError):
            detalle = None   # cuerpo que no es JSON: queda el código y el motivo HTTP
        return RuntimeError(f"el servicio de ACE Music respondió {e.code}: {_redactar(str(detalle or e.reason), self.receta)[:300]}")

    def get(self, ruta: str, timeout: float = 15) -> dict:
        try:
            with urllib.request.urlopen(self._url(ruta), timeout=timeout) as r:
                return self._json(r)
        except urllib.error.HTTPError as e:
            raise self._error(e) from e

    def get_crudo(self, ruta: str, timeout: float = 300) -> bytes:
        try:
            with urllib.request.urlopen(self._url(ruta), timeout=timeout) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            raise self._error(e) from e

    def post(self, ruta: str, cuerpo: dict | None = None, timeout: float = 15) -> dict:
        data = json.dumps(cuerpo if cuerpo is not None else {}).encode()
        req = urllib.request.Request(self._url(ruta), data=data, method="POST",
                                     headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return self._json(r)
        except urllib.error.HTTPError as e:
            raise self._error(e) from e


def _acemusic(trabajo: _Trabajo, receta: dict, plantilla: dict, carpeta: str,
              *, lanzar=None, puerto: int | None = None) -> list[dict]:
    """ACE Music: música con ACE Music v1 Flash. El servicio nativo del motor (`acemusic serve`) se levanta en
    loopback con los pesos de la caché de HF, la receta viaja por su API HTTP (nunca por argv), y el servicio se
    para al terminar como los demás motores de servicio. `lanzar` y `puerto`: puntos de inyección de las pruebas
    de contrato (servidor falso de la API)."""
    binario = motores.binario("acemusic")
    if not binario or not os.path.isfile(binario):
        raise RuntimeError("acemusic no está instalado")
    raiz = motores.raiz_en_uso("acemusic")
    python = os.path.join(raiz, ".venv", "bin", "python")
    if not os.path.isfile(python):
        raise RuntimeError("acemusic no trae su entorno Python (.venv)")
    repo = str(receta["modelo"]["id"]).removeprefix("hf:").split("@", 1)[0]
    if repo != ACEMUSIC_REPO or not REPO_HF.fullmatch(repo):
        raise RuntimeError("el modelo de la receta no es ACE Music v1 Flash")
    revision = str(receta["modelo"].get("revision") or "")
    if not REVISION.fullmatch(revision):
        raise RuntimeError("la revisión del modelo no es válida")
    snap = bibliotecas.snapshot(repo, revision)
    if not os.path.isdir(snap) or not rutas.dentro_nvme(snap):
        raise RuntimeError(f"la instantánea del modelo no está en la caché de HF {nombre_visible('de')}")
    faltan = [c for c in ("lm", "drafter", "dit", "decoder") if not os.path.isdir(os.path.join(snap, c))]
    if faltan:
        raise RuntimeError(f"faltan en la instantánea: {', '.join(faltan)}; "
                           f"descárgalos con para_motor acemusic")
    p = receta["parametros"]
    letra = "" if p.get("instrumental") == "sí" else str(receta.get("letra") or "")
    cuerpo = {"caption": str(receta.get("prompt") or ""), "lyrics": letra, "duration": float(p["duracion"])}
    if p.get("seed") is not None:
        cuerpo["seed"] = int(p["seed"])
    # Por debajo del umbral streamed se usa el modo por etapas (el LM se descarga antes del lado de audio).
    ram = _ram_total_gib()
    por_etapas = ram is not None and ram < RAM_STREAMED_GIB
    puerto = puerto or _puerto_alto("no hay un puerto libre para el servicio de ACE Music")
    base = os.path.join(rutas.GENERACIONES, ".acemusic")
    env = entorno_generacion(base, binario=binario)
    env["ACEMUSIC_PYTHON"] = python
    # El ejecutor Rust delega en python -m acemusic.engine; ese paquete vive en el
    # checkout fijado junto al entorno virtual y no se instala con uv export.
    # Añadir su raíz explícitamente evita depender del cwd del binario nativo.
    raiz_codigo = os.path.join(raiz, "ACE-Music-V1-Flash")
    env["PYTHONPATH"] = os.pathsep.join(
        p for p in (raiz_codigo, env.get("PYTHONPATH")) if p
    )
    # El servicio sincroniza directorios con fsync al persistir cada evento. Algunas
    # carpetas de salida están en SMB, donde esa operación devuelve ENOTSUP; su
    # estado efímero vive en un directorio local privado y solo el FLAC final pasa
    # a la carpeta persistente elegida por el usuario.
    servicio = tempfile.mkdtemp(prefix=f"brida-acemusic-{trabajo.jid}-")
    orden = [binario, "serve", "--port", str(puerto), "--backend", "mlx", "--lm-backend", "mlx",
             "--models", snap, "--out", servicio]
    if por_etapas:
        orden.append("--staged")
    registro = os.path.join(env["TMPDIR"], f"acemusic-{trabajo.jid}.log")
    proc = cliente = None
    ident = ""
    try:
        with util.abrir_privado(registro, "w") as log:
            proc = (lanzar or subprocess.Popen)(orden, cwd=os.path.dirname(binario), env=env,
                                               stdout=log, stderr=subprocess.STDOUT,
                                               stdin=subprocess.DEVNULL, start_new_session=True)
        atado.atar(proc)
        trabajo.publicar(fase="arrancando", paso="arrancando el servicio de ACE Music")
        cliente = _ServicioACEMusic(puerto, receta)
        inicio = time.monotonic()
        while True:
            trabajo.comprobar()
            if proc.poll() is not None:
                raise RuntimeError(f"el servicio de ACE Music salió con {proc.returncode}: "
                                   f"{_cola_redactada(registro, receta).strip()}")
            try:
                info = cliente.get("/api/info", timeout=5)
            except (OSError, RuntimeError):
                info = {}   # el servicio aún no escucha o no responde; se reintenta hasta el plazo
            if info.get("readiness") == "ready":
                trabajo.marca("listo")
                break
            if info.get("readiness") == "failed":
                raise RuntimeError(f"el servicio de ACE Music no pudo cargar los modelos: "
                                   f"{_arranque_fallido(cliente, registro, receta)}")
            if time.monotonic() - inicio > ARRANQUE_SERVICIO_MAX_S:
                raise RuntimeError(f"el servicio de ACE Music no respondió en {ARRANQUE_SERVICIO_MAX_S} s")
            time.sleep(1)
        trabajo.publicar(fase="generando", paso="componiendo la canción")
        # El servicio local lo usa solo Brida: quien escucha en el puerto debe ser el proceso que Brida lanzó o un
        # hijo suyo. Si el puerto lo ocupa otro, no se le envía la receta ni la canción, y tampoco se le da el
        # apagado: solo se cierra el proceso que lanzó Brida. Reutiliza el mecanismo de dueño de puerto del repo.
        if not procesos.escucha_el_proceso(puerto, proc.pid):
            cliente = None
            raise RuntimeError("otro proceso ocupa el puerto del servicio de ACE Music; no se le envía la canción")
        sesion = cliente.post("/api/sessions", cuerpo, timeout=30)
        ident = str(sesion.get("id") or "")
        if not re.fullmatch(r"[0-9a-f]{32}", ident):
            raise RuntimeError("el servicio de ACE Music no dio un id de canción válido")
        trabajo.marca("aceptado")
        _seguir_cancion(trabajo, cliente, ident, proc, registro, receta)
        crudo = cliente.get_crudo(f"/api/sessions/{ident}/flac")
        if crudo[:4] != b"fLaC":
            raise RuntimeError("el servicio de ACE Music no dio un FLAC válido")
        os.makedirs(carpeta, mode=0o700, exist_ok=True)
        ruta = os.path.join(carpeta, "cancion.flac")
        with open(ruta, "wb") as f:
            f.write(crudo)
        os.chmod(ruta, 0o600)
        return [{"ruta": ruta, "mime": "audio/flac"}]
    finally:
        if proc is not None and proc.poll() is None:
            if cliente is not None:
                if trabajo.cancelado() and ident:
                    with contextlib.suppress(Exception):
                        cliente.post(f"/api/sessions/{ident}/stop", timeout=10)
                with contextlib.suppress(Exception):
                    cliente.post("/api/shutdown", timeout=15)
                try:
                    proc.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    _apagar(proc)
            else:
                _apagar(proc)   # el puerto lo ocupa otro: se cierra ya el proceso propio, sin esperar 30 s
        with contextlib.suppress(OSError):
            os.unlink(registro)   # podría llevar trozos de la petición; los errores ya van redactados
        shutil.rmtree(servicio, ignore_errors=True)


def _arranque_fallido(cliente: _ServicioACEMusic, registro: str, receta: dict) -> str:
    """La causa del arranque fallido: el error que el servicio guarda por modelo y, si no, la cola del registro."""
    try:
        inicio = cliente.get("/api/startup", timeout=10)
        errores = [f"{e.get('name')}: {e.get('error')}" for e in inicio.get("models") or [] if e.get("error")]
        if errores:
            return _redactar("; ".join(errores), receta)[:300]
    except (OSError, RuntimeError):
        pass   # sin detalle del servicio: queda la cola del registro
    cola = _cola_redactada(registro, receta).strip()
    return cola or "sin causa del servicio"


def _plazo_maximo_cancion(duracion: float) -> float:
    """Tope solicitado: al menos diez minutos y, si es mayor, tres veces la duración pedida."""
    return max(600.0, float(duracion) * 3.0)


def _seguir_cancion(trabajo: _Trabajo, cliente: _ServicioACEMusic, ident: str, proc: subprocess.Popen,
                    registro: str, receta: dict) -> None:
    """Sigue una canción por su API: el progreso llega por eventos (primer audio, segundos de audio) y la causa
    de los errores, por su evento `error`. Termina cuando la canción está completa; lanza si falla, se detiene,
    el servicio muere o se cancela el trabajo."""
    visto = 0
    duracion = float((receta.get("parametros") or {}).get("duracion") or 0)
    plazo = _plazo_maximo_cancion(duracion)
    limite = time.monotonic() + plazo
    while True:
        trabajo.comprobar()
        restante = limite - time.monotonic()
        if restante <= 0:
            mensaje = f"La generación de música superó el tiempo máximo de {int(plazo)} s."
            try:
                cliente.post(f"/api/sessions/{ident}/stop", timeout=10)
            except (OSError, RuntimeError) as error:
                raise RuntimeError(f"{mensaje} No se pudo cancelar la canción: {error}") from error
            raise RuntimeError(mensaje)
        if proc.poll() is not None:
            raise RuntimeError(f"el servicio de ACE Music salió con {proc.returncode}: "
                               f"{_cola_redactada(registro, receta).strip()}")
        try:
            pagina = cliente.get(f"/api/sessions/{ident}/events?since={visto}", timeout=min(15, restante))
        except (TimeoutError, urllib.error.URLError):
            if time.monotonic() >= limite:
                continue
            raise
        if time.monotonic() >= limite:
            continue
        for ev in pagina.get("events") or []:
            seq = ev.get("seq")
            if isinstance(seq, int):
                visto = max(visto, seq)
            tipo = ev.get("event")
            if tipo == "first_pcm":
                if "primer_paso" not in trabajo.marcas:
                    trabajo.marca("primer_paso")
                    trabajo.publicar(paso="primer audio listo")
            elif tipo == "audio":
                fin = ev.get("end")
                if isinstance(fin, (int, float)) and fin > 0:
                    trabajo.publicar(False, progreso={"hechos": round(fin / 48000), "total": None,
                                                      "unidad": "segundos de audio"})
            elif tipo == "error":
                raise RuntimeError(_redactar(str(ev.get("message") or "el servicio dio un error"), receta)[:300])
        estado = str(pagina.get("status") or "")
        if estado == "complete":
            trabajo.marca("fin")
            return
        if estado == "failed":
            raise RuntimeError("la canción falló en el servicio de ACE Music")
        if estado == "stopped":
            raise RuntimeError("la canción se detuvo antes de terminar en el servicio de ACE Music")
        if estado not in ("created", "queued", "running", "pausing", "paused"):
            raise RuntimeError(f"estado desconocido de la canción en ACE Music: {estado[:40]}")
        time.sleep(min(1, max(0, limite - time.monotonic())))
