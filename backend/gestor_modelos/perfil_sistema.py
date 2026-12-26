"""Perfil medido del sistema y admisión de un artefacto.

`hardware.perfil()` guarda lo estable (chip, RAM, Metal, sistema) y caduca en 24 h o cuando cambia
la máquina. Aquí está lo que cambia de un minuto a otro y lo que decide si un artefacto puede entrar:

- memoria disponible ahora, con la medición de `hardware.memoria_medida()`;
- disco por raíz elegida: presencia, espacio y una sonda de escritura;
- admisión de un artefacto en tres estados —`cabe`, `aviso`, `no_cabe`— con su motivo en español.

Toda la medición de una raíz —enlaces, volumen, existencia, `statfs` y sonda— corre dentro de un
único plazo en un hilo daemon: un montaje colgado devuelve `inaccesible` en vez de bloquear al
llamador. Ese hilo no se puede cancelar, así que como mucho hay uno por ruta y `TOPE_HILOS` en
total. No se hace ninguna conexión de red: si un montaje de red no responde, lo dice el plazo.

No resuelve raíces: usa las que `rutas` ya resolvió al importarse (a las que escribe el resto del
backend) o las que reciba. No mide motores ni modelos instalados.
"""

from __future__ import annotations

import os
import shutil
import tempfile
import threading
import time

from . import cantidades, espacio, hardware, modalidades, rutas

VERSION_PERFIL = 1
GIB = 1024**3
# Margen extra sobre los 16 GiB de modalidades para no decir «cabe» cuando va justo.
AVISO_MARGEN_GIB = 8.0
# Y sobre el espacio exigido por `espacio.comprobar`, para lo mismo.
AVISO_DISCO_GIB = 10.0
# Plazo de la medición completa de una raíz: comprobar volumen, existencia, espacio y sonda.
SONDA_TIMEOUT_S = 2.0
SONDA_BYTES = 64 * 1024
# Hilos de medición vivos a la vez, contando los atascados: las cinco raíces y alguna ruta suelta.
TOPE_HILOS = 8
RAIZ_VOLUMENES = "/Volumes"

ESTADOS = ("cabe", "aviso", "no_cabe")


_EN_VUELO: set[str] = set()
_CERROJO = threading.Lock()


def _con_plazo(clave: str, funcion, espera: float):
    """Ejecuta `funcion` en un hilo daemon y espera como mucho `espera` segundos.

    Devuelve `(True, resultado)` o `(False, motivo)`. Un hilo atascado en una llamada al sistema no
    se puede cancelar desde Python y conserva sus descriptores hasta que el sistema responda. Para
    que no se acumulen, mientras la medición de `clave` no termine las siguientes fallan al instante
    sin crear otro hilo, y en total no hay más de `TOPE_HILOS`. El hilo es daemon: el cierre del
    intérprete no lo espera.
    """
    with _CERROJO:
        if clave in _EN_VUELO:
            return False, "colgado: la medición anterior de esta raíz no ha terminado"
        if len(_EN_VUELO) >= TOPE_HILOS:
            return False, f"hay {TOPE_HILOS} mediciones sin terminar; no abro otra"
        _EN_VUELO.add(clave)
    resultado: list = []
    hecha = threading.Event()

    def correr() -> None:
        try:
            resultado.append(funcion())
        except Exception:  # noqa: BLE001  (un fallo de medida se trata como «sin dato»)
            pass
        finally:
            with _CERROJO:
                _EN_VUELO.discard(clave)
            hecha.set()

    threading.Thread(target=correr, name="brida-medida-disco", daemon=True).start()
    if not hecha.wait(espera):
        return False, f"sin respuesta en {espera:g} s"
    if not resultado:
        return False, "no se pudo medir la raíz"
    return True, resultado[0]


def _volumen_de(ruta: str) -> str:
    """Punto de montaje esperado de `ruta` (ya resuelta): `/Volumes/<disco>` o `/`. Solo texto, sin distinguir
    mayúsculas, como el sistema de archivos de macOS."""
    base = RAIZ_VOLUMENES + os.sep
    if ruta.casefold().startswith(base.casefold()):
        return ruta[: len(base)] + ruta[len(base):].split(os.sep, 1)[0]
    return os.sep


def _ancestro_existente(ruta: str, volumen: str) -> str | None:
    """Primer directorio que existe entre `ruta` y su volumen, sin salir de él.

    No cruza el punto de montaje: si el volumen no existe, no se sube a `/Volumes` ni a `/` para
    medir el disco equivocado. Devuelve None en ese caso.
    """
    actual = ruta
    while True:
        if os.path.isdir(actual):
            return actual
        if actual == volumen or len(actual) <= len(volumen):
            return None
        actual = os.path.dirname(actual)


