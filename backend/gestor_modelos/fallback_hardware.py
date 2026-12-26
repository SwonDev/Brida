"""Cambio de motor por hardware en el momento del uso, con veredicto visible.

Qué resuelve: cuando el motor elegido para un modelo no arranca o no cabe en memoria, Brida no se queda
en un error: prueba otro motor del propio registro, con un contexto que sí quepa, aplica el cambio con la
vuelta atrás automática de `comparativa_motores` (prueba de humo, `cambios-motor.json` y aviso) y deja
una frase para el usuario: «Usé X porque Y». Los candidatos salen del registro y del catálogo (nunca de
una lista fija): Ollama por CLI y LM Studio externo entran igual que llama.cpp u oMLX.

Contrato (cerrado):
- `degradar` NO lanza: devuelve siempre un dict tipado con `estado` en
  `degradado`, `sin_alternativa`, `revertido`, `reversion_incompleta` o `error`, y un `codigo_motivo` de
  la enumeración cerrada `MOTIVOS`. El texto visible se genera del código, no del motivo libre de
  `cabe_ahora`.
- Plazo global configurable (`PLAZO_S`, 120 s por omisión) y plazo propio para cada `aplicar`; un
  `aplicar` que no termina se cancela y deja el cambio de motor marcado como interrumpido.
- Idempotencia estable por (modelo, motor de origen, código de motivo), con cerrojo y reserva antes de
  aplicar. `sin_alternativa` y `revertido` caducan antes de una hora si cambia la medición; un error no
  se guarda (un fallo transitorio no bloquea el reintento).
- Nunca se elige el motor que acaba de fallar; se filtra por modalidad; solo motores del registro
  (LM Studio, externo detectado, es la única excepción) y nunca por coincidencia de nombre en PATH.

Antes de tocar una ruta de un volumen se pregunta a `almacenamiento_config.estado_ruta`: un candidato en
un montaje que no responde se excluye con motivo, sin esperar. El estado de idempotencia vive en
`rutas.estado("fallback-hardware.json")` (0600, atómico).

`comparativa_motores.aplicar` se ejecuta en un hijo con `fork` cuando hay plazo: así un motor colgado no
retiene al vigilante ni al trabajo de carga más de lo pactado. El hijo hereda las costuras inyectables
(`control`, `responder`, `avisar_fn`) y el estado aislado, y se termina limpiamente al vencer.
"""

from __future__ import annotations

import contextlib
import copy
import hashlib
import json
import math
import multiprocessing
import os
import shutil
import signal
import subprocess
import time
from functools import partial

from . import (ajuste, almacenamiento_config, cantidades, comparativa_motores, evidencia_motores, hardware, idioma, motores, procesos,
               prueba_vision, rutas, util)

VERSION_CONTRATO = 1
PLAZO_S = 120.0
TTL_DEGRADADO_S = 3600.0
TTL_CORTO_S = 300.0
MARGEN_RESERVA_S = 60.0
DIAS_RETENCION = 7
_MAX_ENTRADAS = 200
VENTANA_FALLIDOS_S = 24 * 3600.0     # Un motor que falló se recuerda para no volver a él en esta ventana
TOPE_DEGRADACIONES_POR_VENTANA = 3   # Máximo de degradaciones por modelo y ventana
TOPE_ERRORES_POR_HORA = 3           # Intentos con error por modelo y hora; agotado, se para y se avisa
NOMBRE_ESTADO = "fallback-hardware.json"
_MOTORES_EXTERNOS = {"lmstudio", "lm-studio"}

# Enumeración cerrada de motivos. El llamador pasa el código; el texto es `motor_usado.<código>` de `idioma`.
MOTIVOS = ("motor_no_cabe", "motor_no_responde", "motor_no_arranca", "vigilante_reinicios", "manual")
ESTADOS = ("en_curso", "degradado", "sin_alternativa", "revertido", "reversion_incompleta", "pin-usuario")
ERRORES = (
    "ident_invalido",
    "motivo_desconocido",
    "sin_modelo",
    "sin_anterior",
    "perfil_incompleto",
    "plazo",
    "ya_en_curso",
    "aplicar",
    "aplicar_excepcion",
    "hijo_sin_resultado",
    "estado_invalido",
    "reserva",
)
ERROR_TEXTO = {
    "ident_invalido": "falta el modelo",
    "motivo_desconocido": "el motivo no es válido",
    "sin_modelo": "el modelo no está en el catálogo",
    "sin_anterior": "no sé qué motor estaba en uso",
    "perfil_incompleto": "no se pudo leer el perfil de memoria",
    "plazo": "se agotó el tiempo del cambio",
    "ya_en_curso": "ya hay un cambio de motor en curso",
    "aplicar": "el cambio de motor falló",
    "aplicar_excepcion": "el cambio de motor falló de forma inesperada",
    "hijo_sin_resultado": "el cambio de motor no devolvió resultado",
    "estado_invalido": "el estado guardado no es válido; vuelve a intentarlo",
    "reserva": "no se pudo reservar el cambio; no se aplica a ciegas",
    "ocupado": "el modelo está sirviendo una petición; no se interrumpe",
}


def memoria_actual() -> float | None:
    """Memoria ocupada (GiB) para el encaje, con una sola fuente conmutable.

    `hardware.memoria_medida()` da la medición única (total − disponible); hasta entonces se usa el wired
    actual. Si no se puede medir, devuelve None y el filtro falla cerrado.
    """
    medidor = getattr(hardware, "memoria_medida", None)
    if callable(medidor):
        try:
            datos = medidor() or {}
            total, disponible = datos.get("total_gib"), datos.get("disponible_gib")
            if total is not None and disponible is not None:
                return round(max(0.0, float(total) - float(disponible)), 1)
        except Exception:  # noqa: BLE001 — si la fuente nueva falla, se usa la de siempre
            pass
    try:
        wired = procesos.wired_gib()
    except Exception:  # noqa: BLE001
        return None
    return None if wired is None else round(float(wired), 1)


def _numero(valor) -> float:
    try:
        return float(valor or 0)
    except (TypeError, ValueError):
        return 0.0


def _entero(valor) -> int:
    try:
        return int(valor or 0)
    except (TypeError, ValueError):
        return 0


def nombre_motor(motor: str | None) -> str:
    """Nombre que ve el usuario («llama.cpp», «oMLX», «Ollama», «LM Studio»)."""
    texto = str(motor or "").strip()
    if texto.lower() in _MOTORES_EXTERNOS:
        return "LM Studio"
    try:
        nombre = (motores.registro().get(motores.resolver(texto)) or {}).get("nombre")
    except Exception:  # noqa: BLE001 — un registro ilegible nunca cambia un veredicto
        nombre = None
    return str(nombre or texto)


def _clave(ident: str, origen: str, codigo_motivo: str) -> str:
    """Clave estable: ni el texto del error ni la memoria entran; solo modelo, origen y motivo."""
    estable = f"{ident}\0{origen}\0{codigo_motivo}".encode("utf-8")
    return f"fallback:{ident}:{origen}:{hashlib.sha256(estable).hexdigest()[:10]}"


def _ruta_estado() -> str:
    return rutas.estado(NOMBRE_ESTADO)


@contextlib.contextmanager
def _cerrojo():
    """Cerrojo entre procesos e hilos para comprobar-reservar-anotar el estado."""
    ruta = _ruta_estado() + ".lock"
    os.makedirs(os.path.dirname(ruta) or ".", exist_ok=True)
    with util.cerrojo(ruta):
        yield


def _vacio() -> dict:
    return {
        "version_contrato": VERSION_CONTRATO,
        "degradaciones": {},
        "fallidos": {},
        "degradaciones_log": {},
        "errores": {},
        "vigilante": {},
    }


def _cuarentena(ruta: str) -> None:
    try:
        if os.path.isfile(ruta):
            os.replace(ruta, f"{ruta}.corrupto-{int(time.time())}")
            comparativa_motores.auditar("fallback-estado-corrupto", ruta=os.path.basename(ruta))
    except OSError:
        pass


class _EstadoInvalido(Exception):
    """El estado existe pero no cumple el contrato: se cuarentena y se devuelve error tipado."""


