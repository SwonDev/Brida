"""Instancia, rutas, catálogo, cerrojo global y registro del gestor de modelos locales."""

from __future__ import annotations

import contextlib
import errno
import json
import os
import re
import sys
import threading
import time

from gestor_modelos import modalidades, puertos_gestores, registro_puertos, util

gestor = None

H = os.path.expanduser("~")


def _biblioteca() -> str:
    """El paquete que viaja con esta orden (Brida.app, el repositorio) o, si no trae ninguno, el de ~/.local/lib.
    `GESTOR_LIB` manda: borradores y pruebas aíslan el paquete con ella."""
    propia = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
    if os.environ.get("GESTOR_LIB"):
        return os.environ["GESTOR_LIB"]
    return propia if os.path.isdir(os.path.join(propia, "gestor_modelos")) else os.path.expanduser("~/.local/lib")


LIB = _biblioteca()
CATALOGO = f"{H}/.minimax/modelos-locales.json"


def _raiz_datos(*partes: str) -> str:
    """Ruta bajo la raíz de datos configurada de Brida (`rutas.NVME`: raices.json o el volumen detectado).

    Sin almacenamiento configurado, `rutas.NVME` es el marcador «no montado» (no existe): las escrituras fallan
    cerradas en vez de caer en el disco interno.
    """
    from gestor_modelos import rutas
    return os.path.join(rutas.NVME, *partes)

# Una instancia por harness: sus ficheros, el puerto que ve el harness y el de su backend, que es el discriminante con el
# que el vigilante de huérfanos y la guardia de abajo reconocen el proceso. Los puertos salen del registro
# (`puertos_gestores`). mcode conserva los ficheros de siempre.
INSTANCIAS = {
    "mcode":        {"dir": f"{H}/.minimax", "base": "mcode-servidor"},
    "omp":          {"dir": f"{H}/.omp", "base": "modelos-servidor"},
    "gentle-shell": {"dir": f"{H}/.gentle-shell", "base": "modelos-servidor"},
    # Hermes, perfil «programar». Fuera de ~/.hermes a propósito: las copias de seguridad
    # de Hermes empaquetan HERMES_HOME entero y un socket no se puede meter en un zip.
    "programar":    {"dir": f"{H}/.config/modelos-locales/programar", "base": "modelos-servidor"},
    "dsh":          {"dir": f"{H}/.config/modelos-locales/dsh", "base": "modelos-servidor"},
    # La que atiende al segundo equipo (`equipo_remoto`): solo escucha en 127.0.0.1 y él llega por
    # un túnel SSH inverso, sin puertos en la red.
    "studio":       {"dir": f"{H}/.config/modelos-locales/studio", "base": "modelos-servidor"},
}
for _nombre, (_puerto, _motor) in puertos_gestores.vigentes().items():
    INSTANCIAS[_nombre].update(puerto=_puerto, backend=_motor)
# Una sola carga a la vez en todo el Mac, sea de la instancia que sea.
CERROJO_CARGA = f"{H}/.config/modelos-locales/carga.lock"


def _instancia_pedida() -> str:
    if "--instancia" in sys.argv:
        i = sys.argv.index("--instancia")
        if i + 1 < len(sys.argv):
            return sys.argv[i + 1]
    return os.environ.get("MODELOS_INSTANCIA", "mcode")


INSTANCIA = _instancia_pedida()
if INSTANCIA not in INSTANCIAS:
    print(f"mcode-servidor: instancia desconocida «{INSTANCIA}» (hay: {', '.join(INSTANCIAS)})",
          file=sys.stderr)
    raise SystemExit(2)
_YO = INSTANCIAS[INSTANCIA]
os.makedirs(_YO["dir"], exist_ok=True)
SOCKET = f"{_YO['dir']}/{_YO['base']}.sock"
PIDFILE = f"{_YO['dir']}/{_YO['base']}.pid"
INICIOFILE = f"{PIDFILE}.inicio"
# Marca de «parada pedida»: la deja `--parar` antes del TERM. Sin ella, una señal de
# parada se considera ajena y el gestor sale con 128+señal para que launchd lo relance.
PARADA = f"{PIDFILE}.parada"
LOGFILE = f"{_YO['dir']}/{_YO['base']}.log"
# La salida de su llama-server (una por instancia; mcode conserva la de siempre).
LOG_BACKEND = f"{H}/.minimax/mcode-backend.log" if INSTANCIA == "mcode" else f"{_YO['dir']}/{_YO['base']}-backend.log"