def _sonda_escritura(raiz: str, bytes_sonda: int = SONDA_BYTES) -> float | None:
    """Milisegundos que tarda escribir y borrar un fichero pequeño en `raiz`, o None si no se puede.

    El fichero es siempre nuevo (`mkstemp`): en un volumen compartido, un enlace plantado con un nombre
    previsible haría escribir sobre su destino.
    """
    inicio = time.monotonic()
    try:
        descriptor, destino = tempfile.mkstemp(prefix=".perfil-sonda-", dir=raiz)
    except OSError:
        return None
    try:
        with os.fdopen(descriptor, "wb") as f:
            f.write(b"\0" * bytes_sonda)
            f.flush()
            os.fsync(f.fileno())
    except OSError:
        return None
    finally:
        try:
            os.unlink(destino)
        except OSError:
            pass
    return round((time.monotonic() - inicio) * 1000, 1)


def _medir_disco(raiz: str, sonda: bool) -> dict:
    """Medición completa de una raíz. Corre dentro del plazo de `disco()`."""
    if rutas.es_marcador_no_montado(raiz):
        return {"raiz": raiz, "estado": "ausente", "motivo": "el volumen de datos no está montado"}
    # Resuelta: un enlace hacia un volumen se juzga por el volumen, no por la carpeta del enlace.
    real = os.path.realpath(os.path.expanduser(raiz))
    volumen = _volumen_de(real)
    # Existir no basta: la carpeta de `/Volumes` puede sobrevivir al desmontaje y es del disco interno.
    if volumen != os.sep and not os.path.ismount(volumen):
        return {"raiz": raiz, "estado": "ausente", "motivo": f"volumen ausente: {volumen} no está montado"}
    if os.path.isdir(real):
        destino, estado = real, "presente"
    else:
        destino = _ancestro_existente(real, volumen)
        if destino is None:
            return {"raiz": raiz, "estado": "ausente", "motivo": "no hay un ancestro utilizable"}
        estado = "por-crear"
    uso = shutil.disk_usage(destino)
    datos = {
        "raiz": raiz,
        "estado": estado,
        "libre_gib": round(uso.free / GIB, 1),
        "total_gib": round(uso.total / GIB, 1),
    }
    if estado == "por-crear":
        datos["medida_en"] = destino
    if sonda:
        milisegundos = _sonda_escritura(destino)
        datos["sonda_ms"] = milisegundos
        if milisegundos is None:
            datos["estado"] = "inaccesible"
            datos["motivo"] = "no se puede escribir en la raíz"
    return datos


def disco(raiz: str | None, *, sonda: bool = True, espera: float = SONDA_TIMEOUT_S) -> dict:
    """Espacio y latencia de una raíz, con plazo para el ciclo completo.

    `estado` es `presente`, `por-crear` (la carpeta no existe pero su volumen sí), `ausente`
    (el volumen no está montado) o `inaccesible` (sin medida dentro del plazo). Con `sonda`,
    mide además una escritura pequeña. Nunca lanza por un montaje caído.
    """
    if not raiz:
        return {"raiz": None, "estado": "ausente", "motivo": "sin raíz"}
    clave = os.path.abspath(os.path.expanduser(raiz))
    listo, datos = _con_plazo(clave, lambda: _medir_disco(raiz, sonda), espera)
    if not listo:
        return {"raiz": raiz, "estado": "inaccesible", "motivo": datos}
    return datos


def _raices_medidas(raices: dict[str, str] | None, *, sonda: bool, espera: float) -> dict:
    if raices is None:
        # No se llama a `rutas.raices_efectivas()`: releería `raices.json` y sondearía por su cuenta el
        # almacenamiento de cada raíz (un `stat` con plazo y, si no existe, una escritura de prueba en su ancestro).
        if rutas.RAICES_ERROR:
            return {"error": rutas.RAICES_ERROR}
        raices = {
            "nvme": rutas.NVME,
            "hf_hub": rutas.HF_HUB,
            "runtimes": rutas.RUNTIMES,
            "generaciones": rutas.GENERACIONES,
            "estado": rutas.ESTADO,
        }
    return {clave: disco(ruta, sonda=sonda, espera=espera) for clave, ruta in raices.items()}


def perfil(
    raices: dict[str, str] | None = None,
    *,
    refrescar: bool = False,
    sonda: bool = False,
    espera: float = SONDA_TIMEOUT_S,
) -> dict:
    """Perfil completo de este momento: hardware estable, memoria medida y disco por raíz.

    Sin `raices` se miden las que `rutas` resolvió al importarse, sin volver a resolverlas; un cambio
    posterior de `raices.json` se ve al reiniciar, como en el resto del backend. `sonda` añade la
    prueba de escritura a cada raíz.
    """
    return {
        "version": VERSION_PERFIL,
        "generado": time.time(),
        "hardware": hardware.perfil(refrescar=refrescar),
        "memoria": hardware.memoria_medida(),
        "metal": hardware.metal(),
        "raices": _raices_medidas(raices, sonda=sonda, espera=espera),
    }


