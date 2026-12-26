"""«Describir imagen» sin red con mlx-vlm (Qwen3.5-2B-MLX-4bit).

Contrato (`describir-imagen <ruta> --json`): describe una imagen que Brida ya guardó
(galería o entradas del Estudio) con el VLM gestionado, en modo offline y sin descargar
nada: `motor instalar` instala el motor desde el registro y Brida descarga y verifica los
pesos en la raíz de modelos de Brida (lista `pesos` de mlx-vlm, papel «descripcion»),
resuelta con `rutas.py`; nunca una ruta fija ni una descarga dentro de esta orden.

La imagen se valida en dos capas: comprobaciones baratas con la biblioteca estándar (ruta,
firma del formato admitido y dimensiones de cabecera para los topes) y decodificación
completa con Pillow en un subproceso con el Python del venv gestionado del motor
(`descripcion_imagen_validador.py`), antes de ejecutar el VLM; cualquier fallo de la
decodificación devuelve el código `imagen`. El subproceso no escribe nada y va sin red.

Plazo acotado (`PLAZO_DEFECTO_S`, tope `PLAZO_TOPE_S`) y cancelación cooperativa:
SIGTERM/SIGINT matan el grupo del ejecutor y devuelven el código `cancelado`. Errores
tipados con los códigos existentes: `motor` (con la acción «instalar», que dispara la
instalación desatendida del gestor), `modelo` (pesos ausentes), `imagen` (firma, cabecera
o decodificación fallida), `memoria`, `plazo`, `cancelado`, `entrada`, `ejecucion` y
`salida-no-valida`.
"""
from __future__ import annotations

import contextlib
import json
import os
import signal
import stat
import subprocess
import time

from . import atado, bibliotecas, cantidades, generar, motores, pesos_estado, rutas

VERSION_CONTRATO = 1
MOTOR = "mlx-vlm"
PAPEL_PESOS = "descripcion"
PROMPT = "Describe esta imagen en una frase."
MAX_TOKENS = 64
TEMPERATURA = 0
PLAZO_DEFECTO_S = 300.0
PLAZO_TOPE_S = 900.0
PLAZO_MIN_S = 10.0
# Plazo del subproceso de validación (decodificación con Pillow): el tope de píxeles acota
# el trabajo y las imágenes admitidas son pequeñas.
PLAZO_VALIDADOR_S = 60.0
# Pesos de ~1,6 GiB (Qwen3.5-2B-MLX-4bit) + andamiaje de MLX/Metal (`ajuste.ANDAMIAJE_FIJO_GIB`,
# 1,5 fijo + 5 % de los pesos), KV y margen. Sube de 2,0 porque los pesos crecen de 0,14 a 1,6 GiB.
NECESITA_GIB = 4.0
MAX_RUTA = 1024
# Topes de decodificación de imagen (MiniMax H3): se aplican leyendo la cabecera, antes de
# que el decodificador asigne memoria.
MAX_LADO = 8192
MAX_PIXELES = 40_000_000
EJECUTOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "descripcion_imagen_ejecutor.py")
VALIDADOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "descripcion_imagen_validador.py")
_ESPERA_S = 0.2
_PLAZO_MATAR_S = 5.0
_PLAZO_SIGKILL_S = 2.0


def _salida(estado: str, **campos) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "estado": estado, "error": None,
            "texto": None, "modelo": None, "duracion_s": None, "accion": None}
    base.update(campos)
    return base


def _error(codigo: str, mensaje: str, **campos) -> dict:
    return _salida("error", error={"codigo": codigo, "mensaje": mensaje}, **campos)


# --- Registro y rutas ------------------------------------------------------------------------------------------


def _bloque_pesos() -> dict | None:
    """El bloque `pesos` del registro con el papel de descripción (repo y revisión fijados)."""
    m = motores.registro().get(MOTOR) or {}
    for p in m.get("pesos") or []:
        if isinstance(p, dict) and p.get("papel") == PAPEL_PESOS and p.get("repo") and p.get("commit"):
            return p
    return None


