"""Datos del sistema: memoria, wired, procesos y puertos.

El menú se ejecuta cada 15 s. Antes cada pasada lanzaba `footprint` (94 ms por modelo cargado), `ps`, `lsof`,
`vm_stat` y `sysctl` (seis veces). Aquí se leen las mismas cifras de libproc y sysctl por ctypes:
`proc_pid_rusage` da `ri_phys_footprint` (la cifra de `footprint`, Metal incluido) en ~0,06 ms, y
`vm.page_wired_count` da el wired de `vm_stat`. Comprobado en un Mac con Apple Silicon.

La única lectura que lanza un proceso es `memoria_disponible`: `vm_stat` no expone las páginas inactivas por
sysctl y las guardias de generación y de pruebas pesadas necesitan la misma cifra (libres + inactivas +
especulativas + purgables), no solo las libres.
"""
from __future__ import annotations

import _socket   # el módulo `socket` cuesta 3,9 ms de importación (enum, selectors); `_socket`, 0,3
import ctypes
import os
import re
import struct
import subprocess

from .tabla_procesos import argumentos_de, procesos_bsd, ruta_lsof, salida_ps, salida_ps_pid

_libc = ctypes.CDLL(None)
_libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
# rusage_info_v4: uuid[16] y después campos de 64 bits; ri_phys_footprint es el octavo y
# ri_proc_start_abstime el noveno (<sys/resource.h>).
_RUSAGE_INFO_V4 = 4
_OFF_FOOTPRINT = 16 + 7 * 8
_OFF_INICIO = 16 + 8 * 8
_OFF_ESCRITO = 16 + 27 * 8   # ri_logical_writes
# proc_bsdinfo (<sys/proc_info.h>): pbi_status es el segundo campo de 32 bits y pbi_ppid, el quinto; SZOMB = 5.
_PROC_PIDTBSDINFO = 3
_TAMANO_BSDINFO = 136
_OFF_ESTADO_BSD = 4
_OFF_PADRE_BSD = 16
_SZOMB = 5
_PROC_FLAG_EXEC = 0x4000   # en pbi_flags, el primero: el proceso ya ha llegado a su `exec`
# proc_regionwithpathinfo (<sys/proc_info.h>): una región de memoria y el archivo que la respalda. La variante 22 salta
# de archivo en archivo sin recorrer el resto de la memoria; no está en la cabecera y, si falta, se recorre todo.
_PROC_PIDREGIONPATHINFO = 8
_PROC_PIDREGIONPATHINFO2 = 22
_TAMANO_REGION = 1272
_OFF_REGION_RESIDENTES = 36
_OFF_REGION_DIRECCION = 80
_OFF_REGION_RUTA = 248
# proc_fdinfo y socket_fdinfo (<sys/proc_info.h>): los descriptores de un proceso y, de cada socket TCP, sus dos puertos,
# en orden de red dentro de un campo de 32 bits.
_PROC_PIDLISTFDS = 1
_PROC_PIDFDSOCKETINFO = 3
_PROX_FDTYPE_SOCKET = 2
_SOCKINFO_TCP = 2
_SOCKINFO_UN = 3
_TAMANO_FDINFO = 8
_TAMANO_SOCKET = 792
_OFF_SOCKET_TIPO = 256
_OFF_SOCKET_REMOTO = 264
_OFF_SOCKET_LOCAL = 268
_OFF_SOCKET_VERSION = 288     # insi_vflag: el bit 1 dice que recibe IPv4
_OFF_SOCKET_DIRECCION = 312   # 16 bytes; una IPv4 va en los cuatro últimos
_OFF_SOCKET_ESTADO = 344      # tcpsi_state: 1 escucha, 4 conectado
_OFF_SOCKET_ARCHIVO = 280     # sockaddr_un: su largo, su familia y la ruta


def sysctl_u64(nombre: str) -> int | None:
    valor, largo = ctypes.c_uint64(0), ctypes.c_size_t(8)
    if _libc.sysctlbyname(nombre.encode(), ctypes.byref(valor), ctypes.byref(largo), None, 0) != 0:
        return None
    return valor.value


