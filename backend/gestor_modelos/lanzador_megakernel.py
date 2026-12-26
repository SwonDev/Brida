"""Lanzador del motor megakernel-zoo (dangxingyu, `mkserve`) para Inkling 2 Mini: EXPERIMENTAL y de contexto corto.

Se prueba con cautela. Condiciones que se cumplen AQUÍ, el último punto antes de ejecutar nada:
- Solo arranca con NADA cargado: ningún otro servidor de modelos vivo y memoria cableada ≤ 12 GiB. La memoria
  cableada sola no basta: con MTPLX cargado y ocioso baja a ~5 GiB. Si no, sale con 75 (la guardia de
  mcode-servidor lo trata como «no cabe ahora»).
- Bloqueado si hubo síntomas: `<raíz>/.sintomas.json` existe (lo escribe este lanzador) o el Mac se reinició con el
  motor en marcha (`.en-marcha.json` de un arranque anterior). Solo `megakernel-actualizar --desbloquear` lo quita,
  y solo por decisión del usuario.
- Vigila los síntomas previos a un pánico por watchdog (incoai/splash#735, ml-explore/mlx#3186) en la salida del
  motor y en el registro del sistema (`log stream`): «GPU Restart», «Impacting Interactivity», errores de command
  buffer de Metal, «GPU Timeout/Hang», «watchdog timeout». Cualquiera para el motor en el acto y lo bloquea. (Los
  avisos «IOGPUCommandDescriptor::prepare» no cuentan: salen siempre con MLX, también con MTPLX, sin consecuencias.)
- Tope de memoria cableada: el motor pide `max_recommended_working_set_size` (~108 GiB) a MLX; un `.pth` del entorno
  (tope_wired_mk.py) lo rebaja a MK_TOPE_WIRED_GIB (40) y lo deja escrito en el registro.
- Nada bajo ~: HOME, TMPDIR y el directorio de trabajo de mkserve en la biblioteca; sin descargas (HF_HUB_OFFLINE y
  --model-dir con el snapshot ya verificado).
- Un solo grupo de procesos: mkserve tiene dos hijos (motor y frontal) y espera hasta 20 s por cada uno, pero el
  gestor manda SIGKILL al lanzador a los ~11 s. Por eso mkserve y el vigía se quedan en el grupo del lanzador (el
  `killpg` de quien lo para los alcanza a todos) y el lanzador, al pararse, manda SIGTERM al grupo y SIGKILL a
  los 5 s a lo que quede. Al arrancar retira los huérfanos de un lanzador muerto.
Uso: python3 -I lanzador_megakernel.py --python P --raiz R --puerto N --modelo-dir D --id ID [--contexto 32768]
"""
from __future__ import annotations

import json
import os
import re
import signal
import subprocess
import sys
import threading
import time

H = os.path.expanduser("~")


def _raiz_datos_oficial() -> str:
    """Raíz de datos configurada de Brida (`rutas.NVME`: raices.json o el volumen detectado). Sin almacenamiento,
    es el marcador «no montado», que no existe: nunca cae a `~/AI` y sin volumen no se arranca."""
    from gestor_modelos import rutas
    return rutas.NVME


RAIZ_DATOS = _raiz_datos_oficial()
RAIZ_RT = os.path.join(RAIZ_DATOS, "runtimes", "megakernel-zoo")
NVME = os.path.join(RAIZ_DATOS, "megakernel-zoo")
SINTOMAS = f"{RAIZ_RT}/.sintomas.json"
EN_MARCHA = f"{RAIZ_RT}/.en-marcha.json"
MAX_WIRED_PREVIO_GIB = 12
TOPE_WIRED_GIB = 40
CONTEXTO_MAX = 32768
MODELO_HF = "thinkingmachines/Inkling-2-Mini"
# Síntomas fuertes: ninguno salió en 24 h de uso normal con MTPLX (comprobado con `log show`).
SINTOMA = re.compile(r"GPU Restart|Impacting Interactivity|CommandBufferCallbackError|Command buffer execution failed"
                     r"|GPU Timeout|GPU Hang|watchdog timeout|IOGPUMemory.*panic", re.I)
