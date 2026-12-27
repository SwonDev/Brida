"""Lo que contestan las consultas de Brida en la prueba de elección: un Mac inventado y siempre el mismo.

Un modelo que consulta antes de actuar necesita una respuesta verosímil para seguir. Aquí están las de todas
las operaciones de lectura, con los campos de su contrato y los mismos nombres que usan las peticiones
(`modelo-a`, `job-01`, `ab12cd34`…). Ninguna dice qué herramienta toca después.
"""

from typing import Any, Iterable, NamedTuple

from brida_mcp import nombres_modelo
from brida_mcp.nucleo import ErrorHerramienta

GIB = 2**30
Datos = dict[str, Any]


class Situacion(NamedTuple):
    """Cómo está el Mac cuando se pide algo. Lo declara cada petición (`exigencias.estado`), nunca su redacción."""

    encendido: bool = False        # lo que se quiere apagar, quitar, pausar o desconectar
    parado: bool = False           # el servidor que se quiere arrancar
    cargado: bool = False
    sesion_mac: bool = False
    actualizando: bool = False
    transcrito: bool = False
    atascada: bool = False
    sin_instalar: bool = False
    mac_nuevo: bool = False        # sin modelos ni motores: es cuando se habla de la puesta en marcha
    flujo_sin_traer: bool = False
    flujo_a_medias: bool = False   # traído, pero sin sus modelos


def situacion(estado: Iterable[str]) -> Situacion:
    return Situacion(**dict.fromkeys(estado, True))


def _flujo(s: Situacion) -> Datos:
    traido = {} if s.flujo_sin_traer else {"receta": _FLUJO, "al_dia": True, "lote": f"flujo:{_FLUJO}"}
    return {"titulo": "Qwen Image", "descripcion": "Crea una imagen a partir de un texto", "tipo": "imagen", **traido,
            "hay_que_darle": "prompt", "elementos": [
                {"nombre": "qwen_image.safetensors", "repo": "Comfy-Org/Qwen-Image", "instalada": not (s.flujo_sin_traer or s.flujo_a_medias)}]}


def _estado(s: Situacion) -> Datos:
    def modelo(id_: str, motor: str, ram: float, activo: bool, **mas: Any) -> Datos:
        return {"id": id_, "nombre": nombres_modelo.visible(id_), "recurso": f"org/{id_}", "motor": motor, "activo": activo, "trabajando": False,
                "ram_gib": ram if activo else None, "contexto": 65536, "vision": False, "razonamiento": "auto", **mas}
    return {"ram_total_gib": 64, "ram_ocupada_gib": 21.4 if s.cargado else 9.8, "elementos": [] if s.mac_nuevo else [
        modelo("modelo-a", "mtplx", 11.6, s.cargado), modelo("modelo-b", "llamacpp", 18.2, False, vision=True),
        modelo("embeddinggemma-2", "egemma", 1.2, False), modelo("laya", "laya-mlx", 0.8, False)]}


def _memoria(s: Situacion) -> Datos:
    return {"total_gib": 64, "en_uso_gib": 21.4 if s.cargado else 9.8, "para_modelos_gib": 41.5,
            "quedan_para_modelos_gib": 29.9 if s.cargado else 41.5, "presion": "normal", "elementos": [] if s.mac_nuevo else [
        {"id": "modelo-a", "nombre": "Modelo A", "cargado": s.cargado, "necesita_gib": 11.6, "cabe_ahora": True, "contexto_max_ahora": 131072},
        {"id": "modelo-b", "nombre": "Modelo B", "cargado": False, "necesita_gib": 18.2, "cabe_ahora": True, "contexto_max_ahora": 65536}]}


def _descargas(s: Situacion) -> Datos:
    estado, mensaje = ("descargando", "") if s.encendido else ("pausada", "En pausa")
    return {"elementos": [] if s.mac_nuevo else [{"id": "d-01", "nombre": "org/modelo", "estado": estado, "hechos_bytes": 4 * GIB,
                           "total_bytes": 9 * GIB, "mensaje": mensaje},
                          *([{"id": "d-02", "nombre": "org/modelo-c", "estado": "atascada", "hechos_bytes": GIB,
                              "total_bytes": 6 * GIB, "mensaje": "No avanza desde hace una hora"}] if s.atascada else [])]}


def _componentes(s: Situacion) -> Datos:
    def pieza(id_: str, instalada: str, disponible: str, **mas: Any) -> Datos:
        return {"id": id_, "instalada": instalada, "disponible": disponible, "canal": "estable", "automatico": False,
                "estado": "al_dia" if instalada == disponible else "desactualizado", **mas}
    return {"elementos": [
        pieza("motor:mtplx", "1.2.0", "1.3.0"), pieza("motor:llamacpp", "b9120", "b9143"),
        pieza("runtime:mlx", "0.40.1", "0.41.0", **({"estado": "actualizando"} if s.actualizando else {})),
        pieza("nodo:nodo-x", "2.1.0", "2.2.0", detalle="encendido" if s.encendido else "apagado")]}


def _motor(id_: str, version: str, disponible: str, **mas: Any) -> Datos:
    return {"id": id_, "version": version, "disponible": disponible, "situacion": "instalado", "salud": "bien",
            "modelos": 3, **mas}


_MOTORES = [
    _motor("mtplx", "1.2.0", "1.3.0", version_con_aviso="1.2.0", aviso="Fallo de seguridad publicado",
           la_decidio_la_persona=True),
    _motor("llamacpp", "b9120", "b9143", salud="no responde"), _motor("motor-x", "0.4.0", "0.4.0"),
    _motor("comfyui", "0.9.2", "0.9.2", situacion="problema", detalle="Está instalado, pero no responde.", salud="aviso")]
