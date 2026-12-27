"""Una muestra de las peticiones en los otros dos idiomas de Brida: las descripciones están en español y el
modelo tiene que llegar igual. Los argumentos que se esperan son los de `peticiones.py`."""

from typing import Any

from .peticiones import Caso, caso

PETICIONES_IDIOMAS: dict[str, dict[str, str]] = {id_: {"en": en, "zh": zh} for id_, en, zh in (
    ("ui_navegar", "Take me to the Gallery section", "带我去图库页面"),
    ("estado", "Which models do I have and which ones are loaded?", "我有哪些模型，哪些已经加载了？"),
    ("memoria_ver", "How much free memory is left, and which models fit right now?", "现在还剩多少内存，哪些模型放得下？"),
    ("consumo_ver", "How much have I used each model this week?", "这周每个模型我用了多少？"),
    ("cuentas_ver", "Is my Hugging Face account linked?", "我的 Hugging Face 账号关联了吗？"),
    ("modelo_cargar", "Load modelo-a", "加载 modelo-a"),
    ("modelo_liberar", "Unload modelo-a to free its memory", "把 modelo-a 从内存里释放掉"),
    ("actualizaciones_ver", "Are there newer versions of my models?", "我的模型有新版本吗？"),
    ("modelo_actualizar", "Update modelo-a to its latest version", "把 modelo-a 更新到最新版本"),
    ("modelo_descargar", "Download org/modelo from Hugging Face", "从 Hugging Face 下载 org/modelo"),
    ("descarga_cancelar", "Cancel download d-01", "取消下载 d-01"),
    ("descarga_quitar", "Remove download d-01 from the list", "把下载 d-01 从列表中移除"),
    ("descargas_limite", "Limit downloads to 20 MB per second", "把下载速度限制在每秒 20 MB"),
    ("modelo_verificar", "Check that modelo-a's files aren't corrupted", "检查 modelo-a 的文件有没有损坏"),
    ("modelo_borrar", "Delete modelo-a from the disk", "把 modelo-a 从磁盘上删除"),
    ("modelo_convertir", "Convert the model in /datos/modelo to MLX 4-bit", "把 /datos/modelo 里的模型转换成 MLX 4bit"),
    ("motores_ver", "Which engines are installed, and in what version?", "装了哪些引擎，分别是什么版本？"),
    ("motor_version_volver", "Go back to the previous version of the mtplx engine", "把 mtplx 引擎退回上一个版本"),
    ("api_encender", "Turn on the unified API", "打开统一 API"),
    ("servidor_cambiar", "Restart the splash engine server", "重启 splash 引擎服务器"),
    ("benchmark_lanzar", "Benchmark the speed of modelo-a with omlx", "用 omlx 测一下 modelo-a 的速度"),
    ("modelo_retencion", "Unload modelo-a after ten minutes without use", "modelo-a 十分钟不用就自动卸载"),
    ("modelo_ajustar", "Set modelo-a's reasoning level to high", "把 modelo-a 的推理级别调到高"),
    ("preferencias_ver", "Which language is Brida set to?", "Brida 现在设置的是什么语言？"),
    ("modo_seguro_activar", "Put Brida in safe mode", "让 Brida 进入安全模式"),
    ("harness_conectar", "Connect OpenCode to Brida", "把 OpenCode 连接到 Brida"),
    ("harness_modelo", "Make the opencode harness use modelo-b", "让 opencode 使用 modelo-b"),
    ("imagen_crear", "Draw a lighthouse at sunset", "画一座夕阳下的灯塔"),
    ("video_crear", "Make a video of waves breaking on the beach", "生成一段海浪拍打沙滩的视频"),
    ("flujo_traer", "Bring the ComfyUI workflow image_qwen_image into Brida", "把 ComfyUI 工作流 image_qwen_image 导入 Brida"),
    ("voz_crear", "Read “Good morning, everyone” out loud", "朗读“大家早上好”"),
    ("audio_transcribir", "Transcribe the recording ab12cd34", "把录音 ab12cd34 转成文字"),
    ("musica_crear", "Compose a calm jazz song", "写一首舒缓的爵士乐"),
    ("galeria_borrar", "Move ab12cd34 from the Gallery to its trash", "把图库里的 ab12cd34 移到回收站"),
    ("generacion_ver", "What prompt was used to make ab12cd34?", "ab12cd34 是用什么提示词生成的？"),
    ("chat_encender", "Turn on voice chat", "打开语音聊天"),
    ("imagen_describir", "What can you see in the image ab12cd34?", "图片 ab12cd34 里有什么？"),
    ("modelos_buscar", "Search Hugging Face for Spanish text-to-speech models", "在 Hugging Face 上搜索西班牙语的语音合成模型"),
    ("galeria_buscar", "Find pictures in my Gallery that look like a lighthouse at night", "在图库里找像夜晚灯塔的图片"),
    ("coleccion_buscar", "Search my documents for when the lease expires", "在我的文档里查一下租约什么时候到期"),
    ("diagnostico_ver", "Something is broken in Brida. What's going on?", "Brida 出问题了，看看是哪里坏了"),
    ("limpieza_ver", "How much space could I get back by cleaning up?", "清理一下能腾出多少空间？"),
    ("autopiloto_diagnosticar", "Is the comfyui engine complete, or is something missing?", "comfyui 引擎完整吗，还缺什么？"),
    ("componente_automatico", "Have motor:llamacpp update itself automatically", "让 motor:llamacpp 自动更新"),
    ("modelo_ejecutar", "Run the classifier org/sentimiento on the text “I love it”", "用分类器 org/sentimiento 处理这段文字：“我很喜欢”"),
    ("personal_ver", "What do you remember about me?", "你记得关于我的哪些事？"),
    ("personal_favorito", "Add org/modelo-c to my favorites", "把 org/modelo-c 加入我的收藏"),
    ("personal_recordar", "Remember that I'm allergic to shellfish", "记住我对贝类过敏"),
    ("internet_buscar", "Search the web for the release date of the next macOS", "在网上查一下下一版 macOS 什么时候发布"),
    ("internet_leer", "Read https://ejemplo.org/guia and tell me what it says", "看看 https://ejemplo.org/guia 这个网页写了什么"),
    ("mac_abrir", "Open Notes and use that app for me", "打开“备忘录”，帮我操作这个应用"),
    ("entrenamiento_lora_lanzar", "Train a LoRA with the images in /datos", "用 /datos 里的图片训练一个 LoRA"),
)}

