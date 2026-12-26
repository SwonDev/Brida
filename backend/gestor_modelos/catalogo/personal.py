"""Lo que la persona guarda en Brida: favoritos, alias, proyectos, estilos, glosario, prompts y recuerdos.

Vive en la app y se usa con `brida-app personal`, que ensaya cada cambio antes de hacerlo. Añadir algo no pregunta,
porque se deshace quitándolo; cambiar o borrar lo que ya había, y apuntar un recuerdo, lo aprueba la persona viendo
qué hay y qué quedará. Todo cuenta como privado, también lo que solo se preparó.

«Memoria» es aquí la del Mac: lo que el Asistente sabe de la persona se llama siempre «recuerdo», para que nadie
confunda vaciar una con olvidar lo otro.
"""
from __future__ import annotations

from .contrato import Aprobacion, Preparacion, Vista, accion, consulta, textos

AREA = "personal"
_PROGRAMA = "brida-app"
COSAS = ("favoritos", "alias", "proyectos", "estilos", "glosario", "prompts", "recuerdos")
_CORTO, _LARGO = {"type": "string", "maxLength": 200}, {"type": "string", "maxLength": 3000}
_SI_NO = {"type": "boolean"}
# Se guarda y se vuelve a leer: no puede caber una frase, tampoco en chino, que no lleva espacios. Vacío, lo quita.
_ID_DE_MODELO = {"type": "string", "maxLength": 120, "refiere": "modelo", "pattern": r"^(?:[A-Za-z0-9][A-Za-z0-9._:@/+-]*)?$"}


def _uno_de(*valores: str, **mas) -> dict:
    return {"type": "string", "enum": list(valores), **mas}


def _cambiar(id: str, que: str, titulos: dict, descripcion: str, acciones: tuple[str, ...], propiedades: dict, *,
             libres: tuple[str, ...] = (), campos: dict[str, str] | None = None, motivo: str = "destruye"):
    """Un cambio en una de esas cosas. Lo de `libres` no pregunta; `campos` dice cómo llama la orden a cada argumento
    que aquí se llama de otra forma, o de las dos."""
    propiedades = {**({"accion": _uno_de(*acciones)} if len(acciones) > 1 else {}), **propiedades}
    pedido = {"que": que, **({} if len(acciones) > 1 else {"accion": acciones[0]}),
              **{campo: f"{{{nombre}}}" for nombre in propiedades
                 for campo in (campos or {}).get(nombre, nombre).split()}}
    return accion(
        AREA, id, titulos, descripcion, "personal", dueno="app", programa=_PROGRAMA, plazo_s=60,
        reversibilidad="condicional", propiedades=propiedades,
        requeridas=("accion",) if len(acciones) > 1 else tuple(propiedades),
        argumentos=("aplicar", "--json-stdin"), entrada={**pedido, "huella": "{preparado.huella}"},
        vista=Vista({"nombre": "nombre", "ahora": "ahora"}, recorte=600),
        preparar=Preparacion(
            ("preparar", "--json-stdin"), entrada=pedido, huella="huella",
            vista=Vista({"nombre": "nombre", "antes": "antes", "ahora": "ahora"}, recorte=600, enteros=("ahora",))),
        aprobacion=Aprobacion(
            motivo=motivo, objeto=titulos, salvo={"accion": libres} if libres else {},
            efecto=textos("{previa.nombre}\n\nAhora:\n{previa.antes}\n\nQuedará:\n{previa.ahora}",
                          "{previa.nombre}\n\nNow:\n{previa.antes}\n\nAfterwards:\n{previa.ahora}",
                          "{previa.nombre}\n\n现在：\n{previa.antes}\n\n更改后：\n{previa.ahora}")),
        auditoria={"tipo": id})


