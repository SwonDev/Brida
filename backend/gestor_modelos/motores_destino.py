"""Almacenamiento y destino de los motores: identidad del volumen, guardas de instalación, carpeta y versión activa."""

from __future__ import annotations

import glob
import os
import re

from . import rutas

from .motores_registro import NOMBRE_SEGURO, SinMotor, es_dedicado, registro, resolver, ruta_registro, ubicaciones


_FICHA_MIGRADA: list[bool] = []


def migrar_ficha_volumen() -> dict:
    """Migra una vez por proceso la ficha caducada `volumen-nvme.json` (C0). Único punto de llamada.

    La ficha dejó de ser fuente de verdad: la identidad sale de `almacenamiento.json`. Se conserva si coincide con
    un volumen declarado y, si no, se aparta a `.bak-<fecha>`; nunca se borra. Las llamadas siguientes del mismo
    proceso no vuelven a leer el disco, así que la operación es idempotente también aquí.
    """
    from . import almacenamiento_config

    if _FICHA_MIGRADA:
        return {"estado": "ya_comprobada"}
    resultado = almacenamiento_config.migrar_volumen_nvme(rutas.estado(almacenamiento_config.ARCHIVO_VOLUMEN_NVME))
    _FICHA_MIGRADA.append(True)
    return resultado


def identidad_nvme() -> dict:
    """Identidad de la raíz `nvme` efectiva, resuelta contra `almacenamiento.json` (`identidad_raiz`).

    Única puerta a la identidad del almacenamiento de datos: aquí, y solo aquí, se migra una vez por proceso la
    ficha caducada `volumen-nvme.json` (`migrar_ficha_volumen`). La pregunta de confianza no escribe nada más: un
    volumen de red que no responde sale `colgado` dentro de su plazo y no se toca.
    """
    from . import almacenamiento_config

    migrar_ficha_volumen()
    return almacenamiento_config.identidad_raiz(rutas.NVME)


def volumen_confiable() -> bool:
    """¿La raíz `nvme` efectiva está en un volumen con identidad confiable? (`verificada` o `local`).

    `verificada` exige que el identificador del volumen montado coincida con el declarado en `almacenamiento.json`
    y, en red, que su marca TOFU sea la que conoce este Mac. `local` es el disco del Mac. Cualquier otra confianza
    falla cerrado: `conflicto`, `desconectado` y `colgado` no instalan ni ejecutan nada. Es la pregunta de sigue
    siendo la raíz de siempre; que la carpeta se pueda usar además lo responde `nvme_montado`.
    """
    from . import almacenamiento_config

    if rutas.aislado():
        return True  # pruebas: el estado es temporal; las que prueban esto inyectan la sonda
    return identidad_nvme().get("confianza") in almacenamiento_config.CONFIANZAS_CONFIABLES


def _accesible(ruta: str) -> bool:
    """La ruta existe y ningún tramo (enlaces incluidos) pasa por un recurso de red que no responde."""
    from .almacenamiento_config import realpath_seguro

    return realpath_seguro(ruta) is not None


def _no_responde(ruta: str) -> bool:
    """Comprobar `ruta` obligaría a entrar en un almacenamiento que no responde (fallo cerrado: no se usa)."""
    from .almacenamiento_config import inaccesible

    return inaccesible(ruta)


def _no_responde_enlace(ruta: str) -> bool:
    """Como `_no_responde`, sin seguir el último tramo (para `islink`/`readlink` de un enlace «actual»)."""
    from .almacenamiento_config import inaccesible

    return inaccesible(ruta, seguir_final=False)


def sin_respuesta(ident: str) -> bool:
    """¿Está el motor en un almacenamiento que no responde? Distingue «no se puede comprobar» de «no instalado»:
    quien informa o planifica no debe dar por desinstalado (ni proponer reinstalar) un motor que solo no responde.

    Se pregunta por el DESTINO REAL de su carpeta, no por la clase del motor: un runtime que vive en el disco del
    Mac no pasa a «su almacenamiento no responde» porque el volumen de datos esté colgado. El volumen solo cuenta
    cuando la carpeta cuelga de él; la comparación es de texto y la sonda va delante de todo.
    """
    ident = resolver(ident)
    m = registro().get(ident) or {}
    if m.get("gestion") in ("actualizador", "servicio"):
        rutas_motor = [ruta_registro(m.get("binario"))] if m.get("binario") else []
        if m.get("principal"):
            rutas_motor.append(ruta_registro(m["principal"]))
    elif m.get("gestion") == "registro":
        try:
            destino = carpeta(ident)
        except (SinMotor, OSError):
            return False
        rutas_motor = [os.path.join(destino, "actual", m.get("binario") or "")]
        if en_volumen_de_datos(destino):
            rutas_motor.append(rutas.NVME)
    else:
        return False
    return any(_no_responde(r) for r in rutas_motor)


