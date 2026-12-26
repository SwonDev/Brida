"""Servicio de chat multimodal efímero del gestor: un modelo local por HTTP en 127.0.0.1. Corre con `python -I` y no importa nada del gestor. El
modelo lo carga aquí mismo mlx-vlm (con el Python de su runtime) o, si la configuración trae `puente`, lo sirve `mcode-servidor` con el motor
del catálogo y aquí solo se reenvía.

Seguridad, como los servicios de voz y Haru:
- solo 127.0.0.1; cada petición exige un Host de loopback y la cabecera `X-Gestor-Token` (403 si no);
- solo dos rutas: `GET /v1/salud` y `POST /v1/chat`; no se usa el servidor de mlx-vlm (clúster, distribución, rsync);
- el modelo lo fija el gestor al arrancar (la carpeta local de su snapshot, o el puerto de loopback del puente): sin
  red, sin `trust_remote_code`;
- imágenes: solo rutas dentro de las raíces que fija el gestor (generaciones y la caché de miniaturas de Brida), sin
  enlaces, PNG, JPEG o WebP de hasta 8 MiB; o un data URI de esos tipos, que se escribe en un temporal 0600 y se borra
  al terminar. Nunca una URL: el cargador de mlx-vlm descargaría por http;
- exclusiones fijas: términos de menores junto a contenido sexual, en lo que pide el usuario (se rechaza) y en la respuesta (no se entrega).
  Nada más se filtra;
- `guarda_contenido: false`: ni los textos ni las imágenes se escriben en registros; el registro solo lleva cifras;
- una generación a la vez (409 si hay otra); se apaga tras `reposo_s` sin peticiones.

Configuración por stdin (JSON): {"puerto", "token", "modelo", "reposo_s", "raices", "temporal", "razonamiento",
"exclusiones": {"menores": {"palabras", "subcadenas"}, "sexual": {"palabras", "subcadenas"}}, "puente"?: {"puerto",
"archivo_clave", "ruta_lsof", "orden" o "dueno", "contexto", "espera_s", "vigia", "sin_vision"}}. Con `orden`, el servidor del
modelo se lanza en este grupo de procesos y se apaga con él; con `dueno` ([pid, inicio]) ya estaba en marcha. La conversación solo se envía si
quien escucha en el puerto es ese proceso.
"""

import base64
import contextlib
import hmac
import inspect
import json
import os
import re
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import types
import unicodedata
import urllib.request

HOSTS_LOOPBACK = {"127.0.0.1", "localhost", "[::1]", "::1"}
MAX_CUERPO = 16 * 1024 * 1024
MAX_IMAGEN = 8 * 1024 * 1024
MAX_IMAGENES = 4
MAX_TEXTO = 8000
MAX_MENSAJES = 40
# Tope absoluto de la familia mlx; el tope efectivo es el contexto publicado
# por el modelo (lo baja `validar` con `contexto=` y lo vuelve a bajar el arranque).
MAX_TOKENS = 1_048_576
# Espejo de `gestor_modelos.perfiles.limites("mlx")`. Este módulo corre con
# `python -I` y no puede importar el gestor; una prueba compara los dos diccionarios.
LIMITES = {
    "temperatura": (0.0, 2.0),
    "top_p": (0.01, 1.0),
    "top_k": (0, 512),
    "repeticion": (1.0, 2.0),
    "min_p": (0.0, 1.0),
    "semilla": (-1, 2_147_483_647),
    "presencia": (-2.0, 2.0),
    "frecuencia": (-2.0, 2.0),
    "contexto": (512, 1_048_576),
    "max_tokens": (1, MAX_TOKENS),
}
NEUTROS = dict(
    top_p=0.9,
    top_k=0,
    repeticion=1.0,
    min_p=0.0,
    semilla=-1,
    presencia=0.0,
    frecuencia=0.0,
    sistema="",
    plantilla="",
    origen_plantilla="motor",
)
MAX_SISTEMA = 8000
MAX_PLANTILLA = 16000
ORIGENES_PLANTILLA = ("motor", "tokenizer", "gguf", "usuario")
NIVELES = ("off", "low", "medium", "high")
RE_DATA = re.compile(r"data:image/(png|jpeg|webp);base64,([A-Za-z0-9+/=\s]+)\Z")
RE_MARCA = re.compile(r"<\|[a-z_]+\|>")
_CONTROL = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")


def permitido(cabeceras: dict, token: str) -> bool:
    """Host de loopback y el token de la sesión (comparación de tiempo constante)."""
    host = str(cabeceras.get("host") or "")
    nombre = (
        host.split("]")[0] + "]" if host.startswith("[") else host.rsplit(":", 1)[0]
    )
    return nombre in HOSTS_LOOPBACK and hmac.compare_digest(
        str(cabeceras.get("x-gestor-token") or ""), token
    )


def _normal(texto: str) -> str:
    return unicodedata.normalize("NFKC", str(texto or "")).casefold()


