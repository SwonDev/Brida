"""Memoria del Mac, medidas de lo que pide cada modelo y reparto entre los que conviven."""

from __future__ import annotations

import json
import math
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from collections.abc import Iterable

from gestor_modelos import cantidades, idioma, modalidades, rutas, util

from .contexto import H, LIB, LOG_BACKEND, _AJUSTES_INSTANCIA, log

gestor = None

def _ram_gib() -> float:
    try:
        return int(subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True,
                                  text=True, timeout=5).stdout) / 2**30
    except Exception:
        return 24.0


# Los mismos techos que enseña la app y usan las recomendaciones (`hardware.techos`): en un Mac de 128 GiB, ~85 y ~104.
_RAM_GIB = _ram_gib()


def _techos() -> tuple[float, float]:
    from gestor_modelos import hardware
    datos = hardware.perfil(guardar=False)   # al importar no se escribe nada
    return hardware.techos(_RAM_GIB, hardware.tope_gpu_gib(datos), float(datos.get("wired_reposo_gib") or 0))


_RESULTANTE_GIB, _PREVIO_GIB = _techos()
WIRED_TECHO_GIB = _PREVIO_GIB  # por encima, no arrancamos: no cabe un modelo más
# El techo que de verdad decide. Los cuatro kernel panics de este Mac fueron con el
# wired en 22,4 GiB, así que quedarse 3 GiB por debajo deja colchón para el kernel y
# los drivers. Se compara contra el wired RESULTANTE (el de ahora + lo que pida el
# modelo), no contra el de ahora: mirar solo el actual deja pasar un arranque que
# acaba en 20 GiB y no ve venir el que acaba en 23.
TECHO_WIRED_RESULTANTE_GIB = _RESULTANTE_GIB
MEDIDAS = f"{H}/.minimax/wired-medido.json"
# Cómo rechaza mlx-serve una petición que no cabe en la memoria libre:
# «Prompt (19362 tokens) requires ~3300MB GPU memory but only ~2493MB available».
RECHAZO_MEMORIA = re.compile(r"requires ~?\d+ ?MB GPU memory|only ~?\d+ ?MB available", re.I)


# Lo que macOS y las apps tienen cableado sin ningún modelo; se suma al calcular si dos caben juntos.
WIRED_SISTEMA_GIB = 6.0


# ─── Memoria ─────────────────────────────────────────────────────────────────

def wired_gib() -> float | None:
    """Memoria wired en GiB. Es la que de verdad importa: un modelo va ahí.

    Devuelve **None** si no se puede medir, y NUNCA 0.0. Esto no es cosmético: con
    0.0 las tres guardias de arranque dan por bueno cualquier modelo —`0 > 16` es
    falso, `0 + demanda` tampoco pasa el techo, y la espera se cumple sola—, así
    que un solo fallo de medición desactivaba entera la protección. Y fallaba justo
    cuando hace falta: bajo presión de memoria `vm_stat` tarda más que el timeout, y
    ahí es donde el sistema se juega el kernel panic. Mejor negarse a arrancar que
    arrancar a ciegas.

    El timeout sube a 15 s (antes 5) y se reintenta: medir despacio es aceptable;
    medir mal, no.
    """
    for _ in range(3):
        try:
            out = subprocess.run(["vm_stat"], capture_output=True, text=True, timeout=15).stdout
            for linea in out.splitlines():
                if "Pages wired" in linea:
                    n = int(linea.split(":")[1].strip().rstrip("."))
                    return n * 16384 / 1073741824
        except Exception:
            time.sleep(0.5)
    log("AVISO: no pude medir el wired (vm_stat no responde); no se arranca nada")
    return None


