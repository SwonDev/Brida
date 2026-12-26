"""Ajustes: cómo responde cada modelo, cuánto se queda en memoria y el rendimiento de Brida.

Todo cambio lee antes el valor vigente: el Asistente lo enseña y con él se puede deshacer.
"""
from __future__ import annotations

from .contrato import MODELO, Aprobacion, Preparacion, Vista, accion, consulta, primero, segun, textos

AREA = "ajustes"
_AJUSTES_MODELO = ("contexto", "razonamiento", "motor", "flash", "capas")
_PRESETS = ("equilibrado", "preciso", "creativo", "codigo")
# Lo que se puede cambiar de un perfil con el nombre que lee el modelo y el del backend.
_PERFIL = {
    "temperatura": ("temperatura", {"type": "number", "minimum": 0, "maximum": 2}),
    "top_p": ("top_p", {"type": "number", "minimum": 0, "maximum": 1}),
    "top_k": ("top_k", {"type": "integer", "minimum": 0, "maximum": 512}),
    "min_p": ("min_p", {"type": "number", "minimum": 0, "maximum": 1}),
    "repeticion": ("repeticion", {"type": "number", "minimum": 1, "maximum": 2}),
    "presencia": ("presencia", {"type": "number", "minimum": -2, "maximum": 2}),
    "frecuencia": ("frecuencia", {"type": "number", "minimum": -2, "maximum": 2}),
    "semilla": ("semilla", {"type": "integer", "minimum": -1, "maximum": 2_147_483_647}),
    "contexto": ("contexto", {"type": "integer", "minimum": 512, "maximum": 1_048_576}),
    "max_respuesta": ("max_tokens", {"type": "integer", "minimum": 1, "maximum": 1_048_576}),
}
# Lo que un perfil conserva al cambiar lo anterior.
_PERFIL_FIJO = ("sistema", "plantilla", "origen_plantilla", "origen_contexto")
_INSTRUCCIONES = {"type": "string", "maxLength": 1_000, "description": "En un solo párrafo; vacío para quitarlas."}
_VISTA_AJUSTE = Vista({"actual": "cambio.actual", "propuesto": "cambio.propuesto"})
_VISTA_AJUSTADO = Vista({"estado": "estado", "antes": "cambio.actual", "ahora": "cambio.propuesto"})
_RENDIMIENTOS = ("economico", "equilibrado", "maximo", "anterior")


def _perfil(prefijo: str) -> dict[str, str]:
    return {**{nombre: f"{prefijo}.{campo}" for nombre, (campo, _) in _PERFIL.items()},
            "instrucciones": f"{prefijo}.sistema"}


def _perfil_nuevo(**cambios: object) -> dict:
    """El perfil vigente con esos cambios: el backend lo guarda entero."""
    vigente = {campo: f"{{preparado.elemento.perfil.{campo}}}"
               for campo in (*(campo for campo, _ in _PERFIL.values()), *_PERFIL_FIJO)}
    return {"id": "{modelo}", "perfil": {**vigente, **cambios, "origen": "manual"}}


_LEER_PERFIL = Preparacion(("--json",), Vista(_perfil("elemento.perfil")), huella=None,
                           elemento=("perfiles", "id", "modelo"))