def _validar_artefacto(artefacto) -> dict:
    if not isinstance(artefacto, dict):
        raise ValueError("el artefacto debe ser un diccionario")
    tamano = artefacto.get("bytes")
    if not isinstance(tamano, int) or isinstance(tamano, bool) or tamano < 0:
        raise ValueError("el artefacto debe declarar «bytes» como entero no negativo")
    pesos = artefacto.get("pesos_gib")
    if pesos is not None and (not isinstance(pesos, (int, float)) or isinstance(pesos, bool) or pesos <= 0):
        raise ValueError("«pesos_gib» debe ser un número positivo o nulo")
    return {
        "id": str(artefacto.get("id") or "artefacto"),
        "bytes": tamano,
        "pesos_gib": None if pesos is None else round(float(pesos), 2),
        "requiere_metal": bool(artefacto.get("requiere_metal", False)),
    }


def _disco_para(perfil_actual: dict, raiz: str | None) -> dict:
    medidas = perfil_actual.get("raices") or {}
    if raiz:
        for medida in medidas.values():
            if isinstance(medida, dict) and medida.get("raiz") == raiz:
                return medida
        return disco(raiz, sonda=False)
    # Sin raíz explícita, la de modelos (hf_hub) es la que recibe el artefacto.
    for clave in ("hf_hub", "nvme", "generaciones", "runtimes", "estado"):
        if isinstance(medidas.get(clave), dict):
            return medidas[clave]
    return {"raiz": None, "estado": "ausente", "motivo": medidas.get("error") or "sin raíz de destino"}


def admitir(artefacto, perfil_actual: dict | None = None, *, raiz: str | None = None, sonda: bool = False) -> dict:
    """Decide si un artefacto entra en este Mac: `cabe`, `aviso` o `no_cabe`, con su motivo.

    El artefacto declara `bytes` (tamaño descargado), `pesos_gib` (memoria que pide al cargar) y
    `requiere_metal`. Se reutilizan la regla de memoria de `modalidades` y la de espacio de
    `espacio`: aquí no hay márgenes nuevos, solo la decisión y su explicación. Un volumen ausente
    nunca se mide con el disco de otra ruta: devuelve `no_cabe` con el motivo.
    """
    artefacto = _validar_artefacto(artefacto)
    if not isinstance(perfil_actual, dict):
        perfil_actual = perfil({"raiz": raiz} if raiz else None, sonda=sonda)
    metal = perfil_actual.get("metal") or (perfil_actual.get("hardware") or {}).get("metal") or {}
    memoria = perfil_actual.get("memoria") or {}
    informacion_disco = _disco_para(perfil_actual, raiz)

    def respuesta(estado: str, motivo: str) -> dict:
        return {
            "estado": estado,
            "motivo": motivo,
            "artefacto": artefacto["id"],
            "memoria": memoria,
            "disco": informacion_disco,
            "metal": metal,
        }

    operativo = metal.get("operativo")
    if artefacto["requiere_metal"]:
        if operativo is None:
            return respuesta("no_cabe", "no puedo comprobar si Metal está operativo; no lo doy por bueno")
        if not operativo:
            return respuesta("no_cabe", "esta modalidad necesita Metal y este Mac no lo tiene operativo")

    estado_disco = informacion_disco.get("estado")
    if estado_disco == "ausente":
        return respuesta(
            "no_cabe",
            informacion_disco.get("motivo") or "el volumen de destino no está montado; no lo mido con otro disco",
        )
    if estado_disco == "inaccesible":
        return respuesta(
            "no_cabe", informacion_disco.get("motivo") or "la raíz de destino no responde dentro del plazo"
        )
    libre = informacion_disco.get("libre_gib")
    if libre is None:
        return respuesta("no_cabe", "no puedo medir el espacio libre de la raíz de destino")
    necesario = espacio.requerido_bytes(artefacto["bytes"]) / GIB
    if float(libre) < necesario:
        return respuesta("no_cabe", f"hacen falta {cantidades.disco(necesario * GIB)} libres y quedan {cantidades.disco(float(libre) * GIB)}")

    disponible = memoria.get("disponible_gib")
    admitida, motivo_memoria = modalidades.admision_modalidad(disponible, artefacto["pesos_gib"])
    if not admitida:
        return respuesta("no_cabe", motivo_memoria)

    quedan = float(disponible) - float(artefacto["pesos_gib"])
    sobran = float(libre) - necesario
    if quedan < modalidades.MARGEN_LIBRE_GIB + AVISO_MARGEN_GIB:
        return respuesta("aviso", f"cabe, pero quedarán {cantidades.memoria(quedan)} de memoria: va justo")
    if sobran < AVISO_DISCO_GIB:
        return respuesta("aviso", f"cabe, pero solo sobrarán {cantidades.disco(sobran * GIB)} de disco: va justo")
    return respuesta("cabe", f"quedarán {cantidades.memoria(quedan)} de memoria y {cantidades.disco(sobran * GIB)} de disco")


def resumen(decision: dict) -> str:
    """Una línea para la interfaz: el estado y el motivo, sin jerga."""
    etiquetas = {"cabe": "Entra", "aviso": "Entra con aviso", "no_cabe": "No entra"}
    return f"{etiquetas.get(decision.get('estado'), 'Sin decidir')}: {decision.get('motivo', '')}"