PUERTO = _YO["puerto"]           # lo que ve el harness
PUERTO_BACKEND = _YO["backend"]  # donde vive su llama-server de verdad
MUDADO = False                   # si al arrancar ha cambiado el que ve el harness
REINTENTO_PROGRAMAS_S = 300   # cada cuánto se insiste en poner el puerto a un programa que sigue con el de antes
GRACIA = 30            # segundos antes de descargar al cerrarse la última sesión
# Lo mismo, pero para clientes que NO usan el envoltorio de mcode (omp, curl,
# cualquier cosa que no abra el socket): como no abren sesión, la descarga hay que
# programarla desde la propia petición HTTP. Es más larga que GRACIA a propósito:
# en omp las peticiones llegan turno a turno y con 30 s el modelo se descargaría
# entre dos mensajes seguidos, obligando a recargarlo cada vez.
GRACIA_SIN_ENVOLTORIO = 300
MAX_ESPERA_CARGA = 240  # techo del arranque de un backend
OCIOSO_PARA_CAMBIAR_S = 10   # lo que se espera en total, antes de cambiar de modelo, a que acaben las respuestas de los que estorban
# Techo de la preparación del arranque (resolver rutas, leer marcas, crear cachés). La sonda del almacenamiento va
# antes, pero si el cable se suelta justo después, el primer `stat` se queda colgado en el núcleo: sin este techo,
# el hilo que arranca retendría `self.lock` y el cerrojo global y el servidor entero dejaría de contestar.
PLAZO_PREPARAR_ARRANQUE_S = 30


def con_plazo_duro(funcion, plazo: float | None = None):
    """Resultado de `funcion()` en un hilo daemon. Si no termina en `plazo`, RuntimeError y el hilo se abandona
    (un acceso colgado en un montaje de red no se puede interrumpir). Las excepciones de `funcion` se relanzan aquí."""
    plazo = PLAZO_PREPARAR_ARRANQUE_S if plazo is None else plazo
    salida: dict = {}

    def correr() -> None:
        try:
            salida["valor"] = funcion()
        except BaseException as error:  # noqa: BLE001 — se relanza en el hilo que espera
            salida["error"] = error

    hilo = threading.Thread(target=correr, name="preparar-arranque", daemon=True)
    hilo.start()
    hilo.join(plazo)
    if hilo.is_alive():
        raise RuntimeError(f"no se puede arrancar: el almacenamiento no respondió en {plazo:g} s")
    if "error" in salida:
        raise salida["error"]
    return salida.get("valor")


def _entero_entorno(nombre: str, defecto: int) -> int:
    """Entero de entorno, con el defecto si falta o no es un número."""
    try:
        return int(os.environ.get(nombre) or defecto)
    except (TypeError, ValueError):
        return defecto


def ajustes_de_instancia() -> dict:
    """Topes guardados para ESTA instancia (contexto, paralelismo, TTL).

    Sin ajustes guardados devuelve `{}` y el motor conserva su comportamiento de siempre.
    Un fallo al leer el estado no puede tumbar el arranque: se ignora y se sigue.
    """
    try:
        from gestor_modelos import ajustes_motores
        return ajustes_motores.ajustes_efectivos(INSTANCIA)
    except Exception as error:  # noqa: BLE001
        # Antes de promover el backend, el módulo aún no existe en la lib instalada: el motor
        # debe arrancar igual, sin topes, en vez de caerse por una importación opcional.
        # La causa queda en su registro: nada falla en silencio.
        print(f"ajustes de motor no aplicados: {type(error).__name__}: {error}", file=sys.stderr)
        return {}


