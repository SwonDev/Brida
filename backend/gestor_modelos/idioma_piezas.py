"""Textos de «Construir con piezas», en los tres idiomas de Brida."""
from __future__ import annotations


def _t(es: str, en: str, zh: str) -> dict[str, str]:
    return {"es": es, "en": en, "zh-Hans": zh}


TEXTOS = {
    "piezas_encendiendo": _t("encendiendo {modelo}", "turning on {modelo}", "正在启动 {modelo}"),
    "piezas_escribiendo": _t("construyendo las piezas", "building the pieces", "正在构建部件"),
    "piezas_compilando": _t("montando las piezas", "putting the pieces together", "正在组装部件"),
    "piezas_corrigiendo": _t("arreglando las piezas que no encajan", "fixing the pieces that don’t fit", "正在修正不合适的部件"),
    "piezas_mirando": _t("mirando qué se puede mejorar", "looking for what to improve", "正在查找可改进之处"),
    "piezas_comparando": _t("comparando con la mejor versión", "comparing with the best version", "正在与最佳版本比较"),
    "piezas_sin_modelo": _t("Para construir con piezas hace falta un modelo de texto. Descarga uno en Modelos.",
                            "Building with pieces needs a text model. Download one in Models.",
                            "用部件构建需要一个文本模型。请在“模型”中下载。"),
    "piezas_modelo_no_ve": _t("{modelo} no ve imágenes. Elige un modelo con visión o quita las imágenes y descríbelo.",
                              "{modelo} can’t see images. Choose a model with vision, or remove the images and describe it.",
                              "{modelo} 无法识别图像。请选择支持视觉的模型，或移除图像并用文字描述。"),
    "piezas_falta_encargo": _t("Escribe qué quieres construir o añade una imagen.", "Write what you want to build or add an image.",
                               "请写下你想构建的内容，或添加一张图像。"),
    "piezas_sin_partida": _t("Esa construcción ya no está en este Mac.", "That build is no longer on this Mac.", "该构建已不在这台 Mac 上。"),
    "piezas_sin_version": _t("Esa versión no se puede usar.", "That version can’t be used.", "该版本无法使用。"),
    "piezas_en_marcha": _t("Espera a que termine o quédate con la mejor versión.", "Wait for it to finish or keep the best version.",
                           "请等待其完成，或保留最佳版本。"),
    "piezas_modelo_callado": _t("{modelo} dejó de responder. Vuelve a intentarlo.", "{modelo} stopped responding. Try again.",
                                "{modelo} 停止响应。请重试。"),
    "piezas_nada": _t("{modelo} no ha conseguido construir nada con ese encargo. Descríbelo con más detalle o prueba con otro modelo.",
                      "{modelo} couldn’t build anything from that. Describe it in more detail or try another model.",
                      "{modelo} 未能根据该要求构建出任何内容。请描述得更详细，或尝试其他模型。"),
    "piezas_sin_cambio": _t("{modelo} no ha sabido hacer ese cambio. Tu objeto sigue como estaba: pídelo de otra manera o de uno en uno.",
                            "{modelo} couldn’t make that change. Your object is as it was: ask for it another way, or one change at a time.",
                            "{modelo} 未能完成该修改。你的对象保持原样：请换一种说法，或每次只改一处。"),
    "piezas_no_le_cabe": _t("El encargo es demasiado largo para {modelo}. Acórtalo, quita imágenes o elige otro modelo.",
                            "The request is too long for {modelo}. Shorten it, remove images, or choose another model.",
                            "该要求对 {modelo} 来说太长。请缩短内容、移除图像，或选择其他模型。"),
    "piezas_programa": _t("Sculta no ha respondido como debe. Repáralo en Motores y vuelve a intentarlo.",
                          "Sculta didn’t respond as it should. Repair it in Engines and try again.",
                          "Sculta 未正常响应。请在“引擎”中修复它，然后重试。"),
    "piezas_sin_exportar": _t("No se ha podido guardar en {formato}. Prueba con otro formato.",
                              "It couldn’t be saved as {formato}. Try another format.", "无法保存为 {formato}。请尝试其他格式。"),
}
