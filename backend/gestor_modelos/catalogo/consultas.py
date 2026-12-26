"""Consultas: leen el estado, el consumo y los registros de Brida y no cambian nada."""
from __future__ import annotations

from .areas import NUCLEO
from .contrato import IDENTIFICADOR, Vista, con_descripcion, consulta, segun, textos

AREA = "consultas"
_RESERVAS = ("ninguna", "imagen", "video", "audio_voz", "musica", "3d")
_DISCO = {"libre_bytes": "volumen.libre_bytes", "total_bytes": "volumen.total_bytes", "montado": "volumen.montado",
          "calculado": "calculado", "recuperable_bytes": "propuesta_limpieza.bytes_recuperables"}

OPERACIONES = (
    # La app emite la misma orden: los dos leen el mismo estado.
    consulta(
        NUCLEO, "estado", textos("Consultar el estado", "Check status", "查询状态"),
        "Modelos de chat: cuáles hay, cuáles cargados o respondiendo, contexto y motor.",
        "estado-app --json", dueno="modelos_control",
        vista=Vista({"ram_total_gib": "ram_total_gib", "ram_ocupada_gib": "memoria_usada_gib"}, "modelos",
                    {"id": "id", "nombre": "nombre.visible()", "recurso": "repo", "motor": "motor_elegido", "activo": "activo", "trabajando": "trabajando",
                     "ram_gib": "ram_gib", "contexto": "contexto", "vision": "vision",
                     "razonamiento": "razonamiento"})),
    consulta(
        "reparar", "salud_ver", textos("Consultar la salud de Brida", "Check Brida's health", "查询 Brida 的健康状况"),
        "Puntuación de salud de Brida y sus comprobaciones: motores, almacenamiento, espacio y modelos.",
        "salud", dueno="centro_salud", plazo_s=120,
        propiedades={"revisar_ahora": {"type": "boolean", "default": False,
                                       "description": "Vuelve a comprobar en vez de leer lo último."}},
        argumentos=(segun("revisar_ahora", si=["comprobar"], no=["estado"]), "--json-stdin"),
        entrada=segun("revisar_ahora", si={"version_contrato": 1, "forzar": True}, no={"version_contrato": 1}),
        vista=Vista({"estado": "estado", "puntuacion": "puntuacion", "comprobado": "capturado",
                     "aplazada": "aplazada.mensaje"}, "comprobaciones",
                    {"id": "id", "categoria": "categoria", "estado": "estado", "causa": "causa.resumen",
                     "reparable": "reparable"})),
    consulta(
        AREA, "memoria_ver", textos("Consultar la memoria", "Check memory", "查询内存"),
        "Memoria en uso, lo que queda para modelos y cuáles caben ahora, con cuánto contexto. Puede guardar sitio para generar.",
        "capacidad", dueno="memoria",
        propiedades={"reserva": {"type": "string", "enum": list(_RESERVAS), "default": "ninguna",
                                 "description": "Lo que se va a generar a la vez."}},
        argumentos=(segun("reserva", {valor: ["--json" if valor == "ninguna" else "--json-stdin"]
                                      for valor in _RESERVAS}),),
        entrada=segun("reserva", {valor: None if valor == "ninguna" else
                                  {"version_contrato": 1, "reserva": "{reserva}"} for valor in _RESERVAS}),
        vista=Vista({"total_gib": "memoria.total_gib", "en_uso_gib": "memoria.usada_gib",
                     "para_modelos_gib": "memoria.para_modelos_gib", "quedan_para_modelos_gib": "memoria.quedan_para_modelos_gib",
                     "presion": "memoria.presion"}, "modelos",
                    {"id": "id", "nombre": "id.visible()", "cargado": "cargado", "necesita_gib": "necesita_gib", "cabe_ahora": "cabe_ahora",
                     "contexto_max_ahora": "contexto_max_ahora", "motivo": "motivo"})),
    consulta(
        "espacio", "disco_ver", textos("Consultar el espacio en disco", "Check disk space", "查询磁盘空间"),
        "Espacio libre y lo que ocupa cada carpeta, modelo o descarga; lo que se liberaría al borrarlos, en modelos_tamano.",
        "almacenamiento --json", dueno="almacenamiento", plazo_s=120,
        propiedades={"que": {"type": "string", "default": "modelos",
                             "enum": ["modelos", "huggingface", "ollama", "carpetas", "huerfanos"]}},
        vista=segun("que", {
            "modelos": Vista(_DISCO, "modelos", {"nombre": "nombre", "bytes": "bytes", "usado_por": "usado_por.#",
                                                 "sin_uso": "huerfano"}),
            "huggingface": Vista(_DISCO, "huggingface", {"repo": "repo", "bytes": "bytes", "sin_uso": "huerfano",
                                                         "modificado": "modificado"}),
            "ollama": Vista(_DISCO, "ollama", {"nombre": "nombre", "bytes": "bytes", "sin_uso": "huerfano"}),
            "carpetas": Vista(_DISCO, "carpetas", {"nombre": "nombre", "tipo": "tipo", "bytes": "bytes",
                                                   "archivos": "archivos"}),
            "huerfanos": Vista(_DISCO, "huerfanos", {"tipo": "tipo", "ruta": "ruta", "bytes": "bytes"})})),
    consulta(
        "descargas", "descargas_ver", textos("Consultar las descargas", "Check downloads", "查询下载"),
        "Descargas en curso, en pausa, terminadas o a medias, con su avance.",
        "descargas --con-restos", dueno="descargas", plazo_s=120,
        vista=Vista(lista="lista", campos={
            "id": "id", "nombre": "nombre.nombre()", "estado": "estado", "hechos_bytes": "bytes_hechos",
            "total_bytes": "bytes_total", "mensaje": "mensaje"})),
    consulta(
        AREA, "trabajo_ver", textos("Consultar un trabajo", "Check a job", "查询任务"),
        "Cómo va un trabajo lanzado (generar, verificar, instalar…), por su id: avance, salidas o error.",
        "trabajo estado", dueno="trabajos", argumentos=("{trabajo}", "--json"),
        propiedades={"trabajo": con_descripcion(IDENTIFICADOR, "El «trabajo» que devolvió la acción.")},
        requeridas=("trabajo",),
        vista=Vista({"trabajo": "job_id", "tipo": "tipo", "estado": "estado", "paso": "paso",
                     "hechos": "progreso.hechos", "total_pasos": "progreso.total", "unidad": "progreso.unidad",
                     "error": "error.mensaje", "modelo": "resultado.referencia.repo",
                     "aplazado": "aplazado.motivo", "sigue_pendiente": "aplazadas_detalle.0.motivo",
                     "cancelable": "cancelable",
                     "resultado": "resultado.estado", "segundos": "metricas.duracion_s"},
                    "salidas", {"ruta": "ruta", "tipo": "mime", "bytes": "bytes"})),
    consulta(
        AREA, "actividad_ver", textos("Consultar la actividad", "Check activity", "查询活动"),
        "Qué ha pasado en Brida: operaciones hechas (con «papelera» en el detalle, los modelos que están en la "
        "Papelera si no se ha vaciado en el Finder), avisos del sistema o peticiones que atiende ahora.",
        "", dueno="actividad",
        propiedades={"que": {"type": "string", "enum": ["operaciones", "avisos", "peticiones"],
                             "default": "operaciones"}},
        argumentos=(segun("que", {"operaciones": ["historial-operaciones", "--json"],
                                  "avisos": ["actividad", "--json"], "peticiones": ["peticiones"]}),),
        vista=segun("que", {
            "operaciones": Vista(lista="entradas", campos={
                "fecha": "fecha", "tipo": "tipo", "titulo": "titulo", "objeto": "objeto", "resultado": "resultado",
                "detalle": "detalle", "trabajo": "job_id", "reversible": "reversible"}),
            "avisos": Vista(lista="eventos", campos={
                "id": "id", "fecha": "fecha", "gravedad": "severidad", "tipo": "tipo", "resumen": "resumen",
                "detalle": "detalle_redactado"}),
            "peticiones": Vista(lista="peticiones", campos={
                "id": "id", "instancia": "instancia", "modelo": "modelo", "motor": "motor", "fase": "fase",
                "segundos": "transcurrido_s"})})),
    consulta(
        AREA, "consumo_ver", textos("Consultar el consumo", "Check usage", "查询用量"),
        "Cuánto se ha usado cada modelo: peticiones, textos procesados y velocidad, por días.",
        "uso --json", dueno="medidas",
        propiedades={"dias": {"type": "integer", "minimum": 1, "maximum": 365, "default": 7},
                     "modelo": {**IDENTIFICADOR, "description": "Solo este modelo.", "refiere": "modelo"},
                     "motor": con_descripcion(IDENTIFICADOR, "Solo este motor.")},
        argumentos=("--dias", "{dias}", ("--modelo", "{modelo}"), ("--motor", "{motor}")),
        vista=Vista({"dias": "dias", "regresiones": "regresiones.#"}, "filas", {
            "periodo": "periodo", "modelo": "modelo", "motor": "motor", "peticiones": "peticiones",
            "entrada": "prompt_tokens", "salida": "completion_tokens", "por_segundo": "decode_tok_s",
            "espera_s": "ttft_medio_s"})),
    consulta(
        "servidores", "registros_ver", textos("Consultar los registros", "Check logs", "查询日志"),
        "Últimas líneas del registro de un servidor o instancia de motor, sin secretos.",
        "", dueno="logs_servidor",
        propiedades={"origen": {"type": "string", "enum": ["servidor", "instancia"], "default": "servidor",
                                "description": "«instancia» para las de servidores_ver."},
                     "id": con_descripcion(IDENTIFICADOR, "Por ejemplo, mcode."),
                     "lineas": {"type": "integer", "minimum": 1, "maximum": 200, "default": 15}},
        requeridas=("id",),
        argumentos=(segun("origen", {"servidor": ["logs"], "instancia": ["servidor-motor", "logs"]}),
                    "{id}", "--lineas", "{lineas}", "--json"),
        vista=Vista({"estado": "estado", "omitidas": "lineas_omitidas"}, "lineas", {"linea": "="})),
    consulta(
        AREA, "cuentas_ver", textos("Consultar las cuentas", "Check accounts", "查询账户"),
        "Si las cuentas de Hugging Face y Civitai están vinculadas; puede comprobar una en la red. Vincularlas "
        "se hace en la sección Cuentas.",
        "", dueno="credenciales",
        propiedades={"comprobar": {"type": "string", "enum": ["ninguna", "hf", "civitai"], "default": "ninguna"}},
        argumentos=(segun("comprobar", {"ninguna": ["cuentas"],
                                        **{cuenta: ["cuenta", "comprobar", "{comprobar}", "--json"]
                                           for cuenta in ("hf", "civitai")}}),),
        vista=segun("comprobar", {
            "ninguna": Vista({"hf_vinculada": "hf.vinculada", "hf_usuario": "hf.usuario",
                              "civitai_vinculada": "civitai.vinculada", "civitai_usuario": "civitai.usuario"}),
            **{cuenta: Vista({"cuenta": "proveedor", "vinculada": "vinculada", "estado": "comprobacion.estado",
                              "usuario": "comprobacion.usuario", "alcance": "comprobacion.alcance"})
               for cuenta in ("hf", "civitai")}})),
    consulta(
        "inicio", "base_estado", textos("Consultar la base de Brida", "Check Brida's base components",
                                    "查询 Brida 的基础组件"),
        "Componentes que Brida necesita (Python, llama.cpp, comandos…): cuáles están, cuáles faltan y su versión.",
        "base estado --json", dueno="base",
        vista=Vista({"sanos": "resumen.sano", "ausentes": "resumen.ausente", "inaccesibles": "resumen.inaccesible"},
                    "dependencias", {"id": "id", "estado": "estado", "version": "version",
                                     "origen": "origen", "que_hacer": "instruccion"})),
    consulta(
        "inicio", "base_version", textos("Consultar una versión de la base", "Check a base component version",
                                     "查询基础组件的版本"),
        "Versión concreta de un componente que necesita Brida, como uv: si es la última y qué avisos tiene.",
        "base estado-version", dueno="base", argumentos=("{componente}", "{version}", "--json"),
        propiedades={"componente": IDENTIFICADOR, "version": IDENTIFICADOR}, requeridas=("componente", "version"),
        vista=Vista({"estado": "estado_version", "ultima": "ultima_version_estable"}, "avisos_seguridad",
                    {"aviso": "id", "gravedad": "severidad", "corregido_en": "versiones_corregidas"})),
)
