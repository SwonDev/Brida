"""Motores de inferencia, runtimes y nodos: qué hay, instalar, actualizar, volver atrás y aceleración."""
from __future__ import annotations

from .contrato import (IDENTIFICADOR, MOTOR, Aprobacion, Preparacion, Vista, accion, con_descripcion, consulta,
                       segun, textos)
from .modelos import VISTA_TRABAJO

AREA, AUTOMATISMOS, VELOCIDAD = "motores", "automatismos", "velocidad"
_MOTOR = {"motor": MOTOR}
# Donde ya se cita motores_ver o solo se llega tras mirarlo, repetirlo gasta contexto.
_SOLO_MOTOR = {"motor": IDENTIFICADOR}
_ESE_MOTOR = {"motor": {**IDENTIFICADOR, "refiere": "motor"}}
# Cualquiera de los que tienen versiones, y los que se actualizan o se encienden aquí: un motor y un modelo, con las suyas.
_ELEMENTO = {"type": "string", "maxLength": 120,
             "pattern": r"^(?:motor|runtime|nodo|modelo):[A-Za-z0-9_](?:[./_-]?[A-Za-z0-9_-])*$",
             "description": "Su id en componentes_ver, como «motor:llamacpp»."}
_COMPONENTE = {**_ELEMENTO, "pattern": r"^(?:runtime|nodo):[A-Za-z0-9_](?:[./_-]?[A-Za-z0-9_-])*$",
               "description": "Su id en componentes_ver: «runtime:» o «nodo:» y su nombre."}
_CLASE = {"type": "string", "enum": ["runtime", "nodo"], "description": "Lo que va antes de «:» en el id."}
_VERSION = {"type": "string", "maxLength": 64, "pattern": r"^[A-Za-z0-9][A-Za-z0-9._+-]*$"}
_EFECTOS = {"efecto": "="}
# Bajar, compilar y probar puede llevar mucho más que una respuesta: la orden sigue sola.
_ESPERA_S = 20
# Todo lo que ata la huella de la propuesta, y lo que `iniciar` vuelve a comprobar.
_PROPUESTA = ("version_contrato", "motor", "estado", "version", "origen_oficial", "sha256_esperado",
              "commit_esperado", "dependencias", "destino", "red", "compilacion", "artefacto", "url_artefacto",
              "bytes_artefacto", "veto")


def _aplicar(accion_: str) -> dict:
    return {"version_contrato": 1, "elemento": "{elemento}", "accion": accion_, "plan": "{preparado.plan}",
            "confirmacion": "{confirmacion}"}


_VISTA_CAMBIO = Vista({"de": "impacto.de", "a": "impacto.a", "bytes": "impacto.bytes", "reinicio": "impacto.reinicio",
                       "conserva": "impacto.conserva"}, "efectos", _EFECTOS)
_VISTA_APLICADO = Vista({"estado": "estado", "detalle": "detalle", "revertido": "revertido"})

