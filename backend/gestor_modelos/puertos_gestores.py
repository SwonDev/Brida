"""Los puertos de los gestores: el que ve cada programa conectado y el de su motor.

`FABRICA` es solo el punto de partida. Manda `instancias.json`, donde cada gestor guarda los suyos al arrancar: si otro
programa los ocupa, se muda a un puerto libre y lo publica ahí. Quien habla con un gestor, o escribe la configuración de un
programa, pregunta aquí. Gemelo en Rust: `puertos_gestores.rs`, que en vez de mudarse cede el arranque a este lado.
"""
from __future__ import annotations

import contextlib
import json
import os
import re
import subprocess
import time

from . import idioma, procesos, registro_puertos, rutas, util

FABRICA: dict[str, tuple[int, int]] = {
    "mcode": (8790, 8791),
    "omp": (8792, 8793),
    "gentle-shell": (8794, 8795),
    "programar": (8796, 8797),
    "dsh": (8798, 8799),
    "studio": (8800, 8801),
}
# Adónde se mudan. Es distinto del rango de los modelos, que la persona puede cambiar.
BLOQUE = range(8930, 8950)
# Los de la API unificada y su puerta a la red local.
DE_LA_API = range(8920, 8930)
# El otro equipo llega por un túnel de SSH que lleva escrito este puerto en su configuración, donde Brida no entra.
SIN_MUDANZA = frozenset({"studio"})
# Las órdenes que escriben la configuración de los programas de cada gestor.
CONFIGURADORES = {
    "mcode": ("mcode-config", "modelos-harness-extra"),
    "omp": ("omp-modelos",),
    "gentle-shell": ("gentle-shell-config",),
    "programar": ("programar-modelos",),
    "dsh": ("modelos-harness-extra",),
}
# El archivo que lleva el puerto en cada programa. Sin él, el programa no se usa y no hay nada que poner al día.
CONFIGURACIONES = {
    "mcode": ".minimax/config.yaml",
    "omp": ".omp/agent/models.yml",
    "gentle-shell": ".gentle-shell/agent/models.json",
    "programar": ".hermes/profiles/programar/config.yaml",
    "dsh": ".dsh/profiles/desktop/cordis.patch.yml",
}
# La deja Brida en la carpeta de un OMP que estrena ella. Sin esta marca, lo que haya allí es de la persona y no se le cambia.
MARCA_ESTRENO_OMP = "brida-estreno"
# Lo que devuelve `omp-modelos` si los modelos de la persona están escritos de una forma que Brida no sabe ampliar.
MODELOS_A_MANO = 3
APLAZADA = 75   # lo que devuelve un configurador que ha puesto el puerto y deja el resto para cuando el programa se cierre
ESPERA_CIERRE_S = 20


class SinPuerto(OSError):
    """El gestor no puede usar sus puertos ni mudarse a otros."""

    def __init__(self, puerto: int):
        super().__init__(f"el puerto {puerto} está ocupado; no arranco")
        self.puerto = puerto


class YaHayGestor(OSError):
    """Quien ocupa el puerto es otro gestor de la misma instancia que sigue vivo."""


def archivo() -> str:
    return os.path.join(rutas.H, ".config", "modelos-locales", "instancias.json")


def par(fila) -> tuple[int, int] | None:
    if not isinstance(fila, dict):
        return None
    puerto, motor = fila.get("puerto"), fila.get("backend")
    return (puerto, motor) if registro_puertos.es_puerto(puerto) and registro_puertos.es_puerto(motor) else None


def leer() -> dict:
    datos = util.leer_json(archivo(), {})
    return datos if isinstance(datos, dict) else {}


def vigentes() -> dict[str, tuple[int, int]]:
    """`{instancia: (puerto, puerto de su motor)}` de todos los gestores, estén o no en marcha."""
    registro = leer()
    return {nombre: par(registro.get(nombre)) or de_fabrica for nombre, de_fabrica in FABRICA.items()}


def puerto(instancia: str) -> int:
    return vigentes()[instancia][0]


def url(instancia: str) -> str:
    """La dirección que se escribe en la configuración de un programa."""
    return f"http://127.0.0.1:{puerto(instancia)}/v1"