def excluido(texto: str, excl: dict) -> bool:
    """Menores y contenido sexual a la vez (las dos exclusiones fijas no dependen de ningún ajuste)."""
    t = _normal(texto)

    def casa(grupo):
        g = excl.get(grupo) or {}
        return any(p.search(t) for p in g.get("palabras", [])) or any(
            p.search(t) for p in g.get("subcadenas", [])
        )

    return casa("menores") and casa("sexual")


def _es_imagen(datos: bytes) -> bool:
    return datos.startswith((b"\x89PNG\r\n\x1a\n", b"\xff\xd8\xff")) or (
        datos[:4] == b"RIFF" and datos[8:12] == b"WEBP"
    )


def imagen_local(valor: str, raices: list, temporal: str, creados: list) -> str:
    """Ruta local de una imagen permitida, o ValueError. Los data URI se escriben en `temporal` (se anotan en
    `creados` para borrarlos)."""
    if not isinstance(valor, str) or not valor:
        raise ValueError("imagen: una ruta o un data URI")
    m = RE_DATA.fullmatch(valor.strip())
    if m:
        try:
            datos = base64.b64decode(re.sub(r"\s", "", m.group(2)), validate=True)
        except ValueError:
            raise ValueError("imagen: base64 no válido") from None
        if not 0 < len(datos) <= MAX_IMAGEN or not _es_imagen(datos):
            raise ValueError("imagen: PNG, JPEG o WebP de hasta 8,4 MB")
        fd, ruta = tempfile.mkstemp(
            prefix="img-", suffix="." + m.group(1), dir=temporal
        )
        creados.append(ruta)
        with os.fdopen(fd, "wb") as f:
            f.write(datos)
        return ruta
    if "://" in valor or valor.startswith("data:"):
        raise ValueError(
            "imagen: nunca una URL; una ruta del gestor o un data URI de imagen"
        )
    if os.path.islink(valor):
        raise ValueError("imagen: sin enlaces simbólicos")
    real = os.path.realpath(valor)
    if not any(
        real.startswith(os.path.realpath(r) + os.sep) for r in raices
    ) or not os.path.isfile(real):
        raise ValueError(
            "imagen: fuera de las generaciones y de la caché de miniaturas"
        )
    if not 0 < os.path.getsize(real) <= MAX_IMAGEN:
        raise ValueError("imagen: hasta 8,4 MB")
    with open(real, "rb") as f:
        if not _es_imagen(f.read(12)):
            raise ValueError("imagen: PNG, JPEG o WebP")
    return real


CAMPOS_PERFIL = (
    "temperatura",
    "top_p",
    "top_k",
    "repeticion",
    "min_p",
    "semilla",
    "presencia",
    "frecuencia",
    "max_tokens",
    "sistema",
    "plantilla",
    "origen_plantilla",
    "contexto",
)
CAMPOS_PERMITIDOS = {"mensajes", "razonamiento", "stream", "perfil", *CAMPOS_PERFIL}
CAMPOS_NUMERICOS = (
    "max_tokens",
    "temperatura",
    "top_p",
    "top_k",
    "repeticion",
    "min_p",
    "semilla",
    "presencia",
    "frecuencia",
    "contexto",
)


def _contexto_modelo(config) -> int | None:
    """Contexto publicado por el modelo, si la configuración lo trae."""
    if not isinstance(config, dict):
        return None
    for parte in (config, config.get("text_config") or {}):
        if not isinstance(parte, dict):
            continue
        for clave in ("max_position_embeddings", "n_positions",
                      "context_length", "max_sequence_length"):
            valor = parte.get(clave)
            if isinstance(valor, int) and not isinstance(valor, bool) \
                    and 0 < valor <= LIMITES["contexto"][1]:
                return valor
    return None


def _numero(cuerpo: dict, campo: str):
    """Número finito dentro del rango del perfil; `None` si el campo no viene."""
    if campo not in cuerpo:
        return None
    valor = cuerpo[campo]
    if isinstance(valor, bool) or not isinstance(valor, (int, float)):
        raise ValueError(f"{campo}: debe ser un número")
    if isinstance(valor, float) and (
        valor != valor or valor in (float("inf"), float("-inf"))
    ):
        raise ValueError(f"{campo}: debe ser finito")
    minimo, maximo = LIMITES[campo]
    if not minimo <= valor <= maximo:
        raise ValueError(f"{campo}: {minimo}..{maximo}")
    return int(valor) if campo in ("top_k", "semilla", "max_tokens") else float(valor)


def tope_salida(contexto: int | None) -> int:
    """Máximo de tokens de salida que acepta este modelo.

    El contexto publicado por el modelo manda; sin él se usa el tope histórico
    del ejecutor (2048). Es el mismo valor que `validar` aplica y que `/v1/salud`
    publica para que la app recorte antes de enviar.
    """
    tope = int(contexto) if isinstance(contexto, int) and contexto > 0 else 2048
    return min(tope, LIMITES["max_tokens"][1])


