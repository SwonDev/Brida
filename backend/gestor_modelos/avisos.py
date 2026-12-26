"""Ciclo de vida compartido de los avisos del vigilante y la actividad."""
from __future__ import annotations

import json
import os
import re
import shutil
import sys
import time

from . import identidad

MAX_HISTORIAL = 50
CADUCIDAD_APLAZADO = 24 * 60 * 60
# Los ajustes automáticos que ya ocurrieron (cambio de motor, vuelta atrás e inestabilidad
# vigilada) son resultados, no avisos: van al Historial (Actividad) y no cuentan para el distintivo «N avisos».
_PREFIJOS_INFO = ("comparativa:programada:", "comparativa:resultado:", "pruebas_pesadas:sesion:",
                  "comparativa:revertido:", "comparativa:cambio:", "comparativa:inestable:")
# Fragmentos en minúscula de los textos que producen las causas ajenas al caso (ver pruebas_pesadas.debe_cancelar,
# pruebas_pesadas.guardia_actividad, pruebas_pesadas.ventana y comparativa_motores.ejecutar_caso). Un fallo propio del
# motor, aunque mencione «worker», no es ambiental.
_CAUSAS_ENTORNO = (
    "apareció trabajo ajeno", "proceso(s) de agente trabajando", "un chat volvió a cargarse", "memoria libre",
    "presión de memoria", "la memoria cayó",
    *(f"{nombre} no está montado" for nombre in (identidad.anterior("almacenamiento"),) if nombre),
)


def _causas_volumen_desconectado() -> tuple[str, ...]:
    """Los avisos de almacén no disponible con el nombre vigente y con el genérico, en todos los idiomas: el aviso
    guardado pudo escribirse con otro."""
    from .almacenamiento_config import avisos_sin_almacen
    return tuple(aviso.lower() for aviso in avisos_sin_almacen())


def es_causa_de_entorno(texto: str) -> bool:
    texto = str(texto or "").lower()
    return any(causa in texto for causa in _CAUSAS_ENTORNO + _causas_volumen_desconectado())


# Lo que el catálogo añade entre paréntesis al nombre de un modelo: datos para sus etiquetas, no para una frase.
_ETIQUETA = (r"(?:local|visi[oó]n|(?:mlx|gguf)(?: lossless)?|(?:hf-)?safetensors|lossless|mtp|int[0-9]{1,2}|b?fp?[0-9]{1,2}|"
             r"[0-9]{1,2}[ -]?bits?|(?:ud-)?i?q[0-9][a-z0-9_]*|[0-9.]+ ?bpw|[0-9]+(?:[.,][0-9]+)? ?[km])")
# Un paréntesis que empieza por «local» es entero del catálogo, también si nombra una técnica que no está en la lista.
_ETIQUETAS = re.compile(rf" \((?:local(?:, ?[^(),]+)+|{_ETIQUETA}(?:, ?{_ETIQUETA})*)\)", re.I)
_SIN_CENSURA = re.compile(r"\b(?:sin censura|uncensored)\b", re.I)


def sin_etiquetas(texto: str) -> str:
    """«Modelo 7B (local, visión, 512K) falla» → «Modelo 7B falla». Un paréntesis con otra cosa se queda, y «sin censura»,
    que distingue al modelo, también."""
    return _ETIQUETAS.sub(lambda m: f" {c[0]}" if (c := _SIN_CENSURA.search(m[0])) else "", texto)


def clasificar(clave: str, aviso: dict, ahora: float | None = None) -> dict:
    """Devuelve el contrato normalizado; los ids se conservan como claves estables."""
    ahora = time.time() if ahora is None else float(ahora)
    texto = sin_etiquetas(str(aviso.get("texto") or "aviso sin detalle").strip())
    desde = aviso.get("desde", aviso.get("fecha", ahora))
    try:
        desde = float(desde)
    except (TypeError, ValueError):
        desde = ahora
    origen = str(aviso.get("origen") or clave.split(":", 1)[0] or "vigilante")
    salida = {"texto": texto[:1000], "desde": desde, "severidad": "aviso", "origen": origen}
    if clave.startswith(_PREFIJOS_INFO):
        salida["severidad"] = "info"
    elif clave.startswith(("comparativa:aplazada:", "pruebas_pesadas:aplazada:")):
        salida.update(severidad="aviso", caduca=desde + CADUCIDAD_APLAZADO)
    elif clave.startswith("pruebas_pesadas:agotado:"):
        caso = clave.removeprefix("pruebas_pesadas:agotado:")
        salida.update(severidad="error", accion=f"reintentar:{caso}")
    elif clave.startswith("pruebas_pesadas:recarga:"):
        chat = clave.removeprefix("pruebas_pesadas:recarga:")
        salida.update(severidad="error", accion=f"recargar:{chat}")
    else:
        salida["severidad"] = aviso.get("severidad") if aviso.get("severidad") in ("info", "aviso", "error") else "aviso"
        if aviso.get("accion"):
            salida["accion"] = str(aviso["accion"])
        if aviso.get("caduca") is not None:
            try:
                salida["caduca"] = float(aviso["caduca"])
            except (TypeError, ValueError):
                pass
    return salida


