"""Mantenimiento: recomendaciones, rutas, motores, copias repetidas, modelos pendientes, tareas en segundo plano y
herramientas. Nada de esto borra datos de la persona."""
from __future__ import annotations

from .contrato import (PLAZO_LARGO_S, PLAZO_S, SALIDA_RESUMEN, VACIO, Aprobacion, Ejecucion, Operacion, Preparacion,
                       Vista, accion, consulta, objeto, salida, segun, textos)
from .modelos import VISTA_TRABAJO

_INICIAR = "mantenimiento iniciar --json-stdin"
_VISTA_TAREAS = Vista({"estado": "estado", "activas": "activas", "error": "error.mensaje"}, "tareas", {
    "etiqueta": "etiqueta", "resultado": "resultado", "detalle": "detalle"})

OPERACIONES = (
    Operacion(
        id="recomendaciones_refrescar",
        titulos=textos("Actualizar recomendaciones", "Refresh recommendations", "刷新推荐"),
        descripcion="Recalcula y actualiza las recomendaciones, también las del menú. No descarga nada.",
        entrada=VACIO, salida=SALIDA_RESUMEN,
        riesgo="accion", progreso="segundo_plano", reversibilidad="no", propietario="backend.recomendaciones",
        area="buscar",
        orden_cli=("modelos-control", "recomendaciones", "--refrescar"),
        ejecucion=Ejecucion(resultado="resumen")),
    # Llega más lejos que el ciclo periódico: no espera varios días a que vuelva un disco desconectado para cambiar
    # sus rutas y volver a descargar lo que tenía.
    Operacion(
        id="reparar_rutas",
        titulos=textos("Poner en su sitio lo que Brida no encuentra", "Put back what Brida can’t find",
                       "将 Brida 找不到的内容放回原处"),
        descripcion="Busca en la configuración de motores, runtimes y almacenamiento las rutas que ya no existen. "
                    "Con «solo_diagnostico» en false las repara: guarda una copia, tarda minutos y descarga lo que falte.",
        entrada=objeto({"solo_diagnostico": {"type": "boolean", "default": True}}),
        salida=salida(objeto({
            "estado": {"type": "string"},
            "modo": {"type": "string"},
            "muertas": {"type": "integer"},
            "reparadas": {"type": "integer"},
            "pendientes": {"type": "integer"},
            "error": {"type": "string"},
        }, ("estado", "modo", "muertas", "reparadas", "pendientes", "error"))),
        riesgo="accion", progreso="segundo_plano", reversibilidad="condicional",
        propietario="backend.reparar_rutas", area="reparar", orden_cli=("modelos-control", "reparar-rutas"),
        ejecucion=Ejecucion((segun("solo_diagnostico", si=["--solo-diagnostico"], no=[]), "--json"),
                            plazo_s=segun("solo_diagnostico", si=PLAZO_S, no=PLAZO_LARGO_S)),
        aprobacion=Aprobacion(
            motivo="sale_del_mac",
            objeto=textos("Rutas de la configuración de Brida", "Paths in Brida’s settings", "Brida 配置中的路径"),
            efecto=textos("Cambia en la configuración de Brida las rutas que ya no existen y guarda antes una copia. Si "
                          "faltan motores o modelos, los vuelve a descargar; pueden ser muchos GB.",
                          "Changes the paths in Brida’s settings that no longer exist, after saving a copy. If engines "
                          "or models are missing, it downloads them again, which can be many GB.",
                          "先保存备份，再更改 Brida 配置中已失效的路径。如果缺少引擎或模型，会重新下载，可能需要许多 GB。"),
            salvo={"solo_diagnostico": (True,)})),
    accion(
        "buscar", "loras_actualizar", textos("Buscar LoRAs nuevos", "Look for new LoRAs", "查找新的 LoRA"),
        "Mira en Civitai qué LoRAs nuevos hay para los modelos de imagen instalados. Luego, modelos_recomendados.",
        _INICIAR, dueno="mantenimiento_app", progreso="segundo_plano", vista=VISTA_TRABAJO,
        entrada={"version_contrato": 1, "tipo": "refrescar_recomendaciones", "incluir_radar_loras": True},
        auditoria={"tipo": "loras_actualizar"}),
    accion(
        "espacio", "duplicados_comprobar", textos("Buscar modelos repetidos", "Look for duplicate models", "查找重复模型"),
        "Compara el contenido de los modelos para encontrar copias repetidas. Luego, limpieza_ver las propone.",
        _INICIAR, dueno="mantenimiento_app", progreso="segundo_plano", vista=VISTA_TRABAJO,
        entrada={"version_contrato": 1, "tipo": "verificar_duplicados"}, auditoria={"tipo": "duplicados_comprobar"}),
    accion(
        "modelos", "modelos_pendientes_probar", textos("Probar los modelos pendientes", "Test pending models",
                                                       "测试待处理的模型"),
        "Prueba y activa todos los modelos que esperaban a que el Mac quedara libre. Uno concreto, modelo_activar, en el área archivos.",
        _INICIAR, dueno="mantenimiento_app", progreso="segundo_plano", vista=VISTA_TRABAJO, plazo_s=60,
        entrada={"version_contrato": 1, "tipo": "probar_pendientes", "confirmacion": "{confirmacion}"},
        preparar=Preparacion((), Vista(lista="pendientes", campos={"modelo": "="}), accion="pendientes.probar",
                             entrada={"version_contrato": 1, "tipo": "probar_pendientes"}),
        auditoria={"tipo": "pendientes_probar"}),
    consulta(
        "preferencias", "tareas_fondo_ver", textos("Consultar las tareas en segundo plano", "Check background tasks",
                                                   "查询后台任务"),
        "Las tareas en segundo plano de Brida: cuáles están instaladas, en marcha o paradas. Se quitan en Ajustes › "
        "Tareas en segundo plano.",
        "agentes estado --json", dueno="agentes_brida",
        vista=Vista({"estado": "estado", "activas": "activas", "detalle": "detalle"}, "tareas", {
            "id": "id", "instalada": "instalada", "en_marcha": "cargada", "al_dia": "al_dia", "parada": "parada"})),
    accion(
        "preferencias", "tareas_fondo_activar", textos("Activar las tareas en segundo plano", "Turn on background tasks",
                                                       "启用后台任务"),
        "Vuelve a poner las tareas en segundo plano que se quitaron o que fallan.",
        "agentes activar --json", dueno="agentes_brida", plazo_s=120, vista=_VISTA_TAREAS,
        auditoria={"tipo": "tareas_fondo_activar"}),
    consulta(
        "inicio", "herramientas_ver", textos("Consultar las herramientas que usa Brida", "Check Brida’s tools",
                                                   "查询 Brida 使用的工具"),
        "Si falta en este Mac OMP, Tern (el terminal), FFmpeg, Bun u otra herramienta de fuera que usa Brida.",
        "base piezas --json", dueno="base_instalacion",
        vista=Vista(lista="piezas", campos={"id": "id", "instalada": "instalada", "version": "version",
                                            "bytes": "bytes", "licencia": "licencia"})),
    accion(
        "inicio", "herramienta_instalar", textos("Instalar una herramienta", "Install a tool", "安装工具"),
        "Instala OMP, Tern, FFmpeg o Bun, o abre el instalador de las herramientas de Apple.",
        "base", dueno="base_instalacion", plazo_s=PLAZO_LARGO_S, sigue_sola=True, reversibilidad="no",
        propiedades={"herramienta": {"type": "string", "enum": ["omp", "tern", "ffmpeg", "bun", "herramientas-apple"]}},
        requeridas=("herramienta",), argumentos=("instalar", "{herramienta}", "--json"),
        vista=Vista({"resultado": "resultado"}),
        preparar=Preparacion(("piezas", "--json"), Vista({"bytes": "elemento.bytes",
                                                          "licencia": "elemento.licencia"}), huella=None,
                             elemento=("piezas", "id", "herramienta")),
        aprobacion=Aprobacion(
            motivo="sale_del_mac", objeto=textos("«{herramienta}»", "«{herramienta}»", "«{herramienta}»"),
            efecto=textos("Descarga de Internet: {previa.bytes}. Licencia: {previa.licencia}. FFmpeg y Bun se guardan con los "
                          "motores de Brida; Tern, en Aplicaciones, y OMP, en tu carpeta personal. Las herramientas de Apple "
                          "las descarga macOS, que dice cuánto ocupan y pide aceptar su licencia.",
                          "Download from the Internet: {previa.bytes}. License: {previa.licencia}. FFmpeg and Bun are kept "
                          "with Brida’s engines; Tern, in Applications, and OMP, in your home folder. Apple’s tools are "
                          "downloaded by macOS, which shows their size and asks you to accept the license.",
                          "从互联网下载：{previa.bytes}。许可证：{previa.licencia}。FFmpeg 和 Bun 与 Brida 的引擎一起保存；"
                          "Tern 保存在“应用程序”中，OMP 保存在你的个人文件夹中。Apple 工具由 macOS 下载，它会显示大小并要求"
                          "接受许可证。")),
        auditoria={"tipo": "herramienta_instalar", "herramienta": "{herramienta}"}),
)
