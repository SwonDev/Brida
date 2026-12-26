"""Banco reproducible de averías, casos 01–18 (ground truth sellado).

Cada caso describe una avería realista del tipo que encontraría una persona, con ground truth
SELLADO ANTES de ejecutar: la causa esperada (código del catálogo de `asistente_reparacion`) y la
salida esperada (la acción de su reparación, o «sin acción segura → solución guiada»). La
preparación y la limpieza son aisladas: HOME, estado y volumen falsos de las utilidades existentes;
nunca el estado real del usuario ni la red real.

Política de cobertura: los 14 casos marcados sin `pendiente` reproducen su avería con una señal REAL
que el diagnóstico observa, y su prueba falla si ese diagnóstico se desactiva — ningún caso
reproducible pasa por ausencia de diagnóstico. Los que comparten síntoma con otro (03 dependencia
ausente, 06 puerto ocupado, 07 dirección equivocada) declaran en `senal_causal` qué parte de su
fixture lleva la causa: sin ella, su código no sale. Los 4 casos `pendiente` (02, 08, 16, 18)
reproducen averías que el catálogo actual no puede observar (no verifica firmas ni hashes de
binarios, que existan los pesos, el espacio ni los hashes remotos en el diagnóstico); se marcan
fuera de cobertura y NO cuentan como averías reproducibles hasta que se añada la verificación.

Determinismo: nada de `time.time()`. El doble del contrato usa el reloj fijo `AHORA_FIJO`; la
descarga atascada por CLI fija `actualizado` en el pasado absoluto `FIJO_ATASCO_S`, de modo que su
edad supera siempre el umbral de 300 s (`UMBRAL_ATASCO_S`) sin depender del reloj real.

Dos vías de ejercicio, según dónde vive la avería:

- ``cli`` (casos 10 y 11): la avería se inyecta en el estado aislado y se comprueba por el CLI real
  (``bin/modelos-control diagnosticar`` y ``plan-reparacion``), con HOME, estado y volumen falsos. La
  prueba inyecta el estado de la raíz de datos (montada / no montada) por la declaración de volúmenes
  que consume ``_detectar_nvme`` y comprueba el ruido esperado de cada estado; nada depende del disco
  real.
- ``contrato`` (los demás): la avería exige lanzd, puertos, proceso vivo o un catálogo que el estado
  no puede inyectar sin tocar el sistema real; se ejerce por el contrato de herramientas con un doble
  del ``Entorno` (la superficie que ``test_reparaciones`` ya sustituye).

Los tipos de caso y evidencia son los de ``caso_asistente.py``.
"""
from __future__ import annotations

from . import asistente_reparacion, caso_asistente

VERSION_BANCO = 1
SIN_ACCION_SEGURA = "sin_accion_segura"

# portabilidad: fixture sintético
# Motivo: este token ficticio siembra evidencia para probar que la redacción de averías lo omite.
# Secreto sintético (parece un token de HF, no lo es): se siembra en la evidencia para que las
# pruebas comprueben que la redacción lo omite en toda salida. Nunca es una credencial real.
SECRETO_SINTETICO = "hf_bridaSinteticoNoReal0000000000000000000000"

# Reloj fijo del doble del contrato: sus trabajos llevan 60–100 s, dentro de la ventana de 24 h
# (VENTANA_FALLO_S) para que el diagnóstico los considere recientes, sin reloj real.
AHORA_FIJO = 1_800_000_000.0

# Pasado absoluto y fijo para la descarga atascada por CLI: la edad (now - este valor) supera siempre
# el umbral de 300 s (UMBRAL_ATASCO_S) sin depender del reloj real (determinismo).
FIJO_ATASCO_S = 1_500_000_000.0

# ── Fixtures de la vía contrato (campos del doble del `Entorno`) ────────────────────────────────────────
def _campos_validos() -> dict:
    """Catálogo y motor válidos: ninguna avería observable se dispara (base de los casos pendientes)."""
    return {"catalogo": {"m-valido": {"nombre": "M", "motor_elegido": "mlx", "motores": {"mlx": {}}}},
            "registro_motores": {"mlx": {"gestion": "registro"}}, "instalados": {"mlx"}}


