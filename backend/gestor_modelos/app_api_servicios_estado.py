"""Servicios de estado de la app: snapshot y catálogo, sistema y cuentas, salud, primera ejecución y
reparaciones del asistente.
"""

from __future__ import annotations

import datetime as _dt
import json
import os
import subprocess
import sys
import time

from . import errores_internos
from . import estado as _estado
from .app_api_planificacion import (
    VERSION,
    MAX_ENTRADA_B7,
    EntradaDemasiadoGrande,
    _leer_json_limitado,
)


CAMPOS_SNAPSHOT = ("wired_gib", "memoria_usada_gib", "ram_total_gib", "presion", "modelos", "sueltos", "otros_programas")


def _iso() -> str:
    return _dt.datetime.now(_dt.timezone.utc).isoformat(timespec="seconds")


def _mtime_vigilante() -> float | None:
    try:
        return os.path.getmtime(_estado.VIGILANTE_JSON)
    except OSError:
        return None


def estado_app(*, snapshot=None, ahora=None, vigilante_mtime=None) -> dict:
    """Snapshot del estado. `fuente` nombra al productor real; las marcas no se infieren en la app."""
    leer_marca = vigilante_mtime or _mtime_vigilante
    antes = (
        leer_marca()
    )  # La marca y los sueltos deben venir de la misma versión del fichero
    datos = (snapshot or _estado.estado_menu)()
    despues = leer_marca()
    capturado = (ahora or _iso)()
    marca = antes if antes == despues else None
    sueltos = (
        _dt.datetime.fromtimestamp(marca, _dt.timezone.utc).isoformat(
            timespec="seconds"
        )
        if isinstance(marca, (int, float))
        else marca
    )
    return {
        "version_contrato": VERSION,
        "capturado": capturado,
        "sueltos_capturado": sueltos,
        "fuente": "estado_menu",
        **{k: datos.get(k) for k in CAMPOS_SNAPSHOT},
        "modelos": _con_repositorio(datos.get("modelos")),
        # Aditivo: embeddings y decisión que sirven servicios locales ya instalados (inventario).
        "modelos_servicio": _modelos_servicio(),
        # Aditivo: endpoints compatibles con OpenAI de los servidores vivos.
        "endpoints": _endpoints(datos),
        "error": None,
    }


def _con_repositorio(modelos):
    """De dónde salió cada modelo: con él, el Asistente entiende «Qwen4» donde hace falta «autor/modelo». Va aquí y no en
    `estado_menu`, que lee la barra cada pocos segundos."""
    if not isinstance(modelos, list):
        return modelos
    from . import recomendaciones

    catalogo = _estado.catalogo()
    return [{**modelo, "repo": recomendaciones.repo_de(catalogo.get(modelo.get("id")) or {})} for modelo in modelos]


def _modelos_servicio() -> list:
    try:
        from . import estado_sistema
        return estado_sistema.modelos_servicio()
    except Exception:   # noqa: BLE001  (el snapshot barato nunca falla por esto)
        return []


def _endpoints(datos: dict) -> list:
    """Los endpoints salen del snapshot; los sondeos van en paralelo y nunca rompen
    `estado-app`. Un fallo aislado deja la lista vacía, no el sobre entero."""
    try:
        from . import endpoints as _modulo

        return _modulo.descubrir(datos)
    except Exception:  # noqa: BLE001  (B1 no depende del descubrimiento de G5)
        return []



def explorar(datos: dict, *, api: dict | None = None):
    """Catálogo de proveedores, sin red directa desde la app."""
    from . import explorar as _explorar

    return _explorar.explorar(datos, api=api)