OPERACIONES = (
    consulta(
        AREA, "personal_ver", textos("Consultar lo que tienes guardado", "Check what you have saved", "查询你保存的内容"),
        "Lo que la persona tiene guardado, con su id. «recuerdos» es lo que sabes de ella.",
        "personal ver --json-stdin", dueno="app", programa=_PROGRAMA,
        propiedades={"que": _uno_de(*COSAS)}, requeridas=("que",),
        entrada={"que": {"arg": "que", "cases": {cosa: "memoria" if cosa == "recuerdos" else cosa for cosa in COSAS}}},
        vista=Vista({"grupos": "grupos"}, "elementos", {
            "id": "id", "nombre": "nombre", "texto": "texto", "detalle": "detalle", "modelo": "modelo",
            "coleccion": "coleccion", "modalidad": "modalidad", "negativo": "negativo", "aspecto": "aspecto",
            "semilla": "semilla", "categoria": "categoria", "ambito": "ambito", "contiene": "contiene",
            "recetas": "recetas", "resultados": "resultados", "documentos": "documentos", "color": "color",
            "programa": "motor", "origen": "origen", "fecha": "fecha", "activo": "activo"}, recorte=1000)),
    _cambiar(
        "personal_favorito", "favoritos", textos("Cambiar tus favoritos", "Change your favorites", "更改你的收藏"),
        "Añade, quita o mueve un modelo de favoritos, o cambia sus colecciones.",
        ("anadir", "quitar", "mover", "crear_coleccion", "renombrar_coleccion", "borrar_coleccion"),
        {"modelo": {**_CORTO, "description": "Su nombre, «autor/modelo» o «civitai:número».", "refiere": "repositorio"},
         "coleccion": _CORTO, "nombre": {**_CORTO, "description": "El nuevo; en Civitai, el suyo."}},
        libres=("anadir", "crear_coleccion"), campos={"modelo": "modelo cual"}),
    _cambiar(
        "personal_alias", "alias", textos("Cambiar el alias de un modelo", "Change a model's alias", "更改模型的别名"),
        "Pone o quita el alias con el que la persona ve un modelo.", ("poner", "quitar"),
        {"modelo": {**_CORTO, "refiere": "modelo"}, "nombre": _CORTO}),
    _cambiar(
        "personal_proyecto", "proyectos", textos("Cambiar un proyecto", "Change a project", "更改项目"),
        "Crea, cambia, archiva o borra un proyecto o una plantilla de proyecto. Los chats se quedan.",
        ("crear", "editar", "duplicar", "archivar", "reactivar", "borrar", "guardar_plantilla", "renombrar_plantilla",
         "borrar_plantilla"),
        {"cual": _CORTO, "nombre": _CORTO, "descripcion": _CORTO, "instrucciones": _LARGO, "modelo": _ID_DE_MODELO,
         "programa": _uno_de("directo", "omp"), "usa_perfil": _SI_NO,
         "color": _uno_de("grafito", "musgo", "arcilla", "tinta"), "plantilla": _CORTO},
        libres=("crear", "duplicar", "guardar_plantilla"),
        campos={"descripcion": "detalle", "instrucciones": "texto", "programa": "motor", "usa_perfil": "perfil"}),
    _cambiar(
        "personal_proyecto_contenido", "proyectos",
        textos("Cambiar lo que hay en un proyecto", "Change what's in a project", "更改项目中的内容"),
        "Pone o quita en un proyecto recetas, algo de la Galería o colecciones de documentos.",
        ("anadir_receta", "editar_receta", "quitar_receta", "anadir_resultado", "quitar_resultado", "anadir_documentos",
         "quitar_documentos"),
        {"proyecto": _CORTO, "receta": _CORTO, "indicacion": _LARGO,
         "modalidad": _uno_de("chat", "imagen", "video", "audio", "3d", "documentos"),
         "generacion": {**_CORTO, "description": "Su id."},
         "documentos": {**_CORTO, "description": "Id de colecciones_ver."}},
        libres=("anadir_receta", "anadir_resultado", "anadir_documentos"),
        campos={"proyecto": "cual", "receta": "nombre", "indicacion": "texto", "generacion": "resultado"}),
    _cambiar(
        "personal_estilo", "estilos", textos("Cambiar un estilo del Estudio", "Change a Studio style", "更改工作室风格"),
        "Crea, cambia, elige o borra un estilo del Estudio.",
        ("crear", "editar", "elegir", "borrar"),
        {"cual": _CORTO, "nombre": _CORTO, "texto": _LARGO, "negativo": _LARGO,
         "modalidad": _uno_de("imagen", "video", "voz", "musica", "sfx", "audio", "texto", "3d"),
         "aspecto": {**_CORTO, "description": "Como 16:9; vacío lo quita."},
         "semilla": {"type": "integer", "minimum": -1, "maximum": 2**53 - 1, "description": "-1 la quita."}},
        libres=("crear",)),
    _cambiar(
        "personal_glosario", "glosario", textos("Cambiar tu glosario", "Change your glossary", "更改你的词汇表"),
        "Añade, cambia o borra un término del glosario del Estudio, que se respeta al mejorar un prompt.",
        ("anadir", "editar", "borrar"),
        {"cual": _CORTO, "termino": _CORTO, "nota": _CORTO,
         "categoria": _uno_de("nombre_propio", "estilo", "lora", "disparador"),
         "ambito": _uno_de("ambas", "imagen", "video"), "en_uso": _SI_NO},
        libres=("anadir",), campos={"termino": "nombre", "nota": "detalle", "en_uso": "activo"}),
    _cambiar(
        "personal_prompt", "prompts", textos("Cambiar tus prompts guardados", "Change your saved prompts",
                                             "更改你保存的提示词"),
        "Guarda un prompt para otras veces, o cambia o borra uno guardado.", ("guardar", "editar", "borrar"),
        {"cual": _CORTO, "nombre": _CORTO, "texto": _LARGO,
         "instrucciones": _LARGO},
        libres=("guardar",), campos={"instrucciones": "detalle"}),
    _cambiar(
        "personal_recordar", "memoria", textos("Recordar algo de ti", "Remember something about you", "记住关于你的信息"),
        "Recuerda un dato de la persona para otras conversaciones, solo si ella lo pide.", ("recordar",),
        {"texto": {**_LARGO, "maxLength": 1000}}, motivo="consentimiento"),
    _cambiar(
        "personal_recuerdo", "memoria", textos("Cambiar lo que el Asistente recuerda de ti",
                                               "Change what the Assistant remembers about you", "更改助手记住的关于你的内容"),
        "Corrige u olvida un recuerdo de la persona, o los olvida todos. No libera la memoria del Mac.",
        ("corregir", "olvidar", "olvidar_todo"),
        {"cual": _CORTO, "texto": {**_LARGO, "maxLength": 1000}}),
)
