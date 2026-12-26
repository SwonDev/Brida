"""Lo que hace la propia app: las conexiones de los harnesses y las preferencias de Ajustes.

Vive en Swift, no en el backend. `brida-app` abre el ejecutable de la app sin ventana, así que el Asistente usa el
mismo código que Programas y Ajustes.
"""
from __future__ import annotations

from .contrato import MODELO, PROGRAMA, Aprobacion, Preparacion, Vista, accion, consulta, textos

HARNESSES, PREFERENCIAS = "harnesses", "preferencias"
_PROGRAMA = "brida-app"
_CAMBIO = Vista({"harness": "nombre", "archivo": "archivo", "modelo": "modelo", "antes": "modelo_anterior",
                 "antes_id": "modelo_anterior_id", "se_abre_con": "como_se_abre"})


def _cambiar(id: str, titulos: dict, descripcion: str, que: str, efecto: dict, *, motivo: str = "actua_en_otra_app",
             modelo: bool = True, exige_modelo: bool = False, reversibilidad: str = "si"):
    """Un cambio en un harness: se prepara, la persona ve qué archivo toca y se aplica justo eso."""
    pedido = {"accion": que, "harness": "{harness}", **({"modelo": "{modelo}"} if modelo else {})}
    borra = {} if modelo else {"borra": "carpeta_que_se_borra"}
    return accion(
        HARNESSES, id, titulos, descripcion, "harness", dueno="app", programa=_PROGRAMA, plazo_s=60,
        reversibilidad=reversibilidad,
        propiedades={"harness": PROGRAMA, **({"modelo": MODELO} if modelo else {})},
        requeridas=("harness", "modelo") if exige_modelo else ("harness",), argumentos=("aplicar", "--json-stdin"),
        entrada={**pedido, "huella": "{preparado.huella}"}, vista=_CAMBIO,
        preparar=Preparacion(("preparar", "--json-stdin"), Vista({**_CAMBIO.datos, **borra}), huella="huella",
                             entrada=pedido),
        aprobacion=Aprobacion(motivo=motivo, objeto=textos("«{harness}»", "«{harness}»", "«{harness}»"), efecto=efecto),
        auditoria={"tipo": id, "harness": "{harness}", **({"modelo": "{modelo}"} if modelo else {})})


