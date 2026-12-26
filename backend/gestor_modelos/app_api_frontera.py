"""Frontera de despacho de la app: entrada por stdin, `despachar`, `operacion_id` y arranque del backend."""

from __future__ import annotations

import io
import json
import os
import sys

from . import errores_internos, rutas
from .app_api_planificacion import (
    VERSION,
    MAX_ENTRADA_B7,
    MAX_ENTRADA_ASISTIR,
    EntradaDemasiadoGrande,
    _datos_opcionales,
    _leer_json_limitado,
    _leer_entrada_mejora_prompt,
    planificar,
)
from .app_api_servicios_estado import (
    _despachar_asistente,
    _despachar_primera_ejecucion,
    _despachar_salud,
    _despachar_sistema,
    estado_app,
    explorar,
)
from .app_api_asistente import asistir
from .app_api_operaciones import (
    _despachar_b8,
    _despachar_descargas_g4,
    _despachar_generar,
    _despachar_instalar,
    _despachar_mantenimiento,
)
from .app_api_ordenes_servicios import (
    _despachar_aceleracion_applesilicon,
    _despachar_actualizaciones_elemento,
    _despachar_artefactos,
    _despachar_autoaprovision,
    _despachar_documentos,
    _despachar_entrenamiento_lora,
    _despachar_grafo,
    _despachar_listas_bloqueo,
    _despachar_logs,
    _despachar_navegador_licencias,
    _despachar_perfil_rendimiento,
    _despachar_perfiles,
    _despachar_puertos_y_red,
    _despachar_traduccion,
    _despachar_unificada,
)


PREFIJO_PROGRESO_PROMPT = "BRIDA_PROGRESS:"


def _progreso_prompt(fase: str, *, bytes: int | None = None, total: int | None = None) -> None:
    """Emite hitos acotados por stderr; nunca incluye el prompt ni texto del motor."""
    if fase not in {"preparando", "descargando", "configurando", "generando", "traduciendo", "completado"}:
        return
    evento = {"fase": fase}
    if isinstance(bytes, int) and not isinstance(bytes, bool) and bytes >= 0:
        evento["bytes"] = bytes
    if isinstance(total, int) and not isinstance(total, bool) and total > 0:
        evento["total"] = total
    sys.stderr.write(PREFIJO_PROGRESO_PROMPT + json.dumps(evento, separators=(",", ":")) + "\n")
    sys.stderr.flush()


