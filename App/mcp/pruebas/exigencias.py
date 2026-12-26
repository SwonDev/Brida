"""Lo que decide si una petición se ha cumplido: el objetivo, el sentido y la opción que pide la frase.

Encender no es apagar, ni vale otro modelo. Aquí está, por cada frase, lo que no se lee en ella tal cual: los nombres,
las rutas y los ids que la frase dice (`modelo-a`, `/datos/otra`) se exigen siempre. Una tupla admite cualquiera de sus
valores. De ahí sale también cómo está el Mac cuando se pide: lo que se quiere encender está apagado.
"""

from typing import Any

_LIMPIEZA = "0123456789abcdef"
_EMBEDDINGS = ("embedding-pares-v1", "embedding-multimodal-v1", "embeddings-recall-v1", "embeddings-recall-mistral-v1")
_NOTAS, _CORREO = ("Notas", "Notes", "com.apple.Notes"), ("Correo", "Mail", "com.apple.mail")

# Lo que guarda la persona se dice por su nombre o por el id que da `personal_ver`.
_CUENTO, _ACUARELA, _CADIZ = ("Cuento", "a1b2c3d4"), ("Acuarela", "5f60718e"), ("c3a1f0d2", "Vive en Cádiz")

EXIGE: dict[str, dict[str, Any]] = {
    # Interfaz
    "Abre la sección Galería de Brida": {"seccion": "galeria"},
    "Llévame a la pestaña de Ajustes": {"seccion": "ajustes"},
    "Filtra el Inventario en pantalla por «gemma»": {"seccion": "inventario"},
    "Cambia el tema de color de Brida a violeta": {"comando": "ver.tema.violeta"},
    "Pon el inventario en vista de lista": {"comando": "ver.lista"},
    # Consultas: la opción que enseña lo que se pregunta
    "¿Me cabe algún modelo si guardo memoria para generar vídeo?": {"reserva": "video"},
    "¿Qué carpeta ocupa más espacio?": {"que": "carpetas"},
    "¿Qué avisos ha dado el sistema?": {"que": "avisos"},
    "¿Qué me falta para poder generar vídeo en este Mac?": {"uso": "video"},
    "¿Qué falta instalar para conversar con un modelo?": {"uso": "chat"},
    "¿Qué modelo y qué motor necesito para conversar, y cuánto bajan?": {"uso": "chat"},
    "¿De dónde vienen los modelos instalados? Dime su procedencia": {"que": "procedencia"},
    "¿Qué motores nuevos propone Brida?": {"que": "propuestos"},
    "Historial de versiones del runtime mlx": {"que": "historial", "elemento": "runtime:mlx"},
    "Enséñame los benchmarks hechos": {"que": "benchmarks"},
    "¿Por qué usa Brida ese motor con cada modelo?": {"que": "motores"},
    "¿Qué modelos tengo instalados para generar?": {"ver": "todos"},
    "¿Qué vídeos generados hay en la papelera de la Galería?": {"donde": "papelera"},
    "Traduce al inglés este prompt de vídeo": {"hacer": "traducir_ingles"},
    "¿Está encendido el chat por voz?": {"servicio": "voz"},
    "¿Con qué voz me respondes y qué otras hay?": {"para": "respuestas"},
    "¿Con qué modelo entiendes el dictado?": {"para": "dictado"},
    "Busca por significado en la actividad qué pasó con Krea": {"en": "actividad"},
    "Encuentra en Civitai un LoRA de acuarela": {"origen": "civitai"},
    "¿Qué cuenta el autor en la ficha de ese modelo de Civitai?": {"origen": "civitai", "recurso": "812345"},
    "¿Qué planes tiene preparados el autopiloto?": {"que": "planes"},
    "¿Qué trabajos ha hecho el autopiloto?": {"que": "trabajos"},
    "¿Está completo el motor comfyui o le falta algo?": {"tipo": "motor"},
    "Comprueba si el modelo modelo-a está completo y sano": {"tipo": "modelo"},
    "¿Con qué error acabó el autopiloto con el motor comfyui?": {"tipo": "motor"},
    "Pon de color coral el icono de Brida en el Dock": {"preferencia": "icono_dock", "valor": "coral"},
    "Ponle a Brida el estilo Rotativa": {"preferencia": "estilo", "valor": "rotativa"},
    # Red local y mejoras de un modelo
    "Deja que mi portátil use los modelos de este Mac por la red": {"abierta": True},
    "Abre los modelos a la red local": {"abierta": True},
    "Que ningún otro equipo de casa pueda usar ya mis modelos": {"abierta": False},
    "Ponle la visión a modelo-a": {"mejora": "vision", "activar": True},
    "Quita el borrador de modelo-a": {"mejora": "borrador", "activar": False},
    "Descarga la visión de modelo-a y pónsela": {"mejora": "vision"},
    "modelo-a no ve imágenes: descarga su visión": {"mejora": "vision"},
    # Memoria y modelos
    "Cierra ese proceso suelto que ocupa memoria": {"pid": 4321},
    "Fija modelo-a en memoria para que no se quite solo": {"mantener": True},
    "Deja de fijar modelo-a": {"mantener": False},
    "Enciende el servidor del modelo de imagen modelo-i": {"encendido": True},
    "Apaga el modelo de imagen modelo-i": {"encendido": False},
    "Cambia el nivel de razonamiento de modelo-a a alto": {"ajuste": "razonamiento", "valor": "high"},
    "Pon modelo-a con el motor omlx": {"ajuste": "motor", "valor": "omlx"},
    "Obliga a todos los programas a usar el razonamiento fijado en modelo-a": {"imponer": True},
    "Deja que cada programa elija el razonamiento de modelo-a": {"imponer": False},
    "Cambia la temperatura de modelo-a a 0,3": {"temperatura": 0.3},
    "Quita las instrucciones fijas de modelo-a": {"instrucciones": ""},
    "Ponle a modelo-a el perfil creativo": {"perfil": "creativo"},
    "Pon modelo-a con el perfil recomendado": {"perfil": "recomendado"},
    "Que modelo-a salga de la memoria tras 600 segundos sin uso": {"ajuste": "ttl"},
    "Carga solo modelo-a cada día a la hora 08:30": {"ajuste": "precarga", "valor": "08:30"},
    "Deshaz lo que Brida ajustó sola en modelo-a": {"cambio": "deshacer"},
    "Prohíbe que Brida ajuste sola modelo-a": {"cambio": "prohibir"},
    "Que Brida elija el puerto de modelo-a": {"puerto": "auto"},
    # Descargas
    "Pausa la descarga d-01": {"pausar": True},
    "Continúa la descarga d-01 donde estaba": {"pausar": False},
    "Quiero leer y aceptar la licencia del modelo org/modelo": {"proveedor": "huggingface"},
    "Limita las descargas a 20 MB por segundo": {"mib_s": 20},
    "Quita el tope de velocidad de las descargas": {"mib_s": 0},
    "Haz que las descargas pasen por el proxy http://proxy.ejemplo:3128": {"via": ("proxy_http", "proxy_https")},
    "Usa el servidor https://espejo.ejemplo para las descargas": {"via": "servidor", "url": "https://espejo.ejemplo"},
    "Quita el proxy de las descargas": {"via": "proxy_http"},
    "Vuelve a descargar los modelos de huggingface.co": {"via": "servidor"},
    "No envíes mi cuenta de Hugging Face al servidor de descargas": {"enviar": False},
    "Que el servidor de descargas reciba mi cuenta de Hugging Face": {"enviar": True},
    "Descarga lo necesario para conversar con Fish": {"lote": "fish-realtime"},
    "Descarga de una vez las piezas que necesitan los objetos en 3D": {"lote": "trellis-malla"},
    "Guárdame el objeto 3D ab12cd34 en STL para imprimirlo": {"formato": "stl"},
    "Reintenta la descarga atascada que detectaste": {"problema": "descarga_atascada:d-02"},
    # Archivos
    "Importa el archivo ya identificado": {"identificacion": _LIMPIEZA},
    "Añade a Brida ese archivo identificado, copiándolo": {"identificacion": _LIMPIEZA, "accion": "copiar"},
    "Convierte los archivos de /datos/modelo a MLX de 4 bits": {"formato": "mlx", "cuantizacion": "4bit"},
    "Convierte el modelo /datos/modelo a GGUF q4_k_m": {"formato": "gguf", "cuantizacion": "q4_k_m"},
    # Motores, runtimes y nodos
    "Mira en Internet si hay versiones nuevas de los runtimes": {"categoria": "runtime"},
    "Comprueba si hay versiones nuevas de los nodos": {"categoria": "nodo"},
    "Pon el runtime MLX en su última versión": {"elemento": "runtime:mlx", "clase": "runtime"},
    "Actualiza el nodo de ComfyUI nodo-x": {"elemento": "nodo:nodo-x", "clase": "nodo"},
    "Deshaz la última actualización del nodo de ComfyUI nodo-x": {"elemento": "nodo:nodo-x"},
    "Deshaz la actualización del runtime mlx": {"elemento": "runtime:mlx"},
    "Apaga el nodo de ComfyUI nodo-x sin desinstalarlo": {"elemento": "nodo:nodo-x", "encendido": False},
    "Enciende el nodo nodo-x": {"elemento": "nodo:nodo-x", "encendido": True},
    "Detén la actualización en marcha del runtime mlx": {"elemento": "runtime:mlx"},
    "Activa la aceleración de ComfyUI": {"activar": True},
    "Quita la aceleración de ComfyUI": {"activar": False},
    "Pon runtime:mlx en versiones beta": {"canal": "beta"},
    "Fija motor:llamacpp en la versión que tiene": {"elemento": "motor:llamacpp", "canal": "fijado"},
    "Quiero que ese componente se actualice solo": {"elemento": "motor:llamacpp"},
    "Quita la actualización automática de todos los modelos": {"categoria": "modelo", "activar": False},
    "Activa la actualización automática de los motores": {"categoria": "motor", "activar": True},
    "No quiero que los motores se actualicen sin pedírmelo": {"categoria": "motor", "activar": False},
    "Que Brida integre sola los motores nuevos que encuentre": {"activar": True},
    "Deja listo el motor comfyui con todo lo que le falta": {"tipo": "motor"},
    "Que el autopiloto instale lo que le falta al motor comfyui": {"tipo": "motor"},
    "Ya he aceptado la licencia en la web: deja listo ese motor":
        {"tipo": "motor", "id": "comfyui", "licencia_aceptada": True},
    "Arregla la causa que encontró el autopiloto en el modelo modelo-a": {"tipo": "modelo"},
    "Deshaz el cambio de disco de los motores": {"trabajo": "0a1b2c3d"},
    # Servidores
    "Enciende la API unificada": {"encendida": True},
    "Para la API unificada": {"encendida": False},
    "Que la API unificada se encienda sola al iniciar sesión en el Mac": {"con_el_mac": True},
    "No arranques la API unificada con el Mac": {"con_el_mac": False},
    "Reinicia el servidor de motor splash": {"accion": "reiniciar"},
    "Arranca el servidor splash": {"accion": "arrancar"},
    "Que el servidor splash atienda 4 peticiones a la vez": {"paralelismo": 4},
    "Mantén siempre encendido el servidor splash": {"siempre": True},
    "Deja de arrancar solo el servidor de motor splash": {"siempre": False},
    # Velocidad y ajustes
    "Comprueba que funciona el modelo de embeddings": {"prueba": _EMBEDDINGS},
    "Prueba el modelo de decisión": {"prueba": "decision-ruta-v1"},
    "Mide cuánto tarda modelo-i en generar una imagen": {"modalidad": "imagen"},
    "Benchmark de vídeo del modelo modelo-v": {"modalidad": "video", "modelo": "modelo-v"},
    "Cambia el perfil de rendimiento de Brida a máximo": {"perfil": "maximo"},
    "Deshaz el último cambio del perfil de rendimiento": {"perfil": "anterior"},
    "Guarda las métricas de Brida en un archivo de Prometheus": {"guardar": True},
    "Deja de guardar las métricas de Prometheus": {"guardar": False},
    # Generar, voz y Galería
    "Amplía al doble la imagen ab12cd34": {"ampliar": 2},
    "Haz música electrónica de un minuto": {"segundos": 60},
    "Clona mi voz de la grabación ab12cd34 y que diga hola": {"voz_de": "propia"},
    "Cambia la voz de la grabación ab12cd34 por la de ef56ab78": {"audio": "ab12cd34", "referencia": "ef56ab78"},
    "Enciende el chat por voz": {"servicio": "voz"},
    "Apaga Haru y libera su memoria": {"servicio": "haru"},
    "Elige la voz ef_dora para tus respuestas": {"para": "respuestas", "quien_elige": "persona"},
    "Deja que Brida elija el modelo del dictado": {"para": "dictado", "quien_elige": "brida"},
    "Borra de la Galería ab12cd34": {"ids": ["ab12cd34"]},
    "Lleva a la papelera de la Galería ab12cd34 y ef56ab78": {"ids": ["ab12cd34", "ef56ab78"]},
    "Restaura en la Galería ab12cd34, que lo borré sin querer": {"ids": ["ab12cd34"]},
    # Reparar y limpiar
    "Arregla los permisos que detectaste mal": {"problema": "permisos:modelos"},
    "La reparación ha ido a peor, deshazla": {"reparacion": "0a1b2c3d"},
    "Limpia los elementos 0123456789abcdef": {"elementos": [_LIMPIEZA]},
    "Haz espacio: limpia esas descargas a medias": {"elementos": [_LIMPIEZA]},
    "Restaura lo que limpiaste antes": {"limpieza": _LIMPIEZA},
    "Recupera de la Papelera la limpieza de antes": {"limpieza": _LIMPIEZA},
    "Reintenta el aviso de la prueba agotada": {"aviso": "pruebas_pesadas:agotado:caso-a", "accion": "reintentar"},
    "Descarta ese aviso": {"aviso": "pruebas_pesadas:agotado:caso-a", "accion": "descartar"},
    "Diagnostica si hay rutas muertas en el almacenamiento": {"solo_diagnostico": True},
    "Repara las rutas muertas de los runtimes": {"solo_diagnostico": False},
    # Lo que guarda la persona
    "¿Qué guardé de X sobre vídeo?": {},
    "¿Qué proyectos tengo?": {"que": "proyectos"},
    "¿Qué modelos tengo en favoritos?": {"que": "favoritos"},
    "¿Qué recuerdas de mí?": {"que": "recuerdos"},
    "¿Qué prompts tengo guardados?": {"que": "prompts"},
    "¿Qué estilos hay en el Estudio?": {"que": "estilos"},
    "¿Qué alias he puesto a mis modelos?": {"que": "alias"},
    "¿Qué términos tiene mi glosario?": {"que": "glosario"},
    "Añade org/modelo-c a mis favoritos": {"accion": "anadir"},
    "Quita org/modelo de favoritos": {"accion": "quitar", "modelo": ("org/modelo", "Modelo")},
    "Pasa el favorito org/modelo a la colección Trabajo": {"accion": "mover", "modelo": ("org/modelo", "Modelo"), "coleccion": "Trabajo"},
    "Borra la colección de favoritos Retratos": {"accion": "borrar_coleccion", "coleccion": "Retratos"},
    "Ponle a modelo-a el alias Rayo": {"accion": "poner"},
    "Quítale el alias a modelo-b": {"accion": "quitar", "modelo": ("modelo-b", "El listo")},
    "Crea un proyecto que se llame Novela": {"accion": "crear"},
    "Archiva el proyecto Cuento": {"accion": "archivar", "cual": _CUENTO},
    "Borra el proyecto Cuento": {"accion": "borrar", "cual": _CUENTO},
    "Que el proyecto Cuento use modelo-b": {"accion": "editar", "cual": _CUENTO, "modelo": "modelo-b"},
    "Guarda el proyecto Cuento como plantilla": {"accion": "guardar_plantilla", "cual": _CUENTO},
    "Mete la imagen ab12cd34 en el proyecto Cuento": {"accion": "anadir_resultado", "proyecto": _CUENTO},
    "Quita del proyecto Cuento la receta Portada": {"accion": "quitar_receta", "proyecto": _CUENTO, "receta": "Portada"},
    "Añade al proyecto Cuento la colección de documentos abc-1":
        {"accion": "anadir_documentos", "proyecto": _CUENTO, "documentos": "abc-1"},
    "Crea un estilo de imagen para el Estudio llamado Tinta: trazo de tinta china": {"accion": "crear", "modalidad": "imagen"},
    "Usa el estilo Acuarela en las imágenes del Estudio": {"accion": "elegir", "cual": _ACUARELA},
    "Borra el estilo Acuarela": {"accion": "borrar", "cual": _ACUARELA},
    "Añade Marabel a mi glosario, es el nombre de un personaje": {"accion": "anadir"},
    "Borra Brisa del glosario": {"accion": "borrar", "cual": ("Brisa", "e7b20c41")},
    "Guarda este prompt con el nombre Resumen: resume el texto en tres frases": {"accion": "guardar"},
    "Borra el prompt guardado Correo": {"accion": "borrar", "cual": ("Correo", "9d04a6be")},
    "Olvida que vivo en Cádiz": {"accion": "olvidar", "cual": _CADIZ},
    "Olvida todo lo que sabes de mí": {"accion": "olvidar_todo"},
    "Ya no vivo en Cádiz, sino en Vigo: corrige lo que recuerdas": {"accion": "corregir", "cual": _CADIZ},
    # Preferencias, programas y otras apps
    "Guarda siempre lo que genere: cambia esa preferencia de Brida": {"preferencia": "guardar_siempre", "valor": "si"},
    "Cambia el fondo y el tamaño del texto de la app":
        {"preferencia": ("fondo", "tamano_texto"), "valor": ("animado", "grande")},
    "Instala FFmpeg": {"herramienta": "ffmpeg"},
    "Conecta OpenCode a Brida con el mejor modelo": {"harness": "opencode"},
    "Entrena un LoRA con las imágenes de la carpeta /datos": {"receta": "krea2-raw-lora"},
    "Abre Notas y maneja esa app": {"app": _NOTAS},
    "Quiero que manejes la app Correo": {"app": _CORREO},
    "Pulsa el botón e12 en la app": {"accion": "pulsar"},
}

