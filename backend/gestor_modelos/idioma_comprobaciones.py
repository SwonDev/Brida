"""Qué se comprueba tras arreglar una avería y qué se ha visto, en los tres idiomas de Brida.

Son frases enteras: la hoja de «Arreglar» las enseña solas, como resultado."""
from __future__ import annotations


def _t(es: str, en: str, zh: str) -> dict[str, str]:
    return {"es": es, "en": en, "zh-Hans": zh}


_SERVICIO = _t("El servicio está en marcha y responde.", "The service is running and responding.", "服务正在运行并能响应。")

TEXTOS = {
    # ── Lo que se comprobará, en el plan ──
    "averia_descarga_fallida_comprueba": _t("La descarga vuelve a avanzar.", "The download is moving again.", "下载重新开始推进。"),
    "averia_descarga_atascada_comprueba": _t("La descarga avanza o espera su turno.", "The download is moving or waiting its turn.",
                                             "下载正在推进或等待轮到它。"),
    "averia_motor_caido_comprueba": _SERVICIO,
    "averia_motor_colgado_comprueba": _SERVICIO,
    "averia_voz_caida_comprueba": _SERVICIO,
    "averia_haru_caido_comprueba": _SERVICIO,
    "averia_mcode_parado_comprueba": _t("El gestor de modelos está en marcha.", "The model manager is running.",
                                        "模型管理器正在运行。"),
    "averia_generacion_memoria_comprueba": _t("El modelo ya no ocupa memoria.", "The model no longer takes up memory.",
                                              "该模型不再占用内存。"),
    "averia_nvme_no_montado_comprueba": _t("El disco está conectado y es el que elegiste.",
                                           "The drive is connected and it is the one you chose.", "磁盘已连接，并且是你选择的那个。"),
    "averia_cache_corrupta_comprueba": _t("El archivo dañado se ha apartado y lo demás se lee bien.",
                                          "The damaged file is set aside and everything else reads fine.",
                                          "损坏的文件已移开，其余内容可以正常读取。"),
    "averia_permisos_comprueba": _t("Los permisos del archivo son los correctos.", "The file’s permissions are correct.",
                                    "文件权限正确。"),
    "averia_modelo_incompatible_comprueba": _t("El modelo usa el motor nuevo.", "The model uses the new engine.",
                                               "模型使用新的引擎。"),
    # ── Lo que se ha visto ──
    "visto_descarga": _t("La descarga está en «{estado}».", "The download is “{estado}”.", "下载状态为“{estado}”。"),
    "visto_descarga_avanza": _t("La descarga está en «{estado}» y vuelve a avanzar.", "The download is “{estado}” and moving again.",
                                "下载状态为“{estado}”，并重新开始推进。"),
    "visto_descarga_quieta": _t("La descarga está en «{estado}» y no avanza.", "The download is “{estado}” and isn’t moving.",
                                "下载状态为“{estado}”，没有推进。"),
    "visto_servicio_parado": _t("El servicio está parado.", "The service is stopped.", "服务已停止。"),
    "visto_servicio_en_marcha": _t("El servicio sigue en marcha.", "The service is still running.", "服务仍在运行。"),
    "visto_servicio_no_arranca": _t("El servicio no ha arrancado.", "The service didn’t start.", "服务未能启动。"),
    "visto_servicio_responde": _SERVICIO,
    "visto_servicio_mudo": _t("El servicio está en marcha, pero no responde.", "The service is running but not responding.",
                              "服务正在运行，但没有响应。"),
    "visto_gestor_parado": _t("El gestor de modelos está parado.", "The model manager is stopped.", "模型管理器已停止。"),
    "visto_gestor_sigue": _t("El gestor de modelos sigue en marcha.", "The model manager is still running.", "模型管理器仍在运行。"),
    "visto_gestor_en_marcha": _t("El gestor de modelos está en marcha.", "The model manager is running.", "模型管理器正在运行。"),
    "visto_gestor_no_arranca": _t("El gestor de modelos no ha arrancado.", "The model manager didn’t start.", "模型管理器未能启动。"),
    "visto_modelo_cargado": _t("{modelo} vuelve a estar en memoria.", "{modelo} is back in memory.", "{modelo} 已重新载入内存。"),
    "visto_modelo_sigue_cargado": _t("{modelo} sigue en memoria.", "{modelo} is still in memory.", "{modelo} 仍在内存中。"),
    "visto_modelo_libre": _t("{modelo} ya no ocupa memoria.", "{modelo} no longer takes up memory.", "{modelo} 不再占用内存。"),
    "visto_disco_conectado": _t("El disco está conectado.", "The drive is connected.", "磁盘已连接。"),
    "visto_disco_sin_conectar": _t("El disco sigue sin conectar.", "The drive still isn’t connected.", "磁盘仍未连接。"),
    "visto_disco_expulsado": _t("El disco ya no está conectado.", "The drive is no longer connected.", "磁盘已断开连接。"),
    "visto_archivo_se_lee": _t("El archivo dañado se ha apartado y lo demás se lee bien.",
                               "The damaged file is set aside and everything else reads fine.",
                               "损坏的文件已移开，其余内容可以正常读取。"),
    "visto_archivo_ilegible": _t("El archivo sigue sin poder leerse.", "The file still can’t be read.", "该文件仍无法读取。"),
    "visto_archivo_como_antes": _t("El archivo ha vuelto a su sitio, dañado como estaba.",
                                   "The file is back in place, damaged as it was.", "该文件已放回原处，仍为损坏状态。"),
    "visto_archivo_no_vuelve": _t("El archivo no ha vuelto a su sitio.", "The file didn’t go back in place.", "该文件未能放回原处。"),
    "visto_permisos_bien": _t("Los permisos del archivo son los correctos.", "The file’s permissions are correct.", "文件权限正确。"),
    "visto_permisos_mal": _t("Los permisos del archivo son {actual} y deberían ser {esperado}.",
                             "The file’s permissions are {actual} and should be {esperado}.",
                             "文件权限为 {actual}，应为 {esperado}。"),
    "visto_sin_permisos": _t("El archivo no está.", "The file is missing.", "文件不存在。"),
    "visto_motor": _t("El modelo usa {motor}.", "The model uses {motor}.", "模型使用 {motor}。"),
    "visto_motor_otro": _t("El modelo usa {motor} y debería usar {esperado}.", "The model uses {motor} and should use {esperado}.",
                           "模型使用 {motor}，应使用 {esperado}。"),
    "visto_sin_motor": _t("ningún motor", "no engine", "无引擎"),
    "visto_acceso_al_dia": _t("«Acceso almacenamiento» ya es el de esta versión de Brida.",
                              "“Acceso almacenamiento” is now the one from this version of Brida.",
                              "“Acceso almacenamiento”现在是此版本 Brida 附带的程序。"),
    "visto_nada_que_mirar": _t("Brida no sabe comprobar esta reparación.", "Brida can’t check this repair.", "Brida 无法检查此项修复。"),
    "visto_no_se_pudo": _t("No se ha podido comprobar el resultado.", "The result couldn’t be checked.", "无法检查结果。"),
    "reparacion_sin_comprobar": _t("No se ha podido confirmar la reparación. {detalle}", "The repair couldn’t be confirmed. {detalle}",
                                   "无法确认修复结果。{detalle}"),
    "deshecho_sin_comprobar": _t("Se ha deshecho, pero no se ha podido confirmar. {detalle}",
                                 "It was undone, but that couldn’t be confirmed. {detalle}", "已撤销，但无法确认。{detalle}"),
}
