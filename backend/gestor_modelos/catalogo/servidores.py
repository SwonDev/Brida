"""Servidores de inferencia: la API unificada y los servidores de cada motor."""
from __future__ import annotations

from .contrato import (IDENTIFICADOR, MODELO, Aprobacion, Preparacion, Vista, accion, con_descripcion, consulta, primero, segun,
                       textos)

AREA = "servidores"
_INSTANCIA = {"instancia": {**IDENTIFICADOR, "description": "Su nombre, como Splash.", "refiere": "servidor"}}
_VERBOS = ("arrancar", "parar", "reiniciar")
_VISTA_PREPARADO = Vista({"en_vuelo": "preparacion.en_vuelo"})


def _corta(**salvo) -> Aprobacion:
    """Con respuestas a medias, la persona decide si se cortan."""
    return Aprobacion(
        motivo="actua_en_otra_app", solo_con="en_vuelo", salvo=salvo,
        objeto=textos("Servidor «{instancia}»", "Server «{instancia}»", "服务器«{instancia}»"),
        efecto=textos("«{instancia}» está contestando: se cortan las respuestas en curso ({previa.en_vuelo}).",
                      "«{instancia}» is replying: the answers in progress are cut off ({previa.en_vuelo}).",
                      "«{instancia}»正在回复：正在生成的回复将被中断（{previa.en_vuelo}）。"))


_VISTA_API = Vista({"estado": "estado", "url": "url", "peticiones": "peticiones", "por_segundo": "tok_por_s",
                    "modelos": "modelos", "arranca_con_el_mac": "arranque_al_iniciar"})
_LIMITES = {
    "contexto": {"type": "integer", "minimum": 0, "maximum": 262_144, "description": "0 es automático."},
    "paralelismo": {"type": "integer", "minimum": 1, "maximum": 8, "description": "Peticiones a la vez."},
    "ttl_s": {"type": "integer", "minimum": 30, "maximum": 86_400, "description": "Segundos sin uso hasta descargar."},
    "razonamiento_profundo": {"type": "boolean"},
    "ssd_offload": {"type": "boolean", "description": "Usa el disco si falta memoria."},
    "mtplx_s_mode": {"type": "string", "enum": ["off", "standard", "extreme"]},
}

