"""Arranque y parada del proceso: socket de sesión, marcas, señales y publicación de puertos."""

from __future__ import annotations

import os
import signal
import socket
import sys
import threading
import time

from gestor_modelos import procesos, puertos_gestores
from gestor_modelos.tabla_procesos import ruta_lsof, salida_ps

from . import contexto as _contexto
from .contexto import (
    INICIOFILE,
    INSTANCIA,
    PARADA,
    PIDFILE,
    elegir_puertos,
    escribir_marca_inicio,
    escribir_registro,
    log,
)
from .procesos_motor import BINARIO_UZU, SERVIDORES_DE_MODELOS, _de_ps, proceso_vivo
from .handler import Handler, ServidorGestor

gestor = None

_ORDENES_PREVIAS = ("--conversion", "--prever", "--servir-imagen", "--motor-simulado", "--probar-spec", "--servir-modelo")
_SOLO_CLIENTE = (any(o in sys.argv for o in ("--estado", "--parar", "--descargar"))
                 and not any(o in sys.argv for o in _ORDENES_PREVIAS))


# ─── Sesión por socket Unix ──────────────────────────────────────────────────

def servir_socket() -> None:
    """Cuenta sesiones de mcode por conexiones al socket.

    Es más fiable que un `trap`: el kernel cierra el socket cuando el proceso
    muere, da igual cómo — exit, Ctrl-C, kill -9, caída de la terminal.
    """
    for ruta in (_contexto.SOCKET,):
        try:
            os.unlink(ruta)
        except FileNotFoundError:
            pass
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(_contexto.SOCKET)
    os.chmod(_contexto.SOCKET, 0o600)
    srv.listen(16)

    def aceptar():
        while True:
            try:
                con, _ = srv.accept()
            except OSError:
                return
            gestor.sesion_abierta()

            def vigilar(c=con):
                try:
                    while c.recv(64):
                        pass
                except Exception:
                    pass
                finally:
                    gestor.sesion_cerrada()
                    try:
                        c.close()
                    except Exception:
                        pass

            threading.Thread(target=vigilar, daemon=True).start()

    threading.Thread(target=aceptar, daemon=True).start()


# ─── Arranque ────────────────────────────────────────────────────────────────

def recoger_backend_huerfano() -> None:
    """Un backend que se quedó escuchando en su puerto sin gestor es un huérfano nuestro.

    Pasa si el gestor muere de SIGKILL (o se cierra la sesión de macOS a lo bruto):
    su `llama-server`/`mlx-serve` sigue con el modelo cargado. Antes, el gestor
    nuevo veía el puerto ocupado y se negaba a arrancar, así que mcode y omp se
    quedaban sin modelos locales hasta que el vigilante lo recogía. Ahora se recoge
    aquí mismo. Solo se toca un proceso que sea un servidor de modelos Y escuche en
    NUESTRO puerto de backend: nada más puede cumplir las dos cosas.
    """
    try:
        pids = salida_ps([ruta_lsof(), "-n", "-P", f"-iTCP:{_contexto.PUERTO_BACKEND}", "-sTCP:LISTEN", "-t"], timeout=10).split()
    except Exception:   # si `lsof` no contesta lo dice el núcleo: con el huérfano ahí no se podría cargar nada
        pids = [str(p) for p in procesos.oyentes(_contexto.PUERTO_BACKEND) or ()]
    for pid in pids:
        comm = _de_ps(pid, "comm=").strip()
        base = os.path.basename(comm)
        if base not in SERVIDORES_DE_MODELOS and base not in ("sushi", BINARIO_UZU):
            continue
        log(f"recojo un backend huérfano en {_contexto.PUERTO_BACKEND} (pid {pid}, {os.path.basename(comm)})")
        for sig, espera in ((signal.SIGTERM, 3), (signal.SIGTERM, 5), (signal.SIGKILL, 2)):
            try:
                os.kill(int(pid), sig)
            except OSError:
                break
            for _ in range(espera * 4):
                if not proceso_vivo(int(pid)):
                    break
                time.sleep(0.25)
            if not proceso_vivo(int(pid)):
                break


