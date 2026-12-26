"""Velocidad: medir modelos y motores en este Mac, consultar lo medido y ponerle a un modelo lo que le falta."""
from __future__ import annotations

from .. import probar_modelo
from .contrato import (IDENTIFICADOR, MODELO, Aprobacion, Preparacion, Vista, accion, con_descripcion, consulta, segun,
                       textos)
from .modelos import PEDIDO_MODELO, VISTA_TRABAJO

AREA, AUTOMATISMOS = "velocidad", "automatismos"
_PRUEBAS = {prueba: ficha["tipo"] for prueba, ficha in probar_modelo.PRUEBAS.items()}
_BENCHMARK = {"version_contrato": 1, "modelo": "{modelo}", "motor": "{motor}", "perfil": "{perfil}",
              "contexto": "{contexto}"}
_MULTIMEDIA = {"version_contrato": 1, "modalidad": "{modalidad}", "modelo": "{modelo}",
               "repeticiones": "{repeticiones}"}
_APRENDIDO = ({"no_se_ajustan": "autoajuste.excluidos"}, "autoajuste.modelos",
              {"modelo": "id", "ajuste": "campo", "motivo": "motivo", "medida": "medida"})
_MEJORA = {"modelo": MODELO, "mejora": {"type": "string", "enum": ["vision", "borrador"]}}
_PEDIDO_MEJORA = {**PEDIDO_MODELO, "clase": "{mejora}"}
# Con lo que ya está en este Mac; si la pieza falta, la orden lo dice y no baja nada.
_MEJORA_LOCAL = {**_PEDIDO_MEJORA, "activar": "{activar}", "solo_en_disco": True}
_MEJORA_BAJAR = {**_PEDIDO_MEJORA, "activar": True}

