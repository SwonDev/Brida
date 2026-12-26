"""Endpoints OpenAI compatibles, derivados del estado real de los motores.

Un servidor solo se publica cuando el snapshot de `estado_menu` lo declara activo
(servicio propio) o cuando responde `/health` en un puerto del registro de
instancias de `mcode-servidor`. El puerto nunca se calcula ni se inventa.
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor

from . import claves_motor, estado, puertos_gestores


def descubrir(
    snapshot: dict,
    *,
    catalogo: dict | None = None,
    instancias: dict | None = None,
    json_local=None,
) -> list[dict]:
    """Lista de endpoints vivos, ordenada por puerto y sin duplicados."""
    cat = estado.catalogo() if catalogo is None else catalogo
    reg = estado.instancias() if instancias is None else instancias
    sondear = estado._json_local if json_local is None else json_local
    modelos = (snapshot or {}).get("modelos") or []
    activos = {
        str(m.get("id")) for m in modelos if isinstance(m, dict) and m.get("activo")
    }

    encontrados: dict[tuple[int, str], dict] = {}

    def anadir(puerto, ident, motor, origen, instancia, puerto_fijo=False):
        try:
            puerto = int(puerto)
        except (TypeError, ValueError):
            return
        if not 1 <= puerto <= 65535 or not ident:
            return
        clave = (puerto, str(ident))
        if clave in encontrados:
            return
        encontrados[clave] = {
            "id": str(ident),
            "puerto": puerto,
            # Un motor con clave solo responde al gestor, que carga el modelo por su nombre: esa es la dirección que sirve.
            "base_url": puertos_gestores.url("mcode") if claves_motor.leer_token(puerto)
                        else f"http://127.0.0.1:{puerto}/v1",
            "motor": motor or None,
            "origen": origen,
            "instancia": instancia or None,
            "puerto_fijo": puerto_fijo is True,
        }

    for ident, spec in sorted((cat or {}).items()):
        if ident not in activos or not isinstance(spec, dict):
            continue
        anadir(
            spec.get("puerto"),
            ident,
            spec.get("motor_elegido") or spec.get("motor"),
            "propio",
            spec.get("servicio"),
            spec.get("puerto_fijo", (spec.get("compartido") or {}).get("puerto_fijo", False)),
        )

    # Los sondeos son independientes: en paralelo el snapshot no suma timeouts.
    # Un puerto que no responde tarda lo mismo que el resto, no más que todos.
    candidatos = []
    respuestas: list[tuple[str, int, str]] = []
    for nombre, valores in sorted((reg or {}).items()):
        try:
            puerto, _backend = valores
            puerto = int(puerto)
        except (TypeError, ValueError):
            continue
        candidatos.append((nombre, puerto))

    if candidatos:
        with ThreadPoolExecutor(max_workers=min(8, len(candidatos))) as pool:
            futuros = {
                pool.submit(sondear, puerto, "/health", 0.8): (nombre, puerto)
                for nombre, puerto in candidatos
            }
            respuestas = []
            for futuro, (nombre, puerto) in futuros.items():
                try:
                    salud = futuro.result()
                except Exception:  # noqa: BLE001  (un puerto muerto no rompe el snapshot)
                    salud = None
                if isinstance(salud, dict) and salud.get("modelo"):
                    respuestas.append((nombre, puerto, str(salud["modelo"])))

    for nombre, puerto, ident in sorted(respuestas):
        spec = (cat or {}).get(ident) or {}
        anadir(
            puerto,
            ident,
            spec.get("motor_elegido") or spec.get("motor"),
            "compartido",
            nombre,
            (spec.get("compartido") or {}).get("puerto_fijo", False),
        )

    return [encontrados[k] for k in sorted(encontrados)]
