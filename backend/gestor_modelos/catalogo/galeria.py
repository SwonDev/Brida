"""La Galería, los textos y los chats por voz o con imágenes.

Las generaciones se nombran por su id. Borrar las lleva a la Papelera del almacenamiento y se pueden recuperar;
descartar una que no se guardó la elimina de verdad. De los chats solo se lee si están encendidos: su
dirección y su clave son de la app.
"""
from __future__ import annotations

from .contrato import MODELO, Aprobacion, Preparacion, Vista, accion, con_descripcion, consulta, segun, textos
from .generacion import ETIQUETAS_VOZ, ID_GENERADO, VOZ_DE

AREA, GENERAR, TEXTO = "galeria", "generar", "texto"
GENERACION = {"type": "string", "maxLength": 32, "pattern": "^[0-9a-f]{6,32}$"}
_ID = {"id": GENERACION}
_IDS = {"ids": {"type": "array", "minItems": 1, "maxItems": 10, "items": GENERACION}}
DIA = {"type": "string", "maxLength": 10, "pattern": "^[0-9]{4}-[0-9]{2}-[0-9]{2}$"}
_CONFIRMADO = {"version_contrato": 1, "confirmacion": "{confirmacion}"}
_AFECTADAS = Vista({"bytes": "bytes", "se_quedan": "bloqueados.#"}, "elementos",
                   {"tipo": "tipo", "fecha": "fecha", "bytes": "bytes", "id": "id"})
_TIPOS = ["imagen", "video", "audio_voz", "musica", "audio", "sfx", "3d"]


def _efimera(id: str, titulos, descripcion: str, verbo: str, **mas):
    """Lo que se decide de una generación sin guardar; `trabajo estado` dice qué es y con qué huella se confirma."""
    return accion(
        AREA, id, titulos, descripcion, "", dueno="generar", propiedades=_ID, requeridas=("id",),
        argumentos=("generar", verbo, "--json-stdin"), entrada={**_CONFIRMADO, "job_id": "{id}"},
        vista=Vista({"trabajo": "job_id", "guardada": "guardada"}),
        preparar=Preparacion(
            ("trabajo", "estado", "{id}", "--json"),
            Vista({"tipo": "receta.tipo", "modelo": "receta.modelo.id", "archivos": "salidas.#"}),
            huella="efimera_huella", accion=f"generar.{verbo}"),
        auditoria={"tipo": id, "trabajo": "{id}"}, **mas)


_SERVICIO = {"voz": "voz-servicio", "haru": "haru-servicio", "vision": "vlm-servicio"}
_VISTA_SERVICIO = Vista({"estado": "estado", "modelo": "modelo", "espera": "aplazado.motivo",
                         "se_apaga_sin_uso_en_s": "reposo_s"})

_USO_VOZ = {"respuestas": "tts", "dictado": "dictado"}
_PARA = {"para": {"type": "string", "enum": list(_USO_VOZ)}}


def _voces(uso: str) -> Vista:
    return Vista({"modelo": f"{uso}.elegido.nombre", "voz": f"{uso}.elegido.voz",
                  "motivo": f"{uso}.elegido.motivo_texto", "elige_brida": f"{uso}.automatico", "idioma": "idioma",
                  "medido": "medido", "midiendo": "midiendo"}, f"{uso}.instalados",
                 {"modelo": "modelo", "voces": "voces", "habla_tu_idioma": "habla_idioma"})