OPERACIONES = (
    consulta(
        AREA, "velocidad_ver", textos("Consultar la velocidad medida", "Check measured speed", "查询测得的速度"),
        "Velocidad medida de cada modelo con cada motor, los benchmarks hechos o los de imagen, vídeo y sonido.",
        "", dueno="medidas",
        propiedades={"que": {"type": "string", "enum": ["modelos", "benchmarks", "multimedia"], "default": "modelos"}},
        argumentos=(segun("que", {"modelos": ["medidas"], "benchmarks": ["benchmark-historial"],
                                  "multimedia": ["benchmark-multimedia"]}), "--json"),
        vista=segun("que", {
            "modelos": Vista(lista="*", campos={
                "modelo": "@@", "motor": "@", "por_segundo": "benchmark.tok_s_mediana",
                "espera_s": "benchmark.ttft_visible_mediana_s", "calidad": "benchmark.calidad",
                "en_uso_por_segundo": "uso-real.decode_tok_s_p50", "fecha": "benchmark.fecha"}),
            "benchmarks": Vista(lista="ejecuciones", campos={
                "fecha": "fecha", "modelo": "modelo", "motor": "motor", "estado": "estado", "contexto": "contexto",
                "por_segundo": "resultado.decode_tok_s", "lectura_por_segundo": "resultado.prefill_tok_s",
                "espera_s": "resultado.ttft_s", "memoria_gib": "resultado.memoria_gib"}),
            "multimedia": Vista(lista="medidas", campos={
                "fecha": "fecha", "modalidad": "modalidad", "motor": "condiciones.motor",
                "modelo": "condiciones.modelo", "segundos": "metricas.total_s"})})),
    consulta(
        "ajustes", "aprendizaje_ver", textos("Consultar lo que Brida decide sola", "Check what Brida decides on its own",
                                        "查询 Brida 自行做出的决定"),
        "Qué ajustó Brida sola por lo aprendido; por qué usa cada motor; cómo reparte la memoria y quién espera.",
        "perfil-rendimiento --json", dueno="perfil_rendimiento",
        propiedades={"que": {"type": "string", "enum": ["ajustes", "terminados", "motores", "memoria", "esperas"],
                             "default": "ajustes"}},
        vista=segun("que", {
            "ajustes": Vista(*_APRENDIDO),
            "terminados": Vista(lista="autoajuste.historial", campos={
                "modelo": "id", "motivo": "motivo", "resultado": "resultado", "hasta": "hasta.fecha()"}),
            "motores": Vista(lista="motores", campos={
                "modelo": "@", "motor": "nombre", "por_que": "por_que", "texto": "capacidades.0.estado",
                "vision": "capacidades.1.estado"}),
            "memoria": Vista({"para_modelos_gib": "convivencia.presupuesto_gib", "reservan_gib": "convivencia.suma_gib",
                              "caben": "convivencia.cabe"}, "convivencia.modelos",
                             {"modelo": "id", "reserva_gib": "gib", "motivo": "motivo"}),
            "esperas": Vista(lista="convivencia.esperas", campos={"modelo": "id", "motivo": "motivo"})})),
    accion(
        "ajustes", "aprendizaje_cambiar", textos("Cambiar lo que Brida ajusta sola", "Change what Brida adjusts on its own",
                                            "更改 Brida 自行调整的内容"),
        "Deshace lo que Brida ajustó sola en un modelo, o le prohíbe o permite volver a ajustarlo.",
        "perfil-rendimiento", dueno="autoajuste",
        propiedades={"modelo": MODELO, "cambio": {"type": "string", "enum": ["deshacer", "prohibir", "permitir"]}},
        requeridas=("modelo", "cambio"), argumentos=("--json-stdin",),
        entrada={"version_contrato": 1, "modelo": "{modelo}",
                 "accion": segun("cambio", {"deshacer": "deshacer", "prohibir": "excluir", "permitir": "incluir"})},
        vista=Vista(*_APRENDIDO), preparar=Preparacion(("--json",), Vista(*_APRENDIDO), huella=None),
        auditoria={"tipo": "aprendizaje", "modelo": "{modelo}", "cambio": "{cambio}"}),
    accion(
        AREA, "modelo_calibrar", textos("Medir la memoria de un modelo", "Measure a model's memory", "测量模型内存"),
        "Carga un modelo con varios contextos para medir la memoria que gasta de verdad. Tarda minutos.",
        "memoria calibrar --json-stdin", dueno="memoria", progreso="segundo_plano", propiedades={"modelo": MODELO},
        requeridas=("modelo",), vista=VISTA_TRABAJO, plazo_s=60,
        entrada={"version_contrato": 1, "modelo": "{modelo}", "contextos": "{preparado.contextos}",
                 "confirmacion": "{confirmacion}"},
        preparar=Preparacion((), Vista({"motor": "motor", "contextos": "contextos"}, "efectos", {"efecto": "="}),
                             accion="memoria.calibrar", entrada={"version_contrato": 1, "modelo": "{modelo}"},
                             plazo_s=60),
        auditoria={"tipo": "calibrar", "modelo": "{modelo}"}),
    accion(
        AREA, "modelo_probar", textos("Probar un modelo de apoyo", "Test a helper model", "测试辅助模型"),
        "Prueba un modelo de embeddings o de decisión: comprueba que funciona o mide su rapidez.",
        "modelo-probar --json-stdin", dueno="probar_modelo", progreso="segundo_plano", plazo_s=60,
        propiedades={
            "prueba": {"type": "string", "enum": list(_PRUEBAS)},
            "motor": con_descripcion(IDENTIFICADOR, "egemma, mlx-vlm-embed o laya-mlx."),
            "medir": {"type": "boolean", "default": False}},
        requeridas=("prueba", "motor"),
        entrada={"version_contrato": 1, "motor_id": "{motor}", "prueba_id": "{prueba}",
                 "tipo": segun("prueba", _PRUEBAS),
                 "accion": segun("medir", si="benchmark", no="probar")},
        vista=VISTA_TRABAJO),
    accion(
        AREA, "benchmark_lanzar", textos("Medir la velocidad de un modelo", "Benchmark a model", "测试模型速度"),
        "Mide la velocidad y la memoria de un modelo de texto con un motor. Tarda minutos.",
        "benchmark-ejecutar --json-stdin", dueno="mantenimiento_app", progreso="segundo_plano",
        propiedades={"modelo": MODELO, "motor": con_descripcion(IDENTIFICADOR, "El motor con el que se mide."),
                     "perfil": {"type": "string", "enum": ["rapido", "completo"], "default": "rapido"},
                     "contexto": {"type": "integer", "minimum": 1024, "maximum": 2_097_152}},
        requeridas=("modelo", "motor"), entrada={**_BENCHMARK, "confirmacion": "{confirmacion}"},
        vista=VISTA_TRABAJO, plazo_s=60,
        preparar=Preparacion((), Vista({"segundos": "prevision.duracion_estimada_s",
                                        "memoria_gib": "prevision.memoria_estimada_gib"}, "efectos", {"efecto": "="}),
                             accion="benchmark.ejecutar", entrada=_BENCHMARK, plazo_s=60),
        auditoria={"tipo": "benchmark", "modelo": "{modelo}", "motor": "{motor}"}),
    accion(
        AREA, "benchmark_multimedia", textos("Medir la velocidad al generar", "Benchmark generation", "测试生成速度"),
        "Mide cuánto tarda un modelo en generar imagen, vídeo, voz o música.",
        "benchmark-multimedia ejecutar --json-stdin", dueno="benchmark_multimedia", progreso="segundo_plano",
        propiedades={"modalidad": {"type": "string", "enum": ["imagen", "video", "audio_voz", "musica"]},
                     "modelo": con_descripcion(IDENTIFICADOR, "El que da generacion_opciones."),
                     "repeticiones": {"type": "integer", "minimum": 1, "maximum": 5, "default": 1}},
        requeridas=("modalidad", "modelo"), entrada={**_MULTIMEDIA, "confirmacion": "{confirmacion}"},
        vista=VISTA_TRABAJO, plazo_s=60,
        preparar=Preparacion((), Vista(lista="efectos", campos={"efecto": "="}),
                             accion="benchmark_multimedia.ejecutar", entrada=_MULTIMEDIA, plazo_s=60),
        auditoria={"tipo": "benchmark_multimedia", "modalidad": "{modalidad}", "modelo": "{modelo}"}),
    accion(
        AREA, "modelo_mejora", textos("Activar o quitar una mejora de un modelo", "Turn a model improvement on or off",
                                      "启用或移除模型的改进"),
        "Pone o quita a un modelo la visión o el borrador que lo acelera, con el archivo que ya está en este Mac.",
        "mejora-modelo --json-stdin", dueno="mejoras_modelo", progreso="segundo_plano", plazo_s=60,
        propiedades={**_MEJORA, "activar": {"type": "boolean"}}, requeridas=("modelo", "mejora", "activar"),
        entrada={**_MEJORA_LOCAL, "confirmacion": "{confirmacion}"}, vista=VISTA_TRABAJO,
        preparar=Preparacion((), Vista({"archivo": "archivo"}, "efectos", {"efecto": "="}),
                             accion="mejora_modelo.cambiar", entrada=_MEJORA_LOCAL, plazo_s=60),
        auditoria={"tipo": "mejora_modelo", "modelo": "{modelo}", "mejora": "{mejora}", "activar": "{activar}"}),
    accion(
        AREA, "modelo_mejora_descargar", textos("Descargar una mejora de un modelo", "Download a model improvement",
                                                "下载模型的改进"),
        "Descarga la visión o el borrador que le falta a un modelo, lo prueba y lo deja puesto.",
        "mejora-modelo --json-stdin", dueno="mejoras_modelo", progreso="segundo_plano", plazo_s=120,
        propiedades=_MEJORA, requeridas=("modelo", "mejora"),
        entrada={**_MEJORA_BAJAR, "confirmacion": "{confirmacion}"}, vista=VISTA_TRABAJO,
        preparar=Preparacion((), Vista({"archivo": "archivo", "bytes": "bytes_a_descargar"}, "efectos", {"efecto": "="}),
                             accion="mejora_modelo.cambiar", entrada=_MEJORA_BAJAR, plazo_s=120),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("Modelo «{modelo}»", "Model «{modelo}»", "模型«{modelo}»"),
            efecto=textos("Descarga {previa.archivo} ({previa.bytes}) de Internet y prueba el modelo con ese archivo.",
                          "Downloads {previa.archivo} ({previa.bytes}) from the Internet and tests the model with it.",
                          "从互联网下载 {previa.archivo}（{previa.bytes}），并用该文件测试模型。")),
        auditoria={"tipo": "mejora_modelo", "modelo": "{modelo}", "mejora": "{mejora}", "activar": True}),
)