def ruta_pesos(bloque: dict) -> str:
    """El snapshot local que Brida descarga y verifica, en la biblioteca que lo tenga; nunca una ruta fija."""
    return bibliotecas.snapshot(bloque["repo"], bloque["commit"])


def _pesos_instalados(carpeta: str) -> bool:
    return pesos_estado.carpeta(carpeta) == pesos_estado.INSTALADO


# --- Imagen ---------------------------------------------------------------------------------------------------------


_FIRMA_PNG = b"\x89PNG\r\n\x1a\n"
_FIRMA_JPEG = b"\xff\xd8"
# Marcadores JPEG autónomos (sin segmento de longitud) salvo el EOI, que se comprueba aparte.
_MARCADORES_JPEG_SIN_LONGITUD = {0x01} | set(range(0xD0, 0xD8))


def _enlace_en_componentes(ruta: str) -> bool:
    """True si algún componente de la ruta es un enlace simbólico. Se comprueba componente a
    componente con lstat (sin seguir el enlace), también los intermedios, aunque el destino
    resuelva bajo la raíz permitida."""
    absoluta = os.path.abspath(ruta)
    actual = os.path.sep
    for parte in absoluta.split(os.path.sep):
        if not parte:
            continue
        actual = os.path.join(actual, parte)
        try:
            estado = os.lstat(actual)
        except OSError:
            return False  # el componente no existe; lo rechazará la comprobación de isfile
        if stat.S_ISLNK(estado.st_mode):
            return True
    return False


def _topes_dimensionales(ancho: int, alto: int) -> tuple[tuple[int, int] | None, str | None]:
    """Tope de lado y de píxeles, aplicado con la cabecera antes de asignar memoria."""
    if ancho <= 0 or alto <= 0:
        return None, "la imagen no tiene dimensiones válidas"
    if ancho > MAX_LADO or alto > MAX_LADO:
        return None, f"la imagen supera el tope de {MAX_LADO} px de lado"
    if ancho * alto > MAX_PIXELES:
        return None, "la imagen supera el tope total de píxeles"
    return (ancho, alto), None


def _dimensiones_png(datos: bytes) -> tuple[int, int] | None:
    """Cabecera barata de PNG: IHDR es el primer chunk y su dimensión va en los bytes 16-23."""
    if len(datos) < 24 or datos[12:16] != b"IHDR":
        return None
    return int.from_bytes(datos[16:20], "big"), int.from_bytes(datos[20:24], "big")


def _dimensiones_jpeg(datos: bytes) -> tuple[int, int] | None:
    """Cabecera barata de JPEG: recorre los marcadores solo hasta el primer SOF y lee su
    dimensión. None si la cabecera no está entre los bytes leídos: en ese caso los topes los
    aplica el validador."""
    n = len(datos)
    pos = len(_FIRMA_JPEG)
    while pos < n:
        if datos[pos] != 0xFF:
            return None
        while pos < n and datos[pos] == 0xFF:
            pos += 1
        if pos >= n:
            return None
        marcador = datos[pos]
        pos += 1
        if marcador in _MARCADORES_JPEG_SIN_LONGITUD:
            continue
        if marcador == 0xD9:  # EOI antes de ningún SOF: sin cabecera de dimensión
            return None
        if pos + 2 > n:
            return None
        longitud = int.from_bytes(datos[pos:pos + 2], "big")
        if longitud < 2 or pos + longitud > n:
            return None
        if 0xC0 <= marcador <= 0xCF and marcador not in (0xC4, 0xC8, 0xCC):  # SOF
            if longitud < 7:
                return None
            return (int.from_bytes(datos[pos + 3:pos + 5], "big"),
                    int.from_bytes(datos[pos + 5:pos + 7], "big"))
        pos += longitud
    return None


