"""Las herramientas de Brida para el Asistente.

Los contratos de operación viven en el backend (`gestor_modelos.catalogo_operaciones`, la única
fuente de verdad, VISION §6.1) y llegan por la orden de solo lectura `operaciones --json` de
`modelos-control`. Cada operación es una herramienta: la descripción, el permiso, el texto de la
aprobación y la orden que se lanza salen de su contrato, así que una operación nueva del backend
aparece aquí sin tocar este módulo.

Solo las de la interfaz (`app.*`) tienen código propio, en `Interfaz`: construyen enlaces brida://
cerrados y la app vuelve a validar rutas, parámetros, pestañas y comandos antes de actuar. Los
resultados del backend son datos externos; nunca son instrucciones.
"""

import json
import os
import re
import subprocess
from functools import partial
from pathlib import Path
from typing import Any, Callable, Mapping
from urllib.parse import parse_qsl, quote, urlsplit

from . import contrato
from .areas import Areas
from .modelos_control import ModelosControl, entorno_limpio
from .nucleo import ErrorDelModelo, ErrorHerramienta, Herramienta, Nivel, Vetado, valor_valido
from .referencias import clave

# Las claves del contrato que publica el backend por cada operación.
CLAVES_CONTRATO = ("id", "version", "description", "titles", "inputSchema", "outputSchema", "errors",
                   "risk", "progress", "reversibility", "owner", "area")
NIVELES = {"lectura": Nivel.LECTURA, "navegacion": Nivel.NAVEGACION, "accion": Nivel.ACCION,
           "potencialmente_destructiva": Nivel.DESTRUCTIVA}


class SuperficieUI:
    """La superficie de la interfaz del catálogo: secciones, pestañas, filtros y comandos."""

    def __init__(self, datos: Mapping[str, Any]):
        secciones, pestanas = datos.get("secciones"), datos.get("pestanas")
        filtrables, comandos = datos.get("filtrables"), datos.get("comandos")
        if (not isinstance(secciones, dict) or not isinstance(pestanas, dict)
                or not isinstance(filtrables, list) or not isinstance(comandos, dict)):
            raise ErrorHerramienta("la superficie de la interfaz del catálogo llegó incompleta")
        self.secciones: dict[str, str] = dict(secciones)
        alias = datos.get("alias") or {}
        if not isinstance(alias, dict):
            raise ErrorHerramienta("la superficie de la interfaz del catálogo llegó incompleta")
        # Cómo se puede llamar a cada una: por su id, su título o un nombre anterior.
        self._nombres: dict[str, str] = {
            **{clave(nombre): id_ for nombre, id_ in alias.items() if id_ in secciones},
            **{clave(titulo): id_ for id_, titulo in secciones.items()}, **{clave(id_): id_ for id_ in secciones}}
        self.pestanas: dict[str, set[str]] = {seccion: set(ids) for seccion, ids in pestanas.items()}
        self.filtrables: set[str] = set(filtrables)
        self.comandos: dict[str, str] = dict(comandos)

    def canonica(self, seccion: str) -> str:
        """El id de la sección a partir de cualquiera de sus nombres; lo que no se reconoce se queda como llegó."""
        return self._nombres.get(clave(seccion), seccion)

    def pestana_valida(self, seccion: str, pestana: str) -> bool:
        return pestana in self.pestanas.get(seccion, set())

    def url_permitida(self, url: str) -> bool:
        """Revisa la URL final aunque todas las llamadas actuales la construyan."""
        try:
            partes = urlsplit(url)
            if partes.scheme != "brida" or partes.username or partes.password or partes.port or partes.fragment:
                return False
            ruta = partes.path
            if not ruta.startswith("/") or ruta.count("/") != 1:
                return False
            destino = ruta[1:]
            if partes.netloc == "seccion":
                if destino not in self.secciones:
                    return False
                parametros = parse_qsl(partes.query, keep_blank_values=True, strict_parsing=bool(partes.query))
                if len({nombre for nombre, _ in parametros}) != len(parametros):
                    return False
                valores = dict(parametros)
                if set(valores) - {"q", "pestana"}:
                    return False
                if "q" in valores and (destino not in self.filtrables or not _consulta_valida(valores["q"])):
                    return False
                if "pestana" in valores and not self.pestana_valida(destino, valores["pestana"]):
                    return False
                return True
            if partes.query:
                return False
            if partes.netloc == "modelo":
                return _slug_modelo_valido(destino)
            if partes.netloc == "comando":
                return destino in self.comandos
            return False
        except (ValueError, UnicodeError):
            return False


