"""Presupuesto de la caché KV, peticiones en curso, registro de uso y volcado de cuerpos."""

from __future__ import annotations

import base64
import binascii
import errno
import hashlib
import json
import os
import re
import subprocess
import tempfile
import threading
import time

from gestor_modelos import procesos, util

from . import contexto as _contexto
from .contexto import H, INSTANCIA, OCIOSO_PARA_CAMBIAR_S, log

from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from .gestor import Gestor

gestor = None

# Presupuesto de la caché KV compartida (ver PresupuestoKV). Estimación deliberadamente
# por lo alto: 3 caracteres por token (el texto real ronda 3,5-4) y 4096 tokens por
# imagen (el Bonsai pide un mínimo de 1024 y una captura grande llega a varios miles).
# El margen por petición es lo que puede crecer mientras genera: el tope de razonamiento
# del gestor (16.384) cubre el pensamiento, y la salida corriente cabe en lo que sobra
# de la estimación. Si una petición tiene que esperar, el cliente recibe un latido SSE.
CARACTERES_POR_TOKEN = 3
TOKENS_POR_IMAGEN = 4096
MARGEN_GENERACION_KV = 16384


IMAGEN_BASE64 = re.compile(rb"data:image/[\w.+-]+;base64,[A-Za-z0-9+/=]+")


# Qué sesión usa cada modelo. El reposo (modelos-control reposo) no descarga un modelo mientras
# siga vivo un proceso que lo pidió: una sesión de OMP que espera 40 min a que termine una
# copia no hace peticiones, pero sigue abierta y debe encontrar el modelo listo (incidente). El
# cliente se identifica por su puerto de origen, que dice el núcleo sin lanzar nada: con el Mac
# cargado, `lsof` tardaba más que su plazo. Por el túnel del segundo equipo (instancia studio)
# el cliente es el túnel: solo queda la fecha de la petición.
USO_DIR = f"{H}/.config/modelos-locales/uso"
_pid_por_puerto: dict[int, int | None] = {}


def marcar_uso(ident: str) -> bool:
    """Deja en `ident` la hora de esta petición, que decide a quién se apaga para hacer sitio (`retencion`). Se marca al
    empezar y al acabar: una respuesta larga que acaba ahora es un uso de ahora. Falso si no se pudo."""
    try:
        if ".." in ident.split("/"):
            raise ValueError("su identificador se sale de la carpeta")
        os.makedirs(USO_DIR, exist_ok=True)
        for marca in ("ultimo", "remoto") if INSTANCIA == "studio" else ("ultimo",):
            Path(f"{USO_DIR}/{ident}.{marca}").touch()
        return True
    except Exception as e:
        log(f"{ident}: no pude registrar qué sesión lo usa ({e})")
        return False


def registrar_uso(ident: str, direccion) -> None:
    """Marca el uso de `ident` y apunta qué proceso lo pidió, para no descargarlo mientras siga abierto."""
    if not marcar_uso(ident) or INSTANCIA == "studio":
        return
    try:
        puerto = int(direccion[1])
        if puerto not in _pid_por_puerto:
            if len(_pid_por_puerto) > 512:
                _pid_por_puerto.clear()
            _pid_por_puerto[puerto] = procesos.cliente_de(puerto, _contexto.PUERTO)
        pid = _pid_por_puerto[puerto]
        if not pid:
            return
        ruta = f"{USO_DIR}/{ident}.json"
        with util.cerrojo(ruta) as cerrojo:
            with os.fdopen(cerrojo.descriptor, "r+", encoding="utf-8", closefd=False) as f:
                f.seek(0)
                try:
                    datos = json.loads(f.read() or "{}")
                except ValueError:
                    datos = {}
                datos[str(pid)] = {"instancia": INSTANCIA, "ts": int(time.time()), "inicio": procesos.inicio(pid)}
                f.seek(0)
                f.truncate()
                f.write(json.dumps(datos))
    except Exception as e:
        log(f"{ident}: no pude registrar qué sesión lo usa ({e})")