# Cuántos bytes de cabecera se leen para los topes baratos: la IHDR de PNG va siempre al
# principio; el SOF de JPEG suele estar en los primeros KB (un EXIF grande solo retrasa la
# comprobación barata, que el validador cubre para cualquier formato).
_CABECERA_BYTES = 64 * 1024


def _dimensiones_cabecera(ruta: str) -> tuple[int, int] | None:
    """Dimensión de cabecera de PNG/JPEG para aplicar los topes de MiniMax H3 antes de
    lanzar el decodificador. None si el formato no tiene cabecera barata (WebP) o no se
    puede leer."""
    try:
        with open(ruta, "rb") as f:
            datos = f.read(_CABECERA_BYTES)
    except OSError:
        return None
    if datos.startswith(_FIRMA_PNG):
        return _dimensiones_png(datos)
    if datos.startswith(_FIRMA_JPEG):
        return _dimensiones_jpeg(datos)
    return None


def _validar_imagen(ruta) -> tuple[str | None, dict | None]:
    """(realpath, None) o (None, sobre de error). Solo archivos normales que Brida guardó bajo su
    raíz de generaciones, sin enlaces en ningún componente y de tipo real PNG, JPEG o WebP.
    Los topes de tamaño se aplican con la cabecera cuando el formato la permite; la
    decodificación completa la hace el validador con Pillow en un subproceso
    (`_validar_decodificacion`), antes de ejecutar el VLM."""
    if not isinstance(ruta, str) or not ruta or len(ruta) > MAX_RUTA \
            or any(ord(c) < 0x20 for c in ruta):
        return None, _error("entrada", "la orden necesita la ruta de una imagen guardada por Brida")
    if _enlace_en_componentes(ruta):
        return None, _error("imagen", "la imagen no está guardada por Brida o no se puede leer")
    real = os.path.realpath(ruta)
    raiz = os.path.realpath(rutas.GENERACIONES)
    if os.path.commonpath([real, raiz]) != raiz or real == raiz or not os.path.isfile(real):
        return None, _error("imagen", "la imagen no está guardada por Brida o no se puede leer")
    tam = os.path.getsize(real)
    if not 0 < tam <= generar.MAX_ENTRADA_BYTES or generar._tipo_imagen(real) is None:
        return None, _error("imagen", "la imagen no se puede leer: solo PNG, JPEG o WebP de hasta "
                      + cantidades.disco(generar.MAX_ENTRADA_BYTES))
    dimensiones = _dimensiones_cabecera(real)
    if dimensiones is not None:
        admitida, motivo = _topes_dimensionales(*dimensiones)
        if not admitida:
            return None, _error("imagen", motivo)
    return real, None


def _validar_decodificacion(real: str, python: str) -> dict | None:
    """Decodificación completa con Pillow en un subproceso con el Python del venv gestionado
    del motor: cualquier fallo devuelve el sobre `imagen` antes de ejecutar el VLM; None si la
    imagen es válida. El subproceso no escribe nada y va sin red (`HF_HUB_OFFLINE`)."""
    env = {**os.environ, "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1"}
    try:
        proc = subprocess.run([python, "-I", VALIDADOR, str(MAX_LADO), str(MAX_PIXELES), real],
                              capture_output=True, text=True, timeout=PLAZO_VALIDADOR_S, env=env)
    except subprocess.TimeoutExpired:
        return _error("imagen", "la imagen no se pudo validar dentro del plazo; se terminó el proceso")
    except OSError as exc:
        return _error("motor", f"no se pudo ejecutar el validador del motor: {exc}")
    datos = None
    primera = (proc.stdout or "").strip()
    if primera:
        with contextlib.suppress(ValueError):
            datos = json.loads(primera.splitlines()[-1])
    if not isinstance(datos, dict):
        return _error("imagen", "el validador del motor no devolvió una respuesta válida")
    if datos.get("ok"):
        return None
    err = datos.get("error") if isinstance(datos.get("error"), dict) else {}
    codigo = str(err.get("codigo") or "imagen")
    mensaje = str(err.get("mensaje") or "la imagen no se puede leer")
    if codigo == "motor":
        # El motor está instalado pero su venv no puede decodificar: es un fallo del motor,
        # nunca un falso «imagen corrupta».
        return _error("motor", mensaje, accion={"accion": "instalar", "motor": MOTOR})
    return _error("imagen", mensaje)