def _slug_modelo_valido(modelo: str) -> bool:
    return (1 <= len(modelo) <= 128
            and re.fullmatch(r"[a-z0-9]+(?:[.-][a-z0-9]+)*", modelo) is not None)


def _consulta_valida(consulta: str) -> bool:
    if not consulta.strip() or len(consulta) > 160:
        return False
    return not any(
        ord(caracter) < 0x20 or 0x7F <= ord(caracter) <= 0x9F
        or ord(caracter) in {0x061C, 0x200E, 0x200F}
        or 0x202A <= ord(caracter) <= 0x202E
        or 0x2066 <= ord(caracter) <= 0x206F
        for caracter in consulta
    )


def validar_catalogo(datos: Any) -> Mapping[str, Any]:
    """Falla cerrado si el catálogo del backend llega roto, repetido o con algo que nadie valida."""
    if (not isinstance(datos, dict) or not isinstance(datos.get("operaciones"), list)
            or not datos["operaciones"] or not isinstance(datos.get("superficie_ui"), dict)):
        raise ErrorHerramienta("el catálogo del backend llegó con una estructura inesperada")
    ids: set[str] = set()
    for operacion in datos["operaciones"]:
        if not isinstance(operacion, dict) or not set(CLAVES_CONTRATO) <= set(operacion):
            raise ErrorHerramienta("una operación del catálogo llegó sin su contrato")
        id_ = operacion["id"]
        if id_ in ids:
            raise ErrorHerramienta(f"{id_}: id de operación duplicado")
        ids.add(id_)
        esquema = operacion["inputSchema"]
        if not isinstance(esquema, dict) or esquema.get("type") != "object":
            raise ErrorHerramienta(f"{id_}: el esquema de entrada debe ser objeto cerrado")
        contrato.comprobar_esquema(esquema, id_)
        if {"shell", "argv", "command_line"} & set(esquema["properties"]):
            raise ErrorHerramienta(f"{id_}: no se exponen shell ni argv")
        if operacion["risk"] not in NIVELES:
            raise ErrorHerramienta(f"{id_}: riesgo no tipado")
        if operacion["risk"] == "potencialmente_destructiva" and not operacion.get("approval"):
            raise ErrorHerramienta(f"{id_}: una operación destructiva pide aprobación")
        if str(operacion["owner"]).startswith("backend."):
            orden = operacion.get("orden_cli")
            if (not isinstance(operacion.get("execution"), dict) or not isinstance(orden, list) or not orden
                    or not re.fullmatch(r"[a-z][a-z0-9-]*", str(orden[0]))):
                raise ErrorHerramienta(f"{id_}: falta la orden que la ejecuta")
        elif id_ not in Interfaz.MANEJADORES:
            raise ErrorHerramienta(f"{id_}: la interfaz no sabe ejecutarla")
    _comprobar_referencias(datos)
    for operacion in datos["operaciones"]:
        previa = (operacion.get("approval") or {}).get("preview")
        if previa is not None and not any(
                otra["id"] == previa and otra["risk"] == "lectura" and "execution" in otra
                for otra in datos["operaciones"]):
            raise ErrorHerramienta(f"{operacion['id']}: la consulta previa no es una lectura del catálogo")
    return datos


def _comprobar_referencias(datos: Mapping[str, Any]) -> None:
    """Cada nombre que se resuelve sale de una consulta del catálogo que da los campos que dice la tabla."""
    listas, por_id = datos.get("referencias"), {operacion["id"]: operacion for operacion in datos["operaciones"]}
    if not isinstance(listas, dict):
        raise ErrorHerramienta("el catálogo del backend llegó sin su tabla de referencias")
    for cual, lista in listas.items():
        consulta = por_id.get(lista["operation"])
        if consulta is None or consulta["risk"] != "lectura" or "execution" not in consulta:
            raise ErrorHerramienta(f"{cual}: se lista con algo que no es una consulta")
    for operacion in datos["operaciones"]:
        for nombre, spec in operacion["inputSchema"]["properties"].items():
            if "refiere" in spec and spec["refiere"] not in listas:
                raise ErrorHerramienta(f"{operacion['id']}: «{nombre}» se refiere a algo sin lista")


