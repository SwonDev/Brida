"""La versión nueva de un motor de chat del registro no se activa si rinde peor que la activa.

Se suma al humo que exige `motores.instalar`, que anota la causa de un rechazo junto a la versión mala. El banco es
una celda corta de la comparativa de motores, con el mismo modelo en las dos versiones.
"""
from __future__ import annotations

import os
import shutil
import tempfile

from . import motores, rutas

CONTEXTO = 4096
DECODE_MINIMO = 0.95  # por debajo, la versión nueva empeora (el 5 % es ruido de medida)
TTFT_MAXIMO, TTFT_MARGEN_S = 1.25, 0.2


def medir(modelo: str, spec: dict, motor: str, binario: str, *, como_en_uso: bool = False) -> dict:
    """Una celda corta con ese binario. `como_en_uso` arranca con el contexto entero del modelo, que un motor puede
    rechazar, y con sus cachés aparte, para no vaciar las de la versión que está en uso."""
    from . import comparativa_motores, prueba_vision

    variantes = spec.get("motores") or {}
    # Una ficha de un solo motor lleva sus pesos fuera de `motores`.
    suyo = variantes.get(motor) or {c: spec[c] for c in prueba_vision.CAMPOS_PESOS if spec.get(c)}
    # `binario_forzado`: oMLX, Sushi y Rapid-MLX no leen `binario` y arrancarían la versión activa.
    propio = {**suyo, "binario": binario, "binario_forzado": binario}
    aparte = tempfile.mkdtemp(prefix=f"prueba-{motor}-", dir=rutas.ESTADO) if como_en_uso else None
    if aparte:
        propio["datos"] = aparte
    try:
        r = comparativa_motores.medir_motor(
            modelo, {**spec, "motores": {**variantes, motor: propio}}, motor, contextos=(CONTEXTO,),
            concurrencia=(), anotar_fn=lambda *a: None,
            contexto=int(suyo.get("contexto") or spec.get("contexto") or 0) or None if como_en_uso else None)
    except Exception as e:  # noqa: BLE001 — p. ej. el lanzador se niega porque hay algo cargado
        return {"ok": False, "aplazada": True, "motivo": str(e)[:200], "vision": None}
    finally:
        if aparte:
            shutil.rmtree(aparte, ignore_errors=True)
    celda = (r.get("celdas") or {}).get(f"decode@{CONTEXTO}") or {}
    ok = bool(r.get("estado") == "medido" and celda.get("ok") and celda.get("decode_tok_s")
              and str(celda.get("texto") or "").strip())
    return {"ok": ok, "aplazada": bool(r.get("ajeno")), "decode": celda.get("decode_tok_s"),
            "ttft": celda.get("ttft_s"), "vision": (r.get("vision") or {}).get("estado"),
            "motivo": r.get("motivo") or celda.get("error") or ("" if ok else "salida vacía o sin cifras")}


def veredicto(nueva: dict, activa: dict) -> tuple[str, str]:
    """(«ok» | «fallo» | «aplazada», motivo). Un fallo común a las dos versiones es del entorno, no de la nueva."""
    if nueva["aplazada"] or activa["aplazada"]:
        return "aplazada", nueva["motivo"] or activa["motivo"]
    if not nueva["ok"]:
        if activa["ok"]:
            return "fallo", f"la versión nueva no responde bien ({nueva['motivo']})"
        return "aplazada", f"ni la versión nueva ni la activa responden ({nueva['motivo']})"
    if not activa["ok"]:
        return "ok", "responde; la versión activa no respondió al banco"
    es = lambda cifra: str(cifra).replace(".", ",")  # noqa: E731 — la causa se enseña en la ficha
    if nueva["decode"] < activa["decode"] * DECODE_MINIMO:
        return "fallo", f"decodifica a {es(nueva['decode'])} tok/s frente a {es(activa['decode'])} de la activa"
    tn, ta = nueva.get("ttft"), activa.get("ttft")
    if tn and ta and tn > ta * TTFT_MAXIMO and tn - ta > TTFT_MARGEN_S:
        return "fallo", f"el primer token tarda {es(tn)} s frente a {es(ta)} s de la activa"
    return "ok", f"paridad: {es(nueva['decode'])} tok/s (activa {es(activa['decode'])})"


