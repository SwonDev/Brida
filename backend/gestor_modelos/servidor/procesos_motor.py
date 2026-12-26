"""Procesos de los motores, guardias ajenas y recuperación de servidores compartidos."""

from __future__ import annotations

import json
import os
import re
import signal
import subprocess
import time
import urllib.error
import urllib.request

from gestor_modelos import declaraciones, idioma, procesos, servicio_launchd
from gestor_modelos.tabla_procesos import argumentos_de, pids_de_patrones, procesos_bsd, salida_ps, salida_ps_pid
from gestor_modelos.util import tarda as _tarda

from . import contexto as _contexto
from .contexto import instancias, log
from .memoria import MOTIVO_SIN_MEDIDA, motivo_ocupado, wired_gib
from .peticiones import Turno

gestor = None

def proceso_vivo(pid: int) -> bool:
    """¿Sigue vivo `pid`? Recoge al hijo si ya ha muerto.

    ⚠ `os.kill(pid, 0)` a secas NO sirve para un hijo nuestro: cuando el backend
    termina queda como **zombi** hasta que alguien hace `waitpid`, y a un zombi
    `kill(pid, 0)` le responde que existe. El objeto `Popen` se descarta al
    arrancarlo, así que nadie lo recogía hasta la siguiente llamada a `subprocess`
    — y los bucles de espera de la parada no hacen ninguna. Por eso el log decía
    «no murió con SIGTERM; SIGKILL» en TODAS las paradas: el backend ya había
    salido y se le esperaba 15 s de más. `WNOHANG` lo recoge sin bloquear.
    """
    try:
        recogido, _ = os.waitpid(pid, os.WNOHANG)
        if recogido == pid:
            return False
    except ChildProcessError:
        pass   # no es hijo nuestro, o ya lo recogió otro: decide `kill(0)`
    except OSError:
        pass
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


SERVIDORES_DE_MODELOS = ("llama-server", "mlx-serve")


BINARIO_UZU = "mirai-aarch64-apple-darwin"


def pids_sushi() -> list[str]:
    """Servidores Sushi vivos. `sushi pull` también se llama `sushi` y no carga modelo: se exige que el subcomando
    sea `serve` o `run`, y que el ejecutable sea Sushi (no una shell que mencione el texto)."""
    return _pids_servidor("sushi", "serve|run")


def pids_uzu() -> list[str]:
    """Servidores de uzu vivos (`mirai server`; sus demás subcomandos no cargan modelo)."""
    return _pids_servidor(BINARIO_UZU, "server")


def _pids_servidor(binario: str, subcomandos: str) -> list[str]:
    try:
        pids = pids_de_patrones(rf"{re.escape(binario)} ({subcomandos})")
    except Exception:
        return []
    salida = []
    for pid in pids:
        comm, cmd = _de_ps(pid, "comm=", "/bin/ps").strip(), _de_ps(pid, "command=", "/bin/ps")
        if os.path.basename(comm) == binario and re.search(rf"(?:^|/){binario}\s+(?:{subcomandos})\b", cmd):
            salida.append(pid)
    return salida


def pids_mtplx() -> list[str]:
    """Servidores MTPLX vivos (Python: no se ven con `pgrep -x`).

    En la línea de comandos queda la ruta del script (`…/bin/mtplx serve`). Se exige
    que el proceso sea Python para no confundirlo con una shell que mencione el texto.
    Mismo criterio que el vigilante de huérfanos.
    """
    try:
        pids = pids_de_patrones(r"mtplx (serve|start)|-m mtplx|mtplx\.(server|daemon)")
    except Exception:
        return []
    salida = []
    for pid in pids:
        if "ython" in _de_ps(pid, "comm="):
            salida.append(pid)
    return salida


def pids_de(nombre: str) -> list[str]:
    """`pgrep -x`; del núcleo, si no contesta: una lista vacía se leería como «no hay ninguno»."""
    try:
        return salida_ps(["pgrep", "-x", nombre], timeout=5).split()
    except Exception:
        return [str(p) for p in procesos_bsd() if os.path.basename(procesos.ruta_ejecutable(p) or "") == nombre]