def ya_hay_uno() -> bool:
    try:
        with open(PIDFILE) as fh:
            pid = int(fh.read().strip())
        os.kill(pid, 0)
        return True
    except Exception:
        return False


def codigo_de_parada(senal: int, pedida: bool) -> int:
    """Con qué código sale el gestor al recibir una señal de parada.

    0 solo si la parada se pidió con `--parar`: launchd no relanza una salida limpia.
    En cualquier otro caso, 128+señal, que con KeepAlive {SuccessfulExit: false}
    launchd cuenta como salida no limpia y relanza (el un TERM ajeno salió con 0 y el
    gestor quedó apagado 21 minutos).
    """
    return 0 if pedida else 128 + int(senal)


def _parar_con_plazo(gestor_obj, plazo: float = 1.5) -> None:
    """No deja que una carga que retenga ``gestor.lock`` bloquee la salida."""
    hilo = threading.Thread(target=gestor_obj.parar_todo, name="parar-gestor", daemon=True)
    hilo.start()
    hilo.join(plazo)
    if not hilo.is_alive():
        return

    log(f"parar_todo no terminó en {plazo:g} s; envío SIGTERM al backend por PID")
    if getattr(gestor_obj, "backend_externo", False):
        log("el backend es externo; no envío SIGTERM a un PID ajeno")
        return
    pid = getattr(gestor_obj, "backend_pid", None)
    try:
        pid = int(pid)
    except (TypeError, ValueError):
        log("no hay PID de backend válido para parar sin el cerrojo")
        return
    if pid <= 1 or pid == os.getpid():
        log(f"el PID de backend {pid} no es un hijo seguro para señalar")
        return
    def esperar_muerte(segundos: float) -> bool:
        """Espera acotada a que muera `pid`, recogiéndolo si es hijo: `waitpid(WNOHANG)` distingue al hijo ya muerto
        (y lo recoge: un zombi responde a `kill(pid, 0)`), y `kill(pid, 0)` cubre lo que no es hijo o ya lo
        recogió otro. Sondea cada 50 ms sin `time` (una prueba extrae esta función por AST con un entorno mínimo
        que no lo incluye)."""
        pausa = threading.Event()

        def sigue_vivo() -> bool:
            try:
                recogido, _ = os.waitpid(pid, os.WNOHANG)
                if recogido == pid:
                    return False
            except ChildProcessError:
                pass   # no es hijo de este proceso o ya lo recogió otro: decide kill(0)
            except OSError:
                return True
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return False
            except OSError:
                return True   # sin permiso para señalarlo: existe
            return True

        vueltas = max(1, int(segundos / 0.05))
        for _ in range(vueltas):
            if not sigue_vivo():
                return True
            pausa.wait(0.05)
        return not sigue_vivo()

    try:
        os.kill(pid, signal.SIGTERM)
    except OSError as error:
        log(f"no se pudo enviar SIGTERM al backend {pid} al cerrar: {type(error).__name__}: {error}")
        return
    # La salida no puede dejar al backend vivo: se espera a que muera y, si no, se escala como en `parar_backend`.
    if esperar_muerte(3):
        return
    log("el backend no murió con el SIGTERM de la parada; envío el segundo SIGTERM")
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        return
    if esperar_muerte(8):
        return
    log("no murió con dos SIGTERM; SIGKILL")
    try:
        os.kill(pid, signal.SIGKILL)
    except OSError:
        return
    esperar_muerte(5)


