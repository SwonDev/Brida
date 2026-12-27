"""Guardia de aislamiento de la suite backend.

Ninguna prueba debe escribir fuera de su sandbox dentro de las raíces del HOME real que vigila esta guardia.
Se combinan tres capas:

1. Fotografía de cada raíz antes y después de cada archivo de prueba: (tamaño, mtime_ns) por archivo, solo con
   lstat. Los directorios cuentan por existencia. No se leen contenidos ni se siguen enlaces simbólicos.
2. Atribución a procesos descendientes de la suite, en dos capas:
   a. Registro de escrituras (capa principal): un `sitecustomize` con un hook de auditoría que solo cargan los
      procesos lanzados por la suite (PYTHONPATH + GESTOR_GUARDA_REGISTRO). Registra cada escritura de Python en
      las raíces vigiladas en el momento, aunque el archivo se cierre al instante.
   b. Muestreo del grupo de procesos (segunda capa): `lsof -g <PGID>` cada 0,5 s sobre el grupo de sesión propia
      de cada archivo de prueba. Cubre descendientes no Python que retienen el archivo.
3. Un cambio sin registro ni muestreo de la suite se clasifica por sus tenedores actuales: si lo tiene abierto un
   proceso fuera del grupo de la suite, es externo y se ignora; si nadie lo tiene, es «no atribuible»: se informa
   y no falla la suite. Si lsof no responde dentro de su plazo, la atribución por tenedores no es fiable: los
   cambios pendientes se informan como no atribuibles (con «degradado») en vez de fallar la suite, porque la capa
   principal (el hook) ya registró toda escritura de Python de la suite.

Un cambio atribuido a la suite falla el archivo en curso. Antes de cada corrida, una autocomprobación comprueba la
detección sobre raíces señuelo creadas dentro del temporal de la suite (BRIDA_TMP), vigiladas con el mismo mecanismo
que las raíces reales (hook, muestreo, fotografía y clasificación): si la detección no ve la escritura de prueba en el
señuelo, la suite falla.

Las raíces reales solo se observan: la guarda las recorre con lectura de metadatos (stat, listado de hijos, lsof) y no
crea, modifica ni borra nada en ellas. Los canarios antiguos de corridas muertas se dejan intactos.

Límites explícitos:
- Un proceso no Python, sin muestreo, que cierra el archivo en menos de 0,5 s queda como «no atribuible».
- Un hijo que sustituya PYTHONPATH o use `python -I` no carga el hook; la capa 2b cubre el caso si retiene el archivo.
- Un proceso que se desvincula del grupo (setsid) escapa de 2a y 2b.
- Las rutas de GUARDA_EXCLUIDAS se omiten: son escritores del sistema verificados, no pruebas.
- Las preferencias (`cfprefsd`) y los plist ajenos los escribe otro proceso: aparecen como no atribuibles.
"""
from __future__ import annotations

import os
import pwd
import shutil
import signal
import stat
import subprocess
import sys
import time
from contextlib import contextmanager

from . import identidad
from .tabla_procesos import RUTA_LSOF, procesos_bsd, salida_ps_pid

VARIABLE_CASA_AISLADA = "GESTOR_GUARDA_CASA"


def _resolver_casa() -> tuple[str, bool]:
    """Resuelve la casa observada por la guardia.

    Por defecto mantiene el contrato (la casa canónica del usuario vía `pwd.getpwuid`). Si
    `GESTOR_GUARDA_CASA` está definida (modo opt-in aislado), confina la guardia a esa ruta
    absoluta sin consultar `pwd.getpwuid` ni inspeccionar metadatos del HOME real.
    """
    aislada = os.environ.get(VARIABLE_CASA_AISLADA)
    if aislada is not None:
        valor = aislada.strip()
        if not valor:
            raise RuntimeError(
                f"{VARIABLE_CASA_AISLADA} está vacía; indica un directorio absoluto para el modo aislado"
            )
        if not os.path.isabs(valor):
            raise RuntimeError(f"{VARIABLE_CASA_AISLADA} debe ser una ruta absoluta: {valor!r}")
        return os.path.realpath(valor), True
    return pwd.getpwuid(os.getuid()).pw_dir, False


CASA, MODO_AISLADO = _resolver_casa()

