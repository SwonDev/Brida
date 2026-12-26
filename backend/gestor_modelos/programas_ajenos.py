"""Los programas que tienen un modelo en la memoria de este Mac y no los abrió Brida.

Se miran en vivo y sin lanzar nada: libproc dice cuánto ocupa cada proceso, qué archivos tiene mapeados y quién lo
abrió. Un proceso cuenta como modelo por lo que es, no por cómo se llama: tiene en memoria un archivo de pesos o una
biblioteca de modelos, o su programa es un motor conocido. Así se ve también el que abre otra persona, otra app o un
guion, con el nombre que sea.

Es de Brida lo que escucha en uno de sus puertos, lo que ella apuntó al cargarlo o al lanzar un trabajo y todo lo que
cuelgue de ello. Lo demás es ajeno: ocupa sitio igual, se cuenta en el reparto y nunca se apaga para hacer hueco.

`ram_gib` es la huella del proceso más los pesos que mapea del disco, que la huella no cuenta. Un archivo que ya cuenta
otro proceso no se suma otra vez.
"""
from __future__ import annotations

import os
import re
import struct
from collections.abc import Callable, Iterable
from dataclasses import dataclass

from . import procesos
from .tabla_procesos import argumentos_de, procesos_bsd

# Por debajo no hay un modelo que quite sitio: es un servidor en reposo, una ventana o quien lanzó al que sí lo tiene.
MINIMO_GIB = 0.5
_GIB = 1024 ** 3
_OFF_RESIDENTE = 16 + 6 * 8   # ri_resident_size, en rusage_info_v4

# Con una de estas bibliotecas dentro, un proceso de ese tamaño está ejecutando un modelo.
_BIBLIOTECAS = re.compile(r"/(libmlx\.dylib|mlx\.metallib|libllama[^/]*\.dylib|libggml[^/]*\.(?:dylib|so)|ggml-metal[^/]*|"
                          r"libwhisper[^/]*\.dylib|libtorch_cpu\.dylib|libonnxruntime[^/]*\.dylib)$")
# Los motores que no dejan ver ni sus pesos ni su biblioteca. Se busca en el programa y sus primeros argumentos.
_MOTORES = re.compile(r"(?:^|[/ ])(llama-server|llamafile|koboldcpp|ollama runner|serve-native|omlx-server|omlx serve|mlx-serve|"
                      r"mlx_lm[. ]|mlx_vlm[. ]|qwg serve|strata serve|mtplx serve|mtplx\.server|sd-server|mkserve|nano session|"
                      r"vllm serve|vllm-mlx|rapid-mlx|local-ai)")
_APLICACION = re.compile(r"/([^/]+)\.app/Contents/")
# El modelo que nombra la orden. Solo sale su nombre: la orden entera la escribió otro y puede llevar una clave.
_CON_MODELO = frozenset({"-m", "--model", "--model-path", "--model_path"})
_NOMBRE_OPACO = re.compile(r"(?:sha256-)?[0-9a-f]{32,}")


@dataclass(frozen=True)
class Brida:
    """Con qué se reconoce lo que ya cuenta Brida (sus modelos y servicios) y los trabajos que ha lanzado."""

    puertos: frozenset[int] = frozenset()
    sockets: frozenset[str] = frozenset()
    modelos: frozenset[int] = frozenset()
    trabajos: frozenset[int] = frozenset()


def _medida(pid: int) -> tuple[float, float] | None:
    """(huella, residente) en GiB; `None` si no se deja leer."""
    raw = procesos._rusage(pid)
    if raw is None:
        return None
    return (struct.unpack_from("<Q", raw, procesos._OFF_FOOTPRINT)[0] / _GIB,
            struct.unpack_from("<Q", raw, _OFF_RESIDENTE)[0] / _GIB)