_RAM = sysctl_u64("hw.memsize") or 0
_PAGINA = sysctl_u64("hw.pagesize") or 16384


def ram_total_gib() -> int:
    return int(_RAM / 1024**3)


def wired_gib() -> float | None:
    paginas = sysctl_u64("vm.page_wired_count")
    return None if paginas is None else round(paginas * _PAGINA / 1024**3, 1)


_HOST_VM_INFO64 = 4
_INTS_VM_STATISTICS64 = 38   # vm_statistics64_data_t, en enteros de 32 bits


def memoria_usada_gib() -> float | None:
    """La memoria en uso de todo el Mac, con la cuenta del Monitor de Actividad: lo de las apps, lo fijado y lo comprimido.
    La caché de archivos no cuenta: macOS la suelta en cuanto hace falta. `None` si no se puede leer."""
    datos = ctypes.create_string_buffer(_INTS_VM_STATISTICS64 * 4)
    cuantos = ctypes.c_uint(_INTS_VM_STATISTICS64)
    try:
        if _libc.host_statistics64(_libc.mach_host_self(), _HOST_VM_INFO64, datos, ctypes.byref(cuantos)) != 0:
            return None
    except AttributeError:
        return None
    fijas, = struct.unpack_from("<I", datos.raw, 12)
    purgables, = struct.unpack_from("<I", datos.raw, 88)
    comprimidas, = struct.unpack_from("<I", datos.raw, 128)
    de_apps, = struct.unpack_from("<I", datos.raw, 140)
    return round((max(0, de_apps - purgables) + fijas + comprimidas) * _PAGINA / 1024**3, 1)