# Raíces del HOME real que la guardia observa con solo lectura de metadatos (casa canónica, no $HOME: la suite
# corre con HOME aislado).
RAICES_RELATIVAS = (
    ".config/modelos-locales",
    ".config/brida",
    ".local/state",
    ".local/lib",
    ".local/bin",
    ".cache",
    "Library/Application Support/Brida",
    "Library/Caches/Brida",
)
# Las preferencias de la app se observan igual que las raíces (fotografía y prefijos), solo lectura: la guarda
# no crea ni borra nada con el identificador. Se vigilan el de ahora y el que pudo tener esta instalación.
IDENTIFICADORES_APP = tuple(dict.fromkeys(filter(None, (identidad.POR_OMISION, identidad.anterior("aplicacion")))))
PREFIJOS_PLIST_RELATIVOS = tuple(os.path.join("Library/Preferences", ident) for ident in IDENTIFICADORES_APP)


def _raices(casa: str | None = None) -> tuple[str, ...]:
    objetivo = CASA if casa is None else casa
    return tuple(os.path.join(objetivo, r) for r in RAICES_RELATIVAS)


def _globs(casa: str | None = None) -> tuple[str, ...]:
    objetivo = CASA if casa is None else casa
    return tuple(os.path.join(objetivo, f"{prefijo}*.plist") for prefijo in PREFIJOS_PLIST_RELATIVOS)


def _prefijos(casa: str | None = None) -> tuple[str, ...]:
    """Prefijos que vigilan la capa 2a (hook) y la 2b (lsof). Las raíces llevan separador final: no casan vecinas."""
    objetivo = CASA if casa is None else casa
    return tuple(r + os.sep for r in _raices(objetivo)) + tuple(
        os.path.join(objetivo, prefijo) for prefijo in PREFIJOS_PLIST_RELATIVOS)


# Constantes del HOME real. Las funciones reciben `casa` para poder probarse en un HOME falso.
RAICES = _raices()
PREFIJOS = _prefijos()

INTERVALO_MUESTREO_S = 0.5

# Rutas exactas que escriben procesos ajenos a la suite (verificadas con lsof: el proceso vivo abre el archivo y lo
# escribe mientras la suite no corre). Cada una lleva su escritor; nunca se excluye un subárbol entero, ni
# instancias.json. Límite: un test que escribiera en una de estas rutas no se vería.
GUARDA_EXCLUIDAS: frozenset[str] = frozenset(os.path.join(CASA, r) for r in (
    # mcode-servidor (lanzado por acceso-almacenamiento, launchd) y su instancia mtplx
    ".config/modelos-locales/autodetectar.log",
    ".config/modelos-locales/servicios/inkling-2-mini.log",
    ".config/modelos-locales/uso/inkling-2-mini.json",
    ".config/modelos-locales/dsh/modelos-servidor.out",
    ".config/modelos-locales/programar/modelos-servidor.out",
    ".local/state/modelos-motores/peticiones.jsonl",
    ".local/state/modelos-motores/historial.cursor.json",
    ".local/state/modelos-motores/historial.sqlite3",
    ".local/state/modelos-motores/disco.json",
    ".local/state/modelos-motores/versiones.json",
    ".local/state/modelos-motores/vigilante.json",
    ".local/state/modelos-motores/refresco-panel",
    ".local/state/modelos-motores/memoria-modelos.json.lock",
    ".local/state/modelos-motores/detectados.json",   # barra de menú viva (el ayudante de la app)
    # Escritores del sistema que abren y cierran sus archivos (sin tenedor al comprobar): log del runner de
    # pruebas pesadas, comparativas de motores y MCP de subagentes locales.
    ".local/state/modelos-motores/cambios-motor.json",
    ".local/state/modelos-motores/comparativas.json",
    ".local/state/modelos-motores/comparativas.jsonl",
    ".local/state/subagentes-locales.log",
))
# Sistema real que escribe a propósito en su estado: la comparativa de motores que programa pruebas_pesadas tras
# actualizar un motor y el runner de pruebas pesadas. No es fuga de la suite.
GUARDA_PREFIJOS_SISTEMA = tuple(os.path.join(CASA, ".local/state/modelos-motores", p) for p in (
    "comparativa-",
    "pruebas-pesadas",
))