def memoria_disponible_mlx_gib() -> float | None:
    """La memoria que mlx-serve considera disponible, con SU fórmula.

    mlx-serve (src/status.zig, `computeAvailableBytes`) calcula
        total − (wired + ocupadas por el compresor + anónimas − purgables)
    y planifica cada petición contra eso menos una reserva para macOS (un octavo
    de la RAM, entre 2 y 8 GiB). No cuenta como disponible la memoria anónima de
    las demás apps aunque macOS pudiera comprimirla: con ChatGPT, Codex y Claude
    abiertos, en este Mac rechaza prompts de ~20k tokens. Replicarla aquí permite
    elegir el runtime ANTES de cargar nada, en vez de cargar mlx-serve, recibir el
    rechazo y pagar ~20 s de cambio al GGUF (medido).
    """
    try:
        out = subprocess.run(["vm_stat"], capture_output=True, text=True, timeout=15,
                             env={**os.environ, "LC_ALL": "C"}).stdout
        pag = {}
        for linea in out.splitlines():
            if ":" in linea:
                k, v = linea.split(":", 1)
                v = v.strip().rstrip(".")
                if v.isdigit():
                    pag[k.strip()] = int(v)
        total = int(subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True,
                                   text=True, timeout=5).stdout.strip())
        usadas = (pag["Pages wired down"] + pag["Pages occupied by compressor"]
                  + max(0, pag["Anonymous pages"] - pag.get("Pages purgeable", 0)))
        return max(0.0, (total - usadas * 16384) / 1073741824)
    except Exception:
        return None


def reserva_macos_gib() -> float:
    """La reserva que mlx-serve deja a macOS por defecto: un octavo de la RAM, 2-8 GiB."""
    try:
        total = int(subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True,
                                   text=True, timeout=5).stdout.strip()) / 1073741824
    except Exception:
        total = 24.0
    return min(8.0, max(2.0, total / 8))


# Lo que necesita mlx-serve para un turno típico de harness además de los pesos: la
# KV de ~24k tokens (64 KiB/token en bf16 para el Bonsai → 1,5 GiB) y el margen de
# trabajo del prefill que el propio mlx-serve añade (~1,9 GiB medido: pedía 3.453 MB
# para 21.324 tokens).
MARGEN_TURNO_MLX_GIB = 3.5


class Ocupado(str):
    """El motivo de no cargar un modelo porque otro está respondiendo o encendiéndose: es pasajero y no dice nada de su
    configuración."""


class NoEntra(Exception):
    """Un modelo no va a cargarse, con el `motivo`."""

    def __init__(self, motivo: str) -> None:
        super().__init__(motivo)
        self.motivo = motivo


def motivo_ocupado(ident: str, otro: str | None) -> Ocupado:
    """Por qué `ident` no entra: `otro` está respondiendo y no se le corta."""
    if not isinstance(otro, str) or not otro:
        return Ocupado(idioma.texto("modelo_ocupado_sin_nombre", modelo=ident))
    return Ocupado(idioma.texto("modelo_ocupado", modelo=ident, otro=otro))


def motivo_encendiendose(ident: str, otro: str | None) -> Ocupado:
    """Por qué `ident` no entra: antes tiene que acabar de encenderse `otro`."""
    if not otro:
        return Ocupado(idioma.texto("modelo_encendiendose_sin_nombre", modelo=ident))
    return Ocupado(idioma.texto("modelo_encendiendose", modelo=ident, otro=otro))


# ─── Cuánto va a pedir un modelo ─────────────────────────────────────────────

def memorias_medidas() -> dict:
    try:
        with open(MEDIDAS, encoding="utf-8") as fh:
            return json.load(fh)
    except Exception:
        return {}


def anotar_medida(ident: str, gib: float) -> None:
    """Guarda lo que ocupó de verdad un modelo ya arrancado.

    El cálculo del catálogo es una estimación; esto es la medición. A partir del
    segundo arranque manda la medición, así que la guardia se afina sola con el uso
    y deja de depender de una tabla escrita a mano.
    """
    try:
        d = memorias_medidas()
        d[ident] = round(gib, 2)
        os.makedirs(os.path.dirname(MEDIDAS), exist_ok=True)
        with open(MEDIDAS, "w", encoding="utf-8") as fh:
            json.dump(d, fh, indent=2, sort_keys=True)
        os.chmod(MEDIDAS, 0o600)
    except Exception as e:
        log(f"no pude anotar la medida de {ident}: {e}")