def nvme_montado() -> bool:
    """¿La raíz `nvme` efectiva está lista para escribir en ella? La misma identidad que `volumen_confiable`.

    Se exige además que la carpeta exista y sea un directorio (un archivo regular en la ruta no es un volumen
    listo), resuelto con `estado_ruta` para no entrar en un montaje que no responde. La decisión de confianza es
    solo la de `identidad_raiz`: `verificada` o `local`. En el estado aislado de las pruebas se razona igual que
    `volumen_confiable`: no se pide identidad a un estado temporal.
    """
    from . import almacenamiento_config

    estado, real = almacenamiento_config.estado_ruta(rutas.NVME)
    if estado != almacenamiento_config.EXISTE or real is None or not os.path.isdir(real):
        return False
    if rutas.aislado():
        return True  # mismo criterio que `volumen_confiable`: el estado es temporal
    return identidad_nvme().get("confianza") in almacenamiento_config.CONFIANZAS_CONFIABLES


def _raices_del_volumen(rmod=None) -> list[str]:
    """Raíces de texto que cuentan como «el volumen de datos»: no toca ningún volumen.

    Solo normaliza los valores configurados. Para saber si un destino ya resuelto cuelga de ellas no hace falta
    `realpath`, que entraría en un montaje de red colgado: la resolución la hace la sonda tri-estado de
    `almacenamiento_config`. `rmod` permite evaluar un módulo de rutas doblado (`motor instalar` recibe uno en
    las pruebas).
    """
    nvme = getattr(rmod or rutas, "NVME", None)
    if not isinstance(nvme, str) or not nvme.startswith("/"):
        return []
    candidatos = {os.path.normpath(nvme), os.path.normpath(os.path.dirname(nvme))}
    partes = os.path.normpath(nvme).split("/")
    if len(partes) >= 3 and partes[1] == "Volumes" and partes[2]:
        candidatos.add(os.path.normpath(f"/Volumes/{partes[2]}"))
    return sorted(candidatos)


def en_volumen_de_datos(raiz: str, *, rmod=None) -> bool:
    """¿Esta carpeta cuelga del volumen de datos? Comparación de TEXTO (con la forma de macOS: sin distinguir
    mayúsculas ni la forma Unicode), sin tocar el volumen: decide si hay que exigir que esté montado."""
    from . import almacenamiento_config

    if not isinstance(raiz, str) or not raiz.startswith("/"):
        return False
    return any(almacenamiento_config.contiene(volumen, raiz) for volumen in _raices_del_volumen(rmod))


def _volumen_listo(rmod=None) -> bool:
    """¿El volumen de datos está montado y listo? Con el módulo `rutas` real (o sin módulo) manda `nvme_montado()`;
    con un módulo doblado de `motor instalar` basta con que la raíz exista: esos dobles no pasan por
    `almacenamiento.json`."""
    if rmod is None or rmod is rutas:
        return nvme_montado()
    from . import almacenamiento_config

    nvme = getattr(rmod, "NVME", None)
    if not isinstance(nvme, str) or not nvme.startswith("/"):
        return False
    estado, real = almacenamiento_config.estado_ruta(nvme)
    return estado == almacenamiento_config.EXISTE and real is not None and os.path.isdir(real)


