"""Persistencia y validación de planes de `planificar` y `plan ejecutar`: un solo uso, 15 min, 0600 y
ligados a un hash.

Los planes viven bajo `rutas.ESTADO`, que con GESTOR_PRUEBA apunta al aislamiento de pruebas. Ninguna
función aquí consulta la red, lee credenciales ni ejecuta órdenes. `plan ejecutar` revalida y consume el
plan antes de ejecutarlo; esta es la única fuente de verdad de esa validación.
"""

from __future__ import annotations

import datetime as _dt
import hashlib
import json
import os
import re
import sys

from . import rutas, util

VIDA_S = 15 * 60
_ID = re.compile(r"^[A-Za-z0-9_-]{1,128}$")


def _bajo_pruebas() -> bool:
    """El paquete de pruebas solo se importa en el harnés; el CLI de producción nunca lo carga."""
    return any(
        n == "gestor_modelos.pruebas" or n.startswith("gestor_modelos.pruebas.")
        for n in list(sys.modules)
    )


def _exigir_aislado() -> None:
    """Fallar cerrado: ninguna prueba puede crear el directorio ni escribir en el estado real."""
    if _bajo_pruebas() and not rutas.aislado():
        raise RuntimeError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")


def directorio() -> str:
    return os.path.join(rutas.ESTADO, "planes")


def _ruta(plan_id: str) -> str | None:
    if not isinstance(plan_id, str) or not _ID.fullmatch(plan_id):
        return None
    return os.path.join(directorio(), f"{plan_id}.json")


def huella(plan: dict) -> str:
    """Hash de TODO el contenido del plan; `planificar` no emite secretos dentro de él.

    `plan_id`/`expira_en` son metadatos del registro, no del plan, y no entran en la huella; tampoco la propia
    `huella`, que `planificar` devuelve para que la confirmación de `plan ejecutar` la repita.
    """
    contenido = {k: v for k, v in plan.items() if k not in ("plan_id", "expira_en", "huella")}
    return hashlib.sha256(
        json.dumps(contenido, sort_keys=True, ensure_ascii=False).encode()
    ).hexdigest()


def _utc(valor):
    if isinstance(valor, str):
        valor = _dt.datetime.fromisoformat(valor)
    return valor if valor.tzinfo else valor.replace(tzinfo=_dt.timezone.utc)


def _iso(valor: _dt.datetime) -> str:
    return valor.astimezone(_dt.timezone.utc).isoformat(timespec="seconds")


def _bloqueo():
    _exigir_aislado()
    os.makedirs(directorio(), mode=0o700, exist_ok=True)
    os.chmod(
        directorio(), 0o700
    )  # si ya existía con permisos laxos, se corrige
    return util.cerrojo(os.path.join(directorio(), ".lock"))


def _escribir(ruta: str, rec: dict) -> None:
    """0600 DESDE la creación del temporal: sin ventana 0644 ni restos si falla."""
    tmp = f"{ruta}.tmp"
    fd = os.open(tmp, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(rec, f, ensure_ascii=False, sort_keys=True)
        os.replace(tmp, ruta)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def guardar(plan: dict, *, ahora=None, id_opaco: str | None = None) -> dict:
    """Persiste el plan y devuelve el registro con `plan_id`, `expira_en` y `huella`."""
    import secrets

    t0 = _utc(ahora) if ahora is not None else _dt.datetime.now(_dt.timezone.utc)
    plan_id = id_opaco or secrets.token_urlsafe(24)
    if not _ID.fullmatch(plan_id):
        raise ValueError("identificador de plan no válido")
    contenido = dict(plan)
    contenido.pop("plan_id", None)
    rec = {
        "plan_id": plan_id,
        "creado_en": _iso(t0),
        "expira_en": _iso(t0 + _dt.timedelta(seconds=VIDA_S)),
        "consumido": False,
        "huella": huella(contenido),
        "plan": contenido,
    }
    with _bloqueo():
        _escribir(_ruta(plan_id), rec)
    return rec


def cargar(plan_id: str) -> dict | None:
    ruta = _ruta(plan_id)
    if not ruta:
        return None
    try:
        with open(ruta, encoding="utf-8") as f:
            rec = json.load(f)
    except (OSError, ValueError):
        return None
    return rec if isinstance(rec, dict) and rec.get("plan_id") == plan_id else None


def validar(
    plan_id: str, huella_esperada: str | None = None, *, ahora=None
) -> dict | None:
    """Devuelve el plan solo si existe, no expiró, no se consumió y (si se da) su hash coincide."""
    rec = cargar(plan_id)
    if not rec or rec.get("consumido"):
        return None
    try:
        instante = (
            _utc(ahora) if ahora is not None else _dt.datetime.now(_dt.timezone.utc)
        )
        if instante >= _utc(rec["expira_en"]):
            return None
    except (KeyError, ValueError, TypeError):
        return None
    if huella_esperada is not None and rec.get("huella") != huella_esperada:
        return None
    return rec.get("plan")


def consumir(plan_id: str, huella_esperada: str | None = None, *, ahora=None) -> bool:
    """Consume el plan SOLO si bajo el mismo lock sigue vigente y su contenido no cambió."""
    ruta = _ruta(plan_id)
    if not ruta:
        return False
    with _bloqueo():
        rec = cargar(plan_id)
        if not rec or rec.get("consumido"):
            return False
        try:
            instante = (
                _utc(ahora) if ahora is not None else _dt.datetime.now(_dt.timezone.utc)
            )
            if instante >= _utc(rec["expira_en"]):
                return False
        except (KeyError, ValueError, TypeError):
            return False
        plan = rec.get("plan")
        if not isinstance(plan, dict) or huella(plan) != rec.get("huella"):
            return False
        if huella_esperada is not None and rec.get("huella") != huella_esperada:
            return False
        rec["consumido"] = True
        _escribir(ruta, rec)
        return True
