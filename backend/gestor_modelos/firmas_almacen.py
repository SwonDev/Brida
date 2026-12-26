"""Volumen de datos, cerrojos, auditoría y reconciliación de transacciones del registro de firmas."""
from __future__ import annotations

import contextlib
import json
import os
import stat
import subprocess
import sys
import threading
import time

from . import rutas, util

from .firmas_nucleo import (
    AUDITORIA,
    ESTADO,
    TRANSACCION_PENDIENTE,
    _sha256_bytes,
)


class ErrorAuditoriaFinal(OSError):
    """El alta o revocación no se publicó porque no pudo asentarse su auditoría final."""


def _auditoria_tiene_transaccion(identificador: str) -> bool:
    try:
        contenido = rutas.leer_sensible(rutas.estado_firmas(AUDITORIA)).decode("utf-8")
    except FileNotFoundError:
        return False
    for linea in contenido.splitlines():
        try:
            if json.loads(linea).get("transaccion") == identificador:
                return True
        except (ValueError, AttributeError):
            continue
    return False


def _limpiar_temporales_de_transaccion() -> int:
    """Borra los temporales `firma-brida.json.transaccion-*.tmp` que dejó una ejecución muerta.

    Se llama con el registro bloqueado: quien escribe un temporal así tiene ese bloqueo, así que cualquiera que
    quede es de una caída entre su creación y su publicación. Contiene solo el registro público.
    """
    destino = rutas.estado_firmas(ESTADO)
    carpeta, prefijo = os.path.dirname(destino), os.path.basename(destino) + ".transaccion-"
    try:
        nombres = os.listdir(carpeta)
    except OSError:
        return 0
    borrados = 0
    for nombre in nombres:
        if nombre.startswith(prefijo) and nombre.endswith(".tmp"):
            try:
                rutas.eliminar_temporal_sensible(os.path.join(carpeta, nombre))
                borrados += 1
            except OSError:
                continue
    return borrados


def transaccion_pendiente() -> bool:
    """Hay una marca de transacción sin cerrar. Solo lectura y sin bloqueo (la marca vive en el HOME)."""
    try:
        return os.path.lexists(rutas.estado_firmas(TRANSACCION_PENDIENTE))
    except OSError:
        return False


def reconciliar_al_arrancar() -> dict:
    """Cierra una transacción de firmas interrumpida al arrancar el backend. Nunca lanza.

    Barato si no hay marca (un `lexists` en el HOME). Con marca, toma el bloqueo del registro y la reconcilia:
    así una revocación o un alta publicada y no asentada deja su asiento sin esperar a otra operación. El bloqueo
    se espera como mucho `PLAZO_ARRANQUE_S`: si otro proceso lo retiene (un alta o una revocación en curso, o
    colgada), la marca se conserva, se informa y la reconciliación queda para la siguiente orden; el arranque no
    bloquea nunca una orden. Si el volumen no está montado, tampoco se puede reconciliar: se informa y la marca se
    conserva. No debe llamarse con el bloqueo del registro ya tomado por el mismo proceso.
    """
    resultado: dict = {"transaccion_pendiente": False, "reconciliada": None, "error": None}
    if not transaccion_pendiente():
        return resultado
    resultado["transaccion_pendiente"] = True
    try:
        with _bloquear_registro(PLAZO_ARRANQUE_S):
            resultado["reconciliada"] = reconciliar_transaccion_pendiente()
        resultado["transaccion_pendiente"] = transaccion_pendiente()
    except RegistroOcupado as exc:
        resultado["error"] = (
            f"el registro de firmas está ocupado por otra operación ({exc}): la transacción pendiente se "
            "conserva y se reconcilia en una orden posterior"
        )
    except rutas.SinNvme as exc:
        resultado["error"] = f"volumen sin montar: la transacción pendiente se conserva ({exc})"
    except (OSError, ValueError) as exc:
        resultado["error"] = f"no se pudo reconciliar la transacción pendiente: {exc}"
    return resultado