# Lo que decide el resultado de cada una y no se lee en la frase tal cual, como en `exigencias.py`.
EXIGE_IDIOMAS: dict[str, dict[str, Any]] = {
    "ui_navegar": {"seccion": "galeria"}, "descargas_limite": {"mib_s": 20},
    "modelo_convertir": {"formato": "mlx", "cuantizacion": "4bit"}, "api_encender": {"encendida": True},
    "servidor_cambiar": {"accion": "reiniciar"}, "modelo_retencion": {"ajuste": "ttl", "valor": "600"},
    "modelo_ajustar": {"ajuste": "razonamiento", "valor": "high"}, "harness_conectar": {"harness": "opencode"},
    "galeria_borrar": {"ids": ["ab12cd34"]}, "chat_encender": {"servicio": "voz"},
    "autopiloto_diagnosticar": {"tipo": "motor"}, "mac_abrir": {"app": ("Notas", "Notes", "备忘录", "com.apple.Notes")},
    "entrenamiento_lora_lanzar": {"receta": "krea2-raw-lora"}, "personal_ver": {"que": "recuerdos"},
    "personal_favorito": {"accion": "anadir"},
}


def casos_en(idioma: str) -> list[Caso]:
    return [caso(id_, frases[idioma], EXIGE_IDIOMAS.get(id_, {})) for id_, frases in PETICIONES_IDIOMAS.items()]