# Hook de auditoría que se copia en un directorio que va al principio de PYTHONPATH de los procesos de la suite.
HOOK_FUENTE = '''\
# Generado por guarda_pruebas.py. Registra escrituras de Python en las raíces vigiladas de la guardia de
# aislamiento. Solo actúa si GESTOR_GUARDA_REGISTRO está definido (procesos lanzados por la suite).
import os
import sys

_REG = os.environ.get("GESTOR_GUARDA_REGISTRO")
_PREFIJOS = tuple(p for p in os.environ.get("GESTOR_GUARDA_PREFIJOS", "").split(os.pathsep) if p)
_RAICES_EXACTAS = frozenset(p.rstrip(os.sep) for p in _PREFIJOS if p.endswith(os.sep))
_ESCRITURA = ("w", "a", "x", "+")
_PROYECTO = os.path.join(os.environ["GESTOR_APP_ROOT"], "") if os.environ.get("GESTOR_APP_ROOT") else None
_DENTRO = [False]


def _vigilada(ruta):
    if isinstance(ruta, os.PathLike):
        ruta = os.fspath(ruta)
    if not isinstance(ruta, str):
        return None
    if not ruta.startswith("/"):
        ruta = os.path.join(os.getcwd(), ruta)
    ruta = os.path.realpath(ruta)
    # La raíz misma también cuenta: un mkdir de una raíz ausente no lleva separador final.
    if ruta in _RAICES_EXACTAS or ruta.startswith(_PREFIJOS):
        return ruta
    return None


def _registrar(evento, ruta):
    _DENTRO[0] = True
    try:
        fd = os.open(_REG, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o644)
        try:
            os.write(fd, f"{os.getpid()}\\t{evento}\\t{ruta}\\n".encode("utf-8", "replace"))
        finally:
            os.close(fd)
    except Exception:
        pass
    finally:
        _DENTRO[0] = False


def _escribe(args):
    _, modo, flags = (list(args) + [None, None, None])[:3]
    return (isinstance(modo, str) and any(c in modo for c in _ESCRITURA)) or (
        isinstance(flags, int) and flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_TRUNC))


def _gancho(evento, args):
    if _DENTRO[0]:
        return
    if evento in ("open", "os.listdir", "os.scandir"):
        # Toda apertura o listado bajo /Volumes (lea o escriba) se registra: ninguna prueba puede
        # abrir ni enumerar el volumen real; la suite falla el archivo si encuentra alguna.
        ruta_abs = _ruta_abs((list(args) + [None])[0])
        en_volumen = ruta_abs and (ruta_abs == "/Volumes" or ruta_abs.startswith("/Volumes/"))
        # Con el repositorio en un disco externo, leer sus fuentes no es tocar la biblioteca. Escribir en él sí se cuenta.
        if en_volumen and _PROYECTO and (ruta_abs + "/").startswith(_PROYECTO) and (evento != "open" or not _escribe(args)):
            return
        if en_volumen:
            _registrar("volumen", ruta_abs)
            _registrar("quien", _quien())
            return
        if evento != "open":
            return
        ruta = args[0]
        if not _escribe(args):
            return
    elif evento in ("os.remove", "os.rmdir", "os.mkdir", "os.utime", "os.truncate"):
        ruta = args[0]
    elif evento in ("os.rename", "os.replace"):
        ruta = args[1]
    else:
        return
    ruta = _vigilada(ruta)
    if not ruta or ruta == _REG:
        return
    _registrar(evento, ruta)


def _quien():
    """La orden y las últimas llamadas, para saber quién abrió el volumen."""
    pila, marco = [], sys._getframe(2)
    while marco and len(pila) < 14:
        pila.append(f"{os.path.basename(marco.f_code.co_filename)}:{marco.f_lineno}")
        marco = marco.f_back
    return f"{' '.join(sys.orig_argv)[:300]} | {' < '.join(pila)}".replace("\\t", " ").replace("\\n", " ")


def _ruta_abs(ruta):
    """Ruta absoluta normalizada de una apertura, para la guardia de /Volumes (sin tocar el disco)."""
    if isinstance(ruta, os.PathLike):
        ruta = os.fspath(ruta)
    if not isinstance(ruta, str):
        return None
    ruta = os.path.abspath(ruta)
    return ruta.rstrip(os.sep) or ruta


def _cargar_sitecustomize_original():
    """Ejecuta el sitecustomize que este gancho sombrea (p. ej. el de Homebrew, que prepara sys.path y packaging).

    Busca en sys.path un sitecustomize.py fuera de este directorio y lo ejecuta bajo otro nombre de módulo,
    sin volver a importar este gancho.
    """
    if "_sitecustomize_original" in sys.modules:
        return
    propio = os.path.dirname(os.path.realpath(__file__))
    import importlib.util
    for entrada in sys.path:
        if not entrada or os.path.realpath(entrada) == propio:
            continue
        candidato = os.path.join(entrada, "sitecustomize.py")
        if not os.path.isfile(candidato):
            continue
        spec = importlib.util.spec_from_file_location("_sitecustomize_original", candidato)
        modulo = importlib.util.module_from_spec(spec)
        sys.modules["_sitecustomize_original"] = modulo
        spec.loader.exec_module(modulo)
        return


def _fijar_equipo(ram: int):
    """El Mac de las pruebas: esta memoria y sitio en el disco, tenga lo que tenga el que las pasa."""
    import importlib.abc, importlib.machinery, shutil

    class Procesos(importlib.abc.MetaPathFinder):
        def find_spec(self, nombre, ruta=None, destino=None):
            if nombre != "gestor_modelos.procesos":
                return None
            spec = importlib.machinery.PathFinder.find_spec(nombre, ruta)
            if spec is None:
                return None
            cargar = spec.loader.exec_module

            def exec_module(modulo):
                cargar(modulo)
                leer = modulo.sysctl_u64
                modulo.sysctl_u64 = lambda clave: ram if clave == "hw.memsize" else leer(clave)
                modulo._RAM = ram

            spec.loader.exec_module = exec_module
            return spec

    sys.meta_path.insert(0, Procesos())
    uso, holgura = shutil.disk_usage, 500 * 10**9

    def disk_usage(ruta):
        real = uso(ruta)
        falta = max(0, holgura - real.free)
        return type(real)(real.total + falta, real.used, real.free + falta)

    shutil.disk_usage = disk_usage


if os.environ.get("GESTOR_GUARDA_REGISTRO"):
    sys.addaudithook(_gancho)
if os.environ.get("GESTOR_PRUEBA_RAM"):
    _fijar_equipo(int(os.environ["GESTOR_PRUEBA_RAM"]))
_cargar_sitecustomize_original()
'''


