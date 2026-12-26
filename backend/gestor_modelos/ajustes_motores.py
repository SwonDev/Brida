"""Ajustes por motor, versiones conmutables, autoarranque y estado duradero.

Un único archivo de estado (`ajustes-motores.json`, bajo `rutas.estado`) guarda, por
instancia de motor:

- `version_activa`: la versión que se sirve ahora (dos versiones de un mismo motor
  pueden estar instaladas y se conmutan sin perder ninguna).
- `ajustes`: contexto máximo, paralelismo, puerto y TTL. Son topes: la guardia de
  memoria del gestor sigue mandando al cargar cada modelo.
- `motores`: alcance de red por motor integrado (`loopback` por defecto o `lan`, si
  la persona lo configura expresamente).
- `auto`: arrancar al iniciar sesión y reiniciar si se cae. En los servidores reales
  el reinicio lo sostiene (KeepAlive del LaunchAgent); aquí solo se guarda la
  intención y se lee el estado real, nunca se reescribe un plist del usuario.

El módulo no actúa: valida y persiste. `servidor_motor_control` es quien arranca,
para, conmuta y aplica, con su cerrojo por instancia. `mcode-servidor` lee
`ajustes_efectivos()` al arrancar y aplica los topes al cargar modelos.

Todo se escribe con cerrojo y de forma atómica. En pruebas, `rutas.estado` apunta al
sandbox aislado; nunca se toca el estado real del usuario.
"""

from __future__ import annotations

import json
import os
import re
import sys
import time

from . import puertos_prueba
from . import rutas, util

VERSION_ESQUEMA = 1
CAMPOS = ("contexto", "paralelismo", "puerto", "ttl_s", "razonamiento_profundo", "ssd_offload", "mtplx_s_mode")
# Contexto 0 = automático (la guardia decide). Paralelismo 1 es el valor conservador. Dos banderas bool que
# solo consume el motor rapid-mlx. Ambas OFF por defecto; nunca se activan solas. `razonamiento_profundo`
# sirve Qwen4 con `--loop 3` (más lento, mejor en código y mates, solo texto); `ssd_offload` añade
# `--ssd-offload` de forma explícita (en Macs de 32-47 GB Brida propone el comando exacto en vez de activarlo
# en silencio). Los demás motores las ignoran.
PREDETERMINADOS = {"contexto": 0, "paralelismo": 1, "ttl_s": 300,
                   "razonamiento_profundo": False, "ssd_offload": False, "mtplx_s_mode": "off"}
REDES_MOTOR = frozenset({"loopback", "lan"})
_ID_MOTOR = re.compile(r"[a-z0-9][a-z0-9-]{0,63}\Z")
_CAMPOS_BOOLEANOS = ("razonamiento_profundo", "ssd_offload")
_MODOS_MTPLX = frozenset({"off", "standard", "extreme"})
PARALELISMO_MAX = 8
TTL_MIN_S = 30
TTL_MAX_S = 86_400
CONTEXTO_MIN = 1024
# Techo cuando el registro de motores no declara uno propio. No es una promesa de que
# quepa: la memoria del Mac se comprueba al cargar cada modelo.
CONTEXTO_MAX_PREDETERMINADO = 262_144
_VERSION = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$")


class AjustesInvalidos(ValueError):
    """Un valor no cumple el contrato: el mensaje ya está escrito para la persona."""


class EstadoAjustesInvalido(RuntimeError):
    """El archivo de ajustes no se puede leer o no tiene la forma esperada."""

    def __init__(self, mensaje: str, detalle: str | None = None):
        super().__init__(mensaje)
        self.detalle = detalle


def ruta_estado() -> str:
    return rutas.estado("ajustes-motores.json")


def _ruta_log_simulado() -> str:
    return rutas.estado("servidor-simulado.log")


def registrar_log_simulado(texto: str) -> None:
    """Una línea de registro del motor de prueba; el visor de la app la lee en vivo."""
    if not rutas.aislado():
        return
    try:
        os.makedirs(os.path.dirname(_ruta_log_simulado()), exist_ok=True)
        linea = f"[{time.strftime('%F %T')}] {texto}\n"
        with open(_ruta_log_simulado(), "a", encoding="utf-8") as fh:
            fh.write(linea)
    except OSError:
        pass