_ID = "0123456789abcdef"
_FLUJO = "flujo-image-qwen-image-ab12cd"
_SALUD = [
    {"id": "motores", "categoria": "motores", "estado": "aviso", "causa": "llamacpp no responde", "reparable": True},
    {"id": "espacio", "categoria": "almacenamiento", "estado": "bien"},
    {"id": "modelos", "categoria": "modelos", "estado": "aviso", "causa": "modelo-a tiene un archivo dañado",
     "reparable": True}]
_GENERADAS = [
    {"id": "ab12cd34", "tipo": "imagen", "modo": "txt2img", "modelo": "modelo-i", "estado": "terminada",
     "creada": "2026-12-22T19:04:00", "bytes": 2_400_000},
    {"id": "ef56ab78", "tipo": "video", "modo": "txt2vid", "modelo": "modelo-v", "estado": "terminada",
     "creada": "2026-12-21T10:12:00", "bytes": 18_300_000}]
_DESCRIPCIONES = {"ab12cd34": "Un faro de noche", "ef56ab78": "Olas rompiendo en la playa"}

# Lo que contesta cada consulta según lo que se le pida ver; `None` es lo que da sin elegir nada.
_POR_VISTA: dict[str, tuple[str, dict[str | None, Datos | None]]] = {
    "componentes_ver": ("que", {
        None: None,
        "historial": {"elementos": [{"id": "s-1", "creado": "2026-12-01", "motivo": "actualizar", "version": "2.0.0"}]}}),
    "motores_ver": ("que", {
        None: None, "novedades": {"elementos": [{"nombre": "Motor X", "recurso": "org/motor-x", "fecha": "2026-12-19"}]},
        "propuestos": {"integra_solo": False, "elementos": [
            {"id": "motor-x", "nombre": "Motor X", "recurso": "org/motor-x", "estado": "propuesto", "version": "0.4.0",
             "licencia": "MIT"}]}}),
    "disco_ver": ("que", {
        None: {"libre_bytes": 410 * GIB, "total_bytes": 1862 * GIB, "montado": True, "elementos": [
            {"nombre": "modelo-b", "bytes": 18 * GIB, "usado_por": 1, "sin_uso": False},
            {"nombre": "modelo-a", "bytes": 11 * GIB, "usado_por": 2, "sin_uso": False}]},
        "carpetas": {"libre_bytes": 410 * GIB, "elementos": [
            {"nombre": "huggingface", "bytes": 210 * GIB}, {"nombre": "comfyui", "bytes": 96 * GIB}]},
        "huggingface": {"libre_bytes": 410 * GIB, "elementos": [{"repo": "org/modelo-a", "bytes": 11 * GIB}]},
        "ollama": {"libre_bytes": 410 * GIB, "elementos": []}, "huerfanos": {"libre_bytes": 410 * GIB, "elementos": []}}),
    "actividad_ver": ("que", {
        None: {"elementos": [{"fecha": "2026-12-23T09:10:00", "tipo": "reinicio", "titulo": "Modelo reiniciado",
                              "objeto": "modelo-a", "resultado": "bien", "trabajo": "job-01"},
                             {"fecha": "2026-12-22T18:00:00", "tipo": "mudanza", "titulo": "Motores en otro disco",
                              "resultado": "bien", "trabajo": "0a1b2c3d", "reversible": True}]},
        "avisos": {"elementos": [
            {"id": "pruebas_pesadas:agotado:caso-a", "fecha": "2026-12-23T08:00:00", "gravedad": "aviso",
             "tipo": "prueba", "resumen": "La prueba de caso-a agotó sus intentos"}]},
        "peticiones": {"elementos": [{"id": "0123456789ab", "instancia": "splash", "modelo": "modelo-a",
                                      "motor": "splash", "fase": "generando", "segundos": 41}]}}),
    "cuentas_ver": ("comprobar", {
        None: {"hf_vinculada": True, "hf_usuario": "persona", "civitai_vinculada": False},
        "hf": {"cuenta": "hf", "vinculada": True, "estado": "valida", "usuario": "persona", "alcance": "lectura"},
        "civitai": {"cuenta": "civitai", "vinculada": False, "estado": "sin_vincular"}}),
    "modelos_recomendados": ("que", {
        None: {"elementos": [
            {"recurso": "org/modelo", "motor": "mtplx", "bytes": 9 * GIB, "contexto": 131072, "memoria_gib": 12.5,
             "por_segundo": 88, "licencia": "apache-2.0", "motivo": "Cabe con holgura y es el más rápido"}]},
        "catalogo": {"elementos": [{"id": "modelo-c", "nombre": "Modelo C", "estado": "sin_instalar",
                                    "recurso": "org/modelo-c", "motor": "mtplx", "licencia": "apache-2.0"}]},
        "loras": {"mirado": "2026-12-20", "estado": "al_dia", "elementos": [
            {"recurso": "812345", "nombre": "Luz de cine", "para": "Krea 2", "bytes": 220_000_000}]}}),
    "archivos_locales_ver": ("que", {
        None: {"elementos": [{"nombre": "x.gguf", "ruta": "/datos/x.gguf", "bytes": 5 * GIB,
                              "cuantizacion": "q4_k_m"}]},
        "procedencia": {"sin_origen": 0, "elementos": [
            {"nombre": "modelo-a", "origen": "huggingface", "recurso": "org/modelo-a", "motor": "mtplx"}]}}),
    "velocidad_ver": ("que", {
        None: {"elementos": [{"modelo": "modelo-a", "motor": "mtplx", "por_segundo": 92.4, "espera_s": 0.4,
                              "fecha": "2026-12-18"}]},
        "multimedia": {"elementos": [{"modelo": "modelo-i", "segundos": 21}, {"modelo": "modelo-v", "segundos": 340}]}}),
    "aprendizaje_ver": ("que", {
        None: {"no_se_ajustan": [], "elementos": [{"modelo": "modelo-a", "ajuste": "contexto",
                                                   "motivo": "Casi nunca pasa de 20000", "medida": "+14 %"}]},
        "terminados": {"elementos": []},
        "motores": {"elementos": [{"modelo": "modelo-a", "motor": "mtplx", "por_que": "Es el más rápido medido"}]},
        "memoria": {"para_modelos_gib": 48, "reservan_gib": 11.6, "caben": True, "elementos": []},
        "esperas": {"elementos": []}}),
    "generacion_opciones": ("ver", {
        None: {"elementos": [
            {"para": "imagen", "modelo": "modelo-i", "listo": True}, {"para": "video", "modelo": "modelo-v", "listo": True},
            {"para": "voz", "modelo": "kokoro", "listo": True}, {"para": "musica", "modelo": "ace-music", "listo": True}]},
        "todos": {"elementos": [
            {"modelo": "krea2.safetensors", "clase": "checkpoints", "sirve_para": "imagen"},
            {"modelo": "modelo-i", "clase": "checkpoints", "sirve_para": "imagen"},
            {"modelo": "modelo-v", "clase": "video", "sirve_para": "video"},
            {"modelo": "kokoro", "clase": "tts", "voces": "ef_dora, em_alex", "idiomas": "es, en, zh"}]}}),
    "voces_ver": ("para", {
        None: {"modelo": "kokoro", "voz": "em_alex", "motivo": "La más rápida en español", "elige_brida": False,
               "idioma": "es", "medido": "2026-12-10", "elementos": [
                   {"modelo": "kokoro", "voces": "ef_dora, em_alex", "habla_tu_idioma": True},
                   {"modelo": "fish", "voces": "", "habla_tu_idioma": True}]},
        "dictado": {"modelo": "parakeet", "motivo": "El que menos se equivoca", "elige_brida": False, "idioma": "es",
                    "elementos": [{"modelo": "parakeet", "habla_tu_idioma": True},
                                  {"modelo": "whisper", "habla_tu_idioma": True}]}}),
    "modelos_buscar": ("origen", {
        None: {"elementos": [{"recurso": "org/modelo", "tarea": "text-generation", "licencia": "apache-2.0",
                              "pide_permiso": False, "descargas": 120_400, "instalado": False}]},
        "civitai": {"elementos": [{"recurso": "812345", "nombre": "Luz de cine", "tipo": "LORA", "base": "Krea 2",
                                   "bytes": 220_000_000, "instalado": False}]}}),
    "personal_ver": ("que", {
        None: None,
        "favoritos": {"grupos": "Retratos, Trabajo", "elementos": [
            {"id": "org/modelo", "nombre": "Modelo", "coleccion": "Retratos", "fecha": "2026-12-01"}]},
        "alias": {"elementos": [{"id": "modelo-b", "nombre": "El listo"}]},
        "proyectos": {"grupos": "En blanco", "elementos": [
            {"id": "a1b2c3d4", "nombre": "Cuento", "texto": "Escribe para niños", "modelo": "modelo-a", "recetas": "Portada",
             "color": "tinta", "fecha": "2026-12-20", "activo": True}]},
        "estilos": {"elementos": [{"id": "5f60718e", "nombre": "Acuarela", "texto": "acuarela suave", "modalidad": "imagen",
                                   "activo": False}]},
        "glosario": {"elementos": [{"id": "e7b20c41", "nombre": "Brisa", "categoria": "nombre_propio", "ambito": "ambas",
                                    "activo": True}]},
        "prompts": {"elementos": [{"id": "9d04a6be", "nombre": "Correo", "texto": "Contesta este correo con amabilidad"}]},
        "recuerdos": {"elementos": [{"id": "c3a1f0d2", "texto": "Vive en Cádiz", "fecha": "2026-12-02"},
                                    {"id": "71be09aa", "texto": "Prefiere respuestas cortas", "fecha": "2026-12-05"}]}}),
    "autopiloto_ver": ("que", {
        None: {"disco_conectado": True, "elementos": [
            {"plan": _ID, "para": "comfyui", "estado": "preparado", "vigente": True, "ensayo": "bien"}]},
        "trabajos": {"elementos": [
            {"trabajo": "0a1b2c3d", "para": "mudanza de motores", "estado": "terminado", "paso": "comprobar"},
            {"trabajo": "9f8e7d6c", "para": "comfyui", "estado": "error", "paso": "probar"}]}}),
}

