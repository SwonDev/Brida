"""Órdenes de operación de modelos: instalación de motores, mantenimiento, generación, plan, modelos y
ajustes y descargas."""

from __future__ import annotations

from .app_api_planificacion import (
    VERSION,
    MAX_ENTRADA_B7,
    EntradaDemasiadoGrande,
    _datos_opcionales,
    _leer_json_limitado,
)
from .app_api_servicios_estado import _despachar_sistema


def _despachar_instalar(argv: list[str], stdin=None) -> dict | None:
    """Bloque aditivo; delega en `instalar_motor` y reutiliza el registro de trabajos."""
    from . import instalar_motor as _instalar

    # Propuesta y aplicación de la reinstalación automática de motores de registro ausentes.
    if argv == ["motor-instalar", "plan", "--json"]:
        from . import motores_autoinstalar as _auto
        return _auto.plan()
    if argv == ["motor-instalar", "aplicar", "--json-stdin"]:
        from . import motores_autoinstalar as _auto
        try:
            datos = _leer_json_limitado(stdin, exigir_objeto=False)
        except EntradaDemasiadoGrande:
            return {"version_contrato": VERSION, "estado": "error",
                    "error": {"codigo": "entrada",
                              "mensaje": f"entrada demasiado grande (máximo {MAX_ENTRADA_B7} bytes)"}}
        except ValueError as exc:
            return {"version_contrato": VERSION, "estado": "error",
                    "error": {"codigo": "entrada",
                              "mensaje": f"la entrada no es un JSON válido: {exc}"[:400]}}
        return _auto.aplicar(datos)
    if argv[:2] == ["motor", "instalar"]:
        # El verbo es `motor-instalar`: `motor <id> <motor>` sigue siendo la selección persistente.
        return {
            "version_contrato": VERSION,
            "estado": "error",
            "error": {"codigo": "orden", "mensaje": "orden no permitida en app_api"},
        }
    if argv[:1] == ["motor-instalar"]:
        argv = ["motor", "instalar", *argv[1:]]
        if (
            len(argv) == 4
            and argv[2] not in ("confirmar", "estado", "cancelar")
            and argv[3] == "--json"
        ):
            return _instalar.propuesta(argv[2], explicita=True)
        if len(argv) == 6 and argv[2] == "deshacer" and argv[5] == "--json":
            return _instalar.deshacer(argv[3], argv[4])
        if len(argv) == 5 and argv[4] == "--json" and argv[2] not in (
            "confirmar", "estado", "cancelar", "deshacer"
        ):
            # Versión opcional, `motor-instalar <id> <versión> --json`.
            return _instalar.propuesta(argv[2], version=argv[3], explicita=True)
        if len(argv) == 4 and argv[2] == "confirmar" and argv[3] == "--json-stdin":
            datos = _leer_json_limitado(stdin, exigir_objeto=False)
            automatico = isinstance(datos, dict) and datos.get("automatico") is True
            return _instalar.iniciar(datos, pedido=not automatico)
        if len(argv) == 5 and argv[2] == "estado" and argv[4] == "--json":
            sal = _instalar.estado(argv[3])
            return sal or {
                "version_contrato": VERSION,
                "estado": "error",
                "error": {
                    "codigo": "no_encontrado",
                    "mensaje": "trabajo no encontrado",
                },
            }
        if len(argv) == 5 and argv[2] == "cancelar" and argv[4] == "--json":
            sal = _instalar.cancelar(argv[3])
            return sal or {
                "version_contrato": VERSION,
                "estado": "error",
                "error": {
                    "codigo": "no_encontrado",
                    "mensaje": "trabajo no encontrado",
                },
            }
        return None
    if argv[:2] == ["trabajo", "estado"] and len(argv) == 4 and argv[3] == "--json":
        return _instalar.estado(argv[2])  # None: lo puede despachar `plan ejecutar`
                                          # más adelante
    if argv[:2] == ["trabajo", "cancelar"] and len(argv) == 4 and argv[3] == "--json":
        return _instalar.cancelar(argv[2])
    return None