def _mapa(pid: int) -> tuple[dict[str, int], bool]:
    """Los pesos que mapea el proceso (bytes en memoria por archivo) y si tiene dentro una biblioteca de modelos."""
    pesos, biblioteca, desde = {}, False, 0
    tipo = procesos._PROC_PIDREGIONPATHINFO2 if procesos._region(pid, 0, procesos._PROC_PIDREGIONPATHINFO2) \
        else procesos._PROC_PIDREGIONPATHINFO
    while region := procesos._region(pid, desde, tipo):
        direccion, tamano, _, ruta = region
        if direccion + tamano <= desde:
            break
        desde = direccion + tamano
        if procesos._es_archivo_de_pesos(ruta):
            medida = procesos._region(pid, direccion, procesos._PROC_PIDREGIONPATHINFO)
            if medida and medida[0] == direccion:
                pesos[ruta] = pesos.get(ruta, 0) + medida[2]
        elif not biblioteca and _BIBLIOTECAS.search(ruta):
            biblioteca = True
    return pesos, biblioteca


def _es_motor(argumentos: list[str]) -> bool:
    """Si lo que se ejecuta es un motor conocido. Se mira el programa y tres argumentos: más adelante, un guion que solo
    nombra a un motor pasaría por él."""
    if not argumentos:
        return False
    programa = os.path.basename(argumentos[0])
    return _MOTORES.search(" ".join([programa, *(os.path.basename(a) if a.startswith("/") else a
                                                for a in argumentos[1:4])])) is not None


def modelo_de(argumentos: list[str], pesos: Iterable[str] = ()) -> str | None:
    """El nombre del modelo, sin su ruta: el que dice la orden o el del archivo de pesos. `None` si no dice nada."""
    dichos = []
    for i, argumento in enumerate(argumentos):
        clave, igual, valor = argumento.partition("=")
        if clave in _CON_MODELO:
            dichos.append(valor if igual else argumentos[i + 1] if i + 1 < len(argumentos) else "")
    for dicho in [*dichos, *sorted(pesos)]:
        ultimo = os.path.basename(dicho.rstrip("/"))
        if ultimo and not _NOMBRE_OPACO.fullmatch(ultimo):
            return ultimo[:120]
    return None


def programa_de(ejecutable: str | None, argumentos: list[str]) -> str:
    """La app que lo lleva dentro o, si no es de ninguna, el nombre de su programa. Un guion de Python se llama como él."""
    app = _APLICACION.search(ejecutable or "")
    if app and app.group(1) != "Python":
        return app.group(1)
    motor = _MOTORES.search(" ".join(os.path.basename(a) for a in argumentos[:4]))
    if motor:
        return motor.group(1).strip(" .")
    programa = os.path.basename(argumentos[0] if argumentos else ejecutable or "")
    if re.fullmatch(r"(?i)python[\d.]*", programa) and len(argumentos) > 1:
        guion = argumentos[2] if argumentos[1] == "-m" and len(argumentos) > 2 else argumentos[1]
        if not guion.startswith("-"):   # con `-c` lo que sigue es código
            return os.path.basename(guion)
    return programa


def _familia(pid: int, tabla: dict[int, tuple[int, int, int]]) -> set[int]:
    """El proceso, los que lo abrieron hasta `launchd` y los de su grupo."""
    familia, actual = {pid}, pid
    while (padre := tabla.get(actual, (0, 0, 0))[0]) > 1 and padre not in familia:
        familia.add(padre)
        actual = padre
    grupo = tabla.get(pid, (0, 0, 0))[1]
    return familia | {p for p, datos in tabla.items() if grupo > 1 and datos[1] == grupo}


def _escucha_en(pid: int) -> set[int]:
    return {local for local, remoto in procesos._puertos_tcp(pid) if remoto == 0}


def _de_la_app(ejecutable: str | None) -> bool:
    return "/Brida.app/Contents/" in (ejecutable or "")


def _que_mirar(tabla: dict[int, tuple[int, int, int]]) -> list[int]:
    """Todos los procesos o, con `BRIDA_PROGRAMAS_PRUEBA`, solo los que diga (separados por comas): lo que haya abierto en
    este Mac no puede cambiar el resultado de una prueba."""
    fijos = os.environ.get("BRIDA_PROGRAMAS_PRUEBA")
    if fijos is None:
        return [pid for pid in tabla if pid != os.getpid()]
    return [int(pid) for pid in fijos.split(",") if pid.strip().isdigit() and int(pid) in tabla]