OPERACIONES = (
    consulta(
        HARNESSES, "harnesses_ver", textos("Consultar los programas", "Check apps", "查询程序"),
        "Programas (harnesses) conectados a Brida: cuáles trabajan y con qué modelo.",
        "harnesses --json", dueno="estado_sistema",
        vista=Vista(lista="instancias", campos={
            "id": "id", "estado": "estado", "modelo": "modelo", "trabajando": "trabajando",
            "conexiones": "conexiones", "ultimo_modelo": "ultimo_modelo", "ultima_actividad": "ultima_actividad"})),
    consulta(
        HARNESSES, "harness_conexiones", textos("Consultar las conexiones de los programas",
                                                "Check app connections", "查询程序的连接"),
        "Qué programas (harnesses) se pueden conectar a Brida y qué lo impide; de los conectados, su modelo. Con "
        "`perfil_aparte`, el programa de siempre no cambia: solo usa ese modelo si se abre desde Programas. `modelo_propio` "
        "es el de Brida que ya usa por su cuenta. Con `perfil_cambiado`, su perfil ya no usa un modelo de Brida.",
        "harness ver --json", dueno="app", programa=_PROGRAMA,
        vista=Vista(lista="harnesses", campos={
            "id": "id", "nombre": "nombre", "conectado": "conectado", "modelo": "modelo", "modelo_id": "modelo_id",
            "lo_eligio_brida": "elegido_por_brida", "impedimento": "impedimento",
            "perfil_aparte": "perfil_aparte", "modelo_propio": "modelo_propio", "falta_modelo": "falta_modelo",
            "perfil_cambiado": "perfil_cambiado"})),
    accion(
        HARNESSES, "harness_abrir", textos("Abrir un programa", "Open an app", "打开程序"),
        "Abre OMP u otro programa preparado en el terminal elegido (preferencia `terminal`) y dice dónde; OMP puede abrirse "
        "dentro de Brida, en Trabajar. El modelo solo vale para OMP.",
        "harness", dueno="app", programa=_PROGRAMA, plazo_s=180, reversibilidad="no",
        propiedades={"harness": PROGRAMA, "modelo": MODELO},
        requeridas=("harness",), argumentos=("abrir", "--json-stdin"),
        entrada={"harness": "{harness}", "modelo": "{modelo}"},
        vista=Vista({"programa": "nombre", "modelo": "modelo", "resultado": "resultado"}),
        auditoria={"tipo": "harness_abrir", "harness": "{harness}", "modelo": "{modelo}"}),
    consulta(
        HARNESSES, "trabajar_ver", textos("Consultar las sesiones de Trabajar", "Check Work sessions", "查询“工作”会话"),
        "Qué sesiones hay en Trabajar, la sección donde un modelo trabaja con los archivos de una carpeta: su nombre, su carpeta, "
        "su modelo y qué están haciendo. Una `cerrada` se puede seguir donde estaba.",
        "trabajar ver --json", dueno="app", programa=_PROGRAMA,
        vista=Vista({"disponible": "disponible"}, lista="sesiones", campos={
            "nombre": "nombre", "carpeta": "carpeta", "modelo": "modelo", "estado": "estado"})),
    accion(
        HARNESSES, "trabajar_preparar", textos("Preparar un encargo en una carpeta", "Set up a request in a folder", "在文件夹中准备任务"),
        "Abre Trabajar con un encargo escrito sobre los archivos de una carpeta. No lo empieza: lo empieza la persona. Sin "
        "modelo o sin carpeta, los elige ella.",
        "trabajar", dueno="app", programa=_PROGRAMA, plazo_s=60,
        propiedades={
            "encargo": {"type": "string", "minLength": 1, "maxLength": 1200, "description": "Qué hay que hacer, con las palabras de la persona."},
            "carpeta": {"type": "string", "minLength": 1, "maxLength": 512, "pattern": "^[~/][^\\n]*$", "description": "Ruta completa o desde ~."},
            "modelo": MODELO},
        requeridas=("encargo",), argumentos=("abrir", "--json-stdin"),
        entrada={"encargo": "{encargo}", "carpeta": "{carpeta}", "modelo": "{modelo}"},
        vista=Vista({"modelo": "modelo", "carpeta": "carpeta", "resultado": "resultado"}),
        aprobacion=Aprobacion(
            motivo="consentimiento", objeto=textos("Trabajar", "Work", "工作"),
            efecto=textos("Abre Trabajar con esto escrito, sin empezarlo: «{encargo}»",
                          "Opens Work with this written, without starting it: «{encargo}»",
                          "打开“工作”并填入以下内容，但不会开始：«{encargo}»")),
        auditoria={"tipo": "trabajar_preparar"}),
    _cambiar(
        "harness_conectar", textos("Conectar un programa", "Connect an app", "连接程序"),
        "Conecta a Brida un programa instalado. Sin modelo, usa el que recomienda Brida.",
        "conectar",
        textos("Cambia {previa.archivo} para que {previa.harness} use {previa.modelo} con Brida. Brida guarda lo que "
               "había y se puede deshacer.",
               "Changes {previa.archivo} so that {previa.harness} uses {previa.modelo} through Brida. Brida keeps what "
               "was there and it can be undone.",
               "修改 {previa.archivo}，让 {previa.harness} 通过 Brida 使用 {previa.modelo}。Brida 会保留原有内容，可以撤销。")),
    _cambiar(
        "harness_modelo", textos("Cambiar el modelo de un programa", "Change an app's model", "更改程序的模型"),
        "Cambia el modelo que usa un programa ya conectado.", "cambiar_modelo",
        textos("Cambia {previa.archivo}: {previa.harness} pasa de {previa.antes} a {previa.modelo}. Se puede volver al "
               "de antes.",
               "Changes {previa.archivo}: {previa.harness} goes from {previa.antes} to {previa.modelo}. You can go "
               "back to the previous one.",
               "修改 {previa.archivo}：{previa.harness} 从 {previa.antes} 改为 {previa.modelo}。可以改回之前的模型。"),
        exige_modelo=True),
    _cambiar(
        "harness_desconectar", textos("Desconectar un programa", "Disconnect an app", "断开程序"),
        "Desconecta un programa de Brida y le devuelve los ajustes que tenía antes.", "desconectar",
        textos("Quita a Brida de {previa.archivo} y deja lo que {previa.harness} tenía antes. Carpeta que se borra, con "
               "las conversaciones guardadas en ella: {previa.borra}.",
               "Removes Brida from {previa.archivo} and restores what {previa.harness} had before. Folder that is "
               "deleted, with the conversations stored in it: {previa.borra}.",
               "从 {previa.archivo} 中移除 Brida，并恢复 {previa.harness} 之前的设置。将删除的文件夹（含其中保存的对话）：{previa.borra}。"),
        motivo="destruye", modelo=False, reversibilidad="condicional"),
    consulta(
        PREFERENCIAS, "preferencias_ver", textos("Consultar las preferencias de Brida", "Check Brida's preferences",
                                              "查询 Brida 的偏好设置"),
        "Qué valor tienen las preferencias de Ajustes (idioma, fondo, sonidos, avisos…), cuáles admiten y dónde se "
        "cambian las que decide la persona.",
        "preferencias ver --json", dueno="app", programa=_PROGRAMA,
        vista=Vista(lista="preferencias", campos={
            "id": "id", "nombre": "nombre", "valor": "valor", "admite": "valores", "efecto": "efecto",
            "donde": "donde_se_cambia"})),
    accion(
        PREFERENCIAS, "preferencia_cambiar", textos("Cambiar una preferencia de Brida", "Change a Brida preference",
                                                 "更改 Brida 的偏好设置"),
        "Cambia una preferencia de Ajustes: estilo (tema, cristal, iconos, letra), tamaño del texto, idioma, "
        "fondo, sonidos… Se puede deshacer.",
        "preferencias cambiar --json-stdin", dueno="app", programa=_PROGRAMA,
        propiedades={
            "preferencia": {"type": "string", "maxLength": 40, "pattern": "^[a-z][a-z_]*$",
                            "description": "Su id en preferencias_ver."},
            "valor": {"type": "string", "maxLength": 20, "pattern": "^[A-Za-z0-9][A-Za-z0-9-]*$",
                      "description": "Uno de los que admite."}},
        requeridas=("preferencia", "valor"), entrada={"preferencia": "{preferencia}", "valor": "{valor}"},
        vista=Vista({"nombre": "nombre", "antes": "antes", "ahora": "ahora", "efecto": "efecto"}),
        auditoria={"tipo": "preferencia", "preferencia": "{preferencia}", "valor": "{valor}"}),
    accion(
        "reparar", "modo_seguro_activar", textos("Activar el modo seguro", "Turn on safe mode", "启用安全模式"),
        "Pone Brida en modo seguro: no carga motores ni lanza trabajos, y el chat se detiene. Solo la persona lo quita, "
        "en Ajustes.",
        "preferencias activar-modo-seguro --json", dueno="app", programa=_PROGRAMA,
        vista=Vista({"nombre": "nombre", "antes": "antes", "ahora": "ahora", "efecto": "efecto"}),
        aprobacion=Aprobacion(
            motivo="consentimiento", objeto=textos("Modo seguro de Brida", "Brida’s safe mode", "Brida 的安全模式"),
            efecto=textos("El chat se detiene: el Asistente no podrá contestarte ni quitar este modo. Brida tampoco carga "
                          "motores ni lanza trabajos; las descargas siguen.\nPara volver, desactívalo tú en Ajustes › Modo "
                          "seguro.",
                          "Chat stops: the Assistant won’t be able to answer you or leave this mode. Brida won’t load "
                          "engines or launch jobs either; downloads continue.\nTo go back, turn it off yourself in "
                          "Settings › Safe mode.",
                          "聊天将停止：助手无法回复你，也无法退出此模式。Brida 也不会加载引擎或启动任务；下载会继续。\n"
                          "要恢复，请自行在“设置”›“安全模式”中关闭。")),
        auditoria={"tipo": "modo_seguro_activar"}),
)