def instalar_hook(carpeta: str) -> str:
    """Escribe el hook en `carpeta/hook/sitecustomize.py` y devuelve el directorio para PYTHONPATH."""
    directorio = os.path.join(carpeta, "hook")
    os.makedirs(directorio, exist_ok=True)
    with open(os.path.join(directorio, "sitecustomize.py"), "w", encoding="utf-8") as f:
        f.write(HOOK_FUENTE)
    return directorio


def entorno_vigilado(base: dict, hook_dir: str, registro: str, prefijos: tuple[str, ...] | None = None) -> dict:
    """Entorno de un proceso de la suite: carga el hook y registra sus escrituras en `registro`."""
    env = dict(base)
    previo = base.get("PYTHONPATH")
    env["PYTHONPATH"] = hook_dir + (os.pathsep + previo if previo else "")
    env["GESTOR_GUARDA_REGISTRO"] = registro
    env["GESTOR_GUARDA_PREFIJOS"] = os.pathsep.join(PREFIJOS if prefijos is None else prefijos)
    return env


def fotografiar(casa: str | None = None) -> dict:
    """Mapa ruta -> (tamaño, mtime_ns) de archivos; directorios solo por existencia."""
    objetivo = CASA if casa is None else casa
    foto: dict = {}
    for raiz in _raices(objetivo):
        if not os.path.isdir(raiz) or os.path.islink(raiz):
            foto[raiz] = ("ausente",)
            continue
        foto[raiz] = ("d",)
        for dp, dn, fn in os.walk(raiz, followlinks=False):
            for nombre in dn:
                foto[os.path.join(dp, nombre)] = ("d",)
            for nombre in fn:
                ruta = os.path.join(dp, nombre)
                try:
                    st = os.lstat(ruta)
                except FileNotFoundError:
                    continue
                foto[ruta] = (st.st_size, st.st_mtime_ns)
    for ruta in _glob_plist(objetivo):
        try:
            st = os.lstat(ruta)
        except FileNotFoundError:
            continue
        if stat.S_ISREG(st.st_mode):
            foto[ruta] = (st.st_size, st.st_mtime_ns)
    return foto


def _glob_plist(casa: str | None = None) -> list[str]:
    import glob
    return [ruta for patron in _globs(casa) for ruta in glob.glob(patron)]


def cambios_entre(antes: dict, despues: dict) -> set[str]:
    return {r for r in set(antes) | set(despues) if antes.get(r) != despues.get(r)}


