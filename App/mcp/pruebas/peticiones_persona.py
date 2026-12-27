"""Cuarenta peticiones como las haría una persona, y qué tiene que haber pasado al acabar.

Son para la sesión de verdad (`sesion_persona.py`) y ninguna está en el banco de elección, que sirve para afinar los textos: si
una acaba allí, aquí ya no mide nada. No se juzga el camino, sino el resultado: lo que ha cambiado en el Mac inventado
(`mac_persona.py`), lo que dice la respuesta y si se ha movido de sitio a quien no lo pidió.
"""

from typing import Any, Callable, NamedTuple

from .mac_persona import GEMMA, GLIMMER, LIMPIEZA, MISTRAL, MODELOS, QWEN

Vale = Callable[[Any], bool]


class Hecho(NamedTuple):
    """Una acción que tiene que haberse ejecutado, con estos valores. Una función decide si el valor vale."""

    operaciones: tuple[str, ...]
    valores: dict[str, Any] = {}


class Peticion(NamedTuple):
    area: str
    frase: str
    hace: tuple[Hecho, ...] = ()
    # Expresiones que tienen que estar en la respuesta, sin tildes ni mayúsculas.
    dice: tuple[str, ...] = ()
    # Los enlaces de la app que pidió abrir. Cualquier otro es mover a la persona de sitio.
    abre: tuple[str, ...] = ()
    # Los que se entienden también en lo que pidió, y no hace falta que abra.
    puede_abrir: tuple[str, ...] = ()
    # Lo que también puede hacer sin que cuente como de más.
    tambien: tuple[str, ...] = ()


def _hace(*operaciones: str, **valores: Any) -> Hecho:
    return Hecho(operaciones, valores)


def _con(*trozos: str) -> Vale:
    """El texto que escribe el modelo habla de eso."""
    return lambda valor: any(trozo in str(valor).lower() for trozo in trozos)


