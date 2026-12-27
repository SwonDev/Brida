"""Los motores y las piezas que instala su propio mantenedor, dentro de la pasada automática de `actualizaciones_elemento`.

Cada uno lo pone al día una orden de Brida (`splash-actualizar`, `runtimes-locales`…), que es la que sabe qué versión
hay publicada, la comprueba, la prueba y vuelve atrás si falla. Aquí se decide si toca lanzarla y se cuenta qué pasó:

- **Solo lo que ya está instalado.** Aquí no se añade nada; lo único que Brida puede añadir sola es el motor que necesita
  un modelo de la persona, y de eso se encarga `motores_reconciliar.puede_anadirse`.
- **Lo que puso la persona no se toca** (`procedencia`): se dice que es suyo y ella decide si pasa a la de Brida.
- **Manda lo que decidió la persona:** desinstalado, fijado, desactivado o en uso pese a un veto.
- **Nada en marcha se toca.** Se mira antes de cada uno, porque una pasada puede durar horas.
- **No se repite lo que otro acaba de mirar.** Cada mantenedor anota cuándo miró; quien lo lanzara da igual.
- **El resultado es la versión que queda**, no el código de salida: «sin novedades» y «bloqueado» también salen con 0.
"""
from __future__ import annotations

import contextlib
import os
import shutil
import socket
import subprocess
from dataclasses import dataclass

from . import espacio, idioma, motores, motores_desinstalados, motores_prueba, procedencia, rutas, util

RECIENTE_S = 3 * 3600   # la mitad de la cadencia de la pasada
PLAZO_S = 2 * 3600      # algunos se compilan
MAX_MOTIVO = 300
MARGEN_GIB = 10         # lo que ocupa compilar o descomprimir, además de la versión nueva
# Las compilaciones comparten el Mac con lo que esté haciendo la persona.
TRABAJOS = {v: "2" for v in ("CARGO_BUILD_JOBS", "CMAKE_BUILD_PARALLEL_LEVEL", "MAX_JOBS")}
MODELO_NANOATTENTION = "models--mlx-community--Qwen3.5-2B-MLX-4bit"


class SinSitio(RuntimeError):
    """El Mac ha dejado de estar libre: lo que queda de la pasada espera a la siguiente."""


@dataclass(frozen=True)
class Mantenedor:
    orden: tuple[str, ...]
    decide: bool = True   # él mismo conserva la versión que la persona usa pese a un veto, y avisa de las seguras


# Sin `--manual`: esa opción es la acción explícita de la persona y se salta lo que ella misma dejó decidido.
MOTORES = {
    "splash": Mantenedor(("splash-actualizar",)),
    "llamacpp": Mantenedor(("runtimes-locales", "--forzar", "--solo", "llamacpp"), decide=False),
    "mlx-serve": Mantenedor(("runtimes-locales", "--forzar", "--solo", "mlx-serve"), decide=False),
    "qwegn": Mantenedor(("qwegn-actualizar",)),
    "strata": Mantenedor(("strata-actualizar",)),
    "megakernel": Mantenedor(("megakernel-actualizar",)),
    "nanoattention": Mantenedor(("nanoattention-actualizar", "--instalar"), decide=False),
}
# Lo que mantiene `runtimes-locales` y no es un motor: con esto corren los agentes y los entornos de Python.
PIEZAS = ("node", "node24", "uv", "bun", "github-mcp-server")
# Los motores del registro los actualiza la pasada; esta orden, además, vuelve a probar los vetos vencidos y repone lo
# que falte.
REGISTRADOR = ("motores-registro-actualizar",)


# ── lo que hay y cuándo se miró ─────────────────────────────────────────────────────────────────────────────
def version_en_disco(ident: str) -> str | None:
    """La versión puesta. No usa `motores.instalado`, que oculta los bloqueados."""
    from . import actualizador_verificable
    if ident == "strata":   # la instala su propio programa, en una carpeta que solo él conoce
        return _anotado(ident).get("instalada") or idioma.texto("motor_ultima_version") if motores.instalado(ident) else None
    raiz = actualizador_verificable.raiz_de(ident)
    return actualizador_verificable._enlace(raiz, "actual") or None