_ES_ENTRADA = re.compile(r"\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}")
_ES_ECO = re.compile(r"log run noninteractively|\s(log|pgrep|ps|grep|tg|rg)\[\d+:")   # órdenes que citan el predicado
PREDICADO = ('eventMessage CONTAINS[c] "GPU Restart" OR eventMessage CONTAINS[c] "Impacting Interactivity" OR '
             'eventMessage CONTAINS[c] "CommandBufferCallbackError" OR eventMessage CONTAINS[c] "GPU Timeout" OR '
             'eventMessage CONTAINS[c] "GPU Hang" OR eventMessage CONTAINS[c] "watchdog timeout"')


def _args(argv: list[str]) -> dict:
    a = {"contexto": str(CONTEXTO_MAX)}
    for i in range(0, len(argv) - 1, 2):
        if argv[i].startswith("--"):
            a[argv[i][2:].replace("-", "_")] = argv[i + 1]
    for clave in ("python", "raiz", "puerto", "modelo_dir", "id"):
        if not a.get(clave):
            raise SystemExit(f"falta --{clave.replace('_', '-')}")
    return a


def _decir(msg: str) -> None:
    print(f"[{time.strftime('%F %T')}] megakernel: {msg}", flush=True)


def _escribir_json(ruta: str, datos: dict) -> None:
    tmp = f"{ruta}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(datos, f, ensure_ascii=False, indent=1)
    os.replace(tmp, ruta)


def _arranque_del_mac() -> int:
    salida = subprocess.run(["sysctl", "-n", "kern.boottime"], capture_output=True, text=True).stdout
    m = re.search(r"sec = (\d+)", salida)
    return int(m.group(1)) if m else 0


def _wired_gib() -> float | None:
    try:
        texto = subprocess.run(["vm_stat"], capture_output=True, text=True, timeout=10).stdout
        pagina = int(re.search(r"page size of (\d+)", texto).group(1))
        paginas = int(re.search(r"Pages wired down:\s+(\d+)", texto).group(1))
        return paginas * pagina / 2 ** 30
    except (OSError, AttributeError, ValueError, subprocess.SubprocessError):
        return None


# Los mismos servidores de modelos que reconoce modelos-control (PATRON_SERVIDOR), más el servidor de Ollama.
_SERVIDOR = re.compile(r"(llama-server|omlx-server|omlx serve|mlx_lm\.server|mlx_vlm\.server|mlx-server-wrapper|"
                       r"mlx-serve|qwg serve|strata serve|mtplx serve|mtplx\.server|sd-server|adaptador_ollama\.py|"
                       r"adaptador_nanoattention\.py|nano session|"
                       r"ollama serve|mkserve)")
_NO_SERVIDOR = {"grep", "pgrep", "pkill", "rg", "tg", "ps", "bash", "zsh", "sh", "log", "timeout", "nice"}


def otros_servidores() -> list[str]:
    """Servidores de modelos vivos (salvo este lanzador). La memoria cableada sola no basta: con MTPLX cargado y
    ocioso baja a ~5 GiB, porque MLX solo la cablea mientras trabaja (medido)."""
    from gestor_modelos.tabla_procesos import salida_ps
    # Lector único (PS-LATIN1-01): sin `exacta`, decodifica con errors="replace", como la lectura anterior.
    ps = salida_ps(["ps", "-axo", "pid=,command="])
    res = []
    for linea in ps.splitlines():
        partes = linea.strip().split(None, 1)
        if len(partes) != 2 or int(partes[0]) == os.getpid():
            continue
        orden = partes[1]
        if os.path.basename(orden.split()[0]) in _NO_SERVIDOR or "modelos-control" in orden:
            continue
        if m := _SERVIDOR.search(orden):
            res.append(f"pid {partes[0]}: {m.group(0)}")
    return res