def _despachar_mantenimiento(argv: list[str], stdin=None) -> dict | None:
    """Bloque aditivo; `iniciar` devuelve el job_id y lanza un hijo controlado.

    El registro guarda argv, PID y marca de inicio; la cancelación se diferencia durante la escritura
    atómica. Las formas antiguas `verificar`, `recomendaciones --refrescar` y `probar-pendientes`
    siguen fuera.
    """
    if (
        argv[:2] == ["trabajo", "iniciar"]
        and len(argv) == 3
        and argv[2] == "--json-stdin"
    ):
        from . import mantenimiento_app as _mantenimiento

        return _mantenimiento.iniciar(_leer_json_limitado(stdin))
    if argv[:2] == ["trabajo", "estado"] and len(argv) == 4 and argv[3] == "--json":
        from . import mantenimiento_app as _mantenimiento

        return _mantenimiento.estado(argv[2])
    if argv[:2] == ["trabajo", "cancelar"] and len(argv) == 4 and argv[3] == "--json":
        from . import mantenimiento_app as _mantenimiento

        return _mantenimiento.cancelar(argv[2])
    return None


def _despachar_generar(argv: list[str], stdin=None) -> dict | None:
    """`generar --json-stdin`, `generar-recursos --json` y su parte de `trabajo estado|cancelar` (devuelve None
    si el trabajo no es una generación, para que lo atienda `plan ejecutar`)."""
    if argv == ["generar", "--json-stdin"]:
        from . import generar as _generar
        return _generar.iniciar(_leer_json_limitado(stdin))
    if argv in (["generar", "proponer", "--json-stdin"], ["generar", "entradas", "--json-stdin"]):
        from . import eleccion_generacion as _eleccion
        return (_eleccion.proponer if argv[1] == "proponer" else _eleccion.entradas)(_leer_json_limitado(stdin))
    if argv == ["generar-recursos", "--json"]:
        from . import generar as _generar
        return _generar.recursos_contrato()
    if argv[:1] == ["vlm-servicio"]:   # Chat multimodal efímero
        from . import vlm_servicio as _vlm
        if argv[1:] == ["iniciar", "--json-stdin"]:
            return _vlm.iniciar(_leer_json_limitado(stdin))
        if argv[1:] == ["chat", "--json-stdin"]:
            return _vlm.chat(_leer_json_limitado(stdin))
        if argv[1:] == ["parar", "--json"]:
            return _vlm.parar()
        if argv[1:] == ["estado", "--json"]:
            return _vlm.estado()
        raise ValueError("vlm-servicio iniciar|chat --json-stdin, parar|estado --json")
    if argv == ["imagenes-similares", "--json-stdin"]:
        from . import imagenes_similares as _similares
        return _similares.buscar(_leer_json_limitado(stdin))
    if argv == ["inventario-manifiesto", "--json"]:
        from . import manifiesto as _manifiesto
        return _manifiesto.manifiesto()
    if argv == ["comfyui-lista-curada", "--json"]:   # Nodos de las plantillas curadas (solo lectura)
        from . import inspector_comfyui as _inspector
        return _inspector.lista_curada()
    if argv == ["comfyui-guardar-plantilla", "--json-stdin"]:   # Plantilla validada de la persona
        from . import inspector_comfyui as _inspector
        return _inspector.guardar_plantilla(_leer_json_limitado(stdin))
    if argv == ["comfyui-flujos", "--json"]:   # los flujos oficiales y lo que se puede hacer con cada uno
        from . import flujos_comfyui as _flujos
        return _flujos.catalogo()
    if argv[:1] == ["comfyui-flujos"] and len(argv) == 3 and argv[2] == "--json-stdin" \
            and argv[1] in ("analizar", "importar", "quitar"):
        from . import flujos_comfyui as _flujos
        return {"analizar": _flujos.analizar, "importar": _flujos.importar, "quitar": _flujos.quitar}[argv[1]](
            _leer_json_limitado(stdin))
    if argv in (["capacidad", "--json"], ["capacidad", "--json-stdin"]):   # Memoria por contexto y capacidad
        from . import memoria as _memoria
        return _memoria.capacidad(_leer_json_limitado(stdin) if argv[1] == "--json-stdin" else None)
    if argv == ["memoria", "calibrar", "--json-stdin"]:   # Calibración (trabajo)
        from . import memoria as _memoria
        return _memoria.calibrar(_leer_json_limitado(stdin))
    if argv[:1] == ["generaciones"] and len(argv) == 3 and argv[2] == "--json-stdin" \
            and argv[1] in ("listar", "borrar", "restaurar"):   # Galería de generaciones
        from . import generaciones as _gal
        return {"listar": _gal.listar, "borrar": _gal.borrar, "restaurar": _gal.restaurar}[argv[1]](
            _leer_json_limitado(stdin))
    if argv == ["generar", "componentes", "--json-stdin"]:   # Componentes automáticos
        from . import componentes as _comp
        return _comp.componentes(_leer_json_limitado(stdin))
    if argv in (["generar", "guardar", "--json-stdin"], ["generar", "descartar", "--json-stdin"]):
        from . import generar as _generar
        return (_generar.guardar if argv[1] == "guardar" else _generar.descartar)(_leer_json_limitado(stdin))
    if argv == ["generar", "sitio", "--json-stdin"]:
        from . import generar_trabajos as _trabajos_generar
        return _trabajos_generar.hacer_sitio(_leer_json_limitado(stdin))
    if argv[:1] == ["generar"] and len(argv) == 3 and argv[2] == "--json-stdin" and argv[1] in ("quedarse", "version", "exportar"):
        from . import generar_construccion as _piezas
        return {"quedarse": _piezas.quedarse, "version": _piezas.elegir_version, "exportar": _piezas.exportar}[argv[1]](_leer_json_limitado(stdin))
    if argv == ["identificar", "--json-stdin"] or argv == ["identificar", "importar", "--json-stdin"]:
        from . import identificar as _id
        datos = _leer_json_limitado(stdin)
        return _id.importar(datos) if argv[1] == "importar" else _id.iniciar(datos)
    if argv[:1] == ["autopiloto"] and len(argv) == 3:   # Autopiloto
        from . import autopiloto as _ap
        verbo, forma = argv[1], argv[2]
        if verbo == "estado" and forma == "--json":
            return _ap.estado_resumen()
        from . import migracion as _mig
        # Lectura y plan (diagnosticar, plan, reparar, leer-logs-acotados) y verbos que cambian cosas (ejecutar y
        # revertir, con la confirmación del usuario; ensayar, sin cambios). El asistente `asistir` solo recibe los
        # primeros.
        verbos = {"diagnosticar": _ap.diagnosticar, "plan": _ap.plan, "reparar": _ap.reparar,
                  "reintentar": _ap.reintentar,   # Recompone el plan tras aceptar la licencia
                  "leer-logs-acotados": _ap.leer_logs_acotados, "ejecutar": _ap.ejecutar,
                  "ensayar": _ap.ensayar, "revertir": _mig.revertir}   # runtimes-al-almacenamiento: migración de runtimes
        if verbo in verbos and forma == "--json-stdin":
            return verbos[verbo](_leer_json_limitado(stdin))
    if argv == ["firma", "estado", "--json"] or argv == ["firma", "registrar", "--json-stdin"]:   # confirmación firmada
        from . import firmas as _firmas
        return _firmas.estado() if argv[1] == "estado" else _firmas.registrar(_leer_json_limitado(stdin))
    if argv == ["firma", "pruebas", "registrar", "--json-stdin"]:
        from . import firmas as _firmas
        return _firmas.registrar_pruebas_desde_brida(_leer_json_limitado(stdin))
    if argv == ["firma", "ranura", "registrar", "--json-stdin"]:   # Solo opera con la raíz de una ranura
        from . import firmas as _firmas
        return _firmas.registrar_ranura(_leer_json_limitado(stdin))
    if argv == ["firma", "brida", "revocar", "--json-stdin"]:   # Revoca una clave «Brida Pruebas» (sesión local y firma del operador)
        from . import firmas as _firmas
        return _firmas.revocar_clave_local(_leer_json_limitado(stdin))
    if argv == ["firma", "brida", "alcance", "asignar", "--json-stdin"]:   # Metadatos de una secundaria
        from . import firmas as _firmas
        return _firmas.asignar_alcance_clave(_leer_json_limitado(stdin))
    if argv == ["firma", "brida", "recuperar", "--json-stdin"]:   # Registro dañado, firma del operador
        from . import firmas as _firmas
        return _firmas.recuperar_registro(_leer_json_limitado(stdin))
    if argv == ["firma", "nonces", "reparar", "--json-stdin"]:   # Ledger dañado, firma del operador
        from . import firmas as _firmas
        return _firmas.reparar_nonces(_leer_json_limitado(stdin))
    # Clave de operador: registrar (el primero sin firma; los demás con la de Brida) y revocar. FIRMAR con ella no es
    # un verbo del backend: solo el subcomando explícito ~/.local/libexec/gestor-modelos/operador.
    if argv in (["firma", "operador", "registrar", "--json-stdin"], ["firma", "operador", "revocar", "--json-stdin"]):
        from . import firmas as _firmas
        return (_firmas.registrar_operador if argv[2] == "registrar" else _firmas.revocar_operador)(
            _leer_json_limitado(stdin))
    if argv in (["motor-revertir", "--json-stdin"], ["actualizar-modelo", "revertir", "--json-stdin"],
                ["limpieza", "restaurar", "--json-stdin"]):   # Vueltas atrás de `motor instalar`,
                                                              # `actualizar-modelo` y `limpieza`
        from . import reversibles as _rev
        verbo = {"motor-revertir": _rev.motor_revertir, "actualizar-modelo": _rev.actualizacion_revertir,
                 "limpieza": _rev.limpieza_restaurar}[argv[0]]
        return verbo(_leer_json_limitado(stdin))
    if argv[:2] == ["benchmark-multimedia", "--json"]:   # Benchmarks por modalidad
        from . import benchmark_multimedia as _bm
        return _bm.desde_argv(argv)
    if argv == ["benchmark-multimedia", "ejecutar", "--json-stdin"]:
        from . import benchmark_multimedia as _bm
        return _bm.ejecutar(_leer_json_limitado(stdin))
    if argv == ["benchmark-multimedia", "ab", "--json-stdin"]:   # Prueba A/B de MFLUX (pila estándar y qlip-mlx)
        from . import benchmark_multimedia as _bm
        return _bm.ejecutar_ab(_leer_json_limitado(stdin))
    if len(argv) == 4 and argv[:2] == ["benchmark-multimedia", "ab"] and argv[2] == "--json":
        from . import benchmark_multimedia as _bm
        return _bm.leer_ab(argv[3])
    if argv in (["mflux-qlip", "--json"], ["mflux-qlip", "--json-stdin"]):   # Interruptor de qlip-mlx
        from . import generar as _generar
        from . import motor_mflux as _mflux
        if argv[1] == "--json":
            return {**_mflux.qlip_estado(), "pila_lora": _mflux.pila_lora(_generar.plantillas().values())}
        return _mflux.qlip_fijar(_leer_json_limitado(stdin))
    if argv[:2] == ["historial-operaciones", "--json"]:   # Historial unificado de operaciones
        from . import operaciones as _op
        return _op.desde_argv(argv)
    if argv == ["haru-servicio", "iniciar", "--json-stdin"]:   # Haru full-duplex
        from . import haru_servicio as _haru
        return _haru.iniciar(_leer_json_limitado(stdin))
    if argv[:1] == ["haru-servicio"] and len(argv) == 3 and argv[1] in ("parar", "estado") and argv[2] == "--json":
        from . import haru_servicio as _haru
        return _haru.parar() if argv[1] == "parar" else _haru.estado()
    if argv[:1] == ["voz-servicio"] and len(argv) == 3 and argv[1] in ("iniciar", "iniciar-tts", "parar", "estado") \
            and argv[2] == "--json":   # Voz en tiempo real en loopback, bajo demanda (TTS caliente)
        from . import voz_servicio as _voz
        return {"iniciar": _voz.iniciar, "iniciar-tts": _voz.iniciar_tts, "parar": _voz.parar,
                "estado": _voz.estado}[argv[1]]()
    if argv == ["voz-servicio", "opciones", "--json"]:   # qué voz y qué dictado se usan, y por qué
        from . import voz_eleccion as _voz_eleccion
        return _voz_eleccion.opciones()
    if argv == ["voz-servicio", "elegir", "--json-stdin"]:
        from . import voz_eleccion as _voz_eleccion
        return _voz_eleccion.guardar(_leer_json_limitado(stdin))
    if argv == ["voz-servicio", "medir", "--json-stdin"]:   # banco de voces: trabajo
        from . import voz_banco as _voz_banco
        return _voz_banco.iniciar(_leer_json_limitado(stdin))
    if argv == ["modelo-probar", "--json-stdin"]:   # Prueba y benchmark de embeddings y decisión
        from . import probar_modelo as _probar
        return _probar.iniciar(_leer_json_limitado(stdin))
    if argv[:1] == ["trabajo"] and len(argv) == 4 and argv[1] in ("estado", "cancelar") and argv[3] == "--json":
        from . import autopiloto as _autopiloto
        from . import carga as _carga
        from . import generar as _generar
        from . import identificar as _identificar
        from . import probar_modelo as _probar
        from . import benchmark_multimedia as _bm
        from . import reversibles as _reversibles
        from . import memoria as _memoria_medida
        from . import almacenamiento as _alm_b10
        from . import voz_banco as _voz_banco
        for modulo in (_carga, _generar, _probar, _autopiloto, _identificar, _reversibles, _bm, _memoria_medida,
                       _alm_b10, _voz_banco):
            sal = (modulo.estado if argv[1] == "estado" else modulo.cancelar)(argv[2])
            if sal is not None:
                return sal
    return None


