# Glosario de idiomas de Brida

Cómo se dice cada cosa en la app, la barra, el widget, Atajos, el servicio y el manual. Una palabra, una traducción: si
hace falta otra, se añade aquí con su motivo.

## Reglas

- **Inglés** de Estados Unidos (canceled, initialized), directo y con contracciones: «The engine didn’t start». Los botones,
  en imperativo; los títulos, como una frase, solo con la primera en mayúscula.
- **Chino** simplificado, de tú (你, nunca 您), con puntuación de ancho completo （），：；。 y un espacio entre los
  caracteres y las letras o cifras: «需要 12 GB».
- **Comillas**: «así» en español, “así” en inglés y en chino.
- **Números y unidades**: 12,5 GB en español; 12.5 GB en los otros dos. El porcentaje va pegado (15%) salvo en español (15 %).
- **Fechas y horas**: las da el sistema con el idioma de Brida y la región del Mac. No se escriben a mano.
- **Marcas, formatos y nombres de campos** (GGUF, LoRA, Hugging Face, `job_id`) no se traducen.
- **Plurales**: la frase lleva las dos formas, `%@ {aviso|avisos}`, y la cifra elige (`FormaPlural`). Cada grupo mira la cifra
  que tiene delante; `{2:…}` dice otra. No se escribe «aviso(s)» ni se añade una «s» al vuelo. En chino no hacen falta.
- **Decisiones**: el código compara códigos o el texto original del servicio, nunca uno traducido.

## Términos