def contexto_y_slots_que_caben(
    spec: dict, contexto_guardado: int, paralelismo_guardado: int
) -> tuple[int, int, bool, str | None]:
    """Contexto automático = el mayor que cabe, y slots guardados sin bajar de 1.

    Devuelve `(contexto, slots, por_peticion, aviso)`. El contexto guardado y el automático son
    contexto POR PETICIÓN: llama.cpp reparte `-c` entre sus `-np` slots, así que el llamador
    marca `contexto_por_peticion` para que `-c` sea contexto × slots. Usa la misma estimación
    y reserva que la guardia de memoria. Si no hay pesos medidos, no inventa: conserva el
    contexto del catálogo tal cual y deja que la guardia decida el arranque.

    Si el modelo no declara `contexto_max`, el tope es su contexto de catálogo. Cuando eso
    recorta lo pedido o el automático, `aviso` lo dice para que la ficha no prometa un techo
    que el servidor no aplica."""
    contexto_actual = int(spec.get("contexto") or 32768)
    contexto_max_declarado = spec.get("contexto_max")
    nativo = max(contexto_actual, int(contexto_max_declarado or contexto_actual))
    aviso = None
    slots = max(1, int(paralelismo_guardado or 1))
    try:
        from gestor_modelos import hardware, memoria
        est = memoria.estimado(spec)
        base = est.get("base_gib")
        kv = float(est.get("kv_kib_por_token") or 32.0)
        ram = float((hardware.perfil() or {}).get("ram_gib") or 0.0)
        if base is None or ram <= 0 or kv <= 0:
            raise ValueError("sin pesos medidos o sin RAM")
        presupuesto = memoria.presupuesto_gib(ram)
        libre = max(presupuesto - float(base), 0.0)
        contexto = int(contexto_guardado or 0)
        if contexto > 0:
            contexto = min(contexto, nativo)
            # El contexto fijo no puede crecer sin límite: se ajustan los slots a lo que cabe.
            max_slots = int(libre * 1048576 / (kv * contexto)) if contexto > 0 else slots
            slots = max(1, min(slots, max_slots))
            if contexto_max_declarado is None and contexto >= nativo:
                aviso = (f"El modelo no declara contexto máximo; se limita a {nativo} tokens, "
                         "su contexto de catálogo.")
            return contexto, slots, True, aviso
        while slots > 1 and libre * 1048576 / (kv * slots) < 1024:
            slots -= 1
        maximo = int(libre * 1048576 / (kv * slots)) // 4096 * 4096
        resultado = min(nativo, max(1024, maximo))
        if contexto_max_declarado is None and resultado >= nativo:
            aviso = (f"El modelo no declara contexto máximo; se limita a {nativo} tokens, "
                     "su contexto de catálogo.")
        return resultado, slots, True, aviso
    except Exception as error:  # noqa: BLE001
        print(f"contexto automático no calculado: {type(error).__name__}: {error}", file=sys.stderr)
        return (int(contexto_guardado) if contexto_guardado else contexto_actual), slots, False, None


_AJUSTES_INSTANCIA = ajustes_de_instancia()
if isinstance(_AJUSTES_INSTANCIA.get("ttl_s"), int) and _AJUSTES_INSTANCIA["ttl_s"] >= 30:
    GRACIA = _AJUSTES_INSTANCIA["ttl_s"]
    GRACIA_SIN_ENVOLTORIO = max(GRACIA, 60)


def log(msg: str) -> None:
    linea = f"[{time.strftime('%H:%M:%S')}] {msg}\n"
    try:
        with open(LOGFILE, "a", encoding="utf-8") as fh:
            fh.write(linea)
    except Exception:
        pass
    print(f"[modelos-{INSTANCIA}] {msg}", flush=True)


def registrar_error_cierre(accion: str, error: OSError) -> None:
    """Ignora solo carreras normales de desconexión y deja visibles los demás fallos de socket."""
    esperados = {errno.EBADF, errno.EPIPE, errno.ECONNRESET, errno.ECONNABORTED, errno.ENOTCONN}
    if isinstance(error, (BrokenPipeError, ConnectionResetError, ConnectionAbortedError)) \
            or error.errno in esperados:
        return
    log(f"{accion}: {type(error).__name__}: {error}")


# ─── Catálogo ────────────────────────────────────────────────────────────────

def cargar_catalogo() -> dict:
    try:
        with open(CATALOGO, encoding="utf-8") as fh:
            catalogo = json.load(fh)
    except Exception as e:
        log(f"no puedo leer el catálogo ({e}); arranco sin modelos")
        return {}
    try:
        catalogo.update(modalidades.leer_catalogo())
    except (OSError, ValueError) as e:
        log(f"no puedo leer el catálogo de modalidades ({e}); sigo sin ellas")
    return registro_puertos.con_puertos_vigentes(catalogo)


# ─── Las otras instancias ────────────────────────────────────────────────────

def instancia_de(cmd: str) -> str | None:
    """¿Es este servidor de modelos el backend de OTRA instancia (otro harness)?"""
    for nombre, i in instancias().items():
        if nombre != INSTANCIA and re.search(rf"--port {i['backend']}(\s|$)", cmd):
            return nombre
    return None