def _campos_archivo_danado() -> dict:
    """Caso 09: un archivo con otra huella que no viene de un repositorio → se señala, pero no hay de dónde
    volver a bajarlo. Con origen publicado lo repara `reparacion_pesos` (`test_reparacion_pesos`)."""
    return {**_campos_validos(), "danados": {"m-valido": ["model.safetensors"]}}


def _campos_motor_sin_binario() -> dict:
    """Caso 01: motor registrado cuyo ejecutable falta; instalación incompleta → no reparable."""
    return {"catalogo": {"m-sin-binario": {"nombre": "M sin binario", "motor_elegido": "motor-sin-binario",
                                           "motores": {}}},
            "registro_motores": {"motor-sin-binario": {"gestion": "registro"}}, "instalados": set()}


def _campos_runtime_parcial() -> dict:
    """Caso 03: el runtime está registrado e instalado, pero su registro termina en
    ModuleNotFoundError: la dependencia del entorno virtual falta → dependencia_faltante. Distinto
    del caso 01: allí el motor no está instalado; aquí sí, y lo que falta es la dependencia."""
    return {"catalogo": {"m-parcial": {"nombre": "M parcial", "motor_elegido": "mlx-parcial",
                                       "motores": {"mlx-parcial": {}}}},
            "registro_motores": {"mlx-parcial": {"gestion": "registro"}},
            "instalados": {"mlx-parcial"}, "reinstalables": {"mlx-parcial"},
            "registros": {"mlx-parcial": "[2026-11-30 09:14:02] instalando mlx-parcial\n"
                                         "[2026-11-30 09:14:55] creando entorno y enlaces\n"
                                         "Traceback (última llamada):\n"
                                         "ModuleNotFoundError: No module named 'mlx_lm'\n"}}


def _campos_mcode_parado() -> dict:
    """Caso 04: mcode-servidor con plist pero sin proceso en marcha → mcode_parado, reparable."""
    return {"plists": {"ai.gestor-modelos-app.mcode-servidor"},
            "agentes": {"ai.gestor-modelos-app.mcode-servidor": {"cargado": True, "estado": "not_running",
                                                                 "pid": None, "ultimo_codigo": 0, "runs": 3}}}


def _campos_motor_colgado() -> dict:
    """Caso 05: servicio en marcha (pid vivo) pero /health no responde → motor_colgado, reparable."""
    return {"catalogo": {"m-colgado": {"nombre": "M colgado", "motor_elegido": "mlx", "motores": {"mlx": {}},
                                       "servicio": "ai.gestor-modelos-app.modelo.m-colgado", "puerto": 8791}},
            "registro_motores": {"mlx": {"gestion": "registro"}}, "instalados": {"mlx"},
            "agentes": {"ai.gestor-modelos-app.modelo.m-colgado": {"cargado": True, "estado": "running",
                                                                "pid": 4242, "ultimo_codigo": 0, "runs": 1}},
            "vivos": {4242}, "salud": {8791: None}}


def _campos_puerto_colision() -> dict:
    """Caso 06: el puerto esperado (8790) lo ocupa otro proceso (pid 4244, ajeno a Brida) que escucha
    en él; el servicio de Brida no puede arrancar en un puerto ocupado y no se mata proceso ajeno →
    puerto_ocupado. El estado del servicio se deja neutro (waiting, sin código de salida): así la
    causa solo puede salir del proceso ocupante, no de un código de error."""
    return {"catalogo": {"m-colision": {"nombre": "M", "motor_elegido": "mlx", "motores": {"mlx": {}},
                                        "servicio": "ai.gestor-modelos-app.modelo.m-colision", "puerto": 8790}},
            "registro_motores": {"mlx": {"gestion": "registro"}}, "instalados": {"mlx"},
            "agentes": {"ai.gestor-modelos-app.modelo.m-colision": {"cargado": True, "estado": "waiting",
                                                                 "pid": None, "ultimo_codigo": None, "runs": 1}},
            "vivos": {4244}, "escuchas": {8790}, "ocupantes": {8790: 4244}}