def _despachar_sistema(argv: list[str], stdin=None) -> dict | None:
    """Despacho aditivo; las formas con diálogo de cuenta quedan fuera."""
    from . import estado_sistema as _sistema

    if argv == ["cuentas"]:
        return _sistema.cuentas()
    if argv == ["motores", "--json"]:
        return _sistema.motores()
    if argv == ["harnesses", "--json"]:
        return _sistema.harnesses()
    if argv == ["actividad", "--json"]:
        return _sistema.actividad()
    if argv == ["cuenta", "vincular", "--json-stdin"]:
        texto = (stdin or sys.stdin).read(MAX_STDIN_CUENTA + 1)
        if len(texto) > MAX_STDIN_CUENTA:
            return _sistema.cuenta_vincular(None)
        try:
            datos = json.loads(texto)
        except (ValueError, TypeError):
            datos = None
        return _sistema.cuenta_vincular(datos)
    if (
        len(argv) == 4
        and argv[:2] == ["cuenta", "desvincular"]
        and argv[2] in ("hf", "civitai")
        and argv[3] == "--json"
    ):
        return _sistema.cuenta_desvincular(argv[2])
    return None


MAX_STDIN_CUENTA = 4096
_MENSAJES_CUENTA = {
    "formato": "entrada no válida; use JSON con proveedor y token",
    "rechazada": "el proveedor no aceptó la solicitud",
    "red": "no se pudo contactar con el proveedor; inténtalo de nuevo",
}


# «Comprobar» valida la clave guardada con una petición de identidad. No escribe nada (ni la
# clave ni el estado de la cuenta), no devuelve su valor y no reenvía el texto de error del
# proveedor: solo informa uno de estos estados.
ESTADOS_COMPROBACION = ("valida", "caducada_o_invalida", "sin_red", "sin_clave", "error_servicio")


# Plazo de «Comprobar»: un único intento al proveedor, con este tope por operación de socket y sin
# reintentos ni esperas por 429. El backend corta antes que la app: `cuenta comprobar` declara un
# plazo de 20 s en `OrdenBackend.tiempoMaximo` (la app espera lo que dura el backend más margen).
# Un intento de 8 s + Llavero (timeout 3 s) + arranque de Python cabe en ese margen. El DNS no lo
# acota `timeout`: va dentro del mismo plazo de la app.
PLAZO_COMPROBAR_CUENTA = 8.0


def _consultar_identidad(proveedor, valor, hf_mod, civitai_mod):
    """Devuelve (usuario, alcance) de la clave guardada; un único intento acotado."""
    if proveedor == "hf":
        datos = hf_mod.whoami(valor, timeout=PLAZO_COMPROBAR_CUENTA, max_reintentos=0)
        return datos.get("usuario"), datos.get("alcance")
    datos = civitai_mod.me(valor, timeout=PLAZO_COMPROBAR_CUENTA, max_reintentos=0)
    return datos.get("usuario"), datos.get("nivel")