def _anotado(ident: str) -> dict:
    datos = util.leer_json(motores_prueba.ESTADO, {})
    fila = datos.get(ident) if isinstance(datos, dict) else None
    return fila if isinstance(fila, dict) else {}


def mirado(ident: str, orden: tuple[str, ...]) -> float:
    """Cuándo miró su mantenedor por última vez, lo lanzara quien lo lanzara."""
    if orden[0] == "runtimes-locales":
        datos = util.leer_json(rutas.REGISTRO_RUNTIMES_LOCALES, {})
        vistos = datos.get("comprobados") if isinstance(datos, dict) else None
        marca = vistos.get(ident) if isinstance(vistos, dict) else None
        return float(marca) if isinstance(marca, (int, float)) else 0.0
    return util.instante_de_fecha(_anotado(ident).get("comprobado")) or 0.0


def en_uso(ident: str) -> bool:
    from . import desinstalar_motor
    return desinstalar_motor.en_uso(ident, motores.registro().get(ident) or {})


def hay_sitio() -> tuple[bool, str]:
    """¿Está el Mac libre? No se pide memoria: la mayoría se prueba sin cargar un modelo, y los demás miran por su cuenta
    si les cabe. Pedirla aquí dejaría sin actualizar a los Macs pequeños."""
    from . import generar, procesos
    libre, motivo = motores_prueba.nadie_trabajando()
    if not libre:
        return False, motivo
    if ocupado := generar.en_uso(solo_trabajo=True):
        return False, "hay generación en curso: " + ", ".join(ocupado)
    if procesos.presion_memoria() == 4:   # Compilar ahora dejaría el Mac sin responder
        return False, "la memoria está al límite"
    return True, ""


def cabe(raiz: str | None, descarga: int | None = None) -> tuple[bool, str]:
    """¿Hay disco para otra versión? Ocupará como la que hay puesta, que suele ser mucho más que su descarga."""
    from . import limpieza
    ocupa = limpieza._bytes(os.path.realpath(os.path.join(raiz, "actual"))) if raiz else 0
    try:
        espacio.comprobar(raiz or rutas.H, max(ocupa, int(descarga or 0)), margen_gib=MARGEN_GIB)
    except (OSError, RuntimeError) as error:
        return False, str(error)
    return True, ""


def con_red() -> bool:
    """¿Hay conexión? Un mantenedor que no pudo descargar sale igual que uno que no pudo compilar."""
    try:
        socket.create_connection(("github.com", 443), timeout=5).close()
    except OSError:
        return False
    return True


# ── ejecución ───────────────────────────────────────────────────────────────────────────────────────────────
def ejecutar(orden: tuple[str, ...], pedido: str | None = None) -> tuple[int, str]:
    """Lanza un mantenedor. Devuelve su código y la última línea de lo que dijo, que es la conclusión. `pedido` es el motor
    que la persona ha pedido instalar aunque lo quitara o use una versión suya."""
    programa = rutas.orden_propia(orden[0])
    if not os.path.isfile(programa):
        return 2, idioma.texto("brida_falta_orden", orden=orden[0])
    try:
        r = subprocess.run([programa, *orden[1:]], capture_output=True, text=True, timeout=PLAZO_S,
                           stdin=subprocess.DEVNULL, cwd=rutas.cwd_seguro(),
                           env={**os.environ, **TRABAJOS, "PATH": rutas.PATH_COMPLETO,
                                **({motores_desinstalados.VARIABLE_PEDIDO: pedido} if pedido else {})})
    except subprocess.TimeoutExpired:
        return 2, "no terminó a tiempo"
    except OSError as error:
        return 2, f"no arrancó: {type(error).__name__}"
    lineas = [x.strip() for x in (r.stdout + "\n" + r.stderr).splitlines() if x.strip()]
    return r.returncode, lineas[-1][:MAX_MOTIVO] if lineas else ""


