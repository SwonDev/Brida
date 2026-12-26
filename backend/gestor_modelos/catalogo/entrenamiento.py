"""Entrenamiento LoRA de difusión: ensayar, lanzar y llevar el trabajo."""
from __future__ import annotations

from ..limites_entrenamiento import LIMITES, PREDETERMINADOS
from .contrato import VACIO, Aprobacion, Ejecucion, Operacion, objeto, salida, textos

_IDENTIFICADOR = {"type": "string", "maxLength": 64, "pattern": "^[a-z0-9][a-z0-9._-]{0,63}$"}


def _entero(nombre: str, descripcion: str) -> dict:
    minimo, maximo = LIMITES[nombre]
    return {"type": "integer", "minimum": minimo, "maximum": maximo,
            "default": PREDETERMINADOS[nombre], "description": descripcion}


_ENTRADA = objeto({
    "receta": _IDENTIFICADOR,
    "carpeta": {"type": "string", "minLength": 1, "maxLength": 512},
    "steps": _entero("steps", "Pasos de difusión de cada vista previa."),
    "epochs": _entero("epochs", "Épocas del entrenamiento."),
}, ("receta", "carpeta"))
_ENTRADA_TRABAJO = objeto({"trabajo_id": _IDENTIFICADOR}, ("trabajo_id",))
_DATOS = {nombre: "{%s}" % nombre for nombre in _ENTRADA["properties"]}

_TEXTO_CORTO = {"type": "string", "maxLength": 16}
_NUMERO = {"type": ["integer", "string", "null"], "maxLength": 16}
_SALIDA_PLAN = salida(objeto({
    "listo": {"type": "boolean"},
    "pasos": _NUMERO,
    "iteraciones": _NUMERO,
    "descarga": {"type": "string"},
    "motivos": {"type": "array", "items": {"type": "string"}, "maxItems": 8},
    "impedimento": {"type": "string"},
    "error": {"type": "string"},
}, ("listo",)))
_SALIDA_TRABAJO = salida(objeto({
    "trabajo_id": _TEXTO_CORTO,
    "estado": _TEXTO_CORTO,
    "motivo": {"type": "string"},
    "error": {"type": "string"},
}, ("estado",)))
_SALIDA_ESTADO = salida(objeto({
    "recetas": {"type": "array", "items": objeto({
        "id": {"type": ["string", "null"]},
        "nombre": {"type": ["string", "null"]},
        "base_repo": {"type": ["string", "null"]},
        "base_gated": {"type": "boolean"},
        "base_licencia": {"type": ["string", "null"]},
        "base_bytes_aprox": {"type": ["integer", "null"]},
    })},
    "runtime": objeto({
        "instalado": {"type": "boolean"},
        "entrenador": {"type": "boolean"},
        "motivo": {"type": ["string", "null"]},
    }),
    "espacio": objeto({
        "suficiente": {"type": "boolean"},
        "necesario_bytes": {"type": ["integer", "null"]},
    }),
    "memoria": objeto({
        "estado": {"type": "string"},
        "medido": {"type": "boolean"},
    }),
    "trabajos": {"type": "array", "items": objeto({
        "id": {"type": ["string", "null"]},
        "estado": {"type": ["string", "null"]},
        "motivo": {"type": ["string", "null"]},
    })},
    "adaptadores": {"type": "array", "items": objeto({
        "id": {"type": ["string", "null"]},
        "nombre": {"type": ["string", "null"]},
        "licencia": {"type": ["string", "null"]},
    })},
    "error": {"type": ["string", "null"]},
}))

_PROPIETARIO = "backend.entrenamiento_lora"


def _orden(verbo: str, *resto: str) -> tuple[str, ...]:
    return ("modelos-control", "entrenamiento-lora", verbo, *resto)


def _auditoria(accion: str, argumento: str) -> dict:
    return {"tipo": "entrenamiento_lora", "accion": accion, argumento: "{%s}" % argumento}


