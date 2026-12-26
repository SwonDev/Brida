"""Los puertos que usa Brida y la puerta por la que otros equipos de la red usan los modelos."""
from __future__ import annotations

from .contrato import Aprobacion, Vista, accion, consulta, segun, textos

AREA = "red"

OPERACIONES = (
    consulta(
        AREA, "puertos_ver", textos("Consultar los puertos", "Check the ports", "查询端口"),
        "Qué puertos usa Brida: por cuál se conecta cada programa y el rango de los modelos.", "puertos --json",
        dueno="puertos_gestores", vista=Vista(
            {"desde_el": "rango.inicio", "hasta_el": "rango.fin"}, "programas",
            {"programa": "nombre", "puerto": "puerto", "de_fabrica": "de_fabrica", "sin_actualizar": "pendiente"})),
    accion(
        AREA, "puertos_cambiar", textos("Cambiar el rango de puertos", "Change the port range", "更改端口范围"),
        "Cambia el rango de puertos de Brida, del primero al último. De fábrica, del 8810 al 8889.", "puertos rango",
        dueno="puertos_gestores", argumentos=("{inicio}", "{fin}", "--json"), plazo_s=330,
        propiedades={extremo: {"type": "integer", "minimum": 1024, "maximum": 45_535} for extremo in ("inicio", "fin")},
        requeridas=("inicio", "fin"), vista=Vista({"desde_el": "rango.inicio", "hasta_el": "rango.fin"}),
        auditoria={"tipo": "puertos_rango", "inicio": "{inicio}", "fin": "{fin}"}),
    consulta(
        AREA, "red_local_ver", textos("Consultar la red local", "Check local network access", "查询局域网访问"),
        "Si otros equipos de la red pueden usar los modelos y con qué dirección. La clave se copia en Ajustes › Red local.",
        "red-local estado --json", dueno="red_local",
        vista=Vista({"abierta": "abierta", "atiende": "atiende", "desde": "desde"}, "direcciones", {"direccion": "="})),
    accion(
        AREA, "red_local_cambiar", textos("Abrir o cerrar la red local", "Open or close local network access",
                                          "开放或关闭局域网访问"),
        "Deja que otros equipos de la red usen los modelos con una clave, o lo cierra.",
        "red-local", dueno="red_local", propiedades={"abierta": {"type": "boolean"}}, requeridas=("abierta",),
        argumentos=(segun("abierta", si=["abrir", "--json-stdin"], no=["cerrar", "--json"]),), entrada={"entendido": True},
        plazo_s=60, vista=Vista({"abierta": "abierta", "atiende": "atiende"}, "direcciones", {"direccion": "="}),
        aprobacion=Aprobacion(
            motivo="consentimiento", objeto=textos("Red local", "Local network", "局域网"),
            efecto=textos("Los equipos de tu red podrán usar tus modelos con una clave, que copias en Ajustes › Red local. "
                          "Lo que envíen y reciban viaja sin cifrar: ábrela solo en una red de confianza. Sigue abierta "
                          "hasta que la cierres.",
                          "Devices on your network will be able to use your models with a key, which you copy in Settings › "
                          "Local network. What they send and receive travels unencrypted: open it only on a network you "
                          "trust. It stays open until you close it.",
                          "你网络中的设备可以使用密钥来使用你的模型，密钥可在“设置”›“局域网”中复制。收发的内容未加密：请仅在可信网络中"
                          "开放。开放状态会一直保持，直到你关闭。"),
            salvo={"abierta": (False,)}),
        auditoria={"tipo": "red_local", "abierta": "{abierta}"}),
)