def _veredicto(codigo: int, detalle: str, antes: str | None, despues: str | None) -> dict:
    fila = {"de": antes, "a": despues, "motivo": detalle or None}
    if codigo == motores_prueba.EX_TEMPFAIL:
        return {**fila, "estado": "aplazado"}
    if codigo != 0:
        return {**fila, "estado": "fallido"}
    return {**fila, "estado": "completado" if despues != antes else "al_dia"}


def version_puesta(ident: str) -> str | None:
    """La versión que hay de un motor con mantenedor propio, también de los que Brida trata como servicio (Magnitude)."""
    from . import estado_sistema
    return version_en_disco(ident) or estado_sistema.version_runtime(motores.registro().get(ident) or {})


def poner_al_dia(ident: str, orden: tuple[str, ...], *, pedido: bool = False) -> dict:
    """Lo que pide la persona: lanza el mantenedor de un motor y cuenta qué ha pasado, {estado, de, a, motivo}. Además de los
    estados de la pasada, «retenido» es que hay otra versión y el mantenedor no la pone, con su porqué."""
    antes, suya = version_puesta(ident), procedencia.motivo_de(ident)
    if ident == "nanoattention" and antes and not suya and motores.instalado(ident):   # sin comprobarla no arranca
        return _nanoattention(ejecutar, version_en_disco)
    codigo, detalle = ejecutar(orden, ident if pedido else None)
    if ident == "splash" and codigo in (0, motores_prueba.EX_TEMPFAIL):   # después cuenta qué modelos ha recargado
        detalle = str(_anotado(ident).get("resultado") or detalle)
    fila = _veredicto(codigo, detalle, antes, version_puesta(ident))
    if fila["estado"] != "al_dia":
        return fila
    if pedido and (not antes or suya) and motores.instalado(ident) and not procedencia.motivo_de(ident):
        return {**fila, "estado": "completado"}   # estaba quitado o era la de la persona, y ya es la de Brida
    if detalle.startswith(("vuelta de ", "no pude ", "no hay ninguna versión")):
        return {**fila, "estado": "fallido"}
    return fila if not detalle or "al día" in detalle else {**fila, "estado": "retenido"}


def _checkpoint_nanoattention() -> str | None:
    """El modelo pequeño con el que se comprueba nanoattention, si está en el disco. No se descarga para esto."""
    from . import bibliotecas
    for hub in bibliotecas.hubs():
        carpeta = os.path.join(hub, MODELO_NANOATTENTION, "snapshots")
        for nombre in sorted(rutas.scandir_nombres_acotado(carpeta)[0], reverse=True):
            if rutas.es_archivo_acotado(os.path.join(carpeta, nombre, "model.safetensors")) == rutas.SI:
                return os.path.join(carpeta, nombre)
    return None


def _version_dejada(raiz: str) -> str | None:
    """La versión de nanoattention que se quitó en la última vuelta atrás. A esa no se vuelve; a una posterior, sí."""
    with contextlib.suppress(OSError):
        with open(os.path.join(raiz, ".volver"), encoding="utf-8") as archivo:
            return next((os.path.basename(x.strip()) for x in archivo if x.startswith("anterior=")), "")
    return None