def _memoria_medida():
    """El medidor de memoria del gestor v2, o None si no se puede importar: nunca impide servir."""
    try:
        if LIB not in sys.path:
            sys.path.insert(0, LIB)
        from gestor_modelos import memoria, procesos
        return memoria, procesos
    except Exception:
        return None


def _huella_prevista(ident: str, spec: dict) -> float | None:
    """Con el modelo medido en dos contextos o más y su pico, lo previsto a este contexto."""
    m = _memoria_medida()
    if not m:
        return None
    try:
        return m[0].para_la_guardia(ident, spec, int(spec.get("contexto") or 32768))
    except Exception:
        return None


_ULTIMA_HUELLA: dict = {}


def _pide_mas_que_el_catalogo(ident: str) -> bool:
    """Si `ident` se cargó con más peticiones, contexto o tope que los del catálogo: lo que ocupa así no sirve como
    medida de su configuración."""
    try:
        from gestor_modelos import convivencia
        return bool((convivencia.vivas().get(ident) or {}).get("con_mas"))
    except Exception as error:
        log(f"no se pudo leer la carga de {ident} ({type(error).__name__}: {error})")
        return False


def _anotar_huella(ident: str, pid, contexto, motor, version=None, carga: bool = False) -> None:
    """La huella del proceso del backend tras cargar (un punto) o tras generar (el pico); en un hilo, como mucho cada
    30 s por modelo. Un fallo no afecta a nada."""
    if not pid or not contexto or not motor:
        return
    if not carga and util.reciente(_ULTIMA_HUELLA.get(ident), 30):
        return
    if _pide_mas_que_el_catalogo(ident):
        return
    _ULTIMA_HUELLA[ident] = time.time()

    def medir():
        m = _memoria_medida()
        if not m:
            return
        try:
            h = m[1].huella_motor_gib(int(pid), str(motor))   # Magnitude, con su árbol de procesos
            if not h:
                return
            h = m[0].huella_total(ident, h)   # + los pesos mapeados que la huella no cuenta (llama.cpp)
            if carga:
                m[0].anotar(ident, str(motor), int(contexto), h, None, "carga", version)
            else:
                m[0].observar(ident, str(motor), int(contexto), h)
        except Exception as e:
            log(f"memoria: no pude anotar la memoria de {ident} ({type(e).__name__})")
    threading.Thread(target=medir, daemon=True).start()


def _anotar_huella_puerto(ident: str, puerto, contexto, motor, carga: bool = False) -> None:
    """`capacidad` con un servidor compartido: el proceso que escucha en su puerto. Si no se sabe cuál es, no se
    anota nada."""
    if not puerto or not contexto or not motor:
        return
    if not carga and util.reciente(_ULTIMA_HUELLA.get(ident), 30):
        return
    if _pide_mas_que_el_catalogo(ident):
        return
    _ULTIMA_HUELLA[ident] = time.time()

    def medir():
        m = _memoria_medida()
        if not m:
            return
        try:
            pid = next(iter(m[1].oyentes(int(puerto)) or ()), None)
            h = m[1].huella_motor_gib(pid, str(motor)) if pid else None
            if not h:
                return
            h = m[0].huella_total(ident, h)
            if carga:
                m[0].anotar(ident, str(motor), int(contexto), h, None, "carga")
            else:
                m[0].observar(ident, str(motor), int(contexto), h)
        except Exception as e:
            log(f"memoria: no pude anotar la memoria de {ident} ({type(e).__name__})")
    threading.Thread(target=medir, daemon=True).start()


_CON_CONTEXTO_LLAMACPP = frozenset({"llamacpp", "llamacpp-prism", "atomic"})


