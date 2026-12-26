"""Los flujos oficiales de ComfyUI: consultarlos, traerlos a Brida, descargar sus modelos, usarlos y quitarlos.

Un flujo se nombra por lo que publica ComfyUI (`flujo`) hasta que se trae; desde entonces se genera con la receta que
queda guardada (`receta`).
"""
from __future__ import annotations

from .contrato import Vista, accion, consulta, textos
from .generacion import (_SEMILLA, _TAMANO, AUDIO_DE_PARTIDA, IMAGEN_DE_PARTIDA, _entero, _generar, _texto,
                         descargar_lote)

AREA = "flujos"
_FLUJO = {"flujo": {"type": "string", "minLength": 1, "maxLength": 120, "description": "El que da flujos_ver."}}
_RECETA = {"receta": {"type": "string", "maxLength": 41, "pattern": "^flujo-[a-z0-9-]{1,35}$",
                      "description": "La que da flujo_ver cuando el flujo ya está traído."}}
_PEDIDO = {"version_contrato": 1, "flujo": "{flujo}"}
_TRAIDO = {"receta": "importado.id", "al_dia": "importado.al_dia", "lote": "importado.lote"}


OPERACIONES = (
    consulta(
        AREA, "flujos_ver", textos("Consultar los flujos de ComfyUI", "Check ComfyUI workflows", "查询 ComfyUI 工作流"),
        "Los flujos oficiales de ComfyUI: qué generan, si ya están en Brida y por qué alguno no se puede usar.",
        "comfyui-flujos --json", dueno="flujos_comfyui", plazo_s=360,
        vista=Vista({"comfyui": "comfyui"}, "flujos", {
            "flujo": "flujo", "titulo": "titulo", "tipo": "tipo", "traido": "importado", "no_se_puede": "motivo.texto"})),
    consulta(
        AREA, "flujo_ver", textos("Consultar un flujo de ComfyUI", "Check a ComfyUI workflow", "查询一个 ComfyUI 工作流"),
        "Qué hace un flujo de ComfyUI, qué hay que darle y qué modelos le faltan.",
        "comfyui-flujos analizar --json-stdin", dueno="flujos_comfyui", plazo_s=360, propiedades=_FLUJO,
        requeridas=("flujo",), entrada=_PEDIDO,
        vista=Vista({"titulo": "titulo", "descripcion": "descripcion", "tipo": "tipo", "no_se_puede": "motivo.texto",
                     **_TRAIDO, "hay_que_darle": "uso.entradas", "ejemplo": "uso.prompt"}, "piezas",
                    {"nombre": "nombre", "repo": "repo", "instalada": "instalada"}, recorte=600)),
    accion(
        AREA, "flujo_traer", textos("Traer un flujo de ComfyUI", "Bring in a ComfyUI workflow", "导入 ComfyUI 工作流"),
        "Trae a Brida un flujo oficial de ComfyUI para poder usarlo, o lo pone al día. No descarga modelos.",
        "comfyui-flujos importar --json-stdin", dueno="flujos_comfyui", plazo_s=360, reversibilidad="si",
        propiedades=_FLUJO, requeridas=("flujo",), entrada=_PEDIDO, vista=Vista({"flujo": "flujo", **_TRAIDO}),
        auditoria={"tipo": "flujo_traer", "flujo": "{flujo}"}),
    accion(
        AREA, "flujo_quitar", textos("Quitar un flujo de ComfyUI", "Remove a ComfyUI workflow", "移除 ComfyUI 工作流"),
        "Quita de Brida un flujo traído de ComfyUI. Sus modelos y lo generado se quedan.",
        "comfyui-flujos quitar --json-stdin", dueno="flujos_comfyui", reversibilidad="si",
        propiedades=_FLUJO, requeridas=("flujo",), entrada=_PEDIDO, vista=Vista({"flujo": "flujo"}),
        auditoria={"tipo": "flujo_quitar", "flujo": "{flujo}"}),
    descargar_lote(
        AREA, "flujo_descargar",
        textos("Descargar los modelos de un flujo", "Download a workflow's models", "下载工作流的模型"),
        "Descarga los modelos que le faltan a un flujo de ComfyUI.",
        {"type": "string", "maxLength": 47, "pattern": "^flujo:flujo-[a-z0-9-]{1,35}$",
         "description": "El que da flujo_ver."}),
    _generar(
        AREA, "flujo_usar", textos("Generar con un flujo de ComfyUI", "Generate with a ComfyUI workflow", "用 ComfyUI 工作流生成"),
        "Genera una imagen, un vídeo o un audio con un flujo de ComfyUI que ya está en Brida.", None,
        {**_RECETA, "prompt": _texto("Qué se quiere."), "negativo": _texto("Qué evitar.", 1000),
         "letra": _texto("La letra de la canción."), **IMAGEN_DE_PARTIDA, **AUDIO_DE_PARTIDA, "segundos": _entero(1, 600),
         **_TAMANO, **_SEMILLA},
        ("receta",), flujo="{receta}"),
    consulta(
        AREA, "comfyui_nodos_ver", textos("Consultar los nodos de los flujos", "Check workflow nodes", "查询工作流节点"),
        "Qué nodos de ComfyUI puede llevar un flujo que se guarde como plantilla.",
        "comfyui-lista-curada --json", dueno="inspector_comfyui",
        vista=Vista({"plantillas": "plantillas.#"}, "nodos", {"nodo": "="})),
    accion(
        AREA, "comfyui_plantilla_guardar",
        textos("Guardar una plantilla de ComfyUI", "Save a ComfyUI template", "保存 ComfyUI 模板"),
        "Guarda un flujo de ComfyUI como plantilla propia.",
        "comfyui-guardar-plantilla --json-stdin", dueno="inspector_comfyui", reversibilidad="no",
        propiedades={"nombre": {"type": "string", "minLength": 1, "maxLength": 80},
                     "flujo": {"type": "string", "minLength": 2, "maxLength": 100_000,
                               "description": "El JSON del flujo exportado."}},
        requeridas=("nombre", "flujo"), entrada={"nombre": "{nombre}", "workflow": "{flujo}"},
        vista=Vista({"archivo": "nombre_archivo", "nodos": "nodos.#", "ya_existia": "ya_existia"}),
        auditoria={"tipo": "comfyui_plantilla_guardar"}),
)
