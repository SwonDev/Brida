"""Qué consecuencias tiene una acción del Asistente sobre otra app: libre, con permiso de la persona o vetada.

Decide con lo que la app declara por accesibilidad (papel y nombre de cada control), nunca con lo que diga el modelo.
Ante la duda, pide permiso: solo es libre lo que navega, lo que escribe un borrador y lo que se reconoce como neutro.
En una página web quien declara es la página, que puede mentir y enviar cada tecla: ahí solo es libre desplazarse.
"""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from urllib.parse import unquote

from . import identidad, rutas, terminal_tern

LIBRE, PERMISO, VETADA = "libre", "permiso", "vetada"

TECLAS = {"intro": "return", "espacio": "space", "borrar": "delete", "tabulador": "tab", "escape": "escape",
          "arriba": "up", "abajo": "down", "izquierda": "left", "derecha": "right", "inicio": "home", "fin": "end",
          "pagina_arriba": "pageup", "pagina_abajo": "pagedown"}

CAMPOS = frozenset({"AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"})
MAX_NOMBRE_DE_FILA = 80
FILAS = frozenset({"AXRow", "AXCell", "AXOutlineRow", "AXColumn"})
_NAVEGACION = frozenset({"AXDisclosureTriangle", "AXScrollBar", "AXTabGroup", "AXMenuBarItem", "AXMenuButton",
                         "AXPopUpButton", *FILAS, *CAMPOS})
CON_ESTADO = frozenset({"AXCheckBox", "AXSwitch", "AXRadioButton", "AXSlider", "AXIncrementor", "AXStepper"})

# Apps que guardan contraseñas o ejecutan órdenes: el Asistente no las maneja, ni con permiso.
_CONTRASENAS = ("com.apple.keychainaccess", "com.apple.passwords", "com.1password", "com.agilebits", "com.bitwarden",
                "com.lastpass", "com.dashlane", "org.keepassx", "in.sinew.enpass", "com.nordpass", "me.proton.pass")
_ORDENES = ("com.apple.terminal", "com.googlecode.iterm2", "dev.warp", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
            "org.alacritty", "io.alacritty", "co.zeit.hyper", "com.github.wez.wezterm", terminal_tern.IDENTIFICADOR,
            "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts")
# La propia Brida, sus copias y sus auxiliares, también con los nombres que tuvieron antes.
_DE_BRIDA = tuple(ident.casefold() for ident in (
    identidad.POR_OMISION, *identidad.identificadores(rutas.app_contenedora()), rutas.ACCESO_BUNDLE_ID, rutas.ACCESO_BUNDLE_ID_ANTERIOR,
    identidad.anterior("aplicacion"), rutas.etiqueta_heredada("")) if ident)

_SECRETO = re.compile(r"contrase|password|passcode|passphrase|\bclave|\bsecret|\bpin\b|\bcvv|\bcvc|\btoken\b|\botp\b"
                      r"|codigo de (?:seguridad|verificacion|acceso)|(?:security|verification|recovery) code"
                      r"|(?:numero|n\.?o?) de (?:la )?tarjeta|card number|密码|口令|验证码|安全码|卡号")
