"""LM Studio (Bionic) como motor externo secundario soportado.

Solo lectura: este módulo detecta la instalación, el puerto de su servidor
compatible con OpenAI y la carpeta donde guarda sus modelos, y consulta
`/v1/models` cuando ya está en marcha. **No instala, no ejecuta `lms`, no abre la
aplicación y no mueve pesos**: la app abre LM Studio únicamente con un botón
explícito del usuario, desde Swift.

LM Studio es un motor soportado por Brida. No es prioritario en Mac, donde suelen rendir mejor
Splash, MTPLX u oMLX, pero el recomendador lo compara como a los demás y puede elegirlo si un día
los supera. La ruta de sus modelos se resuelve aquí una sola vez (con su carpeta personalizada) y
el escaneo GGUF y el inventario externo la usan igual; si el formato interno de su configuración
cambia, se informa sin romper nada.
"""

from __future__ import annotations

import json
import os
import plistlib
import urllib.error
import urllib.request

from . import idioma, motores_situacion

RAIZ_POR_DEFECTO = "~/.lmstudio"
# Raíz de las instalaciones antiguas de LM Studio (antes de ~/.lmstudio); se sigue
# escaneando como autodetección.
RAIZ_LEGADA = os.path.join("~", "Library", "Application Support", "LM Studio", "models")
PUERTO_POR_DEFECTO = 1234
TIEMPO_CONSULTA = 0.6
ID = "lmstudio"
NOMBRE = "LM Studio (externo)"

APPS_CONOCIDAS = (
    "/Applications/LM Studio.app",
    "/Applications/Bionic.app",
    "~/Applications/LM Studio.app",
    "~/Applications/Bionic.app",
)

ORIGEN = "https://lmstudio.ai"
AVISO_FORMATO_CAMBIO = (
    "LM Studio cambió el formato de su configuración de la carpeta de modelos y Brida no "
    "pudo leerlo. Usa la carpeta predeterminada {predeterminada}; no se rompe nada: abre "
    "LM Studio y vuelve a elegir la carpeta si quieres otra."
)
AVISO_ENLACE_COLGANTE = (
    "La carpeta de modelos de LM Studio ({ruta}) es un enlace colgante: su destino no "
    "existe. Brida no inventa modelos ahí; vuelve a elegir la carpeta en LM Studio."
)
GUIA_ALMACENAMIENTO = (
    "LM Studio guarda sus modelos en {ruta}, en el disco interno del Mac. Apunta "
    "esa carpeta al almacenamiento troncal con la guía de Almacenamiento de Brida; "
    "Brida no mueve los pesos."
)


class ErrorLMStudio(RuntimeError):
    """Fallo al hablar con el servidor de LM Studio, con un código cerrado."""

    def __init__(self, codigo: str, mensaje: str) -> None:
        super().__init__(mensaje)
        self.codigo = codigo
        self.mensaje = mensaje


def _raiz(raiz: str | None = None) -> str:
    """Carpeta de estado de LM Studio; `LMSTUDIO_HOME` permite probar sin tocar la real."""
    valor = raiz or os.environ.get("LMSTUDIO_HOME") or RAIZ_POR_DEFECTO
    return os.path.abspath(os.path.expanduser(valor))


