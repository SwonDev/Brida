"""Reparar: encontrar qué falla y arreglarlo con vuelta atrás.

Un arreglo del diagnóstico guarda cómo deshacerlo y Brida lo hace sin preguntar.
"""
from __future__ import annotations

from .contrato import MODELO, Aprobacion, Preparacion, Vista, accion, consulta, segun, textos

AREA = "reparar"
_VISTA_REPARADO = Vista({"estado": "estado", "reparacion": "aplicacion_id", "comprobado": "verificacion.detalle",
                         "aviso": "aviso"}, "pasos", {"paso": "resumen", "detalle": "detalle"})


def _reparar(id: str, titulos: dict, descripcion: str, *, descarga: bool, aprobacion: Aprobacion | None = None):
    """Las dos lanzan la misma orden; `descarga` dice al backend cuál de las reparaciones ha consentido la persona."""
    trae = {"descarga": "descarga.que", "tamano": "descarga.tamano"} if descarga else {}
    return accion(
        AREA, id, titulos, descripcion, "", dueno="asistente_reparacion", plazo_s=600,
        sigue_sola=True,
        propiedades={"problema": {"type": "string", "maxLength": 201,
                                  "pattern": "^[a-z_]{3,40}:[A-Za-z0-9._:@-]{1,160}$",
                                  "description": "El de diagnostico_ver."}},
        requeridas=("problema",), argumentos=("aplicar-reparacion", "{preparado.plan_id}", "--json-stdin"),
        entrada={"version_contrato": 1, "confirmacion": "{confirmacion}"}, vista=_VISTA_REPARADO,
        preparar=Preparacion(("plan-reparacion", "{problema}", "--json-stdin"),
                             Vista({"titulo": "diagnostico.titulo", "causa": "diagnostico.causa_probable", **trae},
                                   "pasos", {"paso": "resumen"}),
                             accion="asistente.reparacion", entrada={"version_contrato": 1, "descarga": descarga},
                             plazo_s=120),
        aprobacion=aprobacion, auditoria={"tipo": "reparacion", "problema": "{problema}"})