# Marcas con las que los motores colocan imágenes en el prompt: Inkling 2 Mini (oMLX) y llama.cpp
# (mtmd, p. ej. Hy4-Flash). Si una aparece dentro de un TEXTO —código o un log que la cita, como
# strata-src/terminal/serve/inkling_kind.py—, el procesador la cuenta como otra imagen y rechaza
# la petición («more image placeholders than images given»). Se neutraliza solo en el texto con
# un espacio de anchura cero tras «<»: el modelo lee lo mismo y las imágenes reales no se tocan.
MARCAS_IMAGEN = ("<|unused_200054|>", "<__media__>", "<|image_pad|>", "<|video_pad|>",
                 "<|vision_start|>", "<|vision_end|>", "<start_of_image>", "<image>")


def _neutralizar_marcas(texto: str) -> str:
    for marca in MARCAS_IMAGEN:
        if marca in texto:
            texto = texto.replace(marca, "<\u200b" + marca[1:])
    return texto



IMAGEN_EN_JSON = re.compile(rb'"data:image/[\w.+-]+;base64,([A-Za-z0-9+/=]+)"')
TOPE_IMAGENES_LISTAS = 64 << 20
_imagenes_listas: dict[bytes, bytes] = {}
_cerrojo_imagenes = threading.Lock()
# Lo que hay que pedirle a sips para dejar derecha una imagen con cada orientación EXIF.
# sips voltea antes de girar, se pida en el orden que se pida.
GIROS_EXIF = {
    2: ("-f", "horizontal"), 3: ("-r", "180"), 4: ("-f", "vertical"),
    5: ("-r", "270", "-f", "horizontal"), 6: ("-r", "90"),
    7: ("-r", "90", "-f", "horizontal"), 8: ("-r", "270"),
}


def orientacion_exif(jpeg: bytes) -> tuple[int, int, str]:
    """Orientación de un JPEG: (valor, posición del valor en los bytes, orden de bytes). 1 si no la declara."""
    nada = (1, 0, "big")
    i = 2
    while i + 4 <= len(jpeg) and jpeg[i] == 0xFF and jpeg[i + 1] != 0xDA:
        largo = int.from_bytes(jpeg[i + 2:i + 4], "big")
        if jpeg[i + 1] == 0xE1 and jpeg[i + 4:i + 10] == b"Exif\0\0":
            t = i + 10
            orden = "little" if jpeg[t:t + 2] == b"II" else "big"
            d = t + int.from_bytes(jpeg[t + 4:t + 8], orden)
            for n in range(int.from_bytes(jpeg[d:d + 2], orden)):
                e = d + 2 + 12 * n
                if int.from_bytes(jpeg[e:e + 2], orden) == 0x0112:
                    valor = int.from_bytes(jpeg[e + 8:e + 10], orden)
                    return (valor, e + 8, orden) if 1 <= valor <= 8 else nada
            return nada
        i += 2 + max(largo, 2)
    return nada


def _imagen_compatible(datos: bytes) -> bool:
    """JPEG, PNG, GIF, WebP y BMP los leen los motores; lo demás (HEIC, AVIF, TIFF…) no."""
    return (datos.startswith((b"\xff\xd8\xff", b"\x89PNG", b"GIF8", b"BM"))
            or (datos[:4] == b"RIFF" and datos[8:12] == b"WEBP"))


def _sips(datos: bytes, *opciones: str) -> bytes:
    with tempfile.TemporaryDirectory(prefix="brida-imagen-") as carpeta:
        entrada, salida = os.path.join(carpeta, "entrada"), os.path.join(carpeta, "salida.jpg")
        with open(entrada, "wb") as f:
            f.write(datos)
        subprocess.run(["/usr/bin/sips", "-s", "format", "jpeg", "-s", "formatOptions", "100", *opciones,
                        entrada, "--out", salida], check=True, capture_output=True, timeout=30)
        with open(salida, "rb") as f:
            return f.read()