def _leer_json(ruta: str):
    try:
        with open(ruta, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None


def _app_desde_ruta(ruta) -> str | None:
    """Del ejecutable de `app-install-location.json` al bundle `.app` que lo contiene."""
    if not isinstance(ruta, str) or not os.path.isabs(ruta):
        return None
    actual = os.path.dirname(ruta)
    while actual and actual != os.sep:
        if actual.endswith(".app") and os.path.isdir(actual):
            return _real(actual)
        actual = os.path.dirname(actual)
    return None


def app_instalada(raiz: str | None = None) -> str | None:
    """Ruta del bundle de la aplicación (LM Studio o su rebautizo Bionic), o None."""
    raiz = _raiz(raiz)
    ubicacion = _leer_json(os.path.join(raiz, ".internal", "app-install-location.json"))
    if isinstance(ubicacion, dict):
        app = _app_desde_ruta(ubicacion.get("path"))
        if app:
            return app
    for candidata in APPS_CONOCIDAS:
        ruta = _real(os.path.expanduser(candidata))
        if os.path.isdir(ruta):
            return ruta
    return None


def version(aplicacion: str | None, raiz: str | None = None) -> str | None:
    """Versión corta del bundle, leída de su Info.plist. Sin app, None."""
    app = aplicacion or app_instalada(raiz)
    if not app:
        return None
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as fh:
            datos = plistlib.load(fh)
    except (OSError, ValueError, plistlib.InvalidFileException):
        return None
    valor = datos.get("CFBundleShortVersionString") if isinstance(datos, dict) else None
    return (
        str(valor)
        if isinstance(valor, (str, int, float)) and str(valor).strip()
        else None
    )


def instalado(raiz: str | None = None) -> bool:
    """Hay LM Studio en este Mac: su carpeta de estado o el bundle de la app."""
    raiz = _raiz(raiz)
    return os.path.isdir(raiz) or app_instalada(raiz) is not None


def puerto_servidor(raiz: str | None = None) -> int:
    """Puerto de su servidor compatible con OpenAI. Se consulta siempre en loopback."""
    config = _leer_json(
        os.path.join(_raiz(raiz), ".internal", "http-server-config.json")
    )
    if isinstance(config, dict):
        try:
            valor = int(config.get("port"))
        except (TypeError, ValueError):
            valor = 0
        if 1024 <= valor <= 65535:
            return valor
    return PUERTO_POR_DEFECTO


def _real(ruta: str) -> str:
    """`realpath` que no entra en un almacenamiento que no responde (allí se usa la ruta tal cual): la carpeta de
    modelos suele ser un enlace al troncal, y resolverla con él caído dejaría colgada la pantalla de Motores."""
    from .almacenamiento_config import inaccesible
    return os.path.abspath(ruta) if inaccesible(ruta) else os.path.realpath(ruta)


def _config_carpeta(raiz: str) -> tuple[str | None, bool]:
    """(ruta configurada, formato roto) del JSON interno de LM Studio, con sus dos nombres.

    La ruta configurada se expande contra la casa del proceso: un `~` nunca queda literal.
    Un archivo ausente es lo normal: se usa la carpeta predeterminada. Un archivo presente
    pero ilegible, con un objeto inesperado o sin ruta útil es un cambio de formato interno
    de LM Studio: se devuelve `True` y la llamadora decide el aviso.
    """
    roto = False
    for nombre in ("models-dir.json", "models_dir.json"):
        ruta_json = os.path.join(raiz, ".internal", nombre)
        if not os.path.exists(ruta_json):
            continue
        config = _leer_json(ruta_json)
        if not isinstance(config, dict):
            roto = True
            continue
        for clave in ("path", "ruta", "models_dir"):
            valor = config.get(clave)
            if isinstance(valor, str) and valor.strip():
                return os.path.expanduser(valor.strip()), False
        roto = True
    return None, roto


def resuelve_modelos(raiz: str | None = None) -> dict:
    """Carpeta real de sus modelos, con procedencia y avisos; una sola ruta para el escaneo
    GGUF y el inventario externo.

    Sigue la configuración interna de LM Studio (`.internal/models-dir.json` o
    `models_dir.json`) si existe y se puede leer; si no, la carpeta predeterminada
    `<raiz>/models`, siguiendo su enlace. Si el formato interno cambió o la carpeta
    resuelta es un enlace colgante, lo informa en `aviso` sin romper la detección.
    """
    raiz = _raiz(raiz)
    predeterminada = os.path.join(raiz, "models")
    configurada, formato_roto = _config_carpeta(raiz)
    valor = configurada if configurada else predeterminada
    colgante = os.path.islink(valor) and not os.path.exists(valor)
    if formato_roto:
        aviso = AVISO_FORMATO_CAMBIO.format(predeterminada=_real(predeterminada))
    elif colgante:
        aviso = AVISO_ENLACE_COLGANTE.format(ruta=_real(valor))
    else:
        aviso = None
    return {
        "ruta": _real(valor),
        "fuente": "configurada" if configurada else "predeterminada",
        "aviso": aviso,
        "enlace_colgante": colgante,
    }


def raiz_legada() -> str:
    """Raíz de las instalaciones antiguas de LM Studio, expandida contra la casa del
    proceso. Se sigue escaneando como autodetección de instalaciones antiguas, junto a
    la configurada y la actual; quien escanea la ignora si no existe."""
    return os.path.expanduser(RAIZ_LEGADA)


def _troncal(troncal: str | None = None) -> str | None:
    """Raíz del almacenamiento troncal que pasa el llamador (la configuración del gestor).

    Este módulo no tiene rutas propias: sin `troncal` devuelve `None`, la carpeta
    se trata como fuera del troncal (se avisa) y nunca como si estuviera dentro.
    """
    if troncal:
        return _real(os.path.expanduser(troncal))
    return None


def en_troncal(ruta: str, troncal: str | None = None) -> bool:
    """La carpeta de modelos vive en el almacenamiento troncal configurado."""
    base = _troncal(troncal)
    if not base:
        return False
    destino = _real(ruta)
    return destino == base or destino.startswith(base + os.sep)


def _modelos_de(datos) -> list[str]:
    """Ids de `/v1/models`, sin inventar: texto no vacío, sin duplicados, orden estable."""
    if not isinstance(datos, dict):
        raise ErrorLMStudio(
            "conexion", "El servidor de LM Studio devolvió una respuesta inesperada."
        )
    lista = datos.get("data")
    if lista is None:
        lista = datos.get("models")
    if not isinstance(lista, list):
        raise ErrorLMStudio(
            "conexion", "El servidor de LM Studio no devolvió una lista de modelos."
        )
    vistos: list[str] = []
    for elemento in lista:
        if not isinstance(elemento, dict):
            continue
        ident = elemento.get("id") or elemento.get("name")
        if not isinstance(ident, str):
            continue
        limpio = ident.strip()
        if limpio and limpio not in vistos:
            vistos.append(limpio)
    return sorted(vistos)


def modelos(
    *, pedir=None, puerto: int | None = None, tiempo: float = TIEMPO_CONSULTA
) -> list[str]:
    """Modelos que anuncia `/v1/models`. Solo loopback; sin servidor, `apagado`."""
    url = f"http://127.0.0.1:{int(puerto or PUERTO_POR_DEFECTO)}/v1/models"
    try:
        if pedir is not None:
            datos = pedir(url)
        else:
            peticion = urllib.request.Request(
                url, headers={"Accept": "application/json"}
            )
            with urllib.request.urlopen(peticion, timeout=tiempo) as respuesta:
                estado_http = getattr(respuesta, "status", None)
                if estado_http is None:
                    raise ErrorLMStudio(
                        "conexion",
                        "El servidor de LM Studio no informó del estado HTTP.",
                    )
                if int(estado_http) != 200:
                    raise ErrorLMStudio(
                        "conexion",
                        "El servidor de LM Studio no respondió correctamente.",
                    )
                datos = json.loads(respuesta.read(1_000_000))
    except ErrorLMStudio:
        raise
    except urllib.error.HTTPError as error:
        raise ErrorLMStudio(
            "conexion",
            f"El servidor de LM Studio respondió con un error HTTP {error.code}.",
        ) from error
    except urllib.error.URLError as error:
        razon = getattr(error, "reason", None)
        if _es_conexion_rechazada(razon):
            raise ErrorLMStudio(
                "apagado", "LM Studio está apagado o su servidor no está escuchando."
            ) from error
        raise ErrorLMStudio(
            "conexion", "No se pudo conectar con el servidor de LM Studio."
        ) from error
    except (ConnectionRefusedError, ConnectionResetError) as error:
        raise ErrorLMStudio(
            "apagado", "LM Studio está apagado o su servidor no está escuchando."
        ) from error
    except (TimeoutError, OSError) as error:
        if _es_conexion_rechazada(error):
            raise ErrorLMStudio(
                "apagado", "LM Studio está apagado o su servidor no está escuchando."
            ) from error
        raise ErrorLMStudio(
            "conexion", "No se pudo conectar con el servidor de LM Studio."
        ) from error
    except ValueError as error:
        raise ErrorLMStudio(
            "conexion",
            "El servidor de LM Studio devolvió una respuesta que no es JSON.",
        ) from error
    return _modelos_de(datos)


def _es_conexion_rechazada(error) -> bool:
    if isinstance(error, ConnectionRefusedError):
        return True
    texto = str(error or "").lower()
    return (
        "connection refused" in texto or "errno 61" in texto or "econnrefused" in texto
    )


def estado(
    *,
    raiz: str | None = None,
    pedir=None,
    puerto: int | None = None,
    troncal: str | None = None,
    tiempo: float = TIEMPO_CONSULTA,
    detectar_instalado: bool | None = None,
) -> dict:
    """Estado completo en español: no instalado, apagado, en marcha, sin modelos o error."""
    raiz = _raiz(raiz)
    aplicacion = app_instalada(raiz)
    hay = instalado(raiz) if detectar_instalado is None else bool(detectar_instalado)
    resueltas = resuelve_modelos(raiz)
    ruta_modelos = resueltas["ruta"]
    base = {
        "instalado": hay,
        "raiz": raiz,
        "app": aplicacion,
        "version": version(aplicacion),
        "puerto": int(puerto or puerto_servidor(raiz)),
        "modelos_dir": ruta_modelos,
        "modelos_dir_fuente": resueltas["fuente"],
        "aviso_configuracion": resueltas["aviso"],
        "en_troncal": en_troncal(ruta_modelos, troncal),
        "modelos": [],
        "estado": "no instalado",
        "mensaje": "LM Studio no está instalado en este Mac.",
    }
    if not hay:
        return base
    try:
        nombres = modelos(pedir=pedir, puerto=base["puerto"], tiempo=tiempo)
    except ErrorLMStudio as error:
        base["estado"] = "apagado" if error.codigo == "apagado" else "error de conexión"
        base["mensaje"] = (
            "LM Studio está apagado. Brida no lo arranca por su cuenta: ábrelo tú si "
            "quieres usarlo."
            if error.codigo == "apagado"
            else f"Error de conexión con LM Studio: {error.mensaje}"
        )
        return base
    base["modelos"] = nombres
    if nombres:
        cuantos = (
            "1 modelo disponible"
            if len(nombres) == 1
            else f"{len(nombres)} modelos disponibles"
        )
        base["estado"] = "en marcha"
        base["mensaje"] = f"En marcha con {cuantos}."
    else:
        base["estado"] = "sin modelos"
        base["mensaje"] = (
            "LM Studio está en marcha, pero no tiene ningún modelo disponible. "
            "Descarga uno en su aplicación."
        )
    return base


def aviso_almacenamiento(detalle: dict) -> str | None:
    """Solo cuando la carpeta de modelos está fuera del almacenamiento troncal."""
    if not detalle.get("instalado") or detalle.get("en_troncal"):
        return None
    return GUIA_ALMACENAMIENTO.format(
        ruta=detalle.get("modelos_dir") or "su carpeta de modelos"
    )


def aviso_abrir(detalle: dict) -> str:
    return (
        f"Abre LM Studio (Bionic) y su servidor en 127.0.0.1:{detalle.get('puerto') or PUERTO_POR_DEFECTO}. "
        "Brida no lo abre ni lo arranca por su cuenta."
    )


def _estado_servicio(detalle: dict) -> str:
    mensaje = str(detalle.get("mensaje") or "").strip()
    estado_actual = str(detalle.get("estado") or "").strip()
    return f"{estado_actual} · {mensaje}" if mensaje else estado_actual


def fila(detalle: dict | None = None, *, ahora: str | None = None) -> dict | None:
    """Fila de `motores` del motor externo, con la forma que ya consume la app.

    Solo devuelve fila si LM Studio está instalado; `None` deja la lista vacía,
    que es el estado «no hay LM Studio» sin inventar un motor.
    """
    datos = detalle if detalle is not None else estado()
    if not datos.get("instalado"):
        return None
    modelos = [
        {
            "id": ident,
            "nombre": ident,
            "modalidad": "texto",
            "modalidades": ["texto"],
            "vision": False,
            "fuente": "lmstudio",
        }
        for ident in datos.get("modelos") or []
    ]
    situacion, porque = motores_situacion.de_externo(datos.get("estado") or "apagado")
    return {
        "id": ID,
        "version_instalada": datos.get("version"),
        "version_disponible": None,
        "origen_oficial": ORIGEN,
        "sha256": None,
        "estado": datos.get("estado") or "apagado",
        "situacion": situacion,
        "situacion_detalle": porque,
        "estado_servicio": _estado_servicio(datos),
        "salud": None,
        "modelos_compatibles": [m["id"] for m in modelos],
        "modalidades": ["texto"],
        "tipo": "motor",
        "alias": [],
        "modelos": modelos,
        "modelos_conocidos": [],
        "canal": "estable",
        "canal_motivo": None,
        "motivo_fijacion": None,
        "modelos_en_version_anterior": [],
        "verificacion": None,
        "comprobado": ahora,
        "actualizacion_pendiente": None,
        "instalable": False,
        "motivo_no_instalable": idioma.texto("aviso_instalacion_lmstudio"),
        "gestion": "servicio-externo",
        "externo": True,
        "modelos_dir": datos.get("modelos_dir"),
        "modelos_en_troncal": bool(datos.get("en_troncal")),
        "app_ruta": datos.get("app"),
        "aviso_almacenamiento": aviso_almacenamiento(datos),
        "aviso_configuracion": datos.get("aviso_configuracion"),
        "aviso_abrir": aviso_abrir(datos),
        "abrir_app": bool(datos.get("app")),
        "mensaje": datos.get("mensaje"),
    }


def entradas_catalogo(
    *, detalle: dict | None = None, catalogo: dict | None = None
) -> dict:
    """Modelos de LM Studio para `mcode-catalogo`, como proxy externo en loopback.

    No pisa un id que ya exista en el catálogo gestionado: si el modelo está
    también en llama.cpp, MLX u otro motor gestionado, se prefiere ese; LM Studio es un
    externo comparable que el recomendador puede elegir si lo supera.
    """
    datos = detalle if detalle is not None else estado()
    if not datos.get("instalado") or datos.get("estado") != "en marcha":
        return {}
    puerto = int(datos.get("puerto") or PUERTO_POR_DEFECTO)
    if not (1024 <= puerto <= 65535):
        return {}
    salida: dict[str, dict] = {}
    for ident in datos.get("modelos") or []:
        if (
            not isinstance(ident, str)
            or not ident.strip()
            or (catalogo and ident in catalogo)
        ):
            continue
        salida[ident] = {
            "motor": ID,
            "proxy_externo": True,
            "puerto_proxy": puerto,
            "contexto": 32768,
            "vision": False,
            "origen": "lmstudio",
            "notas": (
                "Servido por LM Studio (externo) en este Mac. Brida no lo arranca, no lo "
                "instala y no mueve sus pesos; el recomendador lo mide como a los demás "
                "motores y elige por medición."
            ),
        }
    return salida
