"""Buscar modelos, generaciones y novedades, y preguntar a los documentos de la persona.

Lo que se encuentra lo ha escrito casi siempre otra gente: esas vistas lo advierten y cada resultado dice de
dónde sale. Traer una página de Internet pide aprobación, porque la dirección podría llevar datos fuera.
"""
from __future__ import annotations

from .contrato import (ARGUMENTOS_LISTA, REPOSITORIO, Aprobacion, Preparacion, Vista, accion, con_descripcion, consulta, segun, textos,
                       tras_lo_privado)
from .descargas import DESCARGA
from .galeria import DIA, GENERACION

AREA, CONSULTAS, DOCUMENTOS, GALERIA, INTERNET = "buscar", "consultas", "documentos", "galeria", "internet"
_TEXTO = {"type": "string", "minLength": 1, "maxLength": 500}
_COLECCION = {"coleccion": {"type": "string", "maxLength": 64, "pattern": "^[A-Za-z0-9_-]{1,64}$",
                            "description": "El id de colecciones_ver."}}
_NOMBRE = {"type": "string", "minLength": 1, "maxLength": 100}
_CARPETA = {"type": "string", "minLength": 2, "maxLength": 1024, "description": "Ruta completa; vale «~»."}
_VISTA_COLECCION = Vista({"coleccion": "coleccion.id", "estado": "coleccion.estado", "trabajo": "job_id"})
_VISTA_CARPETAS = Vista(lista="raíces", campos={"carpeta": "ruta", "de": "origen", "archivos": "indexados"})
_AMBITOS = {"modelos": ["inventario", "catalogo", "detectados", "recomendaciones", "fichas"],
            "descargas": ["descargas"], "actividad": ["actividad"]}
_PUBLICADO = {"tarea": "items.0.tarea", "tipo": "items.0.tipo", "licencia": "items.0.licencia_hf",
              "base": "items.0.base_models", "bytes": "items.0.bytes_total", "parametros": "items.0.parametros",
              "formatos": "items.0.formatos", "cuantizaciones": "items.0.cuantizaciones",
              "pide_permiso": "items.0.gated", "cabe_ahora": "items.0.cabe_ahora",
              "pide_gib": "items.0.encaje.memoria_gib", "maximo_gib": "items.0.encaje.tope_gib", "instalado": "items.0.instalado",
              "actualizado": "items.0.actualizado"}


def _explorar(operacion: str, hf: dict, civitai: dict) -> dict:
    comun = {"version_contrato": 1, "operacion": operacion}
    return segun("origen", {"hf": {**comun, "proveedor": "hf", **hf},
                            "civitai": {**comun, "proveedor": "civitai", **civitai}})