def _contexto_llamacpp(spec: dict) -> int:
    """llama.cpp reparte `-c` entre sus slots (`-np`): cada petición recibe `-c / -np`.

    Con el perfil aplicado o con ajustes por instancia el contexto es por petición (así lo
    promete la ficha y así lo calcula la RAM), de modo que `-c` es contexto × slots. Sin
    ninguna de las dos cosas, `-c` queda como siempre: el contexto del catálogo es el total."""
    contexto = int(spec.get("contexto", 32768))
    if not (spec.get("perfil_aplicado") or spec.get("contexto_por_peticion")):
        return contexto
    return contexto * int(spec.get("parallel_slots") or 1)


_RESERVAS_AVISADAS: set[str] = set()   # se estima muchas veces por arranque y basta con decirlo una


def memoria_estimada_gib(ident: str, spec: dict) -> tuple[float, str]:
    """Lo que sumará este modelo al wired. (GiB, de dónde sale el dato).

    Prioridad: lo medido > lo que traiga el catálogo > un defecto conservador.
    Un modelo sin `pesos_gib` (por ejemplo uno MLX, que aún no se mide) devuelve 0
    y la guardia cae al comportamiento de antes: solo mira el wired actual.

    ⚠ **Al cálculo hay que sumarle el andamiaje de llama.cpp**, que no es poco: en
    Metal reserva buffers de cómputo y de pesos que no están ni en el fichero ni en
    el KV. Medido en este Mac con el Ornith 1.5 9B (9,11 GiB de pesos + 4,0 de KV a
    131.072): el wired subió **14,86 GiB**, o sea 1,75 GiB más de lo calculado. Se
    modela como 1,5 fijo + un 5 % de los pesos, que da 1,96 para ese caso — un poco
    por encima de lo medido a propósito: pasarse niega un arranque que cabría,
    quedarse corto provoca un kernel panic.
    """
    # Con `medir: false` (mlx-serve, cuya KV crece con la conversación) la medida
    # tras cargar se queda corta: manda la estimación del contexto completo.
    reserva = spec.get("reserva_memoria_gib", 0.0)
    if isinstance(reserva, bool) or not isinstance(reserva, (int, float)) or not math.isfinite(float(reserva)) \
            or reserva < 0:
        if ident not in _RESERVAS_AVISADAS:
            _RESERVAS_AVISADAS.add(ident)
            log(f"reserva_memoria_gib no válida para {ident}; se ignora")
        reserva = 0.0
    prevista = _huella_prevista(ident, spec)
    if prevista:
        return prevista + reserva, "medido KV" + (" + reserva de memoria" if reserva else "")
    medido = memorias_medidas().get(ident) if spec.get("medir", True) else None
    if medido:
        return float(medido) + reserva, "medido" + (" + reserva de memoria" if reserva else "")
    if spec.get("pesos_gib") is None:
        return 0.0, "desconocido"
    # llama.cpp reserva al cargar el contexto de todas sus peticiones; los demás, conforme se usa.
    contexto = _contexto_llamacpp(spec) if spec.get("motor", "llamacpp") in _CON_CONTEXTO_LLAMACPP else spec["contexto"]
    kv = contexto * spec.get("kv_kib_por_token", 32) / 1048576
    andamiaje = 1.5 + spec["pesos_gib"] * 0.05
    return spec["pesos_gib"] + kv + andamiaje + reserva, "estimado" + (" + reserva de memoria" if reserva else "")


# ── Los modelos que conviven ──────────────────────────────────────────────────────────────────────────────────────
# El último reparto de memoria de cada modelo que ha preparado este proceso (ver gestor_modelos/convivencia.py).
_REPARTOS: dict[str, dict] = {}


def _responde(puerto: int, ruta: str) -> bool:
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{puerto}{ruta}", timeout=3) as r:
            return r.status == 200
    except Exception as error:
        return util.tarda(error)   # el que tarda sigue ocupando memoria


def _gib_previstos(ident: str, spec: dict) -> float:
    return memoria_estimada_gib(ident, {**spec, "contexto": int(spec.get("contexto") or 0)})[0]


