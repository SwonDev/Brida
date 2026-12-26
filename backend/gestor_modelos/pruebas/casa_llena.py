"""Una casa inventada con de todo: modelos, motores en cada estado, trabajos de cada clase, avisos, descargas e historial.

La usa `test_lecturas_tres_idiomas`: una lista vacía no enseña en qué idioma contesta Brida. Todos los nombres son inventados;
los textos en español son de los que Brida guarda en disco. Lo que escriben otros (licencias, notas de una versión, mensajes
de un programa) va en inglés, porque Brida lo enseña tal cual."""
from __future__ import annotations

import json
import time
from pathlib import Path

CHAT, OTRO = "kestrel-2-30b", "wren-mini-4b"
SHA = "a" * 40
HUELLA = "sha256:" + "b" * 64
AHORA = time.time()
FECHA = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(AHORA - 7200))
DIA = 86400.0

RESULTADOS_DE_MOTOR = (
    "actualizado de 0.8.8 a 0.8.9", "0.57.0 lista, pendiente de prueba (ningún modelo del catálogo usa qwegn)",
    "no instalado; ningún modelo del catálogo lo usa", "al día", "bloqueado por síntomas",
    "no pude instalar: la verificación posterior al cambio no pasó", "su almacenamiento no responde", "reinstalado", "la prueba de humo no pasó",
    "instalado, sin salud")
ERRORES = (("ejecucion", "la prueba de humo no pasó"), ("aplazada", "la prueba se aplazó; no se promovió la versión"),
           ("memoria", "no cabe sin apagar otro modelo"), ("hash", "el sha256 no coincide en: modelo-a.safetensors"))