def _despachar_b8(argv: list[str], stdin=None) -> dict | None:
    """`plan ejecutar` + cableado: verbos nuevos del CLI, sin tocar las órdenes ni salidas
    anteriores."""
    from . import ejecutar_plan as _ejecutar
    from . import trabajos as _trabajos

    # Forma nueva del CLI y forma fijada por la aceptación. Ejecutar exige por stdin
    # {"confirmacion": {"confirmado": true, "huella": <la de `planificar` o la de
    # preparar>}}.
    if (argv[:1] == ["ejecutar-plan"] and len(argv) == 3 and argv[2] == "--json") or (
        argv[:2] == ["plan", "ejecutar"] and len(argv) == 4 and argv[3] == "--json"
    ):
        return _ejecutar.ejecutar(argv[-2], datos=_datos_opcionales(stdin))
    # Sin --json: preparar (revalida, no consume) y devolver la huella (la forma de 3 palabras fallaba).
    if (argv[:1] == ["ejecutar-plan"] and len(argv) == 2) or (argv[:2] == ["plan", "ejecutar"] and len(argv) == 3):
        return _ejecutar.preparar(argv[-1])
    if argv[:2] == ["plan", "ejecutar"] or argv[:1] == ["ejecutar-plan"]:
        return None
    if argv[:2] == ["trabajo", "estado"] and len(argv) == 4 and argv[3] == "--json":
        return _ejecutar.estado(argv[2])
    if argv[:2] == ["trabajo", "cancelar"] and len(argv) == 4 and argv[3] == "--json":
        return _ejecutar.cancelar(argv[2])

    # Nombres nuevos para no capturar `cargar`, `descargar`, `liberar` ni `cancelar-descarga`.
    if argv == ["modelo", "estado", "--json"]:   # estado vivo de las cargas (lectura barata del registro)
        from . import carga as _carga

        return _carga.resumen()
    if argv[:1] == ["modelo"] and len(argv) >= 3:
        # Cargar, parar y reiniciar UN modelo: preparación con huella y ejecución confirmada y firmada (trabajo
        # `carga_modelo`). La liberación es SIEMPRE del modelo pedido, nunca global.
        if argv[1] in ("cargar", "liberar", "reiniciar"):
            from . import carga as _carga

            accion, ident, resto = argv[1], argv[2], list(argv[3:])
            contexto, confirmacion, forma = None, None, None
            while resto:
                if resto[0] in ("--json", "--json-stdin") and forma is None:
                    forma = resto.pop(0)
                elif resto[0] == "--contexto" and len(resto) >= 2:
                    contexto = resto[1]
                    resto = resto[2:]
                else:
                    return None
            if forma is None:
                return None
            if forma == "--json-stdin":
                datos = _datos_opcionales(stdin) or {}
                conf = datos.get("confirmacion") if isinstance(datos, dict) else None
                if isinstance(conf, dict):
                    confirmacion = conf
            return _carga.preparar(accion, ident, contexto, confirmacion=confirmacion)
        accion = {
            "descargar": "descargar",
            "cancelar-descarga": "cancelar-descarga",
        }.get(argv[1])
        if accion is None:
            return None
        parametros = (
            {"ident": argv[2]}
            if accion == "descargar"
            else ({"id": argv[2]} if accion == "cancelar-descarga" else {})
        )
        return _trabajos.accion_preparada(accion, parametros)

    # ACE Music: la ficha de la licencia de los pesos de un motor del registro (lectura) y su aceptación
    # explícita (Brida nunca la acepta por la persona).
    if argv[:1] == ["licencia-modelo"]:
        from . import descargas as _desc
        if argv[1:2] == ["aceptar"] and len(argv) == 4 and argv[3] == "--json-stdin":
            try:
                datos = _leer_json_limitado(stdin)
                if not isinstance(datos, dict):
                    raise ValueError("la aceptación exige un objeto JSON")
                if datos.get("aceptado") is not True:
                    raise ValueError("la aceptación exige «aceptado»: true explícito")
                entrada = _desc.registrar_aceptacion_local(argv[2], str(datos.get("nota") or ""))
            except ValueError as ex:
                return {"version_contrato": VERSION, "estado": "error",
                        "error": {"codigo": "entrada", "mensaje": str(ex)}}
            return {"estado": "ok", "licencia": entrada}
        if len(argv) == 3 and argv[2] == "--json":
            return {"estado": "ok", "licencia": _desc.ficha_licencia_pesos(argv[1])}
        return None

    # Alias del CLI que no colisiona con la rama `motor <id> <motor>`.
    if argv[:1] == ["motor-instalar"]:
        traducido = ["motor", "instalar", *argv[1:]]
        return _despachar_instalar(traducido, stdin)

    if argv[:1] == ["motor-desinstalar"]:
        from . import desinstalar_motor as _desinstalar
        return _desinstalar.despachar(argv[1:], lambda: _leer_json_limitado(stdin, exigir_objeto=False))
    if argv[:1] == ["conversaciones"]:
        from . import conversaciones_disco as _conversaciones
        return _conversaciones.despachar(argv[1:])
    if argv == ["espacio-retenido", "--json"]:
        from . import espacio_retenido as _retenido
        return _retenido.estado()

    # Alias agrupados que no capturan otras órdenes (cuentas, cuenta, recomendaciones…). Solo formas
    # exactas: el CLI traduce el verbo `sistema` antes de llamar a `despachar`.
    if argv[:1] == ["sistema"]:
        resto = argv[1:]
        if (
            len(resto) == 2
            and resto[1] == "--json"
            and resto[0] in ("motores", "harnesses", "actividad")
        ):
            return _despachar_sistema([*resto], stdin)
        if resto == ["cuentas"]:
            return _despachar_sistema(["cuentas"], stdin)
        if resto[:2] == ["cuenta", "vincular"]:
            return _despachar_sistema(["cuenta", "vincular", "--json-stdin"], stdin)
        if resto[:2] == ["cuenta", "desvincular"] and len(resto) == 4:
            return _despachar_sistema(
                ["cuenta", "desvincular", resto[2], "--json"], stdin
            )
    if argv[:1] == ["mantenimiento"]:
        return _despachar_mantenimiento(["trabajo", *argv[1:]], stdin)
    # Limpieza con huella de la selección exacta (papelera del volumen si la admite).
    if argv in (["limpieza", "preparar", "--json-stdin"], ["limpieza", "ejecutar", "--json-stdin"]):
        from . import limpieza as _limpieza

        datos = _leer_json_limitado(stdin)
        return (_limpieza.preparar if argv[1] == "preparar" else _limpieza.ejecutar)(datos)
    # Aplicar una actualización (prepara sin confirmación; con huella, ejecuta) y borrar la anterior con huella.
    if argv == ["actualizar-modelo", "--json-stdin"]:
        from . import actualizar_modelo as _actualizar

        datos = _leer_json_limitado(stdin)
        conf = datos.get("confirmacion") if isinstance(datos, dict) else None
        return (_actualizar.ejecutar(datos) if isinstance(conf, dict) and conf.get("confirmado") is True
                else _actualizar.preparar(datos))
    if argv == ["mejora-modelo", "--json-stdin"]:   # activar o quitar la visión o el borrador de un modelo
        from . import mejoras_modelo as _mejoras

        return _mejoras.ejecutar(_leer_json_limitado(stdin))
    if argv == ["actualizar-modelo", "borrar-anterior", "--json-stdin"]:
        from . import actualizar_modelo as _actualizar

        return _actualizar.borrar_anterior(_leer_json_limitado(stdin))
    # Revisión o versión nueva de lo instalado (sin descargar). `--refrescar` como mucho una vez por hora.
    if argv[:1] == ["actualizaciones"] and set(argv[1:]) <= {"--json", "--refrescar"} and "--json" in argv[1:]:
        from . import actualizaciones as _actualizaciones

        return _actualizaciones.actualizaciones(refrescar="--refrescar" in argv[1:])
    if argv[:1] == ["motores-integrados"]:
        from . import motores_integrados

        datos = _leer_json_limitado(stdin) if argv[-1] == "--json-stdin" else None
        return motores_integrados.despachar(argv[1:], datos)
    # Novedades (sin instalar nada). `--refrescar` como mucho una vez por hora.
    if argv[:1] in (["motores-descubrir"], ["novedades-x"]) and set(argv[1:]) <= {"--json", "--refrescar"} \
            and "--json" in argv[1:]:
        from . import novedades as _novedades

        funcion = _novedades.motores_descubrir if argv[0] == "motores-descubrir" else _novedades.novedades_x
        return funcion(refrescar="--refrescar" in argv[1:])
    # Lo guardado de X por la persona, lo que hay en X y las novedades de lo que le interesa.
    if argv[:1] == ["x-guardados"]:
        from . import guardados_x

        return guardados_x.despachar(argv[1:], _leer_json_limitado(stdin) if argv[-1] == "--json-stdin" else None)
    if argv[:1] == ["x-leer"]:
        from . import lectura_x

        return lectura_x.despachar(argv[1:], _leer_json_limitado(stdin) if argv[-1] == "--json-stdin" else None)
    if argv[:1] == ["x-descubrir"]:
        from . import descubrir_x

        return descubrir_x.despachar(argv[1:], _leer_json_limitado(stdin) if argv[-1] == "--json-stdin" else None)
    # Historial persistente de `benchmark-ejecutar` (filas «ejecucion» de medidas.jsonl), sin red ni
    # carga.
    if argv[:2] == ["benchmark-historial", "--json"]:
        from . import mantenimiento_app as _m

        resto, filtros = argv[2:], {}
        while resto:
            if len(resto) < 2 or resto[0] not in ("--modelo", "--motor", "--limite") or resto[0][2:] in filtros:
                raise ValueError("benchmark-historial --json [--modelo X] [--motor Y] [--limite N]")
            filtros[resto[0][2:]] = int(resto[1]) if resto[0] == "--limite" and resto[1].isdigit() else resto[1]
            resto = resto[2:]
        return _m.historial_benchmark(**filtros)
    # `benchmark-ejecutar --json-stdin` = trabajo de tipo «benchmark» (registro común, huella, cancelación).
    if argv == ["benchmark-ejecutar", "--json-stdin"]:
        from . import mantenimiento_app as _mantenimiento

        datos = _leer_json_limitado(stdin)
        return _mantenimiento.iniciar({**datos, "tipo": "benchmark"} if isinstance(datos, dict) else datos)

    # Ajustes existentes: solo preparación/ejecución explícita, jamás un plan local.
    if argv[:1] == ["ajuste"] and len(argv) >= 2:
        nombre = argv[1]
        claves = {
            "contexto": ("ident", "tokens"),
            "razonamiento": ("ident", "nivel"),
            "motor": ("ident", "motor"),
            "imponer": ("ident", "valor"),
            "activar": ("repo",),
            "flash": ("ident", "valor"),
            "capas": ("ident", "valor"),
            "puerto": ("ident", "puerto"),
            "rango-puertos": ("inicio", "fin"),
        }.get(nombre, ())
        parametros = {
            clave: argv[2 + i]
            for i, clave in enumerate(claves)
            if 2 + i < len(argv) and not argv[2 + i].startswith("--")
        }
        conf = None
        if "--json-stdin" in argv:
            datos = _leer_json_limitado(stdin, exigir_objeto=False)
            conf = datos.get("confirmacion") if isinstance(datos, dict) else None
        return _ejecutar.accion_ajuste(nombre, parametros, confirmacion=conf)
    return None


