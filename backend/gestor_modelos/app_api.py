"""Contratos `estado-app` y `explorar` para la app: despacho de las dos órdenes nuevas desde
`modelos-control`.

No cambia `estado` ni ninguna salida anterior. Las dos órdenes nuevas son de solo lectura: `estado-app`
reutiliza `estado_menu()` (sin `ps`/`lsof`/footprint) y `explorar` reutiliza `explorar.explorar()`.
Ninguna llama a `sincronizar`, `contexto`, `motor`, `razonamiento`, `imponer` ni `activar`.

`planificar` y `asistir` añaden `planificar` y `asistir` sin cambiar las salidas anteriores.
`planificar` reutiliza `descargas.preparar()` y persiste el plan en `planes.py`; `asistir` envuelve
`agente.consultar()` con la guardia de cancelación. Las pruebas sustituyen siempre al agente por un
doble: nunca cargan un modelo.
"""


from .app_api_planificacion import (  # noqa: F401
    VERSION, MAX_ENTRADA_B7, MAX_ENTRADA_PERFILES, MAX_ENTRADA_ASISTIR, MAX_ADJUNTOS, MAX_TEXTO_ADJUNTOS,
    TIPOS_ADJUNTO, MODALIDADES_GENERACION, EntradaDemasiadoGrande, _leer_json_limitado, _clasificar_error,
    _volumen_montado, _bytes_disponibles, _archivos, _encaje_del_plan, _compatibilidad, _sidecar_plan, planificar,
)

from .app_api_servicios_estado import (  # noqa: F401
    CAMPOS_SNAPSHOT, estado_app, explorar, MAX_STDIN_CUENTA, _MENSAJES_CUENTA, ESTADOS_COMPROBACION,
    PLAZO_COMPROBAR_CUENTA, cuenta_json, SALUD_FORMA_ESTADO, SALUD_FORMA_COMPROBAR, SALUD_FORMA_EXPORTAR,
    SALUD_FORMAS, SALUD_MAX_STDIN, SALUD_CAMPOS, SALUD_PLAZO_S, SALUD_APLAZADA, ErrorSalud, _despachar_salud,
    _despachar_sistema,
)

from .app_api_asistente import (  # noqa: F401
    TAREAS_B3, _con_adjuntos, _asistir_diagnostico, _herramienta_diagnostico, asistir,
)

from .app_api_operaciones import (  # noqa: F401
    _despachar_b8, _despachar_descargas_g4,
)

from .app_api_ordenes_servicios import (  # noqa: F401
    ACCIONES_PERFIL, _despachar_perfil_rendimiento,
)

from .app_api_frontera import (  # noqa: F401
    PREFIJO_PROGRESO_PROMPT, despachar, _despachar_sin_operacion,
)
