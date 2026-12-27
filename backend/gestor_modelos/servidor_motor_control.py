"""Arranque, parada y reinicio de los servidores de motor por instancia.

Verbos (`servidor-motor …`, despachados desde `modelos-control`):
- `estado --json`: lectura. Una entrada por instancia con su etiqueta de servicio, puerto, si está en
  marcha, su motor activo y las peticiones en vuelo. No cambia nada.
- `preparar <accion> <instancia> --json`: `accion` es `arrancar`, `parar` o `reiniciar`. No cambia nada:
  devuelve el resumen exacto que la persona debe ver y una huella de ese resumen.
- `confirmar --json-stdin` `{version_contrato, accion, instancia, huella, forzar}`: actúa solo si la
  huella coincide con la de `preparar`. Si hay peticiones en vuelo, solo actúa con `forzar: true` (la
  app lo pide tras mostrar el número de peticiones que se cortarían). Todo `confirmar` se resuelve bajo
  un cerrojo por instancia: dos confirmaciones concurrentes no pueden pisarse ni dejar un motor huérfano.

La huella es una guarda de integridad (que se ejecute lo que se mostró), no un consentimiento: el
consentimiento es el clic de la persona en la app.

Parar un servidor real usa la misma vía intencionada que `mcode-servidor --parar`: deja la marca de
parada ANTES del TERM, así el gestor sale con 0 y launchd no lo relanza (`KeepAlive
{SuccessfulExit: false}`). No se repite esa lógica aquí. Reiniciar es parar así y volver a arrancar con
`kickstart`; si el agente quedó descargado, se carga con `bootstrap` antes.

La instancia `simulado` existe solo en pruebas aisladas (`GESTOR_PRUEBA`): arranca el motor de prueba
de `mcode-servidor --motor-simulado`. Nunca toca un servicio real de launchd, y en pruebas la lista de
instancias es SOLO la simulada: el panel no puede actuar sobre los servicios del usuario.

Los efectos del sistema (launchd, procesos, HTTP) salen por funciones de este módulo para que las
pruebas las sustituyan: ninguna prueba arranca ni para un servicio real.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import signal
import subprocess
import sys
import time
import urllib.request
from contextlib import contextmanager

from . import ajustes_motores as ajustes
from . import logs_servidor
from . import puertos_prueba
from . import rutas, util

VERSION_CONTRATO = 1
ACCIONES = ("arrancar", "parar", "reiniciar")
INSTANCIA_SIMULADA = "simulado"
# Tarea de launchd de cada instancia de mcode-servidor; `rutas.etiqueta_servicio` da la etiqueta instalada.
SERVICIOS = {"mcode": "mcode-servidor", "omp": "omp-modelos", "gentle-shell": "gentle-shell-modelos",
             "programar": "programar-modelos", "dsh": "dsh-modelos", "studio": "studio-modelos"}
# Nombre visible de la instancia de prueba; las reales las nombra `estado.nombre_harness`.
NOMBRES_FIJOS = {INSTANCIA_SIMULADA: "Motor de prueba"}
# Presupuesto de reloj de cada `confirmar`: la parada, el arranque y las sondas comparten ese tiempo, así
# `reiniciar` no suma las esperas de sus fases. Queda por debajo de los 40 s del plazo del runner.
PRESUPUESTO_CONFIRMAR_S = 30.0
# Esperas máximas de cada fase; el presupuesto anterior les pone techo en conjunto.
ESPERA_ARRANQUE_S = 25
ESPERA_PARADA_S = 10
TIMEOUT_SALUD_S = 1.0
TIMEOUT_PARADA_S = 10
TIMEOUT_LAUNCHCTL_S = 20
# Hijo del motor de prueba que arrancó ESTE proceso, para recogerlo al pararlo (nunca queda zombi).
_PROCESO_SIMULADO: subprocess.Popen | None = None


class _Plazo:
    """Reloj de una orden: cada fase recibe solo el tiempo que le queda del presupuesto."""

    def __init__(self, segundos: float) -> None:
        self._limite = time.monotonic() + segundos

    def restante(self) -> float:
        return max(0.0, self._limite - time.monotonic())


class _Ocupado(Exception):
    """El cerrojo de la instancia no quedó libre dentro del plazo de la orden."""


# --- Efectos del sistema: sustituibles en pruebas --------------------------------------------------------

def _uid() -> int:
    return os.getuid()


def _launchctl(plazo: _Plazo, *args: str) -> int:
    try:
        tiempo = max(0.1, min(TIMEOUT_LAUNCHCTL_S, plazo.restante()))
        # Sin ruta absoluta: como el resto del backend, se resuelve por PATH y las pruebas
        # inyectan su launchctl falso sin tocar el del sistema.
        return subprocess.run(["launchctl", *args], capture_output=True, timeout=tiempo,
                              check=False).returncode
    except (OSError, subprocess.SubprocessError):
        return 1


def _salud(puerto: int) -> dict | None:
    """Respuesta de `/health` del gestor o del motor, o None si no responde."""
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{puerto}/health", timeout=TIMEOUT_SALUD_S) as r:
            datos = json.loads(r.read(64 * 1024).decode("utf-8", "replace"))
            return datos if isinstance(datos, dict) else None
    except (OSError, ValueError):
        return None


def puertos_simulados() -> range:
    """Bloque de puertos de la suite en curso (puertos_prueba.rango()): 8890-8899 si no hay suite."""
    return puertos_prueba.rango()


def _salud_gracia_simulada(datos: dict):
    """Respuesta de `/health` de ESTE motor, o None.

    El motor simulado solo existe dentro de su propia sandbox; su identidad la da el PID que ese
    sandbox guardó (validado con `ps`), nunca la respuesta de cualquier servidor en el mismo
    puerto. Sin PID vivo no hay motor de esta instancia, por puntual que responda el puerto.
    """
    if not datos["simulada"]:
        return _salud(datos["puerto"])
    if _pid_simulado() is None:
        return None
    return _salud(datos["puerto"])


def _puerto_simulado() -> int:
    """Puerto del motor de prueba, validado: un valor raro no puede romper `estado` en silencio."""
    crudo = os.environ.get("GESTOR_SIMULADO_PUERTO")
    if crudo is None or not crudo.strip():
        return puertos_simulados()[-1]
    try:
        puerto = int(crudo)
    except ValueError:
        raise ValueError(f"GESTOR_SIMULADO_PUERTO no es un número: {crudo!r}") from None
    bloque = puertos_simulados()
    if puerto not in bloque:
        raise ValueError(f"GESTOR_SIMULADO_PUERTO debe estar entre {bloque.start} y {bloque.stop - 1} "
                         "(el bloque de puertos de la suite)")
    return puerto


def _ejecutable_simulado() -> str:
    elegido = os.environ.get("GESTOR_SERVIDOR_SIMULADO_BIN")
    return elegido or rutas.orden_propia("mcode-servidor")


def _ruta_pid_simulado() -> str:
    return rutas.estado("servidor-simulado.pid")


def _linea_de_proceso(pid: int) -> str:
    # Sin código de retorno: un PID muerto hace que `ps` no imprima nada, y eso ya devuelve "".
    from . import procesos
    return procesos.orden_de(pid)


def _pid_simulado() -> int | None:
    """PID del motor de prueba vivo según su archivo, solo si el proceso sigue siendo ese motor.

    La marca en la línea de órdenes (`--motor-simulado`) evita señalar a un proceso ajeno si el
    sistema reutilizó el PID.
    """
    try:
        with open(_ruta_pid_simulado(), encoding="utf-8") as fh:
            pid = int(fh.read().strip())
    except (OSError, ValueError):
        return None
    if pid <= 0 or "--motor-simulado" not in _linea_de_proceso(pid):
        return None
    return pid


def _escribir_pid(ruta: str, pid: int) -> None:
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    momentaneo = ruta + ".tmp"
    with open(momentaneo, "w", encoding="utf-8") as fh:
        fh.write(str(pid))
    os.replace(momentaneo, ruta)


def _esperar_muerte(pid: int, proceso: subprocess.Popen | None, segundos: float) -> bool:
    """True cuando el proceso ya no existe; si es hijo propio, además quedó recogido."""
    limite = time.monotonic() + max(0.0, segundos)
    while True:
        if proceso is not None:
            if proceso.poll() is not None:
                return True
        else:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return True
            except PermissionError:
                return False
        restante = limite - time.monotonic()
        if restante <= 0:
            return False
        time.sleep(min(0.05, restante))


def _terminar_proceso(proceso: subprocess.Popen, gracia: float) -> bool:
    """Termina un hijo propio y lo recoge: primero con SIGTERM y, si no muere, con SIGKILL."""
    if proceso.poll() is not None:
        return True
    try:
        proceso.terminate()
    except OSError:
        pass
    if _esperar_muerte(proceso.pid, proceso, gracia):
        return True
    try:
        proceso.kill()
    except OSError:
        pass
    return _esperar_muerte(proceso.pid, proceso, 5.0)


def _olvidar_pid_simulado(pid: int | None = None) -> None:
    """Retira el archivo de PID si es de `pid` (o si no se indica ninguno)."""
    ruta = _ruta_pid_simulado()
    if pid is not None:
        try:
            with open(ruta, encoding="utf-8") as fh:
                guardado = int(fh.read().strip())
        except ValueError:
            guardado = None
        except OSError:
            return
        if guardado is not None and guardado != pid:
            return
    try:
        os.unlink(ruta)
    except OSError:
        pass


def _lanzar_simulado(puerto: int, plazo: _Plazo, entorno: dict | None = None) -> str | None:
    """Arranca el motor de prueba y espera a que responda. None si está, o el motivo del fallo.

    Rechaza arrancar un segundo motor sobre uno vivo (no se sobrescribe un PID vivo), anota su PID
    en cuanto existe para que la limpieza siempre lo encuentre y no deja un archivo de PID mentiroso
    si el proceso muere o no llega a enlazar el puerto.
    """
    global _PROCESO_SIMULADO
    if _pid_simulado() is not None or (_PROCESO_SIMULADO is not None and _PROCESO_SIMULADO.poll() is None):
        _parar_simulado(plazo)
        if _pid_simulado() is not None or (_PROCESO_SIMULADO is not None and _PROCESO_SIMULADO.poll() is None):
            return "el motor de prueba anterior sigue en marcha y no se pudo parar"
    try:
        # Lo que escriba queda en un archivo: si no llega a responder, dice en qué se quedó.
        salida_errores = rutas.estado("servidor-simulado.err")
        os.makedirs(os.path.dirname(salida_errores), exist_ok=True)
        with open(salida_errores, "wb") as errores:
            proceso = subprocess.Popen(
                [sys.executable or "python3", _ejecutable_simulado(), "--motor-simulado", "--puerto", str(puerto)],
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=errores,
                env={**os.environ, "PYTHONFAULTHANDLER": "1", **(entorno or {})},
                start_new_session=True, close_fds=True,
            )
    except OSError:
        return "no se encontró el motor de prueba; revisa la instalación del gestor"
    _PROCESO_SIMULADO = proceso
    _escribir_pid(_ruta_pid_simulado(), proceso.pid)
    limite = time.monotonic() + min(ESPERA_ARRANQUE_S, plazo.restante())
    while True:
        if proceso.poll() is not None:
            _PROCESO_SIMULADO = None
            _olvidar_pid_simulado(proceso.pid)
            return f"el motor de prueba se cerró al arrancar (el puerto {puerto} puede estar ocupado)"
        if _salud(puerto) is not None:
            return None
        restante = limite - time.monotonic()
        if restante <= 0:
            break
        time.sleep(min(0.25, restante))
    # Con PYTHONFAULTHANDLER, esta señal lo cierra y deja escrito por dónde iba.
    proceso.send_signal(signal.SIGABRT)
    _terminar_proceso(proceso, max(0.5, min(2.0, plazo.restante())))
    if proceso.poll() is not None:
        _PROCESO_SIMULADO = None
        _olvidar_pid_simulado(proceso.pid)
    return f"el motor de prueba no respondió en el puerto {puerto}"


def _parar_simulado(plazo: _Plazo | None = None) -> None:
    """Para el motor de prueba y espera a que de verdad termine antes de retirar su archivo de PID.

    Si no muere dentro del plazo, insiste con SIGKILL. El archivo de PID solo se retira cuando el
    proceso ya no existe, así que un motor lento bajo carga no queda encendido sin dueño visible.
    """
    global _PROCESO_SIMULADO
    pid = _pid_simulado()
    proceso = None
    if pid is None and _PROCESO_SIMULADO is not None and _PROCESO_SIMULADO.poll() is None:
        # Hijo propio vivo cuyo archivo de PID falta o no coincide: también se para.
        pid = _PROCESO_SIMULADO.pid
        proceso = _PROCESO_SIMULADO
    elif pid is not None and _PROCESO_SIMULADO is not None and _PROCESO_SIMULADO.pid == pid:
        proceso = _PROCESO_SIMULADO
    if pid is None:
        if _PROCESO_SIMULADO is not None and _PROCESO_SIMULADO.poll() is not None:
            _PROCESO_SIMULADO = None
        _olvidar_pid_simulado()
        return
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        pass
    gracia = ESPERA_PARADA_S if plazo is None else min(ESPERA_PARADA_S, plazo.restante())
    if not _esperar_muerte(pid, proceso, gracia):
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
        if not _esperar_muerte(pid, proceso, 5.0):
            return   # sigue vivo: se conserva el archivo de PID para que la limpieza lo señale
    if proceso is not None:
        _PROCESO_SIMULADO = None
    _olvidar_pid_simulado(pid)


# --- Instancias ------------------------------------------------------------------------------------------

def _nombre(nombre: str) -> str:
    if nombre in NOMBRES_FIJOS:
        return NOMBRES_FIJOS[nombre]
    from .estado import nombre_harness
    return nombre_harness(nombre)


def _etiqueta(instancia: str) -> str | None:
    return rutas.etiqueta_servicio(SERVICIOS[instancia]) if instancia in SERVICIOS else None


def _instancias() -> dict[str, dict]:
    """Instancias controlables.

    En pruebas aisladas solo existe la simulada: el panel nunca puede parar ni reiniciar un servicio
    real del usuario. En uso normal son las del registro del gestor (solo lectura).
    """
    if rutas.aislado():
        return {INSTANCIA_SIMULADA: {"puerto": _puerto_simulado(), "etiqueta": None, "simulada": True}}
    from .estado import instancias as registradas
    res: dict[str, dict] = {}
    for nombre, (puerto, _backend) in registradas().items():
        res[nombre] = {"puerto": puerto, "etiqueta": _etiqueta(nombre), "simulada": False}
    return res


def _resumen(nombre: str, datos: dict) -> dict:
    salud = _salud_gracia_simulada(datos)
    activa = salud is not None
    return {
        "instancia": nombre,
        "nombre": _nombre(nombre),
        "puerto": datos["puerto"],
        "servicio": datos["etiqueta"],
        "simulada": datos["simulada"],
        "activa": activa,
        "motor": (salud or {}).get("motor") if activa else None,
        "salud_mtplx": (salud or {}).get("salud_mtplx") if activa else None,
        "en_vuelo": int((salud or {}).get("en_vuelo") or 0) if activa else 0,
        "version": (salud or {}).get("version") if activa else None,
        "efectivo": (_efectivo(salud) or _efectivo_guardado(nombre)) if activa else None,
    }


def _efectivo(salud: dict | None) -> dict | None:
    """Lo que el proceso publica de su configuración; None si el motor no lo publica."""
    if not isinstance(salud, dict):
        return None
    claves = ("contexto", "paralelismo", "ttl_s")
    valores = {c: salud.get(c) for c in claves if isinstance(salud.get(c), int)}
    if isinstance(salud.get("contexto_aviso"), str) and salud["contexto_aviso"]:
        valores["contexto_aviso"] = salud["contexto_aviso"]
    return valores or None


def _efectivo_guardado(instancia: str) -> dict | None:
    """Lo que el motor real guardó al arrancar, para la ficha aunque su /health no lo publique."""
    try:
        with open(rutas.estado(f"efectivo-{instancia}.json"), encoding="utf-8") as fh:
            datos = json.load(fh)
        if not isinstance(datos, dict):
            return None
        limpio = {k: datos.get(k) for k in ("contexto", "paralelismo", "ttl_s")
                  if isinstance(datos.get(k), int)}
        if isinstance(datos.get("contexto_aviso"), str) and datos["contexto_aviso"]:
            limpio["contexto_aviso"] = datos["contexto_aviso"]
        return limpio or None
    except (OSError, ValueError):
        return None


def _huella(accion: str, nombre: str, resumen: dict) -> str:
    base = {"accion": accion, "instancia": nombre, "activa": resumen["activa"],
            "en_vuelo": resumen["en_vuelo"], "puerto": resumen["puerto"]}
    return hashlib.sha256(json.dumps(base, sort_keys=True).encode("utf-8")).hexdigest()


def _cerrojo(nombre: str, plazo: _Plazo | None = None):
    """Cerrojo exclusivo por instancia: comprobar y actuar son una sola sección crítica."""
    # El cerrojo vive junto al estado compartido, que se resuelve SIEMPRE con `rutas.estado()` (en pruebas lo
    # redirige al sandbox aislado). No se deriva de la configuración de discos: así el cerrojo y el estado que
    # protege nunca quedan en sitios distintos cuando cambian las raíces.
    nombre_archivo = "servidor-motor-" + re.sub(r"[^a-z0-9_-]", "-", nombre.lower()) + ".lock"
    if not rutas.aislado():
        rutas.exigir_nvme()   # los servidores de motor sirven modelos del volumen: sin él no hay nada que cerrar
    ruta = rutas.estado(nombre_archivo)
    return _cerrojo_en(ruta, plazo or _Plazo(PRESUPUESTO_CONFIRMAR_S))


@contextmanager
def _cerrojo_en(ruta: str, plazo: _Plazo):
    with util.cerrojo(ruta, no_bloqueante=True, plazo_s=plazo.restante()) as cerrojo:
        if not cerrojo.adquirido:
            raise _Ocupado() from None
        yield


# --- Efectos por instancia -------------------------------------------------------------------------------

def _esperar(puerto: int, en_marcha: bool, segundos: float, plazo: _Plazo) -> bool:
    limite = time.monotonic() + min(segundos, plazo.restante())
    while True:
        if (_salud(puerto) is not None) == en_marcha:
            return True
        restante = limite - time.monotonic()
        if restante <= 0:
            return False
        time.sleep(min(0.5, restante))


def _plist_agente(etiqueta: str) -> str:
    return os.path.join(os.path.expanduser("~"), "Library", "LaunchAgents", etiqueta + ".plist")


def _pedir_parada(nombre: str, plazo: _Plazo) -> None:
    """Para por la vía intencionada del gestor: `mcode-servidor --instancia X --parar`.

    Esa orden deja la marca `.parada` antes del TERM, y el gestor sale con 0; sin marca, un TERM sale
    con 143 y launchd lo relanza. No se reimplementa aquí.
    """
    ruta = rutas.orden_propia("mcode-servidor")
    if not os.path.isfile(ruta):
        return
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    try:
        subprocess.run([*lanzador, ruta, "--instancia", nombre, "--parar"], capture_output=True,
                       timeout=max(0.1, min(TIMEOUT_PARADA_S, plazo.restante())), check=False)
    except (OSError, subprocess.SubprocessError):
        pass


def _arrancar(nombre: str, datos: dict, plazo: _Plazo) -> str | None:
    """Arranca la instancia. None si quedó en marcha, o el motivo visible del fallo."""
    puerto = datos["puerto"]
    if datos["simulada"]:
        motivo = _lanzar_simulado(puerto, plazo, _entorno_simulado(nombre, datos))
        if motivo is not None:
            return motivo
        return None if _esperar(puerto, True, ESPERA_ARRANQUE_S, plazo) else \
            f"el motor de prueba no respondió en el puerto {puerto}"
    etiqueta = datos["etiqueta"]
    if not etiqueta:
        return "la instancia no tiene un servicio de launchd que arrancar"
    dominio = f"gui/{_uid()}/{etiqueta}"
    try:
        # El cerrojo del servicio cubre todo el arranque, desde el primer launchctl hasta el
        # final de la espera: el sincronizador no le hace bootout mientras está arrancando,
        # venga el arranque del gestor o del menú.
        with rutas.cerrojo_servicio(etiqueta, plazo=rutas.CERROJO_ARRANQUE_S):
            if _launchctl(plazo, "kickstart", dominio) != 0:
                plist = _plist_agente(etiqueta)
                if not (os.path.isfile(plist)
                        and _launchctl(plazo, "bootstrap", f"gui/{_uid()}", plist) == 0
                        and _launchctl(plazo, "kickstart", dominio) == 0):
                    return "launchd no pudo arrancar el servicio"
            # launchd aceptó el arranque: la parada deliberada queda olvidada antes de la
            # espera. Si el puerto tarda en responder, la marca ya se fue y la
            # autorreparación puede volver a reparar el servicio.
            rutas.olvidar_parada_deliberada(etiqueta)
            if not _esperar(puerto, True, ESPERA_ARRANQUE_S, plazo):
                return f"el servidor no respondió en el puerto {puerto} tras arrancarlo"
    except rutas.ServicioEnCurso:
        return (f"el servicio {etiqueta} está arrancándose o recargándose en otro proceso; "
                "espera y vuelve a intentarlo")
    return None


def _parar(nombre: str, datos: dict, plazo: _Plazo) -> str | None:
    """Para la instancia. None si quedó parada, o el motivo visible del fallo.

    La parada no se marca aquí: quien la pide marca la parada deliberada, así un reinicio
    o una conmutación con arranque fallido no la dejan puesta.
    """
    puerto = datos["puerto"]
    if datos["simulada"]:
        _parar_simulado(plazo)
        return None if _esperar(puerto, False, ESPERA_PARADA_S, plazo) else \
            f"el motor de prueba sigue respondiendo en el puerto {puerto}"
    etiqueta = datos["etiqueta"]
    if not etiqueta:
        return "la instancia no tiene un servicio de launchd que parar"
    _pedir_parada(nombre, plazo)
    if _esperar(puerto, False, ESPERA_PARADA_S, plazo):
        return None
    # No cedió por la vía intencionada: descargar el agente es la única parada que launchd no relanza.
    if _launchctl(plazo, "bootout", f"gui/{_uid()}/{etiqueta}") != 0:
        return "launchd no pudo parar el servicio"
    if not _esperar(puerto, False, ESPERA_PARADA_S, plazo):
        return f"el servidor sigue respondiendo en el puerto {puerto}"
    return None


# --- Respuestas ------------------------------------------------------------------------------------------

def _salida(estado: str, **campos) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "estado": estado, "error": None}
    base.update(campos)
    return base


def _error(codigo: str, mensaje: str, **campos) -> dict:
    return _salida("error", error={"codigo": codigo, "mensaje": mensaje}, **campos)


def _leer_stdin(stdin) -> dict | None:
    try:
        datos = json.loads((stdin.read() if stdin is not None else "") or "{}")
    except (OSError, ValueError):
        return None
    return datos if isinstance(datos, dict) else None


# --- Órdenes ---------------------------------------------------------------------------------------------

def estado() -> dict:
    try:
        instancias = _instancias()
    except ValueError as fallo:
        return _error("puerto", str(fallo))
    filas = []
    for nombre, datos in sorted(instancias.items()):
        try:
            filas.append(_resumen(nombre, _datos_con_ajustes(nombre, datos)))
        except ajustes.EstadoAjustesInvalido as fallo:
            return _error("estado", str(fallo))
    return _salida("ok", instancias=filas)


def _datos_de(nombre: str) -> dict | None:
    """Datos de la instancia, o None si no existe o no tiene servicio que controlar."""
    datos = _instancias().get(nombre)
    if datos is None or (not datos["simulada"] and not datos["etiqueta"]):
        return None
    return _datos_con_ajustes(nombre, datos)


def preparar(accion: str, nombre: str) -> dict:
    if accion not in ACCIONES:
        return _error("orden", "acción no válida: arrancar, parar o reiniciar")
    try:
        datos = _datos_de(nombre)
    except ValueError as fallo:
        return _error("puerto", str(fallo))
    if datos is None:
        return _error("instancia", f"instancia desconocida o sin servicio: {nombre}")
    resumen = _resumen(nombre, datos)
    return _salida("ok", preparacion={**resumen, "accion": accion,
                                      "huella": _huella(accion, nombre, resumen)})


def confirmar(entrada: dict) -> dict:
    if entrada.get("version_contrato") != VERSION_CONTRATO:
        return _error("contrato", "la confirmación no trae version_contrato: 1")
    accion, nombre = entrada.get("accion"), entrada.get("instancia")
    if accion not in ACCIONES or not isinstance(nombre, str):
        return _error("orden", "faltan la acción o la instancia")
    try:
        datos = _datos_de(nombre)
    except ValueError as fallo:
        return _error("puerto", str(fallo))
    if datos is None:
        return _error("instancia", f"instancia desconocida o sin servicio: {nombre}")
    plazo = _Plazo(PRESUPUESTO_CONFIRMAR_S)
    try:
        with _cerrojo(nombre, plazo):
            return _actuar(entrada, nombre, datos, plazo)
    except _Ocupado:
        return _error("ocupado", "otra acción sobre este servidor sigue en curso; espera y vuelve a intentarlo")


def _actuar(entrada: dict, nombre: str, datos: dict, plazo: _Plazo) -> dict:
    """Comprueba la huella y actúa. Se llama bajo el cerrojo de la instancia."""
    accion = entrada["accion"]
    # Bajo el cerrojo el estado puede haber cambiado por otra confirmación: se vuelve a leer.
    datos = _datos_de(nombre) or datos
    resumen = _resumen(nombre, datos)
    if entrada.get("huella") != _huella(accion, nombre, resumen):
        return _error("huella", "el estado cambió desde que se preparó: vuelve a preparar la acción")
    if resumen["en_vuelo"] > 0 and entrada.get("forzar") is not True:
        return _error("en_vuelo", f"hay {resumen['en_vuelo']} peticiones en curso que se cortarían",
                      resultado={**resumen, "accion": accion})

    antes = resumen["activa"]
    if (accion == "arrancar" and antes) or (accion == "parar" and not antes):
        return _salida("ok", resultado={**resumen, "accion": accion, "cambio": False})
    if accion in ("parar", "reiniciar") and antes:
        motivo = _parar(nombre, datos, plazo)
        if motivo is not None:
            return _error("parada", motivo, resultado={**resumen, "accion": accion})
        # La parada explícita del usuario queda marcada: `_parar` no la marca, para que un
        # reinicio o una conmutación con arranque fallido no dejen una marca que la
        # autorreparación no debería tener.
        if accion == "parar" and datos["etiqueta"]:
            try:
                rutas.marcar_parada_deliberada(datos["etiqueta"])
            except rutas.MarcasIlegibles as fallo:
                return _error("parada", f"el servicio se paró, pero no se pudo guardar la marca de parada deliberada: {fallo}",
                              resultado={**resumen, "accion": accion})
    if accion in ("arrancar", "reiniciar"):
        motivo = _arrancar(nombre, datos, plazo)
        if motivo is not None:
            return _error("arranque", motivo, resultado={**resumen, "accion": accion})
    despues = _resumen(nombre, datos)
    return _salida("ok", resultado={**despues, "accion": accion, "cambio": True})


# --- Ficha, versiones, ajustes, autoarranque y registro por instancia ------------------------------


def _datos_con_ajustes(nombre: str, datos: dict) -> dict:
    """El puerto guardado manda en el motor de prueba; las instancias reales conservan el suyo.

    Si el proceso sigue escuchando en el puerto anterior (acaba de guardarse otro), se conserva
    el anterior para poder pararlo; al arrancar de nuevo se aplica el guardado.
    """
    if not datos["simulada"]:
        return datos
    base = int(datos["puerto"])
    try:
        limites = ajustes.limites(simulada=True, motor=None, puerto_actual=base)
        guardados = ajustes.ajustes_de(nombre, puerto_actual=base, limites_motor=limites)
    except ajustes.AjustesInvalidos:
        return datos
    elegido = int(guardados["puerto"])
    if elegido != base and _salud(base) is None:
        return {**datos, "puerto": elegido}
    return datos


def _limites_de(nombre: str, datos: dict, motor: str | None) -> dict:
    return ajustes.limites(simulada=bool(datos["simulada"]), motor=motor,
                           puerto_actual=int(datos["puerto"]))


def _ajustes_de(nombre: str, datos: dict, motor: str | None) -> dict:
    return ajustes.ajustes_de(nombre, puerto_actual=int(datos["puerto"]),
                              limites_motor=_limites_de(nombre, datos, motor))


def _version_simulada(nombre: str) -> str:
    return ajustes.versiones(nombre, simulada=True, motor=None)["version_activa"] or "1.0.0"


def _entorno_simulado(nombre: str, datos: dict) -> dict:
    """Lo que el motor de prueba publica en `/health`: versión, contexto, paralelismo y TTL reales."""
    actuales = _ajustes_de(nombre, datos, None)
    entorno = {
        "GESTOR_SIMULADO_VERSION": _version_simulada(nombre),
        "GESTOR_SIMULADO_PARALELISMO": str(actuales["paralelismo"]),
        "GESTOR_SIMULADO_TTL": str(actuales["ttl_s"]),
        "GESTOR_SIMULADO_LOG": ajustes.ruta_log(nombre) or "",
    }
    if actuales["contexto"] > 0:
        entorno["GESTOR_SIMULADO_CONTEXTO"] = str(actuales["contexto"])
    return entorno


def _ficha_de(nombre: str, datos: dict) -> dict:
    resumen = _resumen(nombre, datos)
    motor = resumen["motor"]
    versiones = ajustes.versiones(nombre, simulada=bool(datos["simulada"]), motor=motor)
    return {
        "instancia": nombre,
        "nombre": resumen["nombre"],
        "puerto": resumen["puerto"],
        "servicio": resumen["servicio"],
        "simulada": resumen["simulada"],
        "activa": resumen["activa"],
        "motor": motor,
        "salud_mtplx": resumen["salud_mtplx"],
        "en_vuelo": resumen["en_vuelo"],
        "version_activa": versiones["version_activa"],
        "versiones": versiones["versiones"],
        "conmutable": versiones["conmutable"],
        "ajustes": _ajustes_de(nombre, datos, motor),
        "limites": _limites_de(nombre, datos, motor),
        "auto": ajustes.auto_de(nombre, simulada=bool(datos["simulada"]),
                                etiqueta=datos["etiqueta"], activa=resumen["activa"]),
        "efectivo": resumen["efectivo"],
        "log": ajustes.ruta_log(nombre),
    }


def _huella_conmutar(nombre: str, destino: str, resumen: dict) -> str:
    base = {"accion": "conmutar", "instancia": nombre, "destino": destino,
            "activa": resumen["activa"], "en_vuelo": resumen["en_vuelo"],
            "version": resumen["version"]}
    return hashlib.sha256(json.dumps(base, sort_keys=True).encode("utf-8")).hexdigest()


def _parada_pedida(instancia: str) -> bool:
    """¿La persona paró esta instancia? No se relanza por su cuenta."""
    if instancia == "simulado":
        return False
    try:
        with open(rutas.INSTANCIAS, encoding="utf-8") as fh:
            registro = json.load(fh)
        pid = (registro.get(instancia) or {}).get("pid")
    except (OSError, ValueError, AttributeError):
        pid = None
    if pid and os.path.exists(str(pid) + ".parada"):
        return True
    # Parada deliberada persistente: el estado de Brida recuerda que la persona paró el
    # servicio a propósito; el vigilante de instancias no lo relanza.
    etiqueta = _etiqueta(instancia)
    return bool(etiqueta) and rutas.hay_parada_deliberada(etiqueta)


def ficha(nombre: str) -> dict:
    try:
        datos = _datos_de(nombre)
    except (ValueError, ajustes.EstadoAjustesInvalido) as fallo:
        return _error("estado", str(fallo))
    if datos is None:
        return _error("instancia", f"instancia desconocida o sin servicio: {nombre}")
    try:
        return _salida("ok", ficha=_ficha_de(nombre, datos))
    except ajustes.AjustesInvalidos as fallo:
        return _error("ajustes", str(fallo))


def preparar_conmutar(nombre: str, destino: str) -> dict:
    try:
        datos = _datos_de(nombre)
    except (ValueError, ajustes.EstadoAjustesInvalido) as fallo:
        return _error("estado", str(fallo))
    if datos is None:
        return _error("instancia", f"instancia desconocida o sin servicio: {nombre}")
    resumen = _resumen(nombre, datos)
    try:
        instaladas = ajustes.versiones(nombre, simulada=bool(datos["simulada"]), motor=resumen["motor"])
    except ajustes.AjustesInvalidos as fallo:
        return _error("versiones", str(fallo))
    ids = [v["id"] for v in instaladas["versiones"]]
    if destino not in ids:
        return _error("version", "la versión elegida no está instalada en esta instancia")
    return _salida("ok", preparacion={
        "instancia": nombre, "nombre": resumen["nombre"], "activa": resumen["activa"],
        "en_vuelo": resumen["en_vuelo"], "version_actual": instaladas["version_activa"],
        "destino": destino, "huella": _huella_conmutar(nombre, destino, resumen)})


def confirmar_conmutar(entrada: dict) -> dict:
    if entrada.get("version_contrato") != VERSION_CONTRATO:
        return _error("contrato", "la confirmación no trae version_contrato: 1")
    nombre, destino = entrada.get("instancia"), entrada.get("destino")
    if not isinstance(nombre, str) or not isinstance(destino, str):
        return _error("orden", "faltan la instancia o la versión de destino")
    try:
        datos = _datos_de(nombre)
    except (ValueError, ajustes.EstadoAjustesInvalido) as fallo:
        return _error("estado", str(fallo))
    if datos is None:
        return _error("instancia", f"instancia desconocida o sin servicio: {nombre}")
    plazo = _Plazo(PRESUPUESTO_CONFIRMAR_S)
    try:
        with _cerrojo(nombre, plazo):
            return _actuar_conmutar(entrada, nombre, datos, plazo)
    except _Ocupado:
        return _error("ocupado", "otra acción sobre este servidor sigue en curso; espera y vuelve a intentarlo")


def _actuar_conmutar(entrada: dict, nombre: str, datos: dict, plazo: _Plazo) -> dict:
    datos = _datos_de(nombre) or datos
    resumen = _resumen(nombre, datos)
    if entrada.get("huella") != _huella_conmutar(nombre, entrada["destino"], resumen):
        return _error("huella", "el estado cambió desde que se preparó: vuelve a preparar la conmutación")
    if resumen["en_vuelo"] > 0 and entrada.get("forzar") is not True:
        return _error("en_vuelo", f"hay {resumen['en_vuelo']} peticiones en curso que se cortarían")
    versiones = ajustes.versiones(nombre, simulada=bool(datos["simulada"]), motor=resumen["motor"])
    anterior = versiones["version_activa"]
    if anterior == entrada["destino"]:
        return _salida("ok", resultado={"instancia": nombre, "version_anterior": anterior,
                                        "version_activa": anterior, "cambio": False, "reiniciado": False})
    reiniciado = False
    if resumen["activa"]:
        motivo = _parar(nombre, datos, plazo)
        if motivo is not None:
            return _error("parada", motivo)
        reiniciado = True
    try:
        ajustes.conmutar(nombre, entrada["destino"], simulada=bool(datos["simulada"]), motor=resumen["motor"])
    except ajustes.AjustesInvalidos as fallo:
        if reiniciado:
            _arrancar(nombre, _datos_de(nombre) or datos, plazo)
        return _error("version", str(fallo))
    if reiniciado:
        motivo = _arrancar(nombre, _datos_de(nombre) or datos, plazo)
        if motivo is not None:
            # La versión nueva no arranca: se restaura la anterior y se comprueba que arranca.
            restauracion = "No se pudo restaurar la versión anterior."
            if isinstance(anterior, str):
                try:
                    ajustes.conmutar(nombre, anterior, simulada=bool(datos["simulada"]), motor=resumen["motor"])
                    motivo_anterior = _arrancar(nombre, _datos_de(nombre) or datos, plazo)
                    restauracion = (
                        "Se restauró la versión anterior."
                        if motivo_anterior is None
                        else f"No se pudo arrancar la versión anterior: {motivo_anterior}"
                    )
                except (ajustes.AjustesInvalidos, OSError) as fallo:
                    restauracion = f"No se pudo restaurar la versión anterior: {fallo}"
            return _error("arranque", f"{motivo.rstrip('.')}. {restauracion}")
    ajustes.registrar_log_simulado(
        f"conmutada la versión {anterior} → {entrada['destino']}" + (" (servidor reiniciado)" if reiniciado else ""))
    return _salida("ok", resultado={"instancia": nombre, "version_anterior": anterior,
                                    "version_activa": entrada["destino"], "cambio": True,
                                    "reiniciado": reiniciado})


def guardar_ajustes(entrada: dict) -> dict:
    if entrada.get("version_contrato") != VERSION_CONTRATO:
        return _error("contrato", "la orden no trae version_contrato: 1")
    nombre = entrada.get("instancia")
    if not isinstance(nombre, str):
        return _error("orden", "falta la instancia")
    datos = _datos_de(nombre)
    if datos is None:
        return _error("instancia", f"instancia desconocida o sin servicio: {nombre}")
    resumen = _resumen(nombre, datos)
    try:
        guardados = ajustes.guardar_ajustes(nombre, entrada.get("ajustes") or {},
                                            limites_motor=_limites_de(nombre, datos, resumen["motor"]),
                                            puerto_actual=int(datos["puerto"]))
        if isinstance(entrada.get("auto"), dict):
            ajustes.guardar_auto(nombre, entrada["auto"], simulada=bool(datos["simulada"]),
                                 etiqueta=datos["etiqueta"], activa=resumen["activa"])
    except ajustes.AjustesInvalidos as fallo:
        return _error("ajustes", str(fallo))
    except ajustes.EstadoAjustesInvalido as fallo:
        return _error("estado", str(fallo))
    if resumen["activa"]:
        aplicado, aviso = "reinicio", "Los límites se aplican al reiniciar el servidor; el modelo en curso no se corta."
    else:
        aplicado, aviso = "al_arrancar", "Los límites se aplican la próxima vez que arranques el servidor."
    return _salida("ok", ajustes=guardados, aplicado=aplicado, aviso=aviso,
                   ficha=_ficha_de(nombre, _datos_con_ajustes(nombre, datos)))


def guardar_auto(entrada: dict) -> dict:
    if entrada.get("version_contrato") != VERSION_CONTRATO:
        return _error("contrato", "la orden no trae version_contrato: 1")
    nombre = entrada.get("instancia")
    if not isinstance(nombre, str):
        return _error("orden", "falta la instancia")
    datos = _datos_de(nombre)
    if datos is None:
        return _error("instancia", f"instancia desconocida o sin servicio: {nombre}")
    resumen = _resumen(nombre, datos)
    try:
        auto = ajustes.guardar_auto(nombre, entrada.get("auto") or {}, simulada=bool(datos["simulada"]),
                                    etiqueta=datos["etiqueta"], activa=resumen["activa"])
    except ajustes.AjustesInvalidos as fallo:
        return _error("auto", str(fallo))
    resultado = {"auto": auto, "aplicado": False, "aviso": None}
    plazo = _Plazo(PRESUPUESTO_CONFIRMAR_S)
    if entrada.get("aplicar") is True:
        if auto["arranque"] and not resumen["activa"]:
            motivo = _arrancar(nombre, datos, plazo)
            if motivo is not None:
                return _error("arranque", motivo, **resultado)
            resultado["aplicado"] = True
        elif not auto["arranque"] and resumen["activa"]:
            motivo = _parar(nombre, datos, plazo)
            if motivo is not None:
                return _error("parada", motivo, **resultado)
            if not datos["simulada"] and datos["etiqueta"]:
                _launchctl(plazo, "bootout", f"gui/{_uid()}/{datos['etiqueta']}")
                # Al desactivar el auto-arranque el servicio queda parado a propósito: la
                # parada se marca y la autorreparación no lo revive hasta que el usuario lo
                # vuelva a arrancar.
                try:
                    rutas.marcar_parada_deliberada(datos["etiqueta"])
                except rutas.MarcasIlegibles as fallo:
                    return _error("parada", f"el servicio se paró, pero no se pudo guardar la marca de parada deliberada: {fallo}", **resultado)
            resultado["aplicado"] = True
    resultado["ficha"] = _ficha_de(nombre, datos)
    return _salida("ok", **resultado)


def vigilar() -> dict:
    """Una pasada del vigilante: deja en marcha lo que debe estarlo y respeta la parada explícita."""
    try:
        instancias = _instancias()
    except (ValueError, ajustes.EstadoAjustesInvalido) as fallo:
        return _error("estado", str(fallo))
    plazo = _Plazo(PRESUPUESTO_CONFIRMAR_S)
    resultados = []
    for nombre, datos in sorted(instancias.items()):
        datos = _datos_con_ajustes(nombre, datos)
        estaba = _salud(datos["puerto"]) is not None
        auto = ajustes.auto_de(nombre, simulada=bool(datos["simulada"]),
                               etiqueta=datos["etiqueta"], activa=estaba)
        reiniciado = False
        motivo = None
        if auto["arranque"] and not estaba and not _parada_pedida(nombre):
            motivo = _arrancar(nombre, datos, plazo)
            reiniciado = motivo is None
            ajustes.registrar_log_simulado(
                f"vigilante: {'relanzado' if reiniciado else 'no se pudo relanzar'}" + (f" ({motivo})" if motivo else ""))
        resultados.append({"instancia": nombre, "estaba": estaba,
                           "activa": _salud(datos["puerto"]) is not None,
                           "reiniciado": reiniciado, "motivo": motivo, "auto": auto})
    return _salida("ok", instancias=resultados)


def logs_de(nombre: str, lineas: int) -> dict:
    ruta = ajustes.ruta_log(nombre)
    if ruta is None:
        return _error("registro", f"«{nombre}» no tiene un registro de motor que leer")
    lineas = max(1, min(int(lineas), logs_servidor.MAX_LINEAS))
    comun = {"servidor": nombre, "ruta": ruta, "origen": "instancia",
             "lineas_solicitadas": lineas, "limite_bytes": logs_servidor.MAX_BYTES,
             "redaccion": {"aplicada": True, "marca": logs_servidor.MARCA_REDACCION}}
    try:
        tamano = os.path.getsize(ruta)
        with open(ruta, "rb") as fh:
            fh.seek(max(0, tamano - logs_servidor.MAX_BYTES))
            datos = fh.read()
    except OSError:
        return _salida("vacio", **comun, lineas=[], lineas_devueltas=0, bytes_leidos=0,
                       por_tamano=False, lineas_omitidas=0, truncado=False)
    por_tamano = tamano > logs_servidor.MAX_BYTES
    encontradas = datos.decode("utf-8", errors="replace").splitlines()
    if por_tamano and encontradas:
        encontradas = encontradas[1:]
    omitidas = max(0, len(encontradas) - lineas)
    visibles = []
    for linea in encontradas[-lineas:]:
        if len(linea) > logs_servidor.MAX_LONGITUD_LINEA:
            linea = linea[: logs_servidor.MAX_LONGITUD_LINEA] + " … [recortado]"
        visibles.append(logs_servidor.redactar(linea))
    return _salida("ok", **comun, lineas=visibles, lineas_devueltas=len(visibles),
                   bytes_leidos=len(datos), por_tamano=por_tamano,
                   lineas_omitidas=omitidas, truncado=por_tamano or omitidas > 0)



def despachar(argv: list[str], stdin=None) -> dict:
    """Punto de entrada de `modelos-control servidor-motor …`."""
    if argv[:1] != ["servidor-motor"]:
        return _error("orden", "no es un verbo de servidor-motor")
    if argv[1:] == ["estado", "--json"]:
        return estado()
    if len(argv) == 5 and argv[1] == "preparar" and argv[4] == "--json":
        return preparar(argv[2], argv[3])
    if argv[1:] == ["confirmar", "--json-stdin"]:
        entrada = _leer_stdin(stdin)
        if entrada is None:
            return _error("orden", "la entrada de confirmar no es un objeto JSON")
        return confirmar(entrada)
    if len(argv) == 4 and argv[1] == "ficha" and argv[3] == "--json":
        return ficha(argv[2])
    if len(argv) == 5 and argv[1] == "conmutar" and argv[4] == "--json":
        return preparar_conmutar(argv[2], argv[3])
    if argv[1:] == ["conmutar-confirmar", "--json-stdin"]:
        entrada = _leer_stdin(stdin)
        if entrada is None:
            return _error("orden", "la entrada de conmutar no es un objeto JSON")
        return confirmar_conmutar(entrada)
    if len(argv) == 4 and argv[1] == "ajustes" and argv[3] == "--json":
        return ficha(argv[2])
    if argv[1:] == ["ajustes-guardar", "--json-stdin"]:
        entrada = _leer_stdin(stdin)
        if entrada is None:
            return _error("orden", "la entrada de ajustes no es un objeto JSON")
        return guardar_ajustes(entrada)
    if argv[1:] == ["auto-guardar", "--json-stdin"]:
        entrada = _leer_stdin(stdin)
        if entrada is None:
            return _error("orden", "la entrada de autoarranque no es un objeto JSON")
        return guardar_auto(entrada)
    if argv[1:] == ["vigilar", "--json"]:
        return vigilar()
    if len(argv) == 6 and argv[1] == "logs" and argv[3] == "--lineas" and argv[5] == "--json" and argv[4].isdigit():
        return logs_de(argv[2], int(argv[4]))
    return _error("orden", "servidor-motor admite estado --json, preparar <acción> <instancia> --json, "
                           "confirmar --json-stdin, ficha <instancia> --json, conmutar <instancia> <versión> --json, "
                           "conmutar-confirmar --json-stdin, ajustes <instancia> --json, ajustes-guardar --json-stdin, "
                           "auto-guardar --json-stdin, vigilar --json y logs <instancia> --lineas N --json")
