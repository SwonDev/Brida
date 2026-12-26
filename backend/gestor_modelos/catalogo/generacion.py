"""Generar imágenes, vídeo, voz, música, sonidos y 3D, y transcribir.

Todas pasan por `generar proponer`, que elige modelo y receta como el Estudio y dice por qué; lo que se lanza es
justo lo propuesto. Las imágenes y los audios de partida se piden por su id: ninguna ruta llega del modelo. Usar
una voz ajena espera a que la persona diga de quién es.
"""
from __future__ import annotations

from .contrato import (IDENTIFICADOR, MODELO, Aprobacion, Preparacion, Vista, accion, con_descripcion, consulta, segun,
                       textos)

AREA, AUDIO, TRES_D, DESCARGAS = "generar", "audio", "tresd", "descargas"
ID_GENERADO = {"type": "string", "minLength": 6, "maxLength": 64, "pattern": "^[0-9A-Za-z-]{6,64}$"}
_VISTA_PROPUESTA = Vista({
    "modelo": "modelo.nombre", "motivo": "motivo", "destino": "destino", "aviso": "aviso", "receta": "plantilla.id",
    "semilla": "peticion.parametros.seed", "sin_efecto": "sin_efecto", "impedimento": "impedimento"})
_VISTA_LANZADA = Vista({"trabajo": "job_id", "estado": "estado", "espera": "aplazado.motivo"})


def _texto(descripcion: str, maximo: int = 4000) -> dict:
    return {"type": "string", "minLength": 1, "maxLength": maximo, "description": descripcion}


def _entero(minimo: int, maximo: int, descripcion: str = "") -> dict:
    return {"type": "integer", "minimum": minimo, "maximum": maximo,
            **({"description": descripcion} if descripcion else {})}


def _id(descripcion: str) -> dict:
    return con_descripcion(ID_GENERADO, descripcion)


def _de_partida(area: str, id: str, titulos, descripcion: str, clase: str):
    return consulta(
        area, id, titulos, descripcion, "generar entradas --json-stdin", dueno="eleccion_generacion",
        entrada={"version_contrato": 1, "clase": clase},
        vista=Vista(lista="elementos", campos={"id": "id", "de": "de", "fecha": "fecha", "bytes": "bytes"}))


_MODELO = {"modelo": _texto("Solo si la persona pide uno.", 120)}
# El que construye un objeto es de los del catálogo: vale su nombre o el que le puso la persona.
_MODELO_TEXTO = {"modelo": con_descripcion(MODELO, "Solo si la persona pide uno.")}
_LORA = {"lora": _texto("Solo si la persona pide una.", 120)}
_SEMILLA = {"semilla": _entero(0, 2 ** 53 - 1)}
_TAMANO = {"ancho": _entero(64, 4096), "alto": _entero(64, 4096)}
_IDIOMA = {"idioma": {"type": "string", "maxLength": 20, "description": "Código: es, en, zh…"}}
_ROLES = ("imagen", "imagen_final", "mascara", "audio", "referencia", "imagen_2", "imagen_3", "imagen_4", "imagen_5")
IMAGEN_DE_PARTIDA = {"imagen": _id("Id de la imagen de partida, si pide una."),
                     **{f"imagen_{n}": ID_GENERADO for n in range(2, 6)}}
AUDIO_DE_PARTIDA = {"audio": _id("Id del audio de partida, si pide uno.")}


def _generar(area: str, id: str, titulos, descripcion: str, tipo: str | None, propiedades: dict, requeridas: tuple[str, ...], *,
             modo: str | None = None, aprobacion: Aprobacion | None = None, **fijos):
    """Una generación: `generar proponer` la prepara y `generar` lanza esa misma petición."""
    pedido = {"version_contrato": 1, **({"tipo": tipo} if tipo else {}), **({"modo": modo} if modo else {}), **fijos}
    pedido |= {campo: f"{{{campo}}}" for campo in propiedades if campo not in (*_ROLES, *fijos, "voz_de", "receta")}
    if entradas := {rol: f"{{{rol}}}" for rol in _ROLES if rol in propiedades}:
        pedido["entradas"] = entradas
    return accion(
        area, id, titulos, descripcion, "generar", dueno="generar", progreso="segundo_plano", reversibilidad="condicional",
        propiedades=propiedades, requeridas=requeridas, argumentos=("--json-stdin",), entrada="{preparado.peticion}",
        vista=_VISTA_LANZADA, plazo_s=60, aprobacion=aprobacion,
        preparar=Preparacion(("proponer", "--json-stdin"), _VISTA_PROPUESTA, huella=None, entrada=pedido, plazo_s=60),
        auditoria={"tipo": id})