OPERACIONES = (
    consulta(
        AREA, "brida_buscar", textos("Buscar en Brida", "Search Brida", "在 Brida 中搜索"),
        "Busca por lo que significa entre los modelos que Brida conoce, las descargas o la actividad.",
        "buscar-semantico --json-stdin", dueno="busqueda_semantica", plazo_s=60,
        propiedades={"texto": _TEXTO, "en": {"type": "string", "enum": list(_AMBITOS), "default": "modelos"}},
        requeridas=("texto",),
        entrada={"consulta": "{texto}", "limite": 50, "ambitos": segun("en", _AMBITOS)},
        vista=Vista({"modo": "modo", "nota": "aviso"}, "resultados", {
            "nombre": "titulo", "id": "id", "de": "procedencia", "cabe": "facetas.cabe", "motor": "facetas.motor",
            "texto": "fragmento"})),
    consulta(
        AREA, "modelos_buscar", textos("Buscar modelos en Internet", "Search models online", "在线搜索模型"),
        "Busca en Hugging Face o Civitai modelos publicados, por nombre o tarea.",
        "explorar --json-stdin", dueno="explorar", plazo_s=120,
        propiedades={"texto": _TEXTO, "origen": DESCARGA["origen"],
                     "tarea": {"type": "string", "maxLength": 40, "pattern": "^[a-z0-9-]+$",
                               "description": "Solo Hugging Face: text-generation, text-to-image…"},
                     "que_quepa": {"type": "boolean", "description": "Solo los que caben ahora."}},
        requeridas=("texto",),
        entrada=_explorar("buscar",
                          {"consulta": "{texto}", "limite": 50,
                           "filtros_hf": {"pipeline_tag": "{tarea}", "cabe_ahora": "{que_quepa}"}},
                          {"consulta": "{texto}", "limite": 50, "filtros_civitai": {"cabe_ahora": "{que_quepa}"}}),
        vista=segun("origen", {
            "hf": Vista(lista="items", ajeno=True, campos={
                "recurso": "id", "tarea": "tarea", "parametros": "parametros", "licencia": "licencia_hf", "idiomas": "idiomas",
                "pide_permiso": "gated", "descargas": "descargas", "actualizado": "actualizado",
                "instalado": "instalado"}),
            "civitai": Vista(lista="items", ajeno=True, campos={
                "recurso": "revision", "nombre": "nombre", "tipo": "tipo", "base": "base_models",
                "bytes": "bytes_total", "descargas": "descargas", "actualizado": "actualizado",
                "instalado": "instalado"})}),
        aprobacion=tras_lo_privado("texto")),
    consulta(
        AREA, "modelo_ficha", textos("Leer la ficha de un modelo publicado", "Read a published model’s card",
                                     "阅读已发布模型的说明"),
        "Lo que cuenta de su modelo quien lo publicó en Hugging Face o Civitai.",
        "explorar --json-stdin", dueno="explorar", plazo_s=120, propiedades=DESCARGA,
        requeridas=("recurso",),
        entrada=_explorar("ficha", {"referencia": {"repo": "{recurso}"}}, {"referencia": {"version_id": "{recurso}"}}),
        vista=segun("origen", {"hf": Vista(_PUBLICADO, texto="items.0.model_card_markdown", ajeno=True),
                               "civitai": Vista({"nombre": "items.0.nombre", **_PUBLICADO},
                                                texto="items.0.descripcion", ajeno=True)}),
        aprobacion=tras_lo_privado("recurso")),
    consulta(
        CONSULTAS, "modelo_cabe", textos("Comprobar si un modelo cabe", "Check whether a model fits", "检查模型能否运行"),
        "Cuánta memoria pediría un modelo de Hugging Face que no está descargado, si cabría en este Mac y cuánto ocupa.",
        "explorar --json-stdin", dueno="explorar", plazo_s=120, propiedades={"recurso": REPOSITORIO},
        requeridas=("recurso",), entrada={"version_contrato": 1, "operacion": "encaje", "proveedor": "hf",
                                         "referencia": {"repos": [{"repo": "{recurso}"}]}},
        vista=Vista({"cabe": "items.0.encaje.cabe", "pide_gib": "items.0.encaje.memoria_gib",
                     "maximo_gib": "items.0.encaje.tope_gib", "bytes": "items.0.encaje.bytes",
                     "motivo": "items.0.encaje.razon"}),
        aprobacion=tras_lo_privado("recurso")),
    consulta(
        GALERIA, "galeria_buscar", textos("Buscar en la Galería", "Search the Gallery", "在图库中搜索"),
        "Encuentra en la Galería lo que se parece a una descripción: qué se ve, suena o se pidió.",
        "artefactos consultar --json-stdin", dueno="artefactos_busqueda", plazo_s=120,
        propiedades={"texto": _TEXTO,
                     "tipo": {"type": "string", "enum": ["imagen", "video", "audio", "3d", "documento"]},
                     "modelo": {"type": "string", "minLength": 1, "maxLength": 120},
                     "desde_dia": con_descripcion(DIA, "AAAA-MM-DD"), "hasta_dia": DIA},
        requeridas=("texto",),
        entrada={"consulta": {"texto": "{texto}"}, "limite": 50, "modalidad": "{tipo}", "modelo": "{modelo}",
                 "desde": "{desde_dia}", "hasta": "{hasta_dia}"},
        vista=Vista({"indice_del": "actualizado.fecha()", "buscables": "cubierto.indexados"}, "resultados", {
            "id": "job_id", "tipo": "modalidad", "fecha": "fecha", "modelo": "modelo.id", "minuto": "minuto",
            "descripcion": "prompt", "archivo": "ruta_logica", "parecido": "score"})),
    consulta(
        GALERIA, "imagenes_parecidas", textos("Buscar imágenes parecidas", "Find similar images", "查找相似图像"),
        "Las imágenes de la Galería que más se parecen a otra.",
        "imagenes-similares --json-stdin", dueno="imagenes_similares", plazo_s=300,
        propiedades={"id": GENERACION}, requeridas=("id",),
        entrada={"version_contrato": 1, "consulta": {"job_id": "{id}"}, "ambitos": ["generaciones"], "limite": 50},
        vista=Vista({"sin_mirar": "pendientes"}, "resultados",
                    {"id": "job_id", "tipo": "tipo", "parecido": "similitud"})),
    consulta(
        CONSULTAS, "relaciones_ver", textos("Consultar con qué se relaciona algo", "Check what something relates to",
                                       "查询关联内容"),
        "Todo lo de un modelo: motores, programas que lo usan, medidas, mejoras, fallos, hallazgos y archivos. "
        "`se_puede` es lo que ofrece cada uno: actualizar es modelo_actualizar; cambiar_mejora, modelo_mejora.",
        "grafo consultar --json-stdin", dueno="grafo", plazo_s=60,
        propiedades={"de": {"type": "string", "minLength": 3, "maxLength": 300, "pattern": "^[a-z]+:.+$",
                            "description": "«modelo:» y su id, «motor:» y su id, o un id de esta lista."}},
        requeridas=("de",), entrada={"version_contrato": 1, "id": "{de}", "limite": 500, "solo_conocidas": True},
        vista=Vista({"nombre": "nodo.etiqueta", "sin_dato": "sin_dato"}, "relaciones", {
            "relacion": "tipo", "id": "nodo.id", "nombre": "nodo.etiqueta", "estado": "estado",
            "en_uso": "datos.en_uso", "conectado": "datos.conectado", "peticiones": "datos.peticiones",
            "ultima_vez": "datos.ultima", "motor_elegido": "datos.elegido", "motor_instalado": "datos.instalado",
            "motor_instalable": "datos.instalable",
            "motor_bloqueado": "datos.bloqueo", "motor_tok_s": "datos.tok_s", "tok_s": "nodo.datos.tok_s",
            "clase": "nodo.datos.clase", "activada": "nodo.datos.aplicada",
            "tok_s_antes": "nodo.datos.antes_tok_s", "tok_s_ahora": "nodo.datos.ahora_tok_s", "motivo": "nodo.datos.motivo", "resuelta": "nodo.datos.resuelta",
            "fecha": "nodo.datos.fecha", "texto": "nodo.datos.texto",
            "se_puede": "nodo.accion.tipo", "activar": "nodo.accion.activar", "enlace": "nodo.accion.url",
            "repo": "nodo.accion.repo", "motor": "nodo.accion.motor", "ruta": "nodo.accion.ruta"}, ajeno=True)),
    consulta(
        INTERNET, "x_novedades", textos("Consultar las novedades de X", "Check news from X", "查询 X 上的新动态"),
        "Lo último publicado en X sobre modelos y motores, ya recogido. Solo si la persona pide X.",
        "novedades-x --json", dueno="novedades",
        vista=Vista({"recogidas": "ultima_recogida", "canal": "canal.estado"}, "items", {
            "tema": "nombre", "autor": "autor", "fecha": "fecha", "texto": "resumen", "enlace": "enlace",
            "recurso": "destino.identificador"}, recorte=280, ajeno=True)),
    consulta(
        INTERNET, "x_leer", textos("Leer en X", "Read X", "阅读 X 上的内容"),
        "Busca en X qué se dice de algo, o lee un perfil, lo último de alguien o una conversación con sus respuestas. "
        "Lo que la persona guardó está en x_guardados_ver.",
        "x-leer --json-stdin", dueno="lectura_x", plazo_s=130,
        propiedades={"que": {"type": "string", "enum": ["buscar", "perfil", "publicaciones", "hilo"], "default": "buscar",
                             "description": "hilo: una conversación; publicaciones: lo último de alguien."},
                     "valor": {"type": "string", "minLength": 1, "maxLength": 300,
                               "description": "Qué buscar, usuario o enlace."},
                     "destacadas": {"type": "boolean", "default": False, "description": "Lo más visto, no lo último."},
                     "cuantas": {"type": "integer", "minimum": 1, "maximum": 100, "default": 20}},
        requeridas=("valor",),
        entrada={"version_contrato": 1, "accion": "{que}", "valor": "{valor}", "recientes": segun("destacadas", si=False, no=True),
                 "limite": "{cuantas}"},
        vista=Vista({"nota": "mensaje", "usuario": "perfil.usuario", "nombre": "perfil.nombre", "biografia": "perfil.biografia",
                     "seguidores": "perfil.seguidores", "siguiendo": "perfil.siguiendo", "lugar": "perfil.lugar", "alta": "perfil.alta",
                     "web": "perfil.enlace"}, "publicaciones", {
            "autor": "autor", "fecha": "fecha", "texto": "texto", "cita_a": "cita.usuario", "texto_citado": "cita.texto", "lleva_a": "enlaces",
            "me_gusta": "me_gusta", "reposts": "reposts", "respuestas": "respuestas", "vistas": "vistas", "enlace": "enlace"},
            recorte=600, ajeno=True),
        # Un usuario o un enlace no llevan nada suyo; una búsqueda es texto libre.
        aprobacion=tras_lo_privado("valor", {"que": ("perfil", "publicaciones", "hilo")}, textos(
            "Busca ese texto en X con tu cuenta. Te lo pregunta porque en esta conversación el Asistente ha leído algo tuyo.",
            "Searches X for that text with your account. You are asked because the Assistant has read something of yours in this "
            "conversation.",
            "使用你的账号在 X 上搜索该文本。之所以询问你，是因为助手在本次对话中读取了你的内容。"))),
    consulta(
        INTERNET, "x_guardados_ver", textos("Consultar lo que guardaste de X", "Check what you saved from X",
                                        "查询你从 X 保存的内容"),
        "Las publicaciones que la persona guardó de X, con su resumen y su enlace. Las fechas son de cuando las guardó.",
        "x-guardados consultar --json-stdin", dueno="guardados_x", plazo_s=60,
        propiedades={"texto": {"type": "string", "minLength": 1, "maxLength": 200, "description": "Tema, autor, enlace o palabras, en cualquier orden."},
                     "por_significado": {"type": "boolean", "default": False,
                                         "description": "Por la idea de «texto», aunque la publicación use otras palabras."},
                     "favorita": {"type": "boolean", "description": "Solo las favoritas, o solo las que no lo son."},
                     "etiqueta": {"type": "string", "minLength": 1, "maxLength": 40},
                     "dias": {"type": "integer", "minimum": 1, "maximum": 3650, "description": "Los últimos."},
                     "desde_dia": con_descripcion(DIA, "AAAA-MM-DD"), "hasta_dia": DIA},
        entrada={"version_contrato": 1, "texto": "{texto}", "favorita": "{favorita}", "etiqueta": "{etiqueta}", "dias": "{dias}", "desde": "{desde_dia}",
                 "hasta": "{hasta_dia}", "por_significado": "{por_significado}",
                 # Por palabras, lo que las lleva; por significado todo se parece algo, y solo interesa lo primero.
                 "limite": segun("por_significado", si=20, no=100)},
        vista=Vista({"guardados_en_total": "total", "sin_resumir": "pendientes", "nota": "aviso"}, "guardados", {
            "autor": "autor", "guardado": "guardado", "tema": "tema", "categorias": "categorias", "coleccion": "coleccion", "resumen": "resumen",
            "favorita": "favorita", "etiquetas": "etiquetas", "apunte_de_la_persona": "nota", "texto": "texto", "nombra": "nombra.0.nombre", "enlace_de_lo_que_nombra": "nombra.0.enlace",
            "enlace": "enlace", "parecido": "parecido"}, recorte=300, ajeno=True)),
    consulta(
        INTERNET, "x_descubrir_ver", textos("Consultar las novedades de lo que te interesa", "Check news on what interests you",
                                        "查询你感兴趣内容的新动态"),
        "Repositorios, modelos, artículos y noticias nuevos de lo que interesa a la persona, según lo que guarda de X.",
        "x-descubrir ver --json-stdin", dueno="descubrir_x", entrada={"version_contrato": 1},
        vista=Vista({"encendido": "activo", "buscado": "actualizado", "sin_respuesta": "sin_respuesta"}, "hallazgos", {
            "que_es": "clase", "titulo": "titulo", "descripcion": "descripcion", "interes": "interes", "fecha": "fecha", "enlace": "enlace",
            "estrellas": "datos.estrellas", "descargas": "datos.descargas", "puntos": "datos.puntos", "sin_ver": "nuevo", "decision": "decision"},
            recorte=280, ajeno=True)),
    accion(
        INTERNET, "x_guardado_anotar", textos("Marcar y etiquetar lo guardado de X", "Mark and tag what you saved from X", "标记和添加标签：从 X 保存的内容"),
        "Marca como favoritas publicaciones guardadas de X, les pone etiquetas o les apunta una nota. Solo cambia lo que se da.",
        "x-guardados anotar", dueno="guardados_x", argumentos=("--json-stdin",),
        propiedades={"enlaces": {"type": "array", "minItems": 1, "maxItems": 50, "items": {"type": "string", "maxLength": 200},
                                 "description": "Los de x_guardados_ver."},
                     "favorita": {"type": "boolean"},
                     "etiquetas": {"type": "array", "maxItems": 20, "items": {"type": "string", "maxLength": 40},
                                   "description": "Todas las que quedan: sustituyen a las que hay."},
                     "nota": {"type": "string", "maxLength": 4000, "description": "Sustituye a la que hay; vacía, la quita."}},
        requeridas=("enlaces",),
        entrada={"version_contrato": 1, "enlaces": "{enlaces}", "favorita": "{favorita}", "etiquetas": "{etiquetas}", "nota": "{nota}"},
        # Lo de antes, para poder volver a ponerlo.
        vista=Vista({"cambiadas": "cambiadas"}, "publicaciones", {
            "enlace": "enlace", "favorita": "favorita", "etiquetas": "etiquetas", "etiquetas_antes": "antes.etiquetas",
            "nota_antes": "antes.nota"}, recorte=4000, ajeno=True),
        reversibilidad="condicional", auditoria={"tipo": "x_guardado_anotar"}),
    accion(
        INTERNET, "x_categoria_guardar", textos("Ordenar lo guardado de X", "Organize what you saved from X", "整理从 X 保存的内容"),
        "Crea una categoría de lo guardado de X, que se llena sola con lo que cumpla una pista, o añade a la que hay.",
        "x-guardados categoria", dueno="guardados_x", argumentos=("--json-stdin",),
        propiedades={"nombre": {"type": "string", "minLength": 1, "maxLength": 40},
                     "pistas": {"type": "array", "maxItems": 20, "items": {"type": "string", "maxLength": 120},
                                "description": "Palabra, enlace, @autor o «blood + anomaly» (las dos)."},
                     "enlaces": {"type": "array", "maxItems": 50, "items": {"type": "string", "maxLength": 200},
                                 "description": "Publicaciones que van en ella."}},
        requeridas=("nombre",),
        entrada={"version_contrato": 1, "nombre": "{nombre}", "pistas": "{pistas}", "enlaces": "{enlaces}"},
        vista=Vista({"categoria": "categoria", "pistas": "pistas", "publicaciones": "coincidencias", "nueva": "nueva"}),
        reversibilidad="condicional", auditoria={"tipo": "x_categoria_guardar"}),
    accion(
        INTERNET, "internet_buscar", textos("Buscar en Internet", "Search the web", "搜索网络"),
        "Busca páginas en Internet para responder con algo reciente que no sabe Brida. No busca modelos.",
        "busqueda-web", dueno="busqueda_web", argumentos=("--json-stdin",),
        propiedades={"texto": {"type": "string", "minLength": 1, "maxLength": 400,
                               "description": "Solo la pregunta, sin nada de la persona."}},
        requeridas=("texto",), entrada={"version_contrato": 1, "operacion": "buscar", "consulta": "{texto}"},
        vista=Vista(lista="resultados", campos={"titulo": "titulo", "enlace": "url", "fecha": "fecha",
                                                "texto": "fragmento"}, recorte=300, ajeno=True),
        # Apagada no se pregunta nada: se dice dónde se enciende.
        preparar=Preparacion(("--json-stdin",), Vista({"impedimento": "impedimento", "buscadores": "buscadores"}),
                             huella=None, entrada={"version_contrato": 1, "operacion": "estado", "consulta": "{texto}"}),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("«{texto}»", "«{texto}»", "«{texto}»"),
            efecto=textos("Envía ese texto, y nada más, para buscarlo en Internet. Puede llegar a {previa.buscadores}. Si "
                          "cuentan poco, abre las primeras páginas encontradas.",
                          "Sends that text, and nothing else, to search the web. It may reach {previa.buscadores}. If they "
                          "say little, it opens the first pages found.",
                          "仅发送该文本以搜索网络，可能发送到 {previa.buscadores}。如果返回的内容太少，会打开排在最前面的网页。")),
        auditoria={"tipo": "internet_buscar"}),
    accion(
        INTERNET, "internet_leer", textos("Leer una página web", "Read a web page", "阅读网页"),
        "Lee la página web de una dirección: qué pone y sus enlaces.",
        "busqueda-web", dueno="busqueda_web", argumentos=("--json-stdin",),
        propiedades={"direccion": {"type": "string", "minLength": 10, "maxLength": 1000, "pattern": "^https?://[^ ]+$"},
                     "busca": {"type": "string", "maxLength": 200},
                     "desde": ARGUMENTOS_LISTA["desde"]},
        requeridas=("direccion",),
        # Sin el permiso de la preparación solo se sigue leyendo lo que ya se abrió con él.
        entrada={"version_contrato": 1, "operacion": "leer", "direccion": "{direccion}", "busca": "{busca}",
                 "con_permiso": "{preparado.sale_a}"},
        vista=Vista({"titulo": "titulo", "direccion": "direccion", "caracteres": "caracteres"}, texto="texto", ajeno=True),
        preparar=Preparacion(("--json-stdin",), Vista({"impedimento": "impedimento", "sale_a": "sale_a"}), huella=None,
                             entrada={"version_contrato": 1, "operacion": "comprobar", "direccion": "{direccion}"}),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", solo_con="sale_a", objeto=textos("«{direccion}»", "«{direccion}»", "«{direccion}»"),
            efecto=textos("Abre esa dirección desde este Mac, sin intermediarios, y lee su texto. {previa.sale_a} verá la "
                          "dirección IP de tu conexión.",
                          "Opens that address from this Mac, with no go-between, and reads its text. {previa.sale_a} will see "
                          "your connection’s IP address.",
                          "从这台 Mac 直接打开该地址并读取其文本。{previa.sale_a} 会看到你连接的 IP 地址。")),
        auditoria={"tipo": "internet_leer"}),
    consulta(
        DOCUMENTOS, "colecciones_ver", textos("Consultar tus colecciones", "Check your collections", "查询你的合集"),
        "Las colecciones de documentos de la persona, con su id.", "documentos listar --json", dueno="documentos",
        vista=Vista(lista="colecciones", campos={
            "id": "id", "nombre": "nombre", "estado": "estado", "archivos": "archivos.indexados",
            "carpetas": "rutas", "paginas": "urls", "actualizada": "actualizado.fecha()"})),
    consulta(
        DOCUMENTOS, "coleccion_buscar", textos("Buscar en tus documentos", "Search your documents", "搜索你的文档"),
        "Busca una respuesta en los documentos de una colección: da los fragmentos y su archivo y página.",
        "documentos consultar", dueno="documentos", plazo_s=300, propiedades={**_COLECCION, "texto": _TEXTO},
        requeridas=("coleccion", "texto"), argumentos=("{coleccion}", "--json-stdin"),
        entrada={"consulta": "{texto}", "k": 20},
        vista=Vista({"coleccion": "coleccion.nombre"}, "resultados", {
            "archivo": "archivo", "enlace": "url", "pagina": "pagina", "linea": "linea", "texto": "fragmento",
            "parecido": "puntuacion"}, recorte=600, ajeno=True)),
    consulta(
        DOCUMENTOS, "coleccion_ver", textos("Consultar una colección", "Check a collection", "查询一个合集"),
        "Cómo va una colección y qué archivos no se pudieron leer.", "documentos estado", dueno="documentos",
        propiedades=_COLECCION, requeridas=("coleccion",), argumentos=("{coleccion}", "--json"),
        vista=Vista({"nombre": "coleccion.nombre", "estado": "coleccion.estado", "hechos": "progreso.hechos",
                     "de": "progreso.total", "archivos": "archivos.indexados", "se_revisa": "coleccion.vigilancia.activa"},
                    "errores", {"archivo": "ruta", "motivo": "mensaje"})),
    accion(
        DOCUMENTOS, "coleccion_crear", textos("Crear una colección", "Create a collection", "创建合集"),
        "Prepara un documento o una carpeta de este Mac para poder preguntarle.",
        "documentos crear --json-stdin", dueno="documentos", progreso="segundo_plano", plazo_s=120,
        propiedades={"ruta": _CARPETA, "nombre": _NOMBRE,
                     "vigilar": {"type": "boolean", "default": False, "description": "Ponerla al día sola."}},
        requeridas=("ruta",),
        entrada={"rutas": ["{ruta}"], "nombre": "{nombre}", "solo_visibles": True,
                 "vigilancia": {"activa": "{vigilar}"}},
        vista=_VISTA_COLECCION, auditoria={"tipo": "coleccion_crear"}),
    accion(
        DOCUMENTOS, "coleccion_crear_de_web",
        textos("Crear una colección de una página", "Create a collection from a page", "从网页创建合集"),
        "Baja una página de Internet y la prepara para poder preguntarle.",
        "documentos crear --json-stdin", dueno="documentos", progreso="segundo_plano", plazo_s=120,
        propiedades={"direccion": {"type": "string", "minLength": 10, "maxLength": 1000, "pattern": "^https?://[^ ]+$"},
                     "nombre": _NOMBRE},
        requeridas=("direccion",), entrada={"urls": ["{direccion}"], "nombre": "{nombre}"}, vista=_VISTA_COLECCION,
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("«{direccion}»", "«{direccion}»", "«{direccion}»"),
            efecto=textos("Abre esa dirección desde este Mac y guarda su texto en una colección.",
                          "Opens that address from this Mac and saves its text in a collection.",
                          "从这台 Mac 打开该地址，并将其文本保存到合集中。")),
        auditoria={"tipo": "coleccion_crear_de_web"}),
    accion(
        DOCUMENTOS, "coleccion_revisar", textos("Poner al día una colección", "Refresh a collection", "更新合集"),
        "Pone al día una colección con los cambios de sus carpetas, si es de las que se revisan solas.",
        "documentos vigilar", dueno="documentos", progreso="segundo_plano", plazo_s=120, propiedades=_COLECCION, requeridas=("coleccion",),
        argumentos=("{coleccion}", "--json"),
        vista=Vista(lista="colecciones", campos={
            "estado": "estado", "nuevos": "altas", "cambiados": "cambios", "quitados": "bajas", "faltan": "faltan",
            "trabajo": "trabajo_id"}),
        auditoria={"tipo": "coleccion_revisar", "coleccion": "{coleccion}"}),
    accion(
        DOCUMENTOS, "coleccion_borrar", textos("Borrar una colección", "Delete a collection", "删除合集"),
        "Borra una colección; los documentos originales se quedan.", "documentos", dueno="documentos",
        reversibilidad="no", propiedades=_COLECCION, requeridas=("coleccion",),
        argumentos=("borrar", "{coleccion}", "--json"), vista=Vista({"borrada": "eliminado"}),
        preparar=Preparacion(("estado", "{coleccion}", "--json"),
                             Vista({"nombre": "coleccion.nombre", "archivos": "archivos.indexados"}), huella=None),
        aprobacion=Aprobacion(
            motivo="destruye",
            objeto=textos("Colección «{coleccion}»", "Collection «{coleccion}»", "合集«{coleccion}»"),
            efecto=textos("Borra «{previa.nombre}», con {previa.archivos} archivos preparados. "
                          "Los documentos originales no se tocan.",
                          "Deletes «{previa.nombre}», with {previa.archivos} prepared files. "
                          "The original documents aren’t touched.",
                          "删除«{previa.nombre}»及其 {previa.archivos} 个已处理文件。原始文档不受影响。")),
        auditoria={"tipo": "coleccion_borrar", "coleccion": "{coleccion}"}),
    consulta(
        GALERIA, "indice_ver", textos("Consultar el índice de búsqueda", "Check the search index", "查询搜索索引"),
        "Si la búsqueda en la Galería está al día, y de cuándo es.", "artefactos estado --json",
        dueno="artefactos_busqueda", vista=Vista({
            "estado": "estado_indice", "actualizado": "actualizado.fecha()", "archivos": "archivos.total",
            "buscables": "archivos.indexados", "con_error": "archivos.con_error", "trabajando": "trabajando",
            "espera": "aplazado_ram.motivo"})),
    consulta(
        GALERIA, "indice_carpetas_ver",
        textos("Consultar las carpetas del índice", "Check the index folders", "查询索引文件夹"),
        "De qué carpetas salen las imágenes, vídeos y sonidos en que se busca.", "artefactos raices listar --json",
        dueno="artefactos_busqueda", vista=_VISTA_CARPETAS),
    accion(
        GALERIA, "indice_actualizar", textos("Actualizar el índice de búsqueda", "Update the search index", "更新搜索索引"),
        "Prepara lo nuevo de la Galería y de esas carpetas para poder buscarlo.", "artefactos indexar --json-stdin",
        dueno="artefactos_busqueda", progreso="segundo_plano", entrada={}, vista=Vista({"trabajo": "job_id"}),
        auditoria={"tipo": "indice_actualizar"}),
    accion(
        GALERIA, "indice_carpeta_anadir", textos("Añadir una carpeta al índice", "Add a folder to the index", "将文件夹加入索引"),
        "Incluye las imágenes, vídeos y sonidos de otra carpeta en la búsqueda.",
        "artefactos raices añadir --json-stdin", dueno="artefactos_busqueda", propiedades={"carpeta": _CARPETA},
        requeridas=("carpeta",), entrada={"ruta": "{carpeta}"}, vista=_VISTA_CARPETAS,
        auditoria={"tipo": "indice_carpeta_anadir"}),
    accion(
        GALERIA, "indice_carpeta_quitar", textos("Quitar una carpeta del índice", "Remove a folder from the index", "从索引中移除文件夹"),
        "Deja de buscar en una carpeta; sus archivos se quedan.", "artefactos raices quitar --json-stdin",
        dueno="artefactos_busqueda", propiedades={"carpeta": _CARPETA}, requeridas=("carpeta",),
        entrada={"ruta": "{carpeta}"}, vista=_VISTA_CARPETAS, auditoria={"tipo": "indice_carpeta_quitar"}),
    accion(
        GALERIA, "indice_borrar", textos("Borrar el índice de búsqueda", "Delete the search index", "删除搜索索引"),
        "Borra entero el índice de búsqueda; las imágenes y los demás archivos se quedan.", "artefactos",
        dueno="artefactos_busqueda", argumentos=("borrar", "--json"), vista=Vista({"borrado": "eliminado"}),
        preparar=Preparacion(("estado", "--json"), Vista({"archivos": "archivos.total"}), huella=None),
        aprobacion=Aprobacion(
            motivo="destruye", objeto=textos("Índice de búsqueda", "Search index", "搜索索引"),
            efecto=textos("Olvida los {previa.archivos} archivos preparados para buscar. Los archivos se quedan; "
                          "volver a prepararlos lleva un rato.",
                          "Forgets the {previa.archivos} files prepared for search. The files stay; "
                          "preparing them again takes a while.",
                          "清除 {previa.archivos} 个已为搜索处理的文件记录。文件会保留；重新处理需要一些时间。")),
        auditoria={"tipo": "indice_borrar"}),
)