OPERACIONES = (
    Operacion(
        id="entrenamiento_lora",
        titulos=textos("Consultar el entrenamiento LoRA", "Check LoRA training", "查询 LoRA 训练"),
        descripcion="Recetas de entrenamiento LoRA, si el Mac está listo, trabajos en curso y adaptadores ya entrenados.",
        entrada=VACIO, salida=_SALIDA_ESTADO,
        riesgo="lectura", progreso="inmediato", reversibilidad="si", propietario=_PROPIETARIO, area="entrenar",
        orden_cli=_orden("estado", "--json"), ejecucion=Ejecucion()),
    Operacion(
        id="entrenamiento_lora_planificar",
        titulos=textos("Ensayar un entrenamiento LoRA", "Dry-run a LoRA training", "预演 LoRA 训练"),
        descripcion="Comprueba sin lanzar nada si una carpeta de imágenes y una receta sirven para entrenar un LoRA.",
        entrada=_ENTRADA, salida=_SALIDA_PLAN,
        riesgo="lectura", progreso="inmediato", reversibilidad="si", propietario=_PROPIETARIO, area="entrenar",
        orden_cli=_orden("planificar", "--json-stdin"), ejecucion=Ejecucion(entrada=_DATOS),
        auditoria=_auditoria("planificar", "receta")),
    # Puede descargar decenas de GB con la cuenta de la persona y ocupar el Mac durante horas.
    Operacion(
        id="entrenamiento_lora_lanzar",
        titulos=textos("Lanzar un entrenamiento LoRA", "Start a LoRA training", "启动 LoRA 训练"),
        descripcion="Entrena un LoRA con las imágenes de una carpeta. Tarda horas y puede descargar el modelo base.",
        entrada=_ENTRADA, salida=_SALIDA_TRABAJO,
        riesgo="accion", progreso="segundo_plano", reversibilidad="condicional", propietario=_PROPIETARIO, area="entrenar",
        orden_cli=_orden("lanzar", "--json-stdin"), ejecucion=Ejecucion(entrada=_DATOS),
        aprobacion=Aprobacion(
            motivo="sale_del_mac",
            objeto=textos("Receta «{receta}» con la carpeta «{carpeta}»",
                          "Recipe «{receta}» with the folder «{carpeta}»",
                          "配方 «{receta}»，文件夹 «{carpeta}»"),
            efecto=textos("Entrena un LoRA con la receta «{receta}» y las imágenes de «{carpeta}»: {steps} pasos de "
                          "difusión y {epochs} épocas. {previa.descarga}",
                          "Trains a LoRA with the recipe «{receta}» and the images in «{carpeta}»: {steps} diffusion "
                          "steps and {epochs} epochs. {previa.descarga}",
                          "使用配方 «{receta}» 和 «{carpeta}» 中的图像训练 LoRA：{steps} 个扩散步，{epochs} 轮。"
                          "{previa.descarga}"),
            previa="entrenamiento_lora_planificar"),
        auditoria=_auditoria("lanzar", "receta")),
    Operacion(
        id="entrenamiento_lora_pausar",
        titulos=textos("Pausar un entrenamiento LoRA", "Pause a LoRA training", "暂停 LoRA 训练"),
        descripcion="Pausa el entrenamiento en curso; se puede reanudar desde su último punto guardado.",
        entrada=_ENTRADA_TRABAJO, salida=_SALIDA_TRABAJO,
        riesgo="accion", progreso="inmediato", reversibilidad="si", propietario=_PROPIETARIO, area="entrenar",
        orden_cli=_orden("pausar"), ejecucion=Ejecucion(("{trabajo_id}", "--json")),
        auditoria=_auditoria("pausar", "trabajo_id")),
    Operacion(
        id="entrenamiento_lora_reanudar",
        titulos=textos("Reanudar un entrenamiento LoRA", "Resume a LoRA training", "继续 LoRA 训练"),
        descripcion="Sigue un entrenamiento LoRA pausado.",
        entrada=_ENTRADA_TRABAJO, salida=_SALIDA_TRABAJO,
        riesgo="accion", progreso="segundo_plano", reversibilidad="condicional", propietario=_PROPIETARIO, area="entrenar",
        orden_cli=_orden("reanudar"), ejecucion=Ejecucion(("{trabajo_id}", "--json")),
        auditoria=_auditoria("reanudar", "trabajo_id")),
    # Un trabajo cancelado no se puede reanudar: se pierde lo entrenado desde el principio.
    Operacion(
        id="entrenamiento_lora_cancelar",
        titulos=textos("Cancelar un entrenamiento LoRA", "Cancel a LoRA training", "取消 LoRA 训练"),
        descripcion="Cancela para siempre un entrenamiento LoRA; no se podrá reanudar.",
        entrada=_ENTRADA_TRABAJO, salida=_SALIDA_TRABAJO,
        riesgo="potencialmente_destructiva", progreso="inmediato", reversibilidad="no", propietario=_PROPIETARIO, area="entrenar",
        orden_cli=_orden("cancelar"), ejecucion=Ejecucion(("{trabajo_id}", "--json")),
        aprobacion=Aprobacion(
            motivo="destruye",
            objeto=textos("Entrenamiento «{trabajo_id}»", "Training «{trabajo_id}»", "训练 «{trabajo_id}»"),
            efecto=textos("Cancela el entrenamiento «{trabajo_id}» y no se podrá reanudar. Tus imágenes no se tocan.",
                          "Cancels the training «{trabajo_id}»; it cannot be resumed. Your images are left untouched.",
                          "取消训练 «{trabajo_id}»，之后无法继续。你的图像不会受影响。")),
        auditoria=_auditoria("cancelar", "trabajo_id")),
)