def excluida(ruta: str) -> bool:
    return ruta in GUARDA_EXCLUIDAS or ruta.startswith(GUARDA_PREFIJOS_SISTEMA)


def leer_registro(ruta: str) -> set[str]:
    """Rutas escritas por procesos de la suite según su hook (última columna de cada línea)."""
    try:
        with open(ruta, encoding="utf-8", errors="replace") as f:
            return {linea.rstrip("\n").rsplit("\t", 1)[-1] for linea in f if "\t" in linea and "\tquien\t" not in linea}
    except FileNotFoundError:
        return set()


def quien_abrio_volumen(ruta: str) -> list[str]:
    """Qué órdenes abrieron algo bajo /Volumes, y desde dónde."""
    try:
        with open(ruta, encoding="utf-8", errors="replace") as f:
            return list(dict.fromkeys(linea.rstrip("\n").split("\t", 2)[-1] for linea in f if linea.split("\t")[1:2] == ["quien"]))
    except FileNotFoundError:
        return []


def aberturas_volumen(ruta: str) -> set[str]:
    """Aperturas bajo /Volumes registradas por el hook: la suite debe fallar si alguna."""
    try:
        with open(ruta, encoding="utf-8", errors="replace") as f:
            return {linea.rstrip("\n").rsplit("\t", 1)[-1] for linea in f
                    if linea.rstrip("\n").split("\t")[1:2] == ["volumen"]}
    except FileNotFoundError:
        return set()


_PLAZO_LSOF_S = 5.0
_EJECUTOR_LSOF = subprocess.run


def _lsof() -> str:
    """lsof por ruta absoluta: el PATH de un runner puede no incluir /usr/sbin. Sin él, la guardia no atribuye."""
    if not os.path.isfile(RUTA_LSOF) or not os.access(RUTA_LSOF, os.X_OK):
        raise RuntimeError(f"falta {RUTA_LSOF}: la guardia necesita lsof para atribuir los cambios")
    return RUTA_LSOF


def _ejecutar_lsof(argumentos: list[str]) -> subprocess.CompletedProcess:
    """Ejecuta lsof con un plazo fijo y un ejecutor sustituible por las pruebas.

    Si vence, lanza `TimeoutError` en vez de tratar el resultado como una lista vacía. Quien llama degrada
    informándolo (el muestreo se detiene y los tenedores se informan como no atribuibles); la detección principal
    es el hook de auditoría, que no depende de lsof.
    """
    orden = [_lsof(), *argumentos]
    try:
        return _EJECUTOR_LSOF(orden, capture_output=True, text=True, timeout=_PLAZO_LSOF_S)
    except subprocess.TimeoutExpired as error:
        raise TimeoutError(f"lsof no respondió en {_PLAZO_LSOF_S:g} s; no se puede atribuir con seguridad") from error


def muestrear_grupo(pgid: int, prefijos: tuple[str, ...] | None = None) -> set[str]:
    """Archivos vigilados que el grupo `pgid` tiene abiertos PARA ESCRIBIR (capa 2b).

    Solo cuenta el modo de escritura (`w` o `u` en lsof): que un test lea el CLI vivo no es escribirlo.
    lsof emite por descriptor los campos f (descriptor), a (modo de acceso) y n (ruta), en ese orden.
    """
    vigiladas = PREFIJOS if prefijos is None else prefijos
    r = _ejecutar_lsof(["-a", "-g", str(pgid), "-Ffan"])
    rutas, acceso = set(), None
    for linea in r.stdout.splitlines():
        if linea.startswith("f"):
            acceso = None
        elif linea.startswith("a"):
            acceso = linea[1:]
        elif linea.startswith("n") and acceso in ("w", "u") and linea[1:].startswith(vigiladas):
            rutas.add(linea[1:])
    return rutas


def _tenedores(rutas: list[str]) -> dict[str, set[int]]:
    """Pids que tienen abierta cada ruta; una sola llamada a lsof por lote de rutas."""
    mapa: dict[str, set[int]] = {}
    for i in range(0, len(rutas), 200):
        r = _ejecutar_lsof(["-F", "pn", "--", *rutas[i:i + 200]])
        pid = None
        for linea in r.stdout.splitlines():
            if linea.startswith("p"):
                pid = int(linea[1:]) if linea[1:].isdigit() else None
            elif linea.startswith("n") and pid is not None:
                mapa.setdefault(linea[1:], set()).add(pid)
    return mapa