@contextlib.contextmanager
def cerrojo_global(limite: float):
    """Una carga de modelo a la vez en todo el Mac, sea de la instancia que sea.

    El kernel libera el descriptor al morir el proceso. Hay un límite para que un fallo
    en otra instancia no deje a esta esperando para siempre.
    """
    os.makedirs(os.path.dirname(CERROJO_CARGA), exist_ok=True)
    fin = time.time() + limite
    while True:
        cerrojo = util.cerrojo(CERROJO_CARGA, no_bloqueante=True,
                               plazo_s=min(0.25, max(0.0, fin - time.time())))
        cerrojo.__enter__()
        if cerrojo.adquirido:
            break
        if time.time() > fin:
            raise TimeoutError("otro modelo lleva demasiado tiempo encendiéndose. Vuelve a intentarlo en un momento")
        time.sleep(0.25)
    try:
        yield
    finally:
        cerrojo.__exit__(None, None, None)


def instancias() -> dict[str, dict]:
    """`INSTANCIAS` con los puertos que las demás tienen ahora: pueden mudarse mientras esta sigue en marcha."""
    registro = puertos_gestores.leer()
    return {n: i if n == INSTANCIA or (par := puertos_gestores.par(registro.get(n))) is None
            else {**i, "puerto": par[0], "backend": par[1]} for n, i in INSTANCIAS.items()}


def escribir_registro() -> None:
    datos = {n: {"puerto": i["puerto"], "backend": i["backend"],
                 "pid": f"{i['dir']}/{i['base']}.pid", "socket": f"{i['dir']}/{i['base']}.sock",
                 "inicio": f"{i['dir']}/{i['base']}.pid.inicio",
                 "log": f"{i['dir']}/{i['base']}.log"}
             for n, i in INSTANCIAS.items()}
    try:
        puertos_gestores.publicar(datos, INSTANCIA)
    except OSError as e:
        log(f"no pude escribir {puertos_gestores.archivo()}: {e}")


def elegir_puertos() -> None:
    """Fija los puertos con los que arranca este gestor: los suyos o, si los usa otro programa, otros libres."""
    global PUERTO, PUERTO_BACKEND, MUDADO
    antes = (PUERTO, PUERTO_BACKEND)
    PUERTO, PUERTO_BACKEND = puertos_gestores.elegir(INSTANCIA, antes)
    if (PUERTO, PUERTO_BACKEND) != antes:
        cambios = ", ".join(f"{a} → {b}" for a, b in zip(antes, (PUERTO, PUERTO_BACKEND)) if a != b)
        log(f"otro programa usa mi puerto: {cambios}")
        INSTANCIAS[INSTANCIA].update(puerto=PUERTO, backend=PUERTO_BACKEND)
        gestor.puerto_activo = PUERTO_BACKEND
        MUDADO = PUERTO != antes[0]


def configurar_programas() -> None:
    """Con un puerto nuevo o que no es el de fábrica, los programas de esta instancia tienen que llevarlo escrito: insiste
    hasta que su programa lo lleva, porque el de antes es ahora de otro."""
    while True:
        for orden in puertos_gestores.configurar_programas(INSTANCIA):
            log(f"{orden} no pudo poner el puerto {PUERTO} en la configuración de su programa")
        if not puertos_gestores.pendiente(INSTANCIA):
            return
        time.sleep(REINTENTO_PROGRAMAS_S)


def escribir_marca_inicio() -> None:
    """Asocia el PID de este gestor a su marca de inicio para evitar reutilización de PID."""
    temporal = f"{INICIOFILE}.{os.getpid()}.tmp"
    try:
        from gestor_modelos import procesos
        inicio = procesos.inicio(os.getpid())
        if inicio is None:
            raise RuntimeError("el sistema no devolvió la marca de inicio del gestor")
        os.makedirs(os.path.dirname(INICIOFILE), exist_ok=True)
        with open(temporal, "w", encoding="utf-8") as archivo:
            json.dump({"pid": os.getpid(), "inicio": inicio}, archivo)
            archivo.write("\n")
        os.chmod(temporal, 0o600)
        os.replace(temporal, INICIOFILE)
    except Exception as error:
        log(f"no pude registrar la marca de inicio del gestor: {type(error).__name__}: {error}")
        try:
            os.unlink(temporal)
        except FileNotFoundError:
            return   # el fallo pudo ocurrir antes de crear el temporal
        except OSError as limpieza:
            log(f"no pude retirar el temporal de la marca de inicio: {type(limpieza).__name__}: {limpieza}")
