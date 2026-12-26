"""Recuperar espacio en el disco: motores que no se usan, lo que sobra y las conversaciones que guardan los modelos.

Lo que borra lo aprueba siempre la persona, con la lista y el tamaño delante.
"""
from __future__ import annotations

from ..limpieza import TIPOS
from .contrato import MOTOR, Aprobacion, Preparacion, Vista, accion, consulta, segun, textos

AREA, MOTORES = "espacio", "motores"
# Los que caben enteros en la tarjeta: la persona ve todo lo que se borra.
_MAX_LIMPIEZA = 10
_ID_LIMPIEZA = {"type": "string", "minLength": 16, "maxLength": 16, "pattern": "^[0-9a-f]{16}$"}
_DIAS = {"type": "integer", "minimum": 1, "maximum": 3650, "default": 30,
         "description": "Días sin usarse para proponer un modelo."}
_MOTOR = {"motor": MOTOR}

OPERACIONES = (
    accion(
        MOTORES, "motor_desinstalar", textos("Desinstalar un motor", "Uninstall an engine", "卸载引擎"),
        "Desinstala un motor que no se usa y libera espacio. No borra modelos ni ajustes.",
        "motor-desinstalar", dueno="desinstalar_motor", plazo_s=600, sigue_sola=True, reversibilidad="condicional",
        propiedades=_MOTOR, requeridas=("motor",), argumentos=("--json-stdin",),
        entrada={"version_contrato": 1, "motor": "{motor}", "confirmacion": "{confirmacion}"},
        vista=Vista({"estado": "estado", "liberado_bytes": "liberados"}, "modelos",
                    {"id": "id", "motor_ahora": "motor_despues"}),
        preparar=Preparacion(("{motor}", "--json"),
                             Vista({"nombre": "nombre", "bytes": "bytes", "deja_de_poderse": "deja_de_poderse"}, "modelos",
                                   {"nombre": "nombre", "sigue_con": "nombre_motor_despues"}),
                             accion="motor.desinstalar", plazo_s=120),
        aprobacion=Aprobacion(
            motivo="destruye", objeto=textos("Motor «{motor}»", "Engine «{motor}»", "引擎«{motor}»"),
            efecto=textos("Libera {previa.bytes}. Modelos que lo usan y motor con el que seguirán:{previa.elementos}\n"
                          "Deja de poderse: {previa.deja_de_poderse}\nLos modelos, los ajustes y las medidas se quedan. Brida "
                          "no lo instala sola: podrás hacerlo tú.",
                          "Frees {previa.bytes}. Models that use it and the engine they will switch to:{previa.elementos}\n"
                          "No longer available: {previa.deja_de_poderse}\nModels, settings and measurements stay. Brida will not "
                          "install it by itself: you can do it.",
                          "释放 {previa.bytes}。使用它的模型及其将改用的引擎：{previa.elementos}\n"
                          "将无法使用：{previa.deja_de_poderse}\n模型、设置和测量结果会保留。Brida 不会自动安装它，你可以自行安装。")),
        auditoria={"tipo": "desinstalar_motor", "motor": "{motor}"}),
    accion(
        MOTORES, "motor_conservar", textos("Dejar de esperar para desinstalar un motor",
                                                   "Stop waiting to uninstall an engine", "取消等待卸载引擎"),
        "Conserva un motor que esperaba para desinstalarse.", "motor-desinstalar cancelar",
        dueno="desinstalar_motor", propiedades=_MOTOR, requeridas=("motor",), argumentos=("{motor}", "--json"),
        vista=Vista({"estado": "estado"}), auditoria={"tipo": "cancelar_desinstalar_motor", "motor": "{motor}"}),
    consulta(
        AREA, "limpieza_ver", textos("Consultar qué se puede limpiar", "Check what can be cleaned up", "查询可清理的内容"),
        "Qué se puede limpiar para liberar espacio en el disco, de más a menos: motores, modelos y versiones sin usar, cachés y "
        "restos. Con lo que se pierde.",
        "limpieza preparar --json-stdin", dueno="limpieza", plazo_s=180,
        propiedades={"tipo": {"type": "string", "enum": ["todo", *TIPOS], "default": "todo"}, "dias_sin_uso": _DIAS},
        entrada=segun("tipo", {
            "todo": {"version_contrato": 1, "dias_sin_uso": "{dias_sin_uso}"},
            **{tipo: {"version_contrato": 1, "dias_sin_uso": "{dias_sin_uso}", "tipos": [tipo]} for tipo in TIPOS}}),
        # Con la lectura del disco a medias, la lista está incompleta: el modelo no puede decir que no sobra nada.
        vista=Vista({"recuperable_bytes": "bytes_recuperables", "va_a_la_papelera": "papelera",
                     "lectura_del_disco": "almacenamiento.estado", "leido": "almacenamiento.calculado"}, "elementos", {
            "id": "id", "tipo": "tipo", "nombre": "nombre", "motor": "motor", "ubicacion": "ubicacion", "bytes": "bytes", "motivo": "motivo",
            "se_pierde": "pierde", "ultimo_uso": "ultimo_uso",
            "se_puede": "ejecutable", "impedimento": "motivo_no_ejecutable"})),
    accion(
        AREA, "limpieza_hacer", textos("Limpiar archivos", "Clean up files", "清理文件"),
        "Limpia los elementos elegidos de limpieza_ver; hasta diez de una vez.",
        "limpieza", dueno="limpieza", plazo_s=600, sigue_sola=True,
        reversibilidad="condicional",
        propiedades={"elementos": {"type": "array", "items": _ID_LIMPIEZA, "minItems": 1, "maxItems": _MAX_LIMPIEZA,
                                   "description": "Sus id."},
                     "dias_sin_uso": _DIAS,
                     "huerfanos": {"type": "boolean", "default": False,
                                   "description": "Admite también huerfano_carpeta: puede usarlos otro programa."}},
        requeridas=("elementos",), argumentos=("ejecutar", "--json-stdin"),
        entrada={"version_contrato": 1, "seleccion": "{elementos}", "dias_sin_uso": "{dias_sin_uso}",
                 "incluir_huerfanos": "{huerfanos}", "confirmacion": "{confirmacion}"},
        vista=Vista({"limpieza": "operacion_id", "se_puede_restaurar": "restaurable", "bytes": "cotejo.procesado",
                     "liberado_bytes": "liberados", "en_papelera_bytes": "en_papelera", "limpiados": "borrados.#",
                     "esperan_a_quedar_libres": "esperan.#"},
                    "omitidos", {"id": "id", "motivo": "motivo"}),
        preparar=Preparacion(
            ("preparar", "--json-stdin"),
            Vista({"bytes": "seleccion.bytes", "destino": "seleccion.destino"}, "seleccion.elementos",
                  {"nombre": "nombre", "ubicacion": "ubicacion", "bytes": "bytes", "se_pierde": "pierde"}),
            accion="limpieza.ejecutar", plazo_s=180,
            entrada={"version_contrato": 1, "seleccion": "{elementos}", "dias_sin_uso": "{dias_sin_uso}",
                     "incluir_huerfanos": "{huerfanos}"}),
        aprobacion=Aprobacion(
            motivo="destruye", objeto=textos("Archivos de modelos y motores", "Model and engine files", "模型和引擎文件"),
            efecto=textos("Quita {previa.bytes}:{previa.elementos}\n{previa.destino}",
                          "Removes {previa.bytes}:{previa.elementos}\n{previa.destino}",
                          "清理 {previa.bytes}：{previa.elementos}\n{previa.destino}")),
        auditoria={"tipo": "limpieza"}),
    accion(
        AREA, "limpieza_deshacer", textos("Restaurar una limpieza", "Restore a cleanup", "恢复清理的文件"),
        "Restaura lo que se limpió, desde la Papelera: deshace una limpieza.",
        "limpieza restaurar --json-stdin", dueno="reversibles", plazo_s=300,
        propiedades={"limpieza": {**_ID_LIMPIEZA, "description": "La que devolvió limpieza_hacer."}},
        requeridas=("limpieza",),
        entrada={"version_contrato": 1, "operacion_id": "{limpieza}", "confirmacion": "{confirmacion}"},
        vista=Vista({"estado": "estado", "restaurados": "restaurados.#"}, "fallos", {"id": "id", "motivo": "motivo"}),
        preparar=Preparacion((), Vista({"bytes": "bytes", "elementos": "elementos.#"}), accion="limpieza.restaurar",
                             entrada={"version_contrato": 1, "operacion_id": "{limpieza}"}),
        auditoria={"tipo": "limpieza_restaurar", "limpieza": "{limpieza}"}),
    consulta(
        AREA, "chats_en_disco_ver", textos("Consultar las conversaciones guardadas en disco", "Check conversations saved on disk",
                                           "查询磁盘上保存的对话"),
        "Lo que guardan los modelos de cada chat para responder antes, cuánto ocupa y su límite. No son tus chats. Se vacía "
        "con limpieza_hacer.",
        "conversaciones --json", dueno="conversaciones_disco", plazo_s=120,
        vista=Vista({"limite_gib": "limite_gib", "limite_automatico": "automatico", "bytes": "bytes"}, "conversaciones", {
            "modelo": "nombre", "motor": "nombre_motor", "bytes": "bytes", "limite_gib": "limite_gib",
            "en_marcha": "en_marcha", "se_vaciara_al_apagarlo": "por_vaciar"})),
    accion(
        AREA, "chats_en_disco_limitar", textos("Limitar las conversaciones guardadas en disco",
                                               "Limit conversations saved on disk", "限制磁盘上保存的对话"),
        "Límite de lo que guardan los modelos de los chats: «auto» o un número de GiB (1 GiB son 1,07 GB). "   # unidad-literal: se guarda así
        "Vale al arrancar cada modelo.",
        "conversaciones limite", dueno="conversaciones_disco", plazo_s=120,
        propiedades={"limite": {"type": "string", "maxLength": 5, "pattern": "^(auto|[0-9]{1,5})$"}}, requeridas=("limite",),
        argumentos=("{limite}", "--json"), vista=Vista({"limite_gib": "limite_gib", "limite_automatico": "automatico"}),
        auditoria={"tipo": "chats_en_disco_limitar", "limite": "{limite}"}),
    consulta(
        AREA, "espacio_retenido_ver", textos("Consultar qué retiene espacio ya borrado", "Check what holds deleted space",
                                             "查询占用已删除空间的程序"),
        "Programa que retiene archivos ya borrados, que siguen ocupando sin verse, y qué hacer.",
        "espacio-retenido --json", dueno="espacio_retenido", plazo_s=60,
        vista=Vista({"bytes": "bytes"}, "programas", {"programa": "programa", "bytes": "bytes", "modelo": "nombre_modelo",
                                                      "que_hacer": "que_hacer"})),
)
