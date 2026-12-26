"""Órdenes de servicios de la app: perfiles de rendimiento, registros, API local unificada, red y puertos,
documentos, traducción, listas de bloqueo, navegador de licencias, artefactos, grafo, actualizaciones por
elemento, autoaprovisionamiento, aceleración Apple Silicon y entrenamiento LoRA."""

from __future__ import annotations

from . import errores_internos
from . import estado as _estado
from .app_api_planificacion import (
    VERSION,
    MAX_ENTRADA_PERFILES,
    _leer_json_limitado,
    _leer_json_opcional_stdin,
)


ACCIONES_PERFIL = ("aplicar", "revertir", "deshacer", "excluir", "incluir")


def _despachar_perfil_rendimiento(argv: list[str], stdin=None) -> dict | None:
    """`perfil-rendimiento --json` (informe de los tres perfiles) y `--json-stdin`: aplicar o revertir un
    perfil, y deshacer, excluir o incluir un modelo en los ajustes automáticos."""
    if argv not in (["perfil-rendimiento", "--json"], ["perfil-rendimiento", "--json-stdin"]):
        return None
    from . import autoajuste, perfil_rendimiento as _rendimiento
    if argv[1] == "--json":   # fuera del `try`: aquí un ValueError no lo escribió Brida para la persona
        return {"version_contrato": VERSION, "estado": "ok", "error": None, **_rendimiento.informe()}
    try:
        datos = _leer_json_limitado(stdin)
        if not isinstance(datos, dict) or set(datos) - {"version_contrato", "accion", "perfil", "modelo"}:
            raise ValueError("entrada: objeto con version_contrato, accion y perfil o modelo")
        if datos.get("version_contrato") != VERSION:
            raise ValueError(f"version_contrato: se espera {VERSION}")
        accion = datos.get("accion")
        if accion not in ACCIONES_PERFIL:
            raise ValueError("accion: aplicar, revertir, deshacer, excluir o incluir")
        if accion == "aplicar":
            _rendimiento.aplicar(str(datos.get("perfil")))
        elif accion == "revertir":
            _rendimiento.revertir()
        elif accion == "deshacer":
            autoajuste.deshacer(str(datos.get("modelo")))
        else:
            autoajuste.excluir(str(datos.get("modelo")), accion == "excluir")
        return {"version_contrato": VERSION, "estado": "ok", "error": None, **_rendimiento.informe()}
    except (ValueError, OSError) as exc:
        return {"version_contrato": VERSION, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": str(exc)}}


def _despachar_logs(argv: list[str]) -> dict | None:
    """`logs <servidor> [--lineas N] --json`. Solo lectura, tope y rutas confinadas."""
    if argv[:1] != ["logs"]:
        return None
    from . import logs_servidor as _logs

    try:
        if len(argv) < 3 or argv[-1] != "--json":
            raise ValueError("logs necesita <servidor> [--lineas N] --json")
        servidor = argv[1]
        lineas = 80
        resto = argv[2:-1]
        if resto:
            if len(resto) != 2 or resto[0] != "--lineas" or not resto[1].isdigit():
                raise ValueError("logs solo admite --lineas con un número entero")
            lineas = int(resto[1])
            if not 1 <= lineas <= _logs.MAX_LINEAS:
                raise ValueError("fuera de rango")
        return _logs.leer(servidor, lineas)
    except ValueError as e:
        codigo = (
            "servidor" if "servidor" in str(e) or "registro" in str(e) else "entrada"
        )
        return {
            "version_contrato": VERSION,
            "estado": "error",
            "error": {
                "codigo": codigo,
                "mensaje": str(e)
                if codigo == "servidor"
                else "los argumentos de logs no son válidos",
            },
        }
    except Exception as ex:  # noqa: BLE001  (nunca filtrar rutas internas al cliente)
        errores_internos.anotar(argv[0], ex)
        return {
            "version_contrato": VERSION,
            "estado": "error",
            "error": {"codigo": "orden", "mensaje": "no se pudo leer el registro"},
        }


def _despachar_perfiles(argv: list[str], stdin=None) -> dict | None:
    """Contrato cerrado de perfiles; el módulo valida antes de escribir."""
    if argv[:1] != ["perfiles"]:
        return None
    from . import perfiles as _perfiles

    def envelope(**campos):
        return {"version_contrato": VERSION, "estado": "ok", "error": None, **campos}

    def error(codigo, mensaje, campo=None):
        datos = {"codigo": codigo, "mensaje": mensaje}
        if campo is not None:
            datos["campo"] = campo
        return {"version_contrato": VERSION, "estado": "error", "error": datos}

    def leer_entrada():
        return _leer_json_limitado(stdin, limite=MAX_ENTRADA_PERFILES)

    if argv == ["perfiles", "--json"]:
        ordenes = _perfiles.listado(_estado.catalogo())
        if ordenes["error"]:
            return error("lectura", ordenes["error"], "archivo")
        return envelope(
            perfiles=ordenes["perfiles"],
            presets=ordenes["presets"],
            limites=ordenes["limites"],
            descartados=ordenes.get("descartados", []),
            **{campo: ordenes[campo] for campo in ("sin_modelo", "aviso") if campo in ordenes},
        )
    if argv == ["perfiles", "parametros", "--json-stdin"]:
        datos = leer_entrada()
        ident = datos.get("id") if isinstance(datos, dict) else None
        spec = _estado.catalogo().get(ident) if isinstance(ident, str) else None
        if spec is None:
            return error("modelo", "Modelo desconocido.", "id")
        return envelope(parametros=_perfiles.parametros_para(ident, spec))
    if argv == ["perfiles", "guardar", "--json-stdin"]:
        datos = leer_entrada()
        if not isinstance(datos, dict):
            raise ValueError("perfiles guardar exige un objeto JSON")
        valido, fallo = _perfiles.guardar(datos.get("id"), datos.get("perfil"))
        return envelope(perfil=valido) if fallo is None else {**error(
            fallo["codigo"], fallo["mensaje"], fallo.get("campo")), "perfil": None}
    if argv == ["perfiles", "preset", "--json-stdin"]:
        datos = leer_entrada()
        if not isinstance(datos, dict):
            raise ValueError("perfiles preset exige un objeto JSON")
        ident = datos.get("id")
        actual = _perfiles.leer()["perfiles"].get(ident)
        if actual is None:
            spec = _estado.catalogo().get(ident) or {}
            actual = _perfiles.defectos(spec, spec.get("motor"))
        try:
            nuevo = _perfiles.aplicar_preset(actual, datos.get("preset"))
        except _perfiles.PresetDesconocido:
            return error("preset", "Ese preajuste no existe.", "preset")
        valido, fallo = _perfiles.guardar(ident, nuevo)
        return envelope(perfil=valido) if fallo is None else {**error(
            fallo["codigo"], fallo["mensaje"], fallo.get("campo")), "perfil": None}
    if argv == ["perfiles", "activar", "--json-stdin"]:
        datos = leer_entrada()
        ident = datos.get("id") if isinstance(datos, dict) else None
        ok, fallo = _perfiles.activar(ident)
        if fallo:
            return error(fallo["codigo"], fallo["mensaje"], fallo.get("campo"))
        return envelope(activo=ident)
    if argv == ["perfiles", "restablecer", "--json-stdin"]:
        datos = leer_entrada()
        ident = datos.get("id") if isinstance(datos, dict) else None
        spec = _estado.catalogo().get(ident)
        if spec is None:
            return error("modelo", "Modelo desconocido.", "id")
        fallo = _perfiles.restablecer(ident)
        if fallo:
            return error(fallo["codigo"], fallo["mensaje"], fallo.get("campo"))
        return envelope(perfil=_perfiles.defectos(spec, spec.get("motor")))
    raise ValueError("perfiles: forma no admitida")


def _despachar_unificada(argv: list[str], stdin=None) -> dict | None:
    """Interruptor «API local unificada». Solo `estado`, `iniciar`, `parar` y `arranque` (con huella)."""
    if argv[:1] != ["unificada"]:
        return None
    from . import unificada_control as _uc

    try:
        if argv[1:] in (["estado", "--json"], ["iniciar", "--json"], ["parar", "--json"]):
            return {"estado": _uc.estado, "iniciar": _uc.iniciar, "parar": _uc.parar}[argv[1]]()
        if len(argv) == 3 and argv[1:] == ["arranque", "--json-stdin"]:
            datos = _leer_json_limitado(stdin, limite=4 * 1024)
            accion = datos.get("accion")
            activar = datos.get("activar")
            if not isinstance(activar, bool) or accion not in _uc.ACCIONES_ARRANQUE:
                raise ValueError("arranque necesita accion (preparar|confirmar) y activar (bool)")
            if accion == "preparar":
                return _uc.arranque_preparar(activar)
            return _uc.arranque_confirmar(activar, datos.get("huella"))
        raise ValueError("unificada admite estado|iniciar|parar --json o arranque --json-stdin")
    except ValueError as e:
        return {
            "version_contrato": 1,
            "estado": "error",
            "error": {"codigo": "entrada", "mensaje": str(e)},
        }
    except Exception as ex:  # noqa: BLE001  (nunca filtrar rutas internas al cliente)
        errores_internos.anotar(argv[0], ex)
        return {
            "version_contrato": 1,
            "estado": "error",
            "error": {"codigo": "orden", "mensaje": "no se pudo completar la orden de la API local"},
        }


def _despachar_puertos_y_red(argv: list[str], stdin=None) -> dict | None:
    """Los puertos que usa Brida y la puerta a la red local."""
    if argv[:1] not in (["puertos"], ["red-local"]):
        return None
    from . import puertos_gestores, red_local
    try:
        if argv[0] == "puertos":
            return puertos_gestores.despachar(argv)
        return red_local.despachar(argv, lambda: _leer_json_limitado(stdin, limite=1024))
    except ValueError as e:
        return {"version_contrato": 1, "error": {"codigo": "entrada", "mensaje": str(e)}}


def _despachar_documentos(argv: list[str], stdin=None) -> dict | None:
    """Documentos: chat con documentos locales (crear, listar, estado, consultar, borrar).

    Se añade `vigilar <id> --json`: una pasada de la colección observada, con el mismo contrato
    `version_contrato: 1` y sin plazos propios (el vigilante la envuelve en `con_plazo`).
    """
    if argv[:1] != ["documentos"]:
        return None
    from . import documentos as _documentos

    try:
        resto = argv[1:]
        if len(resto) == 2 and resto == ["listar", "--json"]:
            return _documentos.listar()
        if len(resto) == 2 and resto == ["crear", "--json-stdin"]:
            return _documentos.crear(_leer_json_limitado(stdin, limite=_documentos.MAX_STDIN))
        if len(resto) == 3 and resto[0] == "estado" and resto[2] == "--json":
            return _documentos.estado(resto[1])
        if len(resto) == 3 and resto[0] == "vigilar" and resto[2] == "--json":
            return _documentos.pasada_vigilancia(resto[1])
        if len(resto) == 3 and resto[0] == "consultar" and resto[2] == "--json-stdin":
            datos = _leer_json_limitado(stdin, limite=_documentos.MAX_STDIN)
            return _documentos.consultar(
                resto[1],
                datos.get("consulta") if isinstance(datos, dict) else None,
                datos.get("k", 5) if isinstance(datos, dict) else 5)
        if len(resto) == 3 and resto[0] == "borrar" and resto[2] == "--json":
            return _documentos.borrar(resto[1])
        raise ValueError("documentos: forma no admitida")
    except ValueError as e:
        return {"version_contrato": 1, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": str(e)}}


def _despachar_traduccion(argv: list[str], stdin=None) -> dict | None:
    """Catálogo, gestor de paquetes Argos y traducción de texto sin red."""
    if argv[:1] != ["traduccion"]:
        return None
    from . import traduccion as _traduccion

    por_json = {"instalar": _traduccion.preparar, "cancelar": _traduccion.cancelar}
    por_stdin = {"instalar": _traduccion.instalar, "reparar": _traduccion.reparar}
    try:
        resto = argv[1:]
        if resto == ["listar", "--json"]:
            return _traduccion.listar()
        if len(resto) == 3 and resto[2] == "--json" and resto[0] in por_json:
            return por_json[resto[0]](resto[1])
        if len(resto) == 3 and resto[2] == "--json-stdin" and resto[0] in por_stdin:
            return por_stdin[resto[0]](resto[1], _leer_json_limitado(stdin))
        if resto == ["traducir", "--json-stdin"]:
            datos = _leer_json_limitado(stdin)
            return _traduccion.traducir(datos.get("texto"), datos.get("origen"), datos.get("destino"),
                                        acepto_pivote=datos.get("acepto_pivote") is True)
        raise ValueError("traduccion: forma no admitida")
    except ValueError as e:
        return {"version_contrato": 1, "estado": "error", "error": {"codigo": "entrada", "mensaje": str(e)}}
    except RuntimeError as e:
        # Nunca «error interno»: estas órdenes devuelven su causa aunque el fallo no esté tipado.
        return {"version_contrato": 1, "estado": "error", "error": {"codigo": "traduccion", "mensaje": str(e)}}


def _despachar_listas_bloqueo(argv: list[str], stdin=None) -> dict | None:
    """Estado y actualización verificada de las listas de bloqueo; activación de la candidata compilada."""
    if argv[:1] != ["listas-bloqueo"]:
        return None
    from . import listas_bloqueo as _listas

    try:
        resto = argv[1:]
        if resto == ["estado", "--json"]:
            return _listas.estado()
        if resto == ["actualizar", "--json"]:
            return _listas.actualizar()
        # La App activa la candidata solo después de compilarla con WebKit y pasa el identificador
        # de esa compilación. El backend no ve WebKit: acepta la orden solo si la candidata está
        # verificada y el identificador le corresponde (orden registrada en ORDENES_APP del contrato).
        # Sin identificador la orden se rechaza; ningún camino automático la emite hoy.
        if len(resto) == 4 and resto[0] == "activar" and resto[3] == "--json":
            return _listas.activar(lista=resto[1], version=resto[2])
        if len(resto) == 6 and resto[0] == "activar" and resto[3] == "--compilada" and resto[5] == "--json":
            return _listas.activar(lista=resto[1], version=resto[2], compilada=resto[4])
        raise ValueError("listas-bloqueo: forma no admitida")
    except ValueError as e:
        return {"version_contrato": 1, "estado": "error", "error": {"codigo": "entrada", "mensaje": str(e)}}
    except RuntimeError as e:
        # Nunca «error interno»: estas órdenes devuelven su causa aunque el fallo no esté tipado.
        return {"version_contrato": 1, "estado": "error", "error": {"codigo": "listas-bloqueo", "mensaje": str(e)}}


def _despachar_navegador_licencias(argv: list[str]) -> dict | None:
    """Resuelve páginas oficiales desde IDs; nunca recibe ni devuelve URLs aportadas por el usuario."""
    if argv[:1] != ["navegador-licencias"]:
        return None
    from . import navegador_licencias

    if len(argv) != 5 or argv[1] != "abrir" or argv[4] != "--json":
        return {"version_contrato": 1, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": "navegador-licencias: forma no admitida"}}
    return navegador_licencias.abrir(argv[2], argv[3])


# La forma canónica: el productor (app) emite «raices», sin tilde, y la tabla
# ORDENES_APP de modelos-control enumera esa forma. La variante histórica «raíces»
# deja de admitirse; las claves JSON de respuesta conservan su tilde.
_RAICES = ("raices",)


def _despachar_artefactos(argv: list[str], stdin=None) -> dict | None:
    """Búsqueda por significado de las salidas generadas."""
    if argv[:1] != ["artefactos"]:
        return None
    from . import artefactos_busqueda as _artefactos

    try:
        resto = argv[1:]
        if len(resto) == 2 and resto == ["indexar", "--json-stdin"]:
            return _artefactos.indexar(_leer_json_opcional_stdin(stdin, limite=_artefactos.MAX_STDIN))
        if len(resto) == 2 and resto == ["estado", "--json"]:
            return _artefactos.estado()
        if len(resto) == 2 and resto == ["consultar", "--json-stdin"]:
            return _artefactos.consultar(_leer_json_limitado(stdin, limite=_artefactos.MAX_STDIN))
        if len(resto) == 3 and resto[0] in _RAICES and resto[1] == "listar" and resto[2] == "--json":
            return _artefactos.raíces_listar()
        if len(resto) == 3 and resto[0] in _RAICES and resto[1] == "añadir" and resto[2] == "--json-stdin":
            return _artefactos.raíces_anadir(_leer_json_limitado(stdin, limite=_artefactos.MAX_STDIN))
        if len(resto) == 3 and resto[0] in _RAICES and resto[1] == "quitar" and resto[2] == "--json-stdin":
            return _artefactos.raíces_quitar(_leer_json_limitado(stdin, limite=_artefactos.MAX_STDIN))
        if len(resto) == 2 and resto == ["borrar", "--json"]:
            return _artefactos.borrar()
        raise ValueError("artefactos: forma no admitida")
    except ValueError as e:
        return {"version_contrato": 1, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": str(e)}}


def _despachar_grafo(argv: list[str], stdin=None) -> dict | None:
    """Consulta relaciones por ID estable, en ambos sentidos."""
    if argv[:1] != ["grafo"]:
        return None
    from . import grafo
    if argv[1:] != ["consultar", "--json-stdin"]:
        return {"version_contrato": 1, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": "grafo admite consultar --json-stdin"}}
    try:
        return grafo.consultar(_leer_json_limitado(stdin, limite=16 * 1024))
    except ValueError:
        return {"version_contrato": 1, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": "entrada JSON no válida o demasiado grande"}}


def _despachar_actualizaciones_elemento(argv: list[str], stdin=None) -> dict | None:
    """La orden de la app para actualizar y gestionar cada elemento desde su sección.

    Lecturas: `elementos --json`, `comprobar --json-stdin` y `politica --json`.
    El resto viaja por stdin (JSON acotado), igual que las demás mutaciones de la app."""
    if argv[:1] != ["actualizaciones-elemento"]:
        return None
    from . import actualizaciones_elemento as _ae

    # El cuerpo confirmado devuelve el plan preparado exacto: 64 KiB, el mismo
    # tope que la tabla de órdenes de la app para estas dos formas.
    limite = 64 * 1024
    try:
        resto = argv[1:]
        if not resto:
            raise ValueError("actualizaciones-elemento necesita un verbo")
        verbo, cola = resto[0], resto[1:]
        if cola == ["--json"] and verbo in ("elementos", "politica"):
            return _ae.elementos() if verbo == "elementos" else _ae.politica()
        if cola == ["--json-stdin"]:
            datos = _leer_json_opcional_stdin(stdin, limite=limite) or {}
            if verbo == "comprobar":
                return _ae.comprobar(datos)
            if verbo == "politica":
                return _ae.politica(datos)
            if verbo == "preparar":
                return _ae.preparar(datos)
            if verbo == "aplicar":
                return _ae.aplicar(datos)
            if verbo == "revertir":
                return _ae.revertir(datos)
            if verbo == "historial":
                return _ae.historial(datos)
            if verbo == "canal":
                return _ae.canal(datos)
            if verbo == "progreso":
                return _ae.progreso(datos)
            if verbo == "cancelar":
                return _ae.cancelar(datos)
            if verbo == "automatico":
                return _ae.automatico(ocioso=bool(datos.get("ocioso", True)),
                                      aplicar_cambios=bool(datos.get("aplicar", False)))
        raise ValueError(f"actualizaciones-elemento {verbo}: forma no admitida")
    except ValueError as e:
        return {"version_contrato": 1, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": str(e)}}


def _despachar_autoaprovision(argv: list[str], stdin=None) -> dict | None:
    """La puesta en marcha y la revisión automática por eventos de la app (`disparar` y `observar`)."""
    if argv[:1] != ["autoaprovision"]:
        return None
    from . import autoaprovision as _aap

    return _aap.despachar(argv[1:], stdin)


def _despachar_aceleracion_applesilicon(argv: list[str], stdin=None) -> dict | None:
    """Estado, preparación y aplicación del complemento Apple Silicon.

    `estado` solo lee. `preparar` describe la acción y devuelve la huella; `aplicar`
    exige esa huella y ejecuta la instalación o la retirada con respaldo.
    """
    if argv[:1] != ["aceleracion-applesilicon"]:
        return None
    from . import aceleracion_applesilicon as _aa

    return _aa.despachar(argv, stdin)


def _despachar_entrenamiento_lora(argv: list[str], stdin=None) -> dict | None:
    """Entrenamiento LoRA de difusión (mflux 0.24.0 + Krea 2 Raw).

    `estado` y `planificar` solo leen; `lanzar`, `pausar`, `reanudar` y `cancelar` gestionan el trabajo
    de entrenamiento. La publicación del adaptador es automática al completar.
    """
    if argv[:1] != ["entrenamiento-lora"]:
        return None
    from . import entrenamiento_lora as _el

    return _el.despachar(argv, stdin)