def _comprobar_cuenta(argv, cred, hf_mod, civitai_mod) -> dict:
    """Forma `cuenta comprobar <proveedor> --json`: una petición mínima de identidad con la clave guardada."""
    from . import hf as _hf_red

    sal = {
        "version_contrato": VERSION,
        "proveedor": None,
        "vinculada": False,
        "usuario": None,
        "fecha": None,
        "red": {"usa": False, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": None},
        "comprobacion": None,
        "error": None,
    }
    if len(argv) != 4 or argv[2] not in ("hf", "civitai") or argv[3] != "--json":
        sal["error"] = {"codigo": "formato", "mensaje": _MENSAJES_CUENTA["formato"]}
        return sal
    proveedor = argv[2]
    sal["proveedor"] = proveedor
    comprobacion = {"estado": "sin_clave", "usuario": None, "alcance": None,
                    "comprobado": time.strftime("%F %T")}
    # Llavero y metadatos: su fallo es un estado fijo (sin texto crudo ni clave), no el sobre genérico
    # del CLI, y no llega a la red. Va en su propio try: `leer` puede lanzar ValueError, que en la
    # rama de red significaría «caducada».
    try:
        guardada = (cred.estado() or {}).get(proveedor) or {}
        valor = cred.leer(proveedor)
    except Exception:
        comprobacion["estado"] = "error_servicio"
        sal["comprobacion"] = comprobacion
        return sal
    sal["vinculada"] = bool(guardada.get("vinculada"))
    sal["usuario"] = guardada.get("usuario")
    sal["fecha"] = guardada.get("fecha")
    if valor:
        sal["red"] = {"usa": True, "proveedores": [proveedor], "peticiones_estimadas": 1, "coste_conocido": None}
        try:
            usuario, alcance = _consultar_identidad(proveedor, valor, hf_mod, civitai_mod)
            comprobacion.update(estado="valida", usuario=usuario, alcance=alcance)
        except ValueError:
            comprobacion["estado"] = "caducada_o_invalida"
        except _hf_red.ErrorRed:
            comprobacion["estado"] = "sin_red"
        except Exception:
            comprobacion["estado"] = "error_servicio"
    sal["comprobacion"] = comprobacion
    return sal


def cuenta_json(argv, stdin=None, *, credenciales=None, hf=None, civitai=None) -> dict:
    """Formas JSON exactas, sin diálogo y sin secretos en la salida."""
    from . import credenciales as _cred
    from . import civitai as _civitai
    from . import hf as _hf

    cred = credenciales or _cred
    if list(argv[:2]) == ["cuenta", "comprobar"]:
        return _comprobar_cuenta(argv, cred, hf or _hf, civitai or _civitai)
    vincular = list(argv[:2]) == ["cuenta", "vincular"]
    sal = {
        "version_contrato": VERSION,
        "proveedor": None,
        "vinculada": False,
        "usuario": None,
        "fecha": None,
        "red": {
            "usa": vincular,
            "proveedores": [],
            "peticiones_estimadas": 1 if vincular else 0,
            "coste_conocido": None,
        },
        "error": None,
    }

    def fallo(codigo):
        sal["error"] = {"codigo": codigo, "mensaje": _MENSAJES_CUENTA[codigo]}
        return sal

    if vincular:
        try:
            texto = (stdin or sys.stdin).read(MAX_STDIN_CUENTA + 1)
        except Exception:
            return fallo("formato")
        if len(texto) > MAX_STDIN_CUENTA:
            return fallo("formato")
        try:
            datos = json.loads(texto)
        except Exception:
            return fallo("formato")
        if (
            not isinstance(datos, dict)
            or datos.get("version_contrato") != VERSION
            or datos.get("proveedor") not in ("hf", "civitai")
            or not isinstance(datos.get("token"), str)
            or not datos["token"].strip()
        ):
            return fallo("formato")
        proveedor, token = datos["proveedor"], datos["token"]
        sal["proveedor"] = proveedor
        sal["red"]["proveedores"] = [proveedor]
        try:
            token = cred.validar_formato(proveedor, token)
        except Exception:
            return fallo("formato")

        def comprobar(valor):
            try:
                if proveedor == "hf":
                    return (hf or _hf).whoami(valor).get("usuario")
                return (civitai or _civitai).me(valor).get("usuario")
            except ValueError:
                raise
            except Exception:
                raise RuntimeError("red") from None

        try:
            cred.vincular(proveedor, comprobar, valor=token)
        except ValueError:
            return fallo("rechazada")
        except RuntimeError:
            return fallo("red")
        except Exception:
            return fallo("rechazada")
        actual = (cred.estado() or {}).get(proveedor) or {}
        sal["vinculada"] = bool(actual.get("vinculada"))
        sal["usuario"] = actual.get("usuario")
        sal["fecha"] = actual.get("fecha")
        return sal
    if len(argv) != 4 or argv[2] not in ("hf", "civitai") or argv[3] != "--json":
        return fallo("formato")
    sal["proveedor"] = argv[2]
    try:
        cred.desvincular(argv[2], preguntar=False)
    except Exception:
        return fallo("rechazada")
    # CRED-AVISO: si el archivo de secretos sigue dando una clave, declararlo en la respuesta.
    from . import estado_sistema as _sistema
    sal.update(_sistema.aviso_respaldo(argv[2]))
    return sal


# --- Centro de salud: contrato del CLI --- Las tres formas entran por stdin con un sobre versionado y estricto:
# `{"version_contrato": 1}` y nada más, salvo `forzar: true` en `comprobar`. Un campo desconocido se rechaza en vez de
# ignorarse: un cliente que se equivoque de nombre (p. ej. `force`) debe enterarse, no creerse forzado. `estado` y
# `comprobar` responden siempre el mismo objeto versionado, también con error; `exportar` responde el documento de
# `diagnostico_exportable` ya serializado (texto), o el mismo sobre de error.
SALUD_FORMA_ESTADO = ["salud", "estado", "--json-stdin"]
SALUD_FORMA_COMPROBAR = ["salud", "comprobar", "--json-stdin"]
SALUD_FORMA_EXPORTAR = ["salud", "exportar", "--json-stdin"]
SALUD_FORMAS = (SALUD_FORMA_ESTADO, SALUD_FORMA_COMPROBAR, SALUD_FORMA_EXPORTAR)
SALUD_MAX_STDIN = 1024
SALUD_CAMPOS = frozenset({"version_contrato", "forzar"})
SALUD_PLAZO_S = 110   # por debajo de los 120 s que la app da a la orden
SALUD_APLAZADA = frozenset({"sin_estado", "modelo_trabajando", "proceso_suelto", "trabajo_en_curso", "plazo",
                            "sin_resultado", "sin_guardar", "pasada_en_curso", "volumen"})


class ErrorSalud(ValueError):
    """Entrada de salud no válida; lleva el código tipado que viaja al contrato."""

    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo, self.mensaje = codigo, mensaje


def _salud_error(codigo: str, mensaje: str) -> dict:
    """Respuesta de error con la misma forma que el éxito: la app no tiene que adivinar el tipo de documento."""
    return {"version_contrato": 1, "estado": "error", "error": {"codigo": codigo, "mensaje": mensaje}}


def _salud_sobre(datos, *, permite_forzar: bool) -> dict:
    """Valida el sobre de entrada de las tres formas. Falla cerrado ante versión futura o campo extra.

    Las tres aceptan `{"version_contrato": 1}` y nada más; solo `comprobar` admite además `forzar` booleano. El
    contrato prohíbe cualquier otra propiedad: una clave desconocida puede ser un error de escritura del cliente o
    un intento de colar un parámetro que la orden no tiene, y en los dos casos lo correcto es rechazarla.
    """
    if not isinstance(datos, dict):
        raise ErrorSalud("entrada", "la entrada debe ser un objeto JSON con version_contrato")
    permitidos = SALUD_CAMPOS if permite_forzar else frozenset({"version_contrato"})
    extra = sorted(set(datos) - permitidos)
    if extra:
        raise ErrorSalud("entrada", f"propiedades no admitidas: {', '.join(extra)}")
    version = datos.get("version_contrato")
    if isinstance(version, bool) or not isinstance(version, int) or version != 1:
        raise ErrorSalud("version", "la app y el servicio local son de versiones distintas: actualiza Brida")
    if not permite_forzar:
        return {"forzar": False}
    forzar = datos.get("forzar", False)
    if not isinstance(forzar, bool):
        raise ErrorSalud("entrada", "forzar debe ser booleano")
    return {"forzar": forzar}


def _salud_estado_actual() -> dict:
    """Instantánea vigente. La escribe la revisión ociosa en `estado/salud.json`.

    Sin revisión todavía no se inventa salud: se responde `desconocido` con puntuación `null` y cobertura 0, que es
    lo que la app pinta como «Comprobación parcial». Un archivo ilegible o de otro contrato cuenta igual: dato vencido
    no es «todo bien».
    """
    from . import rutas as _rutas
    from . import util as _util

    ahora = _instante_utc(time.time())
    ruta = _rutas.estado("salud.json")
    datos = _util.leer_json(ruta, None)
    if not isinstance(datos, dict) or datos.get("version_contrato") != 1 \
            or not isinstance(datos.get("comprobaciones"), list):
        return {"version_contrato": 1, "estado": "parcial", "error": None, "capturado": ahora,
                "proxima_comprobacion": ahora, "puntuacion": None, "cobertura": 0.0,
                "comprobaciones": [], "motivo": "sin revisión de salud todavía"}
    return datos


def _instante_utc(ts: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(float(ts)))


def _salud_comprobar(*, forzar: bool) -> dict:
    """`comprobar`: el vigilante hace la batería en este momento y se devuelve la instantánea que deja.

    `forzar` no espera al intervalo entre revisiones; sin él, una instantánea todavía vigente se devuelve tal cual.
    La puerta de reposo se respeta siempre: si hay trabajo en marcha, `aplazada` dice por qué no se ha hecho y
    cuándo se hará, y el vigilante guarda la petición.
    """
    from . import idioma as _idioma

    actual = _salud_estado_actual()
    if not forzar and actual["proxima_comprobacion"] > _instante_utc(time.time()):
        return {**actual, "forzado": False, "adelantada": False, "aplazada": None}
    hecho = _salud_pedir_al_vigilante()
    aplazada = None
    if not hecho.get("adelantada"):
        codigo = hecho.get("codigo") if hecho.get("codigo") in SALUD_APLAZADA else "sin_resultado"
        aplazada = {"codigo": codigo, "mensaje": _idioma.texto(f"salud_aplazada_{codigo}", causa=hecho.get("causa") or "")}
    return {**_salud_estado_actual(), "forzado": forzar, "adelantada": aplazada is None, "aplazada": aplazada}


def _salud_pedir_al_vigilante() -> dict:
    """`modelos-vigilante --salud`: `{adelantada, codigo?, causa?}`; vacío si no contesta."""
    from . import rutas as _rutas

    lanzador = [_rutas.ACCESO] if os.path.isfile(_rutas.ACCESO) and not _rutas.aislado() else []
    try:
        proceso = subprocess.run([*lanzador, _rutas.orden_propia("modelos-vigilante"), "--salud"],
                                 capture_output=True, text=True, timeout=SALUD_PLAZO_S, cwd=_rutas.cwd_seguro(),
                                 stdin=subprocess.DEVNULL, env={**os.environ, "PATH": _rutas.PATH_COMPLETO})
        hecho = json.loads(proceso.stdout)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return {}
    return hecho if isinstance(hecho, dict) else {}


def _salud_exportar() -> str | dict:
    """`exportar`: el documento saneado de `diagnostico_exportable` (`diagnostico_exportable.exportar`), ya
    serializado.

    Se devuelve el texto tal cual lo emite `modelo`: el CLI lo escribe sin volver a serializarlo, porque lo que la
    app guarda son los bytes que `modelo` saneó y verificó. Un error de `modelo` sale con el sobre de error
    habitual, con un mensaje fijo y sin eco del dato crudo.
    """
    from . import diagnostico_exportable as _diagnostico

    try:
        return _diagnostico.exportar(_salud_estado_actual())
    except _diagnostico.ErrorExportacion as error:
        return _salud_error(error.codigo, "no se pudo preparar el diagnóstico exportable")


def _despachar_salud(argv: list[str], stdin=None) -> dict | str | None:
    """`salud estado|comprobar|exportar --json-stdin`. Devuelve un diccionario versionado, salvo `exportar`,
    que devuelve el texto del documento de `diagnostico_exportable` (`str`), sin volverlo a serializar."""
    if argv[:1] != ["salud"]:
        return None
    forma = list(argv)
    if forma not in SALUD_FORMAS:
        return _salud_error("orden", "salud admite estado, comprobar o exportar con --json-stdin")
    try:
        datos = _leer_json_limitado(stdin, limite=SALUD_MAX_STDIN)
    except EntradaDemasiadoGrande:
        return _salud_error("entrada", "entrada demasiado grande")
    except (ValueError, TypeError):
        return _salud_error("entrada", "la entrada no es un objeto JSON válido")
    try:
        if forma == SALUD_FORMA_ESTADO:
            _salud_sobre(datos, permite_forzar=False)
            return _salud_estado_actual()
        if forma == SALUD_FORMA_COMPROBAR:
            sobre = _salud_sobre(datos, permite_forzar=True)
            return _salud_comprobar(**sobre)
        _salud_sobre(datos, permite_forzar=False)
        return _salud_exportar()
    except ErrorSalud as error:
        return _salud_error(error.codigo, error.mensaje)


def _despachar_primera_ejecucion(argv: list[str], stdin=None) -> dict | None:
    """Asistente de primera ejecución. `detectar` solo lee; `guardar` exige confirmación."""
    if argv[:1] != ["primera-ejecucion"]:
        return None
    from . import primera_ejecucion as _pe

    try:
        resto = argv[1:]
        if resto == ["detectar", "--json-stdin"]:
            return _pe.detectar(_leer_json_limitado(stdin, limite=_pe.MAX_STDIN))
        if resto == ["guardar", "--json-stdin"]:
            return _pe.guardar(_leer_json_limitado(stdin, limite=_pe.MAX_STDIN))
        raise ValueError("primera-ejecucion: forma no admitida")
    except ValueError as e:
        return {"version_contrato": 1, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": str(e)}}


def _despachar_asistente(argv: list[str], stdin=None) -> dict | None:
    """El catálogo de diagnósticos y sus reparaciones reversibles.

    `diagnosticar [<código>] --json`, `plan-reparacion <id> --json-stdin` y
    `aplicar-reparacion <id> --json-stdin`. El id de la reparación es el de una instancia
    detectada; la aplicación vuelve a diagnosticar y rechaza el plan si el estado cambió.
    """
    if argv[:1] not in (["diagnosticar"], ["plan-reparacion"], ["aplicar-reparacion"]):
        return None
    from . import asistente_reparacion as _ar

    try:
        if argv[0] == "diagnosticar":
            if len(argv) == 2 and argv[1] == "--json":
                return _ar.diagnosticar()
            if len(argv) == 3 and argv[2] == "--json":
                return _ar.diagnosticar(codigo=argv[1])
            return {"version_contrato": VERSION, "estado": "error",
                    "error": {"codigo": "entrada", "mensaje": "diagnosticar admite [<código>] --json"}}
        if argv[0] == "plan-reparacion":
            if len(argv) != 3 or argv[2] != "--json-stdin":
                raise ValueError("plan-reparacion admite <id> --json-stdin")
            datos = _leer_json_limitado(stdin)
            if set(datos) - {"version_contrato", "descarga"} or not isinstance(datos.get("descarga"), (bool, type(None))):
                raise ValueError("campos no admitidos")
            return _ar.plan_reparacion(argv[1], descarga=datos.get("descarga"))
        if len(argv) != 3 or argv[2] != "--json-stdin":
            raise ValueError("aplicar-reparacion admite <id> --json-stdin")
        datos = _leer_json_limitado(stdin)
        if not isinstance(datos, dict):
            raise ValueError("la entrada debe ser un objeto")
        if datos.get("deshacer") is True:
            return _ar.deshacer_reparacion(argv[1], datos)
        return _ar.aplicar_reparacion(argv[1], datos)
    except _ar.ErrorEntrada as exc:
        return {"version_contrato": VERSION, "estado": "error",
                "error": {"codigo": exc.codigo, "mensaje": exc.mensaje}}
    except EntradaDemasiadoGrande:
        return {"version_contrato": VERSION, "estado": "error",
                "error": {"codigo": "entrada",
                          "mensaje": f"entrada demasiado grande (máximo {MAX_ENTRADA_B7} bytes)"}}
    except (ValueError, json.JSONDecodeError):
        return {"version_contrato": VERSION, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": "la entrada no es un JSON válido"}}
    except Exception as exc:   # noqa: BLE001 — nunca se filtra el motivo interno
        return errores_internos.respuesta(argv, exc, VERSION)