def _de_ps(pid, columna: str, ejecutable: str = "ps", *, exacta: bool = True) -> str:
    """El programa (`comm=`) o la orden (`command=`) de un proceso; del núcleo, si `ps` no contesta."""
    try:
        return salida_ps_pid(pid, columna, ejecutable=ejecutable, exacta=exacta, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return (procesos.ruta_ejecutable(int(pid)) or "") if columna == "comm=" else " ".join(argumentos_de(int(pid)))


def otros_llama_servers() -> list[tuple[int, str]]:
    """Servidores de modelos vivos que NO son el nuestro: `llama-server` y `mlx-serve`.

    Se ancla al puerto y no al nombre: así se distingue el nuestro del que el
    usuario haya levantado a mano. Y `pgrep -x` en vez de `-f` para no casar
    intérpretes que mencionen la palabra en su línea de comandos. `mlx-serve` cuenta
    igual que un `llama-server`: su memoria de Metal es la misma RAM y sumar dos
    modelos es el escenario de los kernel panics.
    """
    propios = {str(gestor.backend_pid)} if gestor.backend_pid else set()
    salida = []
    try:
        for pid in [p for n in SERVIDORES_DE_MODELOS for p in pids_de(n)] + pids_mtplx() + pids_sushi() + pids_uzu():
            if pid in propios:
                continue
            cmd = _de_ps(pid, "command=", exacta=False)
            if f"--port {_contexto.PUERTO_BACKEND}" in cmd:
                continue
            # Invocaciones informativas (`--version`, `--list-devices`…) de un segundo:
            # no cargan modelo. Las lanza a diario runtimes-locales; contarlas negaba el
            # arranque con «hay otro modelo cargado». Mismo criterio que el vigilante.
            if any(f" {x} " in f" {cmd.strip()} " for x in
                   ("--version", "--help", "-h", "--list-devices", "--usage", "--completion-bash")):
                continue
            salida.append((int(pid), cmd.strip()))
    except Exception:
        pass
    return salida


def _misma_ruta(ruta: str, declarada: str) -> bool:
    """macOS da la ruta con la que se lanzó el proceso o la real, si se llega por un enlace."""
    return ruta in (declarada, os.path.realpath(declarada))


def app_del_motor(pid: int, apps: list[declaraciones.App]) -> declaraciones.App | None:
    """La aplicación declarada que lanzó este motor. Su proceso es el padre y, si va dentro de una `.app`, el abuelo es de
    la misma: un proceso que se quedó sin su aplicación ya no atiende avisos."""
    def datos(proceso: int) -> tuple[int, str] | None:
        try:
            salida = salida_ps_pid(proceso, ("ppid=", "comm="), ejecutable="/bin/ps", exacta=True, timeout=5)
            campos = salida.strip().split(maxsplit=1)
            return (int(campos[0]), campos[1]) if len(campos) == 2 else None
        except (OSError, ValueError, subprocess.SubprocessError):
            return None
    hijo = datos(pid) if apps else None
    padre = datos(hijo[0]) if hijo else None
    app = next((a for a in apps if padre and _misma_ruta(padre[1], a.proceso)), None)
    if app is None or app.paquete is None:
        return app
    abuelo = datos(padre[0])
    dentro = abuelo and abuelo[1].startswith((app.paquete + "/", os.path.realpath(app.paquete) + "/"))
    return app if dentro else None


def avisar_para_liberar(aviso: str) -> None:
    """Pide a una aplicación que ceda su modelo, sin señales a procesos ni interrupción de inferencias."""
    import ctypes
    cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    cf.CFNotificationCenterGetDistributedCenter.restype = ctypes.c_void_p
    cf.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
    cf.CFStringCreateWithCString.restype = ctypes.c_void_p
    cf.CFNotificationCenterPostNotification.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_bool]
    cf.CFRelease.argtypes = [ctypes.c_void_p]
    nombre = cf.CFStringCreateWithCString(None, aviso.encode("ascii"), 0x08000100)
    if not nombre:
        raise RuntimeError("no se pudo preparar el aviso a la otra aplicación")
    try:
        cf.CFNotificationCenterPostNotification(cf.CFNotificationCenterGetDistributedCenter(), nombre, None, None, True)
    finally:
        cf.CFRelease(nombre)