def _nanoattention(lanzar, version, exigir_sitio=lambda: None) -> dict:
    """Su mantenedor activa la versión nueva antes de comprobarla, y sin la comprobación el motor no arranca. Por eso se
    comprueba aquí, y si no pasa se vuelve a la anterior con la comprobación que ya tenía. Si una pasada se corta entre
    las dos cosas, la siguiente retoma la comprobación."""
    from . import lanzador_nanoattention as lz
    ident, antes, raiz = "nanoattention", version("nanoattention"), lz.raiz_nanoattention()
    marca, copia = os.path.join(raiz, ".validado.json"), os.path.join(raiz, ".validado-anterior.json")
    puesta, dejada = os.path.basename(str(antes)) == lz.VERSION, _version_dejada(raiz)
    comprobada = puesta and (util.leer_json(marca, {}) or {}).get("commit") == lz.COMMIT
    if comprobada or dejada == lz.VERSION or motores.version_frenada(ident, lz.VERSION):
        return _veredicto(0, "", antes, antes)
    checkpoint = _checkpoint_nanoattention()
    if checkpoint is None:
        return _veredicto(motores_prueba.EX_TEMPFAIL,
                          "falta en el disco el modelo con el que se comprueba (Qwen3.5 2B de 4 bits)", antes, antes)
    if not puesta:
        if motores_prueba.fallo_reciente(ident, lz.VERSION, motores_prueba.ESPERA_TRAS_COMPILAR_S):
            return _veredicto(motores_prueba.EX_TEMPFAIL, "no se pudo instalar hace poco; se reintenta más tarde", antes, antes)
        with contextlib.suppress(FileNotFoundError):
            shutil.copy2(marca, copia)
        codigo, detalle = lanzar((*MOTORES[ident].orden, *(("--forzar",) if dejada is not None else ())))
        if codigo not in (0, motores_prueba.EX_TEMPFAIL):
            if not con_red():
                return _veredicto(motores_prueba.EX_TEMPFAIL, "no hay conexión", antes, version(ident))
            motores_prueba.anotar_fallo(ident, lz.VERSION, detalle or "no se pudo instalar")
        if codigo != 0 or version(ident) == antes:
            return _veredicto(codigo, detalle, antes, version(ident))
        exigir_sitio()   # compilar pudo durar una hora, y la comprobación carga un modelo
    codigo, detalle = lanzar(("nanoattention-actualizar", "--validar", "--checkpoint", checkpoint))
    if codigo == motores_prueba.EX_TEMPFAIL:   # no se ha podido comprobar: la pasada siguiente lo retoma
        return _veredicto(codigo, detalle, antes, version(ident))
    if codigo == 0:
        motores_prueba.anotar_estado(ident, instalada=lz.VERSION, prueba=detalle)
        with contextlib.suppress(FileNotFoundError):
            os.unlink(copia)
        return {**_veredicto(0, detalle, antes, version(ident)), "estado": "completado"}
    nueva = version(ident)
    vuelta, motivo = lanzar(("nanoattention-actualizar", "--volver"))
    if version(ident) != nueva:
        with contextlib.suppress(FileNotFoundError):
            os.replace(copia, marca)
    else:   # sin una anterior a la que volver, al menos no se repite la comprobación en cada pasada
        motores.vetar_version(ident, lz.VERSION, detalle)
        detalle = f"{detalle}; no se pudo volver a la versión anterior ({motivo or vuelta})"
    return _veredicto(1, detalle, antes, version(ident))


# ── decisión ────────────────────────────────────────────────────────────────────────────────────────────────
def _freno(ident: str, fila: dict, politica) -> str | None:
    """Lo que la persona dejó decidido sobre él. llama.cpp y mlx-serve salen también entre las piezas: vale lo que se
    haya puesto en cualquiera de los dos sitios."""
    if fila.get("desinstalado"):
        return "la persona lo desinstaló"
    for elemento, categoria in ((f"motor:{ident}", "motor"), (f"runtime:bin/{ident}", "runtime")):
        puesta = politica(elemento, categoria)
        if puesta["canal"] == "fijado":
            return "el elemento está fijado"
        if not puesta["automatico"] and (categoria == "motor" or puesta["actualizado"]):
            return "la actualización automática está desactivada para este elemento"
    return None


def _exigir_sitio(col: dict) -> None:
    libre, motivo = col["hay_sitio"]()
    if not libre:
        raise SinSitio(motivo)


def _a_medio_poner(ident: str) -> bool:
    """Descargado y a la espera de su prueba sin que haya otra versión puesta: también se sigue con él."""
    return " lista, pendiente de prueba (" in str(_anotado(ident).get("resultado") or "")