def _lo_que_ocupa(ident: str, base: dict):
    """La previsión de lo que ocupará `ident` con cada configuración. Lo medido al cargarlo vale para la del catálogo
    (`base`): lo que otra pida de más se le suma estimado."""
    from gestor_modelos import memoria

    def sin_medir(spec: dict) -> float:
        return _gib_previstos(ident, {**spec, "medir": False})
    medido, origen = memoria_estimada_gib(ident, {**base, "contexto": int(base.get("contexto") or 0)})
    if not origen.startswith("medido") or origen.startswith("medido KV"):
        return lambda spec: _gib_previstos(ident, spec)
    de_base = sin_medir(memoria.spec_total(base))
    return lambda spec: medido + max(0.0, sin_medir(spec) - de_base)


def _guardia_de_lo_que_pide_de_mas(ident: str, base: dict, ocupa, saliente: float = 0.0):
    """La guardia de memoria para lo que una configuración pide de más respecto a la del catálogo: el motivo si no cabe
    en la memoria de ahora, sin los GiB del modelo `saliente`, o None. A la del catálogo la juzga quien va a arrancarla."""
    from gestor_modelos import convivencia
    de_base = convivencia.ocupara(base, _RAM_GIB, ocupa)
    cableada: list[float | None] = []

    def guardia(spec: dict) -> str | None:
        de_mas = convivencia.ocupara(spec, _RAM_GIB, ocupa) - de_base
        if de_mas <= 0.01:
            return None
        if not cableada:
            cableada.append(wired_gib())
        if cableada[0] is None:
            return MOTIVO_SIN_MEDIDA
        pedira, origen = memoria_estimada_gib(ident, base)
        return motivo_no_cabe(ident, max(0.0, cableada[0] - saliente), pedira + de_mas, origen, "ahora", base)
    return guardia


def ocupantes_de_memoria(ident: str, salientes: Iterable[str] = ()) -> list[dict]:
    """Los demás modelos que ocupan memoria: lo que apuntó Brida al cargarlos, con lo que de verdad pidieron, y los
    servicios encendidos que no están apuntados, con lo que dice el catálogo y su puerto. Cuentan también los que nunca
    se apagan, las pruebas y los programas con un modelo dentro que no abrió Brida, con lo que ocupan ahora. `ident` es el nombre con que se apunta el que entra (`convivencia.clave`) y `salientes`, los
    modelos que se van a parar."""
    from gestor_modelos import convivencia, memoria
    fuera = {ident, *salientes}
    ocupantes = [{"id": i, "gib": float(e.get("gib") or 0)}
                 for i, e in convivencia.en_memoria().items() if i not in fuera]
    vistos = fuera | {o["id"] for o in ocupantes}
    for otro, spec in sorted(gestor.catalogo.items()):
        srv = spec.get("compartido") or {}
        puerto = int(srv.get("puerto") or spec.get("puerto") or 0)
        if (otro in vistos or not puerto or not (srv.get("servicio") or spec.get("servicio"))
                or not _responde(puerto, modalidades.ruta_salud(spec.get("motor")))):
            continue
        tope = memoria.tope_propio_gib(spec, _RAM_GIB)
        ocupantes.append({"id": otro, "puerto": puerto, "gib": tope if tope is not None
                          else _gib_previstos(otro, memoria.spec_total(spec))})
        vistos.add(otro)
    for otro, spec in _servicios_imagen():
        if otro not in vistos and _imagen_encendida(spec):
            ocupantes.append({"id": otro, "puerto": int(spec["puerto"]), "gib": _gib_previstos(otro, spec)})
    return ocupantes + convivencia.otros_ocupantes()


def _fijados(ident: str) -> set[str]:
    from gestor_modelos import convivencia, rutas, util
    overrides = util.leer_json(rutas.OVERRIDES, {})
    return convivencia.fijados(ident, overrides if isinstance(overrides, dict) else {}, _AJUSTES_INSTANCIA)