TRABAJOS = {
    "generar": {"receta": {"version_contrato": 1, "tipo": "imagen", "modo": "txt2img", "motor_id": "mflux",
                           "plantilla": {"id": "mflux-flux2", "version": 1, "sha256": "c" * 64},
                           "modelo": {"id": f"hf:acme/wren-image@{SHA}", "sha256": None, "revision": SHA, "familia": "flux2",
                                      "base": None, "bytes": 4619702626},
                           "parametros": {"ancho": 768, "alto": 768, "pasos": 4, "seed": 7, "prompt": "a lighthouse"},
                           "loras": [], "entradas": [], "contenido_adultos": False}, "vista_previa": None, "salidas": []},
    "ejecutar_plan": {"plan_id": "p" * 32, "huella": "d" * 64, "efectos": ["Descargar hf"], "lee_llavero": True,
                      "archivos": [{"nombre": "acme/kestrel-2.gguf", "bytes_total": 1000, "bytes_hechos": 400}],
                      "pasos": [{"id": "descargar", "motivo": "archivos declarados del proveedor", "requiere_confirmacion": True},
                                {"id": "verificar", "motivo": "sha256 por archivo", "requiere_confirmacion": True}]},
    "refrescar_recomendaciones": {"red": {"usa": True, "proveedores": ["huggingface"], "peticiones_estimadas": 55,
                                          "coste_conocido": "local: sin red ni coste de API"}},
    "indexar_documentos": {"coleccion": "c" * 8, "rutas": ["/Users/ana/informe.pdf"]},
    "almacenamiento": {"raiz": "/Users/ana/AI", "calculado": "2026-12-01T10:00:00+00:00", "duracion_s": 17.3},
    "autopiloto": {"plan_id": "e" * 16, "objetivo": {"tipo": "modelo", "id": CHAT},
                   "pasos": [{"orden": 1, "accion": "verificar_hash", "via": "B25", "elemento": CHAT}],
                   "rollback": {"disponible": True, "estado": "B9 conserva la versión anterior; B8 no borra nada"}},
    "benchmark": {"datos": {"modelo": CHAT, "motor": "llamacpp", "perfil": "rapido"},
                  "prevision": {"duracion_estimada_s": None, "memoria_estimada_gib": 15.9, "necesita_carga": True,
                                "procedencia": {"duracion": None, "memoria": "guardia de memoria (prever, estimado)",
                                                "carga": "B16 arranca su propio servidor en un puerto de prueba"}}},
    "instalar_motor": {"motor": "seed-vc", "version": "c-51383ef", "commit": SHA, "max_jobs": 2,
                       "prueba": {"turno_separado": True, "estado": "aplazada", "detalle": "hay modelos respondiendo: Wren Mini 4B"}},
    "identificar": {"ruta": "/Users/ana/kestrel.gguf", "clase": "archivo", "bytes_total": 272},
    "verificar_duplicados": {"red": {"usa": False, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": "local"}},
    "verificar_modelo": {"datos": {"modelo_id": CHAT}, "verificacion": {"archivos": 9, "verificados": 1, "bytes_leidos": 67}},
    "carga_modelo": {"accion": "cargar", "modelo": CHAT, "contexto": 262144, "contexto_configurado": 262144},
    "calibrar_memoria": {"modelo": CHAT, "motor": "llamacpp", "contextos": [8192], "puntos": [{"contexto": 8192, "huella_gib": 6.1}]},
    "indexar_artefactos": {"errores": [{"codigo": "servicio", "mensaje": "el servicio de embeddings no responde"}]},
    "gestion_eliminar": {"id_modelo": CHAT, "modo": "definitivo", "bytes_liberados": 639447040, "archivos": 2},
    "probar_pendientes": {"efectos": ["prueba local de los modelos pendientes"]},
    "probar_modelo": {"prueba": {"tipo": "decision", "accion": "benchmark", "motor_id": "laya-mlx", "modelo": CHAT}},
}
FASES = {"en_curso": "probando", "completado": "completado", "fallido": "fallido", "cancelado": "cancelado", "pausado": "pausado"}
AVISOS = {
    f"caida:{CHAT}": "Kestrel 2 30B no respondió a tiempo", f"colgado:{OTRO}": "Está instalado, pero no responde.", f"binario:{CHAT}": "el modelo no viene de un override del gestor: instala el motor que le falta",
    f"integridad:{OTRO}": "el sha256 no coincide en: modelo-a.safetensors", "memoria": "sin memoria o motor libre en 5 min",
    "disco": "El disco donde guardas los modelos no responde. Conéctalo y vuelve a intentarlo.",
    "motor:llamacpp": "la prueba de humo no pasó",
}


def catalogo(pesos: str) -> dict:
    comun = {"motor": "llamacpp", "binario": f"{pesos}/llama-server", "vision": True, "contexto": 524288, "contexto_max": 1048576,
             "parallel_slots": 4, "pesos_gib": 19.5, "kv_kib_por_token": 8, "origen": "override",
             "sampling": {"temperature": 1.0, "top_p": 0.95, "top_k": 20, "min_p": 0.0}}
    return {
        CHAT: {**comun, "nombre": "Kestrel 2 30B sin censura (local, visión, 512K)", "pesos": f"{pesos}/kestrel-2-30b-Q4_K_S.gguf",
               "mmproj": f"{pesos}/mmproj-kestrel-2-30b.gguf",
               "razonamiento_plantilla": {"clave": "reasoning_effort", "mapa": {"off": "off", "low": "low", "high": "high"}},
               "compartido": {"puerto": 8811, "servicio": f"ai.gestor-modelos-app.modelo.{CHAT}", "puerto_fijo": False},
               "origen_descarga": {"fuente": "huggingface", "repo": "acme/Kestrel-2-30B-GGUF", "commit": SHA}},
        OTRO: {**comun, "nombre": "Wren Mini 4B (local, 128K)", "vision": False, "contexto": 131072, "contexto_max": 131072,
               "pesos": f"{pesos}/wren-mini-4b-Q8_0.gguf", "pesos_gib": 4.1,
               "origen_descarga": {"fuente": "huggingface", "repo": "acme/Wren-Mini-4B-GGUF", "commit": SHA}},
    }


def _trabajos() -> dict[str, dict]:
    hechos = {}
    for i, (tipo, meta) in enumerate(TRABAJOS.items()):
        for j, (estado, fase) in enumerate(FASES.items()):
            ident = f"{i:04x}{j:04x}"
            error = dict(zip(("codigo", "mensaje"), ERRORES[(i + j) % len(ERRORES)], strict=True)) if estado == "fallido" else None
            hechos[ident] = {
                "id": ident, "tipo": tipo, "estado": estado, "pid": None, "inicio": None, "creado": AHORA - DIA - i * 60 - j,
                "actualizado": AHORA - 60 * i - j, "mensaje": error["mensaje"] if error else "",
                "meta": {**meta, "fase": fase, "paso": error["mensaje"] if error else fase, "error": error, "operacion_id": ident * 2,
                         "aplazado": {"motivo": "no cabe sin apagar otro modelo"} if estado == "pausado" else None,
                         "progreso": {"hechos": 3, "total": 10, "unidad": "pasos"},
                         "propagacion": {"automatizacion": None, "estado": "no_aplica", "destinos": [], "iniciada_por_app": True}}}
    return hechos


def _operaciones() -> list[dict]:
    comun = {"fecha": FECHA, "operacion_id": "f" * 16}
    ruta = "/Users/ana/AI/huggingface/hub/models--acme--wren"
    return [
        {**comun, "fuente": "limpieza", "modo": "papelera", "bytes_liberados": 1448, "borrados": [
            {"id": "a1", "tipo": "sin_uso", "ruta": ruta, "bytes": 1448, "papelera": "/Users/ana/.Trash/models--acme--wren"}]},
        {**comun, "fuente": "limpieza_restaurada", "restaurados": ["a1"]},
        {**comun, "fuente": "generaciones_borradas", "borrados": [{"job_id": "g1", "tipo": "imagen", "fecha": "2026-12-01", "ruta": ruta}]},
        {**comun, "fuente": "generaciones_restauradas", "restaurados": ["g1"]},
        {**comun, "fuente": "ajuste", "accion": "contexto", "ident": CHAT, "valor": {"tokens": "524288"}, "anterior": "262144"},
        {**comun, "fuente": "motor_desinstalado", "motor": "seed-vc", "resultado": "aplicado"},
        {**comun, "fuente": "version_app", "version": "2.4.0", "anterior": "2.3.0", "desenlace": "instalada", "resultado": "aplicado"},
        *({**comun, "fuente": "firma_operador", "firmante": "operador", "evento": evento, "huella": HUELLA,
           **({"accion": "motor.instalar"} if evento == "firma_aceptada" else {})}
          for evento in ("registrada", "firma_aceptada", "firma_rechazada", "revocada")),
    ]


def _descargas() -> list[dict]:
    dichos = {"en_curso": "descargando", "pausada": "pausada; los tramos descargados se conservan", "completada": "completada", "cancelada": "cancelada (lo descargado se reaprovecha si la repites)",
              "fallo": "El disco donde guardas los modelos no responde. Conéctalo y vuelve a intentarlo."}
    return [{"id": f"d{i}", "entrada": {"origen": "hf", "repo": "acme/Wren-Mini-4B-GGUF", "revision": None, "archivo": None},
             "resumen": {"que": "acme/Wren-Mini-4B-GGUF (gguf, visión)", "bytes": 1000, "destino": "la caché de Hugging Face de NVME1"},
             "estado": estado, "mensaje": mensaje, "bytes_total": 1000, "bytes_hechos": 400, "creado": AHORA - 900, "actualizado": AHORA - i,
             "pid": None, "inicio": None} for i, (estado, mensaje) in enumerate(dichos.items())]


def _recomendaciones() -> dict:
    candidato = {
        "repo": "acme/Heron-9B-MLX", "origen": "acme/Heron-9B", "formato": "mlx", "vision": True, "motor": "mlx-serve", "bytes": 1807854698,
        "contexto": 262144, "memoria_gib": 67.2, "cabe": True, "tok_s": 166.0, "nivel": "objetivo", "licencia": "apache-2.0",
        "motivo": "cabe con 262144 tokens: 67,2 GB + wired base 3,2 ≤ techo 96 GB", "cuantizaciones_evaluadas": [], "aceleradores": [],
        "parametros": 9000000000, "descargas": 1837, "idiomas": [], "a_32k": {"contexto": 32768, "memoria_gib": 25.2, "margen_gib": 67.6, "cabe": True},
        "evaluaciones": {"repo": "acme/Heron-9B", "propio": False, "resultados": [], "verificados": 0},
        "tendencia_hf": {"trending_score": 0, "likes": 11, "modificado": "2026-11-24T17:35:13.000Z"}, "puntuacion": 0.86}
    return {"fecha": FECHA[:16], "criterio": 5, "chip": "Apple M5 Max", "ram_gib": 128.0, "techo_gib": 104.0, "para_modelos_gib": 92.8,
            "calibracion": {}, "candidatos": [candidato], "versiones_de_lo_instalado": [{**candidato, "repo": "acme/Kestrel-2-30B-MLX"}],
            "evaluados": 25, "descartes": {"acme/Gigante-900B": "no se puede calcular el KV: sin datos: falta num_hidden_layers"},
            "descartes_memoria": {"acme/Gigante-900B": {"contexto": 8192, "necesita_gib": 503.0, "tope_gib": 92.8}},
            "disco": {"volumen": "NVME1", "lectura_gbs": 0.96, "medido": FECHA, "metodo": "lectura secuencial de 2 GB en bloques de 16 MB con F_NOCACHE, de un tramo no residente (mincore)"}}


def _actualizaciones() -> dict:
    elemento = {"instalada": "0.8.8", "disponible": None, "info": None, "detalle": None, "ts": AHORA - 300}
    casos = {"motor:llamacpp": ("al_dia", None), "motor:omlx": ("disponible", None), "motor:mflux": ("error", "la prueba de humo no pasó"),
             "motor:comfyui": ("fijado", "no se puede actualizar mientras haya un modelo usando este motor")}
    return {"version_contrato": 1, "canales": {}, "global": {}, "limite_hasta": None, "ultima_comprobacion": "2026-12-01T10:00:00Z",
            "comprobado": {clave: {**elemento, "estado": estado, "detalle": detalle} for clave, (estado, detalle) in casos.items()},
            "snapshots": {"s1": {"elemento": "motor:omlx", "categoria": "motor", "creado": "2026-12-01T05:07:24Z", "huella": "7" * 64,
                                 "archivo": "s1.json", "motivo": "automático omlx"}},
            "ultimo_automatico": {"aplicados": 1, "pendientes": 1, "fallidos": 1, "aplazados": 1, "omitidos": 1, "revisados": 5,
                                  "fecha": "2026-12-01T10:00:00Z"}}


def siembra(estado: Path, pesos: str) -> None:
    """Escribe el estado de la casa en `estado`; `pesos` es la carpeta de sus modelos."""
    from gestor_modelos import motores

    def guarda(nombre: str, datos) -> None:
        ruta = estado / nombre
        ruta.parent.mkdir(parents=True, exist_ok=True)
        ruta.write_text("\n".join(json.dumps(x, ensure_ascii=False) for x in datos) + "\n" if nombre.endswith(".jsonl")
                        else json.dumps(datos, ensure_ascii=False), encoding="utf-8")

    guarda("estado.json", {motor: {"instalada": "0.8.8", "publicada": "0.8.9", "comprobado": FECHA,
                                   "resultado": RESULTADOS_DE_MOTOR[i % len(RESULTADOS_DE_MOTOR)],
                                   "prueba": f"{CHAT}: cargó en 28 s y generó 48 tokens a 35 tok/s"}
                           for i, motor in enumerate(motores.registro())})
    guarda("vigilante.json", {
        "ultima": AHORA, "version_avisos": 1, "servicios": {CHAT: {"fallos": 0}}, "memoria": {"presion": 2, "fecha": AHORA},
        "avisos": {clave: {"texto": texto, "desde": AHORA - 600, "severidad": "error" if i % 2 else "aviso", "origen": "vigilante"}
                   for i, (clave, texto) in enumerate(AVISOS.items())},
        "historial_avisos": [{"texto": texto, "desde": AHORA - 3600 * (i + 1), "severidad": "info", "origen": clave.split(":")[0],
                              "id": clave, "tipo": clave.split(":")[0]} for i, (clave, texto) in enumerate(
            {**AVISOS, "pruebas_pesadas:sesion:1": "ventana cerrada: el catálogo no trae los dos chats compartidos",
             "comparativa:programada:1": f"Comparativa programada para {CHAT}, {OTRO}: llamacpp b13718. Se ejecutará en la próxima ventana ociosa y el mejor motor se elige solo."}.items())]})
    for ident, trabajo in _trabajos().items():
        guarda(f"trabajos/{ident}.json", trabajo)
    guarda("operaciones.jsonl", _operaciones())
    guarda("descargas.json", _descargas())
    guarda("recomendaciones.json", _recomendaciones())
    guarda("actualizaciones-elementos.json", _actualizaciones())
    ejecucion = {"fecha": FECHA, "tipo": "ejecucion", "job_id": "m1", "modelo": CHAT, "motor": "llamacpp", "perfil": "completo",
                 "contexto": 262144, "chip": "Apple M5 Max", "ram_gib": 128.0, "macos": "27.2.1", "duracion_s": 2.5}
    guarda("medidas.jsonl", [{**ejecucion, "estado": "aplazado", "aplazado": {"motivo": "no cabe sin apagar otro modelo"}},
                             {**ejecucion, "job_id": "m2", "estado": "fallo", "error": {"codigo": "ejecucion", "mensaje": "la prueba de humo no pasó"}},
                             {**ejecucion, "job_id": "m3", "estado": "ok", "decode_tok_s": 35.2, "ttft_s": 0.4}])
    guarda("pruebas.jsonl", [{"fecha": FECHA, "tipo": "humo", "motor": "llamacpp", "modelo": CHAT, "estado": estado_, "detalle": detalle}
                             for estado_, detalle in (("ok", f"{CHAT}: cargó en 20 s y generó 48 tokens a 21 tok/s"),
                                                      ("fallo", "la prueba de humo no pasó"))])
    guarda("peticiones.jsonl", [{"ts": AHORA - 60 * i, "fecha": FECHA, "instancia": "studio", "id": f"q{i}", "modelo": modelo,
                                 "motor": "llamacpp", "stream": True, "prompt_tokens": 962, "completion_tokens": 66, "total_s": 2.4,
                                 "ttft_s": 0.2, "decode_tok_s": 32.6} for i, modelo in enumerate((CHAT, OTRO))])
    guarda("cambios-motor.json", {CHAT: {"motor": "omlx", "contexto": 262144, "anterior": {"motor": "llamacpp", "contexto": 262144},
                                         "estado": "revertido", "fecha": AHORA - 900, "hasta": AHORA - 60,
                                         "motivo": "Kestrel 2 30B no respondió a tiempo"}})
    guarda("novedades-x.json", {"estado": "error", "ultimo_intento": AHORA, "ts": AHORA, "recogiendo": False, "consultas": ["new model MLX"],
                                "canal": {"estado": "unverified", "verificado": False}, "errores": ["«acme»: UPSTREAM_BROKEN"],
                                "items": [{"tipo": "modelo", "nombre": "Heron", "enlace": "https://x.com/i/status/1", "autor": "acme",
                                           "fecha": "2026-12-01T01:30:00+00:00", "resumen": "Heron 9B is out", "destino": None,
                                           "modalidad": "texto", "procedencia": "agent-reach", "capturado": "2026-12-01T01:38:30+00:00"}]})
    guarda("novedades-motores.json", {"ts": AHORA, "fuentes": ["GitHub: topic:mlx"], "novedades": [{
        "nombre": "heronserve", "repo": "acme/heronserve", "enlace": "https://github.com/acme/heronserve", "fuente": "github: topic:mlx",
        "fecha": "2026-12-01T23:17:36+00:00", "resumen": "An inference server", "estrellas": 731, "topics": ["mlx"],
        "categoria": "motor_texto", "categoria_motivo": "motor: inference, serving; modalidad: texto", "modalidades": ["motor_texto"],
        "licencia": "MIT", "archivado": False, "ya_gestionado": False}]})
    guarda("motores-integrados.json", {"automatica": True, "motores": {"gen-acme-heronserve": {
        "repo": "acme/heronserve", "procedencia": {"url": "https://github.com/acme/heronserve", "estrellas": 1, "licencia": "MIT"},
        "autorizado": None, "estado": "no_compatible", "causa": "el README instala ejecutando un script remoto (curl | sh)", "fecha": AHORA}}})
    guarda("motores-malos.json", {"mflux": [{"version": "0.25.0", "motivo": "la prueba de humo no pasó", "fecha": "2026-12-01T03:36:45Z",
                                             "causa": "version"}]})
    guarda("actualizaciones.json", {"ts": AHORA, "peticiones": 0, "modelos": [
        {"id": ident, "nombre": nombre, "tipo": "chat", "origen": None, "instalado": None, "estado": "sin_origen", "disponible": None,
         "aplicable": False, "motivo_aplicacion": "El modelo no está en el disco: se restaura desde su origen (no se actualiza en el sitio).", "comprobado": "2026-12-01T05:26:39+00:00", "motivo": None}
        for ident, nombre in ((CHAT, "Kestrel 2 30B sin censura (local, visión, 512K)"), (OTRO, "Wren Mini 4B (local, 128K)"))]})
    guarda("servicios-externos.json", {"version": 1, "capturado": AHORA, "resumen": {"sano": 1, "presente": 1}, "servicios": [
        {"id": "egemma", "estado": "sano", "motivo": "responde a su comprobación de salud", "propietario": "externo",
         "propiedad": "sin agente de Brida ni ejecutable bajo sus raíces", "puede_reparar": False,
         "instruccion": "Servicio externo: no lo gestiona Brida. Ábrelo o instálalo con su propio mantenedor.", "identidad": "~/egemma"},
        {"id": "laya-mlx", "estado": "presente", "motivo": "su identidad existe pero no responde ahora", "propietario": "brida",
         "propiedad": "su ejecutable vive bajo una raíz de instalación de Brida", "puede_reparar": False,
         "instruccion": "Brida lo posee pero no puede repararlo: falta receta o credencial.", "identidad": "~/laya"}]})
    guarda("salud.json", {"version_contrato": 1, "estado": "ok", "error": None, "capturado": "2026-12-01T05:51:03Z", "puntuacion": 60,
                          "cobertura": 1.0, "comprobaciones": [
                              {"id": "motor:llamacpp", "categoria": "motores", "estado": "critico", "peso": 25, "reparable": True,
                               "causa": "Está instalado, pero no responde.", "evidencias": ["la prueba de humo no pasó"]}]})
