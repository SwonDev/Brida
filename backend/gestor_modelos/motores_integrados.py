"""Interfaz de los motores integrados: contrato para la app, confirmación y disparo.

  python3.12 -m gestor_modelos.motores_integrados [repositorio]
"""
from __future__ import annotations

import fcntl
import os
import subprocess
import sys
import time

from . import ajustes_motores, motores, motores_genericos, rutas, util

VERSION_CONTRATO = 1
ACCION_FIRMA = "motor.instalar"
INTERVALO_S = 24 * 3600      # pasada automática del vigilante


# ── Contrato y órdenes ────────────────────────────────────────────────────────────────────────────
def activar(ident: str, datos, *, lanzar=None) -> None:
    """La confirmación de la persona para un motor propuesto. La descarga y la prueba siguen aparte."""
    from . import firmas
    ficha = motores_genericos.leer()["motores"].get(ident) or {}
    esperada = ficha.get("huella")
    if ficha.get("estado") != "propuesto" or not esperada:
        raise motores.SinMotor("ese motor no está esperando confirmación")
    conf = datos.get("confirmacion") if isinstance(datos, dict) else None
    if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != esperada:
        raise motores.SinMotor("la confirmación no corresponde a lo que se propuso; revísalo de nuevo")
    if error := firmas.verificar(conf, accion=ACCION_FIRMA, huella=esperada):
        raise motores.SinMotor(error["mensaje"])
    motores_genericos.anotar(ident, "propuesto", "confirmado: pendiente de descargarlo y probarlo", autorizado=esperada)
    _lanzar([ficha["repo"]], lanzar)


def contrato() -> dict:
    estado = motores_genericos.leer()
    instalados = util.leer_json(motores.INSTALADOS, {}) or {}
    filas = []
    for ident, f in sorted(estado["motores"].items()):
        d = f.get("descriptor") or {}
        situacion = f.get("estado")
        actual = instalados.get(ident) or {}   # tras una actualización manda lo instalado
        # La vuelta atrás cambia la versión, no la suma anotada: mejor no enseñar la de otra versión.
        verificacion = {} if actual.get("revertido_desde") else f.get("verificacion") or {}
        por_confirmar = situacion == "propuesto" and f.get("huella") and not motores_genericos.confirmado(f)
        filas.append({
            "id": ident, "nombre": d.get("nombre") or str(f.get("repo") or ident).split("/")[-1],
            "repo": f.get("repo"), "enlace": (f.get("procedencia") or {}).get("url"), "estado": situacion,
            "causa": f.get("causa"), "version": actual.get("version") or f.get("version"),
            "licencia": (f.get("procedencia") or {}).get("licencia"),
            "verificacion": verificacion.get("tipo"),
            "sha256": verificacion and (actual.get("sha256") or verificacion.get("sha256")) or None,
            "prueba": (f.get("prueba") or {}).get("detalle"),
            "red": ajustes_motores.red_motor(ident),
            "confirmacion": {"requerida": True, "huella": f["huella"]} if por_confirmar else None,
            "retirable": situacion in ("integrado", "propuesto", "cuarentena")})
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
            "automatica": estado["automatica"], "motores": filas}


def despachar(argv: list[str], datos=None) -> dict:
    """`motores-integrados --json` | `activar <id> --json-stdin` | `retirar <id> --json` | `automatica si|no --json`
    | `red <id> loopback|lan --json`."""
    try:
        if argv == ["--json"]:
            return contrato()
        if len(argv) == 3 and argv[0] == "activar" and argv[2] == "--json-stdin":
            activar(argv[1], datos)
            return contrato()
        if len(argv) == 3 and argv[0] == "retirar" and argv[2] == "--json":
            with _turno() as libre:
                if not libre:
                    raise motores.SinMotor("hay una integración en marcha; inténtalo en unos minutos")
                motores_genericos.retirar(argv[1])
            return contrato()
        if len(argv) == 4 and argv[0] == "red" and argv[3] == "--json":
            ident, red = argv[1], argv[2]
            ficha = (motores_genericos.leer().get("motores") or {}).get(ident)
            if not ficha or ficha.get("estado") not in ("integrado", "cuarentena"):
                raise motores.SinMotor("el alcance de red solo se configura para un motor integrado")
            ajustes_motores.guardar_red_motor(ident, red)
            return contrato()
        if len(argv) == 3 and argv[0] == "automatica" and argv[1] in ("si", "no") and argv[2] == "--json":
            motores_genericos.modificar(lambda d: d.update(automatica=argv[1] == "si"))
            return contrato()
        raise motores.SinMotor("motores-integrados --json | activar <id> --json-stdin | retirar <id> --json | "
                               "automatica si|no --json | red <id> loopback|lan --json")
    except motores.SinMotor as e:
        return {"version_contrato": VERSION_CONTRATO, "estado": "error",
                "error": {"codigo": "motores_integrados", "mensaje": str(e)}}
    except ajustes_motores.AjustesInvalidos as e:
        return {"version_contrato": VERSION_CONTRATO, "estado": "error",
                "error": {"codigo": "ajustes_motores", "mensaje": str(e)}}


class _turno:
    """Una sola pasada, activación o retirada a la vez; el cerrojo se suelta solo si el proceso muere."""

    def __init__(self, esperar: bool = False):
        self.modo = fcntl.LOCK_EX if esperar else fcntl.LOCK_EX | fcntl.LOCK_NB

    def __enter__(self) -> bool:
        os.makedirs(os.path.dirname(motores_genericos.ARCHIVO), exist_ok=True)
        self.archivo = open(motores_genericos.ARCHIVO + ".turno", "a")
        try:
            fcntl.flock(self.archivo, self.modo)
        except OSError:
            return False
        return True

    def __exit__(self, *_):
        self.archivo.close()


def _lanzar(argumentos: list[str], lanzar=None) -> None:
    """Un proceso aparte con el entorno mínimo: la integración tarda minutos y no depende de quien la pide."""
    from . import novedades
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    (lanzar or subprocess.Popen)(
        rutas.orden_python("gestor_modelos.motores_integrados", *argumentos), start_new_session=True,
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, cwd=rutas.cwd_seguro(),
        env=novedades.entorno_minimo(PYTHONPATH=raiz))


def quizas_integrar(ocioso: bool, *, ahora=None, lanzar=None) -> bool:
    """Para los extras del vigilante: una vez al día y solo con todo ocioso."""
    ahora = ahora or time.time()
    marca = motores_genericos.ARCHIVO + ".pasada"
    anterior = float((util.leer_json(marca, {}) or {}).get("ts") or 0)
    estado = motores_genericos.leer()
    hay_trabajo = estado["automatica"] or motores_genericos.confirmados(estado["motores"])
    if not ocioso or util.reciente(anterior, INTERVALO_S, ahora) or not hay_trabajo:
        return False
    util.guardar_json(marca, {"ts": ahora})
    _lanzar([], lanzar)
    return True


def main(argv: list[str]) -> None:
    """Sin argumentos, la pasada diaria; con un repositorio, el que se acaba de confirmar (espera su turno)."""
    from . import novedades
    with _turno(esperar=bool(argv)) as libre:
        if not libre:
            return
        if argv:
            motores_genericos.integrar(argv[0])
            return
        if motores_genericos.leer()["automatica"]:
            novedades.motores_descubrir()
        motores_genericos.integrar_pendientes()


if __name__ == "__main__":
    main(sys.argv[1:])
