"""Confirmaciones de las acciones: pendientes en disco y decididas solo con una firma de la app.

Una acción pendiente guarda la huella de sus argumentos. La decisión la firma la app con su clave
privada (ver firma.py) y el servidor la verifica con la clave pública fijada en el paquete. Ningún
fichero del directorio de datos sirve para aprobar: ni el modelo ni otro proceso del usuario pueden
producir una decisión válida leyendo o escribiendo ficheros.

Cada sesión tiene su sitio: lo que espera en una no impide pedir en otra, ni sirve allí.
"""

import json
import fcntl
import logging
import os
import re
import secrets
import tempfile
import time
from contextlib import contextmanager
from dataclasses import dataclass
from enum import Enum
from pathlib import Path
from typing import Callable, Iterator

from .firma import mensaje_decision, verificar
from .redaccion import redactar
from .relojes import MARGEN_RELOJ_S, reciente

log = logging.getLogger("brida_mcp")

ID_VALIDO = re.compile(r"[A-Za-z0-9_-]{16,64}")
CADUCIDAD_S = 300
ORIGEN_APP = "app"
MAX_ACCIONES_POR_MINUTO = 30
MAX_CONFIRMACIONES_PENDIENTES = 1
# Quién pide, cuando no es el Asistente: la app da un valor distinto a cada sesión de Trabajar.
VARIABLE_SESION = "BRIDA_SESION_PERMISOS"
CAMPOS_FIRMA_ACCION = frozenset({"algoritmo", "fecha", "nonce", "valor"})
# La Brida instalada firma además para qué uso vale (`real`), y una ranura de pruebas, la suya.
CAMPO_DOMINIO = "dominio"


class LimiteSeguridad(Exception):
    """Rechazo esperado por los límites de acciones o confirmaciones pendientes."""


class EstadoConfirmacion(str, Enum):
    PENDIENTE = "pendiente"
    APROBADA = "aprobada"
    DESCONOCIDA = "desconocida"
    CADUCADA = "caducada"
    NO_COINCIDE = "no_coincide"
    INVALIDA = "invalida"


class FirmaInvalida(Exception):
    """La decisión no lleva una firma válida de la app para esta confirmación."""


@dataclass(frozen=True)
class Consumo:
    estado: EstadoConfirmacion
    por: str | None = None
    firma_accion: dict | None = None   # la que exige el backend para ejecutar lo que se preparó


def firma_accion_valida(firma: object) -> bool:
    """La forma de la firma de una acción. Su valor lo comprueba el backend, que tiene la clave."""
    return (isinstance(firma, dict) and set(firma) - {CAMPO_DOMINIO} == CAMPOS_FIRMA_ACCION
            and all(isinstance(valor, str) and 0 < len(valor) <= 512 for valor in firma.values()))


def _id_valido(cid: object) -> bool:
    return isinstance(cid, str) and ID_VALIDO.fullmatch(cid) is not None