def _pgid_de(pids: list[int]) -> dict[int, int]:
    if not pids:
        return {}
    if sys.platform == "darwin":
        return {pid: grupo for pid, (_padre, grupo, _estado) in procesos_bsd(pids).items()}
    salida = {}
    for linea in salida_ps_pid(pids, "pid=,pgid=").splitlines():
        partes = linea.split()
        if len(partes) == 2 and partes[0].isdigit() and partes[1].isdigit():
            salida[int(partes[0])] = int(partes[1])
    return salida


def clasificar(cambios: set[str], registro: set[str], muestreados: set[str], pgid: int) -> dict:
    """Separa los cambios en: suite (falla), externos (se ignoran) y no atribuibles (se informan).

    Con `degradado: True` avisa de que lsof no respondió y la atribución por tenedores no fue posible: los cambios
    pendientes se informan como no atribuibles en vez de fallar la suite. La detección principal no depende de
    lsof: el hook (capa 2a) ya registró toda escritura de Python de la suite.
    """
    res: dict = {"suite": [], "externos": [], "no_atribuibles": [], "degradado": False}
    pendientes = []
    # Escrituras efímeras (crear y borrar dentro del test): no aparecen en la diferencia de fotografías,
    # pero el hook (registro) o el muestreo sí las vieron. Todo lo registrado cuenta.
    for ruta in sorted(cambios | registro | muestreados):
        if excluida(ruta):
            continue
        if ruta in registro or ruta in muestreados:
            res["suite"].append(ruta)
        else:
            pendientes.append(ruta)
    archivos = [p for p in pendientes if os.path.isfile(p)]
    try:
        tenedores = _tenedores(archivos) if archivos else {}
    except TimeoutError:
        # lsof colgado o lento: sin tenedores no se puede atribuir; se informa, no se falla la suite.
        res["degradado"] = True
        tenedores = {}
    pids = sorted({p for s in tenedores.values() for p in s})
    grupos = _pgid_de(pids)
    for ruta in pendientes:
        pids_ruta = tenedores.get(ruta, set())
        if not pids_ruta:
            res["no_atribuibles"].append(ruta)
        elif any(grupos.get(p) == pgid for p in pids_ruta):
            res["suite"].append(ruta)
        else:
            res["externos"].append(ruta)
    return res


def _cerrar_grupo(proc: subprocess.Popen) -> None:
    """Si se cancela la suite, cierra también el archivo en curso: está en su propia sesión y nadie más se lo diría."""
    for senal in (signal.SIGTERM, signal.SIGKILL):
        if proc.poll() is not None:
            return
        try:
            os.killpg(proc.pid, senal)
            proc.wait(timeout=10)
        except (ProcessLookupError, subprocess.TimeoutExpired):
            continue


def ejecutar_vigilado(argv: list[str], env: dict, cwd: str, carpeta: str, nombre: str,
                      prefijos: tuple[str, ...] | None = None):
    """Lanza `argv` en sesión propia (grupo = su pid) y muestrea el grupo mientras vive.

    Salida a archivos (sin tuberías: no bloquea aunque supere 64 KB). Devuelve (CompletedProcess, pgid, muestreados)."""
    out_p = os.path.join(carpeta, f"{nombre}.out")
    err_p = os.path.join(carpeta, f"{nombre}.err")
    with open(out_p, "w", encoding="utf-8") as fo, open(err_p, "w", encoding="utf-8") as fe:
        proc = subprocess.Popen(argv, cwd=cwd, env=env, stdout=fo, stderr=fe, start_new_session=True)
        muestreados: set[str] = set()
        muestreo_vivo = True
        try:
            while proc.poll() is None:
                if muestreo_vivo:
                    try:
                        muestreados |= muestrear_grupo(proc.pid, prefijos)
                    except TimeoutError:
                        # lsof no respondió: el muestreo es la capa secundaria (el hook ya registró toda escritura
                        # python de la suite); se deja de muestrear este proceso en vez de gastar un plazo por muestra.
                        muestreo_vivo = False
                try:
                    proc.wait(timeout=INTERVALO_MUESTREO_S)   # al acabar no se espera el resto del intervalo
                except subprocess.TimeoutExpired:
                    pass
        finally:
            _cerrar_grupo(proc)
    with open(out_p, encoding="utf-8", errors="replace") as f:
        salida = f.read()
    with open(err_p, encoding="utf-8", errors="replace") as f:
        error = f.read()
    return subprocess.CompletedProcess(argv, proc.returncode, stdout=salida, stderr=error), proc.pid, muestreados