def con_lo_aprendido(ident: str, spec: dict, fijados: set[str] | None = None) -> dict:
    """La spec definitiva con lo que Brida aprendió del uso (gestor_modelos/autoajuste.py). Si no se puede leer, sin
    ello: nunca impide arrancar."""
    try:
        from gestor_modelos import autoajuste
        return autoajuste.aplicar(ident, spec, _fijados(ident) if fijados is None else fijados)
    except Exception as error:
        log(f"no se pudo aplicar lo aprendido a {ident} ({type(error).__name__}: {error})")
        return spec


def repartir_memoria(ident: str, spec: dict, *, base: dict | None = None, salientes: tuple[Iterable[str], float] = ((), 0.0),
                     apuntar: bool = True, puerto: int | None = None) -> dict:
    """Decide cómo entra `ident` (con su spec definitiva) junto a lo cargado y lo apunta a nombre de este proceso,
    que será el del motor en los servicios. Con `apuntar=False` solo lo calcula. `salientes` son los modelos que se
    van a parar para cargarlo, que no cuentan, y los GiB que dejarán libres.

    `base` es la spec del catálogo de la que salió `spec`: lo que Brida le añadió solo se queda si cabe."""
    from gestor_modelos import convivencia, hardware, memoria
    base = spec if base is None else base
    ram = float((hardware.perfil() or {}).get("ram_gib") or 0.0) or _RAM_GIB
    fijados = _fijados(ident)
    aprendida = con_lo_aprendido(ident, spec, fijados)
    ocupa = _lo_que_ocupa(ident, base)
    clave = convivencia.clave(ident, spec, puerto)
    with convivencia.turno():
        reparto = convivencia.repartir(
            ident, aprendida, presupuesto=memoria.presupuesto_gib(ram), ocupantes=ocupantes_de_memoria(clave, salientes[0]),
            fijados=fijados, ram_gib=_RAM_GIB, prevision=ocupa, base=base,
            guardia=_guardia_de_lo_que_pide_de_mas(ident, base, ocupa, salientes[1]))
        reparto["con_mas"] = (convivencia.ocupara(reparto["spec"], _RAM_GIB, ocupa)
                              > convivencia.ocupara(base, _RAM_GIB, ocupa) + 0.01)
        if apuntar:
            convivencia.apuntar(ident, reparto, pid=os.getpid(), puerto=puerto)
    return {**reparto, "pedida": spec, "base": base, "puerto": puerto, "clave": clave}


def reparto_en_arranque(ident: str, spec: dict, puerto: int | None = None, base: dict | None = None) -> dict:
    """La spec ajustada para caber junto a los demás. Si tiene que esperar no se ajusta nada: lo decide después quien
    arranca, que puede apagar modelos ociosos. Un fallo no impide arrancar: la guardia de memoria sigue mandando."""
    _REPARTOS.pop(ident, None)
    try:
        reparto = repartir_memoria(ident, spec, base=base, puerto=puerto)
    except Exception as error:
        log(f"no se pudo repartir la memoria para {ident} ({type(error).__name__}: {error}); decide la guardia")
        return spec
    _REPARTOS[ident] = reparto
    if reparto["estado"] == "ajustado":
        log(reparto["motivo"])
    return reparto["spec"]


def traspasar_reparto(ident: str, pid: int) -> None:
    """El motor de `ident` ya es otro proceso: su carga dura lo que dure él."""
    if ident not in _REPARTOS:
        return
    try:
        from gestor_modelos import convivencia
        convivencia.traspasar(_REPARTOS[ident]["clave"], pid)
    except Exception as error:
        log(f"no se pudo apuntar la carga de {ident} ({type(error).__name__}: {error})")


def soltar_reparto(ident: str) -> None:
    """El arranque de `ident` no siguió: deja de ocupar el sitio que este proceso le había apuntado."""
    reparto = _REPARTOS.pop(ident, None)
    if reparto is None:
        return
    try:
        from gestor_modelos import convivencia
        convivencia.soltar(reparto["clave"], os.getpid())
    except Exception as error:
        log(f"no se pudo retirar la carga de {ident} ({type(error).__name__}: {error})")


