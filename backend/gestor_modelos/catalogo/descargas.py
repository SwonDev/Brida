"""Descargas: qué modelos convienen a este Mac, bajarlos con su licencia, y por dónde y a qué ritmo bajan."""
from __future__ import annotations

from .. import navegador_licencias
from ..autoaprovision_catalogo import CAPACIDADES
from .contrato import (IDENTIFICADOR, Aprobacion, Ejecucion, Operacion, Preparacion, Vista, accion, con_descripcion,
                       consulta, objeto, salida, segun, textos, tras_lo_privado)
from .modelos import VISTA_TRABAJO

AREA, BUSCAR, INICIO = "descargas", "buscar", "inicio"
_RECURSO = "^(?:%s|%s)$" % tuple(patron.pattern.removeprefix("^").removesuffix("$") for patron in (
    navegador_licencias.RECURSO_HF, navegador_licencias.RECURSO_CIVITAI))
_ORIGEN = {"type": "string", "enum": ["hf", "civitai"], "default": "hf"}
DESCARGA = {
    "recurso": {"type": "string", "minLength": 1, "maxLength": 193, "pattern": _RECURSO,
                "description": "«autor/modelo» en Hugging Face o el número de versión en Civitai."},
    "origen": _ORIGEN,
}
_DESCARGA_ID = con_descripcion(IDENTIFICADOR, "El id de descargas_ver.")
_PEDIDO = segun("origen", {"hf": {"origen": "hf", "repo": "{recurso}"},
                           "civitai": {"origen": "civitai", "version": "{recurso}"}})
_VISTA_PLAN = Vista(
    {"bytes": "destino.bytes_necesarios", "libre_bytes": "destino.bytes_disponibles", "motor": "motor.id",
     "licencia": "licencia_hf.id", "cabe_ahora": "compatibilidad.cabe_ahora", "motivo": "compatibilidad.motivo",
     "memoria_gib": "compatibilidad.memoria_gib", "contexto": "compatibilidad.contexto"},
    "archivos", {"archivo": "nombre", "bytes": "bytes", "cuantizacion": "cuantizacion"})
_VISTA_DESCARGAS = Vista({
    "servidor": "ajustes.hf_endpoint", "recibe_la_cuenta": "ajustes.espejo_confiable",
    "limite_mib_s": "ajustes.descarga_limite_mib_s", "proxy_http": "ajustes.proxy_http",
    "proxy_https": "ajustes.proxy_https", "proxy_http_con_cuenta": "ajustes.proxy_http_credencial",
    "proxy_https_con_cuenta": "ajustes.proxy_https_credencial"})
_VISTA_PUESTA = Vista({"estado": "estado"}, "capacidades", {
    "uso": "id", "modelo": "modelo", "estado": "estado", "motivo": "motivo", "hechos_bytes": "hechos_bytes",
    "total_bytes": "total_bytes"})
_LEER_DESCARGAS = Preparacion(("--json",), _VISTA_DESCARGAS, huella=None)
_VIAS = {"servidor": "hf_endpoint", "proxy_http": "proxy_http", "proxy_https": "proxy_https"}
_VIA = {"type": "string", "enum": list(_VIAS), "description": "«servidor», de donde bajan; proxy, por donde pasan."}
_NOMBRES_VIA = {
    "servidor": textos("El servidor de modelos", "The model server", "模型服务器"),
    "proxy_http": textos("El proxy HTTP", "The HTTP proxy", "HTTP 代理"),
    "proxy_https": textos("El proxy HTTPS", "The HTTPS proxy", "HTTPS 代理"),
}

