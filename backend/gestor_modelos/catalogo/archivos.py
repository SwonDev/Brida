"""Archivos de los modelos: cuánto ocupan, verificar, importar, convertir, mover, copiar y borrar."""
from __future__ import annotations

from .contrato import (IDENTIFICADOR, MODELO, Aprobacion, Preparacion, Vista, accion, con_descripcion, consulta,
                       segun, textos)
from .modelos import PEDIDO_MODELO, VISTA_TRABAJO

AREA, MODELOS = "archivos", "modelos"
_TRABAJO = con_descripcion(IDENTIFICADOR, "El «trabajo» que devolvió la acción.")
_RUTA = {"type": "string", "minLength": 2, "maxLength": 1024, "description": "Ruta completa en este Mac."}
_ORIGEN_CONVERSION = {
    "origen": _RUTA, "formato": {"type": "string", "enum": ["gguf", "mlx"]},
    "cuantizacion": con_descripcion(IDENTIFICADOR, "Una de conversion_formatos."),
}
_PLAN_CONVERSION = {"version_contrato": 1, "origen": "{origen}", "formato": "{formato}",
                    "cuantizacion": "{cuantizacion}"}
_CARPETA = con_descripcion(_RUTA, "Carpeta de destino, con su ruta completa.")
_VISTA_COPIA = Vista({"trabajo": "datos.job_id"})


def _impacto(operacion: str, vista: dict[str, str], **pedido: str) -> Preparacion:
    """Lo que pasará con los archivos de un modelo; si algo lo impide, no se sigue."""
    return Preparacion(("impacto", "--json-stdin"), Vista({"impedimento": "datos.bloqueos.0.mensaje", **vista}),
                       huella="datos.token", entrada={"operacion": operacion, **pedido}, plazo_s=120)