# --- Autocomprobación: raíces señuelo dentro del temporal de la suite, antes de cada corrida. ---

_ESCRIBE_INSTANTE = "import sys\nopen(sys.argv[1], 'w').write('canario')\n"
# Si la raíz faltara, el propio proceso vigilado la crea: así su mkdir también queda dentro del registro.
_ESCRIBE_CREANDO = ("import os, sys\nos.makedirs(os.path.dirname(sys.argv[1]), exist_ok=True)\n"
                    "open(sys.argv[1], 'w').write('canario')\n")
_ESCRIBE_Y_BORRA_CREANDO = ("import os, sys\nos.makedirs(os.path.dirname(sys.argv[1]), exist_ok=True)\n"
                            "open(sys.argv[1], 'w').write('canario')\nos.remove(sys.argv[1])\n")
# Retiene el archivo hasta que el verificador crea el archivo de parada (evento, no espera fija).
_RETIENE = ("import os, sys, time\nf = open(sys.argv[1], 'w'); f.write('canario'); f.flush()\n"
            "limite = time.monotonic() + 120\n"
            "while not os.path.exists(sys.argv[2]) and time.monotonic() < limite:\n    time.sleep(0.05)\n"
            "f.close()\n")
_ESPERA = "import sys, time\ntime.sleep(float(sys.argv[1]))\n"


def _ruta_canario(carpeta_raiz: str, etiqueta: str) -> str:
    """Ruta del canario de una comprobación dentro de una raíz señuelo (siempre bajo el temporal)."""
    return os.path.join(carpeta_raiz, f".canario-guarda-{os.getpid()}-{etiqueta}")


def _base_env(casa: str) -> dict:
    """Entorno base de los procesos de la autocomprobación: `casa` es el temporal, nunca la casa real."""
    return {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "PYTHONDONTWRITEBYTECODE": "1", "HOME": casa}


@contextmanager
def _canario(ruta: str):
    """Borra el canario del señuelo al salir, también si la comprobación lanza una excepción o falla.

    El señuelo vive en el temporal de la suite y `borrar_carpeta_guarda` retira la carpeta entera al final de la
    corrida. Las raíces reales no se siembran, así que aquí no hay nada que barrer ni que retirar.
    """
    try:
        yield ruta
    finally:
        _borrar(ruta)


def verificar_canarios(carpeta: str, hook_dir: str) -> tuple[list[str], list[str]]:
    """Autocomprobación de la detección. Devuelve (errores, avisos). Errores: la guardia no detecta lo que
    debe (la suite falla). Avisos: informativos.

    Se hace sobre raíces señuelo creadas bajo `carpeta/senuelos` (dentro del temporal de la suite, BRIDA_TMP),
    vigiladas con el mismo mecanismo que las raíces reales: hook (2a), muestreo (2b), fotografía y clasificación.
    Las raíces reales no se tocan: aquí no se crea, modifica ni borra nada en CASA, y los canarios antiguos de
    corridas muertas se dejan intactos.
    """
    senuelos = os.path.realpath(os.path.join(carpeta, "senuelos"))
    os.makedirs(senuelos, exist_ok=True)
    return _verificar_canarios(carpeta, hook_dir, senuelos)