def _entrada_valida(clave, entrada) -> bool:
    if not isinstance(clave, str) or not isinstance(entrada, dict):
        return False
    if entrada.get("estado") not in ESTADOS:
        return False
    fecha = entrada.get("fecha")
    if not isinstance(fecha, (int, float)) or isinstance(fecha, bool) or not math.isfinite(float(fecha)):
        return False
    medicion = entrada.get("medicion")
    if medicion is not None and (
        not isinstance(medicion, (int, float)) or isinstance(medicion, bool) or not math.isfinite(float(medicion))
    ):
        return False
    if entrada.get("codigo_motivo") not in MOTIVOS:
        return False
    if entrada.get("codigo_error") is not None and entrada.get("codigo_error") not in ERRORES:
        return False
    if not isinstance(entrada.get("anterior"), dict):
        return False
    if entrada.get("veredicto") is not None and not isinstance(entrada.get("veredicto"), str):
        return False
    if entrada.get("motor") is not None and not isinstance(entrada.get("motor"), str):
        return False
    if entrada.get("contexto") is not None and (
        not isinstance(entrada.get("contexto"), int) or isinstance(entrada.get("contexto"), bool)
    ):
        return False
    if entrada.get("memoria_gib") is not None and (
        not isinstance(entrada.get("memoria_gib"), (int, float)) or isinstance(entrada.get("memoria_gib"), bool)
    ):
        return False
    if entrada.get("intentado") is not None and not isinstance(entrada.get("intentado"), dict):
        return False
    if entrada.get("idempotencia_guardada") is not None and not isinstance(entrada.get("idempotencia_guardada"), bool):
        return False
    return True


def _leer_estado(suave: bool = False) -> dict:
    """Lee y valida el estado. Un archivo o una fila malformada se cuarentena y da error tipado.

    `suave` (solo lecturas de diagnóstico): un estado dañado se devuelve vacío sin cuarentena ni
    excepción; nunca se renombra ni se escribe desde una ruta de solo lectura.
    """
    ruta = _ruta_estado()
    try:
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
    except FileNotFoundError:
        return _vacio()
    except (OSError, ValueError):
        if suave:
            return _vacio()
        _cuarentena(ruta)
        raise _EstadoInvalido
    if not isinstance(datos, dict) or not isinstance(datos.get("degradaciones"), dict):
        if suave:
            return _vacio()
        _cuarentena(ruta)
        raise _EstadoInvalido
    filas = datos["degradaciones"]
    if any(not _entrada_valida(clave, entrada) for clave, entrada in filas.items()):
        if suave:
            return _vacio()
        _cuarentena(ruta)
        raise _EstadoInvalido
    if not isinstance(datos.get("fallidos"), dict):
        datos["fallidos"] = {}
    if not isinstance(datos.get("degradaciones_log"), dict):
        datos["degradaciones_log"] = {}
    if not isinstance(datos.get("errores"), dict):
        datos["errores"] = {}
    if not isinstance(datos.get("vigilante"), dict):
        datos["vigilante"] = {}
    datos["version_contrato"] = VERSION_CONTRATO
    return datos


def _guardar_estado(datos: dict) -> bool:
    try:
        util.guardar_json(_ruta_estado(), datos)
        return True
    except OSError:
        return False


def registrar_par_vigilante(
    ident: str,
    motor: str,
    origen: str,
    *,
    cupo: int | None = None,
    reinicios: list | None = None,
    par_previo: dict | None = None,
) -> dict:
    """Registra el par del servicio bajo el mismo cerrojo que los topes de degradación.

    Si el usuario cambia de motor se limpian los contadores compartidos de errores y degradaciones
    en la misma escritura. Los cambios automáticos conservan el historial de degradaciones, que es
    el límite que impide que el vigilante rote motores sin fin.
    """
    ident = str(ident or "").strip()
    origen_valido = origen if origen in ("usuario", "auto") else "usuario"
    par = {"motor": str(motor or "").strip(), "origen": origen_valido}
    if not ident or not par["motor"]:
        raise ValueError("el modelo y el motor deben estar identificados")
    with _cerrojo():
        estado = _leer_estado()
        vigilancia = estado.setdefault("vigilante", {})
        previo = vigilancia.get(ident)
        compartido = previo.get("par") if isinstance(previo, dict) else None
        primero = not isinstance(compartido, dict)
        anterior = compartido if isinstance(compartido, dict) else par_previo
        cambio = isinstance(anterior, dict) and anterior != par
        cambio_usuario = cambio and par["origen"] == "usuario"
        entrada = dict(previo) if isinstance(previo, dict) else {}
        entrada["par"] = par
        if cupo is not None:
            entrada["cupo"] = int(cupo)
        if reinicios is not None:
            entrada["reinicios"] = list(reinicios)
        vigilancia[ident] = entrada
        if cambio_usuario:
            estado.setdefault("errores", {})[ident] = []
            estado.setdefault("degradaciones_log", {})[ident] = []
        if not _guardar_estado(estado):
            raise OSError("no se pudo guardar el par del vigilante")
    return {"par": par, "primero": primero, "cambio": cambio,
            "cambio_usuario": cambio_usuario, "cupo": entrada.get("cupo"),
            "reinicios": list(entrada.get("reinicios") or [])}


def _podar(degradaciones: dict, ahora: float) -> None:
    """Conserva lo reciente y, como mucho, las últimas entradas: el estado no crece sin fin."""
    limite = ahora - DIAS_RETENCION * 86400
    for clave in [
        # reloj: sin saber su edad no se borra
        k for k, v in degradaciones.items() if not isinstance(v, dict) or float(v.get("fecha") or 0) < limite
    ]:
        degradaciones.pop(clave, None)
    if len(degradaciones) > _MAX_ENTRADAS:
        recientes = sorted(degradaciones.items(), key=lambda par: float(par[1].get("fecha") or 0), reverse=True)
        for clave, _ in recientes[_MAX_ENTRADAS:]:
            degradaciones.pop(clave, None)


def _podar_fallidos(fallidos: dict, ahora: float) -> None:
    """La memoria de motores fallidos solo conserva la ventana; un modelo sin fallidos recientes se va."""
    limite = ahora - VENTANA_FALLIDOS_S
    for ident in [i for i, motores in list(fallidos.items()) if not isinstance(motores, dict)]:
        fallidos.pop(ident, None)
    for ident, motores in fallidos.items():
        for motor in [m for m, fecha in list(motores.items())
                      # reloj: sin saber su edad no se borra
                      if not isinstance(fecha, (int, float)) or float(fecha) < limite]:
            motores.pop(motor, None)
        if not motores:
            fallidos.pop(ident, None)


def _fallidos_de(ident: str, fallidos: dict, ahora: float) -> set[str]:
    """Motores que ya fallaron para `ident` dentro de la ventana; no se vuelven a elegir."""
    motores = fallidos.get(ident)
    if not isinstance(motores, dict):
        return set()
    limite = ahora - VENTANA_FALLIDOS_S
    return {str(m) for m, fecha in motores.items()
            # reloj: cuenta para el tope, que evita repetir sin fin lo que falla
            if isinstance(fecha, (int, float)) and float(fecha) >= limite}


def _log_ventana(log: dict, ident: str, ahora: float) -> list[float]:
    """Marcas de degradación de `ident` dentro de la ventana. Poda las caducadas y las devuelve.

    El tope cuenta degradaciones del modelo, no motores fallidos, así que tiene efecto aunque haya
    menos de `TOPE_DEGRADACIONES_POR_VENTANA` motores disponibles."""
    seccion = log.get(ident)
    if not isinstance(seccion, list):
        seccion = []
    limite = ahora - VENTANA_FALLIDOS_S
    vigentes = [float(t) for t in seccion
                # reloj: cuenta para el tope, que evita repetir sin fin lo que falla
                if isinstance(t, (int, float)) and not isinstance(t, bool) and float(t) >= limite]
    log[ident] = vigentes
    return vigentes


def _errores_ventana(errores: dict, ident: str, ahora: float) -> list[float]:
    """Intentos con error de `ident` en la última hora. Se poda lo caduco y se devuelve."""
    seccion = errores.get(ident)
    if not isinstance(seccion, list):
        seccion = []
    limite = ahora - 3600.0
    vigentes = [float(t) for t in seccion
                # reloj: cuenta para el tope, que evita repetir sin fin lo que falla
                if isinstance(t, (int, float)) and not isinstance(t, bool) and float(t) >= limite]
    errores[ident] = vigentes
    return vigentes


