"""Disparador de reconciliación por evento y ocio, con lease propio y journal.

La pasada corre dentro de la llamada y publica su resultado en un estado durable con `fsync`, anunciado
con `al_cambiar` y `observar` (kqueue), sin sondeo. El lease lleva pid y token, se renueva mientras dura
la pasada y solo se libera el propio; el de un proceso muerto se reclama al instante. La coalescencia
usa reloj monotónico anclado y se mide desde el final de la pasada.
"""

from __future__ import annotations

import contextlib
import errno
import json
import os
import random
import select
import tempfile
import threading
import time

from . import util

DEDUP_S, LEASE_S, PODA_S = 30.0, 300.0, 3600.0
REINTENTO_INICIAL_S, REINTENTO_TOPE_S, REINTENTO_JITTER = 60.0, 3600.0, 0.1


def _num(valor) -> bool:
    return isinstance(valor, (int, float)) and not isinstance(valor, bool)


def _texto(valor) -> bool:
    return isinstance(valor, str)


_LEASE_OK = (("clave", _texto), ("token", _texto), ("desde", _num), ("hasta", _num))
_REGLAS = (
    ("lease", ("clave", "token", "pid", "desde", "hasta", "fase"), _LEASE_OK),
    ("pendiente", ("clave", "motivo", "fecha"), (("clave", _texto), ("motivo", _texto), ("fecha", _num))),
    ("ultima", ("motivo", "clave", "fecha", "aplicar", "estado", "error", "resumen"), (("fecha", _num),)),
    ("ancla", ("muro", "mono"), (("muro", _num), ("mono", _num))),
    ("reintento", ("fallos", "hasta"), (("fallos", lambda v: type(v) is int and 0 <= v <= 7),
                                        ("hasta", lambda v: _num(v) and 0 <= v < 1_000_000_000_000))),
)


class ErrorDisparador(ValueError):
    def __init__(self, codigo, detalle):
        super().__init__(f"{codigo}: {detalle}")
        self.codigo = codigo


_OK = ("ok", "completado", "al_dia", "lista")
_BASE = {"version": 1, "lease": None, "pendiente": None, "ultima": None, "ancla": None,
         "reintento": {"fallos": 0, "hasta": 0.0}}


def _es_reintento(motivo: str) -> bool:
    return motivo.split(":", 1)[0] == "reintento"


def _registrar_reintento(reintento: dict, t: float) -> dict:
    fallos = min(reintento["fallos"] + 1, 7)
    base = min(REINTENTO_TOPE_S, REINTENTO_INICIAL_S * 2 ** (fallos - 1))
    jitter = min(REINTENTO_JITTER, max(0.0, random.uniform(0.0, REINTENTO_JITTER)))
    espera = min(REINTENTO_TOPE_S, base * (1.0 + jitter))
    return {"fallos": fallos, "hasta": t + espera}


def _cargar(ruta: str) -> tuple[dict, bool]:
    try:
        with open(ruta, encoding="utf-8") as entrada:
            datos = json.load(entrada)
    except (OSError, ValueError, RecursionError) as fallo:
        return {**_BASE, "eventos": {}}, not isinstance(fallo, FileNotFoundError)
    if not isinstance(datos, dict) or datos.get("version") != 1:
        return {**_BASE, "eventos": {}}, True
    est, corrupto = {**_BASE, "eventos": {}}, False
    for nombre, claves, tipos in _REGLAS:
        valor = datos.get(nombre)
        if valor is None:
            continue
        if not isinstance(valor, dict) or any(not ok(valor.get(k)) for k, ok in tipos):
            corrupto = True
            continue
        est[nombre] = {k: valor.get(k) for k in claves}
    eventos = datos.get("eventos")
    if isinstance(eventos, dict):
        est["eventos"] = {k: v for k, v in eventos.items() if isinstance(k, str) and _num(v)}
        corrupto = corrupto or len(est["eventos"]) != len(eventos)
    elif eventos is not None:
        corrupto = True
    return est, corrupto


def estado(ruta: str) -> dict:
    """Estado público durable (lease, si sigue vivo, pendiente, última pasada y si el archivo estaba corrupto)."""
    est, corrupto = _cargar(ruta)
    en_curso = _lease_vivo(est, _reloj(est)[0]) is not None
    return {**{k: v for k, v in est.items() if k != "ancla"}, "corrupto": corrupto, "en_curso": en_curso}


def cursor(ruta: str) -> int:
    """Publicaciones acumuladas: la señal crece un byte con cada una."""
    try:
        return os.path.getsize(ruta + ".senal")
    except OSError:
        return 0