def descargar_lote(area: str, id: str, titulos, descripcion: str, lote: dict):
    """Lo que hace falta para usar algo que aún no está, con sus licencias delante antes de aprobarlo."""
    return accion(
        area, id, titulos, descripcion, "generar componentes --json-stdin", dueno="lotes", progreso="segundo_plano",
        plazo_s=120, reversibilidad="condicional", propiedades={"lote": lote}, requeridas=("lote",),
        entrada={"version_contrato": 1, "grupo_id": "{preparado.grupo_id}", "confirmacion": "{confirmacion}"},
        vista=Vista({"estado": "estado"}, "trabajos", {"archivo": "archivo", "trabajo": "job_id"}),
        preparar=Preparacion(
            (), Vista({"nombre": "titulo", "bytes": "bytes", "aviso": "aviso"}, "condiciones", {
                "licencia": "licencia", "uso_comercial": "uso_comercial", "pide_aceptarla": "acceso", "pagina": "url"}),
            accion="generar.componentes", entrada={"version_contrato": 1, "lote": "{lote}"}, plazo_s=120),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Descarga «{lote}»", "Download «{lote}»", "下载«{lote}»"),
            efecto=textos("Descarga {previa.nombre} de Hugging Face ({previa.bytes}). Sus condiciones:{previa.elementos}",
                          "Downloads {previa.nombre} from Hugging Face ({previa.bytes}). Its terms:{previa.elementos}",
                          "从 Hugging Face 下载 {previa.nombre}（{previa.bytes}）。使用条款：{previa.elementos}")),
        auditoria={"tipo": id, "lote": "{lote}"})


# Lo que se puede descargar entero sin tener nada de ello, con el nombre que le da `lotes`.
PACKS = ("fish-realtime", "magenta-rt", "trellis-malla", "idol-splat", "plantilla:idol-comfy-splat@v1",
         "plantilla:ideogram46-txt2img@v1", "plantilla:ideogram46-edicion@v1", "plantilla:stable-audio-3-small-sfx@v1",
         "plantilla:stable-audio-3-small-audio@v1", "plantilla:stable-audio-3-small-audio-transform@v1")
VOZ_DE = {"voz_de": {"type": "string", "enum": ["propia", "autorizada"],
                      "description": "De quién es la voz: suya, o de otra persona que lo autorizó. Si no lo ha dicho, pregúntaselo antes; no lo supongas."}}
ETIQUETAS_VOZ = {"voz_de": {
    "propia": textos("es tuya", "is yours", "是你自己的"),
    "autorizada": textos("es de alguien que te ha dado permiso", "belongs to someone who gave you permission",
                         "属于已授权给你的人")}}