def avisar_cambio_de_modelo(origen: str) -> None:
    """Un modelo ya responde o ya no está: la app y la barra lo releen al momento, sin sondear los puertos."""
    try:
        from gestor_modelos import panel
        panel.avisar(origen)
    except Exception as error:
        log(f"no se pudo avisar del cambio de modelo ({type(error).__name__}: {error})")


def motivo_de_espera(ident: str, sin: Iterable[str] = (), libera: float = 0.0) -> str | None:
    """Por qué `ident` no cabe junto a lo que sigue cargado, o None si ya cabe. Se vuelve a mirar cada vez. `sin` son los
    modelos que se podrían parar, que dejarían libres `libera` GiB: con ellos solo se calcula."""
    previo = _REPARTOS.get(ident)
    if previo is None or previo["estado"] != "espera":
        return None
    actual = volver_a_repartir(ident, (sin, libera) if sin else None)
    return actual["motivo"] if actual is not None and actual["estado"] == "espera" else None


def volver_a_repartir(ident: str, salientes: tuple[Iterable[str], float] | None = None) -> dict | None:
    """El reparto de `ident` con lo que hay cargado y la memoria de ahora; None si no se puede calcular. Con `salientes`
    es una suposición y no se apunta."""
    previo = _REPARTOS.get(ident)
    if previo is None:
        return None
    try:
        reparto = repartir_memoria(ident, previo["pedida"], base=previo["base"], puerto=previo["puerto"],
                                   salientes=salientes or ((), 0.0), apuntar=salientes is None)
    except Exception as error:
        log(f"no se pudo repartir la memoria para {ident} ({type(error).__name__}: {error}); decide la guardia")
        return None
    if salientes is None:
        _REPARTOS[ident] = reparto
    return reparto


def publicar_espera(ident: str, motivo: str) -> None:
    """`ident` no se carga y ya no queda nada que apagar: quien lo pidió lo lee y deja de esperarlo."""
    try:
        from gestor_modelos import convivencia
        convivencia.esperar(ident, motivo, _REPARTOS.get(ident), ocupado=isinstance(motivo, Ocupado))
    except Exception as error:
        log(f"no se pudo publicar la espera de {ident} ({type(error).__name__}: {error})")


def anotar_corte(ident: str, tipo: str, spec: dict | None = None) -> None:
    """Apunta para el registro de uso que `ident` no pudo servirse, con la configuración que se intentó: la `spec` o,
    sin ella, la de su carga. Nunca impide responder."""
    try:
        from gestor_modelos import convivencia, registro_uso
        configuracion = (convivencia.configuracion(spec) if spec is not None
                         else (convivencia.vivas().get(ident) or {}).get("configuracion"))
        registro_uso.anotar_corte(ident, tipo, configuracion)
    except Exception as error:
        log(f"no se pudo apuntar el corte de {ident} ({type(error).__name__}: {error})")


def anotar_rechazo(ident: str, spec: dict, motivo: str) -> None:
    """Un servicio que sale porque no hay sitio, después de intentar hacérselo. Ni no poder medir la memoria ni que otro
    esté respondiendo dicen nada de su configuración."""
    publicar_espera(ident, motivo)
    if motivo != MOTIVO_SIN_MEDIDA and not isinstance(motivo, Ocupado):
        anotar_corte(ident, "carga_rechazada", (_REPARTOS.get(ident) or {}).get("spec") or spec)


def anotar_fallo_de_arranque(ident: str) -> None:
    """El motor de `ident` no llegó a servir. Sin reparto no llegó a lanzarse, y no es cosa de su configuración."""
    if reparto := _REPARTOS.get(ident):
        from gestor_modelos import registro_uso
        anotar_corte(ident, registro_uso.CARGA_RECHAZADA if reparto["estado"] == "espera"
                     else registro_uso.tipo_de_fallo(LOG_BACKEND), reparto["spec"])