# esperas (en segundos) desde el último reinicio para el 1.º, 2.º y 3.º reinicio.
ESPERAS_REINICIO = (0.0, 120.0, 360.0)
# Cupo de reinicios: 3 para el motor original y 1 para cada motor puesto por una degradación.
CUPO_ORIGINAL = 3
CUPO_DEGRADADO = 1


def decidir_reparacion(estado: dict, ahora: float, alternativa: str | None = None) -> dict:
    """Devuelve la acción, causa, alternativa y estado nuevo sin mutar el estado recibido.

    Se evalúa por orden y gana la primera fila que se cumple:
      1. está atendiendo una petición → `nada`;
      2. un par nuevo se registra; si cambió el motor por decisión del usuario, reinicia su presupuesto;
      3. reinicios con este motor en la última hora < cupo → `reiniciar`; dentro de la espera → `nada`;
      4. origen `usuario` → `parar` y avisar (nunca se cambia su motor);
      5. degradaciones en la ventana < 3, errores de degradación en la última hora < 3 y hay candidato →
         `degradar`;
      6. cualquier otro caso → `parar` y avisar con el motivo.

    Quien llama guarda los campos compartidos con `registrar_par_vigilante` y aplica `estado` antes
    de ejecutar la acción.
    """
    nuevo = copy.deepcopy(estado) if isinstance(estado, dict) else {}
    motor = str(nuevo.get("motor") or "")
    origen = "auto" if nuevo.get("origen") == "auto" else "usuario"
    par_actual = {"motor": motor, "origen": origen}
    par_previo = nuevo.get("par")
    if not isinstance(par_previo, dict):
        nuevo["par"] = par_actual
    elif par_previo != par_actual and origen == "usuario":
        nuevo["par"] = par_actual
        nuevo["reinicios"] = []
        nuevo["cupo"] = CUPO_ORIGINAL
        errores = nuevo.get("errores")
        if not isinstance(errores, dict):
            errores = nuevo["errores"] = {}
        errores[motor] = []
        degradaciones = nuevo.get("degradaciones")
        if not isinstance(degradaciones, dict):
            degradaciones = nuevo["degradaciones"] = {}
        degradaciones[motor] = []
    elif par_previo != par_actual:
        nuevo["par"] = par_actual

    reinicios = [float(t) for t in nuevo.get("reinicios", [])
                if isinstance(t, (int, float)) and not isinstance(t, bool)
                # reloj: cuenta para el tope, que evita repetir sin fin lo que falla
                and float(t) >= ahora - 3600.0]
    nuevo["reinicios"] = reinicios
    salida = {"accion": "nada", "motivo": None, "alternativa": alternativa, "estado": nuevo}
    if nuevo.get("en_vuelo"):
        return salida
    try:
        cupo = max(1, int(nuevo.get("cupo") or CUPO_ORIGINAL))
    except (TypeError, ValueError):
        cupo = CUPO_ORIGINAL
    n = len(reinicios)
    if n < cupo:
        if n == 0 or not util.reciente(
                reinicios[-1], ESPERAS_REINICIO[min(n, len(ESPERAS_REINICIO) - 1)], ahora):
            salida["accion"] = "reiniciar"
        return salida
    if origen == "usuario":
        salida.update(accion="parar", motivo="motor-del-usuario")
        return salida
    if alternativa is None:
        salida.update(accion="parar", motivo="sin-alternativa")
        return salida
    degradaciones = nuevo.get("degradaciones")
    degradaciones = degradaciones if isinstance(degradaciones, dict) else {}
    total_degradaciones = sum(
        sum(1 for fecha in marcas if isinstance(fecha, (int, float)) and not isinstance(fecha, bool)
            # reloj: cuenta para el tope, que evita repetir sin fin lo que falla
            and float(fecha) >= ahora - VENTANA_FALLIDOS_S)
        for marcas in degradaciones.values() if isinstance(marcas, list))
    podadas = {clave: [float(fecha) for fecha in marcas
                       if isinstance(fecha, (int, float)) and not isinstance(fecha, bool)
                       # reloj: cuenta para el tope, que evita repetir sin fin lo que falla
                       and float(fecha) >= ahora - VENTANA_FALLIDOS_S]
               for clave, marcas in degradaciones.items() if isinstance(marcas, list)}
    nuevo["degradaciones"] = podadas
    if total_degradaciones >= TOPE_DEGRADACIONES_POR_VENTANA:
        salida.update(accion="parar", motivo="tope-cambios")
        return salida
    errores = nuevo.get("errores")
    if not isinstance(errores, dict):
        errores = nuevo["errores"] = {}
    lista_errores = errores.get(motor)
    lista_errores = lista_errores if isinstance(lista_errores, list) else []
    vigentes = [float(fecha) for fecha in lista_errores
                if isinstance(fecha, (int, float)) and not isinstance(fecha, bool)
                # reloj: cuenta para el tope, que evita repetir sin fin lo que falla
                and float(fecha) >= ahora - 3600.0]
    errores[motor] = vigentes
    if len(vigentes) >= TOPE_ERRORES_POR_HORA:
        salida.update(accion="parar", motivo="tope-errores")
        return salida
    salida["accion"] = "degradar"
    return salida


def _vigente(entrada: dict, ahora: float, medicion: float | None, plazo_s: float) -> bool:
    """Una entrada caducada se vuelve a evaluar. Los estados cortos caducan antes si cambia la medición."""
    estado = entrada.get("estado")
    try:
        fecha = float(entrada.get("fecha") or 0)
    except (TypeError, ValueError):
        return False
    if estado == "en_curso":
        # reloj: sigue reservado mientras se degrada; soltarlo lanzaría otro
        return ahora - fecha < max(plazo_s, PLAZO_S) + MARGEN_RESERVA_S
    if estado == "degradado":
        return util.reciente(fecha, TTL_DEGRADADO_S, ahora)
    if estado not in ("sin_alternativa", "revertido", "reversion_incompleta"):
        return False
    if not util.reciente(fecha, TTL_CORTO_S, ahora):
        return False
    previa = entrada.get("medicion")
    if previa is None or medicion is None:
        return previa is None and medicion is None
    try:
        return abs(float(previa) - float(medicion)) < 0.5
    except (TypeError, ValueError):
        return False


def _publico(entrada: dict, idempotente: bool = False) -> dict:
    return {
        "version_contrato": VERSION_CONTRATO,
        "estado": entrada.get("estado") if entrada.get("estado") in ESTADOS else "error",
        "codigo_motivo": (entrada.get("codigo_motivo") if entrada.get("codigo_motivo") in MOTIVOS else "manual"),
        "codigo_error": (entrada.get("codigo_error") if entrada.get("codigo_error") in ERRORES else None),
        "veredicto": entrada.get("veredicto"),
        "motor": entrada.get("motor"),
        "contexto": entrada.get("contexto"),
        "memoria_gib": entrada.get("memoria_gib"),
        "anterior": entrada.get("anterior"),
        "intentado": entrada.get("intentado"),
        "idempotente": idempotente,
        "idempotencia_guardada": entrada.get("idempotencia_guardada", True),
        "override_cambio": bool(entrada.get("override_cambio", False)),
    }


# ── Candidatos: qué otros motores pueden servir este modelo ahora ────────────────────────────────────────────


def _registrado(motor: str) -> bool:
    if str(motor).lower() in _MOTORES_EXTERNOS:
        return True
    try:
        return motores.resolver(motor) in motores.registro()
    except Exception:  # noqa: BLE001
        return False


def _bloqueado(motor: str) -> bool:
    """El registro puede bloquear un motor aunque su fila de modelo no lo repita."""
    try:
        return bool(motores.bloqueo_vigente(motor))
    except Exception:  # noqa: BLE001
        return False