def atender_motor(ident: str, *, col: dict, politica, ahora: float, insistir: bool = False) -> dict | None:
    """Pone al día un motor. `None` si no hay nada que contar: no está o se acaba de mirar. Con `insistir`, aunque se acabe:
    entonces no se pudo."""
    from . import actualizador_verificable, motores_reconciliar
    mantenedor, fila = MOTORES[ident], motores.registro().get(ident) or {}
    antes = col["version_mantenida"](ident)
    esperando = _a_medio_poner(ident)   # la miró alguien que no pudo probarla: no cuenta como mirada
    if (antes is None and not esperando) or (
            not insistir and not esperando and util.reciente(mirado(ident, mantenedor.orden), RECIENTE_S, ahora)):
        return None
    omitido = {"estado": "omitido", "de": antes, "a": None}
    if freno := _freno(ident, fila, politica):
        return {**omitido, "motivo": freno}
    if suya := procedencia.motivo_de(ident):
        return {**omitido, "motivo": suya}
    if (motivo := motores.motivo_sin_automatico(ident)) and not (mantenedor.decide and motores.activa_autorizada(ident)):
        return {**omitido, "motivo": motivo}
    if ident in motores.SIN_FRENOS:   # su versión nueva convive con la que esté en marcha: no hay a qué esperar
        codigo, detalle = col["ejecutar_mantenedor"](mantenedor.orden)
        return _veredicto(codigo, detalle, antes, col["version_mantenida"](ident))
    if col["motor_en_uso"](ident):
        return {**omitido, "estado": "aplazado", "motivo": "se está usando"}
    _exigir_sitio(col)
    hay_disco, motivo = cabe(actualizador_verificable.raiz_de(ident))
    if not hay_disco:
        return {**omitido, "estado": "aplazado", "motivo": motivo}
    permitido, motivo = motores_reconciliar.autorizado_para_instalar(ident)
    if not permitido:
        return {**omitido, "estado": "pendiente", "motivo": motivo}
    if ident == "nanoattention":
        return _nanoattention(col["ejecutar_mantenedor"], col["version_mantenida"], lambda: _exigir_sitio(col))
    codigo, detalle = col["ejecutar_mantenedor"](mantenedor.orden)
    return _veredicto(codigo, detalle, antes, col["version_mantenida"](ident))


def atender_pieza(nombre: str, *, col: dict, politica, aplicar, ahora: float, insistir: bool = False) -> dict | None:
    """Pone al día una pieza con `aplicar`, que guarda el estado anterior, la prueba y vuelve atrás si falla. Los
    programas abiertos siguen con la suya: cada versión tiene su carpeta y solo cambia un enlace."""
    from . import motores_reconciliar
    antes = col["links_runtime"](nombre)["actual"]
    if antes is None or (not insistir and util.reciente(mirado(nombre, ("runtimes-locales",)), RECIENTE_S, ahora)):
        return None
    puesta = politica(f"runtime:bin/{nombre}", "runtime")
    if puesta["canal"] == "fijado" or not puesta["automatico"]:
        return {"estado": "omitido", "de": antes, "a": None, "motivo": "la persona no quiere que se actualice sola"}
    if suya := procedencia.motivo(nombre, os.path.join(rutas.RUNTIMES_LOCALES, nombre)):
        return {"estado": "omitido", "de": antes, "a": None, "motivo": suya}
    _exigir_sitio(col)
    hay_disco, motivo = cabe(os.path.join(rutas.RUNTIMES_LOCALES, nombre))
    if not hay_disco:
        return {"estado": "aplazado", "de": antes, "a": None, "motivo": motivo}
    permitido, motivo = motores_reconciliar.autorizado_para_pieza(nombre)
    if not permitido:
        return {"estado": "pendiente", "de": antes, "a": None, "motivo": motivo}
    return aplicar(nombre, col)