# El orden importa: si un nombre encaja en varios, se dice lo más grave.
_CONSECUENCIAS = (
    ("compra", re.compile(r"\bcompra|\bpag(?:ar|o)\b|\bpedido|\bsuscri|\bdona(?:r|cion)|\breserva|\btransfer|\bbuy|\bpay|\bpurchase"
                          r"|\bcheckout|\border\b|\bsubscri|\bdonate|\bbook\b|购买|支付|付款|订阅|下单|转账|捐|预订")),
    ("borra", re.compile(r"\belimina|\bborra|\bsuprim|\bquita|\bpapelera|\bvacia|\bdescarta|\bdesinstala|\brestablec|\bformate"
                         r"|\breemplaza|\bsobrescrib|\bdelet|\bremov|\btrash|\bempty|\berase|\bdiscard|\buninstall|\breset"
                         r"|\bformat\b|\breplace|\boverwrit|\bclear|\bdar(?:se|me)? de baja|\bdesuscri|\bcancelar (?:la |el |mi )?(?:cuenta|plan|cita|reserva)"
                         r"|\bunsubscri|\bopt.?out|退订|注销|删除|清空|移除|丢弃|卸载|重置|替换|覆盖|废纸篓|抹掉")),
    ("envia", re.compile(r"\benvi|\breenvi|\bpublica|\bcompart|\brespond|\bcomenta|\bsubi|\bcarga|\binvita|\bllama|\bfirma"
                         r"|\bsend|\bpost\b|\bpublish|\bshar|\breply|\bcomment|\bsubmit|\bupload|\bforward|\binvit|\bcall\b|\bsign\b"
                         r"|\btweet|\bvota|\bme gusta|\bseguir\b|\bvote|\blike\b|\bfollow|点赞|关注|投票|发送|发布|分享|共享|回复|评论|提交|上传|转发|邀请|呼叫|签")),
    ("cambia", re.compile(r"\bacept|\bpermit|\bautoriz|\binstala|\bactualiza|\bguarda|\baplica|\bactiva|\bdesactiva|\bconfirma"
                          r"|\bcontinua|\biniciar sesion|\bcerrar sesion|\bconecta|\baccept|\ballow|\bauthori|\binstall|\bupdate"
                          r"|\bsave|\bappl|\benable|\bdisable|\bturn o|\bconfirm|\bcontinue|\bagree|\bok\b|\bsi\b|\byes\b|\bsign in"
                          r"|\bsign out|\blog ?in|\blog ?out|\bconnect|允许|同意|接受|安装|更新|保存|存储|应用|启用|停用|确认|确定|好"
                          r"|继续|登录|退出|连接|\bbloquea|\bsilencia|\bblock|\bmute|屏蔽|拉黑")),
)
# Un nombre es neutro si no dice nada más: «Ver detalles» lo es, «Ver y aprobar» no.
_NEUTRO = re.compile(r"(?:(?:atras|adelante|volver|anterior|siguiente|buscar|cancelar|mostrar|ocultar|ver|mas|menos|nuevo|nueva"
                     r"|expandir|contraer|filtrar|ordenar|reproducir|pausa|back|forward|previous|next|search|find|cancel|show|hide"
                     r"|view|more|less|new|expand|collapse|filter|sort|play|pause|zoom)"
                     r"(?: (?:de|del|la|el|los|las|en|the|in|mas|menos|more|less|todo|todos|todas|all|detalles|details|resultados"
                     r"|results|opciones|options|barra lateral|sidebar|panel|ventana|window|pestana|tab|pagina|page|mensaje|message"
                     r"|correo|mail|email|nota|note|documento|document|carpeta|folder|imagen|image|mes|month|semana|week|dia|day))*"
                     r"|(?:返回|后退|前进|上一|下一|搜索|查找|取消|显示|隐藏|查看|更多|新建|展开|收起|筛选|排序|播放|暂停)"
                     r"(?:页|个|步|条|项|全部|详情|结果|选项|窗口|边栏|邮件|备忘录|文档|文件夹)*"
                     r"|[\d.,+\-−×÷=*/%±])\W*")


@dataclass(frozen=True)
class Juicio:
    nivel: str
    motivo: str   # vacío si es libre; si no, la clave que explica el porqué


_LIBRE = Juicio(LIBRE, "")


@dataclass(frozen=True)
class Contexto:
    """Lo que un control no dice de sí mismo. Quien no lo sabe obtiene el caso que obliga a preguntar."""
    web: bool = True         # la app es un navegador, o la acción cae en una página
    propio: bool = False     # lo que hay en el campo lo escribió esta sesión
    a_medias: bool = False   # la acción sacaría el foco de un campo de una línea escrito por esta sesión