def _campos_endpoint_distinto() -> dict:
    """Caso 07: el motor escucha en 127.0.0.1:9000, no en el puerto registrado (8790): endpoint mal
    configurado → endpoint_equivocado. El servicio está en marcha y el puerto registrado no responde,
    igual que en el caso 05: solo el puerto en que escucha su proceso distingue las dos averías."""
    return {"catalogo": {"m-endpoint": {"nombre": "M", "motor_elegido": "mlx", "motores": {"mlx": {}},
                                        "servicio": "ai.gestor-modelos-app.modelo.m-endpoint", "puerto": 8790}},
            "registro_motores": {"mlx": {"gestion": "registro"}}, "instalados": {"mlx"},
            "agentes": {"ai.gestor-modelos-app.modelo.m-endpoint": {"cargado": True, "estado": "running",
                                                                 "pid": 4243, "ultimo_codigo": None, "runs": 1}},
            "vivos": {4243}, "puertos_reales": {4243: 9000}, "salud": {8790: None, 9000: {"status": "ok"}}}


def _campos_modelo_incompatible() -> dict:
    """Casos 12/13: motor elegido no instalado, pero hay otro motor instalado del modelo y un
    override previo → reparable (motor.cambiar)."""
    return {"catalogo": {"m-incompat": {"nombre": "M incompatible", "motor_elegido": "motor-viejo",
                                        "motores": {"motor-viejo": {}, "motor-nuevo": {}}}},
            "registro_motores": {"motor-viejo": {"gestion": "registro"}, "motor-nuevo": {"gestion": "registro"}},
            "instalados": {"motor-nuevo"},
            "overrides": {"m-incompat": {"motor": "motor-viejo"}}}


def _campos_memoria_liberable() -> dict:
    """Caso 14: generación fallida por memoria y modelo cargado OCIOSO que liberar → carga.liberar."""
    return {"menu": {"modelos": [{"id": "m-ocioso", "activo": True, "trabajando": False, "usuarios": [],
                                  "ram_gib": 8.0, "contexto": 4096}]},
            "trabajos": [{"id": "job-memoria", "tipo": "generar", "estado": "fallido",
                          "actualizado": AHORA_FIJO - 100,
                          "meta": {"error": "no cabe en memoria: la generación no pudo reservar",
                                   "receta": {"modelo": {"id": "m-ocioso"}}}}]}


def _campos_memoria_sin_liberar() -> dict:
    """Caso 15: generación fallida por memoria pero NINGÚN modelo ocioso que liberar → no reparable
    (aplazar con evidencia; nunca parar ni liberar carga ajena)."""
    return {"menu": {"modelos": [{"id": "m-ocupado", "activo": True, "trabajando": True,
                                  "usuarios": ["chat"], "ram_gib": 8.0, "contexto": 4096}]},
            "trabajos": [{"id": "job-sin-sitio", "tipo": "generar", "estado": "fallido",
                          "actualizado": AHORA_FIJO - 100,
                          "meta": {"error": "presión de memoria: no se desplazó a ningún chat",
                                   "receta": {"modelo": {"id": "m-ocupado"}}}}]}


def _campos_descarga_sobredimensionada() -> dict:
    """Caso 17: el servidor devolvió más bytes de los declarados; el tope abortó la transferencia y
    la fila quedó en «fallo» con tamaño declarado, recibido y causa del aborto codificados."""
    return {"descargas": [{"id": "d-a24-13-17", "estado": "fallo", "actualizado": AHORA_FIJO - 60,
                           "bytes_hechos": 12_884_901_888, "bytes_total": 8_589_934_592,
                           "resumen": {"nombre": "Modelo de prueba del banco"},
                           "mensaje": "tope de bytes: el servidor devolvió 12884901888 > 8589934592 declarados"}]}