def esperar_apps_que_liberan(limite: float) -> None:
    """Se espera fuera del cerrojo global: el modelo visual también puede necesitarlo."""
    apps = declaraciones.apps_que_liberan()
    if not apps:
        return

    def ocupadas() -> list[declaraciones.App]:
        return list(dict.fromkeys(a for pid, _ in otros_llama_servers() if (a := app_del_motor(pid, apps))))

    primeras = ocupadas()
    if not primeras:
        return
    base = wired_gib()
    if base is None:
        raise TimeoutError(MOTIVO_SIN_MEDIDA)
    for app in primeras:
        avisar_para_liberar(app.aviso)
    fin = time.monotonic() + limite
    quedan = primeras
    while time.monotonic() < fin:
        quedan = ocupadas()
        if not quedan:
            if not gestor.esperar_a_que_baje_el_wired(base):
                raise TimeoutError(f"{primeras[0].nombre} no liberó su memoria a tiempo")
            return
        time.sleep(0.25)
    raise TimeoutError(f"{quedan[0].nombre} sigue procesando; vuelve a intentarlo cuando termine")


def terminar_proceso(pid: int, espera: float = 8) -> None:
    """SIGTERM, un segundo SIGTERM (llama-server lo atiende en el acto) y SIGKILL."""
    for sig in (signal.SIGTERM, signal.SIGTERM, signal.SIGKILL):
        try:
            os.kill(pid, sig)
        except ProcessLookupError:
            return
        for _ in range(int(espera * 4)):
            if not proceso_vivo(pid):
                return
            time.sleep(0.25)


def pedir_que_suelte(nombre: str, turno: Turno) -> tuple[str, str | None]:
    """Le pide a otra instancia que suelte su modelo, sin cortar una respuesta: si está ocupada, se le repite mientras a
    `turno` le quede plazo. Devuelve cómo acabó y el modelo del que habla: «suelto», «ocupado», «tarda» (puede estar
    respondiendo), «nadie» (su gestor no contesta) o «falla»."""
    while True:
        inicio = time.monotonic()
        try:
            req = urllib.request.Request(f"http://127.0.0.1:{instancias()[nombre]['puerto']}/descargar?si_ocioso=1", data=b"",
                                         headers={"Content-Type": "application/json"}, method="POST")
            with urllib.request.urlopen(req, timeout=40) as r:
                return "suelto", json.load(r).get("descargado")
        except urllib.error.HTTPError as e:
            if e.code != 409:
                log(f"{nombre} no pudo soltar su modelo ({e})")
                return "falla", None
            try:
                ocupado = json.loads(e.read() or b"{}").get("ocupado")
            except Exception:
                ocupado = None
            if turno.queda <= 0:
                log(f"{nombre} sigue generando con {ocupado}; no cargo {turno.modelo}")
                return "ocupado", ocupado
        except Exception as e:
            if _tarda(e):
                log(f"el gestor de {nombre} no contesta a tiempo; no cierro su modelo")
                return "tarda", None
            return "nadie", None
        time.sleep(1)
        turno.gastar(inicio)