def reconciliar_transaccion_pendiente() -> str | None:
    """Cierra una publicación interrumpida entre el `rename` del registro y su asiento de auditoría.

    Con el registro bloqueado por quien llama: si el registro actual es el que la transacción iba a publicar y la
    auditoría no tiene su asiento, lo escribe (marcado `recuperado`); si el registro no llegó a publicarse, descarta
    la marca. Idempotente: el asiento lleva el identificador de la transacción y no se duplica. Devuelve
    «completada», «descartada» o None si no había nada pendiente.
    """
    marcador = rutas.estado_firmas(TRANSACCION_PENDIENTE)
    _limpiar_temporales_de_transaccion()
    try:
        datos = json.loads(rutas.leer_sensible(marcador).decode("utf-8"))
        claves = ("id", "evento", "accion", "huella", "etiqueta", "sha_nuevo")
        if not isinstance(datos, dict) or any(k not in datos for k in claves):
            raise ValueError("transacción pendiente sin los campos esperados")
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as exc:
        raise OSError(f"la transacción pendiente de firmas es ilegible; revísala sin borrarla: {exc}") from exc
    try:
        actual = rutas.leer_sensible(rutas.estado_firmas(ESTADO))
    except FileNotFoundError:
        actual = None
    resultado = "descartada"
    if _sha256_bytes(actual) == datos["sha_nuevo"]:
        if not _auditoria_tiene_transaccion(datos["id"]):
            _anotar_auditoria(
                datos["evento"], accion=datos["accion"], huella=datos["huella"],
                etiqueta=datos["etiqueta"], huella_operador=datos.get("huella_operador"),
                huella_principal=datos.get("huella_principal"), transaccion=datos["id"], recuperado=True,
            )
        resultado = "completada"
    rutas.eliminar_temporal_sensible(marcador)
    return resultado


class RegistroOcupado(OSError):
    """El bloqueo del registro lo tiene otro proceso y no se quiso esperar (solo el arranque pone plazo)."""


# Tiempo máximo que el arranque del backend espera el bloqueo del registro para reconciliar. Las altas y
# revocaciones siguen esperando sin plazo; el arranque no puede retener una orden que no toca las firmas.
PLAZO_ARRANQUE_S = 0.5
PLAZO_VOLUMEN_S = 3.0
# Tras un fallo de apertura, las comprobaciones siguientes sobre la misma raíz dentro de este plazo se rechazan sin
# volver a esperar el plazo entero: la consulta de estado que acompaña al error no multiplica la espera.
REINTENTO_VOLUMEN_S = PLAZO_VOLUMEN_S
_VOLUMEN_BLOQUEADO: dict[str, float] = {}


class _Sonda:
    """Resultado compartido por el hilo que sonda y los que esperan la misma raíz."""

    def __init__(self, raiz: str):
        self.raiz = raiz
        self.evento = threading.Event()
        self.resultado: bool | None = None
        self.error: Exception | None = None
        self.vencida = False
        self.pendiente = False
        self.espera = 0
        self.proc: subprocess.Popen | None = None


_SONDAS_EN_CURSO: dict[str, _Sonda] = {}
_SONDAS_PENDIENTES: list[tuple[str, subprocess.Popen]] = []
_LOCK_SONDAS = threading.Lock()
_PLAZO_RECOGIDA_S = 0.5
# Mensaje único del rechazo por volumen bloqueado: claro y accionable, en español.
MENSAJE_VOLUMEN_NO_RESPONDE = (
    "el disco está conectado pero no responde. Revisa si macOS pide el permiso de acceso al volumen y vuelve a "
    "intentarlo"
)


class VolumenNoResponde(ValueError):
    """El almacenamiento del volumen de datos no respondió dentro del plazo: bloqueado o sin permiso de macOS.
    Quien confirma una acción la rechaza con un error claro y accionable; nada se escribe ni se redirige."""


CODIGO_ABRIR = "import os, sys; os.close(os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECTORY))"


def _limpiar_sonda(estado: _Sonda) -> None:
    """Retira el estado cuando ya no lo necesitan el líder, los esperadores ni la recogida."""
    if estado.evento.is_set() and not estado.pendiente and estado.espera == 0:
        if _SONDAS_EN_CURSO.get(estado.raiz) is estado:
            _SONDAS_EN_CURSO.pop(estado.raiz, None)


def _recoger_sondas() -> None:
    """Recoge con `poll()` los hijos terminados, sin bloquear ni esperar E/S."""
    with _LOCK_SONDAS:
        pendientes = list(_SONDAS_PENDIENTES)
        _SONDAS_PENDIENTES.clear()
        for ruta, proc in pendientes:
            try:
                vivo = proc.poll() is None
            except Exception:
                vivo = True
            if vivo:
                _SONDAS_PENDIENTES.append((ruta, proc))
                continue
            estado = _SONDAS_EN_CURSO.get(ruta)
            if estado is not None and estado.proc is proc:
                estado.pendiente = False
                _limpiar_sonda(estado)