def ruta_log(instancia: str) -> str | None:
    """Log de una instancia: el suyo (registro de instancias) o el del motor de prueba."""
    if instancia == "simulado":
        return _ruta_log_simulado() if rutas.aislado() else None
    try:
        with open(rutas.INSTANCIAS, encoding="utf-8") as fh:
            registro = json.load(fh)
        ruta = (registro.get(instancia) or {}).get("log")
    except (OSError, ValueError, AttributeError):
        return None
    if not isinstance(ruta, str) or not ruta.endswith(".log"):
        return None
    return ruta


def _leer_sin_cerrojo() -> dict:
    ruta = ruta_estado()
    try:
        with open(ruta, encoding="utf-8") as fh:
            datos = json.load(fh)
    except FileNotFoundError:
        return {"version_esquema": VERSION_ESQUEMA, "instancias": {}}
    except (OSError, ValueError) as fallo:
        raise EstadoAjustesInvalido(
            "El archivo de ajustes de los motores está dañado o no se puede leer. "
            "Reinicia Brida y vuelve a guardar los límites; si el aviso sigue, borra "
            "«ajustes-motores.json» de la carpeta de estado.",
            detalle=f"no se pudo leer el estado de ajustes: {fallo}",
        ) from None
    if not isinstance(datos, dict):
        raise EstadoAjustesInvalido("el estado de ajustes no es un objeto")
    datos.setdefault("version_esquema", VERSION_ESQUEMA)
    if not isinstance(datos.get("instancias"), dict):
        datos["instancias"] = {}
    if not isinstance(datos.get("motores"), dict):
        datos["motores"] = {}
    return datos


def _escribir_sin_cerrojo(datos: dict) -> None:
    ruta = ruta_estado()
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    momentaneo = f"{ruta}.{os.getpid()}.tmp"
    with open(momentaneo, "w", encoding="utf-8") as fh:
        json.dump(datos, fh, ensure_ascii=False, indent=2, sort_keys=True)
        fh.write("\n")
    os.replace(momentaneo, ruta)


class _Cerrojo:
    """Cerrojo de archivo: leer-modificar-escribir no se pisa entre dos órdenes."""

    def __init__(self, ruta: str) -> None:
        self._ruta = ruta

    def __enter__(self):
        os.makedirs(os.path.dirname(self._ruta), exist_ok=True)
        self._cerrojo = util.cerrojo(self._ruta + ".lock")
        self._cerrojo.__enter__()
        return self

    def __exit__(self, *_):
        return self._cerrojo.__exit__(*_)


def leer() -> dict:
    with _Cerrojo(ruta_estado()):
        return _leer_sin_cerrojo()


def _entrada(datos: dict, instancia: str) -> dict:
    entrada = datos["instancias"].get(instancia)
    if not isinstance(entrada, dict):
        entrada = {}
        datos["instancias"][instancia] = entrada
    entrada.setdefault("version_activa", None)
    entrada.setdefault("ajustes", {})
    entrada.setdefault("auto", {})
    if not isinstance(entrada.get("ajustes"), dict):
        entrada["ajustes"] = {}
    if not isinstance(entrada.get("auto"), dict):
        entrada["auto"] = {}
    return entrada


# --- Versiones -------------------------------------------------------------------------------------------


def versiones_simuladas() -> list[str]:
    """Versiones del motor de prueba. Dos o más permiten probar la conmutación real."""
    crudo = os.environ.get("GESTOR_SIMULADO_VERSIONES", "")
    versiones = [v.strip() for v in crudo.split(",") if v.strip()]
    validas = [v for v in versiones if _VERSION.fullmatch(v)]
    return validas or ["1.0.0"]


def _versiones_reales(motor: str | None) -> list[str]:
    """Versiones instaladas por el registro de motores para `motor`.

    `actual` y `anterior` son enlaces de servicio, no versiones: si entraran en la lista,
    elegir «actual» crearía `actual -> actual` y dejaría el motor sin enlace válido.
    """
    if not motor:
        return []
    try:
        from . import motores

        base = motores.carpeta(motores.resolver(motor))
        return sorted(
            (
                nombre
                for nombre in os.listdir(base)
                if not nombre.startswith(".")
                and os.path.isdir(os.path.join(base, nombre))
                and not os.path.islink(os.path.join(base, nombre))
            ),
            reverse=True,
        )
    except (OSError, ValueError):
        return []