def _comparar(motor: str, nuevo: str, activo: str) -> tuple[str, str]:
    """Con el modelo más ligero que use el motor, el turno global de pruebas y la puerta de «nadie trabajando»."""
    import motores_prueba

    from . import humo_motores

    usan = [(i, s) for i, s in motores_prueba.modelos_con_motor(motor) if not s.get("bloqueo")]
    if not usan:
        return "ok", "sin modelo con el que comparar"

    def banco():
        libre, motivo = humo_motores._hay_sitio()
        if not libre:
            return "aplazada", motivo
        return veredicto(medir(*usan[0], motor, nuevo), medir(*usan[0], motor, activo))

    return motores_prueba._con_turno(2)(banco)()


def responde(motor: str, nuevo: str, activo: str) -> tuple[str, str]:
    """(«ok» | «fallo» | «aplazada», motivo): si la versión nueva contesta con todos los modelos de la persona que usan ese
    motor, tal como los usa y también con imágenes. Que vaya más lenta no es un fallo. Lo que tampoco hace la activa no
    es culpa de la nueva."""
    import motores_prueba

    from . import humo_motores, prueba_vision

    usan = [(i, s) for i, s in motores_prueba.modelos_con_motor(motor) if not s.get("bloqueo")]

    def banco():
        for modelo, spec in usan:
            libre, motivo = humo_motores._hay_sitio()
            if not libre:
                return "aplazada", motivo
            nueva = medir(modelo, spec, motor, nuevo, como_en_uso=True)
            if nueva["aplazada"]:
                return "aplazada", nueva["motivo"]
            ciega = nueva["vision"] == prueba_vision.NO_APTO
            if nueva["ok"] and not ciega:
                continue
            activa = medir(modelo, spec, motor, activo, como_en_uso=True)
            if activa["aplazada"]:
                return "aplazada", activa["motivo"]
            nombre = spec.get("nombre") or modelo
            if activa["ok"] and not nueva["ok"]:
                return "fallo", f"no contesta con {nombre} ({nueva['motivo']})"
            if nueva["ok"] and ciega and activa["vision"] == prueba_vision.APTO:
                return "fallo", f"no ve las imágenes con {nombre}"
        return "ok", "contesta con los modelos de la persona" if usan else "sin modelo con el que probarla"

    try:
        return motores_prueba._con_turno(2)(banco)()
    except Exception as e:  # noqa: BLE001 — no poder probarla no dice nada de la versión
        return "aplazada", f"la prueba no pudo correr ({type(e).__name__})"


def con_paridad(ident: str, probar):
    """Envuelve la prueba previa a activar: humo y, si es de chat y hay versión activa, paridad con ella."""

    def prueba(nuevo: str) -> tuple[str, str]:
        estado, detalle = probar(nuevo)
        activo = motores.binario(ident)
        if (estado != "ok" or (motores.registro().get(ident) or {}).get("tipo") != "chat" or not activo
                # se comparan las carpetas: el intérprete de dos entornos puede enlazar al mismo archivo
                or os.path.realpath(os.path.dirname(activo)) == os.path.realpath(os.path.dirname(nuevo))):
            return estado, detalle
        from . import actualizaciones_elemento

        actualizaciones_elemento._progreso(f"motor:{ident}", "actualizar", "verificando",
                                           "comparando con la versión activa")
        try:
            resultado, motivo = _comparar(ident, nuevo, activo)
        except Exception as e:  # noqa: BLE001
            resultado, motivo = "aplazada", f"el banco de paridad no pudo correr ({type(e).__name__})"
        finally:
            actualizaciones_elemento._progreso(f"motor:{ident}", "actualizar", "terminado")
        if resultado == "ok":
            return "ok", f"{detalle}; {motivo}"
        # Un rechazo de paridad no es un fallo de humo: se enseña con su motivo, sin el prefijo «de humo».
        return ("rechazada" if resultado == "fallo" else resultado), motivo

    return prueba