def suyos(instancia: str) -> set[int]:
    """Los que puede haber dejado escritos Brida en la configuración de un programa. Con otro, la eligió la persona."""
    return {FABRICA[instancia][0], puerto(instancia), *BLOQUE}


def reservados() -> set[int]:
    """Los puertos que nunca se dan a un modelo."""
    return {p for los_dos in (*FABRICA.values(), *vigentes().values()) for p in los_dos} | set(DE_LA_API) | set(BLOQUE)


def turno_de_eleccion() -> util.cerrojo:
    """El turno de todos los gestores, los de Python y los de Rust, desde que uno mira sus puertos hasta que los publica. Sin
    él, dos que se mudan a la vez ven libre el mismo: el del motor no se abre al elegirlo."""
    return util.cerrojo(archivo() + ".eleccion")


def publicar(filas: dict[str, dict], propia: str) -> None:
    """Guarda la fila de `propia` y añade las que falten. Las demás no se tocan: su gestor puede haberse mudado."""
    with util.cerrojo(archivo() + ".lock"):
        registro = leer()
        _guardar({**registro, **{nombre: fila for nombre, fila in filas.items()
                                 if nombre == propia or par(registro.get(nombre)) is None}})


def anotar_pendiente(instancia: str, pendiente: bool) -> None:
    """Deja dicho en su fila si el programa de `instancia` sigue con el puerto de antes. Ajustes lo enseña."""
    with util.cerrojo(archivo() + ".lock"):
        registro = leer()
        fila = registro.get(instancia)
        if par(fila) is None or (fila.get("programa_pendiente") is True) == pendiente:
            return
        _guardar({**registro, instancia: {**{c: v for c, v in fila.items() if c != "programa_pendiente"},
                                          **({"programa_pendiente": True} if pendiente else {})}})


def _guardar(registro: dict) -> None:
    destino = archivo()
    temporal = f"{destino}.{os.getpid()}"
    with open(temporal, "w", encoding="utf-8") as archivo_nuevo:
        json.dump(registro, archivo_nuevo, indent=2)
        archivo_nuevo.write("\n")
    os.replace(temporal, destino)


def _bloque(actual: tuple[int, int]) -> range:
    """Dónde puede mudarse. En la casa de una prueba, solo dentro de su bloque y si ya estaba en él: los demás gestores
    que vería son los de verdad de este Mac."""
    if not rutas.home_ajeno() and not rutas.aislado():
        return BLOQUE
    from . import puertos_prueba
    de_prueba = puertos_prueba.rango()
    return de_prueba if set(actual) <= set(de_prueba) else range(0)


def _es_gestor_de(pid: int, instancia: str) -> bool:
    orden = procesos.orden_de(pid)
    pedida = re.search(r"--instancia[ =](\S+)", orden)
    return "mcode-servidor" in orden and (pedida.group(1) if pedida else "mcode") == instancia


def esperar_al_anterior(instancia: str, actual: tuple[int, int]) -> None:
    """Si alguno lo ocupa el gestor anterior de esta instancia, que se está cerrando, se le espera. Va antes del turno de
    elección: puede tardar, y los demás gestores no tienen por qué esperar también."""
    fin = time.monotonic() + ESPERA_CIERRE_S
    for numero in actual:
        # Si no se sabe quién escucha, también se espera: darlo por otro programa lo cambiaría de puerto.
        while registro_puertos.puerto_ocupado(numero) and (
                (pids := procesos.oyentes(numero)) is None or any(_es_gestor_de(pid, instancia) for pid in pids)):
            if time.monotonic() > fin:
                raise YaHayGestor(f"ya hay un gestor vivo en el {numero}; no arranco otro")
            time.sleep(0.5)