def _enderezar(datos: bytes) -> bytes:
    if not _imagen_compatible(datos):
        datos = _sips(datos)
    if not datos.startswith(b"\xff\xd8"):
        return datos
    valor, _, _ = orientacion_exif(datos)
    if valor == 1:
        return datos
    datos = _sips(datos, *GIROS_EXIF[valor])
    # Ya está derecha: si conserva la marca, el motor que sí la respeta la giraría otra vez.
    valor, donde, orden = orientacion_exif(datos)
    if valor != 1:
        datos = datos[:donde] + (1).to_bytes(2, orden) + datos[donde + 2:]
    return datos


def preparar_imagenes(crudo: bytes) -> bytes:
    """Convierte las fotos que los motores no leen (HEIC del iPhone…) y endereza las de móvil giradas.

    Una imagen normal pasa sin tocar un byte. El resultado se recuerda: los harnesses
    reenvían las mismas imágenes en cada turno. Si algo falla, pasa la original.
    """
    if b'"data:image/' not in crudo:
        return crudo

    def cambiar(m: re.Match[bytes]) -> bytes:
        b64 = m.group(1)
        try:
            datos = base64.b64decode(b64)
            if datos.startswith(b"\xff\xd8"):
                if orientacion_exif(datos)[0] == 1:
                    return m.group(0)
            elif _imagen_compatible(datos) or b"svg" in m.group(0)[:24]:
                return m.group(0)
            clave = hashlib.sha256(b64).digest()
            with _cerrojo_imagenes:
                lista = _imagenes_listas.get(clave)
            if lista is None:
                lista = b'"data:image/jpeg;base64,' + base64.b64encode(_enderezar(datos)) + b'"'
                with _cerrojo_imagenes:
                    _imagenes_listas[clave] = lista
                    while sum(map(len, _imagenes_listas.values())) > TOPE_IMAGENES_LISTAS and len(_imagenes_listas) > 1:
                        del _imagenes_listas[next(iter(_imagenes_listas))]
            return lista
        except (OSError, ValueError, subprocess.SubprocessError, binascii.Error) as e:
            log(f"una imagen no se pudo preparar y pasa tal cual: {type(e).__name__}")
            return m.group(0)

    return IMAGEN_EN_JSON.sub(cambiar, crudo)


_ajenos_avisados: set[str] = set()


def anotar_ajenos(ident: str, campos: list[str]) -> None:
    """Deja en el registro, una vez por campo, lo que un programa manda y no se pasa al motor."""
    nuevos = [repr(c[:60]) for c in campos[:20] if repr(c[:60]) not in _ajenos_avisados]
    if nuevos and len(_ajenos_avisados) < 200:
        _ajenos_avisados.update(nuevos)
        log(f"{ident}: campos de la petición que no se pasan al motor: {', '.join(nuevos)}")