OPERACIONES = (
    consulta(
        AREA, "motores_ver", textos("Consultar los motores", "Check engines", "查询引擎"),
        "Motores, instalados o no, con su versión, si están al día y salud; o motores por añadir: propuestos y novedades. Los encendidos, en servidores. El historial, en componentes_ver, en automatismos.",
        "", dueno="motores", plazo_s=120,
        propiedades={"que": {"type": "string", "enum": ["instalados", "propuestos", "novedades"],
                             "default": "instalados"}},
        argumentos=(segun("que", {"instalados": ["motores"], "propuestos": ["motores-integrados"],
                                  "novedades": ["motores-descubrir"]}), "--json"),
        vista=segun("que", {
            "instalados": Vista(lista="motores", campos={
                "id": "id", "version": "version_instalada", "disponible": "version_disponible",
                "situacion": "situacion", "detalle": "situacion_detalle", "salud": "salud", "modelos": "modelos_compatibles.#", "se_puede_desinstalar": "desinstalable",
                "desinstalado": "desinstalado.fecha", "version_con_aviso": "frenos.0.version",
                "aviso": "frenos.0.motivo", "la_decidio_la_persona": "frenos.0.decidida"}),
            "propuestos": Vista({"integra_solo": "automatica"}, "motores", {
                "id": "id", "nombre": "nombre", "recurso": "repo", "estado": "estado", "causa": "causa",
                "version": "version", "licencia": "licencia"}),
            "novedades": Vista(lista="novedades", campos={
                "nombre": "nombre", "recurso": "repo", "fecha": "fecha", "resumen": "resumen",
                "estrellas": "estrellas"})})),
    accion(
        AREA, "motor_instalar", textos("Instalar o actualizar un motor", "Install or update an engine",
                                       "安装或更新引擎"),
        "Instala un motor, o lo pone en su última versión o en la que se pida. Fijarla es componente_canal, en el área automatismos.",
        "motor-instalar", dueno="instalar_motor", progreso="segundo_plano",
        propiedades={**_MOTOR, "version": con_descripcion(_VERSION, "Solo si la persona pide una concreta.")},
        requeridas=("motor",), argumentos=("confirmar", "--json-stdin"),
        # La tarjeta enseña los avisos de esa versión: aprobarla es aceptarlos.
        entrada={**{campo: f"{{preparado.{campo}}}" for campo in _PROPUESTA}, "usar_igualmente": True,
                 "confirmacion": "{confirmacion}"},
        vista=Vista({"estado": "estado", "version": "version", "paso": "paso", "trabajo": "job_id"}),
        plazo_s=_ESPERA_S, sigue_sola=True, reversibilidad="condicional",
        preparar=Preparacion(("{motor}", ("{version}",), "--json"),
                             Vista({"version": "version", "origen": "origen_oficial", "bytes": "bytes_artefacto",
                                    "aviso": "aviso", "fallos_de_seguridad": "veto.cves"}),
                             accion="motor.instalar", plazo_s=120),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Motor «{motor}»", "Engine «{motor}»", "引擎«{motor}»"),
            efecto=textos("Descarga la versión {previa.version} de {previa.origen} ({previa.bytes}), la prueba y la deja "
                          "en uso. La versión actual se conserva.\nAvisos sobre esta versión: {previa.aviso}\n"
                          "Fallos de seguridad conocidos: {previa.fallos_de_seguridad}",
                          "Downloads version {previa.version} from {previa.origen} ({previa.bytes}), tests it and starts "
                          "using it. The current version is kept.\nWarnings about this version: {previa.aviso}\n"
                          "Known security issues: {previa.fallos_de_seguridad}",
                          "从 {previa.origen} 下载版本 {previa.version}（{previa.bytes}），测试后启用。当前版本会保留。\n"
                          "此版本的警告：{previa.aviso}\n已知安全问题：{previa.fallos_de_seguridad}")),
        auditoria={"tipo": "instalar_motor", "motor": "{motor}", "version": "{version}"}),
    accion(
        AREA, "motor_decision_quitar", textos("Dejar de usar una versión con avisos",
                                              "Stop using a version with warnings", "停用有警告的版本"),
        "Deja de usar la versión con avisos que la persona aceptó de un motor; Brida elige otra.",
        "motor-instalar deshacer", dueno="instalar_motor", reversibilidad="condicional",
        propiedades={**_MOTOR, "version": _VERSION},
        requeridas=("motor", "version"), argumentos=("{motor}", "{version}", "--json"), plazo_s=60,
        vista=Vista({"version_en_uso": "activa", "se_puede_usar": "usable"}),
        aprobacion=Aprobacion(
            motivo="destruye", objeto=textos("«{motor}», versión «{version}»", "«{motor}», version «{version}»",
                                             "«{motor}»，版本 «{version}»"),
            efecto=textos("Retira tu decisión de usar esta versión. Brida vuelve a la última sin avisos que haya en este "
                          "Mac; si no hay ninguna, el motor queda parado hasta instalar otra.",
                          "Withdraws your decision to use this version. Brida goes back to the latest one without "
                          "warnings on this Mac; if there is none, the engine stays stopped until you install another.",
                          "撤销你使用此版本的决定。Brida 会恢复这台 Mac 上最新的无警告版本；如果没有，引擎会停用，直到安装其他版本。")),
        auditoria={"tipo": "quitar_decision_motor", "motor": "{motor}", "version": "{version}"}),
    accion(
        AREA, "motor_version_volver", textos("Volver a la versión anterior de un motor",
                                             "Go back to an engine's previous version", "恢复引擎的上一个版本"),
        "Deshace la última actualización de un motor.", "motor-revertir --json-stdin", dueno="reversibles",
        progreso="segundo_plano", propiedades=_ESE_MOTOR, requeridas=("motor",), plazo_s=60,
        entrada={"version_contrato": 1, "motor": "{motor}", "confirmacion": "{confirmacion}"}, vista=VISTA_TRABAJO,
        preparar=Preparacion((), Vista({"de": "de", "a": "a"}, "efectos", _EFECTOS), accion="motor.revertir",
                             entrada={"version_contrato": 1, "motor": "{motor}"}, plazo_s=60),
        auditoria={"tipo": "revertir_motor", "motor": "{motor}"}),
    accion(
        AREA, "motor_integrar", textos("Integrar un motor propuesto", "Add a proposed engine", "集成推荐的引擎"),
        "Descarga, prueba y añade un motor «propuesto» de motores_ver.",
        "motores-integrados", dueno="motores_integrados", progreso="segundo_plano", propiedades=_SOLO_MOTOR,
        requeridas=("motor",), argumentos=("activar", "{motor}", "--json-stdin"),
        entrada={"confirmacion": "{confirmacion}"}, reversibilidad="condicional", plazo_s=60,
        vista=Vista({"integra_solo": "automatica"}),
        preparar=Preparacion(("--json",), Vista({"nombre": "elemento.nombre", "recurso": "elemento.repo",
                                                 "version": "elemento.version", "licencia": "elemento.licencia"}),
                             huella="elemento.confirmacion.huella", accion="motor.instalar",
                             elemento=("motores", "id", "motor")),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Motor «{motor}»", "Engine «{motor}»", "引擎«{motor}»"),
            efecto=textos("Descarga de Internet el código de {previa.recurso} (licencia {previa.licencia}), lo compila y "
                          "lo prueba en este Mac.",
                          "Downloads the code of {previa.recurso} (license {previa.licencia}) from the Internet, builds "
                          "it and tests it on this Mac.",
                          "从互联网下载 {previa.recurso} 的代码（许可证 {previa.licencia}），在这台 Mac 上编译并测试。")),
        auditoria={"tipo": "integrar_motor", "motor": "{motor}"}),
    accion(
        AREA, "motor_retirar", textos("Retirar un motor integrado", "Remove an added engine", "移除已集成的引擎"),
        "Deshace la integración de un motor propuesto. Los demás se quitan con motor_desinstalar.", "motores-integrados retirar",
        dueno="motores_integrados", reversibilidad="condicional", propiedades=_SOLO_MOTOR, requeridas=("motor",),
        argumentos=("{motor}", "--json"), plazo_s=120, vista=Vista({"motores": "motores.#"}),
        aprobacion=Aprobacion(
            motivo="destruye", objeto=textos("Motor «{motor}»", "Engine «{motor}»", "引擎«{motor}»"),
            efecto=textos("Borra la instalación de este motor. Los modelos se conservan.",
                          "Deletes this engine’s installation. Your models are kept.", "删除此引擎的安装。模型会保留。")),
        auditoria={"tipo": "retirar_motor", "motor": "{motor}"}),
    consulta(
        AUTOMATISMOS, "componentes_ver", textos("Consultar los componentes", "Check components", "查询组件"),
        "Versión instalada y disponible de motores, runtimes, nodos de ComfyUI y modelos; el historial de uno o el "
        "avance de su actualización.",
        "actualizaciones-elemento", dueno="actualizaciones_elemento", plazo_s=120,
        propiedades={"que": {"type": "string", "enum": ["todos", "historial", "avance"], "default": "todos"},
                     "elemento": _ELEMENTO},
        argumentos=(segun("que", {"todos": ["elementos", "--json"], "historial": ["historial", "--json-stdin"],
                                  "avance": ["progreso", "--json-stdin"]}),),
        entrada=segun("que", {"todos": None, "historial": {"version_contrato": 1, "elemento": "{elemento}"},
                              "avance": {"version_contrato": 1, "elemento": "{elemento}"}}),
        vista=segun("que", {
            "todos": Vista(lista="elementos", campos={
                "id": "id", "instalada": "instalada", "disponible": "disponible", "estado": "estado",
                "canal": "canal", "automatico": "automatico", "detalle": "detalle"}),
            "historial": Vista(lista="snapshots", campos={"id": "id", "creado": "creado", "motivo": "motivo",
                                                          "version": "de"}),
            "avance": Vista({"fase": "fase", "detalle": "detalle", "desde": "desde", "actualizado": "actualizado"})})),
    accion(
        AUTOMATISMOS, "componentes_comprobar", textos("Buscar actualizaciones de componentes", "Check for component updates",
                                              "检查组件更新"),
        "Mira en Internet si hay versiones nuevas de motores, runtimes o nodos; no instala nada.",
        "actualizaciones-elemento comprobar --json-stdin", dueno="actualizaciones_elemento",
        propiedades={"categoria": {"type": "string", "enum": ["motor", "runtime", "nodo", "modelo"]}},
        requeridas=("categoria",), entrada={"version_contrato": 1, "categoria": "{categoria}"}, plazo_s=300,
        vista=Vista({"estado": "estado"}, "elementos", {"id": "id", "instalada": "instalada",
                                                        "disponible": "disponible", "estado": "estado"})),
    accion(
        AUTOMATISMOS, "componente_actualizar", textos("Actualizar un runtime o un nodo", "Update a runtime or node",
                                              "更新运行时或节点"),
        "Actualiza un runtime o un nodo de ComfyUI a su última versión y guarda la anterior.",
        "actualizaciones-elemento", dueno="actualizaciones_elemento", progreso="segundo_plano",
        propiedades={"elemento": _COMPONENTE, "clase": _CLASE}, requeridas=("elemento", "clase"),
        argumentos=("aplicar", "--json-stdin"), entrada=_aplicar("actualizar"), vista=_VISTA_APLICADO,
        plazo_s=_ESPERA_S, sigue_sola=True,
        preparar=Preparacion(("preparar", "--json-stdin"), _VISTA_CAMBIO, plazo_s=120,
                             accion=segun("clase", {"runtime": "actualizaciones.runtime",
                                                    "nodo": "actualizaciones.nodo"}),
                             entrada={"version_contrato": 1, "elemento": "{elemento}", "accion": "actualizar"}),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("«{elemento}»", "«{elemento}»", "«{elemento}»"),
            efecto=textos("Descarga de Internet la versión {previa.a} y guarda la {previa.de} para poder volver a ella.",
                          "Downloads version {previa.a} from the Internet and keeps {previa.de} so you can go back.",
                          "从互联网下载版本 {previa.a}，并保留 {previa.de} 以便恢复。")),
        auditoria={"tipo": "actualizar_componente", "elemento": "{elemento}"}),
    accion(
        AUTOMATISMOS, "componente_volver", textos("Volver a la versión anterior de un componente",
                                          "Go back to a component's previous version", "恢复组件的上一个版本"),
        "Deshace la última actualización de un runtime o de un nodo de ComfyUI; la de un motor, con motor_version_volver, en el área motores.",
        "actualizaciones-elemento", dueno="actualizaciones_elemento", progreso="segundo_plano",
        propiedades={"elemento": _COMPONENTE}, requeridas=("elemento",), argumentos=("aplicar", "--json-stdin"),
        entrada=_aplicar("revertir"), vista=_VISTA_APLICADO, plazo_s=_ESPERA_S, sigue_sola=True,
        preparar=Preparacion(("preparar", "--json-stdin"), _VISTA_CAMBIO, plazo_s=60, accion="actualizaciones.revertir",
                             entrada={"version_contrato": 1, "elemento": "{elemento}", "accion": "revertir"}),
        auditoria={"tipo": "revertir_componente", "elemento": "{elemento}"}),
    accion(
        AUTOMATISMOS, "nodo_encender", textos("Encender o apagar un nodo", "Turn a node on or off", "启用或停用节点"),
        "Enciende o apaga un nodo de ComfyUI sin desinstalarlo.",
        "actualizaciones-elemento", dueno="actualizaciones_elemento",
        propiedades={"elemento": _COMPONENTE, "encendido": {"type": "boolean"}}, requeridas=("elemento", "encendido"),
        argumentos=("aplicar", "--json-stdin"),
        entrada=segun("encendido", si=_aplicar("activar"), no=_aplicar("desactivar")), vista=_VISTA_APLICADO,
        plazo_s=60,
        preparar=Preparacion(
            ("preparar", "--json-stdin"), _VISTA_CAMBIO, accion="actualizaciones.nodo", plazo_s=60,
            entrada={"version_contrato": 1, "elemento": "{elemento}",
                     "accion": segun("encendido", si="activar", no="desactivar")}),
        auditoria={"tipo": "encender_nodo", "elemento": "{elemento}", "encendido": "{encendido}"}),
    accion(
        AUTOMATISMOS, "componente_cancelar", textos("Cancelar la actualización de un componente", "Cancel a component update",
                                            "取消组件更新"),
        "Detiene la actualización en marcha de un motor, un runtime, un nodo o un modelo y deja la versión que había.",
        "actualizaciones-elemento cancelar --json-stdin", dueno="actualizaciones_elemento",
        propiedades={"elemento": _ELEMENTO}, requeridas=("elemento",),
        entrada={"version_contrato": 1, "elemento": "{elemento}"},
        vista=Vista({"estado": "estado", "detalle": "detalle"})),
    consulta(
        VELOCIDAD, "aceleracion_ver", textos("Consultar la aceleración de ComfyUI", "Check ComfyUI acceleration",
                                        "查询 ComfyUI 加速"),
        "Si ComfyUI usa la aceleración para Apple Silicon y cuánto mejora.",
        "aceleracion-applesilicon estado --json", dueno="aceleracion_applesilicon", plazo_s=60,
        vista=Vista({"estado": "aceleracion.estado", "soporte": "aceleracion.soporte",
                     "instalada": "aceleracion.instalada", "version": "aceleracion.version",
                     "aviso": "aceleracion.aviso"})),
    accion(
        VELOCIDAD, "aceleracion_cambiar", textos("Activar o quitar la aceleración de ComfyUI",
                                            "Turn ComfyUI acceleration on or off", "启用或关闭 ComfyUI 加速"),
        "Activa o quita la aceleración de ComfyUI para Apple Silicon.",
        "aceleracion-applesilicon", dueno="aceleracion_applesilicon", progreso="segundo_plano",
        propiedades={"activar": {"type": "boolean"}}, requeridas=("activar",), argumentos=("aplicar", "--json-stdin"),
        entrada={"accion": segun("activar", si="activar", no="desactivar"), "huella": "{preparado.preparacion.huella}"},
        vista=Vista({"estado": "aceleracion.estado", "version": "aceleracion.version", "aviso": "aceleracion.aviso"}),
        plazo_s=_ESPERA_S, sigue_sola=True,
        preparar=Preparacion(
            ("preparar", "--json-stdin"), Vista({"accion": "preparacion.accion", "version": "preparacion.version"}),
            huella="preparacion.huella", plazo_s=60,
            entrada={"accion": segun("activar", si="activar", no="desactivar")}),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Aceleración de ComfyUI", "ComfyUI acceleration", "ComfyUI 加速"),
            efecto=textos("Descarga de Internet el complemento de aceleración y lo instala en ComfyUI.",
                          "Downloads the acceleration add-on from the Internet and installs it in ComfyUI.",
                          "从互联网下载加速组件并安装到 ComfyUI。"),
            salvo={"activar": (False,)}),
        auditoria={"tipo": "aceleracion", "activar": "{activar}"}),
)