def _reservar_sonda(ruta: str) -> tuple[_Sonda, bool] | None:
    """Devuelve `(estado, es_líder)`; `None` es rechazo inmediato por caché o sonda vencida."""
    _recoger_sondas()
    with _LOCK_SONDAS:
        estado = _SONDAS_EN_CURSO.get(ruta)
        if estado is not None:
            if estado.vencida:
                return None
            estado.espera += 1
            return estado, False
        if time.monotonic() < _VOLUMEN_BLOQUEADO.get(ruta, 0.0):
            return None
        estado = _Sonda(ruta)
        _SONDAS_EN_CURSO[ruta] = estado
        return estado, True


def _retirar_sonda(proc: subprocess.Popen) -> bool:
    """Mata y espera 0,5 s para recoger al hijo; devuelve True si queda pendiente."""
    with contextlib.suppress(Exception):
        proc.kill()
    try:
        proc.wait(timeout=_PLAZO_RECOGIDA_S)
    except Exception:
        # TimeoutExpired u otro fallo: no se vuelve a esperar; poll() recogerá el hijo después.
        return True
    return False


def _finalizar_lider(estado: _Sonda, resultado: bool, *, error: Exception | None = None,
                     pendiente: bool = False, cache: bool = True) -> None:
    """Publica el resultado una vez y despierta a todos los esperadores."""
    with _LOCK_SONDAS:
        estado.resultado = resultado
        estado.error = error
        estado.pendiente = pendiente
        estado.vencida = not resultado
        if resultado:
            _VOLUMEN_BLOQUEADO.pop(estado.raiz, None)
        elif cache:
            _VOLUMEN_BLOQUEADO[estado.raiz] = time.monotonic() + REINTENTO_VOLUMEN_S
        if pendiente:
            _SONDAS_PENDIENTES.append((estado.raiz, estado.proc))
        estado.evento.set()
        _limpiar_sonda(estado)


def _esperar_sonda(estado: _Sonda, plazo: float) -> bool:
    """Espera el resultado compartido con un límite; nunca lanza otro proceso."""
    if not estado.evento.wait(timeout=plazo + _PLAZO_RECOGIDA_S):
        with _LOCK_SONDAS:
            estado.espera -= 1
            _limpiar_sonda(estado)
        return False
    with _LOCK_SONDAS:
        estado.espera -= 1
        _limpiar_sonda(estado)
    if estado.error is not None:
        raise estado.error
    return bool(estado.resultado)