def version_activa_real(motor: str | None) -> str | None:
    if not motor:
        return None
    try:
        from . import motores

        base = motores.carpeta(motores.resolver(motor))
        actual = os.path.join(base, "actual")
        return os.readlink(actual) if os.path.islink(actual) else None
    except (OSError, ValueError):
        return None


def versiones(instancia: str, *, simulada: bool, motor: str | None) -> dict:
    """Versiones instaladas y cuál está activa, para la ficha."""
    datos = leer()
    entrada = _entrada(datos, instancia)
    if simulada:
        disponibles = versiones_simuladas()
        activa = entrada.get("version_activa")
        if activa not in disponibles:
            activa = disponibles[-1]
        detalle = "Motor de prueba"
    else:
        disponibles = _versiones_reales(motor)
        activa = version_activa_real(motor)
        detalle = (
            "Instalada por el gestor"
            if disponibles
            else "Sin versiones propias del gestor"
        )
    return {
        "instancia": instancia,
        "version_activa": activa,
        "versiones": [
            {"id": v, "etiqueta": v, "activa": v == activa, "detalle": detalle}
            for v in disponibles
        ],
        "conmutable": len(disponibles) > 1,
    }


def conmutar(
    instancia: str, destino: str, *, simulada: bool, motor: str | None
) -> None:
    if not isinstance(destino, str) or not _VERSION.fullmatch(destino):
        raise AjustesInvalidos("la versión elegida no es válida")
    if simulada:
        if destino not in versiones_simuladas():
            raise AjustesInvalidos("la versión elegida no está instalada")
        with _Cerrojo(ruta_estado()):
            datos = _leer_sin_cerrojo()
            _entrada(datos, instancia)["version_activa"] = destino
            _escribir_sin_cerrojo(datos)
        registrar_log_simulado(f"versión activa: {destino}")
        return
    # Motor real: solo se conmutan versiones que instaló el registro (carpeta/actual).
    from . import motores

    if not motor:
        raise AjustesInvalidos(
            "no se sabe qué motor sirve esta instancia: arráncala para conmutar"
        )
    motor = motores.resolver(motor)
    if destino not in _versiones_reales(motor):
        raise AjustesInvalidos("la versión elegida no está instalada para este motor")
    try:
        # La conmutación es una activación. Va por `_activar`, que comprueba el veto y enlaza bajo el mismo
        # candado y sobre la identidad resuelta: una versión vetada (o un archivo de vetos ilegible) no se sirve.
        motores._activar(motor, destino)
    except motores.SinMotor as fallo:
        raise AjustesInvalidos(str(fallo)) from fallo


# --- Límites y validación --------------------------------------------------------------------------------


def _registro_motor(motor: str | None) -> dict:
    if not motor:
        return {}
    try:
        from . import motores

        return motores.registro().get(motores.resolver(motor)) or {}
    except (OSError, ValueError):
        return {}


def limites(*, simulada: bool, motor: str | None, puerto_actual: int) -> dict:
    registro = _registro_motor(motor)
    declarado = registro.get("contexto_max")
    contexto_max = (
        int(declarado)
        if isinstance(declarado, int) and declarado > 0
        else CONTEXTO_MAX_PREDETERMINADO
    )
    if simulada:
        bloque = puertos_prueba.rango()
        puerto_min, puerto_max = bloque.start, bloque.stop - 1
        puerto_editable = True
        motivo_puerto = None
    else:
        puerto_min = puerto_max = int(puerto_actual)
        puerto_editable = False
        motivo_puerto = "Lo fija el servicio de este Mac: los harnesses y su LaunchAgent usan este puerto."
    return {
        "contexto_min": CONTEXTO_MIN,
        "contexto_max": contexto_max,
        "contexto_fuente": "registro del motor"
        if isinstance(declarado, int) and declarado > 0
        else "techo del gestor",
        "paralelismo_min": 1,
        "paralelismo_max": PARALELISMO_MAX,
        "ttl_min_s": TTL_MIN_S,
        "ttl_max_s": TTL_MAX_S,
        "puerto_min": puerto_min,
        "puerto_max": puerto_max,
        "puerto_editable": puerto_editable,
        "motivo_puerto": motivo_puerto,
    }