def _despachar_descargas_g4(argv: list[str], stdin=None) -> dict | None:
    """Pausa, reanudación y retirada de la lista, y ajustes de transferencia (espejo, proxy y caudal)."""
    if (argv[:1] == ["trabajo"] and len(argv) == 4 and argv[1] in ("pausar", "reanudar", "quitar")
            and argv[3] == "--json"):
        from . import descargas as _descargas, idioma as _idioma
        mensaje = getattr(_descargas, argv[1])(argv[2])
        if not mensaje:
            t = next((x for x in _descargas.cola() if x["id"] == argv[2]), None)
            motivo = (_descargas.motivo_no_pausable(t) if t and argv[1] == "pausar"
                      else _idioma.texto("accion_sin_estado"))
            return {"version_contrato": VERSION, "estado": "error",
                    "error": {"codigo": "estado", "mensaje": motivo}}
        return {"version_contrato": VERSION, "estado": "ok", "error": None,
                "id": argv[2], "mensaje": mensaje}
    if argv in (["descargas-ajustes", "--json"], ["descargas-ajustes", "--json-stdin"]):
        from . import hf as _hf
        from . import rutas as _rutas
        from . import credenciales as _credenciales
        from . import idioma as _idioma
        try:
            if argv[1] == "--json-stdin":
                datos = _leer_json_limitado(stdin)
                if not isinstance(datos, dict):
                    raise ValueError("la entrada debe ser un objeto")
                confirmado = bool(datos.pop("confirmar_espejo", False))
                for clave, valor in datos.items():
                    if clave == "espejo_confiable" and valor and not confirmado:
                        return {"version_contrato": VERSION, "estado": "error", "error": {
                            "codigo": "confirmacion",
                            "mensaje": _idioma.texto("ajuste_espejo_confirmar")}}
                    _rutas.guardar_ajuste(clave, valor)   # valida cada clave; sin secretos en el registro
            ajustes = {c: _hf.ocultar_credenciales(v) if isinstance(v, str) else v
                       for c, v in ((c, _rutas.ajuste(c)) for c in _rutas.AJUSTES_ESCRIBIBLES)}
            ajustes["proxy_http_credencial"] = _credenciales.hay_proxy("http")
            ajustes["proxy_https_credencial"] = _credenciales.hay_proxy("https")
            return {"version_contrato": VERSION, "estado": "ok", "error": None,
                    "ajustes": ajustes}
        except (ValueError, RuntimeError) as exc:
            return {"version_contrato": VERSION, "estado": "error",
                    "error": {"codigo": "ajuste", "mensaje": str(exc)}}
    return None