def destino_instalable(destino: str, *, rmod=None) -> bool:
    """¿Se puede instalar ya un runtime en esta carpeta? La decisión, en un solo sitio.

    La identidad de la carpeta la resuelve `identidad_raiz` con la sonda tri-estado: red se rechaza **siempre**
    (aunque llegue por un enlace local), y solo valen `verificada` o `local`. Si el destino cuelga del volumen de
    datos se exige además que esté montado; si vive en el Mac, no hace falta el volumen. La ruta se resuelve UNA vez
    y esa misma resolución decide las dos cosas (sin ventana entre dos `realpath`); la sonda va antes de resolver,
    así que un montaje colgado devuelve `False` sin tocarlo.

    Es la guarda única del producto: la usan `destino_runtime_disponible` (por motor), el Autopiloto, Rapid-MLX, los
    adaptadores de oMLX y Ollama, el humo de instalación, `motor instalar` (`instalar_motor._destino_canonico`) y
    `sin_respuesta`.
    """
    from . import almacenamiento_config

    if not isinstance(destino, str) or not destino.startswith("/"):
        return False
    estado, real = almacenamiento_config.real_de_la_ruta(destino)
    if estado == almacenamiento_config.INACCESIBLE:
        return False
    resuelto = real if isinstance(real, str) and real else os.path.normpath(destino)
    identidad = almacenamiento_config.identidad_raiz(resuelto)
    if (
        identidad.get("tipo") == "red"
        or identidad.get("confianza") not in almacenamiento_config.CONFIANZAS_CONFIABLES
    ):
        return False
    if almacenamiento_config.en_volumen_de_red(resuelto):
        return False  # fail-closed extra: un FS de red que la identidad no haya sabido clasificar tampoco vale
    return _volumen_listo(rmod) if en_volumen_de_datos(resuelto, rmod=rmod) else True


# Nombre anterior. Se conserva como envoltorio fino porque hay llamadores y pruebas que lo usan.
def destino_runtime_disponible(ident: str) -> bool:
    """¿Está disponible el destino real de los runtimes de este motor? Delega en `destino_instalable`."""
    try:
        destino = carpeta(ident)
    except (SinMotor, OSError):
        return False  # sin poder saber dónde va, falla cerrado
    return destino_instalable(destino)


def _exigir_destino(ident: str, mensaje: str) -> None:
    """Falla cerrado si el destino real del runtime no está disponible o cae en red (regla del producto)."""
    from . import almacenamiento_config

    try:
        destino = carpeta(ident)
    except (SinMotor, OSError) as error:
        raise SinMotor(f"no se puede resolver el destino del runtime: {error}") from error
    identidad = almacenamiento_config.identidad_raiz(destino)
    if identidad.get("tipo") == "red":
        raise SinMotor(
            f"los runtimes nunca se instalan en red: {destino} está en "
            f"{identidad.get('punto') or 'un volumen de red'} ({identidad.get('confianza')}); "
            f"elige un disco de este Mac o uno conectado directamente"
        )
    if not destino_runtime_disponible(ident):
        raise SinMotor(f"{almacenamiento_config.aviso_sin_almacen(destino)}: {mensaje}")


def en_nvme(ident: str) -> bool:
    """¿Vive el motor en el volumen de datos? Los `runtime_dedicado` siempre; los motores migrados por el Autopiloto
    (ComfyUI, MFLUX y mlx-audio), según el estado de ubicación. Lo usan la carpeta, `motor instalar` (instalaciones y
    actualizaciones) y el diagnóstico, para que un motor migrado nunca se reinstale en ~ con el volumen desmontado."""
    return es_dedicado(ident) or (ubicaciones().get(ident) or {}).get("ubicacion") == "nvme"


def en_raiz_nvme(ruta: str) -> bool:
    """¿Está `ruta` dentro de los runtimes de la raíz de datos? Se resuelve su CARPETA, no la propia ruta:
    `.venv/bin/python` es un enlace al intérprete base (Homebrew), y resolverlo sacaría a cualquier entorno de la raíz
    de runtimes.

    La resolución va por `real_de_la_ruta` (sonda tri-estado): con la raíz en un montaje de red colgado devuelve
    `False` sin entrar en él.
    """
    from .almacenamiento_config import INACCESIBLE, real_de_la_ruta

    estado, raiz = real_de_la_ruta(rutas.RUNTIMES_DEDICADOS)
    if estado == INACCESIBLE or not isinstance(raiz, str) or not raiz:
        return False
    estado_ruta, real = real_de_la_ruta(os.path.dirname(ruta))
    if estado_ruta == INACCESIBLE or not isinstance(real, str) or not real:
        return False
    try:
        return os.path.commonpath([real, raiz]) == raiz
    except ValueError:
        return False


