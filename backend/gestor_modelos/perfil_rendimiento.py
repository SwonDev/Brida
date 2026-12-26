"""Perfiles de rendimiento: Económico, Equilibrado y Máximo.

Un perfil fija dos cosas:

- la memoria que se deja a las apps, que descuentan las estimaciones y el reparto (`memoria.margen_sistema_gib`);
- un plan por modelo de contexto, concurrencia y motor preferido, calculado con la RAM y con las
  velocidades medidas (`evidencia_motores`). Ese plan se muestra con su memoria prevista antes
  de aplicar y `mcode-servidor` lo usa al arrancar cada modelo.

El plan es de cada modelo por separado; lo que comparten los que están cargados a la vez lo reparte
`convivencia` con el mismo presupuesto (`memoria.presupuesto_gib`).

Reglas:

- Un valor fijado en el modelo (clave presente en su entrada de `overrides.json`) nunca se propone ni se cambia. El plan lo
  marca y dice quién lo puso (`origen_de`): la persona, Brida o no se sabe.
- Aplicar guarda el estado anterior tal cual y revertir lo restaura exacto, un paso por aplicación. Si
  no queda ningún paso guardado, revertir se rechaza con un motivo y no toca el perfil activo.
  Equilibrado son los valores de siempre: la reserva normal y sin cambios por modelo.
- Solo compite un motor medido con su programa y los pesos de ahora, y que no pierda la visión. Si no hay ninguno, se
  conserva el actual y se dice «sin medida».
- El contexto no tiene tope fijo: es el máximo que cabe en el presupuesto del perfil y no pasa del
  `contexto_max` del modelo. Al ajustar, primero se quitan peticiones extra y después se recorta el contexto.
- Un motor con tope propio de memoria ocupa como mucho ese tope. En Splash (`max_memoria`) las peticiones lo
  comparten; en oMLX (`guardia_gb`) cada una ocupa lo suyo y no se añade ninguna que no quepa dentro. Si el tope pasa
  del presupuesto, Económico y Máximo lo bajan hasta él; Equilibrado no cambia nada.
- La caché KV: el plan incluye el tipo de caché KV (f16, q8_0, q4_0) cuando el motor lo admite. La memoria
  prevista lo refleja (q8 ≈ mitad que f16, q4_0 ≈ mitad de q8_0) y, por eso, el contexto máximo que cabe
  aumenta. Equilibrado sigue en f16. Lo que el usuario fijó a mano en `overrides.json` (clave `cache_type_k`)
  siempre prevalece.
"""
from __future__ import annotations

import math
import os
import time

from . import evidencia_motores, hardware, memoria, prueba_vision, rutas, util

PERFILES = ("economico", "equilibrado", "maximo")
PREDETERMINADO = "equilibrado"
NOMBRES = {"economico": "Económico", "equilibrado": "Equilibrado", "maximo": "Máximo"}
# Cuánto más (o menos) que los 8 GiB de memoria.py deja cada perfil a las apps. Económico, 16; Máximo, 4: menos ya haría
# que macOS comprimiera las apps abiertas al llenarse los modelos.
RESERVA_EXTRA_GIB = {"economico": 8.0, "equilibrado": 0.0, "maximo": -4.0}
# Cada perfil tiene su presupuesto de memoria (`memoria.presupuesto_gib`).
# El contexto no tiene tope fijo: es el máximo que cabe en ese presupuesto, sin pasar del `contexto_max`.
PETICIONES_MAXIMO = 4             # Máximo quiere cuatro peticiones simultáneas, o las que ya tenga el modelo
CONTEXTO_PASO = 1024              # el contexto propuesto es múltiplo de 1024 tokens
CONTEXTO_DEFECTO = 65536          # el que usa mcode-servidor cuando la spec no lo trae
CONTEXTO_MINIMO = 4096
CAMPOS_PLAN = ("contexto", "parallel_slots", "motor_elegido", "cache_type_k", "max_memoria", "guardia_gb")
# Delta mínimo de tok/s frente al motor actual para llamarlo mejora medida. Criterio propio, sin fuente.
UMBRAL_MEJORA_PCT = 5.0
KIB_POR_GIB = 1024 * 1024         # KiB por token × tokens / KIB_POR_GIB = GiB de caché KV
# ── Caché KV ──────────────────────────────────────────────────────────────── Tipos que el plan puede
# fijar, con el factor de bytes de caché KV por token frente a f16. q8_0 ≈ mitad que f16 (dato del usuario;
# en llama.cpp q8_0 es 8 bits por elemento frente a los 16 de f16). q4_0 se toma como mitad de q8_0
# (criterio propio, sin fuente).
KV_TIPOS = ("f16", "q8_0", "q4_0")
KV_FACTOR_KV = {"f16": 1.0, "q8_0": 0.5, "q4_0": 0.25}
# Motores que admiten caché KV cuantizada, según el --help del binario/servidor instalado:
# llama.cpp (`--cache-type-k`/`--cache-type-v`, con f32/f16/bf16/f8_e4m3/q8_0/q4_0/q4_1/iq4_nl/q5_0/q5_1;
# los que el plan fija: f16, q8_0, q4_0) y su fork de PrismML (misma familia de flags; humo lo comprueba);
# mlx-serve (`--kv-quant off|4|8`, affine group quant: q8_0→8, q4_0→4, f16 es el default `off`).
KV_ADMITEN = ("llamacpp", "llamacpp-prism", "mlx-serve")
# Por perfil: Económico guarda la mayor memoria con q4_0; Máximo conserva calidad y usa q8_0;
# Equilibrado sigue en f16 (sin fuente).
KV_POR_PERFIL = {"economico": "q4_0", "equilibrado": "f16", "maximo": "q8_0"}