def _candidatos(tabla: dict[int, tuple[int, int, int]]) -> list[tuple]:
    """Los procesos que tienen un modelo dentro, sean de quien sean: (pid, huella, ejecutable, pesos que mapea, argumentos)."""
    candidatos = []
    for pid in _que_mirar(tabla):
        medida = _medida(pid)
        if medida is None or max(medida) < MINIMO_GIB:
            continue
        ejecutable = procesos.ruta_ejecutable(pid)
        if _de_la_app(ejecutable):
            continue
        pesos, biblioteca = _mapa(pid)
        argumentos = argumentos_de(pid)
        if sum(pesos.values()) >= MINIMO_GIB * _GIB / 2 or biblioteca or _es_motor(argumentos):
            candidatos.append((pid, medida[0], ejecutable, pesos, argumentos))
    return candidatos


def detectar(lo_de_brida: Callable[[], Brida]) -> list[dict]:
    """Los programas con un modelo dentro que no salen en la lista de modelos de Brida, del que más ocupa al que menos.

    `de_brida` dice si lo abrió ella para otra cosa: una imagen, un vídeo, un entrenamiento. `lo_de_brida` solo se pregunta
    si hay algo que repartir: casi siempre no lo hay."""
    try:
        tabla = procesos_bsd()
    except OSError:
        return []
    candidatos = _candidatos(tabla)
    if not candidatos:
        return []
    brida = lo_de_brida()
    duenos = {procesos.dueno_del_socket(ruta) for ruta in brida.sockets}
    if None in duenos:   # sin saber qué procesos son de un servicio suyo, uno pasaría por programa ajeno
        return []
    otros, contados = [], set()
    for pid, huella, ejecutable, pesos, argumentos in candidatos:
        familia = _familia(pid, tabla)
        if familia & brida.modelos or any(_escucha_en(p) & brida.puertos for p in familia) \
                or duenos & familia:
            contados |= set(pesos)   # ya sale con su modelo o su servicio
            continue
        suyo = bool(familia & brida.trabajos) or any(_de_la_app(procesos.ruta_ejecutable(p)) for p in familia)
        otros.append((pid, huella, ejecutable, pesos, argumentos, suyo))
    filas = []
    for pid, huella, ejecutable, pesos, argumentos, suyo in sorted(otros, key=lambda o: o[0]):
        nuevos = {ruta: tamano for ruta, tamano in pesos.items() if ruta not in contados}
        contados |= set(nuevos)
        filas.append({"pid": pid, "ram_gib": round(huella + sum(nuevos.values()) / _GIB, 1),
                      "programa": programa_de(ejecutable, argumentos), "modelo": modelo_de(argumentos, pesos),
                      "puertos": sorted(_escucha_en(pid)), "de_brida": suyo})
    return sorted(filas, key=lambda f: (-f["ram_gib"], f["pid"]))


def ahora() -> list[dict]:
    """`detectar` con lo que Brida tiene en marcha en este Mac."""
    return detectar(_lo_de_brida)


def _lo_de_brida() -> Brida:
    from . import convivencia, estado, imagen, motores, trabajos
    puertos = {int(p) for spec in estado.catalogo().values() if (p := spec.get("puerto"))}
    puertos |= {p for par in estado.instancias().values() for p in par} | imagen.puertos()
    sockets = set()
    for spec in motores.registro().values():
        servicio = spec.get("servicio") if isinstance(spec, dict) else None
        if not isinstance(servicio, dict):
            continue
        if puerto := re.search(r":(\d+)$", str(servicio.get("url") or "")):
            puertos.add(int(puerto[1]))
        elif servicio.get("socket"):
            sockets.add(os.path.expanduser(servicio["socket"]))
    return Brida(puertos=frozenset(puertos), sockets=frozenset(sockets),
                 modelos=frozenset(e["pid"] for e in convivencia.en_memoria().values()),
                 trabajos=frozenset(int(t["pid"]) for t in trabajos.listar() if trabajos.vivo(t)))