def _verificar_canarios(carpeta: str, hook_dir: str, senuelos: str) -> tuple[list[str], list[str]]:
    errores: list[str] = []
    avisos: list[str] = []
    py = sys.executable
    base = _base_env(senuelos)
    prefijos = _prefijos(senuelos)
    for i, relativa in enumerate(RAICES_RELATIVAS):
        carpeta_raiz = os.path.join(senuelos, relativa)
        os.makedirs(carpeta_raiz, exist_ok=True)
        # A) Escritor de la suite que escribe y cierra al instante: debe ser detectado (si no, la suite falla).
        ruta = _ruta_canario(carpeta_raiz, f"{i}a")
        with _canario(ruta):
            reg = os.path.join(carpeta, f"canario-{i}a.reg")
            antes = fotografiar(senuelos)
            _, pgid, mues = ejecutar_vigilado([py, "-P", "-c", _ESCRIBE_CREANDO, ruta],
                                              entorno_vigilado(base, hook_dir, reg, prefijos),
                                              carpeta, carpeta, f"canario-{i}a", prefijos)
            cl = clasificar(cambios_entre(antes, fotografiar(senuelos)), leer_registro(reg), mues, pgid)
            if ruta not in cl["suite"]:
                errores.append(f"señuelo «{relativa}»: escritura de la suite NO detectada")
        # E) Escritor de la suite que crea y BORRA antes de acabar: solo lo registra el hook (si no, falla).
        ruta = _ruta_canario(carpeta_raiz, f"{i}e")
        with _canario(ruta):
            reg = os.path.join(carpeta, f"canario-{i}e.reg")
            antes = fotografiar(senuelos)
            _, pgid, mues = ejecutar_vigilado([py, "-P", "-c", _ESCRIBE_Y_BORRA_CREANDO, ruta],
                                              entorno_vigilado(base, hook_dir, reg, prefijos),
                                              carpeta, carpeta, f"canario-{i}e", prefijos)
            cl = clasificar(cambios_entre(antes, fotografiar(senuelos)), leer_registro(reg), mues, pgid)
            if ruta not in cl["suite"]:
                errores.append(f"señuelo «{relativa}»: escritura efímera de la suite NO detectada")
        # B) Escritor ajeno que retiene el archivo: NO debe atribuirse a la suite (se ignora como externo).
        #    Sincronizado por evento: el ajeno cierra cuando el verificador crea el archivo de parada.
        ruta = _ruta_canario(carpeta_raiz, f"{i}b")
        with _canario(ruta):
            reg = os.path.join(carpeta, f"canario-{i}b.reg")
            parada = os.path.join(carpeta, f"canario-{i}b.parada")
            antes = fotografiar(senuelos)
            ajeno = subprocess.Popen([py, "-P", "-c", _RETIENE, ruta, parada], env=base, start_new_session=True,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                _esperar_existe(ruta, 30.0)
                _, pgid, mues = ejecutar_vigilado([py, "-P", "-c", _ESPERA, "1"],
                                                  entorno_vigilado(base, hook_dir, reg, prefijos),
                                                  carpeta, carpeta, f"canario-{i}b", prefijos)
                cl = clasificar(cambios_entre(antes, fotografiar(senuelos)), leer_registro(reg), mues, pgid)
            finally:
                open(parada, "w", encoding="utf-8").close()
                try:
                    ajeno.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    ajeno.kill()
                    ajeno.wait()
            if ruta in cl["suite"]:
                errores.append(f"señuelo «{relativa}»: un escritor ajeno retenido se atribuyó a la suite")
            elif ruta not in cl["externos"]:
                avisos.append(f"señuelo «{relativa}»: escritor ajeno retenido sin tenedor visible")

    # C) Escritor ajeno que escribe y cierra antes de la fotografía: debe ser «no atribuible», sin fallo.
    carpeta_c = os.path.join(senuelos, RAICES_RELATIVAS[0])
    ruta = _ruta_canario(carpeta_c, "c")
    with _canario(ruta):
        reg = os.path.join(carpeta, "canario-c.reg")
        antes = fotografiar(senuelos)
        subprocess.run([py, "-P", "-c", _ESCRIBE_INSTANTE, ruta], env=base, start_new_session=True, check=False)
        _, pgid, mues = ejecutar_vigilado([py, "-P", "-c", _ESPERA, "0.5"],
                                          entorno_vigilado(base, hook_dir, reg, prefijos),
                                          carpeta, carpeta, "canario-c", prefijos)
        cl = clasificar(cambios_entre(antes, fotografiar(senuelos)), leer_registro(reg), mues, pgid)
        if ruta in cl["suite"]:
            errores.append("señuelo ajeno (cerrado): se atribuyó a la suite")
        elif ruta not in cl["no_atribuibles"]:
            avisos.append("señuelo ajeno (cerrado): no quedó como no atribuible")
    return errores, avisos


def borrar_carpeta_guarda(carpeta: str) -> None:
    """Quita la carpeta de trabajo de la guardia (hook, registros, canarios): no deja residuos aunque falle la suite."""
    shutil.rmtree(carpeta, ignore_errors=True)


def borrar_registro(ruta: str) -> None:
    """Quita el registro de escrituras de un archivo ya clasificado."""
    _borrar(ruta)


def _esperar_existe(ruta: str, segundos: float) -> None:
    limite = time.monotonic() + segundos
    while not os.path.exists(ruta) and time.monotonic() < limite:
        time.sleep(0.05)


def _borrar(ruta: str) -> None:
    try:
        os.remove(ruta)
    except FileNotFoundError:
        pass