OPERACIONES = (
    consulta(
        BUSCAR, "modelos_recomendados", textos("Consultar los modelos recomendados", "Check recommended models",
                                             "查询推荐模型"),
        "Recomienda modelos sin instalar que encajan en este Mac, o enseña los del catálogo de Brida o LoRAs de Civitai.",
        "", dueno="recomendaciones",
        propiedades={"que": {"type": "string", "enum": ["para_este_mac", "catalogo", "loras"],
                             "default": "para_este_mac"}},
        argumentos=(segun("que", {"para_este_mac": ["recomendaciones"], "catalogo": ["catalogo-recomendados"],
                                  "loras": ["recomendaciones"]}), "--json"),
        vista=segun("que", {
            "para_este_mac": Vista(lista="candidatos", campos={
                "recurso": "repo", "motor": "motor", "bytes": "bytes", "contexto": "contexto",
                "memoria_gib": "memoria_gib", "por_segundo": "tok_s", "licencia": "licencia", "motivo": "motivo"}),
            "catalogo": Vista(lista="modelos", campos={
                "id": "id", "nombre": "nombre", "estado": "estado", "recurso": "repositorio", "motor": "motor",
                "licencia": "licencia"}),
            "loras": Vista({"mirado": "radar_loras.capturado", "estado": "radar_loras.estado"}, "radar_loras.items", {
                "recurso": "revision", "nombre": "nombre", "para": "base_models", "bytes": "bytes_total",
                "descargas": "descargas"}, ajeno=True)})),
    consulta(
        BUSCAR, "modelo_variantes", textos("Consultar las variantes de un modelo", "Check a model's variants",
                                         "查询模型的变体"),
        "Qué cuantizaciones ofrece un modelo del catálogo de Brida y cuál conviene aquí.",
        "magnitude-preflight", dueno="catalogo_magnitude", plazo_s=60, argumentos=("{modelo}", "--json"),
        propiedades={"modelo": con_descripcion(IDENTIFICADOR, "El id del catálogo.")}, requeridas=("modelo",),
        vista=Vista({"estado": "estado", "recurso": "repositorio", "elegida": "variante_elegida",
                     "detalle": "detalle"}, "cuantizaciones", {"variante": "=", "nombre": "nombre", "bytes": "bytes"})),
    consulta(
        AREA, "descarga_planear", textos("Preparar una descarga", "Plan a download", "规划下载"),
        "Mira en Internet qué bajaría un modelo, cuánto ocupa, si cabe y con qué motor; no descarga nada.",
        "planificar", dueno="descargas", plazo_s=120, propiedades=DESCARGA, requeridas=("recurso",),
        argumentos=({"json": _PEDIDO}, "--json"), vista=_VISTA_PLAN, aprobacion=tras_lo_privado("recurso")),
    accion(
        AREA, "modelo_descargar", textos("Descargar un modelo", "Download a model", "下载模型"),
        "Descarga e instala un modelo de Hugging Face o Civitai. Su avance se ve en trabajo_ver.",
        "", dueno="ejecutar_plan", progreso="segundo_plano", propiedades=DESCARGA, requeridas=("recurso",),
        argumentos=("plan", "ejecutar", "{preparado.plan_id}", "--json"), entrada={"confirmacion": "{confirmacion}"},
        vista=VISTA_TRABAJO, plazo_s=60, reversibilidad="condicional",
        preparar=Preparacion(("planificar", {"json": _PEDIDO}, "--json"), _VISTA_PLAN, huella="huella",
                             accion="plan.ejecutar", plazo_s=120, tras_privado=("recurso", "descarga_planear")),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("«{recurso}»", "«{recurso}»", "«{recurso}»"),
            efecto=textos("Descarga {previa.bytes} de Internet y deja el modelo instalado. Licencia: {previa.licencia}.",
                          "Downloads {previa.bytes} from the Internet and installs the model. License: "
                          "{previa.licencia}.",
                          "从互联网下载 {previa.bytes} 并安装模型。许可证：{previa.licencia}。")),
        auditoria={"tipo": "descarga", "origen": "{origen}", "recurso": "{recurso}"}),
    accion(
        AREA, "descarga_pausar", textos("Pausar o reanudar una descarga", "Pause or resume a download",
                                        "暂停或继续下载"),
        "Pausa o continúa una. Atascada, se reintenta con problema_descargar, en reparar.", "trabajo", dueno="descargas",
        propiedades={"descarga": _DESCARGA_ID, "pausar": {"type": "boolean"}}, requeridas=("descarga", "pausar"),
        argumentos=(segun("pausar", si=["pausar"], no=["reanudar"]), "{descarga}", "--json"),
        vista=Vista({"estado": "estado", "mensaje": "mensaje"}),
        auditoria={"tipo": "pausar_descarga", "descarga": "{descarga}", "pausar": "{pausar}"}),
    accion(
        AREA, "descarga_cancelar", textos("Cancelar una descarga", "Cancel a download", "取消下载"),
        "Cancela una descarga en curso; lo bajado vale al repetirla.", "",
        dueno="descargas", propiedades={"descarga": _DESCARGA_ID}, requeridas=("descarga",),
        argumentos=("cancelar-descarga", "{descarga}"), resultado="texto", vista=Vista({"mensaje": "lineas.0"}),
        # «La que se quedó a medias» no siempre es la que está bajando: la persona ve cuál se va a cancelar.
        preparar=Preparacion(("descargas",), elemento=("lista", "id", "descarga"), huella=None, vista=Vista({
            "nombre": "elemento.nombre.nombre()", "hechos_bytes": "elemento.bytes_hechos", "bytes": "elemento.bytes_total"})),
        aprobacion=Aprobacion(
            motivo="consentimiento", objeto=textos("Descarga de un modelo", "Model download", "模型下载"),
            efecto=textos("Se cancela la descarga de {previa.nombre}: lleva {previa.hechos_bytes} de {previa.bytes}. Lo que ya ha "
                          "bajado vale si la repites.",
                          "Cancels the download of {previa.nombre}: {previa.hechos_bytes} of {previa.bytes} so far. What is already "
                          "downloaded is used if you repeat it.",
                          "将取消 {previa.nombre} 的下载：已下载 {previa.hechos_bytes}，共 {previa.bytes}。再次下载时会使用已下载的部分。")),
        auditoria={"tipo": "cancelar_descarga", "descarga": "{descarga}"}),
    accion(
        AREA, "descarga_quitar", textos("Quitar una descarga de la lista", "Remove a download from the list",
                                        "从列表中移除下载"),
        "Quita de la lista una que falló o acabó, no sus archivos.", "trabajo", dueno="descargas",
        propiedades={"descarga": _DESCARGA_ID}, requeridas=("descarga",), argumentos=("quitar", "{descarga}", "--json"),
        vista=Vista({"estado": "estado", "mensaje": "mensaje"}),
        auditoria={"tipo": "quitar_descarga", "descarga": "{descarga}"}),
    consulta(
        INICIO, "puesta_en_marcha_planear", textos("Consultar qué falta para un uso", "Check what a use needs",
                                                 "查询某项用途还缺什么"),
        "Qué modelo y qué motor faltan para conversar, ver o crear imágenes, vídeo, voz, música o 3D, y cuánto bajan. "
        "Lo instala la persona en Inicio › Puesta en marcha.",
        "autoaprovision", dueno="puesta_en_marcha", plazo_s=60, requeridas=("uso",),
        propiedades={"uso": {"type": "string", "enum": list(CAPACIDADES)}},
        argumentos=("plan", "--json", "--capacidades", "{uso}"),
        vista=Vista({"estado": "estado", "descarga_bytes": "descarga_bytes", "cabe": "cabe"}, "capacidades", {
            "uso": "id", "estado": "estado", "modelo": "modelo", "memoria_minima_gib": "memoria_minima_gib"})),
    consulta(
        INICIO, "puesta_en_marcha_ver", textos("Consultar la puesta en marcha", "Check setup progress", "查询初始设置进度"),
        "Cómo va la instalación de lo que la persona eligió al empezar y qué detiene a cada cosa.",
        "autoaprovision estado --json", dueno="puesta_en_marcha", vista=_VISTA_PUESTA),
    accion(
        INICIO, "puesta_en_marcha_continuar", textos("Reintentar la puesta en marcha", "Retry setup", "重试初始设置"),
        "Sigue con la puesta en marcha y reintenta lo que falló.", "autoaprovision continuar --json",
        dueno="puesta_en_marcha", progreso="segundo_plano", vista=_VISTA_PUESTA,
        auditoria={"tipo": "puesta_en_marcha_continuar"}),
    accion(
        INICIO, "puesta_en_marcha_parar", textos("Quitar lo que falta por instalar", "Remove what is left to install",
                                               "移除未完成的安装"),
        "Cancela la puesta en marcha, la instalación de lo elegido al empezar, y borra lo que tenía a medias. Otra descarga, no.",
        "autoaprovision parar --json", dueno="puesta_en_marcha", plazo_s=60, reversibilidad="no",
        vista=_VISTA_PUESTA,
        aprobacion=Aprobacion(
            motivo="destruye", objeto=textos("Puesta en marcha", "Setup", "初始设置"),
            efecto=textos("Se cancela la instalación de lo que elegiste al empezar y se borra lo que llevaba descargado. Para "
                          "tenerlo habrá que bajarlo desde el principio.",
                          "Cancels installing what you chose at the start and deletes what it had downloaded. To get it, it will "
                          "have to be downloaded from scratch.",
                          "将取消安装你最初选择的内容，并删除已下载的部分。之后需要从头下载。")),
        auditoria={"tipo": "puesta_en_marcha_parar"}),
    Operacion(
        id="licencia_preparar",
        titulos=textos("Consultar la licencia de un modelo", "View a model's license", "查看模型的许可证"),
        descripcion="Abre la página donde se lee y acepta la licencia de un modelo.",
        entrada=objeto({
            "proveedor": {"type": "string", "enum": ["huggingface", "civitai"]},
            "recurso": {"type": "string", "minLength": 1, "maxLength": 193, "pattern": _RECURSO,
                        "description": "«autor/modelo» o, en Civitai, su número."},
        }, ("proveedor", "recurso")),
        salida=salida(objeto({"proveedor": {"type": "string"}, "recurso": {"type": "string"},
                              "url": {"type": "string"}}, ("proveedor", "recurso", "url"))),
        riesgo="navegacion", progreso="inmediato", reversibilidad="si",
        propietario="backend.navegador_licencias", area=AREA, errores=("entrada", "destino", "ejecucion"),
        orden_cli=("modelos-control", "navegador-licencias", "abrir"),
        ejecucion=Ejecucion(("{proveedor}", "{recurso}", "--json")), aprobacion=tras_lo_privado("recurso")),
    consulta(
        AREA, "descargas_ajustes_ver", textos("Consultar los ajustes de descarga", "Check download settings",
                                              "查询下载设置"),
        "Velocidad máxima, servidor y proxy de descarga.",
        "descargas-ajustes --json", dueno="descargas", vista=_VISTA_DESCARGAS),
    accion(
        AREA, "descargas_limite", textos("Limitar la velocidad de descarga", "Limit download speed", "限制下载速度"),
        "Limita los MB por segundo de las descargas; 0 lo quita.", "descargas-ajustes", dueno="descargas",
        propiedades={"mib_s": {"type": "integer", "minimum": 0, "maximum": 1024}}, requeridas=("mib_s",),
        argumentos=("--json-stdin",), entrada={"descarga_limite_mib_s": "{mib_s}"}, vista=_VISTA_DESCARGAS,
        preparar=_LEER_DESCARGAS, auditoria={"tipo": "descargas_limite", "mib_s": "{mib_s}"}),
    accion(
        AREA, "descargas_servidor", textos("Cambiar el servidor o el proxy de descarga",
                                           "Change the download server or proxy", "更改下载服务器或代理"),
        "Hace que las descargas pasen por otro servidor o por un proxy sin cuenta. Con contraseña, la pone "
        "la persona en Ajustes.",
        "descargas-ajustes", dueno="descargas", reversibilidad="condicional",
        propiedades={"via": _VIA,
                     "url": {"type": "string", "maxLength": 200, "pattern": r"^https?://[A-Za-z0-9.-]+(?::[0-9]{1,5})?$",
                             "description": "Con http:// o https://, sin usuario ni ruta."}},
        requeridas=("via", "url"), argumentos=("--json-stdin",),
        entrada=segun("via", {via: {campo: "{url}"} for via, campo in _VIAS.items()}),
        vista=_VISTA_DESCARGAS, preparar=_LEER_DESCARGAS,
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Descargas de Brida", "Brida downloads", "Brida 下载"),
            efecto=textos("{via} pasa a ser «{url}». Por ahí irán las descargas y lo que pidas a Internet.",
                          "{via} becomes «{url}». Downloads and Internet requests will go through it.",
                          "{via}将改为«{url}»。下载和互联网请求都会经过它。"),
            etiquetas={"via": _NOMBRES_VIA}),
        auditoria={"tipo": "descargas_servidor", "via": "{via}"}),
    accion(
        AREA, "descargas_directas", textos("Quitar el servidor o el proxy de descarga",
                                           "Remove the download server or proxy", "移除下载服务器或代理"),
        "Quita el proxy, o vuelve a descargar de huggingface.co.", "descargas-ajustes", dueno="descargas",
        reversibilidad="condicional", propiedades={"via": con_descripcion(
            _VIA, "servidor: el propio; proxy_http y proxy_https: ese proxy, si lo piden.")},
        requeridas=("via",), argumentos=("--json-stdin",),
        entrada=segun("via", {"servidor": {"hf_endpoint": "https://huggingface.co"},
                              "proxy_http": {"proxy_http": ""}, "proxy_https": {"proxy_https": ""}}),
        vista=_VISTA_DESCARGAS, preparar=_LEER_DESCARGAS,
        aprobacion=Aprobacion(
            motivo="sale_del_mac", salvo={"via": ("servidor",)}, etiquetas={"via": _NOMBRES_VIA},
            objeto=textos("Descargas de Brida", "Brida downloads", "Brida 下载"),
            efecto=textos("{via} deja de usarse: Brida se conectará a Internet directamente. Si tenía usuario y "
                          "contraseña, se borran.",
                          "{via} will no longer be used: Brida will connect to the Internet directly. If it had a user "
                          "name and password, they are deleted.",
                          "不再使用{via}：Brida 将直接连接互联网。如果其中有用户名和密码，也会被删除。")),
        auditoria={"tipo": "descargas_directas", "via": "{via}"}),
    accion(
        AREA, "descargas_cuenta", textos("Enviar tu cuenta al servidor de descargas",
                                         "Send your account to the download server", "向下载服务器发送你的账户"),
        "Cambia si el servidor de descargas recibe la cuenta de Hugging Face.",
        "descargas-ajustes", dueno="descargas", propiedades={"enviar": {"type": "boolean"}}, requeridas=("enviar",),
        argumentos=("--json-stdin",),
        # El servidor va con el permiso: la cuenta solo llega al que leyó la persona. Retirarlo no depende de él.
        entrada=segun("enviar", no={"espejo_confiable": False},
                      si={"hf_endpoint": "{preparado.ajustes.hf_endpoint}", "espejo_confiable": True,
                          "confirmar_espejo": True}),
        vista=_VISTA_DESCARGAS, preparar=_LEER_DESCARGAS,
        aprobacion=Aprobacion(
            motivo="sale_del_mac", salvo={"enviar": (False,)},
            objeto=textos("Tu cuenta de Hugging Face", "Your Hugging Face account", "你的 Hugging Face 账户"),
            efecto=textos("Brida enviará la clave de tu cuenta a {previa.servidor} en cada descarga. Hazlo solo si "
                          "confías en ese servidor.",
                          "Brida will send your account key to {previa.servidor} with every download. Do this only if "
                          "you trust that server.",
                          "Brida 每次下载时都会将你的账户密钥发送到 {previa.servidor}。仅在你信任该服务器时才这样做。")),
        auditoria={"tipo": "descargas_cuenta", "enviar": "{enviar}"}),
)