def elegir(instancia: str, actual: tuple[int, int]) -> tuple[int, int]:
    """Los puertos con los que arranca: los que tiene, los de fábrica o dos libres. `SinPuerto` si no puede ser. Se llama con
    `turno_de_eleccion` tomado, y no se suelta hasta publicarlos."""
    ocupado = next((p for p in actual if registro_puertos.puerto_ocupado(p)), None)
    if ocupado is None:
        return actual
    bloque = _bloque(actual)
    if not bloque or (instancia in SIN_MUDANZA and ocupado == actual[0]):
        raise SinPuerto(ocupado)
    ajenos = {p for otra, los_dos in vigentes().items() if otra != instancia for p in (*los_dos, *FABRICA[otra])}
    ajenos |= registro_puertos.guardados(registro_puertos.leer())
    elegidos: list[int] = []
    for propio, de_fabrica in zip(actual, FABRICA[instancia]):
        candidatos = (propio, *((de_fabrica,) if bloque is BLOQUE else ()), *(p for p in bloque if p not in actual))
        libre = next((p for p in candidatos if p not in ajenos and p not in elegidos
                      and not registro_puertos.puerto_ocupado(p)), None)
        if libre is None:
            raise SinPuerto(ocupado)
        elegidos.append(libre)
    return elegidos[0], elegidos[1]


def configurar_programas(instancia: str) -> list[str]:
    """Reescribe la configuración de los programas de este gestor con su puerto. Devuelve las órdenes que no lo pusieron; si
    entre ellas está la de su programa y este se usa en el Mac, queda anotado (`anotar_pendiente`)."""
    fallidas = []
    for orden in CONFIGURADORES.get(instancia, ()):
        try:
            hecho = subprocess.run([rutas.orden_propia(orden)], stdin=subprocess.DEVNULL, capture_output=True, timeout=300)
        except (OSError, subprocess.SubprocessError):
            fallidas.append(orden)
            continue
        if hecho.returncode not in (0, APLAZADA):
            fallidas.append(orden)
    if instancia in CONFIGURADORES:
        falta = CONFIGURADORES[instancia][0] in fallidas and os.path.isfile(os.path.join(rutas.H, CONFIGURACIONES[instancia]))
        with contextlib.suppress(OSError):
            anotar_pendiente(instancia, falta)
    return fallidas


def pendiente(instancia: str) -> bool:
    fila = leer().get(instancia)
    return isinstance(fila, dict) and fila.get("programa_pendiente") is True


# ── Lo que ve y cambia la persona (`puertos --json`) ─────────────────────────────────────────────────────

def resumen(error: dict | None = None) -> dict:
    """El rango de los modelos y el puerto de cada gestor."""
    from .estado import nombre_harness
    rango, vivos = registro_puertos.rango_configurado(), vigentes()
    inicio, fin = registro_puertos.RANGO_DEFECTO
    return {"version_contrato": 1, "error": error,
            "rango": {"inicio": rango.start, "fin": rango.stop - 1},
            "rango_de_fabrica": {"inicio": inicio, "fin": fin},
            "modelos": sum(p in rango for p in registro_puertos.guardados(registro_puertos.leer())),
            "programas": [{"id": nombre, "nombre": nombre_harness(nombre), "puerto": vivos[nombre][0],
                           "de_fabrica": FABRICA[nombre][0], "pendiente": pendiente(nombre)} for nombre in FABRICA if nombre not in SIN_MUDANZA]}


def despachar(argv: list[str]) -> dict:
    """`puertos --json` | `puertos rango <inicio> <fin> --json` | `puertos rango auto --json`."""
    if argv == ["puertos", "--json"]:
        return resumen()
    if argv[:2] == ["puertos", "rango"] and argv[-1] == "--json" and argv[2:-1]:
        try:
            pedido = registro_puertos.RANGO_DEFECTO if argv[2:-1] == ["auto"] else \
                tuple(int(p) if p.isdecimal() else 0 for p in argv[2:-1])   # el 0 no es un puerto: lo dice su mensaje
            if len(pedido) != 2:
                raise ValueError("puertos rango necesita el inicio y el fin, o auto")
            registro_puertos.configurar_rango(*pedido)
        except (ValueError, OSError) as fallo:
            return resumen({"codigo": "rango", "mensaje": str(fallo)})
        try:   # los modelos apagados que quedaron fuera pasan a uno de dentro
            hecho = subprocess.run([rutas.orden_propia("modelos-servicios")], stdin=subprocess.DEVNULL, capture_output=True,
                                   timeout=300).returncode == 0
        except (OSError, subprocess.SubprocessError):
            hecho = False
        return resumen(None if hecho else {"codigo": "sincronizar", "mensaje": idioma.texto("puertos_sin_aplicar")})
    raise ValueError("puertos admite --json o rango <inicio> <fin>|auto --json")