def tipo_kv_plan(perfil: str, motor: str | None, *, pin: str | None = None,
                 declarado: str | None = None) -> str:
    """Tipo de caché KV que el plan aplicaría para `perfil` en `motor`.

    Precedencia: el lofijado a mano en overrides.json (`cache_type_k`) > el tipo declarado por el
    catálogo (el modelo y/o el motor elegido, calibrado en ese tipo) > el perfil. Equilibrado y los
    motores que no admiten caché KV cuantizada quedan en f16."""
    if isinstance(pin, str) and pin in KV_TIPOS:
        return pin
    if isinstance(declarado, str) and declarado in KV_TIPOS:
        return declarado
    if perfil == "equilibrado" or not motor or motor not in KV_ADMITEN:
        return "f16"
    return KV_POR_PERFIL[perfil]


def _kv_base_f16(est: dict, factor_declarado: float) -> float | None:
    """KV por token en base f16.

    El `kv_kib_por_token` del catálogo puede ya estar calibrado a un tipo concreto (p. ej. q8_0);
    se reescala a f16 para que el plan aplique el tipo del perfil sin duplicar la cuantización.
    """
    kv = _numero(est.get("kv_kib_por_token"))
    return kv / factor_declarado if kv is not None else None


def _memoria_plan(base_gib: float, kv_f16_kib: float, tipo: str, contexto: int, slots: int) -> float:
    """Memoria prevista del plan: el KV del tipo fijado, ya reescalado respecto a f16."""
    return base_gib + kv_f16_kib * KV_FACTOR_KV[tipo] * contexto * slots / KIB_POR_GIB

RUTA = None                       # sobrescribible en pruebas; None → estado de la app (aislado con GESTOR_PRUEBA)


def _ruta() -> str:
    return RUTA or rutas.estado("perfil-rendimiento.json")


def _numero(valor) -> float | None:
    return float(valor) if isinstance(valor, (int, float)) and not isinstance(valor, bool) else None


def _entero(valor, defecto: int) -> int:
    return int(valor) if isinstance(valor, int) and not isinstance(valor, bool) and valor > 0 else defecto


# ── Estado persistido ─────────────────────────────────────────────────────────────────────────────────────────
def _estado_crudo() -> dict | None:
    datos = util.leer_json(_ruta(), None)
    return datos if isinstance(datos, dict) and datos.get("perfil") in PERFILES else None


def _con_paso_guardado(datos) -> bool:
    """Hay un paso que deshacer solo si el estado actual guarda su «previo» (puede ser null: no había archivo)."""
    return isinstance(datos, dict) and "previo" in datos


def activo() -> str:
    crudo = _estado_crudo()
    return crudo["perfil"] if crudo else PREDETERMINADO


def previo_disponible() -> bool:
    """Verdadero solo si el estado guarda un paso que deshacer. Que el archivo exista no basta."""
    return _con_paso_guardado(util.leer_json(_ruta(), None))


