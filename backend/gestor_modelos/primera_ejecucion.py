"""Asistente de primera ejecución: detección y raíces.

`detectar` solo lee: Mac, RAM, espacio y permisos de cada raíz, motores instalados y modelos
existentes. Con `biblioteca` deriva las raíces de esa biblioteca sin escribir nada. `guardar`
escribe `raices.json` únicamente con confirmación explícita. Cada una de las cinco raíces es libre
e independiente: cualquier carpeta de un volumen externo, de red o del disco del Mac. Lo que antes
era un rechazo pasa a aviso (`red`, `interno`); se rechaza una carpeta que no existe ni se puede
crear, sin permiso, un volumen desmontado o que no responde, el disco del Mac protegido (salvo
`runtimes`) y `estado` dentro de `generaciones` (o al revés). `runtimes` nunca va en red
(`runtimes_en_red`), tampoco por un enlace: los motores se ejecutan en este Mac. Ninguna de las
dos órdenes descarga modelos, crea credenciales ni toca el catálogo. Permiso de escritura: un
temporal propio con plazo (`rutas.sonda_escritura`), nunca `access()`.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import time

from . import acceso_almacenamiento, almacenamiento_config, motores, rutas, util

VERSION_CONTRATO = 1
MAX_STDIN = 4096
COMPROBACIONES = ("mac", "disco", "raices", "motores", "modelos")
AVISO_ESPACIO_GIB = 20
# Papel de cada raíz para la interfaz («Papeles de raíz»). La clave `nvme` se presenta como «Biblioteca».
PAPELES = {"nvme": "Biblioteca", "hf_hub": "Caché de Hugging Face", "runtimes": "Instalaciones de motores",
           "generaciones": "Salidas del Estudio", "estado": "Estado del servicio"}
# El contrato limita el aviso `red` a las raíces de datos. `estado` también se admite en red (solo `runtimes` se
# excluye), pero sin aviso: el texto habla de modelos, y el estado no cambia dónde se ejecuta nada.
RAICES_DE_DATOS = ("nvme", "hf_hub", "generaciones")
MENSAJE_AVISO = {
    "red": "Los modelos se leen por la red; la ejecución usa este Mac. Puede ser más lento y se pausa si la red cae.",
    "interno": "La raíz está en el disco del Mac y queda poco espacio libre.",
    "lento": "Su almacenamiento tarda demasiado en responder: puede estar lento o desconectado.",
    "desconectado": "Se guardó la configuración, pero su volumen dejó de responder justo después. Conéctalo antes "
                    "de usar Brida o vuelve a elegir la carpeta.",
}
MENSAJE_RUNTIMES_EN_RED = ("Los motores se instalan en un disco de este Mac: lo que se ejecuta desde una carpeta de "
                           "red hereda la confianza del otro equipo. En la red puedes guardar modelos, cachés y "
                           "generaciones. No se ha guardado nada.")


def _error(codigo: str, mensaje: str) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error",
            "error": {"codigo": codigo, "mensaje": mensaje}}


def _sysctl(clave: str) -> str | None:
    try:
        r = subprocess.run(["sysctl", "-n", clave], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout.strip() or None


def _mac() -> dict:
    try:
        ram = round(os.sysconf("SC_PHYS_PAGES") * os.sysconf("SC_PAGE_SIZE") / 2**30, 1)
    except (ValueError, OSError):
        ram = None
    try:
        r = subprocess.run(["sw_vers", "-productVersion"], capture_output=True, text=True, timeout=5)
        macos = r.stdout.strip() or None
    except (OSError, subprocess.TimeoutExpired):
        macos = None
    return {"modelo": _sysctl("hw.model"), "chip": _sysctl("machdep.cpu.brand_string"),
            "ram_gib": ram, "macos": macos}


def _accesible(ruta: str) -> bool:
    """Sonda tri-estado (sigue enlaces sin entrar en un montaje que no contesta); en tiempo de uso."""
    return not almacenamiento_config.inaccesible(ruta)


def _volumen_de(ruta: str) -> str | None:
    """Volumen externo al que pertenece la ruta («/Volumes/<nombre>»), o None si es local.

    Se resuelve con `realpath`: un alias como «Macintosh HD» en `/Volumes` apunta al disco del sistema
    y no debe tratarse como un volumen externo desconectado. Si el almacenamiento no responde a
    la sonda tri-estado, no se resuelve (podría bloquearse): basta su texto.
    """
    partes = (os.path.realpath(ruta) if _accesible(ruta) else os.path.abspath(ruta)).split(os.sep)
    if len(partes) >= 3 and partes[1] == "Volumes":
        return os.sep.join(partes[:3])
    return None


def _montado(volumen: str | None, ruta: str) -> bool:
    """La ruta contesta a la sonda y su volumen está montado (o es local); un recurso que no contesta no lo está."""
    return _accesible(ruta) and (volumen is None or os.path.ismount(volumen))


def _espacio(ruta: str) -> dict:
    """Espacio libre y permiso de escritura del primer ancestro existente de la ruta (sin `access()`)."""
    volumen = _volumen_de(ruta)
    vacio = {"libre_gib": None, "total_gib": None, "libre_bytes": None, "escribible": False, "lento": False}
    if not _montado(volumen, ruta):
        return {**vacio, "lento": volumen is not None and not _accesible(ruta)}
    ancestro = ruta
    while not os.path.exists(ancestro):
        padre = os.path.dirname(ancestro)
        if padre == ancestro:
            break
        ancestro = padre
    try:
        uso = shutil.disk_usage(ancestro)
        libre = round(uso.free / 2**30, 1)
        total = round(uso.total / 2**30, 1)
        libre_bytes = int(uso.free)
    except OSError:
        libre = total = libre_bytes = None
    escritura = rutas.sonda_escritura(ancestro)
    return {"libre_gib": libre, "total_gib": total, "libre_bytes": libre_bytes,
            "escribible": escritura == rutas.SI, "lento": escritura == rutas.LENTO}


def _aviso(clave: str, espacio: dict, identidad: dict) -> str | None:
    """`red` (raíz de datos en red), `lento` (no contestó a tiempo) o `interno` (disco del Mac con poco espacio).

    La identidad es la de `identidad_raiz`: sigue los enlaces con la sonda tri-estado, así que una carpeta local
    enlazada a un montaje de red cuenta como `red`, igual que en la guarda de instalación."""
    if espacio.get("lento"):
        return "lento"
    if identidad.get("tipo") == "red" and clave in RAICES_DE_DATOS:
        return "red"
    libre = espacio.get("libre_gib")
    if libre is not None and libre < AVISO_ESPACIO_GIB and identidad.get("tipo") == "local":
        return "interno"
    return None


def _raiz(clave: str, ruta: str) -> dict:
    volumen = _volumen_de(ruta)
    espacio = _espacio(ruta)
    aviso = _aviso(clave, espacio, almacenamiento_config.identidad_raiz(ruta))
    del espacio["lento"]   # ya va en `aviso`; el contrato por raíz no cambia de forma
    return {"clave": clave, "papel": PAPELES.get(clave, clave), "ruta": ruta,
            "existe": _accesible(ruta) and os.path.isdir(ruta), "montado": _montado(volumen, ruta),
            "volumen": volumen, "aviso": aviso, **espacio}


def _carpetas_ai() -> list[str]:
    """Carpetas «AI» candidatas a biblioteca, nunca una elección fija: las de los volúmenes declarados y las de los
    volúmenes montados con `AI` o el marcador `.brida-volumen`. Con la protección activa no se propone el disco del
    Mac. La lista conserva su forma (`[String]` en la app) y no toca un almacenamiento que no contesta."""
    carpetas = list(rutas._bibliotecas_declaradas())
    # En prueba aislada no se enumeran los volúmenes reales del Mac: la suite entera trabaja dentro de su sandbox.
    if rutas.PRUEBA:
        vols, _estado_vols = [], rutas.SI
    else:
        vols, _estado_vols = rutas.scandir_nombres_acotado("/Volumes")
    _estado_padre, info_padre = rutas.stat_acotado("/Volumes")
    for vol in sorted(vols):
        raiz_vol = os.path.join("/Volumes", vol)
        if not _accesible(raiz_vol):
            continue
        estado_vol, info_vol = rutas.stat_acotado(raiz_vol)
        if estado_vol != rutas.SI or info_vol is None or info_padre is None:
            continue
        es_montaje = info_vol.st_dev != info_padre.st_dev or info_vol.st_ino == info_padre.st_ino
        if not es_montaje:
            continue
        if (rutas.es_directorio_acotado(os.path.join(raiz_vol, "AI")) != rutas.SI
                and rutas.stat_acotado(os.path.join(raiz_vol, ".brida-volumen"))[0] != rutas.SI):
            continue
        carpetas.append(os.path.join(raiz_vol, "AI"))
    return [c for c in dict.fromkeys(carpetas) if rutas.rechazo_de_biblioteca(c) is None]


def _por_defecto(clave: str, nvme: str, nvme_configurado: bool = False) -> str:
    """Valor por defecto de una raíz para una biblioteca (tabla de papeles de C0)."""
    if clave == "nvme":
        return nvme
    if clave == "hf_hub":
        return os.path.join(nvme, "huggingface", "hub")
    if clave == "runtimes":
        return rutas.runtimes_por_defecto(nvme, os.path.expanduser("~"))
    if clave == "generaciones":
        return os.path.join(nvme, "generaciones")
    return rutas.estado_por_defecto(nvme, nvme_configurado, rutas.home_ajeno())[0]


def _valores(cfg: dict) -> dict:
    """Raíces efectivas a partir de la configuración cruda, con las mismas derivaciones que
    `rutas.raices_efectivas`. No exige que existan: un volumen desmontado sigue visible como problema."""
    nvme = cfg.get("nvme") or rutas._detectar_nvme()
    crudos = {clave: cfg.get(clave) or _por_defecto(clave, nvme, "nvme" in cfg) for clave in rutas.CLAVES_RAICES}
    return {k: rutas._normalizar_raiz(k, v, comprobar_existencia=False) for k, v in crudos.items()}


def _raices(ruta_config: str) -> dict:
    """Configuración vigente. Si el archivo es inválido, se informa el error y se usan los valores por defecto."""
    try:
        valores = _valores(rutas._leer_raices_config(ruta_config))
        origen = "configuracion" if os.path.exists(ruta_config) else "predeterminado"
        return {"origen": origen, "error": None, "valores": valores}
    except rutas.RaicesInvalidas as e:
        return {"origen": "invalido", "error": str(e), "valores": _valores({})}


def _propuesta(actuales: dict, carpetas: list[str], biblioteca: str | None,
               origen_actual: str, declaradas: set | frozenset = frozenset()) -> dict:
    """Raíces sugeridas. Con `biblioteca` (elegida a mano) se derivan las de esa biblioteca.

    Si hay una biblioteca guardada, la propuesta la conserva aunque su volumen esté desconectado: la
    persona ve el aviso y elige otra a mano si quiere cambiarla. Sin configuración guardada se
    preselecciona un volumen solo cuando es el único candidato; con cero o varios se conserva el valor
    actual, nunca se cae al disco del Mac. Cada raíz es independiente: las que el usuario fijó
    (`declaradas`, las claves de `raices.json`) no se tocan y ninguna se fuerza dentro de otra; las
    demás toman el valor por defecto para la biblioteca propuesta. `runtimes` sin elegir solo cambia
    si seguía la biblioteca anterior y no deja motores instalados atrás; `estado` conserva siempre su
    valor actual.
    """
    if biblioteca is not None:
        nvme, origen = biblioteca, "elegida"
    elif origen_actual == "configuracion":
        nvme, origen = actuales["nvme"], "actual"
    elif len(carpetas) == 1:
        nvme, origen = carpetas[0], "unico_volumen"
    else:
        nvme, origen = actuales["nvme"], "actual"
    propuesta = dict(actuales)
    if nvme != actuales["nvme"] or biblioteca is not None:
        propuesta["nvme"] = nvme
        for clave in ("hf_hub", "generaciones"):
            if clave not in declaradas:
                propuesta[clave] = _por_defecto(clave, nvme)
        if "runtimes" not in declaradas and actuales["runtimes"] == _por_defecto("runtimes", actuales["nvme"]):
            nueva = _por_defecto("runtimes", nvme)
            propuesta["runtimes"] = almacenamiento_config.runtimes_a_conservar(actuales["runtimes"], nueva) or nueva
    propuesta = {k: rutas._normalizar_raiz(k, v, comprobar_existencia=False) for k, v in propuesta.items()}
    return {"origen": origen, "valores": propuesta}


def _motores() -> list[dict]:
    lista = []
    for ident, meta in motores.registro().items():
        if not isinstance(meta, dict):
            continue
        lista.append({"ident": ident, "nombre": meta.get("nombre", ident),
                      "instalado": motores.instalado(ident)})
    return lista


def _modelos(hf_hub: str) -> dict:
    # Sin carpeta no hay nada que enumerar: así una ruta no montada (p. ej. un volumen ausente) no se lista.
    if not _accesible(hf_hub) or not os.path.isdir(hf_hub):
        return {"repositorios": 0, "carpeta": hf_hub}
    try:
        repos = sum(1 for n in os.listdir(hf_hub) if n.startswith("models--"))
    except OSError:
        repos = 0
    return {"repositorios": repos, "carpeta": hf_hub}


def detectar(entrada: dict | None = None, ruta_config: str | None = None) -> dict:
    """Detecta el Mac y el estado de las raíces. `comprobaciones` limita lo que se revisa («Revisar»);
    `biblioteca` deriva la propuesta para esa biblioteca elegida a mano."""
    if not almacenamiento_config.es_apple_silicon():
        return _error("arquitectura_no_compatible",
                      "Brida necesita un Mac con Apple Silicon (M1 o posterior). No se instaló nada.")
    entrada = entrada or {}
    elegidas = entrada.get("comprobaciones", list(COMPROBACIONES))
    if not isinstance(elegidas, list) or not set(elegidas) <= set(COMPROBACIONES):
        return _error("entrada", f"comprobaciones admitidas: {', '.join(COMPROBACIONES)}")
    biblioteca = entrada.get("biblioteca")
    if biblioteca is not None:
        try:
            biblioteca = rutas._normalizar_raiz("nvme", biblioteca, comprobar_existencia=False)
        except (rutas.RaicesInvalidas, TypeError) as e:
            return _error("entrada", str(e))
    ruta_config = ruta_config or rutas.RAICES_CONFIG
    actuales = _raices(ruta_config)
    try:
        declaradas = set(rutas._leer_raices_config(ruta_config))
    except rutas.RaicesInvalidas:
        declaradas = set()
    carpetas = _carpetas_ai()
    prop = _propuesta(actuales["valores"], carpetas, biblioteca, actuales["origen"], declaradas)
    salida = {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
              "comprobaciones": elegidas}
    biblioteca_medida = prop["valores"]["nvme"]
    if "mac" in elegidas:
        salida["mac"] = _mac()
    if "raices" in elegidas:
        salida["raices"] = {
            "origen": actuales["origen"], "error": actuales["error"],
            "actuales": [_raiz(c, p) for c, p in actuales["valores"].items()],
            "propuesta": [_raiz(c, p) for c, p in prop["valores"].items()],
            "preseleccion": prop["origen"],
            "volumenes": carpetas,
            "aviso_espacio_gib": AVISO_ESPACIO_GIB,
        }
    if "disco" in elegidas:
        salida["disco"] = {k: v for k, v in _espacio(biblioteca_medida).items()
                           if k in ("libre_gib", "total_gib", "escribible")}
    if "motores" in elegidas:
        salida["motores"] = _motores()
    if "modelos" in elegidas:
        salida["modelos"] = _modelos(actuales["valores"]["hf_hub"])
    return salida


def _problema_raiz(clave: str, ruta: str) -> tuple[str, str] | None:
    """Motivo de rechazo de UNA raíz, independiente de las demás. Nunca lanza.

    Orden: forma de la ruta → red (con la identidad, que sigue los enlaces) → volumen que no responde o no está
    montado → disco del Mac protegido → existencia y escritura. Si la tabla de montajes no se puede leer, no se puede
    saber dónde está ninguna raíz: todas se rechazan con `red_sin_comprobar` y ese motivo (falla cerrada; antes salía
    un «volumen no conectado» que no era el real).
    """
    papel = PAPELES.get(clave, clave)
    limpia = os.path.expanduser(ruta.strip())
    if not os.path.isabs(limpia) or ".." in limpia.split(os.sep):
        return "ruta_invalida", f"La carpeta de «{papel}» debe ser una ruta completa, sin «..». No se ha guardado nada."
    if clave == "nvme" and rutas.rechazo_de_biblioteca(limpia) == rutas.RUTA_INVALIDA:
        return rutas.RUTA_INVALIDA, (f"«{papel}» no puede ser la raíz de un disco: elige una carpeta dentro de él. "
                                     "No se ha guardado nada.")
    # `montajes()` devuelve una tabla vacía cuando no puede leerla: sin tabla no hay identidad fiable.
    identidad = almacenamiento_config.identidad_raiz(limpia) if almacenamiento_config.montajes() else None
    if identidad is None:
        return "red_sin_comprobar", (f"No se puede leer la tabla de montajes de este Mac y no se puede comprobar en "
                                     f"qué volumen está «{papel}» ni descartar que esté en la red. Vuelve a "
                                     "intentarlo. No se ha guardado nada.")
    if clave == "runtimes" and identidad.get("tipo") == "red":
        return "runtimes_en_red", MENSAJE_RUNTIMES_EN_RED
    if identidad.get("confianza") == almacenamiento_config.COLGADO:
        return "volumen_no_montado", (f"El almacenamiento de «{papel}» no responde. Revisa su conexión y vuelve a "
                                      "intentarlo. No se ha guardado nada.")
    volumen = _volumen_de(limpia)
    if identidad.get("confianza") == almacenamiento_config.DESCONECTADO or not _montado(volumen, limpia):
        return "volumen_no_montado", (f"El volumen {volumen or identidad.get('punto') or limpia} de «{papel}» no está "
                                      "conectado. Conéctalo y vuelve a intentarlo. No se ha guardado nada.")
    # El disco del Mac siempre vale para `runtimes` (son programas, no datos); el resto sigue la protección (C0).
    if clave != "runtimes" and rutas.en_disco_protegido(limpia):
        return rutas.DISCO_PROTEGIDO, ("El disco del Mac está protegido: elige otro volumen para esta carpeta o "
                                           "desactiva la protección en Ajustes › Almacenamiento. "
                                           "No se ha guardado nada.")
    ancestro = limpia
    while not os.path.lexists(ancestro):
        ancestro = os.path.dirname(ancestro)
    if not os.path.isdir(ancestro):
        return "ruta_invalida", (f"«{papel}» no se puede crear ni usar: «{ancestro}» es un archivo, no una carpeta. "
                                 "No se ha guardado nada.")
    escritura = rutas.sonda_escritura(ancestro)
    if escritura == rutas.LENTO:
        return rutas.VolumenLento.codigo, f"{rutas.VolumenLento(ancestro).strerror} No se ha guardado nada."
    if escritura != rutas.SI:
        return "sin_permiso", (f"No se puede escribir en «{papel}» ({ancestro}). Revisa sus permisos. "
                               "No se ha guardado nada.")
    return None


def _respaldo(ruta_config: str) -> str | None:
    """Copia fechada de la configuración anterior antes de sustituirla; nunca se pierde."""
    if not os.path.isfile(ruta_config):
        return None
    base = f"{ruta_config}.bak-{time.strftime('%Y%m%d-%H%M%S')}"
    destino, contador = base, 1
    while os.path.lexists(destino):
        destino, contador = f"{base}-{contador}", contador + 1
    shutil.copy2(ruta_config, destino)
    return os.path.basename(destino)


def _sigue_conectada(ruta: str) -> bool:
    """Tras escribir, ¿el almacenamiento de la raíz sigue ahí? Sondeo nuevo, sin la caché de la validación."""
    volumen = _volumen_de(ruta)
    return almacenamiento_config.responde_ahora(ruta) and (volumen is None or os.path.ismount(volumen))


def guardar(
    entrada: dict,
    ruta_config: str | None = None,
    *,
    ruta_almacenamiento: str | None = None,
    ruta_rutas_env: str | None = None,
    home_auxiliar: str | None = None,
) -> dict:
    """Guarda las raíces confirmadas. Cada raíz se valida sola y, si alguna no es usable, no se escribe nada.

    Los avisos (`red`, `interno`, `lento`) no impiden guardar. Si un volumen deja de responder entre la
    validación y la escritura, la respuesta lo dice con el aviso `desconectado` en vez de un `ok` sin más. Al
    guardar escribe atómicamente vía `almacenamiento_config.cambiar_almacenamiento` (`almacenamiento.json` si
    existe o se indica, `raices.json` y `rutas.env`), recarga `rutas` y asegura «Acceso almacenamiento.app» (en
    modo aislado solo si se indican sus rutas temporales explícitamente)."""
    if not almacenamiento_config.es_apple_silicon():
        return _error("arquitectura_no_compatible",
                      "Brida necesita un Mac con Apple Silicon (M1 o posterior). No se instaló nada.")
    if entrada.get("confirmado") is not True:
        return _error("confirmacion", "falta la confirmación del usuario; no se ha guardado nada")
    elegidas = entrada.get("raices")
    if not isinstance(elegidas, dict) or set(elegidas) != set(rutas.CLAVES_RAICES):
        return _error("entrada", f"raices debe tener exactamente: {', '.join(rutas.CLAVES_RAICES)}")
    if not all(isinstance(elegidas[clave], str) for clave in rutas.CLAVES_RAICES):
        return _error("entrada", "cada raíz debe ser una ruta en texto; no se ha guardado nada")
    for clave in rutas.CLAVES_RAICES:
        problema = _problema_raiz(clave, elegidas[clave])
        if problema is not None:
            return _error(*problema)
    limpias = {}
    for clave in rutas.CLAVES_RAICES:
        try:
            limpias[clave] = rutas._normalizar_raiz(clave, elegidas[clave])
        except rutas.RaicesInvalidas as e:
            return _error("ruta_invalida", f"{e}. No se ha guardado nada.")
    if (almacenamiento_config.contiene(limpias["generaciones"], limpias["estado"])
            or almacenamiento_config.contiene(limpias["estado"], limpias["generaciones"])):
        return _error("ruta_invalida", "La carpeta de estado no puede estar dentro de la de generaciones (ni al "
                                       "revés): se mezclarían los datos de Brida con las salidas. "
                                       "No se ha guardado nada.")
    avisos = []
    for clave, ruta in limpias.items():
        aviso = _aviso(clave, _espacio(ruta), almacenamiento_config.identidad_raiz(ruta))
        if aviso:
            avisos.append({"clave": clave, "aviso": aviso, "mensaje": MENSAJE_AVISO[aviso]})
    ruta_config = ruta_config or rutas.RAICES_CONFIG
    respaldo = None
    en_aislado = rutas.aislado()
    actualizar_almacenamiento = (
        True if ruta_almacenamiento is not None else (None if not en_aislado else False)
    )
    try:
        # Sin su carpeta, el almacén en el disco del Mac cuenta como desconectado y nada se descarga ni se instala.
        os.makedirs(os.path.join(limpias["nvme"], "models"), exist_ok=True)
        os.makedirs(os.path.dirname(ruta_config), exist_ok=True)
        respaldo = _respaldo(ruta_config)
        # Vía única atómica con rollback: `almacenamiento.json` (si aplica), `raices.json` y `rutas.env`.
        almacenamiento_config.cambiar_almacenamiento(
            raices=limpias,
            config_path=ruta_almacenamiento,
            raices_path=ruta_config,
            rutas_env_path=ruta_rutas_env,
            home=home_auxiliar,
            actualizar_almacenamiento=actualizar_almacenamiento,
            actualizar_rutas_env=(ruta_rutas_env is not None or not en_aislado),
            sincronizar_modulo_rutas=(not en_aislado),
        )
    except (OSError, ValueError):
        if respaldo:
            ruta_respaldo = os.path.join(os.path.dirname(ruta_config), respaldo)
            if os.path.exists(ruta_respaldo):
                try:
                    os.unlink(ruta_respaldo)
                except OSError as exc_limp:
                    sys.stderr.write(f"primera_ejecucion: aviso al limpiar respaldo {ruta_respaldo}: {exc_limp}\n")
        # Configuración aislada inaccesible (p. ej. BRIDA_CONFIG_DIR fuera del aislamiento de prueba):
        # se falla cerrado con un mensaje accionable, sin caer en la configuración real.
        return _error("guardar", "no se pudo escribir la configuración de la primera ejecución. "
                                 "No se ha guardado nada.")
    except rutas.RaicesInvalidas as exc:
        avisos.append({"clave": "raices", "aviso": "recarga",
                       "mensaje": f"Las raíces se guardaron, pero se aplicarán al reiniciar Brida ({exc})."})
    for clave, ruta in limpias.items():
        if not _sigue_conectada(ruta):
            avisos.append({"clave": clave, "aviso": "desconectado", "mensaje": MENSAJE_AVISO["desconectado"]})
    if home_auxiliar is not None or not en_aislado:
        try:
            res_aux = acceso_almacenamiento.asegurar_auxiliar(home=home_auxiliar)
            if res_aux.get("aviso_permiso"):
                avisos.append({"clave": "acceso", "aviso": "permiso_volumenes", "mensaje": res_aux["aviso_permiso"]})
        except (acceso_almacenamiento.ErrorAuxiliar, OSError) as exc:
            avisos.append({"clave": "acceso", "aviso": "auxiliar",
                           "mensaje": f"No se pudo preparar «Acceso almacenamiento»: {exc}"})
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
            "guardado": ruta_config, "raices": limpias, "avisos": avisos, "respaldo": respaldo}