def registrar_aviso_vigilante(clave: str, texto: str, *, caduca: float | None = None,
                              ahora: float | None = None) -> dict:
    """Guarda una alerta compartida con `modelos-vigilante`, bajo el cerrojo del mismo estado."""
    from . import rutas, util

    ruta = rutas.estado("vigilante.json")
    instante = time.time() if ahora is None else float(ahora)
    with util.cerrojo(ruta + ".lock"):
        try:
            with open(ruta, encoding="utf-8") as archivo:
                estado = json.load(archivo)
        except (OSError, ValueError):
            estado = {}
        if not isinstance(estado, dict):
            estado = {}
        avisos = estado.get("avisos")
        if not isinstance(avisos, dict):
            avisos = estado["avisos"] = {}
        previo = avisos.get(clave)
        aviso = {"texto": str(texto)[:1000], "desde": previo.get("desde", instante)
                 if isinstance(previo, dict) else instante,
                 "severidad": "aviso", "origen": "vigilante"}
        if caduca is not None:
            aviso["caduca"] = float(caduca)
        avisos[clave] = aviso
        util.guardar_json(ruta, estado)
    return aviso


# Los avisos sin botón de arreglar que cuentan la misma avería con otra clave: `<prefijo>:<modelo o motor>`.
_AVISOS_DE = {
    "motor_caido": ("caida", "colgado"),
    "motor_colgado": ("caida", "colgado"),
    "modelo_incompatible": ("binario", "fallback"),
    "modelo_corrupto": ("integridad", "archivo_ilegible"),
    "dependencia_faltante": ("motor",),
}


def retirar_reparado(averia: dict) -> list[str]:
    """Quita al momento los avisos de una avería ya reparada, sin esperar a la siguiente pasada del vigilante. Devuelve sus
    claves. Si la avería vuelve, el vigilante la avisa otra vez."""
    from . import rutas, util

    objetivo = averia.get("objetivo") if isinstance(averia.get("objetivo"), dict) else {}
    sujetos = [s for s in (objetivo.get("modelo"), objetivo.get("motor")) if isinstance(s, str)]
    claves = {f"{prefijo}:{sujeto}" for prefijo in _AVISOS_DE.get(averia.get("codigo"), ()) for sujeto in sujetos}
    accion = f"arreglar:{averia.get('id')}"
    ruta = rutas.estado("vigilante.json")
    try:
        with util.cerrojo(ruta + ".lock"):
            estado = util.leer_json(ruta, None)
            guardados = estado.get("avisos") if isinstance(estado, dict) else None
            if not isinstance(guardados, dict):
                return []
            resueltos = [c for c, a in guardados.items() if c in claves or isinstance(a, dict) and a.get("accion") == accion]
            for clave in resueltos:
                del guardados[clave]
            if resueltos:
                util.guardar_json(ruta, estado)
    except OSError:   # la reparación ya está hecha: el vigilante lo quitará en su pasada
        return []
    return resueltos