def validar(cuerpo: dict, *, contexto: int | None = None) -> dict:
    """Mensajes, imágenes, tokens, razonamiento y TODOS los campos del perfil.

    Acepta el perfil suelto o anidado (compatibilidad con clientes anteriores), pero
    nunca lo devuelve como objeto: el motor recibe valores planos y acotados.
    """
    if not isinstance(cuerpo, dict) or set(cuerpo) - CAMPOS_PERMITIDOS:
        raise ValueError("campos: mensajes, parámetros del perfil, razonamiento y stream")
    valores = {}
    anidado = cuerpo.get("perfil")
    if anidado is not None:
        if not isinstance(anidado, dict) or set(anidado) - set(CAMPOS_PERFIL):
            raise ValueError("perfil: solo parámetros conocidos")
        valores.update(anidado)
    # Los campos sueltos mandan sobre el objeto anidado (contrato de la app).
    for clave in CAMPOS_PERFIL:
        if clave in cuerpo:
            valores[clave] = cuerpo[clave]
    mensajes = cuerpo.get("mensajes")
    if not isinstance(mensajes, list) or not 0 < len(mensajes) <= MAX_MENSAJES:
        raise ValueError(f"mensajes: de 1 a {MAX_MENSAJES}")
    limpios = []
    for i, m in enumerate(mensajes):
        if (
            not isinstance(m, dict)
            or set(m) - {"rol", "texto", "imagenes"}
            or m.get("rol") not in ("usuario", "modelo")
        ):
            raise ValueError("cada mensaje: {rol: usuario|modelo, texto, imagenes?}")
        texto = m.get("texto")
        if (
            not isinstance(texto, str)
            or len(texto) > MAX_TEXTO
            or any(
                unicodedata.category(c) in ("Cc", "Cf") and c not in "\n\t"
                for c in texto
            )
        ):
            raise ValueError(
                f"texto: hasta {MAX_TEXTO} caracteres, sin caracteres de control"
            )
        imagenes = m.get("imagenes", [])
        if not isinstance(imagenes, list) or len(imagenes) > MAX_IMAGENES:
            raise ValueError(f"imagenes: hasta {MAX_IMAGENES}")
        if imagenes and (m["rol"] != "usuario" or i != len(mensajes) - 1):
            raise ValueError("las imágenes van en el último mensaje del usuario")
        limpios.append({"rol": m["rol"], "texto": texto, "imagenes": imagenes})
    if limpios[-1]["rol"] != "usuario":
        raise ValueError("el último mensaje es del usuario")
    razon = cuerpo.get("razonamiento", "off")
    if razon not in NIVELES:
        raise ValueError(f"razonamiento: {', '.join(NIVELES)}")
    stream = cuerpo.get("stream", False)
    if not isinstance(stream, bool):
        raise ValueError("stream: boolean")
    resultado = {
        "mensajes": limpios,
        "max_tokens": 512,
        "temperatura": 0.0,
        "razonamiento": razon,
        "stream": stream,
        **NEUTROS,
    }
    for campo in CAMPOS_NUMERICOS:
        numero = _numero(valores, campo)
        if numero is not None:
            resultado[campo] = numero
    tope = tope_salida(contexto)
    if resultado["max_tokens"] > tope:
        raise ValueError(f"max_tokens: 1..{tope}")
    for campo, limite in (("sistema", MAX_SISTEMA), ("plantilla", MAX_PLANTILLA)):
        texto = valores.get(campo, "")
        if not isinstance(texto, str) or len(texto) > limite or _CONTROL.search(texto):
            raise ValueError(
                f"{campo}: hasta {limite} caracteres, sin caracteres de control"
            )
        resultado[campo] = texto
    if resultado["origen_plantilla"] not in ORIGENES_PLANTILLA:
        raise ValueError("origen_plantilla: desconocido")
    return resultado


def _opciones(funcion, candidatos: dict) -> dict:
    """Pasa al motor solo los argumentos que su versión de mlx-vlm acepta.

    Un valor `None` nunca llega al motor: mlx-vlm compara `top_k`/`min_p` y un
    `None` lanza TypeError aunque la firma acepte `**kwargs`. Los valores «sin
    filtro» (0) se omiten en `opciones_generacion`, no se convierten en `None`.
    """
    candidatos = {k: v for k, v in candidatos.items() if v is not None}
    try:
        parametros = inspect.signature(funcion).parameters
    except (TypeError, ValueError):
        return {}
    if any(p.kind == inspect.Parameter.VAR_KEYWORD for p in parametros.values()):
        return dict(candidatos)
    return {k: v for k, v in candidatos.items() if k in parametros}