def _plano(texto: str) -> str:
    """Minúsculas y sin tildes, para reconocer un nombre en cualquiera de sus formas."""
    descompuesto = unicodedata.normalize("NFKD", texto or "")
    return "".join(c for c in descompuesto if not unicodedata.combining(c)).casefold().strip()


def app(bundle_id: str) -> Juicio:
    """¿Puede el Asistente manejar esta app?"""
    ident = bundle_id.casefold()
    if ident.startswith(_CONTRASENAS):
        return Juicio(VETADA, "app_contrasenas")
    if ident.startswith(_ORDENES):
        return Juicio(VETADA, "app_ordenes")
    if ident.startswith(_DE_BRIDA):
        return Juicio(VETADA, "app_brida")
    return _LIBRE


def es_secreto(elemento: dict) -> bool:
    """Un campo de contraseña, de PIN o de tarjeta: ni se escribe en él ni se cuenta lo que contiene."""
    if "AXSecureTextField" in (elemento.get("role"), elemento.get("subrole")):
        return True
    if elemento.get("role") not in CAMPOS:
        return False
    nombres = [elemento.get(clave) for clave in ("title", "description", "placeholder", "automation_id")]
    if not any(nombres):
        nombres = [elemento.get("label")]
    return any(_SECRETO.search(_plano(nombre)) for nombre in nombres if isinstance(nombre, str))


def es_busqueda(elemento: dict) -> bool:
    return "AXSearchField" in (elemento.get("role"), elemento.get("subrole"))


def _nombres(elemento: dict) -> list[str]:
    """Todo lo que la app dice del control. El valor de un control también puede nombrarlo («Enviar» en un menú), y a
    una fila la nombran sus textos cortos: un párrafo es contenido, no un nombre."""
    valores = [elemento.get(clave) for clave in ("label", "title", "description")]
    valores += [texto for texto in elemento.get("textos_interiores") or () if len(texto) <= MAX_NOMBRE_DE_FILA]
    return list(dict.fromkeys(_plano(v) for v in valores if isinstance(v, str) and v.strip()))


def _lleva_a_una_pagina(elemento: dict) -> bool:
    """Un enlace de verdad. Sin destino web, un «enlace» es un botón que hace lo que quiera."""
    destino = elemento.get("url")
    return isinstance(destino, str) and re.match(r"https?://[^#]+", destino) is not None and not destino.endswith("#")


def _palabras(direccion: str) -> str:
    """Las palabras de una dirección: «…/deleteAccount%3Fid» habla de «delete» y de «account»."""
    for _ in range(4):
        direccion = unquote(direccion)
    separada = re.sub(r"(?<=[a-z])(?=[A-Z])", " ", direccion.split("://", 1)[1])
    return _plano(re.sub(r"[\W_]+", " ", separada))


def _consecuencia(nombres: list[str]) -> str | None:
    return next((motivo for motivo, patron in _CONSECUENCIAS if any(patron.search(nombre) for nombre in nombres)), None)


def _pulsar(elemento: dict) -> Juicio:
    papel = elemento.get("role")
    if papel in CAMPOS:
        return _LIBRE
    if papel in CON_ESTADO and elemento.get("subrole") != "AXTabButton":
        return Juicio(PERMISO, "cambia")
    nombres = _nombres(elemento)
    if motivo := _consecuencia(nombres):
        return Juicio(PERMISO, motivo)
    if elemento.get("texto_tapado"):
        return Juicio(PERMISO, "desconocida")
    if papel in _NAVEGACION or elemento.get("subrole") == "AXTabButton":
        return _LIBRE
    if papel == "AXLink" and nombres and _lleva_a_una_pagina(elemento):
        # La dirección también habla: «haz clic aquí» puede llevar a «…/unsubscribe».
        motivo = _consecuencia([_palabras(elemento["url"])])
        return Juicio(PERMISO, motivo) if motivo else _LIBRE
    return _LIBRE if nombres and all(_NEUTRO.fullmatch(nombre) for nombre in nombres) else Juicio(PERMISO, "desconocida")