def despachar(argv: list[str], stdin=None) -> dict | str:
    """Despacha las órdenes nuevas de la app; el resto no existe aquí."""
    try:
        grafo = _despachar_grafo(argv, stdin)
        if grafo is not None:
            return grafo
        # Diagnóstico y reparación reversible del Asistente.
        asistente = _despachar_asistente(argv, stdin)
        if asistente is not None:
            return asistente
        # Actualizaciones por elemento (motores, runtimes, nodos y modelos).
        actualizaciones_elemento = _despachar_actualizaciones_elemento(argv, stdin)
        if actualizaciones_elemento is not None:
            return actualizaciones_elemento
        autoaprovision = _despachar_autoaprovision(argv, stdin)
        if autoaprovision is not None:
            return autoaprovision
        # Aceleración Apple Silicon del motor ComfyUI.
        aceleracion = _despachar_aceleracion_applesilicon(argv, stdin)
        if aceleracion is not None:
            return aceleracion
        # Entrenamiento LoRA de difusión y ciclo entrenar→usar.
        entrenamiento = _despachar_entrenamiento_lora(argv, stdin)
        if entrenamiento is not None:
            return entrenamiento
        if argv[:1] == ["modelo-ejecucion"]:
            from . import ejecutar_modelo
            return ejecutar_modelo.despachar(argv, lambda: _leer_json_limitado(stdin, limite=ejecutar_modelo.MAX_PETICION))
        if argv[:1] == ["mac-control"]:
            from . import mac_control
            return mac_control.despachar(argv, lambda: _leer_json_limitado(stdin, limite=mac_control.MAX_PETICION))
        # Asistente de primera ejecución (detección de Mac, raíces y motores; guardar con confirmación).
        primera_ejecucion = _despachar_primera_ejecucion(argv, stdin)
        if primera_ejecucion is not None:
            return primera_ejecucion
        # El contrato del Centro de salud (estado, comprobar y exportar por stdin versionado).
        salud = _despachar_salud(argv, stdin)
        if salud is not None:
            return salud
        # La cola de registros es de solo lectura y no depende del catálogo.
        logs = _despachar_logs(argv)
        if logs is not None:
            return logs
        # El interruptor de la API local unificada (lectura, arranque y arranque al iniciar sesión).
        unificada = _despachar_unificada(argv, stdin)
        if unificada is not None:
            return unificada
        # Chat con documentos locales.
        puertos = _despachar_puertos_y_red(argv, stdin)
        if puertos is not None:
            return puertos
        documentos = _despachar_documentos(argv, stdin)
        if documentos is not None:
            return documentos
        # Catálogo y gestor de traducción offline.
        traduccion = _despachar_traduccion(argv, stdin)
        if traduccion is not None:
            return traduccion
        # Listas de bloqueo del navegador (manifiesto fijado, descarga verificada y conversión).
        listas = _despachar_listas_bloqueo(argv, stdin)
        if listas is not None:
            return listas
        navegador = _despachar_navegador_licencias(argv)
        if navegador is not None:
            return navegador
        # Búsqueda por significado de las salidas generadas.
        artefactos = _despachar_artefactos(argv, stdin)
        if artefactos is not None:
            return artefactos
        # Los perfiles van antes de importar otros módulos; nunca tocan prompts ni rutas.
        perfil = _despachar_perfiles(argv, stdin)
        if perfil is not None:
            return perfil
        # `estado-app` y `explorar` se atienden antes de importar estado_sistema o
        # motores.
        if argv[:1] == ["estado-app"]:
            if argv[1:] != ["--json"]:
                raise ValueError("estado-app solo admite --json")
            return estado_app()
        if argv[:1] == ["agentes"]:
            from . import agentes_brida
            return agentes_brida.despachar(argv)
        if argv[:2] == ["base", "estado"]:
            if argv[2:] != ["--json"]:
                raise ValueError("base estado solo admite --json")
            from . import base
            return base.estado()
        if argv[:2] == ["base", "estado-version"]:
            if len(argv) != 5 or argv[4] != "--json":
                raise ValueError("base estado-version solo admite --json")
            from . import base
            return base.estado_version(argv[2], argv[3])
        if argv[:2] in (["base", "piezas"], ["base", "instalar"], ["base", "preparar"]):
            from . import base_instalacion
            return base_instalacion.despachar(argv)
        if argv[:1] == ["explorar"]:
            if argv[1:] != ["--json-stdin"]:
                raise ValueError("explorar solo admite --json-stdin")
            return explorar(_leer_json_limitado(stdin))
        if argv[:1] == ["gestion"]:  # Gestión del modelo en disco.
            from . import gestion as _gestion
            return _gestion.despachar(argv, stdin or sys.stdin)
        if (argv[:1] == ["trabajo"] and len(argv) == 4
                and argv[1] in ("estado", "cancelar") and argv[3] == "--json"):
            from . import gestion as _gestion  # None si el trabajo no es de gestión.
            responder = _gestion.estado_trabajo if argv[1] == "estado" else _gestion.cancelar_trabajo
            salida = responder(argv[2])
            if salida is not None:
                return salida
        # Perfiles de rendimiento (Económico, Equilibrado, Máximo).
        rendimiento = _despachar_perfil_rendimiento(argv, stdin)
        if rendimiento is not None:
            return rendimiento
        g4 = _despachar_descargas_g4(argv, stdin)
        if g4 is not None:
            return g4
        sistema = _despachar_sistema(argv, stdin)
        if sistema is not None:
            return sistema
        instalacion = _despachar_instalar(argv, stdin)
        if instalacion is not None:
            return instalacion
        trabajo = _despachar_mantenimiento(argv, stdin)
        if trabajo is not None:
            return trabajo
        generacion = _despachar_generar(argv, stdin)
        if generacion is not None:
            return generacion
        b8 = _despachar_b8(argv, stdin)
        if b8 is not None:
            return b8
        if argv[:1] == ["planificar"]:
            if len(argv) != 3 or argv[2] != "--json":
                raise ValueError("planificar admite <entrada-json> --json")
            return planificar(json.loads(argv[1]))
        if argv[:1] == ["asistir"]:
            if argv[1:] != ["--json-stdin"]:
                raise ValueError("asistir solo admite --json-stdin")
            return asistir(_leer_json_limitado(stdin, exigir_objeto=False, limite=MAX_ENTRADA_ASISTIR))
        if argv[:1] == ["almacenamiento"]:
            # Pantalla Almacenamiento: solo lectura; la propuesta de limpieza es informativa.
            if argv[1:] != ["--json"]:
                raise ValueError("almacenamiento solo admite --json")
            from . import almacenamiento as _alm

            return _alm.almacenamiento()
        if argv[:1] == ["catalogo-recomendados"]:
            if argv[1:] != ["--json"]:
                raise ValueError("catalogo-recomendados solo admite --json")
            from . import catalogo_magnitude
            return {"version_contrato": 1, "estado": "ok", "modelos": catalogo_magnitude.listar()}
        if argv[:1] == ["magnitude-preflight"]:
            if len(argv) != 3 or argv[2] != "--json":
                raise ValueError("magnitude-preflight <id-catalogo> --json")
            from . import catalogo_magnitude
            return catalogo_magnitude.preflight(argv[1])
        if argv[:1] == ["gguf-locales"]:
            if argv[1:] != ["--json"]:
                raise ValueError("gguf-locales solo admite --json")
            from . import gguf_locales
            return gguf_locales.explorar()
        if argv[:1] in (["prever-memoria"], ["sondear"], ["playground"]):
            # Contratos en gestor_modelos/sondas.py.
            if argv[1:] != ["--json-stdin"]:
                raise ValueError(f"{argv[0]} solo admite --json-stdin")
            from . import sondas as _sondas

            try:
                entrada = _sondas.leer_entrada(stdin)
                funcion = {"prever-memoria": _sondas.prever_memoria, "sondear": _sondas.sondear,
                           "playground": _sondas.playground}[argv[0]]
                return funcion(entrada)
            except ValueError as e:   # entrada no válida: el motivo es nuestro, nunca el texto recibido
                return _sondas._error("entrada", str(e) if "«" in str(e) or "entrada" in str(e) else
                                      "la entrada no es un JSON válido")
        if argv[:1] == ["buscar-semantico"]:
            if argv[1:] != ["--json-stdin"]:
                raise ValueError("buscar-semantico solo admite --json-stdin")
            from . import busqueda_semantica as _busq

            return _busq.buscar_desde_stdin(stdin)
        if argv[:1] == ["busqueda-web"]:
            from . import busqueda_web as _web

            if argv[1:] != ["--json-stdin"]:
                raise ValueError("busqueda-web solo admite --json-stdin")
            try:
                return _web.operar(_leer_json_limitado(stdin, limite=_web.MAX_ENTRADA))
            except (EntradaDemasiadoGrande, ValueError):
                return _web.operar(None)
        if argv[:1] == ["texto-estudio"]:
            if argv[1:] != ["--json-stdin"]:
                raise ValueError("texto-estudio solo admite --json-stdin")
            from . import texto_estudio as _texto
            try:
                entrada_texto = _leer_json_limitado(stdin, limite=_texto.MAX_ENTRADA)
            except EntradaDemasiadoGrande:
                return {"version_contrato": VERSION, "estado": "error",
                        "error": {"codigo": "entrada",
                                  "mensaje": f"entrada demasiado grande (máximo {_texto.MAX_ENTRADA} bytes)"}}
            except (ValueError, json.JSONDecodeError):
                return {"version_contrato": VERSION, "estado": "error",
                        "error": {"codigo": "entrada", "mensaje": "la entrada no es un JSON válido"}}
            return _texto.operar(entrada_texto)
        if argv[:1] == ["mejora-prompt"]:
            if argv[1:] != ["--json-stdin"]:
                raise ValueError("mejora-prompt solo admite --json-stdin")
            from . import mejora_prompt as _mejora
            try:
                entrada_prompt = _leer_entrada_mejora_prompt(stdin, _mejora)
            except EntradaDemasiadoGrande as ex:
                return {"version_contrato": VERSION, "estado": "error",
                        "error": {"codigo": "entrada", "mensaje":
                                  f"entrada demasiado grande (máximo {ex.args[1] if len(ex.args) > 1 else _mejora.MAX_ENTRADA} bytes)"}}
            except (ValueError, json.JSONDecodeError):
                return {"version_contrato": VERSION, "estado": "error",
                        "error": {"codigo": "entrada", "mensaje": "la entrada no es un JSON válido"}}
            return _mejora.operar(entrada_prompt, al_progreso=_progreso_prompt)
        if len(argv) == 4 and argv[0] == "trabajo" and argv[1] in ("estado", "cancelar") and argv[3] == "--json":
            return {"version_contrato": VERSION, "estado": "error",
                    "error": {"codigo": "no_encontrado", "mensaje": "trabajo no encontrado"}}
        raise ValueError("orden no permitida en app_api")
    except EntradaDemasiadoGrande as ex:
        limite = ex.args[1] if len(ex.args) > 1 else MAX_ENTRADA_B7
        return {"version_contrato": VERSION, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": f"entrada demasiado grande (máximo {limite} bytes)"}}
    except rutas.VolumenCaido as ex:   # el texto es nuestro: dice qué disco falta
        return {"version_contrato": VERSION, "estado": "error", "error": {"codigo": "volumen", "mensaje": str(ex)}}
    except Exception as ex:
        # El mensaje fijo evita filtrar rutas internas, módulos o el texto sin parsear de la entrada.
        return errores_internos.respuesta(argv, ex, VERSION)

# La identidad de la operación vive en el contexto de la orden actual, no en un
# almacén adicional. El primer comando la crea; los siguientes la envían.
_despachar_sin_operacion = despachar


def _requiere_operacion_id(argv: list[str]) -> bool:
    a = tuple(argv)
    return (
        (len(a) >= 3 and a[:2] == ("plan", "ejecutar") and a[-1] == "--json")
        or (len(a) == 3 and a[0] == "planificar" and a[2] == "--json")
        or (len(a) >= 2 and a[0] == "ejecutar-plan" and a[-1] == "--json")
        or (len(a) >= 4 and a[:2] == ("modelo", "cargar") and a[-1] in ("--json", "--json-stdin"))
        or a == ("motor-instalar", "confirmar", "--json-stdin")
        or a == ("generar", "--json-stdin")
        or (len(a) == 3 and a[0] == "autopiloto" and a[1] in ("diagnosticar", "plan", "reparar", "ejecutar", "ensayar") and a[2] == "--json-stdin")
        or a == ("trabajo", "iniciar", "--json-stdin")
    )


def _arrancar_backend() -> None:
    """Punto de entrada común: cierra lo que una ejecución anterior dejó a medias antes de despachar nada.

    Hoy, una transacción de firmas publicada y no asentada (alta o revocación): sin esto, el registro cambiado
    carecería de asiento hasta la siguiente alta o revocación. Barato sin marca; con marca, la reconciliación toma
    el bloqueo del registro con un plazo corto (`firmas_almacen.PLAZO_ARRANQUE_S`): si otro proceso lo retiene, sigue
    sin reconciliar y lo deja para la siguiente orden. Nunca lanza ni bloquea una orden. La única diferencia visible es
    que `firma estado` informa `transaccion_pendiente: false` cuando ya reconcilió y `true` cuando no pudo (volumen
    sin montar o registro ocupado); el resto de la respuesta no cambia.
    """
    try:
        from . import rutas as _rutas
        if os.path.lexists(_rutas.estado_firmas(_rutas.TRANSACCION_FIRMAS_PENDIENTE)):
            from . import firmas as _firmas
            _firmas.reconciliar_al_arrancar()
    except Exception:   # noqa: BLE001 — el arranque no puede romper una orden
        pass


def despachar(argv: list[str], stdin=None) -> dict | str:
    """Abre o continúa una operación y propaga su id a los trabajos creados."""
    if argv[:1] == ["describir-imagen"]:
        from . import descripcion_imagen
        return descripcion_imagen.despachar(argv)
    if argv == ["base", "estado", "--json"]:
        return _despachar_sin_operacion(argv, stdin)
    if argv[:2] == ["base", "estado-version"] and len(argv) == 5 and argv[4] == "--json":
        return _despachar_sin_operacion(argv, stdin)
    _arrancar_backend()
    if not _requiere_operacion_id(argv):
        return _despachar_sin_operacion(argv, stdin)
    try:
        args = list(argv)
        # `planificar` recibe su objeto como argumento posicional; el resto de
        # esta frontera recibe JSON por stdin. En ambos casos se retira solo el
        # id de transporte antes de llamar al despachador original.
        if args and args[0] == "planificar":
            # Un JSON roto lo responde el despachador original, con su mensaje de siempre.
            try:
                datos = json.loads(args[1]) if len(args) == 3 else {}
            except json.JSONDecodeError:
                return _despachar_sin_operacion(argv, stdin)
        else:
            datos = _datos_opcionales(stdin) or {}
        datos = datos if isinstance(datos, dict) else {}
        from . import trabajos
        operacion_id = trabajos.validar_operacion_id(datos.pop("operacion_id", None))
        operacion_id = operacion_id or __import__("uuid").uuid4().hex[:16]
    except (ValueError, json.JSONDecodeError):
        return {"version_contrato": VERSION, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": "operacion_id o JSON no válido"}}
    token = trabajos.establecer_operacion_id(operacion_id)
    try:
        # La correlación viaja en el contexto de la orden; si no queda carga útil,
        # se conserva el contrato anterior de stdin ausente para el despachador.
        if args and args[0] == "planificar":
            args[1] = json.dumps(datos, ensure_ascii=False, separators=(",", ":"))
            entrada = None
        else:
            entrada = io.StringIO(json.dumps(datos, ensure_ascii=False)) if datos else None
        salida = _despachar_sin_operacion(args, entrada)
    finally:
        trabajos.restaurar_operacion_id(token)
    if isinstance(salida, dict):
        salida.setdefault("version_contrato", VERSION)
        salida.setdefault("error", None)
        salida.setdefault("operacion_id", operacion_id)
    return salida