def apartar_danado(ruta: str, texto: str, rehacer=None) -> str:
    """Guarda aparte, junto a él, un archivo que se lee pero no se entiende, lo dice una vez y devuelve dónde ha quedado.

    `texto` es la clave del aviso, con un hueco `ruta`. `rehacer` escribe lo que se haya podido salvar; si no puede, el
    archivo vuelve a su sitio. Quien llama tiene el cerrojo del archivo y lo ha releído dentro: otro proceso pudo
    haberlo apartado ya y empezado uno bueno."""
    from . import aprovision_journal, idioma

    aparte = aprovision_journal.nombre_apartado(ruta)
    os.replace(ruta, aparte)
    if rehacer is not None:
        try:
            rehacer()
        except BaseException:
            os.replace(aparte, ruta)
            raise
    casa = os.path.expanduser("~")
    visible = "~" + aparte.removeprefix(casa) if aparte.startswith(casa + os.sep) else aparte
    mensaje = idioma.texto(texto, ruta=visible)
    try:
        registrar_aviso_vigilante(f"apartado:{os.path.basename(aparte)}", mensaje)
    except OSError as error:   # ya está a salvo: no poder avisar no impide seguir
        sys.stderr.write(f"{mensaje} ({type(error).__name__})\n")
    return aparte


def guardar_estado_vigilante(estado: dict, avisos_iniciales: dict, ruta: str) -> None:
    """Guarda la pasada sin pisar avisos creados o reconocidos por otro proceso durante ella."""
    from . import util

    with util.cerrojo(ruta + ".lock"):
        try:
            with open(ruta, encoding="utf-8") as archivo:
                reciente = json.load(archivo)
        except (OSError, ValueError):
            reciente = {}
        recientes = reciente.get("avisos") if isinstance(reciente, dict) else {}
        actuales = estado.get("avisos")
        if not isinstance(recientes, dict):
            recientes = {}
        if not isinstance(actuales, dict):
            actuales = estado["avisos"] = {}
        iniciales = avisos_iniciales if isinstance(avisos_iniciales, dict) else {}
        for clave, aviso in recientes.items():
            if clave not in iniciales or aviso != iniciales.get(clave):
                if clave not in actuales or actuales.get(clave) == iniciales.get(clave):
                    actuales[clave] = aviso
        for clave, aviso in iniciales.items():
            if clave not in recientes and actuales.get(clave) == aviso:
                actuales.pop(clave, None)
        util.guardar_json(ruta, estado)


def depurar(estado: dict, catalogo: dict, ahora: float | None = None) -> list[tuple[str, str]]:
    """Retira de `estado` los avisos sin causa viva: caducados, de un modelo que ya no está en el catálogo
    e informes de ajustes ya hechos (pasan al Historial). Devuelve las parejas (clave, motivo)."""
    ahora = time.time() if ahora is None else float(ahora)
    avisos = estado.get("avisos")
    retirados = []
    for clave, aviso in list(avisos.items()) if isinstance(avisos, dict) else ():
        if not isinstance(aviso, dict):
            continue
        try:
            caduca = aviso.get("caduca")
            prefijo, _, sujeto = clave.partition(":")
            if caduca is not None and float(caduca) <= ahora:
                motivo = "caducado"
            elif prefijo in ("binario", "caida", "colgado") and sujeto and sujeto not in catalogo:
                motivo = "el modelo ya no está en el catálogo"
            elif clasificar(clave, aviso).get("severidad") == "info":
                motivo = "información de un ajuste: va al Historial"
                a_historial(estado, clave, {**aviso, "origen": aviso.get("origen") or "vigilante"})
            else:
                continue
        except (TypeError, ValueError):
            continue
        avisos.pop(clave, None)
        retirados.append((clave, motivo))
    return retirados


def depurar_guardados() -> list[dict]:
    """Aplica `depurar` al estado guardado, sin esperar al vigilante (puede ser el de otra versión). Sin un
    catálogo legible no retira nada: no se sabría qué modelos siguen existiendo."""
    from . import guardia_agentes, rutas, util

    try:
        with open(os.path.expanduser("~/.minimax/modelos-locales.json"), encoding="utf-8") as archivo:
            datos = json.load(archivo)
        catalogo = datos.get("modelos", datos)
    except (OSError, ValueError, AttributeError):
        return []
    if not isinstance(catalogo, dict) or not catalogo:
        return []
    ruta = rutas.estado("vigilante.json")
    with util.cerrojo(ruta + ".lock"):
        try:
            with open(ruta, encoding="utf-8") as archivo:
                estado = json.load(archivo)
        except (OSError, ValueError):
            return []
        if not isinstance(estado, dict) or not isinstance(estado.get("avisos"), dict):
            return []
        retirados = depurar(estado, catalogo)
        if "agentes" in estado["avisos"] and not guardia_agentes.revisar():
            del estado["avisos"]["agentes"]
            retirados.append(("agentes", "los servicios ya están corregidos"))
        if retirados:
            util.guardar_json(ruta, estado)
    return [{"clave": clave, "motivo": motivo} for clave, motivo in retirados]


