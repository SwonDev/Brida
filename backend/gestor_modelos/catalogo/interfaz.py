"""Interfaz: lo que el Asistente puede mostrar en la app y los comandos que puede disparar.

Los identificadores son los que publica la app —`Seccion.todas`, las pestañas de cada sección y
`ComandosBrida`—; las pruebas de paridad en Swift y en el MCP fallan en ambos sentidos si divergen.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Mapping

from .areas import AREAS, NUCLEO
from .contrato import RIESGOS, VACIO, Aprobacion, Operacion, objeto, salida, textos, tras_lo_privado

# Id de la sección en la app; no es un nombre visible.
ID_SECCION_ALMACENAMIENTO = "almacenamiento"
SECCIONES = {
    "inicio": "Inicio", "inventario": "Inventario", "recomendados": "Recomendados",
    "estudio": "Estudio", "galeria": "Galería", "descargas": "Descargas", "hf": "Hugging Face",
    "civitai": "Civitai", "asistente": "Asistente", "motores": "Motores", "harnesses": "Programas",
    "perfiles": "Perfiles", "actividad": "Actividad", "uso": "Uso",
    ID_SECCION_ALMACENAMIENTO: "Almacenamiento de modelos",
    "cuentas": "Cuentas", "ajustes": "Ajustes", "semantica": "Búsqueda semántica",
    "favoritos": "Favoritos", "x": "X", "proyectos": "Proyectos", "trabajar": "Trabajar",
}
# Otros nombres con los que se conoce una sección. El servidor del Asistente los pasa al id antes de comprobar la llamada,
# sin mirar mayúsculas, tildes ni separadores; los títulos de arriba también valen.
ALIAS_SECCIONES = {
    "Explorador HF": "hf", "HF Explorer": "hf", "HF 浏览器": "hf", "Explorador de Hugging Face": "hf",
    "Hugging Face Explorer": "hf",
}
PESTANAS_UI = {
    "estudio": {"imagen", "video", "voz", "audio", "musica", "texto", "sfx", "tresD"},
    "galeria": {"imagen", "video", "audio_voz", "audio", "musica", "sfx", "3d", "papelera"},
    "civitai": {"catalogo", "similares"},
    "asistente": {"ficha", "razonamiento", "diagnostico", "vision", "documentos", "comparar"},
    "harnesses": {"instancias", "conectar"},
    "x": {"guardados", "enlaces", "descubrir", "navegador"},
    "motores": {
        "lista", "runtimes", "nodos", "curvas", "benchmarks", "pruebasPesadas",
        "servidores", "novedades",
        "benchmark_texto", "benchmark_imagen", "benchmark_video", "benchmark_audio_voz",
        "benchmark_musica", "benchmark_3d", "benchmark_embeddings", "benchmark_decision",
    },
}
SECCIONES_FILTRABLES = {"inventario", "recomendados", "hf", "civitai"}


@dataclass(frozen=True)
class ComandoUI:
    """Un comando del menú de la app y lo que arriesga; uno destructivo dice qué va a pasar."""

    texto: str
    riesgo: str
    efecto: Mapping[str, str] = field(default_factory=dict)


# Acciones visibles en ComandosBrida que se pueden disparar sin manejar el portapapeles, ficheros,
# ventanas del sistema ni operaciones de modelos.
COMANDOS: dict[str, ComandoUI] = {
    "ver.buscar": ComandoUI("Abre la búsqueda global de Brida", "navegacion"),
    "ver.alternar-navegacion": ComandoUI("Muestra u oculta la navegación", "navegacion"),
    "ver.rejilla": ComandoUI("Muestra los resultados en rejilla", "navegacion"),
    "ver.lista": ComandoUI("Muestra los resultados en lista densa", "navegacion"),
    **{f"ver.tema.{id_}": ComandoUI(f"Aplica el tema {titulo}", "accion") for id_, titulo in (
        ("brida", "Brida"), ("grafito", "Brida en grafito"), ("ambar", "Brida en ámbar"),
        ("coral", "Brida en coral"), ("violeta", "Brida en violeta"), ("bosque", "Brida en verde bosque"),
        ("vidrio", "Vidrio"), ("rotativa", "Rotativa"), ("hormigon", "Hormigón"), ("fosforo", "Fósforo"),
        ("carta", "Carta náutica"), ("cuaderno", "Cuaderno"), ("laca", "Laca"), ("invernadero", "Invernadero"),
        ("cielo", "Cielo"), ("sintonia", "Sintonía"), ("tinta", "Tinta"), ("cartucho", "Cartucho"),
        ("azulejo", "Azulejo"), ("papiroflexia", "Papiroflexia"),
    )},
    "x.traer-marcadores": ComandoUI("Trae a Brida los marcadores de X", "accion"),
    # [:9] = las primeras nueve secciones de `Seccion.todas`, las que llevan atajo ⌘1…⌘9.
    **{f"ver.seccion.{id_}": ComandoUI(f"Abre la sección {titulo}", "navegacion")
       for id_, titulo in list(SECCIONES.items())[:9]},
    **{f"pestana.{seccion}.{pestana}": ComandoUI(f"Abre la pestaña {pestana} de {SECCIONES[seccion]}", "navegacion")
       for seccion, pestanas in PESTANAS_UI.items() for pestana in sorted(pestanas)},
}
COMANDOS_UI = {id_: comando.texto for id_, comando in COMANDOS.items()}


def operacion_comando(comandos: Mapping[str, ComandoUI]) -> Operacion:
    """`ui_comando` con el riesgo de sus comandos: solo el destructivo espera una aprobación."""
    if sin_riesgo := sorted(id_ for id_, comando in comandos.items() if comando.riesgo not in RIESGOS):
        raise ValueError(f"ui_comando: {', '.join(sin_riesgo)} no declara su riesgo")
    destructivos = {id_: comando for id_, comando in comandos.items()
                    if comando.riesgo == "potencialmente_destructiva"}
    seguros = tuple(sorted(set(comandos) - set(destructivos)))
    aprobacion = None
    if destructivos:
        aprobacion = Aprobacion(
            motivo="destruye",
            objeto=textos("{comando}", "{comando}", "{comando}"),
            efecto=textos("Ejecuta en Brida: {comando}", "Runs in Brida: {comando}", "在 Brida 中执行：{comando}"),
            salvo={"comando": seguros} if seguros else {},
            etiquetas={"comando": {id_: comando.efecto for id_, comando in destructivos.items()}})
    # Lo que ya ofrecen `ui_navegar` y `x_marcadores_traer`: repetirlo aquí solo gastaría contexto.
    propios = [id_ for id_ in sorted(comandos) if not id_.startswith(("ver.seccion.", "pestana.", "x."))]
    return Operacion(
        id="ui_comando",
        titulos=textos("Ejecutar un comando de interfaz", "Run an interface command", "执行界面命令"),
        descripcion="Pone la vista de lista o de rejilla, cambia el tema de color o abre el buscador.",
        entrada=objeto({"comando": {"type": "string", "enum": sorted(comandos)}}, ("comando",)),
        entrada_publicada=objeto({"comando": {"type": "string", "enum": propios}}, ("comando",)) if propios else None,
        salida=salida(objeto({"comando": {"type": "string"}}, ("comando",))),
        riesgo="potencialmente_destructiva" if destructivos else "accion",
        progreso="inmediato", reversibilidad="condicional" if destructivos else "si", propietario="app.ui",
        area="preferencias", aprobacion=aprobacion, auditoria={"tipo": "comando", "comando": "{comando}"})


_TEXTO_40 = {"type": "string", "maxLength": 40}

_AREAS_ELEGIBLES = {id_: area.descripcion for id_, area in AREAS.items() if id_ != NUCLEO}

OPERACIONES = (
    Operacion(
        id="abrir_area",
        titulos=textos("Buscar la herramienta adecuada", "Find the right tool", "查找合适的工具"),
        descripcion="Abre un área y cierra la anterior. Áreas:\n"
                    + "\n".join(f"- {id_}: {descripcion}" for id_, descripcion in _AREAS_ELEGIBLES.items()),
        entrada=objeto({"area": {"type": "string", "enum": list(_AREAS_ELEGIBLES)}}, ("area",)),
        salida=salida(objeto({"area": {"type": "string"},
                              "herramientas": {"type": "array", "items": {"type": "string"}},
                              "aviso": {"type": "string"}}, ("area", "herramientas", "aviso"))),
        riesgo="lectura", progreso="inmediato", reversibilidad="si", propietario="app.asistente", area=NUCLEO),
    Operacion(
        id="ui_estado",
        titulos=textos("Consultar qué muestra Brida", "Check what Brida displays", "查询 Brida 显示的内容"),
        descripcion="Qué sección y pestaña ve la persona.",
        entrada=VACIO,
        salida=salida(objeto({campo: {"type": "string"} for campo in (
            "estado", "seccion", "pestana")}, ("estado",))),
        riesgo="lectura", progreso="inmediato", reversibilidad="si", propietario="app.ui", area=NUCLEO),
    Operacion(
        id="ui_navegar",
        titulos=textos("Abrir una sección", "Open a section", "打开某个部分"),
        descripcion="Abre una sección o pestaña, solo si piden ir o verla. Filtrarla: ui_filtrar, en buscar.",
        entrada=objeto({"seccion": {"type": "string", "enum": list(SECCIONES)}, "pestana": _TEXTO_40}, ("seccion",)),
        entrada_publicada=objeto({
            "seccion": {**_TEXTO_40, "description": "Una de: " + ", ".join(SECCIONES)},
            "pestana": _TEXTO_40,
        }, ("seccion",)),
        salida=salida(objeto({"seccion": {"type": "string"}, "pestana": {"type": "string"}}, ("seccion",))),
        riesgo="navegacion", progreso="inmediato", reversibilidad="si", propietario="app.ui", area=NUCLEO,
        auditoria={"tipo": "navegar", "seccion": "{seccion}"}),
    Operacion(
        id="ui_filtrar",
        titulos=textos("Aplicar un filtro", "Apply a filter", "应用筛选"),
        descripcion="Filtra en pantalla una sección.",
        entrada=objeto({"seccion": {"type": "string", "enum": sorted(SECCIONES_FILTRABLES)},
                        "consulta": {"type": "string", "maxLength": 160}}, ("seccion", "consulta")),
        salida=salida(objeto({"seccion": {"type": "string"}, "consulta": {"type": "string"}},
                             ("seccion", "consulta"))),
        riesgo="navegacion", progreso="inmediato", reversibilidad="si", propietario="app.ui", area="buscar",
        # En Hugging Face y Civitai, filtrar es buscar allí ese texto.
        aprobacion=tras_lo_privado("consulta", salvo={"seccion": ("inventario", "recomendados")}),
        auditoria={"tipo": "filtrar", "seccion": "{seccion}"}),
    Operacion(
        id="ui_abrir_modelo",
        titulos=textos("Abrir la ficha de un modelo", "Open a model's card", "打开模型信息卡"),
        descripcion="Abre la ficha de un modelo, solo si la piden.",
        entrada=objeto({"modelo": {"type": "string", "maxLength": 128, "refiere": "modelo"}}, ("modelo",)),
        salida=salida(objeto({"modelo": {"type": "string"}}, ("modelo",))),
        riesgo="navegacion", progreso="inmediato", reversibilidad="si", propietario="app.ui", area=NUCLEO,
        auditoria={"tipo": "ficha_modelo", "seccion": "inventario"}),
    Operacion(
        id="x_marcadores_traer",
        titulos=textos("Traer tus marcadores de X", "Import your X bookmarks", "导入你的 X 书签"),
        descripcion="Trae y guarda en Brida todos los marcadores (bookmarks) que la persona tiene en X. "
                    "Tarda; después los da x_guardados_ver.",
        entrada=VACIO,
        salida=salida(objeto({"estado": {"type": "string"}}, ("estado",))),
        riesgo="accion", progreso="segundo_plano", reversibilidad="condicional", propietario="app.ui", area="internet",
        auditoria={"tipo": "comando", "comando": "x.traer-marcadores"}),
    operacion_comando(COMANDOS),
)