def carpeta(ident: str) -> str:
    """Carpeta base del motor. `carpeta` en el registro permite convivir con un árbol legado en la misma raíz
    (oMLX: `omlx-registro` frente al `omlx` que deja su actualizador antiguo) sin que dos dueños compartan rutas."""
    m = registro().get(resolver(ident)) or {}
    nombre = m.get("carpeta")
    if nombre is not None and (not isinstance(nombre, str) or not NOMBRE_SEGURO.fullmatch(nombre) or ".." in nombre):
        raise SinMotor(f"{ident}: la carpeta del registro no es un nombre seguro")
    return os.path.join(rutas.RUNTIMES_DEDICADOS if en_nvme(ident) else rutas.RUNTIMES, nombre or ident)


def actual_legado(m: dict) -> str | None:
    """El enlace «actual» del árbol legado, derivado de `binario_legado` («…/actual/<binario>»).

    oMLX deja su árbol antiguo en `~/AI/runtimes/omlx` con `actual → 0.8.6rc1`, mientras el
    registro apunta a `omlx-registro`; sin este respaldo, un motor que funciona se reportaría
    ausente. Solo hay respaldo cuando el binario legado vive bajo un «actual»."""
    legado = m.get("binario_legado")
    if not isinstance(legado, str) or "/actual/" not in legado:
        return None
    return ruta_registro(legado.split("/actual/")[0] + "/actual")


def version_instalada(ident: str) -> str | None:
    """Versión activa (el destino del enlace «actual»). Un motor con mantenedor propio puede declarar su `raiz` y
    `version_raiz`; los demás viven bajo la carpeta del gestor.

    Si el árbol del registro no tiene «actual», se lee el del árbol legado que derive de `binario_legado` (p.
    ej. oMLX), para que un motor que ya funciona no se reporte ausente."""
    m = registro().get(resolver(ident)) or {}
    en_raiz = m.get("gestion") == "actualizador" and m.get("version_raiz") and m.get("raiz")
    base = ruta_registro(m["raiz"]) if en_raiz else carpeta(ident)
    actual = os.path.join(base, "actual")
    if _no_responde_enlace(actual):
        return None   # su almacenamiento no responde: versión desconocida, sin tocarlo
    if os.path.islink(actual):
        return os.readlink(actual)
    legado = actual_legado(m)
    if legado and not _no_responde_enlace(legado) and os.path.islink(legado):
        return os.readlink(legado)
    return _version_del_paquete(m)


def _version_del_paquete(m: dict) -> str | None:
    """La de un motor de Python que se instaló por fuera del registro y sigue en uso (`binario_legado`): no tiene carpetas por
    versión, la dice su paquete."""
    paquete, binario = (m.get("origen") or {}).get("paquete"), m.get("binario_legado")
    if not paquete or not binario or _no_responde(ruta_registro(binario)) or not os.path.isfile(ruta_registro(binario)):
        return None
    entorno = os.path.dirname(os.path.dirname(ruta_registro(binario)))
    nombre = re.escape(re.sub(r"[-_.]+", "_", paquete).lower())
    for sitio in sorted(glob.glob(os.path.join(glob.escape(entorno), "lib", "python3*", "site-packages"))):
        for n in sorted(os.listdir(sitio)):
            if dicho := re.fullmatch(nombre + r"-([0-9][0-9A-Za-z.+!]*)\.dist-info", n.lower()):
                return dicho[1]
    return None


def version_en_disco(ident: str) -> str | None:
    """La versión más reciente que hay en la carpeta de un motor sin ninguna activa: está ahí, pero nada la usa. Lo que solo
    guarda cachés no es una versión."""
    base = carpeta(ident)
    if _no_responde(base):
        return None
    try:
        with os.scandir(base) as entradas:
            versiones = [(e.stat(follow_symlinks=False).st_mtime_ns, e.name) for e in entradas
                         if e.is_dir(follow_symlinks=False) and NOMBRE_SEGURO.fullmatch(e.name) and ".." not in e.name
                         and re.search(r"[0-9]", e.name) and not e.name.endswith(".incoming")]
    except OSError:
        return None
    return max(versiones, default=(0, None))[1]
