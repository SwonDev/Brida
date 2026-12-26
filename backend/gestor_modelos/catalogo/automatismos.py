"""Automatismos: el autopiloto, lo que se actualiza solo y los motores que cambian de disco.

El autopiloto enseña un plan y solo ejecuta ese. Lo que baja programas o modelos, ahora o de aquí en adelante, lo
aprueba la persona; mover los motores de disco conserva el origen y Brida lo hace sin preguntar.
"""
from __future__ import annotations

from ..actualizaciones_elemento import CATEGORIAS
from .contrato import Aprobacion, Preparacion, Vista, accion, consulta, segun, textos

AREA, ESPACIO, MOTORES = "automatismos", "espacio", "motores"
_OBJETIVO = {
    "tipo": {"type": "string", "enum": ["motor", "modelo"]},
    "id": {"type": "string", "maxLength": 201, "pattern": "^[A-Za-z0-9][A-Za-z0-9_.:@/+-]{0,200}$",
           "description": "Uno sin instalar: «hf:autor/nombre»."}}
# De uno ya conocido: el que dio autopiloto_diagnosticar o autopiloto_ver.
_CONOCIDO = {**_OBJETIVO, "id": {campo: valor for campo, valor in _OBJETIVO["id"].items() if campo != "description"}}
_PEDIDO = {"version_contrato": 1, "objetivo": {"tipo": "{tipo}", "id": "{id}"}}
_TRABAJO = {"type": "string", "maxLength": 32, "pattern": "^[0-9a-f]{6,32}$"}
_PLAN = {"type": "string", "minLength": 16, "maxLength": 16, "pattern": "^[0-9a-f]{16}$"}
_ELEMENTO = {"type": "string", "maxLength": 170, "pattern": "^(motor|runtime|nodo|modelo):[A-Za-z0-9_][A-Za-z0-9._/@+-]*$",
             "description": "Su id en componentes_ver."}
_PLAN_APROBADO = {"version_contrato": 1, "plan_id": "{preparado.plan_id}", "huella": "{preparado.huella}",
                  "confirmacion": "{confirmacion}"}
_VISTA_LANZADO = Vista({"trabajo": "job_id", "estado": "estado"})
_VISTA_PLAN = Vista({"estado": "estado", "impedimento": "sin_cambios", "bytes": "bytes.descarga"}, "pendientes",
                    {"elemento": "id", "bytes": "bytes"})
_VISTA_MUDANZA = Vista({"plan": "plan_id", "bytes": "bytes.instalacion"}, "elementos",
                       {"motor": "id", "bytes": "bytes_instalados"})
_MIGRACION = {"version_contrato": 1, "objetivo": {"tipo": "migracion", "id": "runtimes-a-nvme"}}


def _politica(automatico: dict) -> dict:
    return {"version_contrato": 1, "elemento": "{elemento}", "canal": "{canal}", **automatico}