def bloquear(origen: str, linea: str) -> None:
    """Marca el motor como bloqueado (lo leen este lanzador, estado.py y el mantenedor) y retira el enlace «actual»
    (solo el enlace: la instalación queda intacta para revisarla)."""
    actual = os.readlink(f"{RAIZ_RT}/actual") if os.path.islink(f"{RAIZ_RT}/actual") else None
    _escribir_json(SINTOMAS, {"fecha": time.strftime("%F %T"), "origen": origen, "linea": linea[:2000],
                              "actual_antes": actual})
    if actual:
        os.unlink(f"{RAIZ_RT}/actual")
    _decir(f"⛔ BLOQUEADO por síntomas ({origen}): {linea[:300]}")


def comprobar_bloqueo() -> str:
    if os.path.exists(SINTOMAS):
        try:
            s = json.load(open(SINTOMAS, encoding="utf-8"))
        except (OSError, ValueError):
            s = {}
        return f"bloqueado por síntomas del {s.get('fecha', '?')} ({s.get('origen', '?')})"
    if os.path.exists(EN_MARCHA):
        try:
            previo = json.load(open(EN_MARCHA, encoding="utf-8"))
        except (OSError, ValueError):
            previo = {}
        if previo.get("arranque_mac") and _arranque_del_mac() > int(previo["arranque_mac"]):
            bloquear("reinicio", f"el Mac se reinició con megakernel en marcha (arrancado el {previo.get('fecha')})")
            os.unlink(EN_MARCHA)
            return "bloqueado: el Mac se reinició con el motor en marcha"
        retirar_huerfanos()
        os.unlink(EN_MARCHA)
    return ""


def retirar_huerfanos() -> None:
    """Procesos de mkserve de un lanzador muerto. Los reconoce cualquier ruta suya en la biblioteca: el motor lleva
    `--workspace …/trabajo/…` y `--sock …/tmp/…`, el frontal `--sock` y el principal `--workdir`."""
    from gestor_modelos.tabla_procesos import pids_de_patrones, salida_ps_pid
    try:
        pids = pids_de_patrones(f"mkserve.*{NVME}/")
    except subprocess.TimeoutExpired:
        pids = []   # sin dato a tiempo: no se cierra lo que no se puede confirmar como huérfano
    pids = [int(p) for p in pids if int(p) != os.getpid()]
    for sig in (signal.SIGTERM, signal.SIGKILL):
        for pid in pids:
            try:
                os.kill(pid, sig)
            except OSError:
                pass
        time.sleep(3)
    # El vigía `log stream` de un lanzador muerto por SIGKILL queda colgado de launchd (ppid 1): se reconoce por
    # nuestro predicado.
    try:
        vigias = pids_de_patrones('log stream --style compact --predicate eventMessage CONTAINS\\[c\\] "GPU Restart"')
    except subprocess.TimeoutExpired:
        vigias = []   # sin dato a tiempo: el vigía queda para la siguiente corrida
    for pid in vigias:
        try:
            ppid = salida_ps_pid(pid, "ppid=").strip()
        except subprocess.TimeoutExpired:
            continue   # sin dato a tiempo: no se cierra lo que no se puede confirmar como huérfano
        if ppid == "1":
            try:
                os.kill(int(pid), signal.SIGTERM)
                pids.append(int(pid))
            except OSError:
                pass
    if pids:
        _decir(f"retirados {len(pids)} procesos huérfanos de mkserve y de su vigía")


def opciones_clave(entorno) -> list[str]:
    """La clave con la que Brida arranca el motor. `mkserve` solo la admite en la orden, donde otra cuenta de este Mac
    podría verla con `ps`; a una web la cierra igual."""
    from gestor_modelos import claves_motor
    clave = entorno.pop(claves_motor.VARIABLE, None)
    return ["--api-key", clave] if clave else []