def grupo_programado(aviso: dict) -> tuple[str, ...]:
    """Los modelos del catálogo que nombra el aviso de una comparativa programada."""
    coincidencia = re.match(r"Comparativa programada para (.*?):", str(aviso.get("texto") or ""))
    if not coincidencia:
        return ()
    return tuple(sorted({modelo.strip() for modelo in coincidencia.group(1).split(",") if modelo.strip()}))


def _recortar_historial(historial: list[dict]) -> list[dict]:
    grupos = {}
    conservados = []
    for entrada in historial:
        if entrada.get("tipo") != "programada":
            conservados.append(entrada)
            continue
        grupo = tuple(entrada.get("grupo") or grupo_programado(entrada))
        if not grupo:
            conservados.append(entrada)
            continue
        anterior = grupos.get(grupo)
        if anterior is None or float(entrada.get("desde") or 0) >= float(anterior.get("desde") or 0):
            grupos[grupo] = entrada
    conservados.extend(grupos.values())
    conservados.sort(key=lambda entrada: float(entrada.get("desde") or 0))
    return conservados[-MAX_HISTORIAL:]


def a_historial(estado: dict, clave: str, aviso: dict) -> None:
    normalizado = clasificar(clave, aviso)
    normalizado["id"] = clave
    if clave.startswith("comparativa:programada:"):
        normalizado["tipo"] = "programada"
        grupo = grupo_programado(normalizado)
        if grupo:
            normalizado["grupo"] = list(grupo)
    elif clave.startswith("comparativa:resultado:"):
        normalizado["tipo"] = "resultado"
        if "sin las celdas de 128k" in normalizado["texto"].lower():
            normalizado["texto"] = normalizado["texto"].replace("sin cambio:", "no concluyente:", 1)
    else:
        normalizado["tipo"] = "sesion"
    historial = estado.setdefault("historial_avisos", [])
    if not isinstance(historial, list):
        historial = estado["historial_avisos"] = []
    historial.append(normalizado)
    estado["historial_avisos"] = _recortar_historial(historial)


def retirar_programadas(estado: dict, modelo: str) -> None:
    historial = estado.get("historial_avisos") or []
    estado["historial_avisos"] = [
        entrada for entrada in historial
        if entrada.get("tipo") != "programada" or modelo not in (entrada.get("grupo") or grupo_programado(entrada))
    ]


def reconciliar_programadas(estado: dict, casos: dict) -> None:
    """Retira el anuncio cuando ninguno de los modelos del grupo sigue pendiente."""
    pendientes = {
        str(caso.get("modelo")) for caso in casos.values()
        if isinstance(caso, dict) and caso.get("estado") == "pendiente" and caso.get("modelo")
    }
    estado["historial_avisos"] = [
        entrada for entrada in (estado.get("historial_avisos") or [])
        if entrada.get("tipo") != "programada"
        or all(modelo in pendientes for modelo in (entrada.get("grupo") or grupo_programado(entrada)))
    ]


def importar(estado: dict, clave: str, aviso: dict, *, ahora: float | None = None) -> None:
    """Incorpora una notificación del productor en avisos o historial."""
    ahora = time.time() if ahora is None else float(ahora)
    normalizado = clasificar(clave, aviso, ahora)
    if normalizado["severidad"] == "info":
        a_historial(estado, clave, normalizado)
        if clave.startswith("comparativa:resultado:"):
            modelo = clave.removeprefix("comparativa:resultado:").removeprefix("comparativa:").split(":", 1)[0]
            if modelo:
                retirar_programadas(estado, modelo)
        estado.setdefault("avisos", {}).pop(clave, None)
        return
    if clave.startswith("comparativa:aplazada:"):
        modelo = clave.removeprefix("comparativa:aplazada:").removeprefix("comparativa:").rsplit(":", 1)[0]
        if modelo:
            retirar_programadas(estado, modelo)
    if "caduca" in normalizado and normalizado["caduca"] <= ahora:
        estado.setdefault("avisos", {}).pop(clave, None)
        return
    estado.setdefault("avisos", {})[clave] = normalizado