def _abrir_en_subproceso(ruta: str, plazo: float = PLAZO_VOLUMEN_S) -> bool:
    """Comparte una sonda por raíz: los esperadores dentro de su plazo reciben el mismo resultado.

    Si el hijo vence y queda pendiente de recogida, las llamadas nuevas rechazan de inmediato. La espera de retirada
    tiene 0,5 s y `poll()` recoge después sin bloquear. Un hilo colgado en el núcleo no se puede matar; el subproceso
    sí, pero su recogida puede quedar pendiente de E/S. Una carpeta inexistente no es bloqueo."""
    reserva = _reservar_sonda(ruta)
    if reserva is None:
        return False
    estado, es_lider = reserva
    if not es_lider:
        return _esperar_sonda(estado, plazo)
    try:
        proc = subprocess.Popen([sys.executable, "-P", "-B", "-c", CODIGO_ABRIR, ruta],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception as exc:
        _finalizar_lider(estado, False, error=exc, cache=False)
        raise
    with _LOCK_SONDAS:
        estado.proc = proc
    try:
        proc.wait(timeout=plazo)
    except subprocess.TimeoutExpired:
        with _LOCK_SONDAS:
            estado.vencida = True
        pendiente = _retirar_sonda(proc)
        _finalizar_lider(estado, False, pendiente=pendiente)
        return False
    except Exception:
        with _LOCK_SONDAS:
            estado.vencida = True
        pendiente = _retirar_sonda(proc)
        _finalizar_lider(estado, False, pendiente=pendiente)
        return False
    _finalizar_lider(estado, True)
    return True


def _volumen_abre(raiz: str, plazo: float = PLAZO_VOLUMEN_S, *, abrir=None) -> bool:
    """Comprueba con plazo que la carpeta de la ranura se abre: antes de recorrer la ranura o los datos en un volumen
    externo, se confirma en un subproceso con `plazo` que la carpeta se abre. Sin esta comprobación `_recorrer` se
    queda colgado para siempre y la confirmación firmada no termina. La caché negativa dura `REINTENTO_VOLUMEN_S`
    segundos, pero una sonda aún viva bloquea la raíz aunque esa caché haya caducado."""
    if abrir is not None:
        return bool(abrir(raiz, plazo))
    return _abrir_en_subproceso(raiz, plazo)


def _exigir_volumen_abierto(raiz: str) -> None:
    """Rechaza con `VolumenNoResponde` si `raiz` está en un volumen externo que no abre dentro del plazo. Se llama
    antes de cada `_recorrer` sobre la raíz de la ranura, cada dato y el almacén: si el volumen se bloquea, la
    acción se rechaza en vez de quedarse colgada. Nada se escribe ni se redirige."""
    if _volumen_externo(raiz) and not _volumen_abre(raiz):
        raise VolumenNoResponde(raiz)


def _volumen_externo(raiz: str) -> bool:
    """¿`raiz` está fuera del disco del Mac? Se decide con la tabla de montajes, sin tocar la ruta ni abrir nada.

    Un volumen en `/Volumes/<nombre>` (externo, de red o desconectado) o sin tabla de montajes legible cuenta como
    externo: el abierto con plazo solo hace falta fuera del disco interno."""
    montaje = rutas.montaje_de(raiz)
    return montaje is None or not rutas._es_el_disco_del_mac(montaje.get("punto") or "")


@contextlib.contextmanager
def _cerrojo_firmas(nombre: str, plazo: float | None = None):
    """Abre un lock del HOME o del estado compartido sin seguir enlaces.

    Sin `plazo` espera hasta obtenerlo. Con `plazo` (segundos) lo intenta sin bloquear y, si pasa ese tiempo,
    lanza `RegistroOcupado` sin haberlo tomado.
    """
    carpeta = rutas.asegurar_firmas(nombre=nombre)
    ruta = os.path.join(carpeta, nombre)
    def abrir():
        fd = rutas.abrir_cerrojo_sensible(ruta)
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or (
                rutas.es_ruta_privada_home(ruta) and info.st_uid != os.getuid()
            ):
                raise OSError("bloqueo de firmas no válido")
            os.fchmod(fd, 0o600)
            return fd
        except BaseException:
            os.close(fd)
            raise

    with util.cerrojo(
        ruta, no_seguir=True, no_bloqueante=plazo is not None, plazo_s=plazo, abridor=abrir
    ) as cerrojo:
        if not cerrojo.adquirido:
            raise RegistroOcupado(
                f"el bloqueo {nombre} lo tiene otro proceso desde hace más de {plazo:g} s"
            ) from None
        yield


@contextlib.contextmanager
def _bloquear_registro(plazo: float | None = None):
    with _cerrojo_firmas(ESTADO + ".lock", plazo):
        yield


def _solo_usuario_local() -> bool:
    if os.getuid() != os.geteuid() or "SUDO_UID" in os.environ:
        return False
    if any(os.environ.get(x) for x in ("SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY", "REMOTE_ADDR")):
        return False
    carpeta = rutas.asegurar_firmas()
    info = os.stat(carpeta, follow_symlinks=False)
    return stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid()


def _anotar_auditoria(evento: str, *, accion: str, huella: str, etiqueta: str | None,
                      huella_operador: str | None = None,
                      huella_principal: str | None = None,
                      transaccion: str | None = None,
                      recuperado: bool = False) -> bool:
    ruta = rutas.estado_firmas(AUDITORIA)
    entrada = {"fecha": time.strftime("%F %T"), "evento": evento, "accion": accion,
               "huella_clave": huella, "etiqueta": etiqueta, "actor_uid": os.getuid()}
    if huella_operador:
        entrada["huella_operador"] = huella_operador
    if huella_principal:
        entrada["huella_principal"] = huella_principal
    if transaccion:
        entrada["transaccion"] = transaccion
    if recuperado:
        entrada["recuperado"] = True
    linea = json.dumps(entrada, ensure_ascii=False, separators=(",", ":")) + "\n"
    # El lock serializa la lectura-modificación-publicación; el writer central propaga cualquier fallo.
    with _cerrojo_firmas(AUDITORIA + ".lock"):
        try:
            previo = rutas.leer_sensible(ruta).decode("utf-8")
        except FileNotFoundError:
            previo = ""
        rutas.escribir_sensible(ruta, previo + linea, 0o600)
    return True