def _entero(valor, nombre: str) -> int:
    if isinstance(valor, bool) or not isinstance(valor, int):
        raise AjustesInvalidos(f"{nombre}: escribe un número entero")
    return valor


def _booleano(valor, nombre: str) -> bool:
    if not isinstance(valor, bool):
        raise AjustesInvalidos(f"{nombre}: activado o desactivado")
    return valor


def _modo_mtplx(valor: object) -> str:
    if not isinstance(valor, str) or valor not in _MODOS_MTPLX:
        raise AjustesInvalidos(
            "mtplx_s_mode no válido: elige Desactivado (off), Estándar (standard) o Extremo (extreme)"
        )
    return valor


def normalizar(
    ajustes: dict | None, *, limites_motor: dict, puerto_actual: int
) -> dict:
    """Valida y completa los ajustes. Lanza `AjustesInvalidos` con texto visible."""
    if ajustes is None:
        ajustes = {}
    if not isinstance(ajustes, dict):
        raise AjustesInvalidos("los ajustes no tienen el formato esperado")
    desconocidos = set(ajustes) - set(CAMPOS)
    if desconocidos:
        raise AjustesInvalidos(f"ajuste desconocido: {', '.join(sorted(desconocidos))}")
    contexto = _entero(ajustes.get("contexto", PREDETERMINADOS["contexto"]), "contexto")
    if contexto != 0 and not CONTEXTO_MIN <= contexto <= limites_motor["contexto_max"]:
        minimo = f"{CONTEXTO_MIN:,}".replace(",", ".")
        maximo = f"{limites_motor['contexto_max']:,}".replace(",", ".")
        raise AjustesInvalidos(
            f"contexto: usa 0 (automático) o entre {minimo} y {maximo} tokens"
        )
    paralelismo = _entero(
        ajustes.get("paralelismo", PREDETERMINADOS["paralelismo"]), "paralelismo"
    )
    if not 1 <= paralelismo <= PARALELISMO_MAX:
        raise AjustesInvalidos(f"paralelismo: entre 1 y {PARALELISMO_MAX}")
    ttl = _entero(ajustes.get("ttl_s", PREDETERMINADOS["ttl_s"]), "ttl_s")
    if not TTL_MIN_S <= ttl <= TTL_MAX_S:
        raise AjustesInvalidos(
            f"TTL: entre {TTL_MIN_S} s y {TTL_MAX_S} s (más de un día no aporta nada)"
        )
    if limites_motor["puerto_editable"]:
        puerto = _entero(ajustes.get("puerto", puerto_actual), "puerto")
        if not limites_motor["puerto_min"] <= puerto <= limites_motor["puerto_max"]:
            raise AjustesInvalidos(
                f"puerto: entre {limites_motor['puerto_min']} y {limites_motor['puerto_max']} para el motor de prueba"
            )
    else:
        pedido = ajustes.get("puerto")
        if isinstance(pedido, int) and int(pedido) != int(puerto_actual):
            raise AjustesInvalidos(
                "puerto: lo fija el servicio de este Mac y no se puede cambiar desde esta ficha"
            )
        puerto = int(puerto_actual)
    razonamiento = _booleano(ajustes.get("razonamiento_profundo", PREDETERMINADOS["razonamiento_profundo"]),
                             "razonamiento profundo")
    ssd = _booleano(ajustes.get("ssd_offload", PREDETERMINADOS["ssd_offload"]), "descarga por SSD")
    s_mode = _modo_mtplx(ajustes.get("mtplx_s_mode", PREDETERMINADOS["mtplx_s_mode"]))
    return {
        "contexto": contexto,
        "paralelismo": paralelismo,
        "puerto": puerto,
        "ttl_s": ttl,
        "razonamiento_profundo": razonamiento,
        "ssd_offload": ssd,
        "mtplx_s_mode": s_mode,
    }