def instalar_senales_parada(srv):
    """Instala el cierre usado en producción y por la prueba aislada de SIGTERM."""
    def apagar(senal: int = signal.SIGINT, _marco=None) -> None:
        pedida = os.path.exists(PARADA)
        log(f"apagando por {signal.Signals(senal).name}" + (" (parada pedida)" if pedida else ""))
        try:
            srv.server_close()   # block_on_close=False: no espera a los relés daemon
        except OSError as error:
            log(f"no se pudo cerrar el listener HTTP: {type(error).__name__}: {error}")
        try:
            _parar_con_plazo(gestor)
        except Exception as error:
            log(f"no se pudo parar el backend al cerrar: {type(error).__name__}: {error}")
        for ruta in (_contexto.SOCKET, PIDFILE, INICIOFILE, PARADA):
            try:
                os.unlink(ruta)
            except FileNotFoundError:
                continue   # archivo opcional ausente o ya retirado
            except OSError as error:
                log(f"no se pudo retirar {ruta}: {type(error).__name__}: {error}")
        # Si la señal llega dentro de un callback de weakref, CPython descarta el SystemExit de
        # sys.exit y el gestor sigue vivo. La limpieza ya está hecha y log() no deja nada en búfer.
        os._exit(codigo_de_parada(senal, pedida))

    signal.signal(signal.SIGTERM, apagar)
    signal.signal(signal.SIGINT, apagar)
    return apagar


def pedir_parada(pidfile: str, marca: str) -> bool:
    """Para el gestor de forma intencionada: deja la marca ANTES del TERM.

    El gestor lee la marca al recibir la señal y sale con 0, sin relanzarse. Si la
    marca se escribiera después de la señal, la carrera haría que launchd lo relanzara.
    La marca la retira el propio gestor al apagarse, y el arranque retira las viejas:
    `--parar` no la toca para no adelantarse a quien tiene que leerla.
    Devuelve False si no había gestor al que pedírselo.
    """
    try:
        with open(pidfile) as fh:
            pid = int(fh.read().strip())
        if pid <= 0:   # kill(0) o un negativo mandarían el TERM a un grupo entero, el de quien llama incluido
            return False
        with open(marca, "w", encoding="utf-8"):
            pass
        os.kill(pid, signal.SIGTERM)
        return True
    except (OSError, ValueError):
        return False


def abrir_gestor() -> ServidorGestor | int:
    """El servidor ya escuchando y publicado, o el código con el que sale este proceso."""
    # Al relanzar (kickstart -k, actualización) el gestor anterior puede seguir
    # cerrándose unos segundos: se le espera antes de rendirse. Si de verdad hay otro
    # vivo, se sale con 0 y KeepAlive no insiste; si era uno que se iba, se arranca.
    for _ in range(40):
        if not ya_hay_uno():
            break
        time.sleep(0.5)
    if ya_hay_uno():
        log("ya hay un gestor vivo; no arranco otro")
        return 0

    recoger_backend_huerfano()
    try:
        puertos_gestores.esperar_al_anterior(INSTANCIA, (_contexto.PUERTO, _contexto.PUERTO_BACKEND))
    except puertos_gestores.YaHayGestor as motivo:
        log(str(motivo))
        return 0
    with puertos_gestores.turno_de_eleccion():
        return abrir_y_publicar()


def abrir_y_publicar() -> ServidorGestor | int:
    """Elige los puertos, abre el suyo y los publica. Va entero dentro de `turno_de_eleccion`."""
    try:
        elegir_puertos()
        srv = ServidorGestor(("127.0.0.1", _contexto.PUERTO), Handler)
    except puertos_gestores.SinPuerto as motivo:
        log(str(motivo))
        return 1
    except OSError as error:   # alguien lo cogió justo ahora: launchd relanza y se elige otra vez
        log(f"no pude abrir el puerto {_contexto.PUERTO}: {error}")
        return 1

    try:
        os.unlink(INICIOFILE)
    except FileNotFoundError:
        pass
    except OSError as error:
        log(f"no pude retirar la marca de inicio anterior: {type(error).__name__}: {error}")
        srv.server_close()
        return 1
    with open(PIDFILE, "w") as fh:
        fh.write(str(os.getpid()))
    os.chmod(PIDFILE, 0o600)
    escribir_marca_inicio()

    servir_socket()
    escribir_registro()
    log(f"gestor «{INSTANCIA}» en 127.0.0.1:{_contexto.PUERTO} · backend en {_contexto.PUERTO_BACKEND} · "
        f"{len(gestor.catalogo)} modelos en el catálogo")
    return srv