def neutralizar_marcas_imagen(crudo: bytes) -> bytes:
    """Devuelve la petición con las marcas de imagen escapadas en los textos (o la misma si no hay)."""
    if not any(m.encode() in crudo for m in MARCAS_IMAGEN):
        return crudo
    try:
        peticion = json.loads(crudo)
    except Exception:
        return crudo
    for mensaje in peticion.get("messages") or []:
        if not isinstance(mensaje, dict):
            continue
        contenido = mensaje.get("content")
        if isinstance(contenido, str):
            mensaje["content"] = _neutralizar_marcas(contenido)
        elif isinstance(contenido, list):
            for parte in contenido:
                if isinstance(parte, dict) and isinstance(parte.get("text"), str):
                    parte["text"] = _neutralizar_marcas(parte["text"])
    return json.dumps(peticion, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def traducir_razonamiento(ident: str, peticion: dict, crudo: bytes) -> bytes:
    """El esfuerzo de razonamiento estándar de OpenAI → la variable de la plantilla.

    Los harnesses mandan `reasoning_effort` (o `reasoning: {effort}`) y llama.cpp/MLX
    no lo aplican: modelos como Inkling 2 Mini, Hy4-Flash o SenseNova lo leen de
    `chat_template_kwargs`. El catálogo dice cómo con `razonamiento_plantilla`:
    {"clave": "reasoning_effort", "mapa": {"off": "none", ...}}. Si la petición ya trae
    esa clave en `chat_template_kwargs`, manda la petición.
    """
    gestor.refrescar_catalogo()   # un cambio recién hecho en el menú vale ya para esta petición
    spec = gestor.catalogo.get(ident) or {}
    conf = spec.get("razonamiento_plantilla")
    if not conf:
        return crudo
    esfuerzo = peticion.pop("reasoning_effort", None)
    razon = peticion.get("reasoning")
    if esfuerzo is None and isinstance(razon, dict):
        esfuerzo = razon.get("effort")
    # Nivel elegido en el menú de la barra: se aplica si el programa no pide ninguno, o
    # siempre si está marcado «imponer a todos los programas».
    defecto, forzar = spec.get("razonamiento_defecto"), bool(spec.get("razonamiento_forzar"))
    if defecto and (forzar or esfuerzo is None):
        esfuerzo = defecto
    if esfuerzo is None:
        return crudo
    kw = peticion.get("chat_template_kwargs")
    if not isinstance(kw, dict):
        kw = {}
    if conf["clave"] not in kw or (forzar and defecto):
        mapa = conf.get("mapa") or {}
        valor = mapa.get(str(esfuerzo), esfuerzo)
        if isinstance(valor, dict):
            # Varias variables de la plantilla a la vez (Ternary Bonsai: «off» es enable_thinking=false y el resto,
            # reasoning_effort). Un texto sigue siendo el valor de `clave`, como siempre.
            kw.update({str(k): v for k, v in valor.items()})
        else:
            kw[conf["clave"]] = valor
    peticion["chat_template_kwargs"] = kw
    return json.dumps(peticion, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


# ─── El gestor ───────────────────────────────────────────────────────────────

def tokens_estimados(crudo: bytes) -> int:
    """Tokens que ocupará en la caché KV el prompt de una petición de chat, por lo alto.

    Las imágenes van en base64 y su tamaño en bytes no dice nada de sus tokens: se
    descuentan del texto y se cuentan aparte.
    """
    imagenes = bytes_imagen = 0
    for m in IMAGEN_BASE64.finditer(crudo):
        imagenes += 1
        bytes_imagen += len(m.group(0))
    return (len(crudo) - bytes_imagen) // CARACTERES_POR_TOKEN + imagenes * TOKENS_POR_IMAGEN


class PresupuestoKV:
    """Que las peticiones simultáneas quepan juntas en la caché KV del modelo.

    Los GGUF se sirven con varias ranuras y la KV UNIFICADA (mcode-catalogo): una sola
    reserva de `contexto` tokens para todas. Si las peticiones en curso suman más,
    llama-server no degrada: tras vaciar las ranuras ociosas y partir el lote, devuelve
    «Context size has been exceeded.» a TODAS las que estén procesando y borra sus
    contextos (server-context.cpp; está igual en el build 11173 y en el fork PrismML
    10735). Pasa en cuanto un harness manda dos contextos grandes a la vez: la
    compactación especulativa de omp duplica el contexto principal (~86k + ~86k), y los
    subagentes en segundo plano de omp, gentle-shell o mcode suman los suyos.

    La cura va aquí porque el gestor es el único que sabe que la caché es una y
    compartida: cada harness cree tener la ventana entera para cada conversación. Una
    petición entra si cabe junto a las que ya están en curso (su estimación más el
    margen de generación de cada una); si no, espera su turno en orden de llegada. Sola
    entra siempre: su tamaño es cosa de la compactación del harness. Lo pequeño (el
    título de la sesión, un resumen) sigue corriendo junto al turno principal, que es
    para lo que hay varias ranuras. Dos modelos distintos solo conviven si ambos tienen
    servidor dedicado y la guardia de memoria permite cargarlos juntos.
    """

    def __init__(self, convive=None, es_dedicado=None) -> None:
        self.cond = threading.Condition()
        self.es_dedicado = es_dedicado or (lambda _modelo: False)
        self.convive = convive or (lambda uno, otro: False)
        self.grupos: dict[str | None, dict[str, int]] = {}
        self.exclusiva = False
        self.cola: list[Turno] = []

    def cabe(self, turno: Turno) -> bool:
        """Con `cond` tomado, comprueba el turno frente a todos los modelos activos."""
        if not self.grupos:
            return True
        if self.exclusiva or turno.exclusiva or self.estorba(turno) is not None:
            return False
        suyo = self.grupos.get(turno.modelo)
        return suyo is None or suyo["en_uso"] + turno.coste <= turno.capacidad

    def estorba(self, turno: Turno) -> str | None:
        """Con `cond` tomado, otro modelo que está respondiendo y no puede estar en memoria a la vez que el del turno. Con el
        suyo ya en marcha, uno dedicado que aún se está encendiendo no le quita nada."""
        solo = self.exclusiva or turno.exclusiva
        return next((m for m, grupo in self.grupos.items()
                     if m and m != turno.modelo and (solo or not self.convive(turno.modelo, m))
                     and not (turno.ya and grupo["cargando"] == grupo["activas"] and self.es_dedicado(m))), None)

    def estado(self) -> dict:
        with self.cond:
            return {"en_uso": sum(g["en_uso"] for g in self.grupos.values()),
                    "activas": sum(g["activas"] for g in self.grupos.values()),
                    "en_cola": len(self.cola)}


class Turno:
    """El sitio de una petición en la caché KV: se espera, se ocupa y se suelta."""

    def __init__(self, kv: PresupuestoKV, capacidad: int, estimados: int,
                 modelo: str | None = None, exclusiva: bool = False, en_marcha=None) -> None:
        self.kv = kv
        self.capacidad = capacidad
        self.estimados = estimados
        self.modelo = modelo
        self.exclusiva = exclusiva
        self.coste = estimados + MARGEN_GENERACION_KV
        self.admitido = False
        self.en_marcha = en_marcha   # dice si su modelo ya está encendido: se pregunta si algo le estorba
        self.ya: bool | None = None if en_marcha else False
        self.cargando = False
        self.esperado = 0.0
        self.ocupado: str | None = None   # el modelo que no dejó sitio a tiempo
        self.llegada = time.time()   # desde cuándo espera a su modelo: al salir de la cola, desde entonces
        self.queda: float = OCIOSO_PARA_CAMBIAR_S   # lo que aún puede esperar a otros modelos, aquí y en lo que venga después
        self.responde_en: Gestor | None = None
        self.acabado = False   # si el cliente se va mientras se enciende, el hilo que lo enciende termina después
        self._cerrojo = threading.Lock()

    def gastar(self, inicio: float) -> None:
        """Descuenta del plazo lo esperado desde `inicio` (`time.monotonic`)."""
        self.queda = max(0.0, self.queda - (time.monotonic() - inicio))

    def responde(self, gestor: Gestor) -> None:
        """Su modelo ya atiende: hasta que acabe cuenta como una respuesta suya y nadie lo apaga."""
        with self._cerrojo:
            if self.responde_en is None and not self.acabado:
                self.responde_en = gestor
                gestor.contar_respuesta(self.modelo, 1)

    def espera_a_que_cargue(self, cargando: bool) -> None:
        """Su modelo se está encendiendo, o ya atiende. Mientras se enciende no le quita nada a otro ya en marcha."""
        with self.kv.cond:
            if self.admitido and self.cargando != cargando:
                self.cargando = cargando
                self.kv.grupos[self.modelo]["cargando"] += 1 if cargando else -1
                self.kv.cond.notify_all()

    def deja_de_responder(self, *, acabado: bool = False) -> None:
        with self._cerrojo:
            self.acabado = self.acabado or acabado
            if self.responde_en is not None:
                self.responde_en.contar_respuesta(self.modelo, -1)
                self.responde_en = None

    def esperar(self, abandonado: threading.Event) -> bool:
        """Bloquea hasta que quepa (True) o hasta que el cliente se vaya (False). Detrás de otra petición a su modelo
        espera lo que haga falta; detrás de otro modelo que no convive, lo que `queda`, y `ocupado` dice cuál. Si el suyo ya
        está en marcha, no espera ni a uno que aún se enciende ni a quien hace cola por otro."""
        kv = self.kv
        inicio = time.time()
        with kv.cond:
            kv.cola.append(self)
            try:
                while not abandonado.is_set():
                    le_toca = next(t for t in kv.cola if not self.ya or t.modelo == self.modelo) is self
                    if le_toca and kv.cabe(self):
                        kv.cola.remove(self)
                        if not kv.grupos:
                            kv.exclusiva = self.exclusiva
                        grupo = kv.grupos.setdefault(self.modelo, {"activas": 0, "en_uso": 0, "cargando": 0})
                        grupo["activas"] += 1
                        grupo["en_uso"] += self.coste
                        self.admitido = True
                        self.llegada = time.time()   # un rechazo a otro mientras hacía cola no habla de ahora
                        self.esperado = self.llegada - inicio
                        kv.cond.notify_all()   # la siguiente de la cola vuelve a mirar
                        return True
                    otro, desde = kv.estorba(self), time.monotonic()
                    if self.ya is None and (otro or not le_toca):
                        kv.cond.release()   # mirarlo puede tardar: los demás no esperan
                        try:
                            self.ya = bool(self.en_marcha())
                        finally:
                            kv.cond.acquire()
                        self.gastar(desde)
                        continue
                    if otro and self.queda <= 0:
                        self.ocupado = otro
                        return False
                    kv.cond.wait(timeout=min(1, self.queda) if otro else 1)
                    if otro:
                        self.gastar(desde)
                return False
            finally:
                if not self.admitido and self in kv.cola:
                    kv.cola.remove(self)
                    kv.cond.notify_all()

    def soltar(self) -> None:
        self.deja_de_responder(acabado=True)
        if not self.admitido:
            return
        with self.kv.cond:
            grupo = self.kv.grupos[self.modelo]
            grupo["activas"] -= 1
            grupo["en_uso"] -= self.coste
            grupo["cargando"] -= self.cargando
            self.cargando = False
            if grupo["activas"] == 0:
                del self.kv.grupos[self.modelo]
            if not self.kv.grupos:
                self.kv.exclusiva = False
            self.admitido = False
            self.kv.cond.notify_all()


# ─── Registro por petición: prefill y uso real por motor ─────── Solo cuentas, tiempos y la configuración con la que se cargó el modelo (nunca texto ni
# cabeceras), 0600 y con tope de tamaño. Lo resumen gestor_modelos.medidas.uso_real() y gestor_modelos.registro_uso.agregados(). El TTFT es el del proxy: desde
# que se envía la petición al backend (ya cargado y con el turno concedido) hasta el primer trozo con texto o razonamiento.
from gestor_modelos import registro_uso, rutas as _rutas_estado  # noqa: E402
PETICIONES_REG = _rutas_estado.estado("peticiones.jsonl")   # el estado que resuelve rutas, no una ruta literal
_cerrojo_peticiones = threading.Lock()
_RE_METRICA = {k: re.compile(rb'"%s"\s*:\s*([0-9][0-9.]*)' % k.encode())
               for k in ("prompt_tokens", "completion_tokens", "cached_tokens", "prompt_n", "cache_n",
                         "prompt_ms", "prompt_per_second", "predicted_n", "predicted_ms")}
_RE_TEXTO = re.compile(rb'"(?:content|reasoning_content|reasoning)"\s*:\s*"[^"]')


def metricas_respuesta(cola: bytes) -> dict:
    """Últimos valores de `usage` (OpenAI) y `timings` (llama-server) del final de la respuesta. Los
    textos van escapados en JSON (`\\"`), así que una cifra dentro de una respuesta no casa."""
    res = {}
    for k, rx in _RE_METRICA.items():
        m = rx.findall(cola)
        if m:
            try:
                res[k] = float(m[-1])
            except ValueError:
                pass
    return res


def tokens_de_entrada(m: dict) -> int:
    """Los de toda la conversación, también los que el motor ya tenía guardados. Sin `usage`, salen de sus tiempos, y ahí cada
    motor cuenta a su manera: `prompt_n` son en unos los que ha leído ahora y en otros el total, con los guardados dentro. Lo
    distingue su propia velocidad, que siempre es la de los que ha leído."""
    if m.get("prompt_tokens"):
        return int(m["prompt_tokens"])
    dichos, guardados = m.get("prompt_n", 0), m.get("cache_n", 0)
    leidos = m.get("prompt_per_second", 0) * m.get("prompt_ms", 0) / 1000
    es_el_total = guardados and leidos and abs(leidos - (dichos - guardados)) < abs(leidos - dichos)
    return int(dichos if es_el_total else dichos + guardados)


def anotar_peticion(datos: dict) -> None:
    try:
        with _cerrojo_peticiones:
            os.makedirs(os.path.dirname(PETICIONES_REG), exist_ok=True)
            if os.path.exists(PETICIONES_REG) and os.path.getsize(PETICIONES_REG) > 32 * 1024**2:
                with open(PETICIONES_REG, "rb") as f:
                    f.seek(-16 * 1024**2, os.SEEK_END)
                    cola = f.read()
                tmp = PETICIONES_REG + ".tmp"
                with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
                    f.write(cola[cola.find(b"\n") + 1:])
                os.replace(tmp, PETICIONES_REG)
            fd = os.open(PETICIONES_REG, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            with os.fdopen(fd, "a", encoding="utf-8") as f:
                f.write(json.dumps(datos, ensure_ascii=False) + "\n")
    except Exception:
        pass   # el registro nunca puede afectar a una respuesta


# Peticiones en curso de esta instancia: id, modelo, motor, fase y tiempos; nunca texto. La app las lee con GET
# /actividad y puede cortar una con POST /abortar {"id": …}: el bombeo lo ve y cierra la conexión con el backend.
ACTIVAS: dict = {}
# Las que todavía no han llegado al motor: esperan su turno o a que su modelo se encienda.
ESPERAS: dict = {}
_cerrojo_activas = threading.Lock()


def sesion_de(peticion: dict) -> str | None:
    """La sesión de Trabajar que la manda: OMP la dice en `user`, el campo de OpenAI para quien pide (`herramientas_omp.js`)."""
    quien = peticion.get("user")
    m = re.fullmatch(r"brida-([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})", quien) if isinstance(quien, str) else None
    return m[1] if m else None


def actividad() -> dict:
    ahora = time.time()
    with _cerrojo_activas:
        return {"instancia": INSTANCIA, "peticiones": [
            {k: v for k, v in a.items() if k not in ("abortar", "simultaneas")} | {"transcurrido_s": round(ahora - a["inicio"], 1)}
            for a in ACTIVAS.values()], "esperas": [
            {"modelo": e["modelo"], "instancia": INSTANCIA, "sesion": e["sesion"], "inicio": e["inicio"],
             "fase": "encendiendo" if e["turno"].admitido else "turno", "transcurrido_s": round(ahora - e["inicio"], 1)}
            for e in ESPERAS.values()]}


def registrar_peticion(ident: str, streaming: bool, t0: float, primer: float | None, cola: bytes,
                       pid: str | None = None) -> None:
    try:
        m = metricas_respuesta(cola)
        total = time.monotonic() - t0
        ttft = (primer - t0) if (streaming and primer) else None
        datos = {"ts": round(time.time(), 1), "fecha": time.strftime("%F %T"), "instancia": INSTANCIA, "id": pid,
                 "modelo": ident, "motor": (gestor.catalogo.get(ident) or {}).get("motor"), "stream": streaming,
                 "prompt_tokens": tokens_de_entrada(m) or None,
                 "completion_tokens": int(m.get("completion_tokens") or m.get("predicted_n") or 0) or None,
                 "total_s": round(total, 3), "ttft_s": ttft and round(ttft, 3)}
        cached = m.get("cached_tokens", m.get("cache_n"))
        if cached is not None:
            datos["cached_tokens"] = int(cached)
        if m.get("prompt_ms"):
            datos["prefill_s"], datos["fuente_prefill"] = round(m["prompt_ms"] / 1000, 3), "motor"
        elif ttft:
            datos["prefill_s"], datos["fuente_prefill"] = round(ttft, 3), "proxy"
        if m.get("predicted_ms") and m.get("predicted_n"):
            datos["decode_tok_s"] = round(m["predicted_n"] / (m["predicted_ms"] / 1000), 2)
        elif ttft and datos["completion_tokens"] and total > ttft:
            datos["decode_tok_s"] = round(datos["completion_tokens"] / (total - ttft), 2)
        datos["simultaneas"] = (ACTIVAS.get(pid) or {}).get("simultaneas", 1)
        anotar_peticion(datos | registro_uso.de_peticion(ident))
    except Exception:
        pass


# ─── Volcado de peticiones (depuración, apagado por defecto) ─────────────────

VOLCADO_INTERRUPTOR = f"{H}/.minimax/.volcar-peticiones"
VOLCADO_DIR = f"{H}/.minimax/volcado"


def volcar_peticion(ident: str, crudo: bytes) -> None:
    """Guarda el cuerpo tal cual llega del harness, para reproducirlo a mano.

    Solo si existe ~/.minimax/.volcar-peticiones (touch para encender, rm para
    apagar). Los prompts pueden llevar datos del usuario: ficheros en 600, carpeta
    en 700 y como mucho los 20 últimos. El archivo no sale de la carpeta: el id va
    saneado (un id del catálogo puede llevar `/` o `..`), la carpeta no puede ser un
    enlace y el archivo se abre sin seguir enlaces.
    """
    if not os.path.exists(VOLCADO_INTERRUPTOR):
        return
    try:
        os.makedirs(VOLCADO_DIR, mode=0o700, exist_ok=True)
        if os.path.islink(VOLCADO_DIR):
            raise OSError(errno.ELOOP, "la carpeta del volcado es un enlace", VOLCADO_DIR)
        seguro = re.sub(r"[^A-Za-z0-9_-]", "_", ident)
        ruta = f"{VOLCADO_DIR}/{time.strftime('%Y%m%d-%H%M%S')}-{int(time.time() * 1000) % 1000:03d}-{seguro}.json"
        if os.path.dirname(os.path.normpath(ruta)) != os.path.normpath(VOLCADO_DIR):
            raise OSError(errno.EXDEV, "el volcado saldría de su carpeta", ruta)
        fd = os.open(ruta, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as fh:
            fh.write(crudo)
        viejos = sorted(os.listdir(VOLCADO_DIR))[:-20]
        for f in viejos:
            os.unlink(os.path.join(VOLCADO_DIR, f))
    except Exception as e:
        log(f"no pude volcar la petición: {e}")