OPERACIONES = (
    consulta(
        "espacio", "modelos_tamano", textos("Consultar el espacio que libera cada modelo",
                                       "Check the space each model frees", "查询每个模型可释放的空间"),
        "Cuánto ocupa cada modelo instalado y cuánto se liberaría al borrarlo, sin contar lo que comparte.",
        "gestion inventario --json-stdin", dueno="gestion", entrada={}, plazo_s=120,
        vista=Vista({"bytes": "datos.bytes_total", "libre_bytes": "datos.volumen.libre"}, "datos.modelos",
                    {"modelo": "id", "bytes": "bytes_total", "liberaria_bytes": "bytes_liberables",
                     "protegido": "protegido"})),
    consulta(
        AREA, "modelo_archivos", textos("Consultar los archivos de un modelo", "Check a model's files",
                                        "查询模型的文件"),
        "Qué archivos forman un modelo instalado, cuánto ocupa cada uno y cuáles comparte con otros.",
        "gestion tamano --json-stdin", dueno="gestion", propiedades={"modelo": MODELO}, requeridas=("modelo",),
        entrada={"id": "{modelo}"}, plazo_s=60,
        vista=Vista({"bytes": "datos.bytes_total", "liberaria_bytes": "datos.bytes_liberables"}, "datos.archivos",
                    {"archivo": "ruta", "bytes": "bytes", "para": "rol", "compartido": "compartido"})),
    accion(
        AREA, "modelo_verificar", textos("Verificar los archivos de un modelo", "Verify a model's files",
                                         "验证模型文件"),
        "Comprueba que los archivos de un modelo instalado están completos y no dañados. Los dañados se vuelven a bajar con problema_descargar, en el área reparar.",
        "trabajo iniciar --json-stdin", dueno="mantenimiento_app", progreso="segundo_plano",
        propiedades={"modelo": MODELO}, requeridas=("modelo",), entrada={**PEDIDO_MODELO, "tipo": "verificar_modelo"},
        vista=VISTA_TRABAJO, auditoria={"tipo": "verificar_modelo", "modelo": "{modelo}"}),
    accion(
        AREA, "modelo_mover", textos("Mover los archivos de un modelo", "Move a model's files", "移动模型文件"),
        "Lleva los archivos de un modelo a otra carpeta de la ubicación de modelos de Brida.",
        "gestion", dueno="gestion", progreso="segundo_plano", propiedades={"modelo": MODELO, "carpeta": _CARPETA},
        requeridas=("modelo", "carpeta"), argumentos=("mover", "--json-stdin"),
        entrada={"id": "{modelo}", "destino": "{carpeta}", "token": "{preparado.datos.token}"}, vista=_VISTA_COPIA,
        preparar=_impacto("mover", {"bytes": "datos.bytes_total", "libre_bytes": "datos.destino.libre"},
                          id="{modelo}", destino="{carpeta}"),
        plazo_s=60, auditoria={"tipo": "mover_modelo", "modelo": "{modelo}"}),
    accion(
        AREA, "modelo_copiar", textos("Guardar una copia de un modelo", "Back up a model", "备份模型"),
        "Guarda una copia de seguridad de un modelo en otra carpeta o disco; el original no cambia.",
        "gestion", dueno="gestion", progreso="segundo_plano", propiedades={"modelo": MODELO, "carpeta": _CARPETA},
        requeridas=("modelo", "carpeta"), argumentos=("respaldar", "--json-stdin"),
        entrada={"id": "{modelo}", "destino": "{carpeta}", "token": "{preparado.datos.token}"}, vista=_VISTA_COPIA,
        preparar=_impacto("respaldar", {"bytes": "datos.destino.necesario", "libre_bytes": "datos.destino.libre"},
                          id="{modelo}", destino="{carpeta}"),
        plazo_s=60, auditoria={"tipo": "copiar_modelo", "modelo": "{modelo}"}),
    accion(
        AREA, "modelo_restaurar", textos("Restaurar un modelo desde su copia", "Restore a model from its backup",
                                         "从备份恢复模型"),
        "Vuelve a instalar un modelo desde una copia de seguridad hecha con Brida.",
        "gestion", dueno="gestion", progreso="segundo_plano",
        propiedades={"copia": con_descripcion(_RUTA, "Ruta completa de la copia.")}, requeridas=("copia",),
        argumentos=("restaurar", "--json-stdin"), entrada={"paquete": "{copia}", "token": "{preparado.datos.token}"},
        vista=_VISTA_COPIA, plazo_s=60,
        preparar=_impacto("restaurar", {"modelo": "datos.id", "bytes": "datos.bytes_total"}, paquete="{copia}"),
        aprobacion=Aprobacion(
            motivo="consentimiento", objeto=textos("«{copia}»", "«{copia}»", "«{copia}»"),
            efecto=textos("Instala {previa.modelo} ({previa.bytes}) desde esa copia. Acepta solo si la hiciste tú o te fías de quien "
                          "te la dio.",
                          "Installs {previa.modelo} ({previa.bytes}) from that backup. Accept only if you made it or trust whoever "
                          "gave it to you.",
                          "从该备份安装 {previa.modelo}（{previa.bytes}）。仅当备份由你创建或你信任提供者时才接受。"))),
    accion(
        AREA, "modelo_borrar", textos("Borrar un modelo", "Delete a model", "删除模型"),
        "Borra para siempre los archivos de un modelo, menos los que comparte. Para llevarlo a la Papelera y poder "
        "recuperarlo, la persona tiene Inventario › Eliminar.",
        "gestion", dueno="gestion", reversibilidad="no", propiedades={"modelo": MODELO}, requeridas=("modelo",),
        argumentos=("eliminar", "--json-stdin"), plazo_s=300,
        entrada={"id": "{modelo}", "modo": "definitivo", "nombre_confirmado": "{modelo}",
                 "token": "{preparado.datos.token}"},
        vista=Vista({"borrados": "datos.borrados_n", "liberado_bytes": "datos.bytes_liberados"}),
        preparar=_impacto("eliminar", {"bytes": "datos.bytes_liberables", "archivos": "datos.borrar_n",
                                       "conserva": "datos.conservar_n",
                                       "lo_nombran": "datos.consumidores.configuraciones"}, id="{modelo}", modo="definitivo"),
        aprobacion=Aprobacion(
            motivo="destruye", objeto=textos("Modelo «{modelo}»", "Model «{modelo}»", "模型«{modelo}»"),
            efecto=textos("Borra {previa.archivos} archivos y libera {previa.bytes}. No van a la Papelera: para "
                          "recuperarlo habrá que descargarlo otra vez. Si prefieres poder recuperarlo, cancela y usa "
                          "Inventario › Eliminar, que lo lleva a la Papelera.\nOtros programas que lo nombran: {previa.lo_nombran}",
                          "Deletes {previa.archivos} files and frees {previa.bytes}. They don’t go to the Trash: to get "
                          "it back you’ll have to download it again. If you’d rather be able to recover it, cancel and "
                          "use Inventory › Delete, which moves it to the Trash.\nOther programs that refer to it: {previa.lo_nombran}",
                          "删除 {previa.archivos} 个文件并释放 {previa.bytes}。文件不会移到废纸篓：要恢复就必须重新下载。"
                          "如果希望以后能恢复，请取消，改用“清单”›“删除”，它会移到废纸篓。\n引用它的其他程序：{previa.lo_nombran}")),
        auditoria={"tipo": "borrar_modelo", "modelo": "{modelo}"}),
    consulta(
        AREA, "archivos_locales_ver", textos("Consultar los archivos de modelos", "Check model files",
                                             "查询模型文件"),
        "Archivos GGUF sueltos de este Mac que Brida no usa, o la procedencia de los modelos instalados.",
        "", dueno="gguf_locales", plazo_s=120,
        propiedades={"que": {"type": "string", "enum": ["sin_usar", "procedencia"], "default": "sin_usar"}},
        argumentos=(segun("que", {"sin_usar": ["gguf-locales"], "procedencia": ["inventario-manifiesto"]}), "--json"),
        vista=segun("que", {
            "sin_usar": Vista(lista="modelos", campos={"nombre": "nombre", "ruta": "ruta", "bytes": "bytes",
                                                       "cuantizacion": "cuantizacion"}),
            "procedencia": Vista({"sin_origen": "sin_origen.#"}, "manifiesto", {
                "nombre": "nombre", "origen": "origen", "recurso": "id", "revision": "revision", "motor": "motor",
                "bytes": "bytes"})})),
    accion(
        AREA, "archivo_identificar", textos("Identificar un archivo de modelo", "Identify a model file",
                                            "识别模型文件"),
        "Averigua qué modelo es un archivo o carpeta de este Mac, sin cambiarlo, para importarlo. Si se pide por «autor/modelo», es modelo_activar.",
        "identificar --json-stdin", dueno="identificar", progreso="segundo_plano", propiedades={"ruta": _RUTA},
        requeridas=("ruta",), entrada={"version_contrato": 1, "ruta": "{ruta}"}, vista=VISTA_TRABAJO),
    accion(
        AREA, "archivo_importar", textos("Importar un archivo de modelo", "Import a model file", "导入模型文件"),
        "Añade a Brida un archivo, cuando trabajo_ver ya ha dicho qué modelo es: lo enlaza donde está, lo mueve o lo copia.",
        "", dueno="identificar", progreso="segundo_plano",
        propiedades={"identificacion": con_descripcion(IDENTIFICADOR, "El «trabajo» de archivo_identificar."),
                     "accion": {"type": "string", "enum": ["enlazar", "mover", "copiar"], "default": "enlazar"}},
        requeridas=("identificacion",), argumentos=("identificar", "importar", "--json-stdin"),
        entrada={"version_contrato": 1, "job_id": "{identificacion}", "accion": "{accion}",
                 "confirmacion": "{confirmacion}"},
        vista=VISTA_TRABAJO,
        preparar=Preparacion(
            ("trabajo", "estado", "{identificacion}", "--json"),
            Vista({"formato": "resultado.descripcion.formato", "arquitectura": "resultado.descripcion.arquitectura",
                   "bytes": "resultado.bytes", "recurso": "resultado.referencia.repo",
                   "destino": "resultado.plan.destino"}, "resultado.plan.efectos", {"efecto": "="}),
            huella=segun("accion", {cual: f"resultado.plan.huellas_por_accion.{cual}"
                                    for cual in ("enlazar", "mover", "copiar")}),
            accion=segun("accion", {cual: f"identificar.importar.{cual}" for cual in ("enlazar", "mover", "copiar")})),
        auditoria={"tipo": "importar", "accion": "{accion}"}),
    consulta(
        MODELOS, "conversion_formatos", textos("Consultar los formatos de conversión", "Check conversion formats",
                                            "查询转换格式"),
        "A qué formatos y cuantizaciones puede convertir Brida un modelo.",
        "--conversion formatos", dueno="conversion_modelos", programa="mcode-servidor",
        vista=Vista(lista="formatos", campos={"formato": "@", "cuantizaciones": "cuantizaciones", "motor": "motor",
                                              "arquitecturas": "arquitecturas"})),
    accion(
        MODELOS, "modelo_convertir", textos("Convertir un modelo", "Convert a model", "转换模型"),
        "Convierte los archivos de un modelo a GGUF o MLX con otra cuantización.",
        "--conversion", dueno="conversion_modelos", programa="mcode-servidor", progreso="segundo_plano", plazo_s=60,
        propiedades=_ORIGEN_CONVERSION, requeridas=tuple(_ORIGEN_CONVERSION), argumentos=("ejecutar",),
        entrada={**_PLAN_CONVERSION, "confirmacion": "{confirmacion}"}, vista=VISTA_TRABAJO,
        preparar=Preparacion(
            ("planificar",), Vista({"destino": "destino", "memoria_gib": "memoria_prevista_gib",
                                    "bytes": "espacio_previsto_bytes", "libre_bytes": "espacio_disponible_bytes"},
                                   "efectos", {"efecto": "="}),
            accion="conversion.ejecutar", entrada=_PLAN_CONVERSION, plazo_s=60),
        auditoria={"tipo": "convertir", "formato": "{formato}", "cuantizacion": "{cuantizacion}"}),
    consulta(
        MODELOS, "conversion_ver", textos("Consultar una conversión", "Check a conversion", "查询转换"),
        "Cómo va una conversión de modelo.", "--conversion estado", dueno="conversion_modelos",
        programa="mcode-servidor", argumentos=("{trabajo}",), propiedades={"trabajo": _TRABAJO},
        requeridas=("trabajo",),
        vista=Vista({"estado": "estado", "paso": "paso", "progreso": "progreso", "destino": "resultado.destino",
                     "bytes": "resultado.tamano_destino_bytes", "validacion": "validacion.estado"})),
    accion(
        MODELOS, "conversion_cancelar", textos("Cancelar una conversión", "Cancel a conversion", "取消转换"),
        "Detiene una conversión de modelo.", "--conversion cancelar",
        dueno="conversion_modelos", programa="mcode-servidor", argumentos=("{trabajo}",),
        propiedades={"trabajo": _TRABAJO}, requeridas=("trabajo",), reversibilidad="no",
        vista=Vista({"estado": "estado", "paso": "paso"})),
)