MOTIVO_SIN_MEDIDA = (
    "no se puede medir la memoria libre de este Mac, así que no se enciende ningún modelo: a ciegas podría bloquearse. "
    "Vuelve a intentarlo en un momento"
)


def techos_de(spec: dict) -> tuple[float, float] | None:
    """El techo del wired de ahora y el del resultante para un modelo: los de su ficha (`limites_memoria`) y, los que no
    diga, los generales. None si están malformados."""
    limites = spec.get("limites_memoria")
    if limites is None:
        limites = {}
    if not isinstance(limites, dict):
        return None
    techos = []
    for clave, general in (("wired_previo_max_gib", WIRED_TECHO_GIB), ("techo_resultante_gib", TECHO_WIRED_RESULTANTE_GIB)):
        valor = general if limites.get(clave) is None else limites[clave]
        if isinstance(valor, bool) or not isinstance(valor, (int, float)):
            return None
        try:
            numero = float(valor)
        except OverflowError:
            return None
        if not math.isfinite(numero):
            return None
        techos.append(numero or general)
    return techos[0], techos[1]


def motivo_no_cabe(ident: str, base: float, pedira: float, origen: str, cuando: str, spec: dict) -> str | None:
    """None si el modelo cabe; si no, el motivo. Dos guardias, en este orden, con los techos de su ficha (`techos_de`).

    1. El wired actual no puede pasar del primero.
    2. El wired RESULTANTE (actual + lo que pedirá el modelo) no puede pasar del
       segundo. Se compara contra el resultante y no contra el actual porque
       mirar solo el actual deja pasar un arranque que acaba en 20 GiB
       y no ve venir el que acaba en 23.

    Vive en función aparte porque tiene que aplicarse DOS veces: antes de parar el
    modelo anterior (para no dejarte sin nada si el nuevo no cabe) y otra vez
    después, ya con la memoria real liberada.
    """
    techos = techos_de(spec)
    if techos is None:
        return f"el catálogo de «{ident}» tiene límites de memoria malformados; no se puede asegurar que quepa"
    techo_previo, techo_resultante = techos
    if base > techo_previo:
        return (
            f"ya hay {cantidades.memoria(base)} de memoria ocupados ({cuando}) y el límite seguro es "
            f"{cantidades.cifra(techo_previo)}: con «{ident}» este Mac podría bloquearse"
        )
    if pedira and base + pedira > techo_resultante:
        return (
            f"«{ident}» necesita unos {cantidades.memoria(pedira)} ({origen.replace(' KV', '')}) y ya hay "
            f"{cantidades.cifra(base)} ocupados ({cuando}): llegaría a {cantidades.memoria(base + pedira)}, por encima del "
            f"límite seguro de {cantidades.cifra(techo_resultante)}. Cierra el navegador u otra aplicación que "
            "use mucha memoria y vuelve a intentarlo"
        )
    return None


def _servicios_imagen() -> list[tuple[str, dict]]:
    """Servicios de imagen del gestor v2 (catálogo aparte). Entran en la guardia: un exclusivo no convive con
    ellos y, si hace falta sitio, se apagan cuando están ociosos (sin cortar una imagen a medias)."""
    try:
        with open(CATALOGO_IMAGEN, encoding="utf-8") as fh:
            modelos = json.load(fh).get("modelos") or {}
    except (OSError, ValueError):
        return []
    return [(i, m) for i, m in modelos.items() if m.get("puerto") and m.get("servicio")]


def _imagen_encendida(m: dict) -> bool:
    # sd-server no tiene /health: /v1/models responde en cuanto el modelo está cargado. El que tarda sigue ocupando memoria.
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{int(m['puerto'])}/v1/models", timeout=3) as r:
            return r.status == 200
    except Exception as error:
        return util.tarda(error)


CATALOGO_IMAGEN = os.environ.get("MODELOS_CATALOGO_IMAGEN") or rutas.CATALOGO_IMAGEN