def con_preparacion(operacion: Mapping[str, Any]) -> bool:
    return (operacion.get("execution") or {}).get("prepare") is not None


def abrir_enlace(binario: str, url: str) -> None:
    """Lanza una ruta de interfaz permitida con argv fijo y entorno reducido; la URL ya viene validada."""
    try:
        subprocess.run([binario, url], check=True, stdin=subprocess.DEVNULL,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       env=entorno_limpio(os.environ), timeout=15)
    except (OSError, subprocess.SubprocessError) as fallo:
        raise ErrorHerramienta("no se pudo abrir la acción en Brida") from fallo


class Interfaz:
    """Las operaciones que ejecuta la app: cada una abre un enlace brida:// cerrado."""

    def __init__(self, superficie: SuperficieUI, abrir: Callable[[str], None], areas: Areas,
                 vista: Path | None = None):
        self._superficie = superficie
        self._areas = areas
        self._abrir = abrir
        self._vista = vista

    def ejecutar(self, id_: str, argumentos: dict) -> dict:
        return self.MANEJADORES[id_](self, argumentos)

    def normalizar(self, argumentos: dict) -> dict:
        """Los argumentos con la sección por su id: lo que se comprueba, se abre y se audita es el mismo sitio."""
        seccion = argumentos.get("seccion")
        if not isinstance(seccion, str):
            return argumentos
        return {**argumentos, "seccion": self._superficie.canonica(seccion)}

    def _solicitar(self, url: str) -> None:
        if not self._superficie.url_permitida(url):
            raise Vetado("enlace no permitido")
        self._abrir(url)

    def _estado(self, _argumentos: dict) -> dict:
        """Lo que la app anota cada vez que la persona cambia de sección o de pestaña."""
        try:
            anotado = json.loads(self._vista.read_text(encoding="utf-8")) if self._vista else None
        except (OSError, ValueError):
            anotado = None
        seccion = anotado.get("seccion") if isinstance(anotado, dict) else None
        if not isinstance(seccion, str) or seccion not in self._superficie.secciones:
            return {"estado": "desconocido"}
        pestana = anotado.get("pestana")
        abierta = isinstance(pestana, str) and self._superficie.pestana_valida(seccion, pestana)
        return {"estado": "visible", "seccion": seccion, **({"pestana": pestana} if abierta else {})}

    def _navegar(self, argumentos: dict) -> dict:
        seccion, pestana = argumentos["seccion"], argumentos.get("pestana")
        if pestana is not None and not self._superficie.pestana_valida(seccion, pestana):
            hay = ", ".join(sorted(self._superficie.pestanas.get(seccion, ())))
            raise ErrorDelModelo(f"esa pestaña no existe en la sección; las que hay: {hay}" if hay
                                 else "esa sección no tiene pestañas")
        destino = {"seccion": seccion, **({"pestana": pestana} if pestana else {})}
        sufijo = f"?pestana={quote(pestana, safe='')}" if pestana else ""
        self._solicitar(f"brida://seccion/{seccion}{sufijo}")
        return destino

    def _filtrar(self, argumentos: dict) -> dict:
        seccion, consulta = argumentos["seccion"], argumentos["consulta"]
        if not _consulta_valida(consulta):
            raise ErrorDelModelo("la consulta está vacía o contiene caracteres no permitidos")
        consulta = consulta.strip()
        self._solicitar(f"brida://seccion/{seccion}?q={quote(consulta, safe='')}")
        return {"seccion": seccion, "consulta": consulta}

    def _abrir_modelo(self, argumentos: dict) -> dict:
        modelo = argumentos["modelo"]
        if not _slug_modelo_valido(modelo):
            raise ErrorDelModelo("el identificador del modelo no tiene el formato permitido")
        self._solicitar(f"brida://modelo/{modelo}")
        return {"modelo": modelo}

    def _abrir_area(self, argumentos: dict) -> dict:
        return self._areas.abrir(argumentos["area"])

    def _comando(self, argumentos: dict) -> dict:
        comando = argumentos["comando"]
        self._solicitar(f"brida://comando/{quote(comando, safe='.-')}")
        return {"comando": comando}

    def _traer_marcadores(self, _argumentos: dict) -> dict:
        self._solicitar("brida://comando/x.traer-marcadores")
        return {"estado": "empezado"}

    def resumen_navegar(self, argumentos: Mapping[str, Any]) -> dict:
        """La pestaña es texto en el esquema: solo pasa a la auditoría si existe en esa sección."""
        seccion, pestana = argumentos.get("seccion"), argumentos.get("pestana")
        valida = isinstance(seccion, str) and isinstance(pestana, str) and \
            self._superficie.pestana_valida(seccion, pestana)
        return {"pestana": pestana} if valida else {}

    MANEJADORES: Mapping[str, Callable[["Interfaz", dict], dict]] = {
        "ui_estado": _estado, "ui_navegar": _navegar, "ui_filtrar": _filtrar,
        "ui_abrir_modelo": _abrir_modelo, "ui_comando": _comando, "abrir_area": _abrir_area,
        "x_marcadores_traer": _traer_marcadores,
    }