def _veto_activo(motor: str) -> str | None:
    """Versión activa vetada (CVE o fallo), leída del veto actual o de `motores-malos.json`.

    Solo lee: este flujo no instala, no actualiza ni cambia el pin; si la versión está vetada, el motor no
    puede ser candidato. Con la API de vetos presente, su lectura manda y falla cerrada: si no se puede saber
    qué está vetado, el motor no arranca.
    """
    try:
        version = motores.version_instalada(motor)
    except Exception:  # noqa: BLE001 — sin versión fiable no se arranca un motor que podría estar vetado
        return "desconocida"
    if not version:
        return None
    ident = motores.resolver(motor)
    vetos = getattr(motores, "vetos", None)
    if callable(vetos):
        # El filtro decide con identidad compuesta (`c-8db7003+t2.15`): `vetos()` solo devuelve las
        # claves base, así que preguntar por pertenencia dejaría pasar una identidad que aún lleva el
        # paquete vetado (`c-8db7003+t2.8`). Se usa su predicado real sobre la versión ya medida; si no
        # está, la pertenencia; si algo falla, cerrado.
        decide = getattr(motores, "_vetada", None)
        malas = getattr(motores, "versiones_malas", None)
        if callable(decide) and callable(malas):
            try:
                return version if decide(version, malas(ident), ident) else None
            except Exception:  # noqa: BLE001 — VetosIlegibles: sin vetos fiables no hay candidato
                return version
        try:
            datos = vetos(ident) or {}
        except Exception:  # noqa: BLE001 — U7 falla cerrado: sin vetos fiables no hay candidato
            return version
        return version if isinstance(datos, dict) and (version in datos or f"v{version}" in datos) else None
    nombres = set()
    try:
        malos = (util.leer_json(getattr(motores, "MALOS", ""), {}) or {}).get(ident, [])
    except Exception:  # noqa: BLE001
        malos = []
    if isinstance(malos, list):
        for item in malos:
            if isinstance(item, str):
                nombres.add(item)
            elif isinstance(item, dict):
                nombres.add(str(item.get("version") or ""))
    return version if {version, f"v{version}"} & nombres else None


def _cves(motor: str, version: str | None = None) -> list[str]:
    """Los CVE de un veto por CVE que afecta a este motor, legibles y sin vacíos.

    Se buscan primero en el veto de seguridad de la versión activa y, si no los aporta, en los datos
    CVE del bloqueo del registro. Vacío si ninguno los tiene: entonces se conserva el motivo de
    bloqueo o veto de siempre.
    """
    try:
        ident = motores.resolver(motor)
    except Exception:  # noqa: BLE001 — sin identidad fiable no se nombran CVE
        return []
    if version:
        decide_cve = getattr(motores, "_veto_cve", None)
        if callable(decide_cve):
            try:
                crudos = (decide_cve(ident, version) or {}).get("cve")
                if isinstance(crudos, list):
                    cves = [cve for cve in crudos if isinstance(cve, str) and cve.strip()]
                    if cves:
                        return cves
            except Exception:  # noqa: BLE001 — sin veto fiable se siguen con los datos del registro
                pass
    try:
        bloqueo = (motores.registro().get(ident) or {}).get("bloqueo")
        crudos = bloqueo.get("cves") if isinstance(bloqueo, dict) else None
        if isinstance(crudos, list):
            cves = [cve for cve in crudos if isinstance(cve, str) and cve.strip()]
            if cves:
                return cves
    except Exception:  # noqa: BLE001 — sin registro fiable no se nombran CVE
        pass
    return []


def _motivo_bloqueo_o_veto(motor: str) -> str | None:
    """El motivo por el que el registro o el veto impiden este motor; None si no lo impiden.

    Único punto que decide el motivo a partir del registro y del veto: el motor se descarta igual que
    antes (bloqueado en el registro o con la versión vetada) y solo cambia el motivo. Cuando el bloqueo
    procede de un veto por CVE, el motivo nombra el veto y los CVE; un bloqueo de otro origen conserva
    su texto.
    """
    bloqueado = _bloqueado(motor)
    vetada = _veto_activo(motor)
    if not bloqueado and not vetada:
        return None
    if bloqueado:
        cves = _cves(motor)
        if not cves:
            return "el motor está bloqueado en el registro"
        if vetada:
            return f"la versión {vetada} está vetada por seguridad ({', '.join(cves)})"
        return f"el motor está vetado por seguridad ({', '.join(cves)})"
    cves = _cves(motor, vetada)
    if cves:
        return f"la versión {vetada} está vetada por seguridad ({', '.join(cves)})"
    return f"la versión {vetada} está vetada"


def _disponible(motor: str, sub: dict) -> str | None:
    """Motivo por el que el motor no está disponible, o None si lo está.

    El binario declarado en la entrada manda; si no, el del registro. Un binario relativo solo se resuelve
    por PATH si el motor está en el registro (Ollama), nunca por coincidencia de nombre.
    """
    if motor.lower() in _MOTORES_EXTERNOS:
        try:
            from . import lmstudio

            if not lmstudio.instalado():
                return "LM Studio no está instalado en este Mac"
            # Entra como candidato medible cuando está detectado y su servidor
            # responde; sin servidor no puede servir nada.
            estado_servidor = str((lmstudio.estado() or {}).get("estado") or "")
            if estado_servidor in ("en marcha", "sin modelos"):
                return None
            return "LM Studio está instalado, pero su servidor no responde"
        except Exception:  # noqa: BLE001 — la detección externa no rompe la elección
            return "no se pudo comprobar LM Studio"
    registro = motores.registro().get(motores.resolver(motor)) or {}
    declarado = str(sub.get("binario") or registro.get("binario") or "").strip()
    if declarado:
        ruta = motores.ruta_registro(declarado)
        if os.path.isabs(ruta):
            estado, real = almacenamiento_config.estado_ruta(ruta)
            if estado == almacenamiento_config.INACCESIBLE:
                return f"el programa de {nombre_motor(motor)} está en un almacenamiento que no responde"
            if estado == almacenamiento_config.EXISTE and real and rutas.permiso_ruta(real, os.X_OK, archivo=True) == rutas.SI:
                return None
            return f"el programa de {nombre_motor(motor)} no está instalado"
        if not shutil.which(declarado):
            return f"el programa de {nombre_motor(motor)} no está instalado"
        return None
    try:
        if motores.instalado(motor):
            return None
    except Exception:  # noqa: BLE001
        pass
    return f"{nombre_motor(motor)} no está instalado"


def _tamano_gib(ruta: str) -> float | None:
    """Peso en GiB de un archivo de pesos o de una carpeta con .gguf/.safetensors (0 si no hay ninguno)."""
    try:
        if os.path.isfile(ruta):
            return round(os.path.getsize(ruta) / 1024**3, 1)
        if os.path.isdir(ruta):
            total = 0
            for raiz, _carpetas, archivos in os.walk(ruta):
                for archivo in archivos:
                    if archivo.lower().endswith((".gguf", ".safetensors")):
                        total += os.path.getsize(os.path.join(raiz, archivo))
            return round(total / 1024**3, 1)
    except OSError:
        return None
    return None


def _pesos_de(sub: dict, spec: dict) -> tuple[float | None, str | None]:
    """(GiB, motivo) del candidato. Manda el MAYOR entre lo declarado y lo medido en su ruta real."""
    declarado = _numero(sub.get("pesos_gib") or spec.get("pesos_gib"))
    declaradas = [
        os.path.expanduser(str(v)) for v in (sub.get("ruta"), sub.get("pesos")) if isinstance(v, str) and v.strip()
    ]
    if not declaradas:
        return (declarado or None), (None if declarado else "no sé cuánto ocupa este motor")
    for ruta in declaradas:
        estado, real = almacenamiento_config.estado_ruta(ruta)
        if estado == almacenamiento_config.INACCESIBLE:
            return None, (
                f"los pesos están en un almacenamiento que no responde ({almacenamiento_config.nombre_visible('en')})"
            )
        if estado == almacenamiento_config.EXISTE and real:
            medido = _tamano_gib(real) or 0
            peso = max(declarado, medido) if (declarado and medido) else (declarado or medido)
            return (peso or None), (None if peso else "no sé cuánto ocupa este motor")
    return None, "los pesos no están en el disco"


def _contexto_max(sub: dict, spec: dict) -> int:
    """Contexto máximo declarado; si falta y hay GGUF accesible, el de su cabecera."""
    declarado = _entero(
        sub.get("contexto_max") or sub.get("contexto") or spec.get("contexto_max") or spec.get("contexto")
    )
    if declarado:
        return declarado
    for clave in ("ruta", "pesos"):
        ruta = os.path.expanduser(str(sub.get(clave) or ""))
        if not ruta or not ruta.lower().endswith(".gguf"):
            continue
        estado, real = almacenamiento_config.estado_ruta(ruta)
        if estado != almacenamiento_config.EXISTE or not real:
            continue
        try:
            from . import gguf_cabecera

            with open(real, "rb") as f:
                cabecera = gguf_cabecera.analizar(f.read(gguf_cabecera.MAX_CABECERA))
            return _entero((cabecera or {}).get("contexto_maximo"))
        except (OSError, ValueError):
            return 0
    return 0


