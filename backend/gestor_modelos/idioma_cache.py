"""Textos de lo que comparten los modelos y del almacén común de Hugging Face, en los tres idiomas de Brida."""
from __future__ import annotations


def _t(es: str, en: str, zh: str) -> dict[str, str]:
    return {"es": es, "en": en, "zh-Hans": zh}


TEXTOS = {
    "cache_blob_enlazado": _t("lo enlaza un repositorio de la caché de Hugging Face",
                              "a repository in the Hugging Face cache links to it", "Hugging Face 缓存中的某个仓库正在链接它"),
    "cache_uso_desconocido": _t("no se ha podido comprobar qué repositorios lo usan: {causa}",
                                "couldn’t check which repositories use it: {causa}", "无法确认哪些仓库在使用它：{causa}"),
    "cache_revision_en_imagen": _t("el Estudio usa archivos de la versión anterior: no se borra",
                                   "the Studio uses files from the previous version, so it is kept",
                                   "工作室正在使用旧版本的文件，因此予以保留"),
    "cache_blob_sin_repo": _t("ningún modelo lo usa; si es copia de otro archivo, liberará menos",
                              "no model uses it; if it is a copy of another file, it will free less",
                              "没有模型使用它；如果它是另一个文件的副本，释放的空间会更少"),
    "cache_blob_sin_repo_de": _t("ningún modelo lo usa ya (era de {repos}); si es copia de otro archivo, liberará menos",
                                 "no model uses it anymore (it belonged to {repos}); if it is a copy of another file, it will "
                                 "free less",
                                 "已没有模型使用它（原属于 {repos}）；如果它是另一个文件的副本，释放的空间会更少"),
    "cache_restaurado_incompleto": _t("ha vuelto a su sitio, pero le falta {archivos}: restaura también lo que se limpió después "
                                      "o descárgalo otra vez",
                                      "it is back in place, but {archivos} is missing: restore what was cleaned up afterwards too, "
                                      "or download it again",
                                      "已恢复到原位，但缺少 {archivos}：请同时恢复之后清理的内容，或重新下载"),
    "comparte_mover": _t("comparte archivos con {quien}: moverlo rompería al otro",
                         "it shares files with {quien}: moving it would break the other one",
                         "它与{quien}共用文件：移动它会损坏另一方"),
    "comparte_modelo": _t("modelo «{nombre}»", "model “{nombre}”", "模型“{nombre}”"),
    "comparte_repo": _t("el repo {nombre}", "the {nombre} repository", "仓库 {nombre}"),
    "comparte_revision": _t("otra revisión u otro archivo del repo", "another revision or file of the repository",
                            "该仓库的其他修订版本或文件"),
    "comparte_enlace_duro": _t("otro enlace duro del mismo archivo", "another hard link to the same file", "同一文件的另一个硬链接"),
    "comparte_imagen": _t("la biblioteca de imagen", "the image library", "图像库"),
    "comparte_desconocido": _t("algo que no se ha podido comprobar", "something that couldn’t be checked", "无法确认的内容"),
}