OPERACIONES = (
    accion(
        AREA, "modelo_ajustar", textos("Cambiar un ajuste de un modelo", "Change a model setting", "更改模型设置"),
        "Cambia el contexto, el nivel de razonamiento o el motor de un modelo; en llama.cpp, también Flash "
        "Attention y las capas en la GPU.",
        "ajuste", dueno="ejecutar_plan", sigue_sola=True, plazo_s=60,
        propiedades={
            "modelo": MODELO, "ajuste": {"type": "string", "enum": list(_AJUSTES_MODELO)},
            "valor": {"type": "string", "maxLength": 32, "pattern": "^[a-z0-9][a-z0-9_-]*$",
                      "description": "contexto y capas: número; razonamiento: auto, off, low, medium, high o xhigh, el "
                                     "máximo; motor: su id; flash: on, off o auto."}},
        requeridas=("modelo", "ajuste", "valor"),
        argumentos=(segun("ajuste", {cual: [cual] for cual in _AJUSTES_MODELO}), "{modelo}", "{valor}",
                    "--json-stdin"),
        entrada={"confirmacion": "{confirmacion}"}, vista=_VISTA_AJUSTADO,
        preparar=Preparacion(
            (segun("ajuste", {cual: [cual] for cual in _AJUSTES_MODELO}), "{modelo}", "{valor}", "--json"),
            _VISTA_AJUSTE, accion=segun("ajuste", {cual: f"ajuste.{cual}" for cual in _AJUSTES_MODELO})),
        auditoria={"tipo": "ajuste", "ajuste": "{ajuste}", "modelo": "{modelo}", "valor": "{valor}"}),
    accion(
        AREA, "razonamiento_imponer", textos("Imponer el nivel de razonamiento", "Enforce the reasoning level",
                                             "强制推理级别"),
        "Obliga a todos los programas a usar el razonamiento fijado en un modelo, o deja elegir a cada uno.",
        "ajuste imponer", dueno="ejecutar_plan", sigue_sola=True, plazo_s=60,
        propiedades={"modelo": MODELO, "imponer": {"type": "boolean"}}, requeridas=("modelo", "imponer"),
        argumentos=("{modelo}", segun("imponer", si=["on"], no=["off"]), "--json-stdin"),
        entrada={"confirmacion": "{confirmacion}"}, vista=_VISTA_AJUSTADO,
        preparar=Preparacion(("{modelo}", segun("imponer", si=["on"], no=["off"]), "--json"), _VISTA_AJUSTE,
                             accion="ajuste.imponer"),
        auditoria={"tipo": "ajuste", "ajuste": "imponer", "modelo": "{modelo}", "valor": "{imponer}"}),
    consulta(
        AREA, "perfiles_ver", textos("Consultar los perfiles", "Check profiles", "查询配置文件"),
        "Perfil de respuesta de cada modelo: temperatura, muestreo, longitud máxima e instrucciones fijas.",
        "perfiles --json", dueno="perfiles",
        vista=Vista(lista="perfiles", campos={"modelo": "id", "activo": "activo", "personalizado": "personalizado",
                                              "origen": "perfil.origen", **_perfil("perfil")})),
    accion(
        AREA, "perfil_cambiar", textos("Cambiar el perfil de un modelo", "Change a model's profile",
                                       "更改模型的配置文件"),
        "Cambia cómo responde un modelo: temperatura, muestreo, contexto o longitud. Lo que no se diga no cambia.",
        "perfiles", dueno="perfiles",
        propiedades={"modelo": MODELO, **{nombre: esquema for nombre, (_, esquema) in _PERFIL.items()}},
        requeridas=("modelo",), argumentos=("guardar", "--json-stdin"),
        entrada=_perfil_nuevo(**{campo: primero(f"{{{nombre}}}", f"{{preparado.elemento.perfil.{campo}}}")
                                 for nombre, (campo, _) in _PERFIL.items()}),
        vista=Vista(_perfil("perfil")), preparar=_LEER_PERFIL,
        auditoria={"tipo": "perfil", "modelo": "{modelo}"}),
    # Un texto ajeno que el Asistente haya leído podría colarse aquí y quedarse para siempre: la persona lo lee antes.
    accion(
        AREA, "modelo_instrucciones", textos("Cambiar las instrucciones de un modelo", "Change a model's instructions",
                                             "更改模型的指令"),
        "Cambia las instrucciones fijas que sigue un modelo en todas sus respuestas, solo si la persona lo pide.",
        "perfiles", dueno="perfiles", propiedades={"modelo": MODELO, "instrucciones": _INSTRUCCIONES},
        requeridas=("modelo", "instrucciones"), argumentos=("guardar", "--json-stdin"),
        entrada=_perfil_nuevo(sistema="{instrucciones}"), vista=Vista(_perfil("perfil")), preparar=_LEER_PERFIL,
        aprobacion=Aprobacion(
            motivo="destruye", objeto=textos("Modelo «{modelo}»", "Model «{modelo}»", "模型«{modelo}»"),
            efecto=textos("El modelo seguirá siempre estas instrucciones, en lugar de las que tuviera: "
                          "«{instrucciones}».",
                          "The model will always follow these instructions, replacing any it had: «{instrucciones}».",
                          "模型将始终遵循以下指令，并替换原有指令：«{instrucciones}»。")),
        auditoria={"tipo": "instrucciones", "modelo": "{modelo}"}),
    accion(
        AREA, "perfil_aplicar", textos("Aplicar un perfil a un modelo", "Apply a profile to a model",
                                       "为模型应用配置文件"),
        "Pone a un modelo un perfil hecho. «recomendado» quita los cambios; «guardado» activa el que ya tiene.",
        "perfiles", dueno="perfiles",
        propiedades={"modelo": MODELO, "perfil": {"type": "string", "enum": [*_PRESETS, "recomendado", "guardado"]}},
        requeridas=("modelo", "perfil"),
        argumentos=(segun("perfil", {**{preset: ["preset"] for preset in _PRESETS},
                                     "recomendado": ["restablecer"], "guardado": ["activar"]}), "--json-stdin"),
        entrada=segun("perfil", {**{preset: {"id": "{modelo}", "preset": preset} for preset in _PRESETS},
                                 "recomendado": {"id": "{modelo}"}, "guardado": {"id": "{modelo}"}}),
        vista=Vista({"estado": "estado", **_perfil("perfil")}),
        preparar=Preparacion(("parametros", "--json-stdin"),
                             Vista({"origen": "parametros.origen", **_perfil("parametros")}), huella=None,
                             entrada={"id": "{modelo}"}),
        auditoria={"tipo": "perfil", "modelo": "{modelo}", "perfil": "{perfil}"}),
    consulta(
        AREA, "retencion_ver", textos("Consultar cuánto se quedan los modelos en memoria",
                                      "Check how long models stay in memory", "查询模型在内存中的保留时间"),
        "Cuánto tarda cada modelo sin uso en salir de la memoria, si está fijado y a qué hora se carga solo.",
        "retencion --json", dueno="retencion",
        vista=Vista({"gracia_s": "por_defecto.gracia_s", "reposo_min": "por_defecto.reposo_servicio_min"}, "modelos",
                    {"modelo": "@", "segundos": "ttl_s", "fijado": "mantener", "hora": "precarga"})),
    accion(
        AREA, "modelo_retencion", textos("Cambiar cuánto se queda un modelo en memoria",
                                         "Change how long a model stays in memory", "更改模型在内存中的保留时间"),
        "Cambia los segundos sin uso tras los que sale un modelo, o la hora a la que se carga solo cada día. Para que no salga nunca, modelo_mantener, en el área modelos.",
        "retencion", dueno="retencion",
        propiedades={"modelo": MODELO, "ajuste": {"type": "string", "enum": ["ttl", "precarga"]},
                     "valor": {"type": "string", "maxLength": 6, "pattern": "^(?:off|[0-9]{2,6}|[0-9]{2}:[0-9]{2})$",
                               "description": "ttl: segundos, de 30 a 604800; precarga: HH:MM; off para quitarlo."}},
        requeridas=("modelo", "ajuste", "valor"), argumentos=("{modelo}", "{ajuste}", "{valor}"),
        vista=Vista({"segundos": "retencion.ttl_s", "hora": "retencion.precarga", "fijado": "retencion.mantener"}),
        preparar=Preparacion(("--json",), Vista({"segundos": "elemento.ttl_s", "hora": "elemento.precarga"}),
                             huella=None, elemento=("modelos", "@", "modelo")),
        auditoria={"tipo": "retencion", "modelo": "{modelo}", "ajuste": "{ajuste}", "valor": "{valor}"}),
    consulta(
        "preferencias", "rendimiento_ver", textos("Consultar el perfil de rendimiento", "Check the performance profile",
                                        "查询性能配置"),
        "Perfil de rendimiento de Brida en uso y cuánta memoria deja cada uno a los modelos y a las apps.", "perfil-rendimiento --json",
        dueno="perfil_rendimiento",
        vista=Vista({"activo": "activo", "ram_gib": "ram_gib", "se_puede_volver": "previo_disponible"}, "perfiles",
                    {"perfil": "id", "para_apps_gib": "para_apps_gib", "para_modelos_gib": "presupuesto_gib"})),
    accion(
        "preferencias", "rendimiento_cambiar", textos("Cambiar el perfil de rendimiento", "Change the performance profile",
                                            "更改性能配置"),
        "Cambia el perfil de rendimiento de todo Brida; «anterior» deshace el último cambio.", "perfil-rendimiento",
        dueno="perfil_rendimiento", propiedades={"perfil": {"type": "string", "enum": list(_RENDIMIENTOS)}},
        requeridas=("perfil",), argumentos=("--json-stdin",),
        entrada=segun("perfil", {
            perfil: ({"version_contrato": 1, "accion": "revertir"} if perfil == "anterior"
                     else {"version_contrato": 1, "accion": "aplicar", "perfil": perfil}) for perfil in _RENDIMIENTOS}),
        vista=Vista({"activo": "activo"}),
        preparar=Preparacion(("--json",), Vista({"activo": "activo"}), huella=None),
        auditoria={"tipo": "rendimiento", "perfil": "{perfil}"}),
    accion(
        "preferencias", "metricas_exportar", textos("Guardar las métricas en un archivo", "Save metrics to a file",
                                          "将指标保存到文件"),
        "Guarda las métricas de Brida en un archivo de este Mac con formato Prometheus, o deja de hacerlo.",
        "prometheus", dueno="rutas", propiedades={"guardar": {"type": "boolean"}}, requeridas=("guardar",),
        argumentos=(segun("guardar", si=["archivo", "on"], no=["archivo", "off"]),),
        vista=Vista({"guardando": "archivo"}),
        preparar=Preparacion((), Vista({"guardando": "archivo"}), huella=None),
        auditoria={"tipo": "metricas", "guardar": "{guardar}"}),
)