OPERACIONES = (
    consulta(
        "red", "api_ver", textos("Consultar la API unificada", "Check the unified API", "查询统一 API"),
        "Si la API unificada está encendida, su dirección local y lo que atiende.", "unificada estado --json",
        dueno="unificada_control", vista=_VISTA_API),
    accion(
        "red", "api_encender", textos("Encender o parar la API unificada", "Turn the unified API on or off",
                                     "开启或停止统一 API"),
        "Enciende o para la API unificada, que da los modelos a otras apps de este Mac. A otros equipos, red_local_cambiar.",
        "unificada", dueno="unificada_control", propiedades={"encendida": {"type": "boolean"}},
        requeridas=("encendida",), argumentos=(segun("encendida", si=["iniciar"], no=["parar"]), "--json"),
        vista=_VISTA_API, plazo_s=60, auditoria={"tipo": "api", "encendida": "{encendida}"}),
    accion(
        "red", "api_arranque", textos("Arrancar la API unificada con el Mac", "Start the unified API with your Mac",
                                     "随 Mac 启动统一 API"),
        "Hace que la API unificada se encienda sola al iniciar sesión en el Mac, o deja de hacerlo.",
        "unificada arranque --json-stdin", dueno="unificada_control", propiedades={"con_el_mac": {"type": "boolean"}},
        requeridas=("con_el_mac",), plazo_s=60,
        entrada={"accion": "confirmar", "activar": "{con_el_mac}", "huella": "{preparado.huella}"},
        vista=Vista({"arranca_con_el_mac": "arranque_al_iniciar"}),
        preparar=Preparacion((), Vista({"arranca_con_el_mac": "arranque_al_iniciar"}), huella="huella",
                             entrada={"accion": "preparar", "activar": "{con_el_mac}"}),
        auditoria={"tipo": "api_arranque", "con_el_mac": "{con_el_mac}"}),
    consulta(
        AREA, "servidores_ver", textos("Consultar los servidores", "Check servers", "查询服务器"),
        "Servidores de motor: cuáles están encendidos, con qué motor y versión y cuántas peticiones atienden.",
        "servidor-motor estado --json", dueno="servidor_motor_control",
        vista=Vista(lista="instancias", campos={
            "instancia": "instancia", "nombre": "nombre", "encendido": "activa", "motor": "motor",
            "version": "version", "puerto": "puerto", "en_vuelo": "en_vuelo"})),
    consulta(
        AREA, "servidor_ver", textos("Consultar un servidor", "Check a server", "查询一个服务器"),
        "La versión en uso de un servidor de motor y las que tiene guardadas para cambiar.",
        "servidor-motor ficha", dueno="servidor_motor_control", argumentos=("{instancia}", "--json"),
        propiedades=_INSTANCIA, requeridas=("instancia",),
        vista=Vista({"version": "ficha.version_activa", "conmutable": "ficha.conmutable"}, "ficha.versiones",
                    {"version": "id"})),
    accion(
        AREA, "servidor_cambiar", textos("Arrancar, parar o reiniciar un servidor", "Start, stop or restart a server",
                                         "启动、停止或重启服务器"),
        "Arranca, para o reinicia un servidor de motor.", "servidor-motor", dueno="servidor_motor_control",
        propiedades={**_INSTANCIA, "accion": {"type": "string", "enum": list(_VERBOS)}},
        requeridas=("instancia", "accion"), argumentos=("confirmar", "--json-stdin"),
        entrada={"version_contrato": 1, "accion": "{accion}", "instancia": "{instancia}",
                 "huella": "{preparado.preparacion.huella}"},
        vista=Vista({"encendido": "resultado.activa", "cambio": "resultado.cambio"}), plazo_s=60,
        preparar=Preparacion(("preparar", "{accion}", "{instancia}", "--json"), _VISTA_PREPARADO,
                             huella="preparacion.huella"), aprobacion=_corta(accion=("arrancar",)),
        auditoria={"tipo": "servidor", "accion": "{accion}", "instancia": "{instancia}"}),
    accion(
        AREA, "servidor_version", textos("Cambiar la versión de un servidor", "Change a server's version",
                                         "更改服务器版本"),
        "Pone en un servidor de motor otra de sus versiones ya guardadas.", "servidor-motor",
        dueno="servidor_motor_control", propiedades={**_INSTANCIA, "version": con_descripcion(
            IDENTIFICADOR, "Una de servidor_ver.")},
        requeridas=("instancia", "version"), argumentos=("conmutar-confirmar", "--json-stdin"),
        entrada={"version_contrato": 1, "instancia": "{instancia}", "destino": "{version}",
                 "huella": "{preparado.preparacion.huella}"},
        vista=Vista({"encendido": "resultado.activa", "cambio": "resultado.cambio"}), plazo_s=60,
        preparar=Preparacion(("conmutar", "{instancia}", "{version}", "--json"), _VISTA_PREPARADO,
                             huella="preparacion.huella"), aprobacion=_corta(),
        auditoria={"tipo": "servidor_version", "instancia": "{instancia}", "version": "{version}"}),
    accion(
        AREA, "servidor_ajustar", textos("Cambiar los límites de un servidor", "Change a server's limits",
                                         "更改服务器限制"),
        "Cambia el contexto, las peticiones a la vez u otros límites de un servidor. Lo que no se diga no cambia.",
        "servidor-motor", dueno="servidor_motor_control", propiedades={**_INSTANCIA, **_LIMITES},
        requeridas=("instancia",), argumentos=("ajustes-guardar", "--json-stdin"),
        entrada={"version_contrato": 1, "instancia": "{instancia}", "ajustes": {
            **{limite: primero(f"{{{limite}}}", f"{{preparado.ficha.ajustes.{limite}}}") for limite in _LIMITES},
            "puerto": "{preparado.ficha.ajustes.puerto}"}},
        vista=Vista({"aviso": "aviso", **{limite: f"ajustes.{limite}" for limite in _LIMITES}}),
        preparar=Preparacion(("ficha", "{instancia}", "--json"),
                             Vista({limite: f"ficha.ajustes.{limite}" for limite in _LIMITES}), huella=None),
        auditoria={"tipo": "servidor_ajustes", "instancia": "{instancia}"}),
    accion(
        AREA, "servidor_auto", textos("Arrancar un servidor con Brida", "Start a server with Brida",
                                      "随 Brida 启动服务器"),
        "Mantiene siempre encendido un servidor de motor, o lo para y deja de arrancarlo solo.",
        "servidor-motor", dueno="servidor_motor_control",
        propiedades={**_INSTANCIA, "siempre": {"type": "boolean"}}, requeridas=("instancia", "siempre"),
        argumentos=("auto-guardar", "--json-stdin"), plazo_s=60,
        entrada={"version_contrato": 1, "instancia": "{instancia}", "auto": {"arranque": "{siempre}"},
                 "aplicar": True},
        vista=Vista({"siempre": "auto.arranque", "encendido": "ficha.activa"}),
        preparar=Preparacion(("ficha", "{instancia}", "--json"),
                             Vista({"siempre": "ficha.auto.arranque", "encendido": "ficha.activa",
                                    "en_vuelo": "ficha.en_vuelo"}), huella=None), aprobacion=_corta(siempre=(True,)),
        auditoria={"tipo": "servidor_auto", "instancia": "{instancia}", "siempre": "{siempre}"}),
    accion(
        AREA, "servidores_recuperar", textos("Recuperar los servidores caídos", "Recover stopped servers",
                                             "恢复已停止的服务器"),
        "Vuelve a arrancar los servidores que se cayeron y tenían que estar encendidos.",
        "servidor-motor vigilar --json", dueno="servidor_motor_control", plazo_s=60,
        vista=Vista(lista="instancias", campos={"instancia": "instancia", "encendido": "activa",
                                                "reiniciado": "reiniciado", "motivo": "motivo"})),
    accion(
        AREA, "peticion_abortar", textos("Cortar una petición", "Abort a request", "中止请求"),
        "Corta una respuesta que se está generando; el modelo sigue cargado.",
        "abortar-peticion", dueno="peticiones", argumentos=("{instancia}", "{peticion}"), reversibilidad="no",
        propiedades={"instancia": con_descripcion(IDENTIFICADOR, "La de actividad_ver «peticiones»."),
                     "peticion": {"type": "string", "maxLength": 12, "pattern": "^[0-9a-f]{12}$"}},
        requeridas=("instancia", "peticion"), vista=Vista({"abortada": "abortada"})),
    accion(
        "red", "modelo_puerto", textos("Cambiar el puerto de un modelo", "Change a model's port", "更改模型的端口"),
        "Cambia el puerto de un modelo con servidor propio, o deja que lo elija Brida. El modelo tiene que estar apagado.",
        "puerto", dueno="registro_puertos", argumentos=("{modelo}", "{puerto}", "--json"), plazo_s=330, reversibilidad="si",
        propiedades={"modelo": MODELO, "puerto": {
            "type": "string", "maxLength": 5, "pattern": "^(?:auto|[1-9][0-9]{3,4})$",
            "description": "De 1024 a 65535, o «auto» si lo elige Brida."}},
        requeridas=("modelo", "puerto"),
        vista=Vista({"modelo": "modelo", "puerto": "puerto", "puerto_fijo": "puerto_fijo", "ocupado_por": "ocupado_por"}),
        auditoria={"tipo": "puerto", "modelo": "{modelo}", "puerto": "{puerto}"}),
)