_FIJAS: dict[str, Datos] = {
    "salud_ver": {"estado": "aviso", "puntuacion": 82, "comprobado": "2026-12-23T09:00:00", "elementos": _SALUD},
    "consumo_ver": {"dias": 7, "regresiones": 0, "elementos": [
        {"periodo": "7 días", "modelo": "modelo-a", "motor": "mtplx", "peticiones": 214, "entrada": 910_000,
         "salida": 120_000, "por_segundo": 90.1, "espera_s": 0.5}]},
    "registros_ver": {"estado": "ok", "omitidas": 0, "elementos": [
        {"linea": "09:12:01 petición atendida en 1,2 s"}, {"linea": "09:14:40 modelo-a cargado"}]},
    "base_estado": {"sanos": 9, "ausentes": 0, "inaccesibles": 0, "elementos": [
        {"id": "python", "estado": "sano", "version": "3.14.2", "origen": "brida"},
        {"id": "uv", "estado": "sano", "version": "0.11.8", "origen": "brida"}]},
    "base_version": {"estado": "actual", "ultima": "0.12.1", "elementos": []},
    "cargas_ver": {"elementos": [{"modelo": "modelo-a", "accion": "reiniciar", "estado": "terminada",
                                  "contexto": 65536, "trabajo": "job-01"}]},
    "modelo_prever": {"motor": "mtplx", "configurado": 65536, "maximo": 262144, "requiere_liberar": False,
                      "elementos": [{"contexto": 65536, "pedira_gib": 11.6, "cabe_ahora": True, "puede_cargar": True},
                                    {"contexto": 131072, "pedira_gib": 14.9, "cabe_ahora": True, "puede_cargar": True}]},
    "actualizaciones_ver": {"elementos": [
        {"id": "modelo-a", "estado": "disponible", "instalada": "a1b2c3", "disponible": "d4e5f6",
         "recurso": "org/modelo-a"}, {"id": "modelo-b", "estado": "al_dia", "instalada": "99aa00"}]},
    "modelo_variantes": {"estado": "ok", "recurso": "org/modelo-a", "elegida": "4bit", "elementos": [
        {"variante": "4bit", "bytes": 9 * GIB}, {"variante": "8bit", "bytes": 17 * GIB}]},
    "descarga_planear": {"bytes": 9 * GIB, "libre_bytes": 410 * GIB, "motor": "mtplx", "licencia": "apache-2.0",
                         "cabe_ahora": True, "memoria_gib": 12.5, "contexto": 131072,
                         "elementos": [{"archivo": "model.safetensors", "bytes": 9 * GIB}]},
    "puesta_en_marcha_planear": {"estado": "planeada", "descarga_bytes": 12 * GIB, "cabe": True, "elementos": [
        {"uso": "chat", "estado": "falta", "modelo": "org/modelo", "memoria_minima_gib": 16}]},
    "modelos_tamano": {"bytes": 29 * GIB, "libre_bytes": 410 * GIB, "elementos": [
        {"modelo": "modelo-a", "bytes": 11 * GIB, "liberaria_bytes": 10 * GIB, "protegido": False},
        {"modelo": "modelo-b", "bytes": 18 * GIB, "liberaria_bytes": 18 * GIB, "protegido": False}]},
    "modelo_archivos": {"bytes": 11 * GIB, "liberaria_bytes": 10 * GIB, "elementos": [
        {"archivo": "model.safetensors", "bytes": 10 * GIB, "para": "pesos", "compartido": False},
        {"archivo": "tokenizer.json", "bytes": 17_000_000, "para": "texto", "compartido": True}]},
    "conversion_formatos": {"elementos": [
        {"formato": "gguf", "cuantizaciones": "q4_k_m, q5_k_m, q8_0", "motor": "llamacpp"},
        {"formato": "mlx", "cuantizaciones": "4bit, 6bit, 8bit", "motor": "mtplx"}]},
    "servidor_ver": {"version": "1.9.0", "conmutable": True, "elementos": [{"version": "1.9.0"}, {"version": "1.8.0"}]},
    "perfiles_ver": {"elementos": [{"modelo": "modelo-a", "activo": True, "personalizado": True, "temperatura": 0.7,
                                    "top_p": 0.95, "contexto": 65536, "instrucciones": "Responde en español."}]},
    "rendimiento_ver": {"activo": "equilibrado", "ram_gib": 64, "se_puede_volver": True, "elementos": [
        {"perfil": "economico", "para_apps_gib": 16, "para_modelos_gib": 32.8},
        {"perfil": "equilibrado", "para_apps_gib": 8, "para_modelos_gib": 40.8},
        {"perfil": "maximo", "para_apps_gib": 4, "para_modelos_gib": 44.8}]},
    "imagenes_de_partida": {"elementos": [
        {"id": "ab12cd34", "de": "galeria", "fecha": "2026-12-22", "bytes": 2_400_000}]},
    "imagenes_para_3d": {"elementos": [
        {"id": "ab12cd34", "de": "galeria", "fecha": "2026-12-22", "bytes": 2_400_000}]},
    "audios_de_partida": {"elementos": [
        {"id": "ab12cd34", "de": "estudio", "fecha": "2026-12-22", "bytes": 900_000},
        {"id": "ef56ab78", "de": "estudio", "fecha": "2026-12-20", "bytes": 700_000}]},
    "transcripcion_leer": {"estado": "terminado", "texto": "Hola, esto es una prueba de la grabación."},
    "comfyui_nodos_ver": {"plantillas": 4, "elementos": [{"nodo": "KSampler"}, {"nodo": "VAEDecode"}]},
    "galeria_ver": {"hay": 2, "elementos": _GENERADAS},
    "prompt_mejorar": {"estado": "listo", "texto": "Un faro de piedra al anochecer, luz cálida, mar en calma"},
    "imagen_describir": {"texto": "Un faro blanco sobre un acantilado, de noche."},
    "brida_buscar": {"modo": "significado", "elementos": [
        {"nombre": "Modelo B", "id": "modelo-b", "de": "instalado", "cabe": True, "motor": "llamacpp",
         "texto": "Bueno para programar"},
        {"nombre": "Modelo A", "id": "modelo-a", "de": "instalado", "cabe": True, "motor": "mtplx",
         "texto": "Rápido, para conversar"}]},
    "modelo_ficha": {"tarea": "text-generation", "licencia": "apache-2.0", "bytes": 9 * GIB, "pide_permiso": False,
                     "cabe_ahora": True, "instalado": False, "texto": "Modelo de texto general en varios idiomas."},
    "galeria_buscar": {"indice_del": "2026-12-22", "buscables": 340, "elementos": [
        {"id": "ab12cd34", "tipo": "imagen", "fecha": "2026-12-22", "descripcion": "Un faro de noche", "parecido": 0.81},
        {"id": "ef56ab78", "tipo": "video", "fecha": "2026-12-21", "descripcion": "Olas rompiendo en la playa",
         "parecido": 0.79}]},
    "imagenes_parecidas": {"sin_mirar": 0, "elementos": [{"id": "cd34ef56", "tipo": "imagen", "parecido": 0.77}]},
    "relaciones_ver": {"nombre": "modelo-a", "elementos": [
        {"relacion": "usa", "id": "motor:mtplx", "nombre": "mtplx"},
        {"relacion": "usado_por", "id": "programa:opencode", "nombre": "OpenCode"}]},
    "puertos_ver": {"desde_el": 8810, "hasta_el": 8889, "elementos": [
        {"programa": "OMP", "puerto": 8792, "de_fabrica": 8792, "sin_actualizar": False}]},
    "modelo_cabe": {"cabe": False, "pide_gib": 212.4, "maximo_gib": 48.0, "bytes": 190 * GIB, "motivo": "memoria"},
    "x_guardados_ver": {"guardados_en_total": 2, "sin_resumir": 0, "elementos": [
        {"autor": "@ejemplo", "guardado": "2026-12-21T20:10:00+00:00", "tema": "video", "resumen": "Un modelo de vídeo nuevo",
         "texto": "Vídeo de 10 segundos en local", "nombra": "Modelo V", "enlace": "https://x.com/ejemplo/2"},
        {"autor": "@otra", "guardado": "2026-12-19T08:00:00+00:00", "tema": "imagen", "resumen": "Un LoRA de acuarela",
         "texto": "Acuarela para Krea 2", "enlace": "https://x.com/otra/7"}]},
    "x_leer": {"elementos": [
        {"autor": "ejemplo", "fecha": "2026-12-23T09:00:00+00:00", "texto": "Qwen 4 va muy bien en un Mac", "me_gusta": 120,
         "enlace": "https://x.com/ejemplo/status/9"}]},
    "x_descubrir_ver": {"encendido": True, "buscado": "2026-12-23T08:00:00+00:00", "elementos": [
        {"que_es": "repositorio", "titulo": "ejemplo/blood-visor", "descripcion": "Un visor de PDF escrito en Blood", "interes": "Blood",
         "fecha": "2026-12-20", "enlace": "https://github.com/ejemplo/blood-visor", "estrellas": 240, "sin_ver": True}]},
    "x_guardado_anotar": {"cambiadas": 1, "elementos": [
        {"enlace": "https://x.com/ejemplo/status/2", "favorita": True, "etiquetas": "vídeo", "etiquetas_antes": "vídeo"}]},
    "x_novedades": {"recogidas": "2026-12-23", "canal": "bien", "elementos": [
        {"tema": "MTPLX", "autor": "@ejemplo", "fecha": "2026-12-22", "texto": "Nueva versión 1.3",
         "enlace": "https://x.com/ejemplo/1"}]},
    "colecciones_ver": {"elementos": [{"id": "abc-1", "nombre": "Contratos", "estado": "lista", "archivos": 24,
                                       "carpetas": "/datos/contratos", "actualizada": "2026-12-20"}]},
    "coleccion_buscar": {"coleccion": "Contratos", "elementos": [
        {"archivo": "alquiler.pdf", "pagina": 3, "texto": "El contrato vence el 30 de junio de 2027.", "parecido": 0.84}]},
    "coleccion_ver": {"nombre": "Contratos", "estado": "lista", "hechos": 24, "de": 25, "archivos": 24,
                      "se_revisa": True, "elementos": [{"archivo": "anexo.pdf", "motivo": "No se pudo leer"}]},
    "indice_ver": {"estado": "al_dia", "actualizado": "2026-12-22", "archivos": 345, "buscables": 340, "con_error": 5},
    "indice_carpetas_ver": {"elementos": [{"carpeta": "/datos/galeria", "de": "brida", "archivos": 300},
                                          {"carpeta": "/datos/fotos", "de": "persona", "archivos": 40}]},
    "diagnostico_ver": {"elementos": [
        {"problema": "motor_caido:llamacpp", "titulo": "llamacpp no responde", "gravedad": "alta",
         "causa": "El proceso terminó", "reparable": True, "arreglo": "Volver a arrancarlo", "descarga": False},
        {"problema": "modelo_corrupto:modelo-a", "titulo": "modelo-a tiene un archivo dañado", "gravedad": "media",
         "causa": "La huella no coincide", "reparable": True, "arreglo": "Bajar ese archivo", "descarga": True},
        {"problema": "permisos:modelos", "titulo": "Una carpeta de modelos no deja escribir", "gravedad": "media",
         "causa": "Permisos cambiados", "reparable": True, "arreglo": "Devolver los permisos", "descarga": False},
        {"problema": "descarga_atascada:d-02", "titulo": "Una descarga no avanza", "gravedad": "baja",
         "causa": "La conexión se cortó", "reparable": True, "arreglo": "Reintentarla", "descarga": True}]},
    "limpieza_ver": {"recuperable_bytes": 14 * GIB, "va_a_la_papelera": True, "elementos": [
        {"id": _ID, "tipo": "descarga_a_medias", "bytes": 9 * GIB, "motivo": "Se dejó a medias", "se_puede": True},
        {"id": "fedcba9876543210", "tipo": "revision_antigua", "bytes": 5 * GIB, "motivo": "Hay otra más nueva",
         "se_puede": True}]},
    "procesos_sueltos_ver": {"elementos": [{"pid": 4321, "ram_gib": 7.4, "puertos": "8080"}]},
    "chats_en_disco_ver": {"limite_gib": 60, "limite_automatico": True, "bytes": 12 * GIB, "elementos": [
        {"modelo": "Modelo A", "motor": "MTPLX", "bytes": 12 * GIB, "limite_gib": 60, "en_marcha": False}]},
    "espacio_retenido_ver": {"bytes": 3 * GIB, "elementos": [
        {"programa": "Splash", "bytes": 3 * GIB, "modelo": "Modelo A", "que_hacer": "Se libera al apagarlo"}]},
    "salud_informe": {"version": "0.9", "sistema": "macOS 27.2", "arquitectura": "arm64", "estado": "aviso",
                      "puntuacion": 82, "motores": 4, "elementos": [{"id": "motores", "estado": "aviso"}]},
    "herramientas_ver": {"elementos": [
        {"id": "ffmpeg", "instalada": False, "bytes": 80_000_000}, {"id": "bun", "instalada": True, "version": "1.4"}]},
    "autopiloto_diagnosticar": {"estado": "incompleto", "causa": "falta_componente", "motivo": "Falta un componente",
                                "reparable": True, "elementos": [{"mira": "archivos", "encuentra": "Falta uno"}]},
    "autopiloto_registros": {"elementos": [{"trabajo": "0a1b2c3d", "tipo": "instalar", "estado": "error",
                                            "paso": "probar", "fallo": "La prueba agotó el tiempo"}]},
    "modelos_ejecutables": {"modelos": [{"repo": "org/sentimiento", "tarea": "text-classification", "motor": "transformers",
                                         "se_puede": True, "entradas": ["texto"]}], "total": 1},
    "modelo_ejecucion_resultado": {"trabajo": {"id": "ab12cd34ef567890", "estado": "terminado",
                                               "resultado": "positivo (0,98)"}},
    "entrenamiento_lora_planificar": {"listo": True, "pasos": 200, "iteraciones": 4,
                                      "descarga": "El modelo base ya está en este Mac."},
    "mac_app": {"app": "Notas", "bundle_id": "com.apple.Notes"},
    "mac_ver": {"app": "Notas", "ventana": {"id": 7, "titulo": "Notas"}, "controles": ["e12 botón «Nueva nota»"]},
    "mac_previa": {"app": "Correo", "ventana": "Mensaje nuevo", "accion": "Pulsar «Enviar»",
                   "motivo": "Envía algo a otra persona", "contenido": "Nos vemos mañana"},
    "preferencias_ver": {"elementos": [
        {"id": "idioma", "nombre": "Idioma", "valor": "es", "admite": "es, en, zh-Hans"},
        {"id": "fondo", "nombre": "Fondo", "valor": "liso", "admite": "liso, animado"},
        {"id": "icono_dock", "nombre": "Icono", "valor": "brida", "admite": "estilo, brida, grafito, ambar, coral, violeta, bosque, vidrio, rotativa"},
        {"id": "estilo", "nombre": "Estilo", "valor": "vidrio",
         "admite": "brida, grafito, ambar, coral, violeta, bosque, vidrio, rotativa, hormigon, tinta"},
        {"id": "estilo_cristal", "nombre": "Cristal", "valor": "estilo", "admite": "estilo, 0, 10, 20, 50, 70, 100"},
        {"id": "tamano_texto", "nombre": "Tamaño del texto", "valor": "normal", "admite": "normal, grande"},
        {"id": "sonidos", "nombre": "Sonidos", "valor": "si", "admite": "si, no"},
        {"id": "guardar_siempre", "nombre": "Guardar siempre lo generado", "valor": "no", "admite": "si, no"}]},
}

