"""Textos de la búsqueda en Internet, en los tres idiomas de Brida."""
from __future__ import annotations


def _t(es: str, en: str, zh: str) -> dict[str, str]:
    return {"es": es, "en": en, "zh-Hans": zh}


TEXTOS = {
    "web_apagada": _t("La búsqueda en Internet está apagada. Se enciende con «Internet», en el cuadro del chat.",
                       "Web search is off. Turn it on with “Internet” in the chat box.",
                       "网络搜索已关闭。可在聊天输入框中打开“联网”。"),
    "web_sin_aviso": _t("Antes de buscar en Internet hay que aceptar qué se envía y a quién.",
                        "Before searching the web you have to accept what is sent and to whom.",
                        "搜索网络之前，需要先同意发送的内容和接收方。"),
    "web_entrada": _t("Esa búsqueda no está bien indicada.", "That search isn’t well formed.", "该搜索的参数不正确。"),
    "web_red": _t("Ningún buscador responde. Comprueba la conexión a Internet.",
                  "No search engine is responding. Check your Internet connection.",
                  "所有搜索引擎都没有响应。请检查网络连接。"),
    "web_limite": _t("Los buscadores gratuitos han llegado a su límite o no contestan. Vuelve a intentarlo dentro de un "
                     "rato.",
                     "The free search engines have reached their limit or aren’t answering. Try again in a while.",
                     "免费搜索引擎已达到上限或没有响应。请稍后再试。"),
    "web_respuesta": _t("Los buscadores han contestado algo que Brida no entiende.",
                        "The search engines answered something Brida can’t read.",
                        "搜索引擎返回了 Brida 无法识别的内容。"),
    "web_solo_exa": _t("Exa ha llegado a su límite o no contesta, y es el único buscador que has aceptado. Para que Brida "
                       "pruebe con otros, apaga «Internet» en el cuadro del chat y vuelve a encenderlo.",
                       "Exa has reached its limit or isn’t answering, and it’s the only search engine you’ve accepted. To "
                       "let Brida try others, turn “Internet” off in the chat box and on again.",
                       "Exa 已达到上限或没有响应，而它是你唯一同意使用的搜索引擎。若要让 Brida 尝试其他搜索引擎，"
                       "请在聊天输入框中关闭“联网”，然后重新打开。"),
    "web_sin_permiso": _t("Esa página ya no está a mano: hay que volver a pedir permiso para abrirla.",
                          "That page is no longer at hand: permission to open it has to be asked for again.",
                          "该网页已不在手边：需要重新请求打开许可。"),
    "web_pagina": _t("No se ha podido leer esa página: no responde, pide entrar con una cuenta o solo se ve en un navegador.",
                     "That page couldn’t be read: it isn’t responding, asks you to sign in or only shows in a browser.",
                     "无法读取该网页：它没有响应、需要登录，或只能在浏览器中显示。"),
    "web_pagina_privada": _t("Esa dirección no es de una página pública de Internet.",
                             "That address isn’t a public web page.", "该地址不是公开的网页。"),
    "web_pagina_tipo": _t("Esa dirección no lleva a una página de texto.", "That address doesn’t lead to a text page.",
                          "该地址不是文本网页。"),
    "web_pagina_proxy": _t("Este Mac sale a Internet por un proxy, y Brida no abre páginas a través de él.",
                           "This Mac reaches the Internet through a proxy, and Brida doesn’t open pages through it.",
                           "这台 Mac 通过代理连接互联网，而 Brida 不会通过代理打开网页。"),
    "web_pagina_otro_sitio": _t("Esa página lleva a otro sitio: {destino}. Para leerlo, pide esa dirección.",
                                "That page leads to another site: {destino}. To read it, ask for that address.",
                                "该网页指向另一个网站：{destino}。要读取它，请请求该地址。"),
    "web_enlaces": _t("Enlaces:", "Links:", "链接："),
}