def _contexto_que_cabe_ahora(
    pesos: float, kv: float, ctx_modelo: int, perfil: dict, wired_actual: float | None
) -> int | None:
    """El mayor contexto de la escalera que cabe con la memoria wired de AHORA."""
    if not ctx_modelo or ctx_modelo <= 0:
        return None
    opciones = [c for c in ajuste.ESCALERA_CONTEXTO if c <= ctx_modelo] or [int(ctx_modelo)]
    if ctx_modelo <= ajuste.ESCALERA_CONTEXTO[-1] and int(ctx_modelo) not in opciones:
        opciones.append(int(ctx_modelo))
    for c in sorted(opciones, reverse=True):
        if ajuste.cabe_ahora(ajuste.memoria_gib(pesos, kv, c), wired_actual, perfil)[0]:
            return c
    return None


def _orden(fila: dict):
    return (
        0 if fila.get("cabe") else 1,
        0 if fila.get("probado") else 1,
        -_numero(fila.get("tok_s_medido")),
        _numero(fila.get("memoria_gib")) or float("inf"),
        str(fila.get("motor")),
    )


def candidatos(
    ident: str,
    spec: dict,
    perfil: dict,
    wired_base: float | None = None,
    wired_actual: float | None = None,
    *,
    contexto: int | None = None,
    excluir: set[str] | None = None,
) -> list[dict]:
    """Motores del registro que podrían servir `ident`, con su contexto, memoria y motivo de descarte.

    `excluir` añade motores a no elegir (el que acaba de fallar). `wired_base` se acepta por contrato,
    pero no se usa: el encaje se decide con el wired ACTUAL, que es el que dice si cabe ahora. Sin
    medición de la memoria no se elige ninguno: arrancar a ciegas es lo que provoca los cuelgues.
    """
    del wired_base  # El encaje es con el wired actual; no esperar que este parámetro cambie nada
    spec = spec if isinstance(spec, dict) else {}
    perfil = perfil if isinstance(perfil, dict) else hardware.perfil()
    actual = str(spec.get("motor_elegido") or spec.get("motor") or "")
    excluidos = {actual, *[str(m) for m in (excluir or ()) if m]}
    ctx_actual = _entero(contexto or spec.get("contexto") or spec.get("contexto_max"))
    techo = _numero(perfil.get("techo_wired_gib"))
    techo_actual = _numero(perfil.get("techo_wired_actual_gib"))
    if wired_actual is None:
        ciego = "no se puede medir la memoria del Mac ahora mismo: no se cambia de motor a ciegas"
    elif techo_actual and float(wired_actual) > techo_actual:
        ciego = (
            f"la memoria del sistema ya está en {cantidades.memoria(wired_actual)} y el límite es "
            f"{cantidades.cifra(techo_actual)}: arrancar otro motor ahora podría colgar el Mac"
        )
    else:
        ciego = None
    salida = []
    for motor in comparativa_motores.motores_candidatos(spec, existe=lambda _ruta: True, bloqueados=True):
        if motor in excluidos:
            continue
        sub = dict((spec.get("motores") or {}).get(motor) or {})
        fila = {
            "motor": motor,
            "contexto": 0,
            "memoria_gib": None,
            "cabe": False,
            "motivo_descarte": None,
            "tok_s_medido": _numero(sub.get("tok_s_medido") or spec.get("tok_s_medido")),
            "techo_gib": techo or None,
            "pesos_gib": None,
            "contexto_menor": False,
            "probado": evidencia_motores.estado(ident, spec, motor, evidencia_motores.TEXTO)["estado"]
            == evidencia_motores.PROBADA,
        }
        if not _registrado(motor):
            fila["motivo_descarte"] = "el motor no está en el registro de Brida"
            salida.append(fila)
            continue
        motivo = _motivo_bloqueo_o_veto(motor)
        if motivo:
            fila["motivo_descarte"] = motivo
            salida.append(fila)
            continue
        if not comparativa_motores.motor_corresponde(spec, motor):
            fila["motivo_descarte"] = "no es de la misma modalidad que el modelo"
            salida.append(fila)
            continue
        if not prueba_vision.elegible(ident, spec, motor):
            fila["motivo_descarte"] = prueba_vision.motivo(motor, prueba_vision.resultado(ident, spec, motor))
            salida.append(fila)
            continue
        motivo = _disponible(motor, sub) or evidencia_motores.motivo_descarte(ident, spec, motor)
        if motivo:
            fila["motivo_descarte"] = motivo
            salida.append(fila)
            continue
        pesos, motivo = _pesos_de(sub, spec)
        if not pesos or motivo:
            fila["motivo_descarte"] = motivo or "no sé cuánto ocupa este motor"
            salida.append(fila)
            continue
        kv = _numero(sub.get("kv_kib_por_token") or spec.get("kv_kib_por_token"))
        if kv <= 0:
            fila["motivo_descarte"] = "no se puede calcular cuánta memoria necesita este motor"
            salida.append(fila)
            continue
        fila["pesos_gib"] = pesos
        if ciego:
            fila["motivo_descarte"] = ciego
            salida.append(fila)
            continue
        ctx_modelo = _contexto_max(sub, spec) or ctx_actual
        # Nunca se pide al candidato más contexto del que admite.
        ctx = min(ctx_actual, ctx_modelo) if (ctx_actual and ctx_modelo) else (ctx_actual or ctx_modelo or 32768)
        memoria = ajuste.memoria_gib(pesos, kv, ctx)
        cabe, motivo = ajuste.cabe_ahora(memoria, wired_actual, perfil)
        if cabe:
            fila.update(contexto=ctx, memoria_gib=round(memoria, 2), cabe=True)
            salida.append(fila)
            continue
        menor = _contexto_que_cabe_ahora(pesos, kv, ctx_modelo, perfil, wired_actual)
        memoria_menor = ajuste.memoria_gib(pesos, kv, menor) if menor else None
        if menor and memoria_menor is not None:
            fila.update(contexto=menor, memoria_gib=round(memoria_menor, 2), cabe=True, contexto_menor=menor < ctx)
        else:
            fila.update(memoria_gib=round(memoria, 2), motivo_descarte=motivo or "no cabe ni con el contexto mínimo")
        salida.append(fila)
    salida.sort(key=_orden)
    return salida


def seleccionar_candidato(
    ident: str,
    spec: dict,
    perfil: dict,
    wired_base: float | None = None,
    wired_actual: float | None = None,
    *,
    contexto: int | None = None,
    excluir: set[str] | None = None,
) -> dict | None:
    """Elige el primer candidato que cabe con el mismo filtro usado por carga y vigilante."""
    return next((fila for fila in candidatos(
        ident, spec, perfil, wired_base, wired_actual, contexto=contexto, excluir=excluir
    ) if fila.get("cabe")), None)


def seleccionar_alternativa(ident: str, spec: dict, *, contexto: int | None = None) -> str | None:
    """Devuelve el motor que realmente elegiría una degradación ahora, o `None` si no puede."""
    vigente = spec if isinstance(spec, dict) else {}
    motor_actual = str(vigente.get("motor_elegido") or vigente.get("motor") or "").strip()
    if not motor_actual:
        return None
    estado = _leer_estado(suave=True)
    fallidos = _fallidos_de(ident, estado.get("fallidos") or {}, time.time())
    candidato = seleccionar_candidato(
        ident, vigente, hardware.perfil(), wired_actual=memoria_actual(), contexto=contexto,
        excluir={motor_actual, *fallidos})
    return str(candidato.get("motor")) if candidato else None


# ── Veredicto y degradación ──────────────────────────────────────────────────────────────────────────────────