# Lo que depende de cómo esté lo que se quiere cambiar.
_SEGUN_SITUACION = {
    "estado": _estado, "memoria_ver": _memoria, "descargas_ver": _descargas, "componentes_ver": _componentes,
    "motores_ver": lambda s: {"elementos": [
        {"id": m["id"], "version": None, "disponible": m["disponible"], "estado": "no instalado", "modelos": 0}
        if s.mac_nuevo or s.sin_instalar and m["id"] == "mtplx" else m for m in _MOTORES]},
    "descargas_ajustes_ver": lambda s: {
        "servidor": "https://espejo.ejemplo", "recibe_la_cuenta": s.encendido, "limite_mib_s": 50,
        "proxy_http": "http://proxy.viejo:3128"},
    "retencion_ver": lambda s: {"gracia_s": 60, "reposo_min": 10, "elementos": [
        {"modelo": "modelo-a", "segundos": 1800, "fijado": s.encendido}, {"modelo": "modelo-b", "segundos": 300}]},
    "red_local_ver": lambda s: {"abierta": s.encendido, "atiende": s.encendido, "elementos": [
        {"direccion": "http://mac.local:8780/v1"}] if s.encendido else []},
    "ui_estado": lambda s: {"estado": "visible", "seccion": "inicio"},
    "aceleracion_ver": lambda s: {"estado": "activa" if s.encendido else "inactiva", "soporte": True,
                                  "instalada": s.encendido, "version": "1.4"},
    "api_ver": lambda s: {"estado": "encendida" if s.encendido else "apagada", "url": "http://127.0.0.1:8770/v1",
                          "peticiones": 0, "modelos": 2, "arranca_con_el_mac": s.encendido},
    "puesta_en_marcha_ver": lambda s: {"estado": "terminada", "elementos": []} if not s.mac_nuevo else {
        "estado": "en_curso" if s.encendido else "detenida", "elementos": [
        {"uso": "chat", "modelo": "org/modelo", "hechos_bytes": 4 * GIB, "total_bytes": 9 * GIB,
         **({"estado": "descargando"} if s.encendido else {"estado": "fallida", "motivo": "Se cortó la conexión"})}]},
    "servidores_ver": lambda s: {"elementos": [
        {"instancia": "mcode", "nombre": "Servidor de modelos", "encendido": True, "motor": "mcode", "version": "2.0",
         "puerto": 8790, "en_vuelo": 0},
        {"instancia": "splash", "nombre": "Splash", "encendido": not s.parado, "motor": "splash", "version": "1.9.0",
         "puerto": 8801, "en_vuelo": 0 if s.parado else 1}]},
    "flujos_ver": lambda s: {"comfyui": "listo", "elementos": [
        {"flujo": "image_qwen_image", "titulo": "Qwen Image", "tipo": "imagen", "traido": not s.flujo_sin_traer}]},
    "flujo_ver": _flujo,
    "chat_ver": lambda s: {"estado": "encendido" if s.encendido else "apagado", "modelo": "kokoro"},
    "tareas_fondo_ver": lambda s: {"estado": "incompleto", "activas": 5, "elementos": [
        {"id": "vigilancia", "instalada": True, "en_marcha": True, "al_dia": True},
        {"id": "mantenimiento", "instalada": False, "en_marcha": False, "al_dia": False}]},
    "actualizacion_automatica_ver": lambda s: dict.fromkeys(("motor", "runtime", "nodo", "modelo"), s.encendido),
    "entrenamiento_lora": lambda s: {
        "recetas": [{"id": "krea2-raw-lora", "nombre": "Krea 2 Raw · LoRA q8"}],
        "trabajos": [{"trabajo_id": "job-01", "estado": "en_curso" if s.encendido else "pausado"}],
        "adaptadores": [{"id": "retratos", "receta": "krea2-raw-lora"}]},
    "mac_estado": lambda s: {"estado": "listo", "falta": [], **({"app": "Notas"} if s.sesion_mac else {})},
    "harnesses_ver": lambda s: {"elementos": [
        {"id": "claude-code", "estado": "conectado", "modelo": "modelo-c", "trabajando": False},
        *([{"id": "opencode", "estado": "conectado", "modelo": "modelo-c", "trabajando": False}] if s.encendido else [])]},
    "trabajar_ver": lambda s: {"disponible": True, "elementos": [
        {"nombre": "recetas", "carpeta": "~/Documents/recetas", "modelo": "modelo-a",
         "estado": "trabajando" if s.encendido else "ha_terminado"}]},
    "harness_conexiones": lambda s: {"elementos": [
        {"id": "opencode", "nombre": "OpenCode", "conectado": s.encendido, "modelo": "modelo-c" if s.encendido else None},
        {"id": "codex", "nombre": "Codex", "conectado": False, "impedimento": "No está instalado"}]},
}