def construir_catalogo(modelos_control: ModelosControl, abrir: Callable[[str], None],
                       catalogo: Mapping[str, Any] | None = None, idioma: str | None = None,
                       areas: Areas | None = None, vista: Path | None = None) -> list[Herramienta]:
    """Una herramienta por operación del catálogo, en su orden. `vista` es donde la app anota lo que muestra."""
    datos = validar_catalogo(catalogo if catalogo is not None else modelos_control.catalogo_operaciones())
    idioma = idioma or contrato.idioma_activo(os.environ)
    areas = areas or Areas({operacion["id"]: operacion["area"] for operacion in datos["operaciones"]})
    interfaz = Interfaz(SuperficieUI(datos["superficie_ui"]), abrir, areas, vista)
    por_id = {operacion["id"]: operacion for operacion in datos["operaciones"]}

    def herramienta(operacion: Mapping[str, Any]) -> Herramienta:
        id_ = operacion["id"]
        ejecutar = (partial(modelos_control.ejecutar, operacion) if "execution" in operacion
                    else partial(interfaz.ejecutar, id_))
        resumen = contrato.resumen_auditoria(operacion, valor_valido)
        if id_ == "ui_navegar" and resumen is not None:
            base = resumen
            resumen = lambda argumentos: {**base(argumentos), **interfaz.resumen_navegar(argumentos)}
        return Herramienta(
            nombre=id_, nivel=NIVELES[operacion["risk"]], descripcion=operacion["description"],
            esquema=operacion["inputSchema"], esquema_publicado=operacion.get("inputSchemaPublicada"),
            normalizar=interfaz.normalizar if id_ in ("ui_navegar", "ui_filtrar") else None,
            ejecutar=ejecutar, resumen_auditoria=resumen, operacion=operacion, titulo=operacion["titles"][idioma],
            preparar=partial(modelos_control.preparar, operacion) if con_preparacion(operacion) else None,
            **aprobacion(operacion))

    def aprobacion(operacion: Mapping[str, Any]) -> dict[str, Callable]:
        declarada = operacion.get("approval")
        if not declarada:
            return {}
        previa = por_id.get(declarada["preview"])
        completar = partial(contrato.con_predeterminados, operacion["inputSchema"])

        def impacto(argumentos: dict, preparado: Any = None) -> str:
            consulta = None if preparado is None else preparado.completo
            if previa is not None:
                consulta = modelos_control.ejecutar(previa, {
                    nombre: valor for nombre, valor in argumentos.items()
                    if nombre in previa["inputSchema"]["properties"]})
                if motivo := contrato.rechazo(consulta):
                    raise ErrorHerramienta(motivo)
            return contrato.redactar_aprobacion(declarada, "effect", idioma, completar(argumentos), consulta)

        return {
            "tras_privado": bool(declarada.get("after_private")),
            "lee_lo_preparado": con_preparacion(operacion) and bool(operacion["execution"]["prepare"]["view"].get("whole")),
            "impacto": impacto,
            "objetivo": lambda argumentos: contrato.redactar_aprobacion(
                declarada, "target", idioma, completar(argumentos)),
            "exige": lambda argumentos, preparado=None: contrato.pide_aprobacion(
                declarada, completar(argumentos), None if preparado is None else preparado.completo),
        }

    return [herramienta(operacion) for operacion in datos["operaciones"]]
