"""Las áreas en que se reparten las herramientas del Asistente.

Un modelo local solo ve las del núcleo y las de un área a la vez, así que la descripción de cada área es
lo que decide si encuentra la herramienta que le hace falta: dice lo que se puede pedir, no cómo se hace. Lo que
se pide con las mismas palabras va en la misma: todo el disco en una, todos los servidores en otra.
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Mapping

from .contrato import textos

NUCLEO = "nucleo"


@dataclass(frozen=True)
class Area:
    titulos: Mapping[str, str]    # lo que lee la persona
    descripcion: str = ""         # lo que lee el modelo para elegirla; el núcleo no se elige


AREAS: dict[str, Area] = {
    NUCLEO: Area(textos("Interfaz de Brida", "Brida's interface", "Brida 界面")),
    "consultas": Area(
        textos("Estado y consumo", "Status and usage", "状态和用量"),
        "memoria: libre, qué modelos caben, cuánta pedirá uno; trabajos: cómo van o acabaron, detenerlos; qué ha "
        "pasado, avisos, peticiones; consumo; cuentas vinculadas; relaciones de un modelo"),
    "modelos": Area(
        textos("Modelos", "Models", "模型"),
        "cargar, liberar, reiniciar o fijar uno, y cómo van; encender o apagar uno de imagen; vaciar la "
        "memoria; versiones nuevas: actualizar, volver atrás o borrar la anterior; probar los descargados que "
        "esperaban; convertir a GGUF o MLX"),
    "descargas": Area(
        textos("Descargas", "Downloads", "下载"),
        "descargar un modelo que no está en el Mac, de Hugging Face o Civitai; qué bajaría y su licencia; lo que "
        "falta a los de imagen, a Fish o 3D; avance, pausar, seguir, cancelar, quitar de la lista; servidor, "
        "proxy, límite"),
    "archivos": Area(
        textos("Archivos de los modelos", "Model files", "模型文件"),
        "los de un modelo: cuáles son, procedencia, verificar, mover, copiar, restaurar o borrar del disco; los "
        "modelos y archivos de este Mac que Brida aún no usa, como los que bajó otro programa: buscar, "
        "identificar, importar, activar"),
    "motores": Area(
        textos("Motores", "Engines", "引擎"),
        "motores, como ComfyUI: instalar, desinstalar, quitar, actualizar uno o todos, volver atrás; dejar una versión con "
        "avisos; los propuestos; autopiloto: planes, errores, qué le falta a uno o a un modelo e instalarlo"),
    "servidores": Area(
        textos("Servidores", "Servers", "服务器"),
        "servidores de motor, como splash: ver, arrancar, parar, reiniciar, ajustar, cambiar de versión, "
        "registros; los procesos que dejó abiertos otro programa: ver, cerrar; cortar una respuesta"),
    "red": Area(
        textos("Red y puertos", "Network and ports", "网络和端口"),
        "que otras apps o equipos usen los modelos: API unificada, red local; puertos: el de un modelo y el "
        "rango"),
    "velocidad": Area(
        textos("Velocidad", "Speed", "速度"),
        "velocidad y benchmarks de texto, imagen, vídeo o sonido; acelerar ComfyUI; dar a un modelo visión o "
        "borrador; memoria real de un modelo; probar embeddings o decisión"),
    "ajustes": Area(
        textos("Ajustes y perfiles", "Settings and profiles", "设置和配置文件"),
        "de un modelo: razonamiento, contexto, motor, temperatura, instrucciones, perfil, cuánto tarda sin uso en "
        "salir de la memoria y hora de carga; qué ajustó Brida sola en él y por qué usa ese motor"),
    "preferencias": Area(
        textos("Preferencias de Brida", "Brida preferences", "Brida 偏好设置"),
        "aspecto: icono, tema de color, vista de lista o rejilla, tamaño del texto, fondo; idioma, sonidos, "
        "avisos; tareas en segundo plano; guardar métricas; rendimiento de todo Brida: ahorrar o ir al máximo"),
    "inicio": Area(
        textos("Puesta en marcha", "Getting started", "开始使用"),
        "primera puesta en marcha: qué falta para conversar o crear imágenes, vídeo, voz o música, "
        "cómo va, seguir o parar; componentes de Brida, como uv o FFmpeg"),
    "harnesses": Area(
        textos("Programas", "Apps", "程序"),
        "programas (harness), como OMP: abrirlos, conectarlos, modelo; Trabajar en carpetas: sesiones"),
    "generar": Area(
        textos("Imagen y vídeo", "Image and video", "图像和视频"),
        "crear, editar o ampliar una imagen o un dibujo; un vídeo o animar una foto; mejorar un prompt; con qué modelo se "
        "genera"),
    "tresd": Area(
        textos("Objetos 3D", "3D objects", "3D 对象"),
        "objetos y personas en 3D: crear, cambiar, guardar; imágenes para 3D"),
    "flujos": Area(
        textos("Flujos de ComfyUI", "ComfyUI workflows", "ComfyUI 工作流"),
        "flujos de ComfyUI: ver, traer, descargar sus modelos, usar o guardar"),
    "audio": Area(
        textos("Voz, música y sonido", "Voice, music and sound", "语音、音乐和声音"),
        "crear música, efectos de sonido, ambientes y ruido de fondo; decir un texto en voz alta, clonar o cambiar "
        "una voz, transcribir; audios de partida"),
    "galeria": Area(
        textos("Galería", "Gallery", "图库"),
        "la Galería y su papelera: ver, buscar por lo que se ve o suena, describir una imagen, parecidas, cómo se "
        "hizo algo y con qué prompt, generarlo otra vez, borrar, restaurar, guardar o descartar lo temporal; "
        "índice de búsqueda y sus carpetas"),
    "texto": Area(
        textos("Textos y chat por voz", "Text and voice chat", "文本和语音聊天"),
        "voz del Asistente y dictado: qué modelo usan, cambiarlo, medir voces; encender o apagar el chat por voz, "
        "con imágenes o Haru; pedir texto a otro modelo"),
    "buscar": Area(
        textos("Buscar", "Search", "搜索"),
        "recomendar modelos o dejar de proponer uno; buscarlos en Hugging Face, Civitai o Brida, su "
        "ficha y cuantizaciones; por significado en actividad; filtrar pantalla; LoRAs"),
    "internet": Area(
        textos("Internet y X", "Internet and X", "互联网和 X"),
        "buscar en Internet y en X, leer páginas; X: novedades, guardados, marcadores"),
    "personal": Area(
        textos("Tus cosas", "Your things", "你的内容"),
        "favoritos, alias, proyectos, estilos, glosario, prompts, recuerdos"),
    "documentos": Area(
        textos("Tus documentos", "Your documents", "你的文档"),
        "preguntar a colecciones de documentos, carpetas o páginas web"),
    "reparar": Area(
        textos("Diagnóstico y reparación", "Diagnostics and repair", "诊断和修复"),
        "salud de Brida; algo falla, la bloquea o no responde, como un motor: qué es, qué comprobar, repararlo o "
        "deshacerlo; descargas atascadas; modo seguro; rutas que ya no existen; avisos: reintentar, descartar; "
        "informe de ayuda"),
    "espacio": Area(
        textos("Espacio en disco", "Disk space", "磁盘空间"),
        "disco: cuánto queda, qué ocupa cada modelo o carpeta; qué se puede limpiar, como descargas a medias, limpiarlo "
        "o deshacerlo; modelos repetidos; lo que guardan los chats; qué retiene espacio; mover los motores"),
    "automatismos": Area(
        textos("Actualizaciones y automatismos", "Updates and automations", "更新和自动化"),
        "runtimes, como MLX, y nodos de ComfyUI: versiones, actualizar, volver atrás, encender; actualización "
        "automática de motores, runtimes, nodos y modelos: todos o uno, fijar su versión o la beta; integrar solos "
        "los motores nuevos"),
    "ejecutar": Area(
        textos("Ejecutar otros modelos", "Run other models", "运行其他模型"),
        "ejecutar un clasificador u otro modelo sin motor propio y cuáles se pueden"),
    "mac": Area(
        textos("Otras apps del Mac", "Other apps on the Mac", "Mac 上的其他应用"),
        "manejar otra app, como Notas: abrirla, ver, pulsar, escribir; acciones que esperan permiso"),
    "entrenar": Area(
        textos("Entrenar un LoRA", "Train a LoRA", "训练 LoRA"),
        "entrenar un LoRA con imágenes, pausar, seguir; los ya hechos"),
}