def veredicto(ident: str, cand: dict, codigo_motivo: str) -> str:
    """Frase para el usuario desde el código de motivo: «Usé X a 128K porque el motor elegido no cabía en memoria; …»."""
    codigo = codigo_motivo if codigo_motivo in MOTIVOS else "manual"
    datos = {"motor": nombre_motor(cand.get("motor")), "contexto": max(1, _entero(cand.get("contexto")) // 1024),
             "causa": idioma.texto(f"motor_usado.{codigo}")}
    memoria, techo = _numero(cand.get("memoria_gib")), _numero(cand.get("techo_gib"))
    if memoria and techo:
        cifra = partial(cantidades.cifra, codigo=idioma.resolver())
        return idioma.texto("motor_usado_memoria", memoria=cifra(memoria), techo=cifra(techo), **datos)
    return idioma.texto("motor_usado", **datos)


def _resultado(
    estado: str,
    codigo_motivo: str,
    anterior: dict,
    *,
    motor=None,
    contexto=None,
    memoria=None,
    techo=None,
    intentado=None,
    codigo_error=None,
    idempotente=False,
    guardada=True,
) -> dict:
    if estado == "degradado":
        texto = veredicto(
            "",
            {
                "motor": motor,
                "contexto": contexto,
                "memoria_gib": memoria,
                "techo_gib": techo,
            },
            codigo_motivo,
        )
    elif estado == "sin_alternativa":
        texto = "No se cambió de motor: ningún otro motor del catálogo está disponible y cabe ahora."
    elif estado == "revertido":
        texto = (
            f"Se probó {nombre_motor((intentado or {}).get('motor'))} pero no respondió; se volvió a "
            f"{nombre_motor(anterior.get('motor'))}."
        )
    elif estado == "reversion_incompleta":
        texto = (
            f"Se probó {nombre_motor((intentado or {}).get('motor'))} pero no respondió y no se pudo "
            f"confirmar la vuelta a {nombre_motor(anterior.get('motor'))}."
        )
    elif estado == "pin-usuario":
        # el pin lo fijó el usuario; no se pisa. Se le avisa de la alternativa concreta y
        # decide él en Ajustes del modelo, no Brida.
        texto = (
            f"{nombre_motor(anterior.get('motor'))} no cabe o falla, y el motor lo elegiste tú, así que no "
            f"se ha cambiado. Se podría usar {nombre_motor(motor)}; cámbialo en Ajustes del modelo."
        )
    else:
        texto = f"No se pudo cambiar de motor: {ERROR_TEXTO.get(codigo_error, 'falló')}."
    return {
        "version_contrato": VERSION_CONTRATO,
        "estado": estado,
        "codigo_motivo": codigo_motivo,
        "codigo_error": codigo_error,
        "veredicto": texto,
        "motor": motor,
        "contexto": contexto,
        "memoria_gib": memoria,
        "anterior": anterior,
        "intentado": intentado,
        "idempotente": idempotente,
        "idempotencia_guardada": guardada,
    }


def _error(codigo: str, codigo_motivo: str, anterior: dict | None, *, idempotente=False) -> dict:
    anterior = anterior if isinstance(anterior, dict) else {"motor": None, "contexto": None}
    return _resultado(
        "error",
        codigo_motivo if codigo_motivo in MOTIVOS else "manual",
        anterior,
        motor=anterior.get("motor"),
        contexto=anterior.get("contexto"),
        codigo_error=codigo,
        idempotente=idempotente,
    )


def _spec_vigente(ident: str) -> dict:
    """Modelo del catálogo con los overrides que mandan (motor y contexto vigentes)."""
    catalogo = util.leer_json(rutas.CATALOGO, {}) or {}
    modelos = catalogo.get("modelos", catalogo) if isinstance(catalogo, dict) else {}
    spec = modelos.get(ident) if isinstance(modelos, dict) else None
    if not isinstance(spec, dict):
        return {}
    spec = dict(spec)
    overrides = util.leer_json(rutas.OVERRIDES, {}) or {}
    cambios = overrides.get(ident) if isinstance(overrides, dict) else None
    if isinstance(cambios, dict):
        for clave in ("motor_elegido", "motor", "contexto", "contexto_max"):
            if clave in cambios:
                spec[clave] = cambios[clave]
    return spec


def _origen_pin(ident: str) -> str:
    """Marca de origen del pin vigente del modelo: «usuario» o «auto».

    Un pin es un override con `motor_elegido`. Sin `motor_elegido` no hay pin de motor: el motor viene
    del catálogo y lo elige Brida, así que se trata como «auto» (degradable), aunque el override traiga
    cambios de contexto. Un override con `motor_elegido` SIN `origen_motor` se trata como «usuario»
    (es lo prudente, porque antes de existir la marca no se distingue de uno
    fijado a mano). `alta` y `asistente_reparacion` ya marcan «auto». """
    overrides = util.leer_json(rutas.OVERRIDES, {}) or {}
    entrada = overrides.get(ident) if isinstance(overrides, dict) else None
    if not isinstance(entrada, dict):
        return "auto"  # sin override no hay pin: el motor lo elige Brida.
    if "motor_elegido" not in entrada:
        return "auto"  # override sin motor_elegido (p. ej. solo contexto): no es pin de motor.
    origen = str(entrada.get("origen_motor") or "").strip()
    return origen if origen in ("usuario", "auto") else "usuario"  # pin heredado sin origen = usuario.


def _anterior(spec: dict, anterior: dict | None) -> dict:
    dado = anterior if isinstance(anterior, dict) else {}
    motor = str(dado.get("motor") or spec.get("motor_elegido") or spec.get("motor") or "")
    contexto = _entero(dado.get("contexto") or spec.get("contexto") or spec.get("contexto_max"))
    return {"motor": motor, "contexto": contexto}


def _perfil_valido(perfil: dict) -> bool:
    return (
        isinstance(perfil, dict)
        and isinstance(perfil.get("techo_wired_gib"), (int, float))
        and isinstance(perfil.get("techo_wired_actual_gib"), (int, float))
    )


def _parar_servicio(ident: str) -> None:
    """Libera el motor colgado con el puerto abierto: se mata el servicio antes de arrancar el nuevo."""
    spec = _spec_vigente(ident)
    servicio = str(spec.get("servicio") or "")
    if not servicio:
        return
    try:
        subprocess.run(["launchctl", "kill", "TERM", f"gui/{os.getuid()}/{servicio}"],
                       capture_output=True, timeout=10)
    except Exception:  # noqa: BLE001 — un fallo al parar no debe propagar
        pass


def _limpiar_cambio(ident: str, motivo: str) -> None:
    """Un aplicar cortado deja `cambios-motor.json` en «pendiente»; se marca interrumpido para no ignorarlo."""
    try:
        cambios = util.leer_json(comparativa_motores.CAMBIOS, {}) or {}
        entrada = cambios.get(ident) if isinstance(cambios, dict) else None
        if isinstance(entrada, dict) and entrada.get("estado") == "pendiente":
            entrada.update(estado="interrumpido", motivo=motivo[:200], fecha=time.time())
            util.guardar_json(comparativa_motores.CAMBIOS, cambios)
            comparativa_motores.auditar("fallback-cambio-interrumpido", modelo=ident, motivo=motivo[:200])
    except OSError:
        pass


def _hijo_aplicar(
    emisor, listo, ident: str, motor: str, contexto: int, anterior: dict, control, responder, avisar_fn
) -> None:
    """Hijo del plazo: se pone en su propia sesión para que el padre pueda cancelar TODOS sus procesos."""
    grupo = False
    try:
        try:
            os.setsid()  # sesión y grupo propios: `modelos-control` y sus nietos quedan dentro
            grupo = True
        except OSError:
            grupo = False
        try:
            listo.send(grupo)
        except Exception:  # noqa: BLE001
            pass
        try:
            listo.close()
        except Exception:  # noqa: BLE001
            pass
        try:
            resultado = comparativa_motores.aplicar(
                ident, motor, contexto, anterior, control=control, responder=responder, avisar_fn=avisar_fn,
                causa="relevo",
            )
        except BaseException as error:  # noqa: BLE001 — el hijo nunca deja al padre sin respuesta
            resultado = {"estado": "error", "codigo_error": type(error).__name__}
        try:
            emisor.send(resultado)
        except Exception:  # noqa: BLE001 — el padre pudo cerrar el tubo tras el plazo
            pass
    finally:
        for tubo in (emisor, listo):
            try:
                tubo.close()
            except Exception:  # noqa: BLE001
                pass


def _senalar_grupo(pid: int, senal: int) -> bool:
    """Señala al grupo `pid`; devuelve si el grupo existía. Un líder zombi da EPERM sin señalizar al resto."""
    try:
        os.killpg(pid, senal)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True  # el grupo existe (líder zombi o miembro ajeno); se reintenta tras recoger


def _cancelar_grupo(proceso, grupo: bool) -> None:
    """Termina el hijo y, si tiene sesión propia, todos sus descendientes; espera a que no quede ninguno.

    MacOS devuelve EPERM al señalar un grupo cuyo líder es zombi, así que se recoge al líder y se comprueba
    el grupo después: mientras quede un nieto vivo, el grupo existe y se remata con SIGKILL.
    """
    if grupo:
        _senalar_grupo(proceso.pid, signal.SIGTERM)
    else:
        proceso.terminate()
    proceso.join(2)
    if proceso.is_alive():
        if grupo:
            _senalar_grupo(proceso.pid, signal.SIGKILL)
        else:
            proceso.kill()
        proceso.join(2)
    if grupo and not proceso.is_alive():
        # líder recogido: si el grupo sigue existiendo es porque quedan descendientes
        if _senalar_grupo(proceso.pid, 0):
            _senalar_grupo(proceso.pid, signal.SIGKILL)


def _aplicar_con_plazo(
    ident: str, motor: str, contexto: int, anterior: dict, *, control, responder, avisar_fn, restante: float | None
) -> dict:
    """`comparativa.aplicar` con plazo propio; al vencer se cancela el grupo completo, no solo el hijo."""
    if restante is not None and restante <= 0:
        return {"estado": "timeout"}
    if restante is None:
        return comparativa_motores.aplicar(
            ident, motor, contexto, anterior, control=control, responder=responder, avisar_fn=avisar_fn,
            causa="relevo",
        )
    try:
        ctx = multiprocessing.get_context("fork")
    except (ValueError, AttributeError):
        return comparativa_motores.aplicar(
            ident, motor, contexto, anterior, control=control, responder=responder, avisar_fn=avisar_fn,
            causa="relevo",
        )
    receptor, emisor = ctx.Pipe(duplex=False)
    aviso_r, aviso_w = ctx.Pipe(duplex=False)
    proceso = ctx.Process(
        target=_hijo_aplicar,
        daemon=True,
        args=(emisor, aviso_w, ident, motor, contexto, anterior, control, responder, avisar_fn),
    )
    inicio = time.monotonic()
    proceso.start()
    emisor.close()
    aviso_w.close()
    grupo = False
    try:
        if aviso_r.poll(max(0.05, min(2.0, restante))):
            try:
                grupo = aviso_r.recv() is True
            except EOFError:
                grupo = False
        queda = max(0.0, restante - (time.monotonic() - inicio))
        if queda > 0 and receptor.poll(queda):
            try:
                resultado = receptor.recv()
            except EOFError:
                return {"estado": "error", "codigo_error": "hijo_sin_resultado"}
            return (
                resultado if isinstance(resultado, dict) else {"estado": "error", "codigo_error": "hijo_sin_resultado"}
            )
        _cancelar_grupo(proceso, grupo)
        _limpiar_cambio(ident, "el plazo de la degradación agotó el cambio de motor")
        return {"estado": "timeout"}
    finally:
        receptor.close()
        aviso_r.close()
        try:
            proceso.join(0.3)  # deja terminar al hijo que ya entregó su resultado
        except Exception:  # noqa: BLE001
            pass
        if proceso.is_alive():
            _cancelar_grupo(proceso, grupo)


def degradar(
    ident: str,
    codigo_motivo: str,
    *,
    anterior: dict | None = None,
    control=None,
    responder=None,
    avisar_fn=None,
    spec: dict | None = None,
    perfil: dict | None = None,
    wired_base: float | None = None,
    wired_actual: float | None = None,
    contexto: int | None = None,
    plazo_s: float = PLAZO_S,
    ahora: float | None = None,
    parar_fn=None,
) -> dict:
    """Cambia de motor y contexto si hace falta, con vuelta atrás, y devuelve un resultado tipado.

    Nunca lanza. `codigo_motivo` es uno de `MOTIVOS`; el texto sale de ese código. Idempotente por
    (modelo, motor de origen y código) durante una hora para `degradado`, y antes para los estados sin
    cambio si cambia la medición. `plazo_s` (120 s por omisión) acota el conjunto; 0 lo desactiva.
    """
    inicio = time.monotonic()
    instante = time.time() if ahora is None else float(ahora)
    ident = str(ident or "").strip()
    codigo_motivo = str(codigo_motivo or "").strip()
    if not ident:
        return _error("ident_invalido", codigo_motivo, None)
    if codigo_motivo not in MOTIVOS:
        return _error("motivo_desconocido", codigo_motivo, None)

    spec = spec if isinstance(spec, dict) and spec else _spec_vigente(ident)
    if not spec:
        return _error("sin_modelo", codigo_motivo, None)
    anterior = _anterior(spec, anterior)
    if not anterior["motor"]:
        return _error("sin_anterior", codigo_motivo, anterior)
    perfil = perfil if isinstance(perfil, dict) else hardware.perfil()
    if not _perfil_valido(perfil):
        return _error("perfil_incompleto", codigo_motivo, anterior)
    # Si el modelo está ocupado sirviendo una petición, no se degrada: está vivo.
    salud = comparativa_motores._salud(ident)
    if salud.get("ok") and (salud.get("en_vuelo") or 0):
        return _error("ocupado", codigo_motivo, anterior)
    wired = memoria_actual() if wired_actual is None else wired_actual
    wired = None if wired is None else round(float(wired), 1)
    plazo = max(0.0, _numero(plazo_s if plazo_s is not None else PLAZO_S))
    clave = _clave(ident, anterior["motor"], codigo_motivo)
    excluir_extra: set[str] = set()

    try:
        with _cerrojo():
            try:
                guardado = _leer_estado()
            except _EstadoInvalido:
                return _error("estado_invalido", codigo_motivo, anterior)
            previo = guardado["degradaciones"].get(clave)
            if isinstance(previo, dict) and _vigente(previo, instante, wired, plazo):
                if previo.get("estado") == "en_curso":
                    comparativa_motores.auditar(
                        "fallback-ya-en-curso", modelo=ident, motivo=codigo_motivo, origen=anterior["motor"]
                    )
                    return _error("ya_en_curso", codigo_motivo, anterior, idempotente=True)
                comparativa_motores.auditar(
                    "fallback-idempotente", modelo=ident, motivo=codigo_motivo, estado=previo.get("estado")
                )
                return _publico(previo, idempotente=True)
            # Tope de degradaciones por modelo y ventana; al superarlo no se aplica nada.
            fallidos = guardado.get("fallidos")
            if not isinstance(fallidos, dict):
                fallidos = {}
                guardado["fallidos"] = fallidos
            _podar_fallidos(fallidos, instante)
            excluir_extra = _fallidos_de(ident, fallidos, instante)
            # El tope cuenta degradaciones del modelo en la ventana (no motores fallidos), de modo que
            # tiene efecto con dos o tres motores.
            log = guardado.get("degradaciones_log")
            if not isinstance(log, dict):
                log = {}
                guardado["degradaciones_log"] = log
            if len(_log_ventana(log, ident, instante)) >= TOPE_DEGRADACIONES_POR_VENTANA:
                comparativa_motores.auditar(
                    "fallback-tope", modelo=ident, motivo=codigo_motivo, origen=anterior["motor"]
                )
                return _resultado("sin_alternativa", codigo_motivo, anterior, guardada=False)
            guardado["degradaciones"][clave] = {
                "estado": "en_curso",
                "codigo_motivo": codigo_motivo,
                "fecha": instante,
                "medicion": wired,
                "anterior": anterior,
            }
            _podar(guardado["degradaciones"], instante)
            reserva_guardada = _guardar_estado(guardado)
    except Exception:  # noqa: BLE001 — el contrato prohíbe propagar
        return _error("reserva", codigo_motivo, anterior)
    if not reserva_guardada:
        comparativa_motores.auditar(
            "fallback-reserva-fallida", modelo=ident, motivo=codigo_motivo, origen=anterior["motor"]
        )
        return {**_error("reserva", codigo_motivo, anterior), "idempotencia_guardada": False}
    comparativa_motores.auditar(
        "fallback-reserva", modelo=ident, motivo=codigo_motivo, origen=anterior["motor"], medicion=wired
    )

    resultado = None
    try:
        elegido = seleccionar_candidato(
            ident, spec, perfil, wired_base, wired, contexto=contexto,
            excluir={anterior["motor"], *excluir_extra},
        )
        restante = None if plazo <= 0 else plazo - (time.monotonic() - inicio)
        if restante is not None and restante <= 0:
            resultado = _error("plazo", codigo_motivo, anterior)
        elif elegido is None:
            resultado = _resultado("sin_alternativa", codigo_motivo, anterior)
        else:
            # Un pin de usuario (o heredado sin marca, tratado como «usuario») no se pisa. La degradación
            # vale solo para esa carga: no se cambia el motor de forma persistente y se avisa al usuario
            # de la alternativa, que decide él.
            if _origen_pin(ident) != "auto":
                resultado = _resultado(
                    "pin-usuario", codigo_motivo, anterior,
                    motor=elegido["motor"], contexto=_entero(elegido.get("contexto")),
                    memoria=elegido.get("memoria_gib"), techo=elegido.get("techo_gib"),
                    intentado={"motor": elegido["motor"], "contexto": _entero(elegido.get("contexto")),
                               "memoria_gib": elegido.get("memoria_gib")},
                    guardada=False,
                )
                if avisar_fn:
                    avisar_fn(f"fallback:{ident}", resultado["veredicto"])
                comparativa_motores.auditar(
                    "fallback-pin-usuario", modelo=ident, motivo=codigo_motivo,
                    motor=elegido["motor"], anterior=anterior["motor"],
                )
            else:
                comparativa_motores.auditar(
                    "fallback-aplicando",
                    modelo=ident,
                    motivo=codigo_motivo,
                    motor=elegido["motor"],
                    contexto=elegido.get("contexto"),
                )
                # El motor que no arrancó puede seguir vivo. Cuando ya hay alternativa y el pin es «auto»,
                # se libera antes de arrancar el nuevo; un servicio que no responde también se libera.
                if codigo_motivo == "motor_no_arranca" or (
                        not salud.get("ok") and salud.get("motivo") == "el servicio no responde"):
                    (parar_fn if parar_fn is not None else _parar_servicio)(ident)
                cambio = _aplicar_con_plazo(
                    ident,
                    elegido["motor"],
                    _entero(elegido.get("contexto")),
                    anterior,
                    control=control,
                    responder=responder,
                    avisar_fn=avisar_fn,
                    restante=restante,
                )
                # Al aplicarse el cambio el motor que falló ya quedó liberado, así que la medición inicial
                # (hecha con ese motor todavía cargado) queda obsoleta. Se vuelve a medir aquí para que el
                # resultado, el estado guardado y la auditoría reflejen la memoria real tras liberar; si la
                # sonda falla se conserva la medición previa (el contrato prohíbe propagar excepciones).
                try:
                    _medida_post = memoria_actual()
                except Exception:  # noqa: BLE001
                    _medida_post = None
                if _medida_post is not None:
                    wired = round(float(_medida_post), 1)
                if not isinstance(cambio, dict):
                    cambio = {"estado": "error", "codigo_error": "hijo_sin_resultado"}
                intentado = {
                    "motor": elegido["motor"],
                    "contexto": _entero(elegido.get("contexto")),
                    "memoria_gib": elegido.get("memoria_gib"),
                }
                if cambio.get("estado") == "aplicado":
                    resultado = _resultado(
                        "degradado",
                        codigo_motivo,
                        anterior,
                        motor=elegido["motor"],
                        contexto=_entero(elegido.get("contexto")),
                        memoria=elegido.get("memoria_gib"),
                        techo=elegido.get("techo_gib"),
                        intentado=intentado,
                    )
                elif cambio.get("estado") == "sin_cambio":
                    # El compare-and-swap o el pin de usuario rechazaron el cambio; no se aplicó nada.
                    _limpiar_cambio(ident, "el cambio de motor fue rechazado; no se aplicó nada")
                    resultado = _resultado("sin_alternativa", codigo_motivo, anterior, guardada=False)
                elif cambio.get("estado") == "timeout":
                    _limpiar_cambio(ident, "el plazo de la degradación agotó el cambio de motor")
                    # La degradación es una transacción; si no quedó verificada se revierte con CAS. Si
                    # el CAS de vuelta falla (el usuario cambió algo entretanto), manda el usuario.
                    rev = comparativa_motores.revertir(
                        ident, anterior, "el cambio de motor agotó el plazo")
                    resultado = _error("plazo", codigo_motivo, anterior)
                    resultado["override_cambio"] = not rev.get("ok", False)
                elif cambio.get("estado") == "revertido" and cambio.get("ok") is True:
                    resultado = _resultado(
                        "revertido",
                        codigo_motivo,
                        anterior,
                        motor=anterior["motor"],
                        contexto=anterior["contexto"],
                        intentado=intentado,
                    )
                elif cambio.get("estado") == "revertido":
                    _limpiar_cambio(ident, "la vuelta al motor anterior no se pudo confirmar")
                    resultado = _resultado(
                        "reversion_incompleta", codigo_motivo, anterior, motor=None, contexto=None, intentado=intentado
                    )
                else:
                    _limpiar_cambio(ident, "el cambio de motor no terminó")
                    rev = comparativa_motores.revertir(
                        ident, anterior, "el cambio de motor no terminó")
                    resultado = _error("aplicar", codigo_motivo, anterior)
                    resultado["override_cambio"] = not rev.get("ok", False)
    except Exception as error:  # noqa: BLE001 — el contrato prohíbe propagar
        _limpiar_cambio(ident, f"excepción al degradar ({type(error).__name__})")
        try:
            rev = comparativa_motores.revertir(ident, anterior, "excepción al degradar")
            resultado = _error("aplicar_excepcion", codigo_motivo, anterior)
            resultado["override_cambio"] = not rev.get("ok", False)
        except Exception:  # noqa: BLE001 — una vuelta fallida no tapa el error original
            resultado = _error("aplicar_excepcion", codigo_motivo, anterior)
    if not isinstance(resultado, dict):
        resultado = _error("aplicar_excepcion", codigo_motivo, anterior)

    anotada = False
    try:
        with _cerrojo():
            try:
                final = _leer_estado()
            except _EstadoInvalido:
                final = _vacio()
            if resultado["estado"] == "error":
                final["degradaciones"].pop(clave, None)  # un error no bloquea el reintento
                # Los intentos con error cuentan para un tope propio por modelo y hora; agotado, el
                # servicio se para y se avisa. Nunca queda un ciclo sin límite.
                errores = final.get("errores")
                if not isinstance(errores, dict):
                    errores = {}
                    final["errores"] = errores
                if resultado.get("codigo_error") not in ("ya_en_curso", "estado_invalido"):
                    ventana = _errores_ventana(errores, ident, instante)
                    ventana.append(instante)
                    if len(ventana) >= TOPE_ERRORES_POR_HORA:
                        resultado["tope_errores"] = True
                else:
                    _errores_ventana(errores, ident, instante)
            else:
                final["degradaciones"][clave] = {**resultado, "fecha": instante, "medicion": wired}
                # El motor que falló queda recordado para no volver a él en esta ventana.
                if resultado["estado"] == "degradado":
                    resultado["override_cambio"] = True
                if (
                    resultado["estado"] == "degradado"
                    and codigo_motivo != "manual"
                    and anterior.get("motor")
                ):
                    fallidos = final.get("fallidos")
                    if not isinstance(fallidos, dict):
                        fallidos = {}
                        final["fallidos"] = fallidos
                    _podar_fallidos(fallidos, instante)
                    seccion = fallidos.get(ident)
                    if not isinstance(seccion, dict):
                        seccion = {}
                        fallidos[ident] = seccion
                    seccion[anterior["motor"]] = instante
                    # Se cuenta la degradación para el tope por modelo y ventana.
                    log = final.get("degradaciones_log")
                    if not isinstance(log, dict):
                        log = {}
                        final["degradaciones_log"] = log
                    _log_ventana(log, ident, instante)
                    log[ident].append(instante)
            _podar(final["degradaciones"], instante)
            anotada = _guardar_estado(final)
    except Exception:  # noqa: BLE001
        anotada = False
    resultado["idempotencia_guardada"] = bool(reserva_guardada and anotada)
    comparativa_motores.auditar(
        "fallback-" + resultado["estado"].replace("_", "-"),
        modelo=ident,
        motivo=codigo_motivo,
        estado=resultado["estado"],
        codigo_error=resultado.get("codigo_error"),
        motor=resultado.get("motor"),
        contexto=resultado.get("contexto"),
        anterior=anterior,
        medicion=wired,
        idempotencia_guardada=resultado["idempotencia_guardada"],
    )
    return resultado