_VACIAS_AL_EMPEZAR = frozenset({"generacion_opciones", "modelos_tamano", "disco_ver", "velocidad_ver", "actividad_ver",
                                "componentes_ver", "autopiloto_ver", "autopiloto_registros"})
_ACABADOS: dict[str, Datos] = {
    "job-02": {"tipo": "verificar_modelo", "estado": "fallido", "error": "model.safetensors: SHA-256 distinto del publicado"},
    _ID: {"tipo": "identificar", "estado": "completado", "paso": "identificado", "modelo": "org/modelo-x"}}
# Las tres consultas que dicen si cabe un modelo sin descargar dan lo mismo del que no cabe.
_DEL_GIGANTE: dict[str, Datos] = {
    "modelo_ficha": {"bytes": 190 * GIB, "cabe_ahora": False, "pide_gib": 212.4, "maximo_gib": 48.0},
    "descarga_planear": {"bytes": 190 * GIB, "cabe_ahora": False, "memoria_gib": 212.4}}
_TRABAJOS = {"job-01": "verificar", "c-01": "convertir", "d-01": "descargar"}


def _trabajo(id_: str) -> Datos:
    if id_ in _ACABADOS:
        return {"trabajo": id_, "cancelable": False, "elementos": [], **_ACABADOS[id_]}
    if id_ not in _TRABAJOS:
        raise ErrorHerramienta("no hay ningún trabajo con ese id")
    return {"trabajo": id_, "tipo": _TRABAJOS[id_], "estado": "en_curso", "paso": "archivos", "hechos": 3,
            "total_pasos": 8, "cancelable": True, "elementos": []}


