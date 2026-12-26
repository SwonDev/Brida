"""Lo que la barra de menús hace de un clic: vaciar la memoria, cerrar un servidor suelto, encender el de un modelo de
imagen, buscar o ignorar modelos detectados y actualizar todos los motores.

Cerrar lo que abrió otro programa y bajar programas de Internet lo aprueba la persona; el resto se deshace volviendo a
pedirlo.
"""
from __future__ import annotations

from .contrato import PLAZO_LARGO_S, REPOSITORIO, Aprobacion, Vista, accion, consulta, segun, textos

ARCHIVOS, MODELOS, MOTORES, SERVIDORES = "archivos", "modelos", "motores", "servidores"
_MENSAJE = Vista({"mensaje": "lineas.0"})
_IMAGEN = {"type": "string", "maxLength": 100, "pattern": r"^[A-Za-z0-9_](?:[._:]?[A-Za-z0-9_-])*$"}

OPERACIONES = (
    consulta(
        SERVIDORES, "procesos_sueltos_ver", textos("Consultar servidores sueltos", "Check stray servers", "查询零散的服务器"),
        "Programas que tienen un modelo en la memoria y no son modelos de Brida, con lo que ocupan ahora y su pid.",
        "estado-app --json",
        # Su línea de órdenes no se enseña: la escribió otro programa y puede llevar una clave o una ruta personal.
        dueno="modelos_control", vista=Vista(lista="otros_programas", campos={
            "pid": "pid", "programa": "programa", "modelo": "modelo", "ram_gib": "ram_gib", "puertos": "puertos",
            "lo_abrio_brida": "de_brida"})),
    accion(
        SERVIDORES, "proceso_cerrar", textos("Cerrar un servidor suelto", "Close a stray server", "关闭零散的服务器"),
        "Cierra un servidor de procesos_sueltos_ver. Un modelo de Brida se libera con modelo_liberar.", "cerrar",
        dueno="modelos_control", reversibilidad="no", resultado="texto", plazo_s=60, vista=_MENSAJE,
        propiedades={"pid": {"type": "integer", "minimum": 1, "maximum": 99_999_999}}, requeridas=("pid",),
        argumentos=("{pid}",),
        aprobacion=Aprobacion(
            motivo="actua_en_otra_app", objeto=textos("Proceso {pid}", "Process {pid}", "进程 {pid}"),
            efecto=textos("Cierra el servidor de modelos {pid}, que abrió otro programa. Si ese programa lo está usando, se corta "
                          "lo que esté haciendo.",
                          "Closes model server {pid}, which another program opened. If that program is using it, whatever it is "
                          "doing stops.",
                          "关闭由其他程序打开的模型服务器 {pid}。如果该程序正在使用它，正在进行的操作会中断。")),
        auditoria={"tipo": "cerrar_proceso", "pid": "{pid}"}),
    accion(
        MODELOS, "memoria_vaciar", textos("Vaciar la memoria", "Free all memory", "释放全部内存"),
        "Saca de la memoria todos los modelos a la vez y cierra los servidores sueltos. Para uno, modelo_liberar.",
        "liberar --todos", dueno="modelos_control", reversibilidad="condicional", resultado="texto",
        plazo_s=PLAZO_LARGO_S, vista=_MENSAJE,
        aprobacion=Aprobacion(
            motivo="actua_en_otra_app", objeto=textos("Toda la memoria", "All memory", "全部内存"),
            efecto=textos("Saca de la memoria todos los modelos, también los de imagen y el que te responde, y cierra los servidores "
                          "de modelos que abrieron otros programas. Se corta lo que estén haciendo. Los modelos siguen instalados.",
                          "Unloads every model, including image models and the one answering you, and closes the model servers other "
                          "programs opened. Whatever they are doing stops. The models stay installed.",
                          "将所有模型移出内存，包括图像模型和正在回答你的模型，并关闭其他程序打开的模型服务器。正在进行的操作会中断。模型仍保持安装。")),
        auditoria={"tipo": "vaciar_memoria"}),
    accion(
        MODELOS, "imagen_servidor", textos("Encender o apagar un modelo de imagen", "Turn an image model on or off",
                                           "启用或停用图像模型"),
        "Enciende o apaga el servidor propio de un modelo de imagen.", "imagen", dueno="imagen",
        resultado="texto", plazo_s=PLAZO_LARGO_S, vista=_MENSAJE,
        propiedades={"modelo": _IMAGEN, "encendido": {"type": "boolean"}}, requeridas=("modelo", "encendido"),
        argumentos=(segun("encendido", si=["cargar"], no=["descargar"]), "{modelo}"),
        auditoria={"tipo": "imagen_servidor", "modelo": "{modelo}", "encendido": "{encendido}"}),
    accion(
        ARCHIVOS, "modelos_sincronizar", textos("Buscar modelos nuevos en este Mac", "Look for new models on this Mac",
                                              "在这台 Mac 上查找新模型"),
        "Busca los modelos que otro programa ha bajado a este Mac y Brida aún no enseña.", "sincronizar",
        dueno="modelos_control", resultado="texto", plazo_s=PLAZO_LARGO_S, vista=_MENSAJE,
        auditoria={"tipo": "sincronizar_modelos"}),
    accion(
        "buscar", "modelo_ignorar", textos("Ignorar un modelo detectado", "Ignore a detected model", "忽略检测到的模型"),
        "Hace que Brida no vuelva a proponer un modelo que encontró en este Mac. No lo borra.", "ignorar",
        dueno="modelos_control", reversibilidad="condicional", resultado="texto", vista=_MENSAJE,
        propiedades={"recurso": REPOSITORIO}, requeridas=("recurso",),
        argumentos=("{recurso}",), auditoria={"tipo": "ignorar_modelo", "recurso": "{recurso}"}),
    accion(
        MOTORES, "motores_actualizar", textos("Actualizar todos los motores", "Update all engines", "更新所有引擎"),
        "Actualiza todos los motores con versión nueva. Para uno, motor_instalar.", "actualizar-motores",
        dueno="modelos_control", progreso="segundo_plano", reversibilidad="condicional", resultado="texto",
        vista=_MENSAJE,
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Todos los motores", "All engines", "所有引擎"),
            efecto=textos("Descarga e instala la versión nueva de cada motor que la tenga, también de los que no se actualizan solos. "
                          "Tarda varios minutos y sigue en segundo plano.",
                          "Downloads and installs the new version of every engine that has one, including those that do not update "
                          "automatically. It takes several minutes and continues in the background.",
                          "下载并安装每个有新版本的引擎，包括不会自动更新的引擎。需要几分钟，并在后台继续。")),
        auditoria={"tipo": "actualizar_motores"}),
)