def _veredicto_memoria(memoria_mod=None) -> tuple[bool, str]:
    mod = memoria_mod
    if mod is None:
        from . import memoria
        mod = memoria
    estado = mod.disponible_para_generar()
    libre = estado.get("libre_gib")
    if libre is None:
        libre = estado.get("bruto_gib")
    if libre is None:
        return False, "no se pudo calcular la memoria disponible; no se describe sin veredicto"
    if libre < NECESITA_GIB:
        return False, mod.mensaje_falta_memoria(estado, NECESITA_GIB)
    return True, ""


# --- Ejecución --------------------------------------------------------------------------------


def _plazo(valor) -> float:
    if valor is None:
        return PLAZO_DEFECTO_S
    try:
        p = float(valor)
    except (TypeError, ValueError):
        return PLAZO_DEFECTO_S
    return max(PLAZO_MIN_S, min(PLAZO_TOPE_S, p))


@contextlib.contextmanager
def _cancelacion():
    """SIGTERM/SIGINT piden la cancelación cooperativa: el grupo del ejecutor se mata y
    la orden devuelve `cancelado`. Fuera del hilo principal no hay handlers: la cancelación
    viene de fuera (el runner de la app termina el proceso)."""
    estado = {"cancelado": False}

    def _senal(_numero, _frame):
        estado["cancelado"] = True

    previos = {}
    for s in (signal.SIGTERM, signal.SIGINT):
        try:
            previos[s] = signal.signal(s, _senal)
        except (ValueError, OSError):
            continue
    try:
        yield estado
    finally:
        for s, handler in previos.items():
            with contextlib.suppress(ValueError, TypeError, OSError):
                signal.signal(s, handler)


def _matar(proc) -> None:
    # Se lanzó con start_new_session: su pid es el id de su grupo.
    with contextlib.suppress(OSError):
        os.killpg(proc.pid, signal.SIGTERM)
    try:
        proc.wait(timeout=_PLAZO_MATAR_S)
    except subprocess.TimeoutExpired:
        with contextlib.suppress(OSError):
            os.killpg(proc.pid, signal.SIGKILL)
        with contextlib.suppress(subprocess.TimeoutExpired):
            proc.wait(timeout=_PLAZO_SIGKILL_S)