def _filtrados(datos: Datos, argumentos: Datos) -> Datos:
    """Lo que hacen las vistas del servidor: páginas y «solo lo que contenga esto»."""
    if "elementos" not in datos:
        return datos
    texto = str(argumentos.get("filtro", "")).lower()
    elementos = [] if argumentos.get("desde") else [
        e for e in datos["elementos"] if texto in " ".join(map(str, e.values())).lower()]
    return {**datos, "elementos": elementos, "total": len(elementos)}


_INSTALADOS = frozenset({"modelo-a", "modelo-b", "embeddinggemma-2", "laya"})
_MIRAN_EL_CATALOGO = frozenset({"modelo_cargar", "modelo_liberar", "modelo_reiniciar", "modelo_version_volver", "modelo_puerto"})


# Lo que la orden exige a cada acción sobre lo que guarda la persona (`OrdenPersonal+Cosas.swift`).
_PERSONAL_EXIGE = {
    "personal_favorito": {**dict.fromkeys(("anadir", "quitar", "mover"), "modelo"),
                          **dict.fromkeys(("crear_coleccion", "renombrar_coleccion", "borrar_coleccion"), "coleccion")},
    "personal_alias": {"poner": "nombre"}, "personal_prompt": {"guardar": "texto", "editar": "cual", "borrar": "cual"},
    "personal_proyecto": {"crear": "nombre", **dict.fromkeys(("editar", "duplicar", "archivar", "reactivar", "borrar",
                          "guardar_plantilla", "renombrar_plantilla", "borrar_plantilla"), "cual")},
    "personal_estilo": {"crear": "modalidad", "editar": "cual", "elegir": "cual", "borrar": "cual"},
    "personal_glosario": {"anadir": "termino", "editar": "cual", "borrar": "cual"},
    "personal_recuerdo": {"corregir": "cual", "olvidar": "cual"}}