def aplicar(perfil: str, *, ahora: float | None = None) -> dict:
    """Activa un perfil guardando el estado anterior exacto para poder deshacer ese paso."""
    if perfil not in PERFILES:
        raise ValueError(f"perfil desconocido: {perfil}")
    actual = util.leer_json(_ruta(), None)
    if isinstance(actual, dict) and actual.get("perfil") == perfil:
        return {"perfil": perfil, "previo_disponible": _con_paso_guardado(actual)}   # mismo perfil: no se apila
    nuevo = {"perfil": perfil, "cambiado": int(ahora if ahora is not None else time.time()),
             "previo": actual if isinstance(actual, dict) else None}
    util.guardar_json(_ruta(), nuevo, modo=0o600)
    return {"perfil": perfil, "previo_disponible": True}


def revertir() -> dict:
    """Deshace exactamente el último paso: restaura el estado anterior tal cual (o lo deja sin archivo).

    Sin un paso guardado se rechaza con un motivo. Nunca borra el perfil elegido por el usuario: el
    archivo solo se retira cuando el estado anterior era, literalmente, no tener archivo."""
    crudo = util.leer_json(_ruta(), None)
    if not _con_paso_guardado(crudo):
        raise ValueError("no hay un cambio de perfil que deshacer")
    previo = crudo["previo"]
    if previo is None:
        try:
            os.remove(_ruta())
        except FileNotFoundError:
            pass
    else:
        util.guardar_json(_ruta(), {k: v for k, v in previo.items() if k != "previo"}, modo=0o600)
    return {"perfil": activo(), "previo_disponible": False}


# ── Plan por modelo ───────────────────────────────────────────────────────────────────────────────────────────
def _memoria(base_gib: float, kv_kib: float, contexto: int, slots: int) -> float:
    """Memoria prevista exacta (GiB); solo se redondea al mostrarla."""
    return base_gib + kv_kib * contexto * slots / KIB_POR_GIB


def _peticiones_con_contexto_propio(spec: dict, motor: str | None, slots: int) -> int:
    """Por cuántas peticiones se multiplica el contexto con la configuración de ahora: una si lo comparten."""
    total = memoria.spec_total({**spec, "motor": motor, "contexto": 1, "parallel_slots": slots})
    return total["contexto"]


def _peticiones(perfil: str, slots_actual: int) -> int:
    return 1 if perfil == "economico" else max(slots_actual, PETICIONES_MAXIMO)


def _contexto_que_cabe(base_gib: float, kv_kib: float, slots: int, presupuesto: float, nativo: int) -> int:
    """Mayor contexto (múltiplo de CONTEXTO_PASO) cuya memoria cabe en el presupuesto, sin pasar del nativo."""
    libre_gib = max(presupuesto - base_gib, 0.0)
    maximo = int(libre_gib * KIB_POR_GIB / (kv_kib * slots)) // CONTEXTO_PASO * CONTEXTO_PASO
    return min(nativo, max(CONTEXTO_MINIMO, maximo))


def _medida_vigente(spec: dict):
    """tok/s medidos con el programa y los pesos de ahora. Un motor que perdería algo que hoy funciona no compite."""
    actual = spec.get("motor_elegido") or spec.get("motor")

    def medida(ident: str, motor: str) -> float | None:
        if motor != actual and evidencia_motores.motivo_bloqueo(ident, spec, motor):
            return None
        return evidencia_motores.tok_s(ident, spec, motor)
    return medida


def _motor(ident: str, spec: dict, perfil: str, fijados: set[str], medida) -> tuple[str | None, str]:
    actual = spec.get("motor_elegido") or spec.get("motor")
    if perfil != "maximo" or "motor_elegido" in fijados:
        return actual, "actual"
    motores = spec.get("motores")
    if isinstance(motores, dict):          # forma del catálogo: {motor: campos}
        candidatos = list(motores)
    elif isinstance(motores, list):
        candidatos = motores
    else:
        candidatos = [actual]
    medidos = {m: medida(ident, m) for m in candidatos if isinstance(m, str)
               and (m == actual or prueba_vision.elegible(ident, spec, m))}
    medidos = {m: v for m, v in medidos.items() if isinstance(v, (int, float)) and v > 0}
    if not medidos:
        return actual, "sin medida"
    mejor = max(medidos, key=medidos.get)
    return mejor, "medido"


def _factor_declarado(kv_declarado) -> float:
    return KV_FACTOR_KV.get(kv_declarado, 1.0) if isinstance(kv_declarado, str) else 1.0