def _escribir(elemento: dict, texto: str, sustituir: bool, propio: bool) -> Juicio:
    if elemento.get("role") not in CAMPOS:
        return Juicio(VETADA, "no_es_campo")
    # El driver pone el valor de un texto editable sin usar teclas; en un campo de una línea teclea y termina la edición.
    con_teclas = not sustituir or elemento["role"] != "AXTextArea"
    if con_teclas and any(unicodedata.category(c) in ("Cc", "Zl", "Zp") for c in texto):
        # Tecleado, un salto de línea envía el mensaje en casi cualquier chat y un tabulador sigue en otro control.
        return Juicio(PERMISO, "envia")
    if elemento.get("value") and not propio:
        return Juicio(PERMISO, "borra" if sustituir else "cambia")
    if sustituir and con_teclas and not es_busqueda(elemento):
        return Juicio(PERMISO, "confirma")
    return _LIBRE


def _tecla(elemento: dict | None, tecla: str, propio: bool) -> Juicio:
    if tecla in ("tabulador", "escape"):
        return _LIBRE
    if elemento is None:   # la recibe el control que tenga el foco, y la app no dice cuál es
        return Juicio(PERMISO, "borra" if tecla == "borrar" else "confirma")
    papel = elemento.get("role")
    if tecla == "intro":
        return _LIBRE if es_busqueda(elemento) else Juicio(PERMISO, "confirma")
    if tecla == "espacio":
        return Juicio(PERMISO, "confirma")
    if tecla == "borrar":
        # Dentro de un campo corrige el borrador de la sesión; fuera, borra lo que esté seleccionado.
        return _LIBRE if papel in CAMPOS and (propio or not elemento.get("value")) else Juicio(PERMISO, "borra")
    # Con las teclas de movimiento, un deslizador o una lista desplegable cambia de valor.
    return Juicio(PERMISO, "cambia") if papel in CON_ESTADO or papel in ("AXPopUpButton", "AXComboBox") else _LIBRE


def _por_lo_que_es(tipo: str, elemento: dict | None, texto: str, tecla: str, sustituir: bool, propio: bool) -> Juicio:
    if tipo == "desplazar":
        return Juicio(PERMISO, "cambia") if (elemento or {}).get("role") in CON_ESTADO else _LIBRE
    if elemento is not None and es_secreto(elemento):
        return Juicio(VETADA, "secreto")
    if tipo == "pulsar":
        return _pulsar(elemento or {})
    if tipo == "escribir":
        return _escribir(elemento or {}, texto, sustituir, propio)
    if tipo == "elegir":
        return Juicio(PERMISO, "cambia")
    if tipo == "tecla":
        return _tecla(elemento, tecla, propio)
    return Juicio(VETADA, "desconocida")


def accion(tipo: str, elemento: dict | None, *, texto: str = "", tecla: str = "", sustituir: bool = False,
           contexto: Contexto = Contexto()) -> Juicio:
    """Juzga `pulsar`, `escribir`, `elegir`, `tecla` o `desplazar` sobre un control de la app (o sobre la ventana)."""
    juicio = _por_lo_que_es(tipo, elemento, texto, tecla, sustituir, contexto.propio)
    if tipo == "desplazar" or juicio.nivel == VETADA:
        return juicio
    if contexto.web or (elemento or {}).get("in_web_content") is True:
        return juicio if juicio.motivo not in ("", "desconocida") else Juicio(PERMISO, "web")
    if juicio.nivel == LIBRE and contexto.a_medias and (tipo, tecla) != ("tecla", "escape"):
        return Juicio(PERMISO, "confirma")   # al perder el foco, el campo guarda lo escrito
    return juicio