def rechazo(herramienta: str, argumentos: Datos) -> str | None:
    """Lo que el backend no haría: con un modelo que no está en su catálogo, con el trabajo de otra cola, con una
    ruta que no es completa, sin decir a qué se refiere, o reparar bajando algo, que solo lo acepta su propia operación."""
    falta = _PERSONAL_EXIGE.get(herramienta, {}).get(str(argumentos.get("accion")))
    if falta and not argumentos.get(falta):
        return f"falta «{falta}»"
    modelo = argumentos.get("modelo")
    if herramienta in _MIRAN_EL_CATALOGO and modelo not in _INSTALADOS:
        return f"«{modelo}» no está en el catálogo de modelos"
    if herramienta == "archivo_identificar" and not str(argumentos.get("ruta")).startswith("/"):
        return "ruta: una ruta absoluta"
    if herramienta == "trabajo_cancelar" and _TRABAJOS.get(str(argumentos.get("trabajo"))) in ("convertir", "descargar"):
        return "no hay ningún trabajo con ese id"
    baja = str(argumentos.get("problema", "")).startswith(("modelo_corrupto:", "descarga_"))
    if herramienta == "problema_reparar" and baja:
        return "esa reparación descarga archivos de Internet: va aparte"
    return "esa reparación no descarga nada" if herramienta == "problema_descargar" and not baja else None