def ajustes_de(instancia: str, *, puerto_actual: int, limites_motor: dict) -> dict:
    datos = leer()
    entrada = _entrada(datos, instancia)
    guardados = {c: entrada["ajustes"][c] for c in CAMPOS if c in entrada["ajustes"]}
    return normalizar(
        {
            "contexto": guardados.get("contexto", PREDETERMINADOS["contexto"]),
            "paralelismo": guardados.get("paralelismo", PREDETERMINADOS["paralelismo"]),
            "ttl_s": guardados.get("ttl_s", PREDETERMINADOS["ttl_s"]),
            "razonamiento_profundo": guardados.get("razonamiento_profundo",
                                                   PREDETERMINADOS["razonamiento_profundo"]),
            "ssd_offload": guardados.get("ssd_offload", PREDETERMINADOS["ssd_offload"]),
            "mtplx_s_mode": guardados.get("mtplx_s_mode", PREDETERMINADOS["mtplx_s_mode"]),
            "puerto": puerto_actual
            if not limites_motor["puerto_editable"]
            else guardados.get("puerto", puerto_actual),
        },
        limites_motor=limites_motor,
        puerto_actual=puerto_actual,
    )


def guardar_ajustes(
    instancia: str, ajustes: dict, *, limites_motor: dict, puerto_actual: int
) -> dict:
    normalizados = normalizar(
        ajustes, limites_motor=limites_motor, puerto_actual=puerto_actual
    )
    with _Cerrojo(ruta_estado()):
        datos = _leer_sin_cerrojo()
        entrada = _entrada(datos, instancia)
        entrada["ajustes"] = normalizados
        _escribir_sin_cerrojo(datos)
    mensaje = ("ajustes guardados: contexto {contexto}, paralelismo {paralelismo}, puerto {puerto}, TTL {ttl_s} s"
               .format(**normalizados))
    if normalizados.get("razonamiento_profundo"):
        mensaje += ", razonamiento profundo (loop 3, solo Qwen4)"
    if normalizados.get("ssd_offload"):
        mensaje += ", descarga por SSD explícita"
    if normalizados.get("mtplx_s_mode") != "off":
        mensaje += ", S-Mode MTPLX explícito (más rápido, con pérdida)"
    registrar_log_simulado(mensaje)
    return normalizados


def ajustes_efectivos(instancia: str) -> dict:
    """Topes guardados para `mcode-servidor`, sin inventar valores por defecto.

    Devuelve `{}` si la persona no ha guardado nunca ajustes para esta instancia: así
    el motor conserva exactamente su comportamiento de antes.
    """
    try:
        datos = _leer_sin_cerrojo()
    except EstadoAjustesInvalido as fallo:
        # Nada falla en silencio: el motor arranca sin límites y deja la causa en su registro.
        detalle = fallo.detalle or str(fallo)
        print(f"ajustes de motor no aplicados: {detalle}", file=sys.stderr)
        registrar_log_simulado(f"ajustes no aplicados: {detalle}")
        return {}
    guardados = ((datos.get("instancias") or {}).get(instancia) or {}).get(
        "ajustes"
    ) or {}
    efectivos = {}
    for campo in CAMPOS:
        valor = guardados.get(campo)
        if campo in _CAMPOS_BOOLEANOS:
            if isinstance(valor, bool):
                efectivos[campo] = valor
        elif campo == "mtplx_s_mode":
            if isinstance(valor, str) and valor in _MODOS_MTPLX:
                efectivos[campo] = valor
        elif isinstance(valor, int) and not isinstance(valor, bool):
            efectivos[campo] = valor
    return efectivos


def red_motor(motor: str) -> str:
    """Alcance de red efectivo de un motor integrado; cualquier valor ausente o inválido cae a loopback."""
    if not isinstance(motor, str) or not _ID_MOTOR.fullmatch(motor):
        raise AjustesInvalidos("el identificador del motor no es válido")
    try:
        entrada = (leer().get("motores") or {}).get(motor) or {}
    except EstadoAjustesInvalido as fallo:
        detalle = fallo.detalle or str(fallo)
        print(f"ajustes de red del motor no aplicados: {detalle}; se usa loopback", file=sys.stderr)
        return "loopback"
    valor = entrada.get("red") if isinstance(entrada, dict) else None
    return valor if isinstance(valor, str) and valor in REDES_MOTOR else "loopback"