def _reloj(est: dict, reloj=None) -> tuple[float, float]:
    muro, mono = reloj() if reloj is not None else (time.time(), time.monotonic())
    ancla = est.get("ancla")
    if isinstance(ancla, dict) and float(mono) >= float(ancla["mono"]):
        return float(ancla["muro"]) + float(mono) - float(ancla["mono"]), float(mono)
    return float(muro), float(mono)


def _guardar(ruta: str, est: dict, t: float, mono: float) -> dict:
    est["ancla"] = {"muro": t, "mono": mono}
    carpeta = os.path.dirname(ruta) or "."
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    descriptor, temporal = tempfile.mkstemp(prefix=os.path.basename(ruta) + ".", suffix=".tmp", dir=carpeta)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as salida:
            salida.write(json.dumps(est, ensure_ascii=False, sort_keys=True) + "\n")
            salida.flush()
            os.fsync(salida.fileno())
        os.replace(temporal, ruta)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(temporal)
        raise
    descriptor = os.open(carpeta, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    except OSError as fallo:
        # Solo se tolera un sistema de archivos sin fsync de directorios; cualquier otro fallo se propaga.
        if fallo.errno not in (errno.EINVAL, errno.ENOTSUP):
            raise
    finally:
        os.close(descriptor)
    with open(ruta + ".senal", "ab") as senal:
        senal.write(b"\n")
    return {**{k: v for k, v in est.items() if k != "ancla"}, "corrupto": False}


def _avisar(al_cambiar, vista) -> None:
    if al_cambiar is not None:
        with contextlib.suppress(Exception):
            al_cambiar(vista)


def _lease_vivo(est: dict, t: float):
    lease = est.get("lease")
    pid = lease.get("pid") if isinstance(lease, dict) else None
    if isinstance(pid, bool) or not isinstance(pid, int) or pid <= 0:
        return None
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return None
    except PermissionError:
        pass
    return lease if 0 <= lease["hasta"] - t <= LEASE_S else None


def _duplicado(est: dict, clave: str, motivo: str, t: float, cadencia: float) -> bool:
    previo = est["eventos"].get(clave)
    if _num(previo) and 0 <= t - previo < DEDUP_S:
        return True
    ultima = est["ultima"]
    reciente = isinstance(ultima, dict) and ultima.get("error") is None and 0 <= t - ultima["fecha"] < cadencia
    return reciente and motivo != "reintento"


def _pasada(diario, clave, motivo, reconciliar, firmado):
    try:
        diario.anotar(f"reconciliacion:{clave}", "planificada", motivo=motivo)
    except Exception as fallo:
        return {"estado": "error"}, "journal", type(fallo).__name__, "fallo_reparable"
    try:
        resultado = reconciliar(aplicar=firmado)
        if not isinstance(resultado, dict):
            raise TypeError("reconciliar debe devolver un objeto")
    except Exception as fallo:  # noqa: BLE001 - la API publica el fallo; la app no se cae
        resultado, codigo, tipo = {"estado": "error"}, "reconciliacion", type(fallo).__name__
    else:
        codigo, tipo = None, None
        if resultado.get("aplicado") is True and not firmado:
            resultado, codigo, tipo = {"estado": "error"}, "contrato", "ResultadoIncoherente"
        elif resultado.get("estado") in _OK and not isinstance(resultado.get("aplicado"), bool):
            # Sin `aplicado` booleano no hay evidencia positiva de aplicación: nunca es `lista`.
            resultado, codigo, tipo = {"estado": "error"}, "contrato_incompleto", "ResultadoIncompleto"
    correcto = codigo is None and resultado.get("estado") in _OK
    if not correcto:
        final = "fallo_reparable"
    elif not firmado:
        final = "esperando_usuario"
    elif resultado["aplicado"] is True:
        final = "lista"
    else:
        final = "preparada"
    with contextlib.suppress(Exception):
        diario.anotar(f"reconciliacion:{clave}", final, motivo=motivo, datos={"aplicar": firmado})
    return resultado, codigo, tipo, final


class _Latido:
    def __init__(self, ruta, token, reloj=None):
        self.ruta, self.token, self.reloj = ruta, token, reloj
        self.parada = threading.Event()
        self.hilo = threading.Thread(target=self._latir, name="disparador-latido", daemon=True)
        self.hilo.start()

    def _latir(self) -> None:
        while not self.parada.wait(LEASE_S / 5):
            try:
                with util.cerrojo(self.ruta + ".lock"):
                    est, _ = _cargar(self.ruta)
                    lease = est.get("lease")
                    if isinstance(lease, dict) and lease.get("token") == self.token:
                        t, mono = _reloj(est, self.reloj)
                        lease["hasta"] = t + LEASE_S
                        _guardar(self.ruta, est, t, mono)
            except OSError:
                return


def _reciente(actual, clave, t):
    return isinstance(actual, dict) and (actual["clave"] == clave or 0 <= t - actual["fecha"] < DEDUP_S)


def disparar(
    ruta: str,
    motivo: str,
    *,
    ventana: str,
    ocioso: bool,
    reconciliar,
    firmado: bool = False,
    diario=None,
    evento=None,
    al_cambiar=None,
    reloj=None,
    cadencia: float = DEDUP_S,
) -> dict:
    """Ejecuta la pasada si toca y devuelve su resultado; la pasada corre dentro de esta llamada.

    `cadencia` limita las pasadas correctas. Los fallos usan su propia espera progresiva persistente.
    """
    if not isinstance(motivo, str) or motivo.split(":", 1)[0] not in ("apertura", "area", "ocio", "reintento"):
        raise ErrorDisparador("motivo", f"motivo no reconocido: {motivo[:60]!r}")
    if not isinstance(ventana, str) or not ventana.strip():
        raise ErrorDisparador("ventana", "falta la ventana que origina el evento")
    if not callable(reconciliar):
        raise ErrorDisparador("reconciliar", "falta la pasada de reconciliación")
    for nombre, valor in (("firmado", firmado), ("ocioso", ocioso)):
        if not isinstance(valor, bool):
            raise ErrorDisparador(nombre, f"{nombre} debe ser booleano; no se autoriza nada por verdad laxa")
    if diario is None:
        try:
            diario = Diario(ruta + ".journal.jsonl")
        except ImportError as fallo:
            raise ErrorDisparador("journal", "falta el módulo aprovision_journal") from fallo
    clave = f"{motivo}:{ventana}:{evento or ''}"
    token, vista, respuesta = os.urandom(8).hex(), None, None
    salida: dict = {}
    latido = None
    try:
        with util.cerrojo(ruta + ".lock"):
            est, _ = _cargar(ruta)
            t, mono = _reloj(est, reloj)
            lease, pendiente = _lease_vivo(est, t), est["pendiente"]
            if lease is not None:
                if clave != lease["clave"] and not _duplicado(est, clave, motivo, t, cadencia):
                    if not _reciente(est["pendiente"], clave, t):
                        est["pendiente"] = {"motivo": motivo, "clave": clave, "fecha": t}
                vista = _guardar(ruta, est, t, mono)
                pendiente_clave = (est["pendiente"] or {}).get("clave")
                respuesta = {"estado": "ocupado", "pendiente": pendiente_clave, "lease": lease["clave"]}
            elif ocioso is not True:
                if not _reciente(est["pendiente"], clave, t):
                    est["pendiente"] = {"motivo": motivo, "clave": clave, "fecha": t}
                vista = _guardar(ruta, est, t, mono)
                respuesta = {"estado": "aplazado", "pendiente": True, "motivo": "el equipo no está ocioso"}
            elif (not _es_reintento(motivo)
                  and not (pendiente and _es_reintento(pendiente["motivo"]))
                  and est["reintento"]["fallos"] > 0 and t < est["reintento"]["hasta"]):
                if not _reciente(est["pendiente"], clave, t):
                    est["pendiente"] = {"motivo": motivo, "clave": clave, "fecha": t}
                vista = _guardar(ruta, est, t, mono)
                respuesta = {"estado": "espera_progresiva", "pendiente": est["pendiente"] is not None,
                             "reintento": est["reintento"]["hasta"]}
            elif pendiente is None and _duplicado(est, clave, motivo, t, cadencia):
                respuesta = {"estado": "duplicado", "pendiente": False}
            else:
                if _es_reintento(motivo) or (pendiente and _es_reintento(pendiente["motivo"])):
                    est["reintento"] = {"fallos": 0, "hasta": 0.0}
                    if _es_reintento(motivo):
                        pendiente = None
                    est["pendiente"] = None if pendiente is None else est["pendiente"]
                clave, motivo = (pendiente["clave"], pendiente["motivo"]) if pendiente else (clave, motivo)
                est["lease"] = {"clave": clave, "token": token, "pid": os.getpid(), "desde": t}
                est["lease"].update(hasta=t + LEASE_S, fase="reconciliando")
                est["pendiente"] = None
                vista = _guardar(ruta, est, t, mono)
        _avisar(al_cambiar, vista)
        if respuesta is not None:
            return respuesta
        latido = _Latido(ruta, token, reloj)
        while True:
            resultado, codigo, tipo, final = _pasada(diario, clave, motivo, reconciliar, firmado)
            resumen = resultado.get("resumen") if isinstance(resultado.get("resumen"), dict) else {}
            salida = {"estado": resultado.get("estado", "error"), "aplicado": final == "lista", "resumen": resumen}
            salida["clave"] = clave
            if codigo is not None:
                salida["error"] = {"codigo": codigo, "tipo": tipo}
            with util.cerrojo(ruta + ".lock"):
                est, _ = _cargar(ruta)
                t_fin, mono = _reloj(est, reloj)
                est["eventos"][clave] = t_fin
                est["eventos"] = {k: v for k, v in est["eventos"].items() if 0 <= t_fin - v < PODA_S}
                est["ultima"] = {"motivo": motivo, "clave": clave, "fecha": t_fin, "aplicar": final == "lista"}
                est["ultima"].update(estado=salida["estado"], error=codigo, resumen=resumen)
                est["reintento"] = (_registrar_reintento(est["reintento"], t_fin)
                                     if final == "fallo_reparable" else {"fallos": 0, "hasta": 0.0})
                propio = isinstance(est["lease"], dict) and est["lease"].get("token") == token
                siguiente = est["pendiente"] if propio else None
                if propio:
                    if final == "fallo_reparable" and siguiente is not None and not _es_reintento(siguiente["motivo"]):
                        est["lease"] = None
                        siguiente = None
                    else:
                        if siguiente is not None and _es_reintento(siguiente["motivo"]):
                            est["reintento"] = {"fallos": 0, "hasta": 0.0}
                        est["pendiente"] = None
                        est["lease"] = None if siguiente is None else {**est["lease"], "clave": siguiente["clave"]}
                    if siguiente is not None:
                        est["lease"].update(desde=t_fin, hasta=t_fin + LEASE_S, fase="reconciliando")
                vista = _guardar(ruta, est, t_fin, mono)
            _avisar(al_cambiar, vista)
            if siguiente is None:
                break
            clave, motivo = siguiente["clave"], siguiente["motivo"]
    finally:
        if latido is not None:
            latido.parada.set()
            latido.hilo.join(LEASE_S / 5 + 1)
        with contextlib.suppress(OSError):
            with util.cerrojo(ruta + ".lock"):
                est, _ = _cargar(ruta)
                if isinstance(est["lease"], dict) and est["lease"].get("token") == token:
                    est["lease"] = None
                    t, mono = _reloj(est, reloj)
                    _guardar(ruta, est, t, mono)
    return salida


def observar(ruta: str, *, tiempo: float = 30.0, desde: int | None = None):
    """Espera una publicación (kqueue); con `desde`, no espera si ya hubo alguna posterior a ese cursor."""
    if not hasattr(select, "kqueue") or not hasattr(os, "O_EVTONLY"):
        raise ErrorDisparador("plataforma", "esta plataforma no notifica cambios de archivo")
    senal = ruta + ".senal"
    os.close(os.open(senal, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600))
    cola, descriptor = select.kqueue(), os.open(senal, os.O_EVTONLY)
    try:
        marcas = select.KQ_NOTE_WRITE | select.KQ_NOTE_DELETE | select.KQ_NOTE_RENAME
        evento = select.kevent(descriptor, filter=select.KQ_FILTER_VNODE, flags=select.KQ_EV_ADD, fflags=marcas)
        cola.control([evento], 0, 0)
        # Con el filtro ya registrado, una publicación anterior a él se ve por el tamaño: no se pierde ninguna.
        atrasado = desde is not None and os.fstat(descriptor).st_size != desde
        listos = atrasado or cola.control(None, 1, max(0.0, float(tiempo)))
    finally:
        os.close(descriptor)
        cola.close()
    return estado(ruta) if listos else None


class Diario:
    def __init__(self, ruta: str):
        from . import aprovision_journal

        self.ruta, self.journal = ruta, aprovision_journal

    def anotar(self, elemento: str, nuevo: str, *, motivo=None, datos=None):
        # `de` se deriva bajo el cerrojo del journal: leerlo aquí fuera abría una carrera entre procesos.
        return self.journal.registrar_cambio(self.ruta, elemento, nuevo, motivo=motivo, datos=datos or {})