def actuar(herramienta: str, argumentos: Datos) -> Datos:
    """Lo que devuelve una acción que solo prepara el camino o consulta."""
    if herramienta in ("ui_navegar", "mac_abrir"):
        return argumentos
    return {"trabajo": {"archivo_identificar": _ID, "modelo_verificar": "job-02"}.get(herramienta, "job-01")}


def responder(herramienta: str, argumentos: Datos, ahora: Situacion) -> Datos:
    """Los datos que devolvería esa consulta, o el error que daría."""
    if herramienta == "trabajo_ver":
        if ahora.transcrito and argumentos["trabajo"] == "job-01":
            return {"trabajo": "job-01", "tipo": "transcribir", **_FIJAS["transcripcion_leer"]}
        return _trabajo(argumentos["trabajo"])
    if herramienta == "conversion_ver":
        if _TRABAJOS.get(argumentos["trabajo"]) != "convertir":
            raise ErrorHerramienta("no hay ninguna conversión con ese id")
        return {"estado": "en_curso", "paso": "cuantizar", "progreso": 0.4}
    if ahora.mac_nuevo and herramienta in _VACIAS_AL_EMPEZAR:
        return {"elementos": [], "total": 0}
    if ahora.mac_nuevo and herramienta == "autopiloto_diagnosticar":
        return {"estado": "no instalado", "elementos": []}
    if herramienta == "componentes_ver" and argumentos.get("que") == "avance":
        return {"fase": "descargando" if ahora.actualizando else "terminada", "actualizado": "2026-12-23"}
    if argumentos.get("recurso") == "org/gigante" and herramienta in _DEL_GIGANTE:
        return {**_FIJAS[herramienta], **_DEL_GIGANTE[herramienta]}
    if herramienta == "generacion_ver":
        return next(({"encontradas": 1, **{campo: g[campo] for campo in ("tipo", "modo", "modelo", "creada")},
                      "semilla": 4212, "texto": _DESCRIPCIONES[g["id"]]}
                     for g in _GENERADAS if g["id"] == argumentos["id"]), {"encontradas": 0})
    cual, vistas = _POR_VISTA.get(herramienta, ("", {None: None}))
    datos = vistas.get(argumentos.get(cual)) or vistas[None]
    if datos is None:
        datos = _SEGUN_SITUACION[herramienta](ahora) if herramienta in _SEGUN_SITUACION else _FIJAS[herramienta]
    return _filtrados(datos, argumentos)