def guardar_red_motor(motor: str, red: str) -> str:
    """Guarda loopback o una decisión explícita de LAN para el siguiente arranque del motor."""
    if not isinstance(motor, str) or not _ID_MOTOR.fullmatch(motor):
        raise AjustesInvalidos("el identificador del motor no es válido")
    if not isinstance(red, str) or red not in REDES_MOTOR:
        raise AjustesInvalidos("el alcance de red debe ser «loopback» o «lan»")
    with _Cerrojo(ruta_estado()):
        datos = _leer_sin_cerrojo()
        motores = datos.setdefault("motores", {})
        entrada = motores.get(motor)
        if not isinstance(entrada, dict):
            entrada = {}
            motores[motor] = entrada
        entrada["red"] = red
        _escribir_sin_cerrojo(datos)
    registrar_log_simulado(f"alcance de red de {motor}: {red}")
    return red


# --- Autoarranque y reinicio -----------------------------------------------------------------------------


def _plist_agente(etiqueta: str | None) -> str | None:
    if not etiqueta:
        return None
    return os.path.join(
        os.path.expanduser("~"), "Library", "LaunchAgents", etiqueta + ".plist"
    )


def keepalive(etiqueta: str | None) -> bool:
    """¿Su LaunchAgent se relanza solo? Lo declara el plist; aquí solo se lee."""
    ruta = _plist_agente(etiqueta)
    if not ruta:
        return False
    try:
        import plistlib

        with open(ruta, "rb") as fh:
            datos = plistlib.load(fh)
    except (OSError, ValueError):
        return False
    keep = datos.get("KeepAlive")
    if isinstance(keep, bool):
        return keep
    if isinstance(keep, dict):
        return bool(keep.get("SuccessfulExit") is False or keep.get("Crashed"))
    return False


def auto_de(
    instancia: str, *, simulada: bool, etiqueta: str | None, activa: bool
) -> dict:
    datos = leer()
    entrada = _entrada(datos, instancia)
    guardado = entrada["auto"]
    if simulada:
        arranque = bool(guardado.get("arranque", False))
        # Mientras deba estar en marcha, el vigilante lo relanza: no hay un segundo
        # interruptor que pueda contradecir al primero.
        reinicio = arranque
        origen = "Brida"
        reinicio_editable = False
        motivo_reinicio = "Se relanza mientras el autoarranque esté activo."
    else:
        # El LaunchAgent es la única fuente del reinicio real: no se reescribe
        # su plist.
        keep = keepalive(etiqueta)
        arranque = bool(guardado.get("arranque", activa))
        reinicio = keep
        origen = "el servicio de inicio" if keep else "sin reinicio automático"
        reinicio_editable = False
        motivo_reinicio = (
            None if keep else "Su servicio de inicio no declara reinicio automático."
        )
    return {
        "arranque": arranque,
        "reinicio": reinicio,
        "origen_reinicio": origen,
        "reinicio_editable": reinicio_editable,
        "motivo_reinicio": motivo_reinicio,
    }


def guardar_auto(
    instancia: str,
    auto: dict,
    *,
    simulada: bool,
    etiqueta: str | None = None,
    activa: bool = False,
) -> dict:
    if not isinstance(auto, dict):
        raise AjustesInvalidos("el autoarranque no tiene el formato esperado")
    arranque = auto.get("arranque")
    if not isinstance(arranque, bool):
        raise AjustesInvalidos("autoarranque: sí o no")
    with _Cerrojo(ruta_estado()):
        datos = _leer_sin_cerrojo()
        entrada = _entrada(datos, instancia)
        entrada["auto"]["arranque"] = arranque
        _escribir_sin_cerrojo(datos)
    registrar_log_simulado(f"autoarranque {'activado' if arranque else 'desactivado'}")
    return auto_de(instancia, simulada=simulada, etiqueta=etiqueta, activa=activa)