OPERACIONES = (
    consulta(
        MOTORES, "autopiloto_ver", textos("Consultar el autopiloto", "Check the autopilot", "查询自动驾驶"),
        "Planes del autopiloto y trabajos que ha hecho o está haciendo.",
        "autopiloto estado --json", dueno="autopiloto",
        propiedades={"que": {"type": "string", "enum": ["planes", "trabajos"], "default": "planes"}},
        vista=segun("que", {
            "planes": Vista({"disco_conectado": "volumen_montado"}, "planes", {
                "plan": "plan_id", "para": "objetivo.id", "estado": "estado", "vigente": "vigente", "ensayo": "ensayo"}),
            "trabajos": Vista(lista="trabajos", campos={
                "trabajo": "job_id", "para": "objetivo.id", "estado": "estado", "paso": "paso"})})),
    consulta(
        MOTORES, "autopiloto_diagnosticar", textos("Comprobar un motor o un modelo", "Check an engine or a model",
                                                "检查引擎或模型"),
        "Si un motor o un modelo está completo y sano, qué le falta y si se arregla solo.",
        "autopiloto diagnosticar --json-stdin", dueno="autopiloto", plazo_s=60, propiedades=_OBJETIVO,
        requeridas=("tipo", "id"), entrada=_PEDIDO,
        vista=Vista({"estado": "estado", "causa": "causa.codigo", "motivo": "causa.resumen", "reparable": "reparable",
                     "archivos_comprobados": "integridad.verificada"}, "evidencias",
                    {"mira": "fuente", "encuentra": "observado"})),
    consulta(
        MOTORES, "autopiloto_registros", textos("Leer los registros del autopiloto", "Read the autopilot’s logs",
                                             "读取自动驾驶日志"),
        "Qué hizo el autopiloto con un motor o un modelo y con qué error acabó.",
        "autopiloto leer-logs-acotados --json-stdin", dueno="autopiloto",
        propiedades=_CONOCIDO, requeridas=("tipo", "id"), entrada=_PEDIDO,
        vista=Vista(lista="registros", campos={
            "trabajo": "job_id", "tipo": "tipo", "estado": "estado", "paso": "paso", "mensaje": "mensaje",
            "fallo": "error", "fecha": "actualizado"})),
    accion(
        MOTORES, "autopiloto_instalar", textos("Dejar listo un motor o un modelo", "Get an engine or a model ready",
                                            "准备好引擎或模型"),
        "Instala todo lo que le falta a un motor o un modelo y lo prueba.",
        "autopiloto", dueno="autopiloto", progreso="segundo_plano", reversibilidad="condicional",
        propiedades={**_OBJETIVO, "licencia_aceptada": {
            "type": "boolean", "default": False,
            "description": "Solo si la persona ha dicho que ya la aceptó en la web."}},
        requeridas=("tipo", "id"), argumentos=("ejecutar", "--json-stdin"), entrada=_PLAN_APROBADO,
        vista=_VISTA_LANZADO, plazo_s=60,
        preparar=Preparacion((segun("licencia_aceptada", si=["reintentar"], no=["plan"]), "--json-stdin"),
                             _VISTA_PLAN, huella="huella", accion="autopiloto.ejecutar", entrada=_PEDIDO, plazo_s=120),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("«{id}»", "«{id}»", "«{id}»"),
            efecto=textos("Descarga {previa.bytes} de Internet, lo instala y lo prueba:{previa.elementos}\n"
                          "No borra nada: la versión anterior de un motor se conserva.",
                          "Downloads {previa.bytes} from the Internet, installs it and tests it:{previa.elementos}\n"
                          "Nothing is deleted: an engine’s previous version is kept.",
                          "从互联网下载 {previa.bytes}，安装并测试：{previa.elementos}\n不会删除任何内容：引擎的上一个版本会保留。")),
        auditoria={"tipo": "autopiloto", "objetivo": "{tipo}", "id": "{id}"}),
    accion(
        MOTORES, "autopiloto_reparar", textos("Reparar un motor o un modelo", "Repair an engine or a model",
                                           "修复引擎或模型"),
        "Arregla la causa que encontró el autopiloto en un motor o un modelo, o comprueba su integridad.",
        "autopiloto", dueno="autopiloto", progreso="segundo_plano", reversibilidad="condicional",
        propiedades={**_CONOCIDO, "causa": {"type": "string", "maxLength": 60, "pattern": "^[a-z_]{3,60}$",
                                            "description": "La de autopiloto_diagnosticar, o "
                                                           "integridad_sin_verificar."}},
        requeridas=("tipo", "id", "causa"), argumentos=("ejecutar", "--json-stdin"), entrada=_PLAN_APROBADO,
        vista=_VISTA_LANZADO, plazo_s=60,
        preparar=Preparacion(("reparar", "--json-stdin"), _VISTA_PLAN, huella="huella", accion="autopiloto.ejecutar",
                             entrada={**_PEDIDO, "causa_id": "{causa}"}, plazo_s=120),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("«{id}»", "«{id}»", "«{id}»"),
            efecto=textos("Repara «{causa}». Si falta algo o está dañado, lo descarga de Internet ({previa.bytes}) y lo "
                          "comprueba antes de sustituirlo:{previa.elementos}",
                          "Repairs «{causa}». If anything is missing or damaged, it downloads it from the Internet "
                          "({previa.bytes}) and checks it before replacing it:{previa.elementos}",
                          "修复«{causa}»。如有缺失或损坏的内容，会从互联网下载（{previa.bytes}），检查后再替换：{previa.elementos}")),
        auditoria={"tipo": "autopiloto_reparar", "objetivo": "{tipo}", "id": "{id}", "causa": "{causa}"}),
    accion(
        ESPACIO, "mudanza_ensayar", textos("Ensayar el cambio de disco de los motores", "Rehearse moving the engines",
                                        "预演迁移引擎"),
        "Ensaya pasar los motores del disco del Mac al de datos, el primer paso para hacerlo.",
        "autopiloto", dueno="autopiloto", progreso="segundo_plano", argumentos=("ensayar", "--json-stdin"),
        entrada=_PLAN_APROBADO, vista=Vista({"trabajo": "job_id", "estado": "estado", "plan": "plan_id"}), plazo_s=60,
        preparar=Preparacion(("plan", "--json-stdin"), _VISTA_MUDANZA, huella="huella", accion="autopiloto.ensayar",
                             entrada=_MIGRACION, plazo_s=300),
        auditoria={"tipo": "mudanza_ensayar"}),
    accion(
        ESPACIO, "mudanza_hacer", textos("Cambiar de disco los motores", "Move the engines to another disk", "迁移引擎"),
        "Pasa los motores al disco de datos con un plan ya ensayado y conserva el original.",
        "autopiloto", dueno="autopiloto", progreso="segundo_plano", argumentos=("ejecutar", "--json-stdin"),
        propiedades={"plan": {**_PLAN, "description": "El de mudanza_ensayar."}}, requeridas=("plan",),
        # Un plan de instalación también lleva huella: `tipo` impide ejecutarlo por aquí sin que la persona lo apruebe.
        entrada={"version_contrato": 1, "plan_id": "{plan}", "huella": "{preparado.elemento.huella}",
                 "tipo": "migracion", "confirmacion": "{confirmacion}"},
        vista=_VISTA_LANZADO, plazo_s=300,
        preparar=Preparacion(("estado", "--json"), Vista({"estado": "elemento.estado", "vigente": "elemento.vigente",
                                                          "ensayo": "elemento.ensayo"}),
                             huella="elemento.huella", accion="autopiloto.ejecutar",
                             elemento=("planes", "plan_id", "plan")),
        auditoria={"tipo": "mudanza", "plan": "{plan}"}),
    accion(
        ESPACIO, "mudanza_deshacer", textos("Devolver los motores a su disco", "Move the engines back", "撤销引擎迁移"),
        "Deshace el cambio de disco de los motores.", "", dueno="autopiloto",
        propiedades={"trabajo": {**_TRABAJO, "description": "El de mudanza_hacer o, si no, el de actividad_ver."}}, requeridas=("trabajo",),
        argumentos=("autopiloto", "revertir", "--json-stdin"),
        entrada={"version_contrato": 1, "job_id": "{trabajo}", "confirmacion": "{confirmacion}"},
        vista=Vista({"estado": "estado"}, "motores", {"motor": "@@", "resultado": "="}), plazo_s=300,
        preparar=Preparacion(("trabajo", "estado", "{trabajo}", "--json"), Vista({"estado": "estado", "modo": "modo"}),
                             huella="huella", accion="autopiloto.revertir"),
        auditoria={"tipo": "mudanza_deshacer", "trabajo": "{trabajo}"}),
    consulta(
        AREA, "actualizacion_automatica_ver", textos("Consultar la actualización automática", "Check automatic updates",
                                                     "查询自动更新"),
        "Qué se actualiza solo: motores, runtimes, nodos o modelos; lo de cada uno, en componentes_ver.",
        "actualizaciones-elemento politica --json", dueno="actualizaciones_elemento",
        vista=Vista({**{categoria: f"global.{categoria}" for categoria in CATEGORIAS},
                     "cambiado": "global.actualizado"})),
    accion(
        AREA, "actualizacion_automatica_cambiar", textos("Cambiar la actualización automática",
                                                         "Change automatic updates", "更改自动更新"),
        "Activa o quita que se actualicen solos los motores, los runtimes, los nodos o los modelos que ya están: todos los de esa clase.",
        "actualizaciones-elemento politica --json-stdin", dueno="actualizaciones_elemento",
        propiedades={"categoria": {"type": "string", "enum": list(CATEGORIAS)}, "activar": {"type": "boolean"}},
        requeridas=("categoria", "activar"),
        entrada=segun("categoria", {categoria: {"version_contrato": 1, "categorias": {categoria: "{activar}"}}
                                    for categoria in CATEGORIAS}),
        vista=Vista({categoria: f"global.{categoria}" for categoria in CATEGORIAS}),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Actualización automática: {categoria}",
                                                 "Automatic updates: {categoria}", "自动更新：{categoria}"),
            efecto=textos("Desde ahora Brida podrá descargar e instalar sola sus versiones nuevas. No cambia lo que ya "
                          "decidiste para uno concreto.",
                          "From now on Brida may download and install new versions by itself. It doesn’t change what you "
                          "already decided for a specific one.",
                          "从现在起，Brida 可以自动下载并安装新版本。你对个别项目所做的决定不会改变。"),
            etiquetas={"categoria": {"motor": textos("motores", "engines", "引擎"),
                                     "runtime": textos("runtimes", "runtimes", "运行时"),
                                     "nodo": textos("nodos de ComfyUI", "ComfyUI nodes", "ComfyUI 节点"),
                                     "modelo": textos("modelos", "models", "模型")}},
            salvo={"activar": (False,)}),
        auditoria={"tipo": "actualizacion_automatica", "categoria": "{categoria}", "activar": "{activar}"}),
    accion(
        AREA, "componente_canal", textos("Elegir las versiones de un componente", "Choose a component’s versions",
                                         "选择组件的版本渠道"),
        "Pone un componente en versiones beta o estables, o lo fija en la que tiene. Deja de actualizarse solo.",
        "actualizaciones-elemento canal --json-stdin", dueno="actualizaciones_elemento",
        propiedades={"elemento": _ELEMENTO,
                     "canal": {"type": "string", "enum": ["estable", "beta", "fijado"],
                               "description": "El que tiene, si no cambia."},
                     "version": {"type": "string", "maxLength": 64, "pattern": "^[A-Za-z0-9][A-Za-z0-9._+-]*$",
                                 "description": "Solo con fijado; sin ella, la instalada."}},
        requeridas=("elemento", "canal"),
        # Siempre a mano: quitar una versión fijada no puede reactivar las actualizaciones sin aprobarlo.
        entrada=_politica({"fijada": "{version}", "automatico": False}),
        vista=Vista({"canal": "canal", "version": "fijada", "automatico": "automatico"}),
        auditoria={"tipo": "canal", "elemento": "{elemento}", "canal": "{canal}"}),
    accion(
        AREA, "componente_automatico", textos("Actualizar solo un componente", "Update a component automatically",
                                              "自动更新组件"),
        "Hace que se actualice solo un componente concreto: un motor, un runtime, un nodo o un modelo.",
        "actualizaciones-elemento canal --json-stdin", dueno="actualizaciones_elemento",
        propiedades={"elemento": _ELEMENTO, "canal": {"type": "string", "enum": ["estable", "beta"],
                                                      "default": "estable"}},
        requeridas=("elemento",), entrada=_politica({"automatico": True, "confirmacion": "{confirmacion}"}),
        vista=Vista({"canal": "canal", "automatico": "automatico"}),
        preparar=Preparacion((), Vista({"canal": "canal"}), accion="actualizaciones.politica",
                             entrada=_politica({"automatico": True})),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("«{elemento}», versiones {canal}", "«{elemento}», {canal} versions",
                                                 "«{elemento}»，{canal}"),
            efecto=textos("Desde ahora Brida descarga e instala sola cada versión nueva y guarda la anterior.",
                          "From now on Brida downloads and installs each new version by itself and keeps the previous one.",
                          "从现在起，Brida 会自动下载并安装每个新版本，并保留上一个版本。"),
            etiquetas={"canal": {"estable": textos("estables", "stable", "稳定版"),
                                 "beta": textos("beta", "beta", "测试版")}}),
        auditoria={"tipo": "actualizar_solo", "elemento": "{elemento}", "canal": "{canal}"}),
    accion(
        AREA, "motores_integrar_solos", textos("Integrar motores nuevos sin preguntar", "Add new engines automatically",
                                               "自动集成新引擎"),
        "Decide si Brida integra sola los motores nuevos que encuentre, que aún no tiene, o espera a que los apruebes. No cambia cómo se actualizan los demás.",
        "motores-integrados automatica", dueno="motores_integrados", propiedades={"activar": {"type": "boolean"}},
        requeridas=("activar",), argumentos=(segun("activar", si=["si"], no=["no"]), "--json"),
        vista=Vista({"integra_solo": "automatica"}),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Motores nuevos", "New engines", "新引擎"),
            efecto=textos("Desde ahora Brida descarga, compila y prueba sola los motores que encuentre con licencia "
                          "abierta y origen comprobado.",
                          "From now on Brida downloads, builds and tests by itself the engines it finds with an open "
                          "license and a verified origin.",
                          "从现在起，Brida 会自动下载、编译并测试它找到的、许可证开放且来源已核实的引擎。"),
            salvo={"activar": (False,)}),
        auditoria={"tipo": "integrar_solos", "activar": "{activar}"}),
)