def soltar_hermano(nombre: str, pid: int, ident: str, turno: Turno) -> tuple[bool, str]:
    """Otra instancia tiene un modelo cargado: se le pide que lo suelte.

    Si está generando en ese momento, no se le corta la respuesta: se le vuelve a pedir mientras quede plazo y, si no
    acaba, se avisa a este harness. Si su gestor no contesta, su backend es un huérfano de la familia y se para aquí; si
    solo tarda, no: puede estar respondiendo. En cualquier caso no se sigue hasta que el proceso ha muerto y el wired se
    ha asentado: es la misma regla de los 24 GB de siempre.
    """
    base = wired_gib()
    estado, soltado = pedir_que_suelte(nombre, turno)
    if estado == "ocupado":
        return False, motivo_ocupado(ident, soltado)
    if estado in ("falla", "tarda"):
        return False, idioma.texto("modelo_no_se_apaga", modelo=ident)
    if estado == "nadie":
        log(f"el gestor de {nombre} no responde; paro su backend huérfano (pid {pid})")
        terminar_proceso(pid)
    soltado = soltado or "?"
    for _ in range(160):
        if not proceso_vivo(pid):
            break
        time.sleep(0.25)
    else:
        log(f"el modelo de {nombre} no se descargó a tiempo; no cargo otro encima")
        return False, idioma.texto("modelo_no_se_apaga", modelo=ident)
    log(f"{nombre} soltó {soltado} para cargar {ident} aquí")
    if base is not None and not gestor.esperar_a_que_baje_el_wired(base):
        log(f"el modelo de {nombre} no liberó su memoria a tiempo; no arranco otro para no provocar un pico de wired")
        return False, idioma.texto("modelo_no_se_apaga", modelo=ident)
    return True, ""


def nombre_visible(ident: str) -> str | None:
    """El nombre con el que la persona conoce el modelo `ident`; None si no es uno."""
    from gestor_modelos import estado
    return estado.nombre_dicho(ident) if ident in gestor.catalogo else estado.nombre_visible(ident)


# oMLX (0.8.2) borra un modelo de su registro si, al ir a cargarlo, no puede leer su carpeta
# (_raise_if_model_path_missing_locked). Un fallo puntual de E/S del NVMe por USB basta, y
# después responde 404 «Model not found. Available models: (none)» hasta reiniciarlo
# (incidente). El gestor lo reinicia y repite la petición una vez.
MODELO_PERDIDO = re.compile(r"not found", re.I)


def recuperar_compartido(ident: str, detalle: str) -> bool:
    spec = gestor.catalogo.get(ident) or {}
    srv = spec.get("compartido") or {}
    servicio = srv.get("servicio") or spec.get("servicio")
    puerto = int(srv.get("puerto") or spec.get("puerto") or 0)
    if not (servicio and puerto):
        return False
    log(f"{ident}: su servidor dedicado perdió el modelo ({detalle[:120]}); lo reinicio")
    from gestor_modelos import rutas

    def espera_modelo() -> bool:
        nonlocal puerto
        for _ in range(int(spec.get("espera_s") or 120)):
            puerto = gestor.puerto_vigente(ident, puerto)
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{puerto}/v1/models", timeout=3) as r:
                    if any(m.get("id") == ident for m in json.loads(r.read()).get("data", [])):
                        return True
            except Exception:
                pass
            time.sleep(1)
        return False

    try:
        # El cerrojo del servicio cubre el arranque y la espera a que responda: el
        # sincronizador no le hace bootout mientras está arrancando. Todo arranque pedido por
        # el uso real olvida la parada deliberada.
        with rutas.cerrojo_servicio(servicio, plazo=rutas.CERROJO_ARRANQUE_S):
            codigo, motivo = servicio_launchd.encender(servicio, reiniciar=True, plazo=30)
            if codigo == 0:
                rutas.olvidar_parada_deliberada(servicio)
            else:
                log(f"{ident}: no pude reiniciar {servicio}: {motivo}")
                return False
            if espera_modelo():
                return True
    except rutas.ServicioEnCurso:
        log(f"{ident}: otro arranque o recarga de {servicio} está en curso; espero su respuesta")
        if espera_modelo():
            return True
    log(f"{ident}: el servidor dedicado no recuperó el modelo tras reiniciarlo")
    return False