def _motor_declarado_kv(spec: dict, motor: str | None) -> str | None:
    """El tipo de caché KV que declara el motor elegido (`motores.<motor>.cache_type_k`), o None."""
    motores = spec.get("motores")
    if not isinstance(motores, dict) or not motor:
        return None
    engine = motores.get(motor)
    return engine.get("cache_type_k") if isinstance(engine, dict) else None


def _topes(spec: dict, motor: str | None, ram_gib: float, presupuesto: float, perfil: str,
           fijados: set[str]) -> tuple[float | None, float | None, float | None]:
    """El tope propio del motor actual, el del catálogo para el motor del plan y el que tendrá con el plan, que no
    pasa del presupuesto salvo que esté fijado o el perfil sea Equilibrado, que arranca el modelo tal cual."""
    motores = spec.get("motores") if isinstance(spec.get("motores"), dict) else {}
    actual = memoria.tope_propio_gib({**spec, "motor": spec.get("motor_elegido") or spec.get("motor")}, ram_gib)
    propio = motores.get(motor) if isinstance(motores.get(motor), dict) else {}
    campo = memoria.CAMPO_TOPE.get(motor)
    fijo = {campo: spec[campo]} if campo in fijados and campo in spec else {}
    catalogo = tope = memoria.tope_propio_gib({**spec, **propio, **fijo, "motor": motor}, ram_gib)
    if perfil != PREDETERMINADO and tope is not None and tope > presupuesto and campo not in fijados:
        tope = float(math.floor(presupuesto))
    return actual, catalogo, tope


def plan_modelo(ident: str, spec: dict, perfil: str, *, ram_gib: float, fijados: set[str],
                medida=None, kv_declarado: str | None = None) -> dict:
    """Valores de un modelo con el perfil dado, su memoria prevista y si caben en el presupuesto.

    `kv_declarado` es el tipo que el catálogo declara para la calibración del KV (p. ej. q8_0). No se
    deriva de `spec` cuando la spec está fusionada con las claves fijadas a mano: el pin manual las
    pisa y el tipo declarado del catálogo se perdería. La declaración del motor elegido
    (`motores.<motor>.cache_type_k`) pisa la del modelo."""
    medida = medida or _medida_vigente(spec)
    nombre = str(spec.get("nombre") or ident)
    est = memoria.estimado(spec)
    base = _numero(est.get("base_gib"))
    motor, fuente = _motor(ident, spec, perfil, fijados, medida)
    pin_kv = spec.get("cache_type_k") if "cache_type_k" in fijados else None
    # La declaración del catálogo (motor elegido, luego el modelo) es de calibración: el token del
    # KV se declara en ese tipo. El pin lo fija el usuario; cuando la spec está fusionada, la deriva
    # de la clave que el catálogo declara a nivel de modelo (`kv_declarado`).
    engine_decl = _motor_declarado_kv(spec, motor)
    if kv_declarado is not None:
        declared = engine_decl or kv_declarado
    elif "cache_type_k" in fijados:
        declared = engine_decl
    else:
        declared = engine_decl or spec.get("cache_type_k")
    tipo_kv = tipo_kv_plan(perfil, motor, pin=pin_kv, declarado=declared)
    kv_f16 = _kv_base_f16(est, _factor_declarado(declared))
    contexto_actual = _entero(spec.get("contexto"), CONTEXTO_DEFECTO)
    slots_actual = _entero(spec.get("parallel_slots"), 1)
    presupuesto = memoria.presupuesto_gib(ram_gib, perfil)
    tope_actual, tope_catalogo, tope = _topes(spec, motor, ram_gib, presupuesto, perfil, fijados)
    fila = {"id": ident, "nombre": nombre, "fijado": sorted(fijados & set(CAMPOS_PLAN)),
            "contexto_actual": contexto_actual, "slots_actual": slots_actual,
            "motor_actual": spec.get("motor_elegido") or spec.get("motor"),
            "kv_tipo": tipo_kv, "kv_soportado": motor in KV_ADMITEN, "tope_gib": tope, "tope_catalogo_gib": tope_catalogo}
    if base is None or kv_f16 is None:
        return {**fila, "sin_dato": True, "contexto": contexto_actual, "slots": slots_actual,
                "motor": fila["motor_actual"], "motor_fuente": "actual", "memoria_gib": None,
                "memoria_actual_gib": None, "cabe": None, "tok_s_actual": None, "tok_s_plan": None,
                "delta_bench_pct": None, "mejora_bench": None}
    # KV por token del catálogo, tal cual lo usa la guardia (memoria.estimado): si el catálogo declara
    # su tipo (p. ej. q8_0), ya viene calibrado a ese tipo.
    kv_actual = kv_f16 * _factor_declarado(declared)
    actual_gib = _memoria(base, kv_actual, contexto_actual,
                          _peticiones_con_contexto_propio(spec, fila["motor_actual"], slots_actual))
    if perfil == "equilibrado":          # lo de siempre; si no cabe, `cabe` lo dice
        contexto, slots = contexto_actual, slots_actual
        memoria_gib = tope if tope is not None else actual_gib
        una = _memoria(base, kv_actual, contexto, 1)
    else:
        nativo = max(contexto_actual, _entero(spec.get("contexto_max"), contexto_actual))
        slots = slots_actual if "parallel_slots" in fijados else _peticiones(perfil, slots_actual)
        contexto = contexto_actual if "contexto" in fijados else nativo
        # Primero se quitan peticiones extra; el contexto baja solo si ni una petición cabe con el nativo. Las que
        # comparten el tope no piden más.
        limite = presupuesto if tope is None else tope
        comparten = tope is not None and motor not in memoria.TOPE_SIN_COMPARTIR
        minimas = min(slots, slots_actual) if tope is not None and tope == tope_catalogo else 1
        while (not comparten and slots > minimas and "parallel_slots" not in fijados
               and _memoria_plan(base, kv_f16, tipo_kv, contexto, slots) > limite):
            slots -= 1
        juntas = 1 if comparten else slots
        if "contexto" not in fijados and _memoria_plan(base, kv_f16, tipo_kv, contexto, juntas) > limite:
            cabe = _contexto_que_cabe(base, kv_f16 * KV_FACTOR_KV[tipo_kv], juntas, limite, nativo)
            contexto = cabe if tope is None else max(contexto_actual, cabe)   # el tope no recorta el que ya tiene
        memoria_gib = tope if tope is not None else _memoria_plan(base, kv_f16, tipo_kv, contexto, slots)
        una = _memoria_plan(base, kv_f16, tipo_kv, contexto, 1)
    delta = _delta_bench(ident, fila["motor_actual"], motor, medida)
    return {**fila, "sin_dato": False, "contexto": contexto, "slots": slots, "motor": motor,
            "motor_fuente": fuente, "memoria_gib": round(memoria_gib, 2),
            "memoria_actual_gib": round(tope_actual if tope_actual is not None else actual_gib, 2),
            "cabe": memoria_gib <= presupuesto and (tope is None or una <= tope), **delta}