| Español | English | 简体中文 | Nota |
|---|---|---|---|
| Abrir | Open | 打开 | |
| Actualizar, actualización | Update | 更新 | Solo instalar algo más nuevo |
| Adaptador publicado | Published adapter | 已发布的适配器 | LoRA entrenada y publicada |
| Ajustes | Settings | 设置 | |
| Almacén | Store | 存储 | |
| Almacenamiento | Storage | 存储 | |
| Archivo | File | 文件 | |
| Asistente | Assistant | 助手 | Asistente de Brida |
| Autopiloto | – | – | Palabra de dentro: en pantalla lo hace «Brida», y se dice qué hace |
| Aviso (de Brida) | Alert | 提醒 | El centro de avisos y los mensajes que se cierran |
| Aviso (de macOS) | Notification | 通知 | El permiso, los tipos y los sonidos |
| Aviso (gravedad) | Warning | 警告 | «Terminó con avisos» |
| Aviso de seguridad | Security advisory | 安全公告 | De una versión publicada |
| Benchmark | Benchmark | 基准测试 | Se conserva el anglicismo en es/en |
| Biblioteca de modelos | Model library | 模型库 | |
| Biblioteca | Library | 模型库 | Carpeta de modelos |
| Borrar | Delete | 删除 | |
| Brida | Brida | Brida | Marca; se conserva |
| Búsqueda por significado | Semantic search | 语义搜索 | También la modalidad «embeddings» |
| Cabe | It fits | 放得下 | Lo contrario de «No cabe» |
| Caché | Cache | 缓存 | |
| Cancelar | Cancel | 取消 | |
| Cargar o encender un modelo | Load | 加载 | |
| Carpeta | Folder | 文件夹 | |
| Cerrar | Close | 关闭 | |
| Civitai | Civitai | Civitai | Marca |
| Clave de Brida | Brida key | Brida 密钥 | |
| Clonación de voz | Voice cloning | 语音克隆 | Clonar una voz de referencia |
| Códec | Codec | 编解码器 | Códec de vídeo o audio |
| Cola | Queue | 队列 | |
| Colección | Collection | 集合 | Conjunto de documentos indexados |
| ComfyUI | ComfyUI | ComfyUI | Marca |
| Comparación | Comparison | 对比 | Comparador de modelos |
| Conectar | Connect | 连接 | Pestaña de Programas |
| Confirmación firmada | Signed confirmation | 签名确认 | |
| Contexto | Context | 上下文 | Contexto del modelo |
| Conversación | Conversation | 对话 | |
| Conversión de voz | Voice conversion | 变声 | Convertir una voz en otra |
| Cuantización | Quantization | 量化 | Con su valor («Cuantización Q4_K_M»). Suelta, se explica: versión comprimida (cuantización) |
| Dataset | Dataset | 数据集 | Conjunto de imágenes de entrenamiento |
| Descargar (traer un archivo) | Download | 下载 | Nunca para la memoria |
| Descargas | Downloads | 下载 | Sección de descargas |
| Dirección (de un servicio) | Address | 地址 | La local compatible con OpenAI; nunca «endpoint» |
| Disco | Disk | 磁盘 | |
| Documento | Document | 文档 | |
| Eliminar | Remove | 移除 | |
| En curso | In progress | 进行中 | |
| Encender y parar un motor o servicio | Start, stop | 启动、停止 | |
| Ensamblar | Assemble | 拼接 | Ensamblar vídeos |
| Épocas | Epochs | 轮次 | Épocas de entrenamiento |
| Error | Error | 错误 | |
| Estado térmico | Thermal state | 热状态 | Estado térmico del equipo |
| Este Mac, el equipo | This Mac | 这台 Mac | Nunca «computer» ni «电脑» |
| Estudio | Studio | 工作室 | Nombre de la sección de creación |
| Estilo (de Brida) | Style | 样式 | El aspecto de la app, en Ajustes |
| Estilo (del Estudio) | Style | 风格 | El de una creación |
| Etiqueta | Tag | 标签 | Filtro o etiqueta de modelo |
| Evaluación | Evaluation | 评估 | Evaluación de memoria o encaje |
| Exportar | Export | 导出 | |
| FFmpeg | FFmpeg | FFmpeg | Herramienta |
| Ficha | Details | 详情 | La de un modelo, un motor o un guardado, dentro de Brida |
| Ficha de origen | Source page | 来源页面 | La que publica Hugging Face o Civitai; su texto es Model card, 模型卡片 |
| Fotograma | Frame | 帧 | Vídeo |
| Fuente | Source | 来源 | Cita de documento o web |
| Galería | Gallery | 画廊 | Sección de resultados |
| Gaussian Splat | Gaussian Splat | 高斯泼溅 | Formato 3D |
| Gestor | Manager | 管理器 | El programa que reparte los modelos |
| GGUF | GGUF | GGUF | Se conserva |
| Glosario de términos fijados | Locked-terms glossary | 固定术语表 | Términos que se conservan al traducir |
| Grupo | Group | 分组 | Agrupación de programas |
| Guarda o guardia de memoria | Memory guard | 内存保护 | |
| Guardar | Save | 保存 | |
| Hecho | Done | 完成 | |
| Hilo (de X) | Thread | 帖子串 | |
| Huella de memoria | Memory footprint | 内存占用 | La huella de un plan es Fingerprint, 指纹 |
| Huella | Fingerprint | 指纹 | La que comprueba un archivo; nunca «hash» ni «SHA-256» |
| Hugging Face | Hugging Face | Hugging Face | Marca y sección del explorador; no se traduce |
| Importar | Import | 导入 | |
| Índice | Index | 索引 | |
| Inicio | Home | 首页 | Panel principal de Brida |
| Instalar | Install | 安装 | |
| Instancia | Instance | 实例 | Instancia detectada de un programa |
| Inventario | Inventory | 清单 | Sección de modelos |
| Lienzo | Canvas | 画布 | |
| Listo | Ready | 就绪 | |
| Llavero | Keychain | 钥匙串 | El de macOS |
| LoRA | LoRA | LoRA | Se conserva |
| Malla | Mesh | 网格 | Modelo 3D |
| Método de generación | Generation method | 生成方式 | El sampler de ComfyUI; la pareja es el planificador |
| Matriz de estados | State matrix | 状态矩阵 | Mapa visual de estados de la interfaz |
| Memoria cableada (wired) | Wired memory | 联动内存 | Como en Monitor de Actividad |
| Memoria | Memory | 内存 | RAM |
| Modelo local | Local model | 本地模型 | |
| Modelo | Model | 模型 | |
| Motor | Engine | 引擎 | El programa que ejecuta el modelo. Si falla él, no se dice «el servicio local» |
| Motores | Engines | 引擎 | Sección de motores de inferencia |
| Muestra | Sample | 样本 | Imagen o ejemplo de Civitai |
| Música | Music | 音乐 | Generación de música |
| No cabe | It doesn’t fit | 放不下 | En la memoria o en el disco |
| Novedades | What's new | 最新动态 | Novedades de modelos y motores |
| Página web | Web page | 网页 | |
| Página | Page | 页面 | |
| Panel | Panel | 面板 | Panel de cifras o de datos |
| Papelera | Trash | 废纸篓 | |
| Parámetros | Parameters | 参数 | |
| Parecidos | Similar | 相似 | Resultados parecidos |
| Pasos de difusión | Diffusion steps | 扩散步数 | Entrenamiento LoRA de imagen |
| Pendiente | Pending | 待处理 | |
| Perfil | Profile | 配置档 | |
| Programas (sección) | Apps | 程序 | Los programas que usan los modelos de Brida; antes, Harnesses. Los identificadores y los enlaces `brida://` siguen igual |
| Planificador | Scheduler | 调度器 | El scheduler de ComfyUI |
| Preajuste | Preset | 预设 | Nunca «preset» en español |
| Primera respuesta | First response | 首次响应 | Lo que tarda en empezar a contestar; nunca «TTFT» ni «primer token» |
| Prompt | Prompt | 提示词 | |
| Prueba de humo | Smoke test | 冒烟测试 | |
| Prueba | Test | 测试 | |
| Quitar de la memoria | Unload from memory | 移出内存 | Nunca «descargar» ni «liberar»; 卸载 es desinstalar. El espacio y la memoria en general sí se liberan: Free, 释放 |
| Razonamiento | Reasoning | 推理 | Bloque de razonamiento del modelo |
| Receta | Recipe | 配方 | Receta de generación |
| Recomendados | Recommended | 推荐 | Modelos recomendados para el equipo |
| Reintentar | Retry | 重试 | |
| Releer | Refresh | 刷新 | Volver a leer lo que ya hay |
| Reparar | Repair | 修复 | |
| Restaurar | Restore | 恢复 | |
| Rueda (wheel) | Wheel | wheel | Paquete de Python |
| Semilla | Seed | 种子 | Semilla de generación |
| Servicio local | Local service | 本地服务 | Backend de Brida |
| Servidor | Server | 服务器 | Servicio de inferencia en marcha |
| Similitud | Similarity | 相似度 | |
| Subtítulos | Subtitles | 字幕 | |
| Tablero | Board | 画板 | Tablero de la Galería |
| Sesión (de Trabajar) | Session | 会话 | Una carpeta, un modelo y su conversación, en una pestaña |
| Terminal | Terminal | 终端 | |
| Término fijado | Locked term | 固定术语 | |
| Texto a voz | Text to speech | 文本转语音 | Síntesis de voz |
| Tiempo real | Real time | 实时 | Voz en tiempo real |
| Token (credencial) | Token | 令牌 | El de una cuenta o un servicio |
| Token (de texto) | Token | token | La unidad que lee y escribe un modelo |
| Trabajar (sección) | Work | 工作 | Nunca «trabajo», que es una tarea en segundo plano (Job, 任务) |
| Transcripción | Transcription | 转写 | |
| Vídeo | Video | 视频 | Generación de vídeo |
| Vigilante | Monitor | 监控程序 | Vigila los motores |
| Vista previa | Preview | 预览 | |
| Volumen | Volume | 卷 | Disco o volumen montado |
| Volver | Back | 返回 | |
| Voz | Voice | 语音 | Sección de voz del Estudio |
