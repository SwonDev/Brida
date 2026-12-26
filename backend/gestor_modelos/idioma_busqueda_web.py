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
    "web_red": _t("Exa no responde. Comprueba la conexión a Internet.",
                  "Exa isn’t responding. Check your Internet connection.",
                  "Exa 没有响应。请检查网络连接。"),
    "web_limite": _t("Exa ha llegado a su límite de búsquedas gratuitas. Vuelve a intentarlo dentro de un rato.",
                     "Exa has reached its free search limit. Try again in a while.",
                     "Exa 已达到免费搜索上限。请稍后再试。"),
    "web_respuesta": _t("Exa ha contestado algo que Brida no entiende.", "Exa answered something Brida can’t read.",
                        "Exa 返回了 Brida 无法识别的内容。"),
}