def _delta_bench(ident: str, motor_actual, motor_plan, medida) -> dict:
    """Delta de tok/s del plan frente al motor actual, medido con el banco de pruebas. Sin medida en ambos lados, no
    hay delta."""
    if motor_plan == motor_actual:
        return {"tok_s_actual": None, "tok_s_plan": None, "delta_bench_pct": 0.0, "mejora_bench": False}
    actual = medida(ident, motor_actual) if motor_actual else None
    plan = medida(ident, motor_plan) if motor_plan else None
    if not (isinstance(actual, (int, float)) and actual > 0 and isinstance(plan, (int, float)) and plan > 0):
        return {"tok_s_actual": None, "tok_s_plan": None, "delta_bench_pct": None, "mejora_bench": None}
    delta = round((plan - actual) / actual * 100.0, 1)
    return {"tok_s_actual": round(float(actual), 1), "tok_s_plan": round(float(plan), 1),
            "delta_bench_pct": delta, "mejora_bench": delta >= UMBRAL_MEJORA_PCT}


PERSONA, BRIDA, SIN_SABER = "persona", "brida", "sin_saber"


def anotar_origen(propio: dict, campo: str, quien: str) -> None:
    """Deja dicho en la entrada de un modelo quién puso el valor que tiene ahora ese ajuste."""
    propio["origen_ajustes"] = {**(propio.get("origen_ajustes") or {}), campo: {"quien": quien, "valor": propio.get(campo)}}