def opciones_generacion(funcion, perfil: dict) -> dict:
    """Muestreo del perfil, con los nombres que usa mlx-vlm.

    `top_k` y `min_p` en 0 significan «desactivado»: se omiten del todo.
    """
    candidatos = {
        "top_p": perfil["top_p"],
        "repetition_penalty": perfil["repeticion"],
        "presence_penalty": perfil["presencia"],
        "frequency_penalty": perfil["frecuencia"],
    }
    if perfil["top_k"] > 0:
        candidatos["top_k"] = perfil["top_k"]
    if perfil["min_p"] > 0:
        candidatos["min_p"] = perfil["min_p"]
    if perfil["semilla"] >= 0:
        candidatos["seed"] = perfil["semilla"]
    return _opciones(funcion, candidatos)


def p_stream(cuerpo: dict) -> bool:
    return isinstance(cuerpo, dict) and cuerpo.get("stream") is True


def canales_stream(acumulado: str) -> tuple[str, str, bool]:
    """Texto visible acumulado por canal para Streaming SSE.

    Sin `strip`: el cliente emite cada trozo nuevo por diferencia de longitud,
    así que la cadena visible debe crecer monótonamente. El `strip` final se
    aplica solo al evento `final`.
    """
    texto = str(acumulado or "")
    if "<|content_text|>" in texto:
        antes, respuesta = texto.split("<|content_text|>", 1)
        pensado = (
            antes.split("<|content_thinking|>", 1)[1]
            if "<|content_thinking|>" in antes
            else ""
        )
        truncado = False
    elif "<|content_thinking|>" in texto:
        respuesta, pensado, truncado = (
            "",
            texto.split("<|content_thinking|>", 1)[1],
            True,
        )
    else:
        respuesta, pensado, truncado = texto, "", False
    limpio = lambda s: RE_MARCA.sub("", s)  # noqa: E731
    return limpio(respuesta), limpio(pensado), truncado


def evento_sse(nombre: str, datos: dict) -> str:
    """Un evento SSE completo; el contenido nunca incluye saltos en JSON."""
    return f"event: {nombre}\ndata: {json.dumps(datos, ensure_ascii=False)}\n\n"


def separar(salida: str) -> tuple[str, str | None, bool]:
    """(respuesta, razonamiento, truncado). Inkling 2 escribe `<|content_thinking|>…<|content_text|>…`; un modelo sin
    canales, solo la respuesta. Las marcas especiales no salen."""
    texto = str(salida or "")
    if "<|content_text|>" in texto:
        antes, respuesta = texto.split("<|content_text|>", 1)
        pensado = (
            antes.split("<|content_thinking|>", 1)[1]
            if "<|content_thinking|>" in antes
            else None
        )
        truncado = False
    elif "<|content_thinking|>" in texto:
        respuesta, pensado, truncado = (
            "",
            texto.split("<|content_thinking|>", 1)[1],
            True,
        )
    else:
        respuesta, pensado, truncado = texto, None, False
    limpiar = lambda s: RE_MARCA.sub("", s).strip() if s is not None else None  # noqa: E731
    return limpiar(respuesta), (limpiar(pensado) or None), truncado


def _tasa(valor) -> float | None:
    """Velocidad en tokens por segundo, con un decimal. Ausente o cero: no medido."""
    if valor is None:
        return None
    return round(float(valor), 1) or None


def metricas_de(out, *, generacion_s, memoria_modelo_gib, pico_gib) -> dict:
    """Cifras de una respuesta: las que publica el motor en `out` y las que mide el ejecutor. Lo que falta es None
    («no medido»); ningún valor se inventa. El TTFT lo mide el cliente desde la petición."""
    return {
        "tokens": getattr(out, "generation_tokens", None),
        "tok_s": _tasa(getattr(out, "generation_tps", None)),
        "prefill_tok_s": _tasa(getattr(out, "prompt_tps", None)),
        "prompt_tokens": getattr(out, "prompt_tokens", None),
        "generacion_s": generacion_s,
        "memoria_modelo_gib": memoria_modelo_gib,
        "pico_gib": pico_gib,
    }


class MotorMlxVlm:
    """El modelo cargado en este proceso por mlx-vlm."""

    sin_vision = None

    def __init__(self, conf: dict):
        import mlx.core as mx
        from mlx_vlm import load
        from mlx_vlm.utils import load_config

        self.mx = mx
        self.modelo, self.procesador = load(conf["modelo"])
        self.config = load_config(conf["modelo"])
        self.contexto = _contexto_modelo(self.config)
        self.memoria_gib = round(mx.get_active_memory() / 2**30, 2)

    def vivo(self) -> bool:
        return True

    def cerrar(self) -> None:
        """La memoria se libera con el proceso."""

    def _preparar(self, p: dict, mensajes: list, imagenes: list, extra: dict, funcion):
        from mlx_vlm.prompt_utils import apply_chat_template

        extra = dict(extra)
        if p["origen_plantilla"] == "usuario" and p["plantilla"]:
            extra.update(_opciones(apply_chat_template, {"chat_template": p["plantilla"]}))
        prompt = apply_chat_template(self.procesador, self.config, mensajes, num_images=len(imagenes), **extra)
        self.mx.reset_peak_memory()
        return funcion(
            self.modelo, self.procesador, prompt, imagenes or None,
            max_tokens=p["max_tokens"], temperature=p["temperatura"],
            verbose=False, **opciones_generacion(funcion, p),
        )

    def partes(self, p: dict, mensajes: list, imagenes: list, extra: dict):
        from mlx_vlm import stream_generate

        return self._preparar(p, mensajes, imagenes, extra, stream_generate)

    def entera(self, p: dict, mensajes: list, imagenes: list, extra: dict):
        from mlx_vlm import generate

        return self._preparar(p, mensajes, imagenes, extra, generate)

    def pico_gib(self) -> float:
        return round(self.mx.get_peak_memory() / 2**30, 2)