def _ejecutar(real: str, carpeta: str, bloque: dict, binario: str, ejecutor: str,
              plazo: float, base: str | None) -> dict:
    base = base or os.path.join(rutas.BRIDA_TMP, "descripcion-imagen")
    os.makedirs(base, mode=0o700, exist_ok=True)
    env = generar.entorno_generacion(base, binario=binario,
                                     HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    conf = {"modelo": carpeta, "imagen": real, "prompt": PROMPT,
            "max_tokens": MAX_TOKENS, "temperatura": TEMPERATURA}
    ruta_log = os.path.join(base, "ejecutor.log")
    inicio = time.monotonic()
    with _cancelacion() as estado:
        with open(ruta_log, "w", encoding="utf-8") as log:
            proc = subprocess.Popen([binario, "-I", ejecutor], env=env,
                                    stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                    stderr=log, cwd=base, start_new_session=True, text=True)
            atado.atar(proc)
            try:
                proc.stdin.write(json.dumps(conf, ensure_ascii=False))
                proc.stdin.close()
            except OSError:
                pass
            while proc.poll() is None:
                if estado["cancelado"]:
                    _matar(proc)
                    return _error("cancelado", "la descripción se canceló")
                if time.monotonic() - inicio > plazo:
                    _matar(proc)
                    return _error("plazo", f"la descripción superó el plazo de {plazo:.0f} s; "
                                           "se terminó el proceso")
                time.sleep(_ESPERA_S)
            # stdin ya está cerrado y el proceso terminó: se lee la línea de stdout directamente
            # (communicate() intentaría vaciar el stdin cerrado).
            stdout = proc.stdout.read()
    datos = None
    primera = (stdout or "").strip()
    if primera:
        with contextlib.suppress(ValueError):
            datos = json.loads(primera.splitlines()[-1])
    if isinstance(datos, dict) and isinstance(datos.get("error"), dict):
        err = datos["error"]
        return _error(str(err.get("codigo") or "ejecucion"),
                      str(err.get("mensaje") or "el motor falló al describir la imagen"))
    texto = str(datos.get("texto") or "").strip() if isinstance(datos, dict) else ""
    if texto:
        return _salida("ok", texto=texto,
                       modelo={"repo": bloque["repo"], "revision": bloque["commit"],
                               "papel": PAPEL_PESOS},
                       duracion_s=round(time.monotonic() - inicio, 2))
    if proc.returncode != 0:
        return _error("ejecucion", "el motor falló al describir la imagen")
    return _error("salida-no-valida", "el modelo no devolvió una descripción; prueba con otra imagen")


# --- Punto de entrada ---------------------------------------------------------------------------------------------


def describir(ruta, *, plazo=None, binario=None, ejecutor=None, memoria_mod=None,
              base=None, validador_python=None) -> dict:
    """Describe `ruta`. Las dependencias se inyectan en las pruebas; en producción se
    resuelven aquí: runtime gestionado, pesos del registro, memoria y plazo. La imagen pasa
    las comprobaciones baratas y después se decodifica del todo con Pillow en un subproceso
    del motor (`validador_python`; por defecto, el Python del venv del motor), antes del VLM."""
    real, fallo = _validar_imagen(ruta)
    if fallo:
        return fallo
    binario = binario or motores.binario(MOTOR)
    if not binario or not os.path.isfile(binario):
        return _error("motor", "mlx-vlm no está instalado; Brida puede instalarlo desde su registro",
                      accion={"accion": "instalar", "motor": MOTOR})
    bloque = _bloque_pesos()
    if not bloque:
        return _error("modelo", "el registro no declara los pesos de descripción de mlx-vlm")
    carpeta = ruta_pesos(bloque)
    if not _pesos_instalados(carpeta):
        return _error("modelo", "faltan los pesos de Qwen3.5-2B-MLX-4bit en la raíz de "
                                "modelos de Brida; Brida debe descargarlos y verificarlos antes "
                                "de describir")
    cabe, motivo = _veredicto_memoria(memoria_mod)
    if not cabe:
        return _error("memoria", motivo)
    fallo = _validar_decodificacion(real, validador_python or binario)
    if fallo:
        return fallo
    return _ejecutar(real, carpeta, bloque, binario, ejecutor or EJECUTOR, _plazo(plazo), base)


def despachar(a: list[str]) -> dict:
    """`describir-imagen <ruta> --json`: la forma cerrada de la app. La ruta viaja en argv
    (nunca una cadena de shell) y el sobre lleva `version_contrato` y `error: null`. Quien no conoce
    rutas da el id de la generación o de la entrada del Estudio."""
    from . import eleccion_generacion
    if len(a) != 3 or a[0] != "describir-imagen" or a[2] != "--json":
        return _error("orden", "uso: describir-imagen <ruta> --json")
    ruta = a[1]
    if eleccion_generacion.RE_ENTRADA.match(ruta):
        try:
            ruta = eleccion_generacion.ruta_de(ruta, "imagen")
        except eleccion_generacion.SinPropuesta as falta:
            return _error("imagen", str(falta))
    return describir(ruta)