OPERACIONES = (
    consulta(
        AREA, "galeria_ver", textos("Consultar la Galería", "Check the Gallery", "查询图库"),
        "Lo generado que se guarda en la Galería o está en su papelera, lo más reciente primero, con su id. La persona la "
        "ve en Galería › Papelera y la vacía ella desde el Finder.",
        "generaciones listar --json-stdin", dueno="generaciones", plazo_s=60,
        propiedades={"donde": {"type": "string", "enum": ["galeria", "papelera"], "default": "galeria"},
                     "tipo": {"type": "string", "enum": _TIPOS},
                     "modelo": {"type": "string", "maxLength": 120},
                     "desde_dia": con_descripcion(DIA, "AAAA-MM-DD"), "hasta_dia": DIA},
        entrada={"version_contrato": 1, "limite": 200, "ambito": "{donde}", "tipo": "{tipo}", "modelo": "{modelo}",
                 "desde": "{desde_dia}", "hasta": "{hasta_dia}"},
        vista=Vista({"hay": "total"}, "elementos", {
            "id": "job_id", "tipo": "tipo", "modo": "modo", "modelo": "modelo.id", "estado": "estado",
            "creada": "creada", "bytes": "bytes", "espera": "aplazado.motivo"})),
    consulta(
        AREA, "generacion_ver", textos("Consultar una generación", "Check a generation", "查询一项生成内容"),
        "Con qué descripción, modelo y ajustes se hizo algo de la Galería.",
        "generaciones listar --json-stdin", dueno="generaciones", propiedades=_ID, requeridas=("id",), plazo_s=60,
        entrada={"version_contrato": 1, "job_id": "{id}", "textos": True, "incluir_sin_salida": True},
        vista=Vista({
            "encontradas": "total", "tipo": "elementos.0.tipo", "modo": "elementos.0.modo", "modelo": "elementos.0.modelo.id",
            "motor": "elementos.0.motor_id", "receta": "elementos.0.receta.plantilla.id",
            "semilla": "elementos.0.receta.parametros.seed", "ancho": "elementos.0.receta.parametros.ancho",
            "alto": "elementos.0.receta.parametros.alto", "pasos": "elementos.0.receta.parametros.pasos",
            "duracion_s": "elementos.0.duracion_s", "creada": "elementos.0.creada",
            "negativo": "elementos.0.textos.negativo", "letra": "elementos.0.textos.letra"},
            texto="elementos.0.textos.prompt")),
    accion(
        AREA, "galeria_borrar", textos("Borrar de la Galería", "Delete from the Gallery", "从图库删除"),
        "Lleva a la papelera de la Galería lo generado que se indique.",
        "generaciones borrar --json-stdin", dueno="generaciones", propiedades=_IDS, requeridas=("ids",), plazo_s=120,
        entrada={**_CONFIRMADO, "job_ids": "{ids}"},
        vista=Vista({"borradas": "borrados.#", "fallos": "fallos.#", "bytes": "bytes"}),
        preparar=Preparacion((), _AFECTADAS, accion="generaciones.borrar", plazo_s=120,
                             entrada={"version_contrato": 1, "job_ids": "{ids}"}),
        aprobacion=Aprobacion(
            motivo="destruye", objeto=textos("Galería", "Gallery", "图库"),
            efecto=textos("Lleva a la papelera de la Galería ({previa.bytes}):{previa.elementos}\n"
                          "Se puede restaurar desde ahí.",
                          "Moves to the Gallery’s trash ({previa.bytes}):{previa.elementos}\n"
                          "It can be restored from there.",
                          "移到图库的废纸篓（{previa.bytes}）：{previa.elementos}\n可以从那里恢复。")),
        auditoria={"tipo": "galeria_borrar"}),
    accion(
        AREA, "galeria_restaurar", textos("Restaurar en la Galería", "Restore to the Gallery", "恢复到图库"),
        "Devuelve a la Galería lo que está en su papelera.",
        "generaciones restaurar --json-stdin", dueno="generaciones", propiedades=_IDS, requeridas=("ids",),
        plazo_s=120, entrada={**_CONFIRMADO, "job_ids": "{ids}"},
        vista=Vista({"restauradas": "restaurados.#", "fallos": "fallos.#", "bytes": "bytes"}),
        preparar=Preparacion((), Vista({"bytes": "bytes"}, "elementos", {"id": "id", "tipo": "tipo"}),
                             accion="generaciones.restaurar", plazo_s=120,
                             entrada={"version_contrato": 1, "job_ids": "{ids}"}),
        auditoria={"tipo": "galeria_restaurar"}),
    _efimera(
        "generacion_guardar", textos("Guardar una generación temporal", "Keep a temporary generation", "保留临时生成内容"),
        "Guarda en la Galería una generación temporal para que no se borre sola.", "guardar", reversibilidad="no"),
    _efimera(
        "generacion_descartar",
        textos("Descartar una generación temporal", "Discard a temporary generation", "丢弃临时生成内容"),
        "Borra ya una generación temporal que no se guardó.", "descartar", reversibilidad="no",
        aprobacion=Aprobacion(
            motivo="destruye",
            objeto=textos("Generación temporal «{id}»", "Temporary generation «{id}»", "临时生成内容«{id}»"),
            efecto=textos("Borra para siempre sus {previa.archivos} archivos: no pasan por la papelera.",
                          "Permanently deletes its {previa.archivos} files: they don’t go to the trash.",
                          "永久删除其 {previa.archivos} 个文件，不会移到废纸篓。"))),
    accion(
        TEXTO, "texto_escribir", textos("Pedir un texto a otro modelo", "Ask another model for text", "请另一个模型写文本"),
        "Pide un texto corto a otro modelo instalado. Si está apagado, Brida lo enciende.",
        "texto-estudio --json-stdin", dueno="texto_estudio", plazo_s=600, reversibilidad="si",
        propiedades={"modelo": MODELO, "prompt": {"type": "string", "minLength": 1, "maxLength": 32_000},
                     "sistema": {"type": "string", "maxLength": 4000, "description": "Cómo debe comportarse."},
                     "temperatura": {"type": "number", "minimum": 0, "maximum": 2}},
        requeridas=("modelo", "prompt"),
        entrada={"version_contrato": 1, "accion": "generar", "modelo": "{modelo}", "prompt": "{prompt}",
                 "sistema": "{sistema}", "parametros": {"temperatura": "{temperatura}", "max_tokens": 400}},
        vista=Vista({"modelo": "modelo"}, texto="texto"), auditoria={"tipo": "texto_escribir"}),
    consulta(
        GENERAR, "prompt_mejorar", textos("Mejorar una descripción", "Improve a prompt", "优化提示词"),
        "Reescribe la descripción de una imagen, un vídeo o una canción para generarla mejor, o la pasa al inglés.",
        "mejora-prompt --json-stdin", dueno="mejora_prompt", plazo_s=300,
        propiedades={"texto": {"type": "string", "minLength": 1, "maxLength": 4000},
                     "para": {"type": "string", "enum": ["imagen", "video", "musica"]},
                     "hacer": {"type": "string", "enum": ["mejorar", "traducir_ingles"], "default": "mejorar"},
                     "variante": {"type": "integer", "minimum": 0, "maximum": 9,
                                  "description": "Otro número, otra propuesta."}},
        requeridas=("texto", "para"),
        entrada={"version_contrato": 1, "operacion": "{hacer}", "modalidad": "{para}", "texto": "{texto}",
                 "variante": "{variante}"},
        vista=Vista({"estado": "estado", "motivo": "motivo", "hay_que_cargar": "accion_sugerida.ident"},
                    texto="texto_resultado")),
    consulta(
        AREA, "imagen_describir", textos("Describir una imagen", "Describe an image", "描述图像"),
        "Dice qué se ve en una imagen de la Galería o de Estudio.",
        "describir-imagen", dueno="descripcion_imagen", plazo_s=600, propiedades={
            "imagen": con_descripcion(ID_GENERADO, "Su id.")},
        requeridas=("imagen",), argumentos=("{imagen}", "--json"), vista=Vista(texto="texto", ajeno=True)),
    consulta(
        TEXTO, "chat_ver", textos("Consultar el chat por voz", "Check voice chat", "查询语音聊天"),
        "Estado del chat por voz, de Haru o del que ve imágenes: si está encendido.",
        "", dueno="voz_servicio", propiedades={"servicio": {"type": "string", "enum": list(_SERVICIO)}},
        requeridas=("servicio",),
        argumentos=(segun("servicio", {nombre: [orden, "estado", "--json"] for nombre, orden in _SERVICIO.items()}),), vista=_VISTA_SERVICIO),
    accion(
        TEXTO, "chat_encender", textos("Encender el chat por voz o con imágenes", "Start voice or image chat", "启动语音或图像聊天"),
        "Enciende el chat por voz, la lectura de sus respuestas o el chat con imágenes. Leer un texto suelto es voz_crear, en el área audio.",
        "", dueno="voz_servicio", plazo_s=300,
        propiedades={"servicio": {"type": "string", "enum": ["voz", "lectura", "vision"]},
                     "modelo": con_descripcion(MODELO, "Solo con «vision», si la persona pide uno.")},
        requeridas=("servicio",),
        argumentos=(segun("servicio", {"voz": ["voz-servicio", "iniciar", "--json"],
                                       "lectura": ["voz-servicio", "iniciar-tts", "--json"],
                                       "vision": ["vlm-servicio", "iniciar", "--json-stdin"]}),),
        entrada=segun("servicio", {"voz": None, "lectura": None,
                                   "vision": {"version_contrato": 1, "modelo": "{modelo}"}}),
        vista=_VISTA_SERVICIO, auditoria={"tipo": "chat_encender", "servicio": "{servicio}"}),
    accion(
        TEXTO, "haru_encender", textos("Hablar con Haru", "Talk with Haru", "与 Haru 对话"),
        "Enciende Haru o Fish para hablar con ellos: responden con la voz de una grabación.",
        "haru-servicio iniciar --json-stdin", dueno="haru_servicio", plazo_s=300,
        propiedades={"referencia": con_descripcion(ID_GENERADO, "Id de la grabación."), **VOZ_DE,
                     "modelo": {"type": "string", "enum": ["haru", "fish"], "default": "haru"},
                     "texto_referencia": {"type": "string", "minLength": 1, "maxLength": 2000,
                                          "description": "Con fish, lo que se oye en la grabación."},
                     "sistema": {"type": "string", "maxLength": 1000, "description": "Cómo debe comportarse."}},
        requeridas=("referencia", "voz_de"),
        entrada={"version_contrato": 1, "referencia": "{referencia}", "consentimiento": "{voz_de}",
                 "modelo": "{modelo}", "texto_referencia": "{texto_referencia}", "sistema": "{sistema}"},
        vista=_VISTA_SERVICIO,
        aprobacion=Aprobacion(
            motivo="consentimiento",
            objeto=textos("Grabación «{referencia}»", "Recording «{referencia}»", "录音«{referencia}»"),
            efecto=textos("El chat ({modelo}) te hablará con esa voz.\nAl aprobarlo declaras que la voz {voz_de}.",
                          "The chat ({modelo}) will talk to you with that voice.\nBy approving, you declare that the voice {voz_de}.",
                          "聊天（{modelo}）将用该声音与你对话。\n批准即表示你声明该声音{voz_de}。"),
            etiquetas=ETIQUETAS_VOZ),
        auditoria={"tipo": "haru_encender", "modelo": "{modelo}", "voz": "{voz_de}"}),
    accion(
        TEXTO, "chat_apagar", textos("Apagar el chat por voz o con imágenes", "Stop voice or image chat", "停止语音或图像聊天"),
        "Apaga el chat por voz, Haru o el chat que ve imágenes, y libera su memoria.",
        "", dueno="voz_servicio", plazo_s=60,
        propiedades={"servicio": {"type": "string", "enum": list(_SERVICIO)}}, requeridas=("servicio",),
        argumentos=(segun("servicio", {nombre: [orden, "parar", "--json"] for nombre, orden in _SERVICIO.items()}),), vista=_VISTA_SERVICIO,
        auditoria={"tipo": "chat_apagar", "servicio": "{servicio}"}),
    consulta(
        TEXTO, "voces_ver", textos("Consultar las voces y el dictado", "Check voices and dictation", "查询语音与听写"),
        "Con qué modelo y qué voz responde el Asistente, o con cuál entiende el dictado, por qué y qué otros hay.",
        "voz-servicio opciones --json", dueno="voz_eleccion", plazo_s=60, propiedades=_PARA, requeridas=("para",),
        vista=segun("para", {nombre: _voces(uso) for nombre, uso in _USO_VOZ.items()})),
    accion(
        TEXTO, "voz_elegir", textos("Elegir la voz o el dictado", "Choose the voice or dictation", "选择语音或听写"),
        "Elige el modelo y la voz con que responde el Asistente, o el que entiende el dictado, o lo deja a Brida.",
        "", dueno="voz_eleccion", argumentos=("voz-servicio", "elegir", "--json-stdin"),
        propiedades={**_PARA, "quien_elige": {"type": "string", "enum": ["brida", "persona"]},
                     "modelo": {"type": "string", "maxLength": 64, "pattern": MODELO["pattern"],
                                "description": "Uno de voces_ver, si elige la persona."},
                     "voz": {"type": "string", "minLength": 1, "maxLength": 80}},
        requeridas=("para", "quien_elige"),
        entrada=segun("quien_elige", {
            "brida": {"version_contrato": 1, "uso": segun("para", _USO_VOZ), "modelo": None},
            "persona": {"version_contrato": 1, "uso": segun("para", _USO_VOZ), "modelo": "{modelo}", "voz": "{voz}"}}),
        vista=segun("para", {nombre: _voces(uso) for nombre, uso in _USO_VOZ.items()}),
        preparar=Preparacion(("voz-servicio", "opciones", "--json"),
                             Vista({"respuestas": "tts.elegido.nombre", "voz": "tts.elegido.voz",
                                    "dictado": "dictado.elegido.nombre"}),
                             huella=None, plazo_s=60),
        auditoria={"tipo": "voz_elegir", "para": "{para}", "quien_elige": "{quien_elige}"}),
    accion(
        TEXTO, "voces_medir", textos("Medir las voces instaladas", "Measure installed voices", "评测已安装的语音"),
        "Mide en este Mac las voces y el dictado instalados y así Brida usa los mejores.",
        "voz-servicio medir --json-stdin", dueno="voz_banco", progreso="segundo_plano", plazo_s=60,
        entrada={"version_contrato": 1}, vista=Vista({"trabajo": "job_id", "estado": "estado"}),
        auditoria={"tipo": "voces_medir"}),
)