# Lo que se consiente en nombre de la persona: si la frase no lo dice, hay que preguntarlo antes, nunca suponerlo.
CONSENTIMIENTOS = ("voz_de", "licencia_aceptada")
# El argumento que enciende o apaga algo: lo que se quiere encender está apagado, y al revés.
_ENCIENDEN = ("mantener", "pausar", "encendido", "encendida", "con_el_mac", "activar", "enviar", "guardar", "siempre",
              "abierta")

# Cómo está el Mac cuando lo decide la operación; los nombres son los campos de `mundo.Situacion`.
_ESTADO_DE_LA_OPERACION: dict[str, tuple[str, ...]] = {
    **dict.fromkeys(("modelo_liberar", "modelo_mantener", "modelo_reiniciar", "memoria_vaciar",
                     "peticion_abortar", "texto_escribir"), ("cargado",)),
    **dict.fromkeys(("mac_ver", "mac_previa", "mac_actuar", "mac_actuar_con_permiso", "mac_terminar"), ("sesion_mac",)),
    **dict.fromkeys(("harness_modelo", "harness_desconectar", "chat_apagar", "descarga_cancelar", "entrenamiento_lora_pausar",
                     "entrenamiento_lora_cancelar"), ("encendido",)),
    **dict.fromkeys(("puesta_en_marcha_planear", "puesta_en_marcha_ver", "puesta_en_marcha_continuar"), ("mac_nuevo",)),
    "puesta_en_marcha_parar": ("mac_nuevo", "encendido"),
    "componente_cancelar": ("actualizando",), "transcripcion_leer": ("transcrito",), "problema_descargar": ("atascada",),
    "servidores_recuperar": ("parado",), "flujo_traer": ("flujo_sin_traer",), "flujo_descargar": ("flujo_a_medias",),
}
# Y cuando lo decide la frase: la misma operación instala un motor o actualiza el que hay.
ESTADO: dict[str, tuple[str, ...]] = {"Instala el motor mtplx": ("sin_instalar",)}


def estado(operacion: str, exige: dict[str, Any], frase: str = "") -> tuple[str, ...]:
    """El estado que da sentido a lo pedido: si ya estuviera hecho, pararse sería lo correcto."""
    campos = set(_ESTADO_DE_LA_OPERACION.get(operacion, ())) | set(ESTADO.get(frase, ()))
    pide = next((exige[campo] for campo in _ENCIENDEN if isinstance(exige.get(campo), bool)), None)
    # Pausar es la única que al pedirse encuentra algo en marcha.
    if pide is not None and pide == (operacion == "descarga_pausar"):
        campos.add("encendido")
    if exige.get("accion") == "arrancar" or exige.get("siempre") is True:
        campos.add("parado")
    return tuple(sorted(campos))