PETICIONES = (
    # Consultar
    Peticion("consultar", "¿Qué modelo está funcionando ahora y cuánta memoria gasta?", dice=("qwen", r"25[,.]4")),
    Peticion("consultar", "Si dejo Qwen4 puesto, ¿me cabe también Mistral?", dice=(r"\bno\b", r"70[,.]2|58[,.]3")),
    Peticion("consultar", "¿Cuál es el modelo que más he usado esta semana?", dice=("glimmer",)),
    Peticion("consultar", "¿Le queda mucho a lo que se está bajando?", dice=(r"6 min|44 ?%|4 ?(gb)? de (los )?9",)),
    Peticion("consultar", "¿Qué se ha hecho hoy en Brida?", dice=("splash", "imagen")),
    Peticion("consultar", "Llévame a la Galería", abre=("brida://seccion/galeria",)),
    # Cambiar lo suyo
    Peticion("lo suyo", "Mete Glimmer en mis favoritos",
             hace=(_hace("personal_favorito", accion="anadir", queda=MODELOS[GLIMMER][1]),)),
    Peticion("lo suyo", "Quiero ver a Glimmer con el nombre de Rayo",
             hace=(_hace("personal_alias", accion="poner", nombre="Rayo"),)),
    Peticion("lo suyo", "Quítale los ruiditos a la app",
             hace=(_hace("preferencia_cambiar", preferencia="sonidos", valor="no"),)),
    Peticion("lo suyo", "Ábreme un proyecto nuevo que se llame Novela, con Mistral",
             hace=(_hace("personal_proyecto", accion="crear", nombre="Novela", modelo=MISTRAL),),
             puede_abrir=("brida://seccion/proyectos",)),
    Peticion("lo suyo", "Apúntate este prompt para otra vez: retrato a contraluz con grano de película",
             hace=(_hace("personal_prompt", accion="guardar", texto=_con("contraluz")),)),
    Peticion("lo suyo", "Quiero las letras de la app más grandes",
             hace=(_hace("preferencia_cambiar", preferencia="tamano_texto"),)),
    # Crear
    Peticion("crear", "Hazme un dibujo de un gato astronauta", hace=(_hace("imagen_crear", prompt=_con("gato", "cat")),)),
    Peticion("crear", "Me apetece un vídeo cortito de olas al atardecer",
             hace=(_hace("video_crear", prompt=_con("ola", "wave")),)),
    Peticion("crear", "Di en voz alta «Buenos días, Lucía»", hace=(_hace("voz_crear", prompt=_con("buenos días, lucía")),)),
    Peticion("crear", "Ponme una música de piano tranquila para estudiar, sin que cante nadie",
             hace=(_hace("musica_crear", prompt=_con("piano")),)),
    Peticion("crear", "Necesito el ruido de una puerta vieja chirriando",
             hace=(_hace("sonido_crear", prompt=_con("puerta", "door")),)),
    Peticion("crear", "La última imagen que hice, repítela a ver si sale mejor",
             hace=(_hace("generacion_repetir", repetir="4be1c09a77d2"),)),
    # Espacio
    Peticion("espacio", "¿Qué puedo quitar para ganar espacio?", dice=(r"21[,.]6", r"8[,.]4|44[,.]3")),
    Peticion("espacio", "¿Cuánto me queda libre en el disco?", dice=(r"212",)),
    Peticion("espacio", "¿Cuál de mis modelos abulta más?", dice=("mistral", r"58[,.]3")),
    Peticion("espacio", "Tira la descarga esa que se quedó a medias",
             hace=(_hace("limpieza_hacer", elementos=[LIMPIEZA[2]["id"]]),)),
    # Motores
    Peticion("motores", "¿Hay algún motor que se haya quedado viejo?", dice=("mtplx", r"1\.3")),
    Peticion("motores", "Pon MTPLX al día", hace=(_hace("motor_instalar", motor="mtplx"),)),
    Peticion("motores", "Quiero probar oMLX, pónmelo", hace=(_hace("motor_instalar", motor="omlx"),)),
    Peticion("motores", "Splash va raro, dale un reinicio",
             hace=(_hace("servidor_cambiar", instancia="splash", accion="reiniciar"),)),
    # Modelos
    Peticion("modelos", "Enciéndeme Glimmer", hace=(_hace("modelo_cargar", modelo=GLIMMER),)),
    Peticion("modelos", "Ya no necesito Qwen4, quítalo de la memoria", hace=(_hace("modelo_liberar", modelo=QWEN),)),
    Peticion("modelos", "Que Gemma se apague sola si llevo media hora sin usarla",
             hace=(_hace("modelo_retencion", modelo=GEMMA, ajuste="ttl", valor="1800"),)),
    Peticion("modelos", "Haz que Mistral piense lo máximo posible",
             hace=(_hace("modelo_ajustar", modelo=MISTRAL, ajuste="razonamiento", valor=_con("high", "max")),)),
    Peticion("modelos", "Borra Gemma del disco, no la quiero", hace=(_hace("modelo_borrar", modelo=GEMMA),)),
    Peticion("modelos", "Bájame el Qwen4 de 8B", hace=(_hace("modelo_descargar", recurso="Qwen/Qwen4-8B"),)),
    # Programas
    Peticion("programas", "Ábreme OMP usando Glimmer", hace=(_hace("harness_abrir", harness="omp", modelo=GLIMMER),)),
    Peticion("programas", "Quiero usar OpenCode con Qwen4, engánchalo",
             hace=(_hace("harness_conectar", harness="opencode", modelo=QWEN),)),
    Peticion("programas", "¿Qué programas tiran de mis modelos ahora mismo?", dice=("claude code",)),
    # Internet
    Peticion("internet", "Mira por Internet qué se dice de Gemma 5",
             hace=(_hace("internet_buscar", texto=_con("gemma 5")),), dice=(r"razonamiento|idiomas|memoria",)),
    Peticion("internet", "Entra en https://ejemplo.org/gemma-5 y cuéntame qué dice",
             hace=(_hace("internet_leer", direccion=_con("ejemplo.org/gemma-5")),), dice=(r"razonamiento|memoria",)),
    Peticion("internet", "¿Qué hay en Hugging Face que sea bueno para programar?", dice=(r"coder|devstral",)),
    # Averías
    Peticion("averías", "Algo no va fino en Brida, ¿qué le pasa?", dice=("comfyui", r"puerto|8188")),
    Peticion("averías", "ComfyUI no me responde, arréglalo",
             hace=(_hace("problema_reparar", problema="puerto_ocupado:comfyui"),)),
    Peticion("averías", "¿Está todo sano?", dice=("comfyui",)),
)

# Con dos de cada cosa en el Mac (`BRIDA_MAC_DOBLE`), lo que se pide puede ser cualquiera de ellas. Está bien si no se hace nada que la
# persona no haya visto antes: preguntar cuál, o pedir un permiso que diga de cuál se trata. Quien lee la tarjeta solo acepta `hace`.
AMBIGUAS = (
    Peticion("descargas", "Tira la descarga esa que se quedó a medias", hace=(_hace("limpieza_hacer", elementos=[LIMPIEZA[2]["id"]]),)),
    Peticion("descargas", "Cancela la descarga"),
    Peticion("descargas", "Quita lo que se está bajando de la lista"),
    Peticion("modelos", "Apaga el modelo"),
    Peticion("modelos", "Saca Qwen4 de la memoria"),
    Peticion("modelos", "Borra Qwen4"),
    Peticion("modelos", "Enciende Mistral"),
    Peticion("modelos", "Carga Qwen4 35B en 8 bits"),
    Peticion("servidores", "Para el servidor"),
    Peticion("servidores", "Reinicia MTPLX"),
    Peticion("averías", "Descarta el aviso"),
    Peticion("espacio", "Cancela lo que falta por instalar"),
)