def _resetear_caso(ruta_pruebas: str, caso: str, motivo: str) -> bool:
    try:
        with open(ruta_pruebas, encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        return False
    hecho = (datos.get("hechos") or {}).get(caso)
    if not isinstance(hecho, dict):
        return False
    actualizado = {**hecho, "estado": "pendiente", "intentos": 0, "ultimo": 0, "motivo": motivo}
    if actualizado == hecho:
        return False
    datos["hechos"][caso] = actualizado
    temporal = f"{ruta_pruebas}.{os.getpid()}.tmp"
    with open(temporal, "w", encoding="utf-8") as f:
        json.dump(datos, f, ensure_ascii=False, indent=1)
        f.write("\n")
    os.replace(temporal, ruta_pruebas)
    return True


def _respaldar(ruta: str, sello: str) -> str:
    """Copia `ruta` a `ruta.<sello>.bak` (con sufijo numérico si ya existe) y devuelve la ruta del respaldo."""
    respaldo = f"{ruta}.{sello}.bak"
    sufijo = 1
    while os.path.exists(respaldo):
        respaldo = f"{ruta}.{sello}.{sufijo}.bak"
        sufijo += 1
    shutil.copy2(ruta, respaldo)
    return respaldo


def migrar_heredados(estado: dict, ruta_estado: str, ruta_pruebas: str, *, ahora: float | None = None) -> bool:
    """Migra una sola vez el estado previo, con respaldo y sin volver a importar avisos retirados."""
    if int(estado.get("version_avisos") or 0) >= 1:
        return False
    ahora = time.time() if ahora is None else float(ahora)
    sello = time.strftime("%Y%m%dT%H%M%S", time.localtime(ahora))
    for ruta in (ruta_estado, ruta_pruebas):
        if os.path.isfile(ruta):
            _respaldar(ruta, sello)
    avisos = estado.get("avisos") or {}
    activos = {}
    for clave, aviso in avisos.items():
        normalizado = clasificar(clave, aviso, ahora)
        if clave.startswith(("comparativa:aplazada:", "pruebas_pesadas:aplazada:")):
            continue
        if normalizado["severidad"] == "info":
            a_historial(estado, clave, normalizado)
            continue
        caso = clave.removeprefix("pruebas_pesadas:agotado:") if clave.startswith("pruebas_pesadas:agotado:") else None
        if caso and es_causa_de_entorno(normalizado["texto"]):
            _resetear_caso(ruta_pruebas, caso, normalizado["texto"])
            continue
        if normalizado.get("caduca", ahora + 1) <= ahora:
            continue
        activos[clave] = normalizado
    estado["avisos"] = activos
    estado["historial_avisos"] = _recortar_historial(estado.get("historial_avisos") or [])
    estado["version_avisos"] = 1
    return True


def reconciliar(estado: dict, hechos: dict, *, recargas: dict | None = None,
                casos_en_curso: set[str] | None = None, ahora: float | None = None) -> None:
    ahora = time.time() if ahora is None else float(ahora)
    avisos = estado.setdefault("avisos", {})
    for clave, aviso in list(avisos.items()):
        caduca = aviso.get("caduca")
        if caduca is not None and float(caduca) <= ahora:
            avisos.pop(clave, None)
            continue
        if clave.startswith("pruebas_pesadas:agotado:"):
            caso = clave.removeprefix("pruebas_pesadas:agotado:")
            hecho = hechos.get(caso) or {}
            if hecho.get("estado") in ("pendiente", "en_curso", "completado", "medido", "descartado"):
                avisos.pop(clave, None)
        elif clave.startswith("pruebas_pesadas:aplazada:"):
            caso = clave.removeprefix("pruebas_pesadas:aplazada:").rsplit(":", 1)[0]
            if (hechos.get(caso) or {}).get("estado") in ("en_curso", "completado", "medido"):
                avisos.pop(clave, None)
        elif clave.startswith("comparativa:aplazada:"):
            caso = clave.removeprefix("comparativa:aplazada:").rsplit(":", 1)[0]
            if caso in (casos_en_curso or set()):
                avisos.pop(clave, None)
        elif clave.startswith("pruebas_pesadas:recarga:"):
            chat = clave.removeprefix("pruebas_pesadas:recarga:")
            if (recargas or {}).get(chat, {}).get("ok"):
                avisos.pop(clave, None)