OPERACIONES = (
    consulta(
        AREA, "generacion_opciones", textos("Consultar con qué se puede generar", "Check what can be generated",
                                            "查询可用于生成的模型"),
        "Con qué modelo se genera cada cosa si nadie pide otro, o todos los instalados, con sus voces e idiomas.",
        "generar-recursos --json", dueno="generar", plazo_s=60,
        propiedades={"ver": {"type": "string", "enum": ["elegidos", "todos"], "default": "elegidos"}},
        vista=segun("ver", {
            "elegidos": Vista(lista="predeterminados", campos={
                "para": "@", "modelo": "modelo", "receta": "plantilla", "listo": "listo"}),
            "todos": Vista(lista="recursos", campos={"modelo": "nombre", "clase": "carpeta", "sirve_para": "plantillas",
                                                     "voces": "voces", "idiomas": "idiomas"})})),
    _de_partida(AREA, "imagenes_de_partida", textos("Consultar imágenes de partida", "Check source images", "查询源图像"),
                "Imágenes de la Galería y de Estudio que se pueden editar o animar, con su id.", "imagen"),
    _de_partida(AUDIO, "audios_de_partida", textos("Consultar audios de partida", "Check source audio", "查询源音频"),
                "Grabaciones y canciones de la Galería y de Estudio que se pueden usar, con su id.", "audio"),
    _generar(
        AREA, "imagen_crear", textos("Crear una imagen", "Create an image", "创建图像"),
        "Crea una imagen, un dibujo o una foto a partir de una descripción.", "imagen",
        {"prompt": _texto("Qué se ve."), "negativo": _texto("Qué evitar.", 1000), **_TAMANO,
         "cantidad": _entero(1, 8), **_SEMILLA, **_MODELO, **_LORA},
        ("prompt",), modo="txt2img"),
    _generar(
        AREA, "imagen_editar", textos("Editar una imagen", "Edit an image", "编辑图像"),
        "Cambia una imagen según una descripción, repinta la zona de una máscara o la amplía.", "imagen",
        {"imagen": _id("El de imagenes_de_partida."), "prompt": _texto("Cómo debe quedar; no hace falta para ampliar."),
         "mascara": _id("Id de la máscara, para repintar solo esa zona."),
         "ampliar": _entero(2, 8, "Cuántas veces más grande."),
         "cambio": {"type": "number", "minimum": 0, "maximum": 1, "description": "De 0 (igual) a 1 (nueva)."},
         **_SEMILLA, **_MODELO},
        ("imagen",)),
    _generar(
        AREA, "video_crear", textos("Crear un vídeo", "Create a video", "创建视频"),
        "Crea un vídeo a partir de una descripción, o anima una imagen, o une dos.", "video",
        {"prompt": _texto("Qué pasa."), "imagen": _id("Id del primer fotograma."),
         "imagen_final": _id("Id del último fotograma."), "segundos": _entero(1, 60), **_TAMANO, **_SEMILLA,
         **_MODELO, **_LORA},
        ("prompt",)),
    _generar(
        AUDIO, "voz_crear", textos("Leer un texto en voz alta", "Read text aloud", "朗读文本"),
        "Lee en voz alta un texto con una voz ya hecha; con la de una grabación, voz_clonar.", "audio_voz",
        {"prompt": _texto("Lo que dice la voz."), **_IDIOMA, "voz": _texto("Su nombre, si la persona pide una.", 60),
         "instrucciones": _texto("Tono y emoción.", 500), **_MODELO},
        ("prompt",), modo="tts"),
    _generar(
        AUDIO, "voz_clonar", textos("Clonar una voz", "Clone a voice", "克隆声音"),
        "Clona la voz de una grabación y lee con ella un texto.", "audio_voz",
        {"prompt": _texto("Lo que dirá, sin saltos de línea.", 1000), "referencia": _id("Id de la grabación."),
         "texto_referencia": _texto("Lo que se oye en la grabación.", 1000), **VOZ_DE, **_IDIOMA},
        ("prompt", "referencia", "texto_referencia", "voz_de"), modo="clonacion", consentimiento="{voz_de}",
        aprobacion=Aprobacion(
            motivo="consentimiento",
            objeto=textos("Grabación «{referencia}»", "Recording «{referencia}»", "录音«{referencia}»"),
            efecto=textos("Imita esa voz para decir: «{prompt}»\nAl aprobarlo declaras que la voz {voz_de}.",
                          "Imitates that voice to say: «{prompt}»\nBy approving, you declare that the voice {voz_de}.",
                          "模仿该声音说：«{prompt}»\n批准即表示你声明该声音{voz_de}。"),
            etiquetas=ETIQUETAS_VOZ)),
    _generar(
        AUDIO, "voz_convertir", textos("Cambiar la voz de una grabación", "Change the voice in a recording", "转换录音的声音"),
        "Cambia la voz de un audio, hablado o cantado, por la de otra grabación.", "audio_voz",
        {"audio": _id("Id del audio que se cambia."), "referencia": _id("Id de la voz que se copia."), **VOZ_DE},
        ("audio", "referencia", "voz_de"), modo="conversion", consentimiento="{voz_de}",
        aprobacion=Aprobacion(
            motivo="consentimiento", objeto=textos("Audio «{audio}»", "Audio «{audio}»", "音频«{audio}»"),
            efecto=textos("Le pone la voz de la grabación «{referencia}».\nAl aprobarlo declaras que esa voz {voz_de}.",
                          "Gives it the voice of recording «{referencia}».\nBy approving, you declare that this voice "
                          "{voz_de}.",
                          "将其换成录音«{referencia}»的声音。\n批准即表示你声明该声音{voz_de}。"),
            etiquetas=ETIQUETAS_VOZ)),
    _generar(
        AUDIO, "audio_transcribir", textos("Transcribir un audio", "Transcribe audio", "转写音频"),
        "Pasa a texto lo que se dice en un audio; luego se lee con transcripcion_leer.", "audio_voz",
        {"audio": _id("El de audios_de_partida."), **_IDIOMA, **_MODELO}, ("audio",), modo="stt"),
    consulta(
        AUDIO, "transcripcion_leer", textos("Leer una transcripción", "Read a transcript", "阅读转写文本"),
        "Lee el texto entero de un trabajo de transcripción terminado.", "trabajo estado", dueno="generar",
        propiedades={"trabajo": con_descripcion(IDENTIFICADOR, "El que devolvió audio_transcribir.")},
        requeridas=("trabajo",), argumentos=("{trabajo}", "--json"),
        vista=Vista({"estado": "estado", "error": "error.mensaje"}, texto="resultado.texto", ajeno=True)),
    _generar(
        AUDIO, "musica_crear", textos("Crear música", "Create music", "创建音乐"),
        "Compone una canción, versiona un audio o le añade acompañamiento.", "musica",
        {"prompt": _texto("Estilo, instrumentos y ánimo."), "letra": _texto("Letra de la canción."),
         "instrumental": {"type": "boolean"}, "segundos": _entero(5, 600), "audio": _id("Id del audio que versiona."),
         "instrumentos": _texto("Solo para acompañar ese audio: el instrumento que se añade.", 40),
         **_SEMILLA, **_MODELO},
        ("prompt",)),
    _generar(
        AUDIO, "sonido_crear", textos("Crear un efecto de sonido", "Create a sound effect", "创建音效"),
        "Crea un efecto de sonido corto: un portazo, un clic, un trueno.", "sfx",
        {"prompt": _texto("Qué suena.", 1000), "segundos": _entero(1, 120), **_SEMILLA}, ("prompt",), modo="txt2sfx"),
    _generar(
        AUDIO, "ambiente_crear", textos("Crear un ambiente sonoro", "Create an ambient sound", "创建环境音"),
        "Crea un sonido de fondo largo, como lluvia o una cafetería, o transforma un audio.", "audio",
        {"prompt": _texto("Qué se oye.", 1000), "segundos": _entero(1, 120), "audio": _id("Id del audio que transforma."),
         **_SEMILLA},
        ("prompt",)),
    _de_partida(TRES_D, "imagenes_para_3d", textos("Consultar imágenes para 3D", "Check images for 3D", "查询用于 3D 的图像"),
                "Imágenes de la Galería y de Estudio que se pueden pasar a 3D, con su id.", "imagen"),
    _generar(
        TRES_D, "objeto3d_crear", textos("Crear un objeto 3D", "Create a 3D object", "创建 3D 对象"),
        "Convierte una imagen en una malla 3D de una vez. Para caras, animales o telas; lo demás, mejor con objeto3d_construir.", "3d", {"imagen": _id("El de imagenes_para_3d."), **_SEMILLA}, ("imagen",),
        modo="img2mesh"),
    _generar(
        TRES_D, "objeto3d_construir", textos("Construir un objeto 3D por piezas", "Build a 3D object from pieces", "用部件构建 3D 对象"),
        "Crea por piezas un objeto 3D a partir de una descripción, con una imagen o sin ella, y lo mejora solo: un edificio, "
        "un mueble, una máquina, un juguete.", "3d",
        {"prompt": _texto("Qué objeto es y cómo es."), "imagen": _id("El de imagenes_para_3d, si hay una."), **_MODELO_TEXTO},
        ("prompt",), modo="piezas"),
    _generar(
        TRES_D, "objeto3d_cambiar", textos("Cambiar un objeto 3D construido", "Change a built 3D object", "修改已构建的 3D 对象"),
        "Cambia un objeto hecho con objeto3d_construir según lo que se pida y conserva el resto. El anterior no se toca.", "3d",
        {"partida": _id("El trabajo que devolvió objeto3d_construir, o su id de la Galería."),
         "prompt": _texto("Qué cambia: «las torres más altas»."), **_MODELO_TEXTO},
        ("partida", "prompt"), modo="piezas"),
    accion(
        TRES_D, "objeto3d_terminar", textos("Quedarse con la mejor versión", "Keep the best version", "保留最佳版本"),
        "Deja de mejorar un objeto que se está construyendo y se queda con la mejor versión hasta ahora.",
        "generar quedarse --json-stdin", dueno="generar_construccion", propiedades={"trabajo": _id("El que devolvió objeto3d_construir.")},
        requeridas=("trabajo",), entrada={"version_contrato": 1, "job_id": "{trabajo}"}, reversibilidad="si",
        vista=Vista({"trabajo": "job_id", "estado": "estado"}), auditoria={"tipo": "objeto3d_terminar"}),
    accion(
        TRES_D, "objeto3d_version", textos("Volver a otra versión de un objeto 3D", "Go back to another version of a 3D object",
                                         "恢复 3D 对象的其他版本"),
        "Pone como resultado otra versión de uno ya hecho.",
        "generar version --json-stdin", dueno="generar_construccion",
        propiedades={"trabajo": _id("El que devolvió objeto3d_construir."), "version": _entero(0, 99)}, requeridas=("trabajo", "version"),
        entrada={"version_contrato": 1, "job_id": "{trabajo}", "version": "{version}"}, reversibilidad="si",
        vista=Vista({"trabajo": "job_id", "elegida": "construccion.elegida"}, "construccion.versiones", {
            "version": "numero", "piezas": "piezas", "cerradas": "cerradas", "arreglos": "cambios"}), auditoria={"tipo": "objeto3d_version"}),
    accion(
        TRES_D, "objeto3d_exportar", textos("Guardar un objeto 3D en otro formato", "Save a 3D object in another format",
                                          "以其他格式保存 3D 对象"),
        "Guarda uno ya hecho en otro formato: STL o 3MF para imprimirlo, STEP para CAD, USDZ para iPhone. Dice dónde queda.",
        "generar exportar --json-stdin", dueno="generar_construccion", plazo_s=90,
        propiedades={"trabajo": _id("El que devolvió objeto3d_construir."),
                     "formato": {"type": "string", "enum": ["glb", "usdz", "obj", "stl", "step", "3mf", "ply"]},
                     "version": _entero(0, 99, "Sin ella, la elegida.")},
        requeridas=("trabajo", "formato"),
        entrada={"version_contrato": 1, "job_id": "{trabajo}", "version": "{version}", "formato": "{formato}"}, reversibilidad="si",
        vista=Vista({"archivo": "ruta", "bytes": "bytes"}), auditoria={"tipo": "objeto3d_exportar"}),
    _generar(
        TRES_D, "persona3d_crear", textos("Crear una persona en 3D", "Create a 3D person", "创建 3D 人物"),
        "Convierte la foto de una persona en una figura 3D de puntos (splat).", "3d",
        {"imagen": _id("El de imagenes_para_3d."), **_SEMILLA}, ("imagen",), modo="img2splat"),
    accion(
        DESCARGAS, "generacion_componentes",
        textos("Descargar lo que falta para generar", "Download what generation is missing", "下载生成所缺的组件"),
        "Descarga los componentes que le faltan a un modelo de imagen o vídeo.",
        "generar componentes --json-stdin", dueno="componentes", progreso="segundo_plano", plazo_s=120,
        reversibilidad="condicional",
        propiedades={"modelo": {"type": "string", "minLength": 1, "maxLength": 300,
                                "description": "Su archivo, como lo da generacion_opciones."}}, requeridas=("modelo",),
        entrada={"version_contrato": 1, "grupo_id": "{preparado.grupo_id}", "confirmacion": "{confirmacion}"},
        vista=Vista({"estado": "estado"}, "trabajos", {"archivo": "archivo", "trabajo": "job_id"}),
        preparar=Preparacion(
            (), Vista({"bytes": "bytes"}, "planes", {"repo": "repo", "archivo": "archivo", "bytes": "bytes"}),
            accion="generar.componentes", entrada={"version_contrato": 1, "modelo": "{modelo}"}, plazo_s=120),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Modelo «{modelo}»", "Model «{modelo}»", "模型«{modelo}»"),
            efecto=textos("Descarga de Hugging Face lo que le falta ({previa.bytes}):{previa.elementos}",
                          "Downloads what it is missing from Hugging Face ({previa.bytes}):{previa.elementos}",
                          "从 Hugging Face 下载所缺的组件（{previa.bytes}）：{previa.elementos}")),
        auditoria={"tipo": "generacion_componentes"}),
    descargar_lote(
        DESCARGAS, "pack_descargar", textos("Descargar lo necesario para una función", "Download what a feature needs",
                                       "下载某项功能所需的内容"),
        "Descarga de una vez lo necesario para usar Fish, Magenta o Ideogram, o para crear objetos o personas en 3D.",
        {"type": "string", "enum": list(PACKS)}),
    _generar(
        "galeria", "generacion_repetir", textos("Repetir una generación", "Repeat a generation", "重新生成"),
        "Vuelve a generar algo de la Galería con otra semilla, o cambiando la descripción.", None,
        {"repetir": _id("Id de la generación."), "prompt": _texto("Solo si cambia."), **_SEMILLA}, ("repetir",)),
)