def main(argv: list[str]) -> int:
    from gestor_modelos.tabla_procesos import salida_ps
    raiz = _raiz_datos_oficial()
    from gestor_modelos.almacenamiento_config import inaccesible
    from gestor_modelos import rutas
    if inaccesible(raiz) or inaccesible(RAIZ_RT):
        _decir("⛔ el almacenamiento de datos no responde: megakernel no arranca (se quedaría colgado en él).")
        return 75
    if not os.path.isdir(raiz):
        _decir("⛔ sin volumen de datos montado: megakernel no arranca (home, tmp y trabajo van "
               "en el almacenamiento de datos, nunca en ~). Monta el volumen o configura el almacenamiento en Brida.")
        return 75
    a = _args(argv)
    if motivo := comprobar_bloqueo():
        _decir(motivo)
        return 3
    contexto = min(int(a["contexto"]), CONTEXTO_MAX)
    if otros := otros_servidores():
        _decir(f"no arranco: megakernel solo arranca con nada cargado y hay {len(otros)} servidores de modelos vivos "
               f"({otros[0]})")
        return 75
    wired = _wired_gib()
    if wired is None or wired > MAX_WIRED_PREVIO_GIB:
        _decir(f"no arranco: hay {wired if wired is None else round(wired, 1)} GB de memoria cableada y megakernel "
               f"solo arranca con nada cargado (≤ {MAX_WIRED_PREVIO_GIB} GB)")
        return 75
    for d in ("home", "tmp", "trabajo"):
        os.makedirs(f"{NVME}/{d}", exist_ok=True)
    os.chmod(f"{NVME}/home", 0o700)
    entorno = {"PATH": f"{os.path.dirname(a['python'])}:/usr/bin:/bin:/usr/sbin:/sbin", "HOME": f"{NVME}/home",
               "TMPDIR": f"{NVME}/tmp", "LANG": "C.UTF-8", "PYTHONPATH": a["raiz"], "PYTHONNOUSERSITE": "1",
               "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1", "DO_NOT_TRACK": "1",
               "MK_TOPE_WIRED_GIB": str(TOPE_WIRED_GIB)}
    orden = rutas.orden_python("mkserve", "serve", MODELO_HF, "--model-dir", a["modelo_dir"],
                               "--workdir", f"{NVME}/trabajo", "--served-model-name", a["id"], "--host", "127.0.0.1",
                               "--port", str(int(a["puerto"])), "--max-context", str(contexto),
                               "--default-max-tokens", "4096", *opciones_clave(os.environ), interprete=a["python"])
    _escribir_json(EN_MARCHA, {"fecha": time.strftime("%F %T"), "arranque_mac": _arranque_del_mac(),
                               "pid": os.getpid(), "puerto": int(a["puerto"])})
    # mkserve y el vigía se quedan en el grupo del lanzador (sin sesión propia): así el `killpg` de quien lo para (la
    # cancelación de una prueba, `_apagar`, launchd) los alcanza a todos aunque el lanzador no llegue a limpiar.
    from gestor_modelos import atado
    hijo = atado.atar(subprocess.Popen(orden, cwd=a["raiz"], env=entorno, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                       stdin=subprocess.DEVNULL))
    vigia = atado.atar(subprocess.Popen(["/usr/bin/log", "stream", "--style", "compact", "--predicate", PREDICADO],
                                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL))
    parando = threading.Event()
    una_vez = threading.Lock()

    lider = os.getpgrp() == os.getpid()   # con el gestor y launchd, sí; dentro del envoltorio de la biblioteca, quizá no

    def descendientes(pid: int) -> list[int]:
        try:
            pids = salida_ps(["pgrep", "-P", str(pid)]).split()
        except subprocess.SubprocessError:
            return []   # sin dato a tiempo: no se señala lo que no se puede enumerar
        hijos = [int(x) for x in pids]
        return hijos + [n for h in hijos for n in descendientes(h)]

    def otros_del_grupo() -> list[int]:
        if lider:
            try:
                pids = salida_ps(["pgrep", "-g", str(os.getpgrp())]).split()
            except subprocess.SubprocessError:
                return []   # sin dato a tiempo: no se señala lo que no se puede enumerar
            return [int(p) for p in pids if int(p) != os.getpid()]
        return descendientes(os.getpid())

    def senal(sig) -> None:
        if lider:
            os.killpg(os.getpgrp(), sig)
            return
        for pid in otros_del_grupo():
            try:
                os.kill(pid, sig)
            except OSError:
                pass

    def parar(codigo: int):
        if not una_vez.acquire(blocking=False):
            return
        parando.set()
        # La señal al grupo también le llega al lanzador: su manejador llama a parar(), que ya está en curso y vuelve
        # sin hacer nada. (signal.signal no vale aquí: parar() se llama también desde los hilos lectores.)
        try:
            senal(signal.SIGTERM)
        except OSError:
            pass
        fin = time.monotonic() + 5
        while time.monotonic() < fin and (hijo.poll() is None or otros_del_grupo()):
            time.sleep(0.2)
        # Lo que no atendió el SIGTERM se mata a mano, uno a uno, excluyendo al lanzador: antes se mandaba
        # SIGKILL al grupo entero (incluido el lanzador) y el código de salida dependía de la carrera entre la
        # entrega de la señal y os._exit(codigo). Se espera a que el grupo quede limpio antes de salir.
        for _ in range(50):
            resto = otros_del_grupo()
            if not resto:
                break
            for pid in resto:
                try:
                    os.kill(pid, signal.SIGKILL)
                except OSError:
                    pass
            time.sleep(0.1)
        # EN_MARCHA solo se retira con el grupo vacío: si algo sobrevive (estado D), el siguiente arranque
        # lo ve como huérfano en lugar de bloquearse con 75 sin saber de quién es.
        if not otros_del_grupo():
            try:
                os.unlink(EN_MARCHA)
            except OSError:
                pass
        sys.stdout.flush()
        os._exit(codigo)

    signal.signal(signal.SIGTERM, lambda *_: parar(0))
    signal.signal(signal.SIGINT, lambda *_: parar(0))

    def leer_motor():
        for crudo in hijo.stdout:
            linea = crudo.decode("utf-8", "replace").rstrip()
            print(linea, flush=True)
            if "[tope-wired]" in linea:
                try:
                    datos = json.load(open(EN_MARCHA, encoding="utf-8"))
                    _escribir_json(EN_MARCHA, {**datos, "tope_wired": linea.split("]", 1)[1].strip()})
                except (OSError, ValueError):
                    pass
            if "differs from the registered source" in linea:
                _decir("⛔ el código del motor no es el registrado por su autor: lo paro")
                parar(4)
            if SINTOMA.search(linea):
                bloquear("salida del motor", linea)
                parar(3)

    def leer_sistema():
        for crudo in vigia.stdout:
            linea = crudo.decode("utf-8", "replace").rstrip()
            # Solo líneas de registro de verdad (empiezan por la fecha): la cabecera «Filtering the log data using
            # …» repite el predicado y bloquearía el motor en cada arranque (comprobado).
            if (_ES_ENTRADA.match(linea) and SINTOMA.search(linea) and not _ES_ECO.search(linea)
                    and not parando.is_set()):
                bloquear("registro del sistema", linea)
                parar(3)

    hilos_lectores = [threading.Thread(target=leer_motor, daemon=True),
                      threading.Thread(target=leer_sistema, daemon=True)]
    for h in hilos_lectores:
        h.start()
    codigo = hijo.wait()
    # Que el lector del motor termine de pasar las últimas líneas (tope_wired, etc.), con tope de espera.
    hilos_lectores[0].join(timeout=5)
    parar(0 if codigo in (0, -signal.SIGTERM, -signal.SIGINT) else (codigo if codigo > 0 else 1))
    # Si la parada la empezó un hilo (síntoma, código alterado), es él quien sale con su código: se le espera.
    for h in hilos_lectores:
        h.join(timeout=30)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