def cuerpo_openai(modelo: str, p: dict, mensajes: list, imagenes: list, extra: dict) -> dict:
    """La petición de `/v1/chat/completions`. Lo que vale su neutro no se envía: no todos los motores lo aceptan."""
    mensajes = [dict(m) for m in mensajes]
    if imagenes:
        partes = [{"type": "text", "text": mensajes[-1]["content"]}]
        for ruta in imagenes:
            with open(ruta, "rb") as f:
                datos = f.read(MAX_IMAGEN + 1)
            tipo = "png" if datos.startswith(b"\x89PNG") else "webp" if datos[:4] == b"RIFF" else "jpeg"
            partes.append({"type": "image_url", "image_url": {
                "url": f"data:image/{tipo};base64,{base64.b64encode(datos).decode('ascii')}"}})
        mensajes[-1]["content"] = partes
    cuerpo = {"model": modelo, "messages": mensajes, "max_tokens": p["max_tokens"], "temperature": p["temperatura"],
              "top_p": p["top_p"], "stream": True, "stream_options": {"include_usage": True}}
    for campo, nombre in (("top_k", "top_k"), ("repeticion", "repetition_penalty"), ("min_p", "min_p"),
                          ("semilla", "seed"), ("presencia", "presence_penalty"), ("frecuencia", "frequency_penalty")):
        if p[campo] != NEUTROS[campo]:
            cuerpo[nombre] = p[campo]
    if extra:
        cuerpo["chat_template_kwargs"] = extra
    return cuerpo


def _ps(pid: int, campo: str) -> str:
    # La fecha de inicio sale en el idioma del entorno: se fija para poder compararla con la que da el gestor.
    return subprocess.run(["/bin/ps", "-o", campo, "-p", str(pid)], capture_output=True, text=True, timeout=10,
                          env={"LC_ALL": "C"}).stdout.strip()


def escucha_solo(puerto: int, pid: int, lsof: str) -> bool:
    """¿Todo lo que escucha en el puerto es `pid` o desciende de él? Sin poder saberlo, no."""
    try:
        salida = subprocess.run([lsof, "-nP", f"-iTCP:{puerto}", "-sTCP:LISTEN", "-t"],
                                capture_output=True, timeout=10).stdout.split()
        for actual in map(int, salida):
            for _ in range(8):
                if actual == pid or actual <= 1:
                    break
                actual = int(_ps(actual, "ppid=") or 0)
            if actual != pid:
                return False
        return bool(salida)
    except (OSError, ValueError, subprocess.SubprocessError):
        return False