def origen_de(propio: dict, campo: str) -> str:
    """Quién puso ese ajuste: la persona, Brida o no se sabe. Solo vale lo anotado para el valor de ahora: un programa o
    alguien pudo cambiarlo después en el archivo, y uno sin anotar no se le atribuye a nadie."""
    if campo == "motor_elegido" and propio.get("origen_motor") in ("usuario", "auto"):
        return PERSONA if propio["origen_motor"] == "usuario" else BRIDA
    anotado = (propio.get("origen_ajustes") or {}).get(campo)
    if isinstance(anotado, dict) and anotado.get("valor") == propio.get(campo) and anotado.get("quien") in (PERSONA, BRIDA):
        return anotado["quien"]
    return SIN_SABER


def _catalogo() -> dict:
    datos = util.leer_json(rutas.CATALOGO, {})
    return {k: v for k, v in (datos or {}).items() if isinstance(v, dict)} if isinstance(datos, dict) else {}


def _overrides() -> dict:
    datos = util.leer_json(rutas.OVERRIDES, {})
    return datos if isinstance(datos, dict) else {}


def valores_fijados(propio) -> dict:
    """Lo que está fijado de un modelo (su entrada de `overrides.json`) entre los campos del plan, lo pusiera quien lo
    pusiera (`origen_de`): Brida no lo cambia. El tope de
    memoria también cuenta si lo puso en el motor (`motores.splash.max_memoria`, `motores.omlx.guardia_gb`)."""
    propio = propio if isinstance(propio, dict) else {}
    valores = {c: v for c, v in propio.items() if c in CAMPOS_PLAN}
    motores = propio.get("motores")
    for campos in motores.values() if isinstance(motores, dict) else ():
        for campo in memoria.CAMPO_TOPE.values():
            if isinstance(campos, dict) and campos.get(campo):
                valores.setdefault(campo, campos[campo])
    return valores


@evidencia_motores.lectura_unica()
def informe(*, ram_gib: float | None = None, catalogo: dict | None = None, overrides: dict | None = None,
            medida=None) -> dict:
    """Los tres perfiles con su reserva, su presupuesto y el plan de cada modelo, y lo que ocupan juntos los que están
    cargados, lo que Brida ajustó por lo aprendido del uso y qué motor sirve cada modelo y por qué. No cambia nada."""
    from . import autoajuste, convivencia
    if ram_gib is None:
        ram_gib = float(hardware.perfil().get("ram_gib") or 0.0)
    catalogo = _catalogo() if catalogo is None else catalogo
    overrides = _overrides() if overrides is None else overrides
    cambios = util.leer_json(rutas.estado("cambios-motor.json"), {}) or {}
    perfiles = []
    for perfil in PERFILES:
        modelos = []
        for ident in sorted(catalogo):
            pin = valores_fijados(overrides.get(ident))
            fijados = set(pin)
            propio = overrides.get(ident) if isinstance(overrides.get(ident), dict) else {}
            plan = plan_modelo(ident, {**catalogo[ident], **pin}, perfil, ram_gib=ram_gib,
                               fijados=fijados, medida=medida, kv_declarado=catalogo[ident].get("cache_type_k"))
            modelos.append({**plan, "origen_fijado": {campo: origen_de(propio, campo) for campo in plan["fijado"]}})
        perfiles.append({
            "id": perfil, "nombre": NOMBRES[perfil], "reserva_extra_gib": RESERVA_EXTRA_GIB[perfil],
            # Lo que queda para macOS y las apps con los modelos llenos.
            "para_apps_gib": round(max(0.0, ram_gib - memoria.presupuesto_gib(ram_gib, perfil)), 1),
            "presupuesto_gib": round(memoria.presupuesto_gib(ram_gib, perfil), 1),
            "modelos": modelos,
        })
    en_uso = {m["id"]: m["motor"] for p in perfiles if p["id"] == activo() for m in p["modelos"]}
    motores = {}
    for ident in sorted(catalogo):
        if catalogo[ident].get("motores"):
            propio = overrides.get(ident) if isinstance(overrides.get(ident), dict) else {}
            motores[ident] = evidencia_motores.informe(ident, {**catalogo[ident], **valores_fijados(propio)},
                                                       propio=propio, cambio=cambios.get(ident), en_uso=en_uso.get(ident))
    return {"ram_gib": round(ram_gib, 1), "activo": activo(),
            "previo_disponible": previo_disponible(),
            "convivencia": convivencia.informe(ram_gib),
            "autoajuste": autoajuste.informe(),
            "motores": motores,
            "perfiles": perfiles}