def memoria_disponible() -> dict | None:
    """Lo que macOS puede entregar sin swap, con la misma lectura que la ventana de Splash: libres + inactivas +
    especulativas + purgables de `vm_stat`. Una sola fuente para todas las guardias; None si no se puede medir
    (entonces deciden ellas, nunca se supone memoria libre)."""
    try:
        salida = subprocess.run(["vm_stat"], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    tamano = re.search(r"page size of (\d+) bytes", salida)
    if not tamano:
        return None
    pagina = int(tamano.group(1))
    paginas = {}
    for linea in salida.splitlines():
        m = re.match(r"Pages (free|inactive|speculative|purgeable):\s+(\d+)\.", linea)
        if m:
            paginas[m.group(1)] = int(m.group(2))
    if not paginas:
        return None
    def gib(n: int) -> float:
        return round(n * pagina / 1024**3, 1)
    return {"libre_gib": gib(paginas.get("free", 0)),
            "inactiva_gib": gib(paginas.get("inactive", 0)),
            "disponible_gib": gib(sum(paginas.get(k, 0) for k in ("free", "inactive", "speculative", "purgeable")))}


def _rusage(pid: int) -> bytes | None:
    buf = ctypes.create_string_buffer(4096)   # holgado para cualquier versión de rusage_info
    if _libproc.proc_pid_rusage(int(pid), _RUSAGE_INFO_V4, buf) != 0:
        return None
    return buf.raw


def es_zombi(pid: int) -> bool:
    """¿El hijo terminó y no fue recogido? Un zombi conserva su marca de inicio, pero no está en ejecución.

    `proc_pid_rusage` sigue devolviendo la marca de inicio de un zombi, por eso `inicio()` sola
    hacía «vivo» a un proceso ya terminado y un trabajo cancelado quedaba en «cancelando».
    Un zombi tiene rusage pero `proc_pidinfo` falla (o su estado es SZOMB). Sin rusage el proceso no
    existe: eso no es un zombi, y `inicio()` ya lo trata como muerto.
    """
    if _rusage(pid) is None:
        return False
    buf = ctypes.create_string_buffer(_TAMANO_BSDINFO)
    if _libproc.proc_pidinfo(int(pid), _PROC_PIDTBSDINFO, 0, buf, _TAMANO_BSDINFO) <= 0:
        return True
    return struct.unpack_from("<I", buf.raw, _OFF_ESTADO_BSD)[0] == _SZOMB


def huella_gib(pid: int) -> float | None:
    """Memoria física real del proceso (incluye los búferes de Metal, que el RSS no cuenta)."""
    raw = _rusage(pid)
    return None if raw is None else round(struct.unpack_from("<Q", raw, _OFF_FOOTPRINT)[0] / 1024**3, 1)


def escrito_bytes(pid: int) -> int | None:
    """Lo que ha escrito el proceso en disco desde que empezó, también en archivos que ya borró."""
    raw = _rusage(pid)
    return None if raw is None else struct.unpack_from("<Q", raw, _OFF_ESCRITO)[0]


# Motores cuyo backend es un adaptador o lanzador y cuya memoria vive en otros procesos de su árbol. Su huella es la del
# árbol entero, desde el líder de su grupo (el gestor arranca cada backend en su propia sesión):
# - Magnitude: adaptador → `serve` → servicio → motor; la del adaptador sería ~0;
# - Ollama: adaptador → `ollama serve` → `ollama runner`, que es quien tiene el modelo;
# - megakernel: lanzador → `mkserve serve` → motor y frontal; el puerto lo escucha el frontal.
MOTORES_HUELLA_ARBOL = frozenset({"magnitude", "megakernel", "ollama", "splash"})  # splash: el motor es el hijo serve-native


def descendientes(pid: int) -> set[int]:
    """`pid`, si vive, y todos sus descendientes (por ppid). Lanza `OSError` si no se puede leer la tabla de procesos."""
    tabla = procesos_bsd()
    if not tabla:
        raise OSError("la tabla de procesos no se deja leer")
    hijos: dict[int, list[int]] = {}
    for p, (padre, *_resto) in tabla.items():
        hijos.setdefault(padre, []).append(p)
    vistos, pendientes = set(), [int(pid)] if int(pid) in tabla else []
    while pendientes:
        p = pendientes.pop()
        if p not in vistos:
            vistos.add(p)
            pendientes += hijos.get(p, [])
    return vistos


def _raiz_del_grupo(pid: int) -> int:
    """El líder del grupo de procesos de `pid` si `pid` desciende de él (el backend que arrancó el gestor en su propia
    sesión); si no, el propio `pid`. Nunca launchd ni un grupo ajeno."""
    try:
        lider = os.getpgid(int(pid))
    except OSError:
        return int(pid)
    if lider > 1 and lider != int(pid) and int(pid) in descendientes(lider):
        return lider
    return int(pid)


def huella_motor_gib(pid: int, motor: str | None) -> float | None:
    """La huella del backend de un motor: la de su PID o, en MOTORES_HUELLA_ARBOL, la suma de su árbol de procesos."""
    if motor not in MOTORES_HUELLA_ARBOL:
        return huella_gib(pid)
    return huella_arbol_gib(_raiz_del_grupo(pid))


def huella_arbol_gib(pid: int) -> float | None:
    """La memoria de un proceso y de todo lo que ha arrancado; `None` si ninguno se deja leer."""
    total, alguno = 0, False
    for p in descendientes(pid):
        raw = _rusage(p)
        if raw is not None:
            total += struct.unpack_from("<Q", raw, _OFF_FOOTPRINT)[0]
            alguno = True
    return round(total / 1024**3, 1) if alguno else None


# De esos, los que pueden servir un GGUF mapeado desde un hijo: su huella no cuenta esos pesos y hay que medirlos. Los
# demás copian los pesos a su memoria.
MOTORES_MAPEAN_EN_EL_ARBOL = frozenset({"magnitude", "ollama"})


def _region(pid: int, desde: int, tipo: int) -> tuple[int, int, int, str] | None:
    """(dirección, tamaño, bytes residentes, archivo) de la primera región desde esa dirección."""
    buf = ctypes.create_string_buffer(_TAMANO_REGION)
    if _libproc.proc_pidinfo(int(pid), tipo, ctypes.c_uint64(desde), buf, _TAMANO_REGION) != _TAMANO_REGION:
        return None
    residentes, = struct.unpack_from("<I", buf.raw, _OFF_REGION_RESIDENTES)
    direccion, tamano = struct.unpack_from("<QQ", buf.raw, _OFF_REGION_DIRECCION)
    ruta = buf.raw[_OFF_REGION_RUTA:].split(b"\0", 1)[0].decode("utf-8", "replace")
    return direccion, tamano, residentes * _PAGINA, ruta


_BLOB_DEL_HUB = re.compile(r"/blobs/(?:[0-9a-f]{2}/)?[0-9a-f]{64}$")


def _es_archivo_de_pesos(ruta: str) -> bool:
    """Un GGUF, también sin extensión: los blobs de Ollama y los de la caché de Hugging Face, que se llaman como su SHA-256."""
    return ruta.lower().endswith(".gguf") or "/blobs/sha256-" in ruta or bool(_BLOB_DEL_HUB.search(ruta))


def _pesos_mapeados_de(pid: int) -> dict[str, int] | None:
    """Bytes en RAM de cada archivo de pesos que mapea ese proceso; `None` si no se deja leer."""
    if _region(pid, 0, _PROC_PIDREGIONPATHINFO) is None:
        return None
    rapido = _region(pid, 0, _PROC_PIDREGIONPATHINFO2) is not None
    pesos: dict[str, int] = {}
    desde = 0
    while region := _region(pid, desde, _PROC_PIDREGIONPATHINFO2 if rapido else _PROC_PIDREGIONPATHINFO):
        direccion, tamano, _, ruta = region
        if direccion + tamano <= desde:
            break
        desde = direccion + tamano
        if _es_archivo_de_pesos(ruta):
            medida = _region(pid, direccion, _PROC_PIDREGIONPATHINFO)
            if medida and medida[0] == direccion:
                pesos[ruta] = pesos.get(ruta, 0) + medida[2]
    return pesos


def pesos_mapeados(pid: int, motor: str | None) -> dict[str, int] | None:
    """Bytes en RAM por archivo de pesos que mapea el árbol de un motor de MOTORES_MAPEAN_EN_EL_ARBOL, la misma cuenta
    que hace la barra de menús. `None` si no aparece ninguno y algún proceso no se dejó leer: no se sabe si los hay."""
    if motor not in MOTORES_MAPEAN_EN_EL_ARBOL:
        return {}
    mapas = [_pesos_mapeados_de(p) for p in descendientes(_raiz_del_grupo(pid))]
    pesos: dict[str, int] = {}
    for mapa in mapas:
        for ruta, tamano in (mapa or {}).items():
            pesos[ruta] = max(pesos.get(ruta, 0), tamano)
    return pesos if pesos or None not in mapas else None


def inicio(pid: int) -> int | None:
    """Marca de inicio del proceso: distingue un PID reutilizado de su dueño anterior."""
    raw = _rusage(pid)
    return None if raw is None else struct.unpack_from("<Q", raw, _OFF_INICIO)[0]


def ruta_ejecutable(pid: int) -> str | None:
    """El archivo que ejecuta el proceso, según el núcleo: el nombre que se da a sí mismo no cuenta."""
    buf = ctypes.create_string_buffer(4096)   # PROC_PIDPATHINFO_MAXSIZE
    return os.fsdecode(buf.value) if _libproc.proc_pidpath(int(pid), buf, len(buf)) > 0 else None


def _de_que_motor(pid: int | None) -> list[str]:
    """[motor, versión, …] de la carpeta de la que salió el programa de un proceso: `<motores>/splash/1.9.1/…`."""
    from . import rutas
    ruta = ruta_ejecutable(pid) if pid else None
    raiz = os.path.realpath(rutas.RUNTIMES) + os.sep
    partes = [p for p in ruta[len(raiz):].split(os.sep) if p != "versiones"] if ruta and ruta.startswith(raiz) else []
    return partes if len(partes) > 2 and re.search(r"\d", partes[1]) else []


def version_en_marcha(pid: int | None) -> str | None:
    """La versión del motor que está corriendo. `None` si no se abrió de una carpeta con versión."""
    return (_de_que_motor(pid) or [None, None])[1]


def carpeta_en_marcha(pid: int | None) -> str | None:
    """El nombre de la carpeta del motor que está corriendo."""
    return (_de_que_motor(pid) or [None])[0]


def vivo(pid: int) -> bool:
    try:
        os.kill(int(pid), 0)
        return True
    except OSError:
        return False


def _conexion(espera: float):
    s = _socket.socket(_socket.AF_INET, _socket.SOCK_STREAM)
    s.settimeout(espera)
    return s


def oyentes(puerto: int) -> list[int] | None:
    """Los procesos de esta cuenta que reciben lo que se manda a 127.0.0.1:puerto, de menor a mayor PID: los que escuchan en
    esa dirección o, si no hay ninguno, en todas. Vacío si no es ninguno (puede ser un programa de otra cuenta, cuyos
    sockets el núcleo no enseña) y `None` si no se puede saber, que no es lo mismo. Sin lanzar nada: tarda milisegundos
    también con el Mac cargado."""
    try:
        pids = sorted(procesos_bsd())
    except OSError:
        return None
    if not pids:
        return None
    en_loopback, en_todas, ilegible = [], [], False
    for pid in pids:
        donde = _escucha_en(pid, puerto)
        if donde is None:
            ilegible = ilegible or _de_esta_cuenta(pid)
        elif donde and not _es_copia(pid):
            (en_loopback if donde == "loopback" else en_todas).append(pid)
    hallados = en_loopback or en_todas
    return None if not hallados and ilegible else hallados


def _de_esta_cuenta(pid: int) -> bool:
    """Si el proceso, que no se dejó leer, sigue vivo y es de esta cuenta. Los de otra nunca se dejan."""
    buf = ctypes.create_string_buffer(_TAMANO_BSDINFO)
    return (_libproc.proc_pidinfo(int(pid), _PROC_PIDTBSDINFO, ctypes.c_uint64(0), buf, _TAMANO_BSDINFO) > 0
            and struct.unpack_from("<I", buf.raw, _OFF_ESTADO_BSD)[0] != _SZOMB)


def _escucha_en(pid: int, puerto: int) -> str | None:
    """Cómo escucha `pid` en `puerto`: «loopback», «todas» o «» si no escucha; `None` si no se deja leer."""
    sockets = _sockets(pid)
    if sockets is None:
        return None
    donde = {s[2] for s in sockets if s[0] == int(puerto) and s[2] in ("loopback", "todas")}
    return "loopback" if "loopback" in donde else "todas" if donde else ""


def dueno_del_socket(ruta: str) -> int | None:
    """El proceso de esta cuenta que tiene abierto ese socket de archivo; 0 si no hay ninguno y `None` si no se puede saber.
    No se conecta: un servicio que se apaga por reposo contaría la conexión como uso."""
    rutas_, ilegible = {os.fsencode(ruta), os.fsencode(os.path.realpath(ruta))}, False
    try:
        pids = sorted(procesos_bsd())
    except OSError:
        return None
    for pid in pids:
        sockets = _sockets(pid)
        if sockets is None:
            ilegible = ilegible or _de_esta_cuenta(pid)
        elif any(s[3] and s[3] in rutas_ for s in sockets):   # los que no tienen nombre la llevan vacía
            return pid
    return None if ilegible or not pids else 0


def conexiones(puerto: int) -> int | None:
    """Los extremos conectados ahora con ese puerto TCP en los procesos de esta cuenta; `None` si no se puede saber."""
    try:
        sockets = [_sockets(pid) for pid in procesos_bsd()]
    except OSError:
        return None
    if not any(sockets):
        return None
    return sum(1 for suyos in sockets for s in suyos or () if s[2] == "conectado" and int(puerto) in s[:2])


def _puertos_tcp(pid: int):
    """(puerto local, puerto remoto) de cada socket TCP del proceso; nada si es de otra persona o ya no está."""
    return [s[:2] for s in _sockets(pid) or () if s[3] is None]


def _sockets(pid: int) -> list[tuple[int, int, str, bytes | None]] | None:
    """(puerto local, puerto remoto, estado, ruta) de cada socket TCP o de archivo del proceso; `None` si no se deja leer. El
    estado es «loopback» o «todas» si escucha donde llega lo que se manda a 127.0.0.1, «conectado», «cerrada» si ya la
    cerró el otro lado, o vacío; solo los de archivo tienen ruta."""
    largo = _libproc.proc_pidinfo(int(pid), _PROC_PIDLISTFDS, ctypes.c_uint64(0), None, 0)
    if largo <= 0:   # uno legible siempre dice algún byte, aunque no tenga nada abierto
        return None
    lista = ctypes.create_string_buffer(largo)
    leidos = _libproc.proc_pidinfo(int(pid), _PROC_PIDLISTFDS, ctypes.c_uint64(0), lista, largo)
    info, sockets = ctypes.create_string_buffer(_TAMANO_SOCKET), []
    for descriptor, tipo in struct.iter_unpack("<iI", lista.raw[:max(leidos, 0) // _TAMANO_FDINFO * _TAMANO_FDINFO]):
        if tipo != _PROX_FDTYPE_SOCKET or _libproc.proc_pidfdinfo(
                int(pid), descriptor, _PROC_PIDFDSOCKETINFO, info, _TAMANO_SOCKET) != _TAMANO_SOCKET:
            continue
        crudo = info.raw
        clase, = struct.unpack_from("<I", crudo, _OFF_SOCKET_TIPO)
        if clase == _SOCKINFO_TCP:
            local, remoto = (struct.unpack_from(">H", crudo, campo)[0] for campo in (_OFF_SOCKET_LOCAL, _OFF_SOCKET_REMOTO))
            sockets.append((local, remoto, _estado_tcp(crudo), None))
        elif clase == _SOCKINFO_UN:
            suyo = crudo[_OFF_SOCKET_ARCHIVO:]
            sockets.append((0, 0, "", suyo[2:max(2, suyo[0])].split(b"\0", 1)[0]))
    return sockets


def _estado_tcp(crudo: bytes) -> str:
    estado, = struct.unpack_from("<I", crudo, _OFF_SOCKET_ESTADO)
    if estado == 4:
        return "conectado"
    if estado == 5:   # TSI_S_CLOSE_WAIT
        return "cerrada"
    if estado != 1 or not crudo[_OFF_SOCKET_VERSION] & 1:
        return ""
    direccion = crudo[_OFF_SOCKET_DIRECCION:_OFF_SOCKET_DIRECCION + 16]
    return "loopback" if direccion[12:] == b"\x7f\0\0\x01" else "" if any(direccion) else "todas"


def cliente_de(puerto: int, servidor: int) -> int | None:
    """El proceso, que no sea este, conectado desde `puerto` al puerto `servidor` de este Mac. Se lee del núcleo, sin
    lanzar nada: tarda milisegundos también con el Mac cargado."""
    par = (int(puerto), int(servidor))
    for pid in procesos_bsd():
        if pid != os.getpid() and not _es_copia(pid) and par in _puertos_tcp(pid):
            return None if _es_propia(par) else pid
    return None


def con_clientes(servidor: int) -> bool:
    """Si algún programa de la persona, que no sea este, tiene una conexión abierta con el puerto `servidor`: quien está
    esperando la respuesta de un modelo la tiene. Una que el servidor ya ha cerrado no espera nada: es la copia que se queda
    un programa lanzado desde aquí justo al abrirla."""
    return any(s[3] is None and s[1] == int(servidor) and s[2] != "cerrada" and not _es_propia(s[:2])
               for pid in procesos_bsd() if pid != os.getpid() and not _es_copia(pid) for s in _sockets(pid) or ())


def _es_copia(pid: int) -> bool:
    """Lo ha lanzado este proceso y aún no ha llegado a su `exec`: hasta entonces tiene una copia de sus conexiones, también de
    las que aquí ya se han cerrado, y no es cliente de nadie. Se mira antes que sus conexiones."""
    buf = ctypes.create_string_buffer(_TAMANO_BSDINFO)
    if _libproc.proc_pidinfo(int(pid), _PROC_PIDTBSDINFO, ctypes.c_uint64(0), buf, _TAMANO_BSDINFO) <= 0:
        return False
    return (struct.unpack_from("<I", buf.raw, _OFF_PADRE_BSD)[0] == os.getpid()
            and not struct.unpack_from("<I", buf.raw)[0] & _PROC_FLAG_EXEC)


def _es_propia(par: tuple[int, int]) -> bool:
    """La conexión es de este proceso, aunque también la tenga otro que se lanzó desde aquí."""
    return par in _puertos_tcp(os.getpid())


def escucha_el_proceso(puerto: int, pid: int) -> bool | None:
    """¿Quien recibe lo que se manda a 127.0.0.1:puerto es `pid` o un descendiente suyo? `None` si no se puede saber, que no
    es un «no» (revisión de seguridad: que un proceso que ocupe antes el puerto no reciba el token ni el audio de un
    servicio del gestor). Solo se leen el parentesco y los sockets."""
    if int(pid) <= 1:
        return False
    try:
        familia = descendientes(pid)
    except OSError:
        return None
    en_todas = ilegible = False
    for suyo in familia:
        donde = _escucha_en(suyo, puerto)
        if donde == "loopback":
            return True
        en_todas = en_todas or donde == "todas"
        ilegible = ilegible or donde is None and vivo(suyo) and not es_zombi(suyo)
    if en_todas:   # otro programa puede escuchar en 127.0.0.1, y entonces lo recibe él
        quienes = oyentes(puerto)
        return None if quienes is None else any(q in familia for q in quienes)
    return None if ilegible else False


def puerto_real(pid: int, esperado: int) -> int | None:
    """El puerto en que escucha `pid` (o un descendiente) cuando no es el `esperado`; `None` si no hay uno solo.

    Un proceso arrancado para el puerto esperado aún puede estar cargando con otro interno ya abierto: si su orden
    nombra el esperado, no hay nada que corregir."""
    try:
        tabla = salida_ps(["ps", "-axo", "pid=,ppid=,command="], timeout=10)
        escuchas = salida_ps([ruta_lsof(), "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpn"], timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return None
    filas = {int(c[0]): (int(c[1]), c[2]) for c in (linea.split(None, 2) for linea in tabla.splitlines())
             if len(c) == 3 and c[0].isdigit() and c[1].isdigit()}
    arbol = {int(pid)}
    while nuevos := {hijo for hijo, (padre, _) in filas.items() if padre in arbol} - arbol:
        arbol |= nuevos
    if any(re.search(rf"(?<!\d){int(esperado)}(?!\d)", filas[p][1]) for p in arbol if p in filas):
        return None
    puertos, actual = set(), None
    for linea in escuchas.splitlines():
        if linea.startswith("p"):
            actual = int(linea[1:])
        elif linea.startswith("n") and actual in arbol and (m := re.search(r":(\d+)$", linea)):
            puertos.add(int(m.group(1)))
    return puertos.pop() if len(puertos) == 1 and esperado not in puertos else None


def nombre_de(pid: int) -> str:
    """El nombre del programa de un proceso, sin su ruta ni sus argumentos; vacío si ya no está. Si `ps` no contesta, lo
    dice el núcleo."""
    try:
        return os.path.basename(salida_ps_pid(int(pid), "comm=", timeout=5).strip())
    except (OSError, subprocess.TimeoutExpired):
        return os.path.basename(ruta_ejecutable(pid) or "")
    except ValueError:
        return ""


def escucha(puerto: int, espera: float = 0.05) -> bool:
    """¿Hay algo escuchando en 127.0.0.1:puerto? Un connect rechazado tarda microsegundos."""
    s = _conexion(espera)
    try:
        return s.connect_ex(("127.0.0.1", int(puerto))) == 0
    finally:
        s.close()


def http_json(puerto: int, ruta: str, espera: float = 2.0, *, tarda: bool = False):
    """GET a 127.0.0.1:puerto y JSON de la respuesta, o None. Sin urllib (12,8 ms solo en importarlo):
    HTTP/1.1 con `Connection: close` y soporte de `chunked`, suficiente para los /health de los motores. Con `tarda`, el que
    escucha y no contesta a tiempo lanza `TimeoutError`: no es que no lo haya."""
    import json

    from . import claves_motor
    s = _conexion(espera)
    try:
        s.connect(("127.0.0.1", int(puerto)))
        s.sendall(f"GET {ruta} HTTP/1.1\r\nHost: 127.0.0.1:{int(puerto)}\r\nAccept: application/json\r\n"
                  f"{claves_motor.cabecera(puerto)}Connection: close\r\n\r\n".encode())
        partes = []
        while True:
            bloque = s.recv(65536)
            if not bloque:
                break
            partes.append(bloque)
            if sum(map(len, partes)) > 4 * 1024 * 1024:   # un /health nunca es tan grande
                return None
    except OSError as error:
        if tarda and isinstance(error, TimeoutError | ConnectionResetError | BrokenPipeError):
            raise TimeoutError from error
        return None
    finally:
        s.close()
    crudo = b"".join(partes)
    cabecera, _, cuerpo = crudo.partition(b"\r\n\r\n")
    lineas = cabecera.split(b"\r\n")
    try:
        codigo = int(lineas[0].split()[1])
    except (IndexError, ValueError):
        return None
    if not 200 <= codigo < 300:
        return None
    if any(l.lower().startswith(b"transfer-encoding:") and b"chunked" in l.lower() for l in lineas[1:]):
        datos, resto = b"", cuerpo
        while resto:
            tam, _, resto = resto.partition(b"\r\n")
            try:
                n = int(tam.split(b";")[0], 16)
            except ValueError:
                return None
            if n == 0:
                break
            datos, resto = datos + resto[:n], resto[n + 2:]
        cuerpo = datos
    try:
        return json.loads(cuerpo.decode("utf-8", "replace"))
    except ValueError:
        return None


def pids_en_escucha(puertos: list[int]) -> dict[int, int]:
    """puerto → PID que escucha, para enseñar su memoria. Usa lsof (~60 ms): quien llame debe cachear el resultado. Vacío
    también si no contesta: quien decida algo usa `oyentes`."""
    import subprocess
    if not puertos:
        return {}
    args = [ruta_lsof(), "-nP", "-sTCP:LISTEN", "-Fpn"]
    for p in puertos:
        args += ["-iTCP:%d" % int(p)]
    try:
        out = salida_ps(args, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return {}
    res, pid = {}, None
    for linea in out.splitlines():
        if linea.startswith("p"):
            pid = int(linea[1:])
        elif linea.startswith("n") and pid:
            try:
                res.setdefault(int(linea.rsplit(":", 1)[1]), pid)
            except ValueError:
                pass
    return res


def orden_de(pid: int) -> str:
    """Línea de órdenes de un PID (para revalidar antes de cerrarlo). Si `ps` no contesta, la dice el núcleo."""
    try:
        return salida_ps_pid(int(pid), timeout=5).strip()
    except (OSError, subprocess.TimeoutExpired):
        return " ".join(argumentos_de(pid))
    except ValueError:
        return ""


def _presion_de_prueba() -> int | None:
    """Nivel de presión fijado por una prueba aislada con `BRIDA_PRESION_PRUEBA` (1, 2 o 4).

    Solo vale dentro del aislamiento validado (`rutas.PRUEBA`); fuera de él, o con otro valor, se mide el kernel.
    """
    from . import rutas

    valor = os.environ.get("BRIDA_PRESION_PRUEBA")
    if not rutas.PRUEBA or valor not in ("1", "2", "4"):
        return None
    return int(valor)


def presion_memoria() -> int | None:
    """Nivel de presión de memoria del kernel: 1 normal, 2 aviso, 4 crítica (`kern.memorystatus_vm_pressure_level`).

    En una prueba aislada, `BRIDA_PRESION_PRUEBA` fija el nivel.
    """
    if (fijada := _presion_de_prueba()) is not None:
        return fijada
    v = sysctl_u64("kern.memorystatus_vm_pressure_level")
    return None if v is None else int(v & 0xFFFFFFFF)


def swap_gib() -> dict | None:
    """Swap en uso y total (`vm.swapusage`, struct xsw_usage: total, disponible y usado en bytes)."""
    buf, largo = ctypes.create_string_buffer(64), ctypes.c_size_t(64)
    if _libc.sysctlbyname(b"vm.swapusage", buf, ctypes.byref(largo), None, 0) != 0 or largo.value < 24:
        return None
    total, _, usado = struct.unpack_from("<QQQ", buf.raw, 0)
    return {"usado_gib": round(usado / 1024**3, 2), "total_gib": round(total / 1024**3, 2)}