OPERACIONES = (
    consulta(
        AREA, "diagnostico_ver", textos("Diagnosticar problemas", "Diagnose problems", "诊断问题"),
        "Qué falla ahora en Brida, su causa probable y si se puede reparar.", "diagnosticar",
        dueno="asistente_reparacion", plazo_s=120,
        # Todo lo que falla, sin elegir antes qué: quien adivina la categoría y no acierta cree que no pasa nada.
        argumentos=("--json",),
        vista=Vista(lista="diagnosticos", campos={
            "problema": "id", "titulo": "titulo", "gravedad": "severidad", "causa": "causa_probable",
            "reparable": "reparable", "arreglo": "reparacion.resumen", "descarga": "reparacion.descarga", "motivo": "motivo_no_reparable"})),
    accion(
        AREA, "fallo_explicar", textos("Pedir ayuda a otro modelo con un fallo", "Ask another model about a fault",
                                       "请另一个模型分析故障"),
        "Pregunta a otro modelo qué comprobar ante un fallo que diagnostico_ver no reconoce.", "asistir --json-stdin",
        dueno="app_api", plazo_s=600,
        propiedades={"fallo": {"type": "string", "minLength": 3, "maxLength": 1000, "description": "Qué pasa y cuándo."},
                     "modelo": MODELO},
        requeridas=("fallo",),
        entrada={"version_contrato": 1, "tarea": "diagnosticar", "entrada": "{fallo}", "modelo_id": "{modelo}"},
        vista=Vista({"estado": "estado", "modelo": "modelo_id", "comprobar": "solicitud_herramienta.herramienta",
                     "sobre": "solicitud_herramienta.argumentos.objetivo.id"}, texto="resumen"),
        auditoria={"tipo": "fallo_explicar"}),
    _reparar(
        "problema_reparar", textos("Reparar un problema", "Repair a problem", "修复问题"),
        "Repara un problema de diagnostico_ver, menos los de un modelo dañado o una descarga: esos, con "
        "problema_descargar. Se puede deshacer.",
        descarga=False),
    _reparar(
        "problema_descargar", textos("Reparar un problema con una descarga", "Repair a problem with a download",
                                     "通过下载修复问题"),
        "Reintenta una descarga atascada o vuelve a bajar un modelo dañado: los problemas de diagnostico_ver con descarga.",
        descarga=True,
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Descarga de Internet", "Download from the Internet", "从互联网下载"),
            efecto=textos("Descarga {previa.descarga} ({previa.tamano}):{previa.elementos}\nSe puede cancelar o deshacer.",
                          "Downloads {previa.descarga} ({previa.tamano}):{previa.elementos}\nIt can be cancelled or undone.",
                          "下载 {previa.descarga}（{previa.tamano}）：{previa.elementos}\n可以取消或撤销。"))),
    accion(
        AREA, "reparacion_deshacer", textos("Deshacer una reparación", "Undo a repair", "撤销修复"),
        "Deja como estaba lo que cambió una reparación de los últimos siete días.",
        "aplicar-reparacion", dueno="asistente_reparacion", plazo_s=600, sigue_sola=True, reversibilidad="no",
        propiedades={"reparacion": {"type": "string", "maxLength": 64, "pattern": "^[A-Za-z0-9_][A-Za-z0-9_-]{0,63}$",
                                    "description": "La que devolvió la reparación."}},
        requeridas=("reparacion",), argumentos=("{reparacion}", "--json-stdin"),
        entrada={"version_contrato": 1, "deshacer": True, "confirmacion": "{confirmacion}"}, vista=_VISTA_REPARADO,
        preparar=Preparacion(("{reparacion}", "--json-stdin"), Vista(lista="pasos", campos={"paso": "resumen"}),
                             huella="huella", accion="asistente.reparacion",
                             entrada={"version_contrato": 1, "deshacer": True}),
        auditoria={"tipo": "reparacion_deshacer", "reparacion": "{reparacion}"}),
    accion(
        AREA, "aviso_resolver", textos("Resolver un aviso", "Resolve an alert", "处理提醒"),
        "Reintenta o descarta un aviso, como el de una prueba agotada, o comprueba otra vez el chat que no respondía.",
        "avisos", dueno="pruebas_pesadas", plazo_s=300, reversibilidad="no", resultado="texto",
        propiedades={"aviso": {"type": "string", "maxLength": 160, "pattern": "^[A-Za-z0-9_][A-Za-z0-9_.:-]{0,159}$",
                               "description": "Su id en actividad_ver, con que = avisos."},
                     "accion": {"type": "string", "enum": ["reintentar", "descartar", "recargar"],
                                "description": "recargar es para los de tipo recarga."}},
        requeridas=("aviso", "accion"),
        argumentos=(segun("accion", {cual: [cual] for cual in ("reintentar", "descartar", "recargar")}), "{aviso}"),
        vista=Vista({"resultado": "lineas.0"}),
        auditoria={"tipo": "aviso", "aviso": "{aviso}", "accion": "{accion}"}),
    consulta(
        AREA, "salud_informe", textos("Preparar un informe para pedir ayuda", "Prepare a report to ask for help",
                                      "准备求助报告"),
        "Informe de salud sin nombres ni rutas, para enviarlo a quien ayude.",
        "salud exportar --json-stdin", dueno="diagnostico_exportable", plazo_s=120, entrada={"version_contrato": 1},
        vista=Vista({"version": "aplicacion.version", "sistema": "aplicacion.sistema",
                     "arquitectura": "aplicacion.arquitectura", "estado": "resumen.estado",
                     "puntuacion": "resumen.puntuacion", "comprobado": "resumen.capturado",
                     "motores": "capacidades.motores_instalados"}, "comprobaciones",
                    {"id": "id", "estado": "estado", "codigo": "causa.codigo", "causa": "causa.resumen"})),
)