class MotorPuente:
    """El modelo servido por `mcode-servidor` en otro puerto de loopback, con la API de OpenAI."""

    memoria_gib = None

    def __init__(self, conf: dict):
        puente = conf["puente"]
        self.puerto = int(puente["puerto"])
        self.archivo_clave = puente["archivo_clave"]
        self.lsof = puente["ruta_lsof"]
        self.contexto = puente.get("contexto")
        self.sin_vision = puente.get("sin_vision")   # el aviso para la persona si el modelo no ve imágenes
        self.abrir = urllib.request.build_opener(urllib.request.ProxyHandler({})).open
        self.hijo, self.perdido = None, False
        if puente.get("orden"):
            # Lo que escribe el motor puede llevar texto de la conversación: solo se guarda el motivo si no arranca.
            self.hijo = subprocess.Popen(puente["orden"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                         stderr=subprocess.STDOUT)
            # Este proceso no puede importar `atado.py`: arranca el mismo guion, que para el motor si aquí se acaba sin cerrarlo.
            # Sin vigía el chat funciona igual.
            with contextlib.suppress(OSError):
                if puente.get("vigia"):
                    self.vigia = subprocess.Popen(["/bin/sh", puente["vigia"], str(self.hijo.pid)], stdin=subprocess.PIPE, env={},
                                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            self.ultima = b""
            threading.Thread(target=self._vaciar, daemon=True).start()
            self.dueno = [self.hijo.pid, _ps(self.hijo.pid, "lstart=")]
        else:
            self.dueno = puente["dueno"]
        self.modelo = self._esperar(conf["nombre"], float(puente.get("espera_s") or 300))

    def _vaciar(self) -> None:
        for linea in self.hijo.stdout:
            self.ultima = linea.strip()[:400] or self.ultima

    def _peticion(self, ruta: str, cuerpo: bytes | None = None) -> urllib.request.Request:
        """Una petición al motor con la clave de su arranque, si la tiene."""
        cabeceras = {"Content-Type": "application/json"}
        with contextlib.suppress(OSError), open(self.archivo_clave, encoding="ascii") as f:
            cabeceras["Authorization"] = f"Bearer {f.read(200)}"
        return urllib.request.Request(f"http://127.0.0.1:{self.puerto}{ruta}", data=cuerpo, headers=cabeceras)

    def _es_el_suyo(self) -> bool:
        """Otro programa podría quedarse con el puerto: se mira antes de cada envío."""
        pid, inicio = self.dueno
        return _ps(pid, "lstart=") == inicio and escucha_solo(self.puerto, pid, self.lsof)

    def _esperar(self, nombre: str, limite: float) -> str:
        inicio = time.monotonic()
        while time.monotonic() - inicio < limite:
            if self.hijo and self.hijo.poll() is not None:
                print(self.ultima.decode("utf-8", "replace"), file=sys.stderr, flush=True)
                raise SystemExit(self.hijo.returncode or 1)
            try:
                with self.abrir(self._peticion("/v1/models"), timeout=5) as r:
                    ids = [m["id"] for m in json.load(r)["data"]]
                if ids and self._es_el_suyo():
                    return nombre if nombre in ids else ids[0]
            except (OSError, ValueError, KeyError, TypeError):
                pass
            time.sleep(0.5)
        print("el servidor del modelo no arrancó a tiempo", file=sys.stderr, flush=True)
        self.cerrar()
        raise SystemExit(1)

    def vivo(self) -> bool:
        if self.perdido or (self.hijo and self.hijo.poll() is not None):
            return False
        with socket.socket() as s:
            s.settimeout(5)
            return s.connect_ex(("127.0.0.1", self.puerto)) == 0

    def cerrar(self) -> None:
        if self.hijo and self.hijo.poll() is None:
            # El motor puede tener sus propios hijos: se apaga el grupo entero, que es también el de este proceso.
            os.killpg(os.getpgrp(), signal.SIGTERM)

    def partes(self, p: dict, mensajes: list, imagenes: list, extra: dict):
        """Trozos con `.text`, con el razonamiento entre las mismas marcas de canal que escribe Inkling. El último
        lleva las cifras."""
        if not self._es_el_suyo():
            self.perdido = True   # el servicio se apaga solo y la siguiente carga empieza de nuevo
            raise RuntimeError("el puerto del modelo es de otro proceso")
        cuerpo = cuerpo_openai(self.modelo, p, mensajes, imagenes, extra)
        peticion = self._peticion("/v1/chat/completions", json.dumps(cuerpo).encode())
        pensando, cortada, uso, primero, terminada = False, False, {}, None, False
        with self.abrir(peticion, timeout=900) as r:
            for linea in r:
                if not linea.startswith(b"data:"):
                    continue
                dato = linea[5:].strip()
                if dato == b"[DONE]":
                    terminada = True
                    break
                evento = json.loads(dato)
                if evento.get("error"):
                    raise RuntimeError("el motor devolvió un error")
                uso = evento.get("usage") or uso
                for eleccion in evento.get("choices") or []:
                    delta = eleccion.get("delta") or {}
                    texto = ""
                    if pensado := delta.get("reasoning_content") or delta.get("reasoning"):
                        texto += pensado if pensando else "<|content_thinking|>" + pensado
                        pensando = True
                    if dicho := delta.get("content"):
                        texto += "<|content_text|>" + dicho if pensando else dicho
                        pensando = False
                    if eleccion.get("finish_reason"):
                        terminada, cortada = True, eleccion["finish_reason"] == "length"
                    if texto:
                        primero = primero or time.monotonic()
                        yield types.SimpleNamespace(text=texto)
        if not terminada:
            raise RuntimeError("el motor cortó la respuesta")
        tokens = uso.get("completion_tokens")
        segundos = time.monotonic() - primero if primero else 0
        yield types.SimpleNamespace(
            text="", truncado=cortada, generation_tokens=tokens, prompt_tokens=uso.get("prompt_tokens"),
            generation_tps=tokens / segundos if tokens and segundos > 0.05 else None)

    def entera(self, p: dict, mensajes: list, imagenes: list, extra: dict):
        texto, ultima = "", None
        for ultima in self.partes(p, mensajes, imagenes, extra):
            texto += ultima.text
        ultima.text = texto
        return ultima

    def pico_gib(self) -> None:
        return None


def main() -> int:
    conf = json.loads(sys.stdin.read())
    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["TRANSFORMERS_OFFLINE"] = "1"
    excl = {}
    for grupo in ("menores", "sexual"):
        g = (conf.get("exclusiones") or {}).get(grupo) or {}
        excl[grupo] = {
            "palabras": [re.compile(p, re.I) for p in g.get("palabras") or []],
            "subcadenas": [re.compile(p) for p in g.get("subcadenas") or []],
        }
        if not excl[grupo]["palabras"]:
            raise SystemExit("faltan las exclusiones: no se arranca")  # falla cerrado
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    motor = MotorPuente(conf) if conf.get("puente") else MotorMlxVlm(conf)
    mapa = conf.get("razonamiento") or {}
    cerrojo = threading.Lock()
    estado = {"ultima": time.monotonic(), "en_curso": 0}
    os.makedirs(conf["temporal"], mode=0o700, exist_ok=True)

    def chat(cuerpo: dict, *, emitir=None) -> tuple[int, dict]:
        """Una generación a la vez. `emitir` activa SSE; sin él, JSON como siempre."""
        try:
            p = validar(cuerpo, contexto=motor.contexto)
        except ValueError as e:
            datos = {"error": {"codigo": "entrada", "mensaje": str(e)}}
            if p_stream(cuerpo) and emitir:
                emitir("error", datos["error"])
            return 400, datos
        streaming = bool(p["stream"] and emitir)
        if any(
            excluido(m["texto"], excl) for m in p["mensajes"] if m["rol"] == "usuario"
        ):
            datos = {"error": {"codigo": "contenido",
                               "mensaje": "la petición combina menores con contenido sexual"}}
            if streaming:
                emitir("error", datos["error"])
            return 400, datos
        creados = []
        try:
            try:
                if p["mensajes"][-1]["imagenes"] and motor.sin_vision:
                    raise ValueError(motor.sin_vision)
                imagenes = [
                    imagen_local(v, conf["raices"], conf["temporal"], creados)
                    for v in p["mensajes"][-1]["imagenes"]
                ]
            except ValueError as e:
                datos = {"error": {"codigo": "imagen", "mensaje": str(e)}}
                if streaming:
                    emitir("error", datos["error"])
                return 400, datos
            if not cerrojo.acquire(blocking=False):
                datos = {"error": {"codigo": "ocupado", "mensaje": "hay otra respuesta en curso"}}
                if streaming:
                    emitir("error", datos["error"])
                return 409, datos
            try:
                estado["en_curso"] += 1
                mensajes = []
                if p["sistema"]:
                    mensajes.append({"role": "system", "content": p["sistema"]})
                mensajes.extend(
                    {"role": "user" if m["rol"] == "usuario" else "assistant",
                     "content": m["texto"]}
                    for m in p["mensajes"]
                )
                extra = {}
                if mapa.get("clave") and p["razonamiento"] in (mapa.get("mapa") or {}):
                    extra[mapa["clave"]] = mapa["mapa"][p["razonamiento"]]
                t0 = time.time()
                if streaming:
                    if not emitir("inicio", {"estado": "generando", "modelo": conf.get("nombre")}):
                        return 200, {"detenido": True}
                    bruto = ""
                    ultimo = None
                    enviado_respuesta = enviado_pensamiento = 0
                    for parte in motor.partes(p, mensajes, imagenes, extra):
                        ultimo = parte
                        bruto += getattr(parte, "text", "") or ""
                        respuesta, pensado, _ = canales_stream(bruto)
                        # El filtro se aplica al texto acumulado ANTES de emitir
                        # el trozo: así ningún fragmento de contenido prohibido
                        # sale por el stream.
                        if excluido(f"{respuesta} {pensado}", excl):
                            datos = {"respuesta": None, "razonamiento": None,
                                     "truncado": False, "guarda_contenido": False,
                                     "error": {"codigo": "contenido",
                                               "mensaje": "la respuesta combinaba menores con contenido sexual; no se entrega"}}
                            emitir("error", datos["error"])
                            return 200, datos
                        for canal, texto_visible, ya in (
                            ("respuesta", respuesta, enviado_respuesta),
                            ("razonamiento", pensado, enviado_pensamiento),
                        ):
                            if len(texto_visible) <= ya:
                                continue
                            delta = texto_visible[ya:]
                            if canal == "respuesta":
                                enviado_respuesta = len(texto_visible)
                            else:
                                enviado_pensamiento = len(texto_visible)
                            if not emitir("token", {"canal": canal, "delta": delta}):
                                return 200, {"detenido": True}
                    respuesta, pensado, truncado = separar(bruto)
                    out = ultimo
                else:
                    out = motor.entera(p, mensajes, imagenes, extra)
                    respuesta, pensado, truncado = separar(getattr(out, "text", out))
                truncado = truncado or getattr(out, "truncado", False)
                metricas = metricas_de(
                    out,
                    generacion_s=round(time.time() - t0, 2),
                    memoria_modelo_gib=motor.memoria_gib,
                    pico_gib=motor.pico_gib(),
                )
                # Solo cifras al registro: nunca el texto ni las imágenes.
                print(
                    f"chat: {len(imagenes)} imágenes, {metricas['tokens']} tokens, {metricas['generacion_s']} s" + (" (stream)" if streaming else ""),
                    file=sys.stderr, flush=True,
                )
                if excluido(f"{respuesta} {pensado or ''}", excl):
                    datos = {"respuesta": None, "razonamiento": None, "truncado": False,
                             "metricas": metricas, "guarda_contenido": False,
                             "error": {"codigo": "contenido",
                                       "mensaje": "la respuesta combinaba menores con contenido sexual; no se entrega"}}
                    if streaming:
                        emitir("error", datos["error"])
                    return 200, datos
                datos = {"respuesta": respuesta, "razonamiento": pensado,
                         "truncado": truncado, "metricas": metricas,
                         "guarda_contenido": False, "error": None}
                if streaming and not emitir("final", datos):
                    return 200, {"detenido": True}
                return 200, datos
            finally:
                estado["en_curso"] -= 1
                estado["ultima"] = time.monotonic()
                cerrojo.release()
        finally:
            for ruta in creados:
                try:
                    os.unlink(ruta)
                except OSError:
                    pass

    class Manejador(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        timeout = 30  # una conexión que no envía nada no retiene su hilo para siempre

        def log_message(self, *a):  # sin registro de peticiones (ni rutas ni cabeceras)
            return

        def _responder(self, codigo: int, datos: dict):
            cuerpo = json.dumps(datos, ensure_ascii=False).encode()
            self.send_response(codigo)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(cuerpo)))
            self.end_headers()
            self.wfile.write(cuerpo)

        def _autorizado(self) -> bool:
            cab = {k.lower(): v for k, v in self.headers.items()}
            if not permitido(cab, conf["token"]):
                self._responder(
                    403, {"error": {"codigo": "prohibido", "mensaje": "prohibido"}}
                )
                return False
            estado["ultima"] = time.monotonic()
            return True

        def do_GET(self):
            if not self._autorizado():
                return
            if self.path.split("?")[0] != "/v1/salud":
                return self._responder(
                    404, {"error": {"codigo": "ruta", "mensaje": "no existe"}}
                )
            self._responder(
                200,
                {
                    "listo": True,
                    "modelo": conf.get("nombre"),
                    "ocupado": cerrojo.locked(),
                    "guarda_contenido": False,
                    "max_tokens": tope_salida(motor.contexto),
                },
            )

        def do_POST(self):
            if not self._autorizado():
                return
            if self.path.split("?")[0] != "/v1/chat":
                return self._responder(
                    404, {"error": {"codigo": "ruta", "mensaje": "no existe"}}
                )
            try:
                largo = int(self.headers.get("Content-Length") or 0)
            except ValueError:
                largo = -1
            if not 0 < largo <= MAX_CUERPO:
                return self._responder(
                    413, {"error": {"codigo": "entrada", "mensaje": "cuerpo de hasta 16,8 MB"}}
                )
            try:
                cuerpo = json.loads(self.rfile.read(largo))
            except ValueError:
                return self._responder(
                    400, {"error": {"codigo": "entrada", "mensaje": "JSON no válido"}}
                )
            streaming = isinstance(cuerpo, dict) and cuerpo.get("stream") is True
            emitir = None
            if streaming:
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream; charset=utf-8")
                self.send_header("Cache-Control", "no-cache")
                self.send_header("X-Accel-Buffering", "no")
                self.send_header("Connection", "close")
                self.end_headers()

                def emitir(nombre: str, datos: dict) -> bool:
                    try:
                        self.wfile.write(evento_sse(nombre, datos).encode("utf-8"))
                        self.wfile.flush()
                        return True
                    except (BrokenPipeError, ConnectionResetError, OSError):
                        return False

            try:
                codigo, datos = chat(cuerpo, emitir=emitir)
            except Exception as e:  # noqa: BLE001 — el mensaje nunca lleva el contenido
                print(f"chat: error {type(e).__name__}", file=sys.stderr, flush=True)
                datos = {"error": {"codigo": "modelo",
                                   "mensaje": f"el modelo falló ({type(e).__name__})"}}
                codigo = 500
                if streaming and emitir:
                    emitir("error", datos["error"])
            if streaming:
                # `inicio`, `token`, `final` o `error` ya se emitieron desde
                # chat() (o desde la excepción de arriba). Solo se cierra aquí.
                return
            self._responder(codigo, datos)

    def vigilar():
        reposo = float(conf.get("reposo_s") or 300)
        while True:
            time.sleep(5)
            if not motor.vivo():
                print("el servidor del modelo se paró: me apago", file=sys.stderr, flush=True)
                os._exit(1)
            if not estado["en_curso"] and time.monotonic() - estado["ultima"] >= reposo:
                print(
                    f"sin uso en {int(reposo)} s: me apago y libero la memoria",
                    file=sys.stderr,
                    flush=True,
                )
                motor.cerrar()
                os._exit(0)

    threading.Thread(target=vigilar, daemon=True).start()
    servidor = ThreadingHTTPServer(("127.0.0.1", int(conf["puerto"])), Manejador)
    print(f"listo en 127.0.0.1:{conf['puerto']}", file=sys.stderr, flush=True)
    servidor.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