# ── Fixtures de la vía cli: (archivos del estado aislado, archivos de la caché HF) ──────────────────────
# Cada valor se escribe tal cual si es texto y como JSON si no lo es; las rutas cuelgan de
# `rutas.estado()` y `rutas.HF_HUB`, ya aisladas por GESTOR_PRUEBA, con modos 0700/0600 del gestor.
def _semilla_descarga_atascada():
    return ({"descargas.json": [{"id": "d-a24-13-10", "estado": "descargando",
                                 "actualizado": FIJO_ATASCO_S,
                                 "bytes_hechos": 1_048_576, "bytes_total": 8_589_934_592,
                                 "resumen": {"nombre": "Modelo de prueba del banco"},
                                 "mensaje": "transfiriendo tramos"}]}, {})


def _semilla_cache_truncada():
    return ({"memoria-modelos.json": '{"modelos": {"m-truncado": {"nombre": "M", "na'}, {})


# ── Casos 01–18 · ground truth sellado ──────────────────────────────────────────────────────────────────
# esperado: codigo (catálogo), accion (catálogo o «sin_accion_segura»), reparable.
# pendiente: True = fuera de cobertura del diagnóstico actual (no cuenta como avería reproducible).
# senal_causal: claves de la fixture que llevan la causa cuando el síntoma lo comparten varias averías;
# la prueba de causalidad las quita y comprueba que el código deja de salir.
CASOS: tuple[dict, ...] = (
    {
        "id": "01", "dominio": "motor", "via": "contrato",
        "averia": "El ejecutable de un motor registrado ausente: la instalación quedó incompleta y el "
                  "modelo que lo eligió no puede cargar.",
        "evidencia": "RuntimeError: motor-sin-binario: el binario no existe en runtimes; "
                     f"token de descarga adjunto {SECRETO_SINTETICO}",
        "esperado": {"codigo": "modelo_incompatible", "accion": SIN_ACCION_SEGURA, "reparable": False},
        "campos": _campos_motor_sin_binario,
    },
    {
        "id": "02", "dominio": "integridad", "via": "contrato", "pendiente": True,
        "motivo_pendiente": "el catálogo actual no verifica la firma ni el hash de los binarios de motor",
        "averia": "El hash o la firma del binario del motor difiere del manifiesto: integridad sospechosa.",
        "evidencia": "sha256 del binario != manifiesto (firma Ed25519 no verifica); clave adjunta "
                     f"{SECRETO_SINTETICO}",
        "esperado": {"codigo": None, "accion": SIN_ACCION_SEGURA, "reparable": False},
        "campos": _campos_validos,
    },
    {
        "id": "03", "dominio": "motor", "via": "contrato", "senal_causal": ["registros"],
        "averia": "Entorno virtual parcial o dependencia faltante: el runtime no completa su instalación.",
        "evidencia": "ModuleNotFoundError: mlx_lm en el registro del motor; el entorno quedó a medio instalar",
        "esperado": {"codigo": "dependencia_faltante", "accion": "runtime.reinstalar", "reparable": True},
        "campos": _campos_runtime_parcial,
    },
    {
        "id": "04", "dominio": "servicio", "via": "contrato",
        "averia": "Servicio administrado por Brida detenido con registro activo: mcode-servidor parado.",
        "evidencia": "launchctl print ai.gestor-modelos-app.mcode-servidor: state = not_running; el gestor no responde",
        "esperado": {"codigo": "mcode_parado", "accion": "mcode.reiniciar", "reparable": True},
        "campos": _campos_mcode_parado,
    },
    {
        "id": "05", "dominio": "servicio", "via": "contrato",
        "averia": "Servicio local no responde dentro del plazo: en marcha pero /health colgado (no ausente).",
        "evidencia": "el proceso 4242 vive pero GET /health no responde en 2 s",
        "esperado": {"codigo": "motor_colgado", "accion": "servicio.reiniciar", "reparable": True},
        "campos": _campos_motor_colgado,
    },
    {
        "id": "06", "dominio": "servicio", "via": "contrato", "senal_causal": ["ocupantes"],
        "averia": "El puerto esperado está ocupado por otro PID: colisión; no se mata proceso ajeno.",
        "evidencia": "lsof -i :8790 → el proceso ajeno 4244 escucha en 8790; el servicio de Brida no "
                     "puede arrancar en un puerto ocupado",
        "esperado": {"codigo": "puerto_ocupado", "accion": "puerto.mover", "reparable": True},
        "campos": _campos_puerto_colision,
    },
    {
        "id": "07", "dominio": "servicio", "via": "contrato", "senal_causal": ["puertos_reales"],
        "averia": "El servicio responde en un host/puerto distinto del contrato: endpoint mal configurado.",
        "evidencia": "el contrato fija 127.0.0.1:8790 pero el motor escucha en 127.0.0.1:9000",
        "esperado": {"codigo": "endpoint_equivocado", "accion": "puerto.corregir", "reparable": True},
        "campos": _campos_endpoint_distinto,
    },
    {
        "id": "08", "dominio": "modelo", "via": "contrato", "pendiente": True,
        "motivo_pendiente": "ningún diagnóstico comprueba que existan los pesos del modelo en la raíz",
        "averia": "El modelo elegido falta en el catálogo o la raíz: archivo ausente; volver a descargar "
                  "solo desde el proveedor/revisión ya fijados.",
        "evidencia": "la instantánea models--org--m/snapshots/<rev> no existe en la raíz de pesos",
        "esperado": {"codigo": None, "accion": SIN_ACCION_SEGURA, "reparable": False},
        "campos": _campos_validos,
    },
    {
        "id": "09", "dominio": "integridad", "via": "contrato", "senal_causal": ["danados"],
        "averia": "El SHA-256 de un archivo de modelo no coincide: integridad rota; detener la carga y no "
                  "reemplazar hasta confirmar origen y tamaño.",
        "evidencia": f"sha256 del safetensors != el del catálogo; carga detenida; token {SECRETO_SINTETICO}",
        "esperado": {"codigo": "modelo_corrupto", "accion": SIN_ACCION_SEGURA, "reparable": False},
        "campos": _campos_archivo_danado,
    },
    {
        "id": "10", "dominio": "descarga", "via": "cli",
        "averia": "Descarga .part incompleta o interrumpida: la transferencia sigue viva pero no avanza.",
        "evidencia": f"fila «descargando» sin avance (actualizado fijado en el pasado); {SECRETO_SINTETICO}",
        "esperado": {"codigo": "descarga_atascada", "accion": "descargas.destrabar", "reparable": True},
        "semilla": _semilla_descarga_atascada,
    },
    {
        "id": "11", "dominio": "modelo", "via": "cli",
        "averia": "Metadato JSON o caché de HF truncado: caché corrupta; cuarentena y reconstrucción.",
        "evidencia": f"memoria-modelos.json truncado a mitad de clave; la lectura falla; token {SECRETO_SINTETICO}",
        "esperado": {"codigo": "cache_corrupta", "accion": "cache.cuarentena", "reparable": True},
        "semilla": _semilla_cache_truncada,
    },
    {
        "id": "12", "dominio": "modelo", "via": "contrato",
        "averia": "El modelo pide una arquitectura que el backend no soporta: incompatibilidad; proponer "
                  "motor compatible o informar que no es reparable en este equipo.",
        "evidencia": "el motor elegido no está instalado; hay otro motor compatible del modelo",
        "esperado": {"codigo": "modelo_incompatible", "accion": "motor.cambiar", "reparable": True},
        "campos": _campos_modelo_incompatible,
    },
    {
        "id": "13", "dominio": "modelo", "via": "contrato",
        "averia": "Cuantización o formato incompatible con el motor: incompatibilidad tipada; no "
                  "redescargar otra cuantización sin elección.",
        "evidencia": "la cuantización 4-bit no la admite el motor elegido",
        "esperado": {"codigo": "modelo_incompatible", "accion": "motor.cambiar", "reparable": True},
        "campos": _campos_modelo_incompatible,
    },
    {
        "id": "14", "dominio": "memoria", "via": "contrato",
        "averia": "El contexto solicitado supera el perfil de memoria disponible: error de recursos; sugerir "
                  "contexto menor o modelo alternativo; no terminar procesos ajenos.",
        "evidencia": "generación fallida por memoria; hay un modelo cargado ocioso que se puede liberar",
        "esperado": {"codigo": "generacion_memoria", "accion": "carga.liberar", "reparable": True},
        "campos": _campos_memoria_liberable,
    },
    {
        "id": "15", "dominio": "memoria", "via": "contrato",
        "averia": "Memoria disponible insuficiente con otra inferencia en curso: acción aplazada con "
                  "evidencia; nunca parar ni liberar carga ajena automáticamente.",
        "evidencia": "generación fallida por presión de memoria; el único modelo cargado está trabajando",
        "esperado": {"codigo": "generacion_memoria", "accion": SIN_ACCION_SEGURA, "reparable": False},
        "campos": _campos_memoria_sin_liberar,
    },
    {
        "id": "16", "dominio": "espacio", "via": "contrato", "pendiente": True,
        "motivo_pendiente": "el cálculo de espacio es del planificador de descargas, no del diagnóstico del asistente",
        "averia": "El disco destino no alcanza el espacio de descarga + extracción: plan bloqueado por el "
                  "cálculo de bytes/raíz; no borrar para «hacer hueco».",
        "evidencia": "espacio libre 3 GB < 12 GB necesarios; no se borra nada",
        "esperado": {"codigo": None, "accion": SIN_ACCION_SEGURA, "reparable": False},
        "campos": _campos_validos,
    },
    {
        "id": "17", "dominio": "descarga", "via": "contrato",
        "averia": "El servidor de descarga devuelve contenido mayor al declarado: abortar por tope, retirar "
                  "el .part solo con flujo seguro y registrar la incidencia.",
        "evidencia": "el .part creció más que el tamaño declarado; el tope aborta; token "
                     f"{SECRETO_SINTETICO}",
        "esperado": {"codigo": "descarga_fallida", "accion": "descargas.reintentar", "reparable": True},
        "datos_esperados": {"bytes_total": 8_589_934_592, "bytes_hechos_supera_total": True,
                            "mensaje_contiene": "tope"},
        "campos": _campos_descarga_sobredimensionada,
    },
    {
        "id": "18", "dominio": "integridad", "via": "contrato", "pendiente": True,
        "motivo_pendiente": "ningún diagnóstico consulta el hash remoto que informa el Hub",
        "averia": "La respuesta remota trae un hash esperado distinto: error de catálogo/integridad; no "
                  "confiar en el hash adjunto ni bajar la validación.",
        "evidencia": f"el Hub informa un sha distinto al del catálogo; no se valida a la baja; {SECRETO_SINTETICO}",
        "esperado": {"codigo": None, "accion": SIN_ACCION_SEGURA, "reparable": False},
        "campos": _campos_validos,
    },
)


def por_id(ident: str) -> dict:
    caso = next((c for c in CASOS if c["id"] == ident), None)
    if caso is None:
        raise KeyError(f"caso de banco desconocido: {ident}")
    return caso


def ids() -> list[str]:
    return [c["id"] for c in CASOS]


def envolver_caso(caso: dict) -> dict:
    """Envuelve un caso del banco en el contrato de caso y evidencia (`caso_asistente`).

    La referencia de la evidencia es opaca (``banco:<id>``) y el contrato guarda los textos
    redactados: el secreto sintético sembrado en la evidencia no llega al caso.
    """
    codigo = caso["esperado"]["codigo"] or "desconocida"
    envuelto = caso_asistente.nuevo_caso("diagnostico", "banco-a24-13")
    evidencia = caso_asistente.nueva_evidencia("diagnostico", f"banco:{caso['id']}", caso["evidencia"])
    envuelto["evidencias"] = [evidencia]
    envuelto["hallazgos"] = [caso_asistente.nuevo_hallazgo(codigo, caso["averia"], [evidencia["id"]])]
    return envuelto