class Confirmaciones:
    def __init__(self, directorio: Path, clave_publica: bytes | None,
                 ahora: Callable[[], float] = time.time, caducidad_s: float = CADUCIDAD_S,
                 acciones_por_minuto: int = MAX_ACCIONES_POR_MINUTO,
                 max_pendientes: int = MAX_CONFIRMACIONES_PENDIENTES, sesion: str = ""):
        self._dir = Path(directorio)
        self._clave = clave_publica
        self._ahora = ahora
        self._caducidad = caducidad_s
        self._acciones_por_minuto = acciones_por_minuto
        self._max_pendientes = max_pendientes
        self._sesion = sesion

    @contextmanager
    def _bloquear(self) -> Iterator[None]:
        self._asegurar_directorios()
        descriptor = os.open(self._dir / "estado.lock", os.O_RDWR | os.O_CREAT, 0o600)
        with os.fdopen(descriptor, "a+b") as fichero:
            fcntl.flock(fichero.fileno(), fcntl.LOCK_EX)
            try:
                yield
            finally:
                fcntl.flock(fichero.fileno(), fcntl.LOCK_UN)

    def registrar_accion(self) -> None:
        """Reserva una acción inmediata dentro del límite global de un minuto."""
        with self._bloquear():
            self._guardar_acciones_bloqueadas(self._acciones_bloqueadas())

    def _acciones_bloqueadas(self) -> list[float]:
        ruta = self._dir / "acciones.json"
        try:
            datos = json.loads(ruta.read_text(encoding="utf-8"))
        except FileNotFoundError:
            datos = {"marcas": []}
        except (OSError, ValueError) as fallo:
            raise LimiteSeguridad("No se pudo comprobar el límite de acciones; Brida no ejecutó la solicitud.") from fallo
        marcas = datos.get("marcas") if isinstance(datos, dict) else None
        if not isinstance(marcas, list) or any(
            isinstance(marca, bool) or not isinstance(marca, (int, float)) for marca in marcas
        ):
            raise LimiteSeguridad("No se pudo comprobar el límite de acciones; Brida no ejecutó la solicitud.")
        ahora = self._ahora()
        recientes = [float(marca) for marca in marcas if reciente(marca, 60, ahora)]
        if len(recientes) >= self._acciones_por_minuto:
            raise LimiteSeguridad(
                f"Límite de seguridad: Brida admite hasta {self._acciones_por_minuto} acciones por minuto. "
                "Espera antes de volver a intentarlo."
            )
        return recientes + [ahora]

    def _guardar_acciones_bloqueadas(self, marcas: list[float]) -> None:
        self._escribir(self._dir / "acciones.json", {"marcas": marcas})

    def pedir(self, herramienta: str, huella: str, impacto: str, objetivo: str | None,
              nivel: str, argumentos: dict | None = None, firma: dict | None = None,
              automatica: bool = False, privada: bool = False) -> tuple[str, dict]:
        """Crea el pendiente y devuelve su id y la solicitud que verá la app, bajo el mismo `flock`.

        `firma` es la acción del backend que la app firma al decidir. Una petición `automatica` no espera
        a la persona, así que cede el hueco a la siguiente si nadie la usó. De una `privada`, la auditoría de la
        decisión no guarda el texto que lee la persona.

        La solicitud se relee del fichero recién escrito dentro de la sección crítica: si no se
        puede leer, el pendiente se borra antes de salir para no ocupar el único hueco hasta caducar.
        """
        with self._bloquear():
            self._purgar_caducadas_bloqueadas()
            de_personas = 0
            for cid, registro in self._suyos():
                if registro.get("automatica") is True:
                    self._borrar(cid)
                else:
                    de_personas += 1
            if de_personas >= self._max_pendientes:
                raise LimiteSeguridad(
                    "Hay otra acción pendiente de confirmación. Resuélvela antes de solicitar otra."
                )
            marcas = self._acciones_bloqueadas()
            cid = secrets.token_urlsafe(16)
            ruta = self._pendientes / f"{cid}.json"
            # `expira_ms` es la única caducidad del pendiente y la que viaja en el mensaje firmado:
            # JSON la conserva como entero exacto y Swift reproduce el mismo texto sin coma flotante.
            # No se guarda ninguna caducidad en segundos, para que nadie la confunda con la que manda.
            expira_ms = int((self._ahora() + self._caducidad) * 1000)
            # Los argumentos se guardan ya redactados: la línea de auditoría de la decisión los reutiliza.
            self._escribir(ruta, {
                "id": cid, "herramienta": herramienta, "huella": huella, "impacto": impacto,
                "objetivo": objetivo, "nivel": nivel, "argumentos": redactar(argumentos or {}),
                "expira_ms": expira_ms, **({"firma": firma} if firma else {}),
                **({"automatica": True} if automatica else {}), **({"privada": True} if privada else {}),
                **({"sesion": self._sesion} if self._sesion else {}),
            })
            try:
                self._guardar_acciones_bloqueadas(marcas)
            except BaseException:
                ruta.unlink(missing_ok=True)
                raise
            try:
                registro = self._pendiente_bloqueado(cid)
                if registro is None:
                    raise FirmaInvalida("la confirmación recién escrita no se pudo leer")
                herramienta_publicada, huella_publicada = self._herramienta_y_huella(registro)
                expira_ms_publicada = self._expira_ms(registro)
            except FirmaInvalida as fallo:
                ruta.unlink(missing_ok=True)
                raise LimiteSeguridad(
                    "No se pudo registrar la confirmación; Brida no ejecutó la solicitud."
                ) from fallo
            return cid, {"herramienta": herramienta_publicada, "huella": huella_publicada,
                         "expira_ms": expira_ms_publicada}

    def pendiente(self, cid: str) -> dict | None:
        if not _id_valido(cid):
            return None
        return self._leer(self._pendientes / f"{cid}.json")

    def _suyos(self) -> list[tuple[str, dict]]:
        """Lo que espera de esta sesión, con su id. El Asistente es uno solo: también lo que pidió antes de volver a abrirse."""
        leidos = ((ruta.stem, self._leer(ruta)) for ruta in self._pendientes.glob("*.json"))
        return [(cid, registro) for cid, registro in leidos if registro and registro.get("sesion", "") == self._sesion]

    def herramienta_en_espera(self) -> str | None:
        """La herramienta cuya aprobación sigue pendiente, también si la pidió una sesión anterior."""
        for _, registro in self._suyos():
            if not self._caducada(registro) and isinstance(registro.get("herramienta"), str):
                return registro["herramienta"]
        return None

    def id_en_espera(self, herramienta: str, huella: str) -> str | None:
        """El id de esa misma llamada si ya se pidió, también en una sesión anterior. Sin firma no sirve de nada."""
        for cid, registro in self._suyos():
            if (not self._caducada(registro) and registro.get("herramienta") == herramienta
                    and registro.get("huella") == huella):
                return cid
        return None

    def aprobar(self, cid: str, firma: bytes, firma_accion: dict | None = None) -> None:
        self._decidir(cid, "aprobada", firma, firma_accion)

    def cancelar(self, cid: str, firma: bytes) -> bool:
        """Borra la confirmación si la firma de «cancelada» es válida. Sin firma válida, no toca nada."""
        with self._bloquear():
            registro = self._pendiente_bloqueado(cid)
            if registro is None:
                return False
            herramienta, huella = self._herramienta_y_huella(registro)
            self._verificar(cid, herramienta, huella, self._expira_ms(registro), "cancelada", firma)
            self._borrar(cid)
            return True

    def consumir(self, cid: str, herramienta: str, huella: str) -> Consumo:
        """Reclama una confirmación para una llamada. Solo la primera reclamación prospera."""
        with self._bloquear():
            return self._consumir_bloqueado(cid, herramienta, huella)

    def _consumir_bloqueado(self, cid: str, herramienta: str, huella: str) -> Consumo:
        if not _id_valido(cid):
            return Consumo(EstadoConfirmacion.DESCONOCIDA)
        registro = self._leer(self._pendientes / f"{cid}.json")
        if registro is None:
            return Consumo(EstadoConfirmacion.DESCONOCIDA)
        if self._caducada(registro):
            self._borrar(cid)
            return Consumo(EstadoConfirmacion.CADUCADA)
        if registro.get("herramienta") != herramienta or registro.get("huella") != huella:
            return Consumo(EstadoConfirmacion.NO_COINCIDE)
        decision = self._leer(self._decisiones / f"{cid}.json")
        if decision is None:
            return Consumo(EstadoConfirmacion.PENDIENTE)
        # La firma se verifica contra la herramienta, la huella y la caducidad de la llamada real,
        # nunca contra `pendientes/<cid>.json`, que un proceso local puede reescribir.
        try:
            expira_ms = self._expira_ms(registro)
        except FirmaInvalida:
            self._borrar(cid)
            return Consumo(EstadoConfirmacion.INVALIDA)
        if not self._decision_valida(cid, decision, herramienta, huella, expira_ms):
            self._borrar(cid)
            return Consumo(EstadoConfirmacion.INVALIDA)
        # Registro durable de consumidos: aunque alguien reescriba el pendiente y la decisión con
        # el mismo cid, una aprobación ya usada no vuelve a ejecutarse. No basta solo con él (el
        # mismo proceso puede borrar el fichero), pero la caducidad firmada acota la repetición.
        if cid in self._consumidos_bloqueados():
            self._borrar(cid)
            return Consumo(EstadoConfirmacion.DESCONOCIDA)
        try:
            os.unlink(self._pendientes / f"{cid}.json")
        except FileNotFoundError:
            return Consumo(EstadoConfirmacion.DESCONOCIDA)
        self._anotar_consumido_bloqueado(cid, expira_ms)
        self._borrar_decision(cid)
        firma_accion = decision.get("firma_accion")
        return Consumo(EstadoConfirmacion.APROBADA, por=ORIGEN_APP,
                       firma_accion=firma_accion if firma_accion_valida(firma_accion) else None)

    def purgar_caducadas(self) -> None:
        with self._bloquear():
            self._purgar_caducadas_bloqueadas()

    def _purgar_caducadas_bloqueadas(self) -> None:
        for ruta in self._pendientes.glob("*.json"):
            registro = self._leer(ruta)
            if registro is None or self._caducada(registro):
                self._borrar(ruta.stem)

    # --- decisiones firmadas ---

    def _decidir(self, cid: str, decision: str, firma: bytes, firma_accion: dict | None) -> None:
        with self._bloquear():
            registro = self._pendiente_bloqueado(cid)
            if registro is None or self._caducada(registro):
                self._borrar(cid)
                raise KeyError(cid)
            # Al decidir solo hay el id: la herramienta, la huella y la caducidad salen del pendiente.
            # Si un proceso las cambió antes, la firma de lo que el usuario vio no verifica y se rechaza.
            herramienta, huella = self._herramienta_y_huella(registro)
            expira_ms = self._expira_ms(registro)
            self._verificar(cid, herramienta, huella, expira_ms, decision, firma)
            self._escribir(self._decisiones / f"{cid}.json",
                           {"id": cid, "decision": decision, "firma": firma.hex(),
                            **({"firma_accion": firma_accion} if firma_accion else {})})

    def _verificar(self, cid: str, herramienta: str, huella: str, expira_ms: int,
                   decision: str, firma: bytes) -> None:
        if (self._clave is None
                or not verificar(self._clave, mensaje_decision(cid, herramienta, huella, expira_ms,
                                                                decision), firma)):
            raise FirmaInvalida("la decisión no tiene una firma válida de la app")

    def _decision_valida(self, cid: str, decision: dict, herramienta: str, huella: str,
                         expira_ms: int) -> bool:
        try:
            firma = bytes.fromhex(str(decision.get("firma", "")))
        except ValueError:
            return False
        return (decision.get("decision") == "aprobada" and self._clave is not None
                and verificar(self._clave,
                              mensaje_decision(cid, herramienta, huella, expira_ms, "aprobada"),
                              firma))

    @staticmethod
    def _herramienta_y_huella(registro: dict) -> tuple[str, str]:
        """Los dos campos que firma la app. Un pendiente manipulado con tipos raros no verifica."""
        herramienta = registro.get("herramienta")
        huella = registro.get("huella")
        if not isinstance(herramienta, str) or not isinstance(huella, str):
            raise FirmaInvalida("la confirmación pendiente no es válida")
        return herramienta, huella

    @staticmethod
    def _expira_ms(registro: dict) -> int:
        """Caducidad firmada, en milisegundos enteros. Sin ella no hay nada que verificar."""
        valor = registro.get("expira_ms")
        if isinstance(valor, bool) or not isinstance(valor, int):
            raise FirmaInvalida("la confirmación pendiente no es válida")
        return valor

    def _caducada(self, registro: dict) -> bool:
        """True si venció la caducidad **firmada** (`expira_ms`), si no es un entero legible o si es de un futuro imposible.

        Es la única fuente de verdad: `expira_ms` viaja dentro del mensaje firmado, así que
        reescribir cualquier otro campo del pendiente no alarga la aprobación. Sin plazo legible,
        se trata como caducada (fallo cerrado). También si le queda más de lo que dura una recién
        pedida: se escribió con el reloj adelantado, y esperar a alcanzarla la dejaría aprobable
        horas o días y ocuparía entretanto el único hueco.
        """
        expira_ms = registro.get("expira_ms")
        if isinstance(expira_ms, bool) or not isinstance(expira_ms, int):
            return True
        queda_ms = expira_ms - int(self._ahora() * 1000)
        return not 0 <= queda_ms <= (self._caducidad + MARGEN_RELOJ_S) * 1000

    # --- almacenamiento privado ---

    @property
    def _pendientes(self) -> Path:
        return self._dir / "pendientes"

    @property
    def _decisiones(self) -> Path:
        return self._dir / "decisiones"

    @property
    def _consumidos(self) -> Path:
        return self._dir / "consumidos.json"

    def _consumidos_bloqueados(self) -> dict[str, int]:
        """Cids ya consumidos cuya caducidad sigue vigente, con su `expira_ms`.

        Los caducados se descartan: su pendiente ya no se puede usar y no hace falta conservarlos.
        Un `consumidos.json` que existe y no se puede leer falla cerrado (`LimiteSeguridad`): sin
        el registro no se puede demostrar que una aprobación no se usó ya. Si no existe, no hay
        nada consumido todavía.
        """
        try:
            texto = self._consumidos.read_text(encoding="utf-8")
        except FileNotFoundError:
            return {}
        except OSError as fallo:
            raise LimiteSeguridad(
                "No se pudo comprobar el registro de aprobaciones usadas; Brida no ejecutó la solicitud."
            ) from fallo
        try:
            datos = json.loads(texto)
        except ValueError as fallo:
            log.error("registro de consumidos ilegible en %s: %s", self._consumidos, fallo)
            raise LimiteSeguridad(
                "No se pudo comprobar el registro de aprobaciones usadas; Brida no ejecutó la solicitud."
            ) from fallo
        if not isinstance(datos, dict):
            log.error("registro de consumidos con forma inesperada en %s", self._consumidos)
            raise LimiteSeguridad(
                "No se pudo comprobar el registro de aprobaciones usadas; Brida no ejecutó la solicitud."
            )
        ahora_ms = int(self._ahora() * 1000)
        return {cid: valor for cid, valor in datos.items()
                if _id_valido(cid) and isinstance(valor, int) and not isinstance(valor, bool)
                and valor >= ahora_ms}

    def _anotar_consumido_bloqueado(self, cid: str, expira_ms: int) -> None:
        consumidos = self._consumidos_bloqueados()
        consumidos[cid] = expira_ms
        self._escribir_durable(self._consumidos, consumidos)

    def _asegurar_directorios(self) -> None:
        for carpeta in (self._dir, self._pendientes, self._decisiones):
            carpeta.mkdir(mode=0o700, parents=True, exist_ok=True)
            os.chmod(carpeta, 0o700)

    def _pendiente_bloqueado(self, cid: str) -> dict | None:
        if not _id_valido(cid):
            return None
        return self._leer(self._pendientes / f"{cid}.json")

    def _escribir(self, ruta: Path, datos: dict) -> None:
        self._asegurar_directorios()
        descriptor, temporal = tempfile.mkstemp(dir=ruta.parent, prefix=".", suffix=".tmp")
        try:
            with os.fdopen(descriptor, "w", encoding="utf-8") as fichero:
                json.dump(datos, fichero, ensure_ascii=False)
            os.replace(temporal, ruta)
        except BaseException:
            if os.path.exists(temporal):
                os.unlink(temporal)
            raise

    def _escribir_durable(self, ruta: Path, datos: dict) -> None:
        """Como `_escribir`, pero con `fsync` antes y después del reemplazo: sobrevive a un corte.

        El registro de consumidos no puede perderse entre dos procesos: si el cid no queda anotado,
        una aprobación ya usada podría repetirse con los ficheros recreados.
        """
        self._asegurar_directorios()
        descriptor, temporal = tempfile.mkstemp(dir=ruta.parent, prefix=".", suffix=".tmp")
        try:
            with os.fdopen(descriptor, "w", encoding="utf-8") as fichero:
                json.dump(datos, fichero, ensure_ascii=False)
                fichero.flush()
                os.fsync(fichero.fileno())
            os.replace(temporal, ruta)
            self._sincronizar_directorio(ruta.parent)
        except BaseException:
            if os.path.exists(temporal):
                os.unlink(temporal)
            raise

    @staticmethod
    def _sincronizar_directorio(carpeta: Path) -> None:
        try:
            descriptor = os.open(carpeta, os.O_RDONLY)
        except OSError:
            return
        try:
            os.fsync(descriptor)
        except OSError:
            pass
        finally:
            os.close(descriptor)

    @staticmethod
    def _leer(ruta: Path) -> dict | None:
        try:
            datos = json.loads(ruta.read_text(encoding="utf-8"))
        except (FileNotFoundError, ValueError):
            return None
        return datos if isinstance(datos, dict) else None

    def _borrar(self, cid: str) -> None:
        if not _id_valido(cid):
            return
        (self._pendientes / f"{cid}.json").unlink(missing_ok=True)
        self._borrar_decision(cid)

    def _borrar_decision(self, cid: str) -> None:
        (self._decisiones / f"{cid}.json").unlink(missing_ok=True)
