"""Grupo `autoaprovision` de la app: cablea el disparador de la reconciliación con las actualizaciones.

`disparar` responde en cuanto el disparador decide; la pasada sigue en un proceso propio, porque puede durar más que
el plazo del runner de la app y no debe morir con ella. `observar` espera por kqueue la siguiente publicación. La
autorización para aplicar la decide aquí la política de firmas: el llamador no puede pedirla.
"""

from __future__ import annotations

import contextlib
import json
import os
import re
import select
import subprocess
import sys

from . import aprovision_disparador as disparador
from . import rutas

VERSION_CONTRATO = 1
MOTIVOS = {"abrir-estudio": "apertura", "pestana": "area", "ocio": "ocio", "reintento": "reintento"}
VENTANA = re.compile(r"[A-Za-z0-9-]{1,64}\Z")
# Los dos plazos quedan por debajo de los 30 s del runner de la app.
DECISION_S, OBSERVACION_S = 10.0, 20.0
# Cada pasada consulta fuentes externas con cupo (GitHub, 60 por hora sin credencial) y el ocio llega cada
# vez que la app pasa a segundo plano: volver al Estudio no repite la revisión recién hecha.
CADENCIA_S = {"apertura": 600.0, "area": 600.0, "ocio": 3600.0, "reintento": 0.0}
ERRORES = {
    "entrada": "la orden de revisión no es válida",
    "journal": "falta el registro de aprovisionamiento; no se inicia ninguna revisión",
    "estado": "no se puede guardar el estado de la revisión en el almacenamiento",
    "orden": "la revisión automática no pudo arrancar",
}


def _ruta() -> str:
    return rutas.estado("autoaprovision-disparador.json")


def _error(codigo: str) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error",
            "error": {"codigo": codigo, "mensaje": ERRORES[codigo]}}


def _vista(decision: str) -> dict:
    # El cursor se lee antes que el estado: un cambio entre ambas lecturas se vuelve a entregar, nunca se pierde.
    ruta = _ruta()
    cursor, est = disparador.cursor(ruta), disparador.estado(ruta)
    ultima = est["ultima"]
    if ultima is not None:
        ultima = {"estado": ultima.get("estado"), "aplicado": ultima.get("aplicar") is True,
                  "error": ultima.get("error"), "resumen": ultima.get("resumen") or {}}
    return {"version_contrato": VERSION_CONTRATO, "error": None, "estado": decision, "cursor": cursor,
            "en_curso": est["en_curso"], "pendiente": est["pendiente"] is not None, "ultima": ultima}


# Lo que se puede crear en el Estudio. Un motor de chat que no se actualiza no impide crear nada.
DE_CREAR = frozenset({"imagen", "video", "audio_voz", "musica", "3d"})


def _impide_crear(fila) -> bool:
    """Si por ese fallo falta un motor del Estudio. Con la versión anterior en su sitio se crea igual."""
    from . import motores
    ident = str(fila.get("elemento") or "").rsplit(":", 1)[-1].rsplit("/", 1)[-1] if isinstance(fila, dict) else ""
    return bool(DE_CREAR & set(motores.modalidades(ident))) and not motores.version_instalada(ident)


def _adaptar(r: dict) -> dict:
    """Resultado de `automatico()` en el contrato del disparador: `aplicado` solo si algo se aplicó sin fallos."""
    if r.get("estado") != "ok":
        return {"estado": r.get("estado") or "error"}
    omitidos = r.get("omitidos") or []
    manuales = sum(isinstance(x, dict) and isinstance(x.get("motivo"), str)
                   and x["motivo"].startswith("solo acción manual explícita:") for x in omitidos)
    resumen = {k: len(r.get(k) or []) for k in ("aplicados", "pendientes", "fallidos")}
    resumen.update(version_resumen=2, omitidos=len(omitidos) - manuales, actualizacion_manual=manuales)
    # Una versión que ya falló sigue contando para esto aunque no sea nueva: el motor sigue faltando.
    resumen["sin_motor_de_crear"] = sum(map(_impide_crear, [*(r.get("fallidos") or []), *(r.get("repetidos") or [])]))
    # `automatico()` deja en «aplazados» también lo que al ir a aplicar ya estaba al día.
    resumen["aplazados"] = sum(x.get("estado") != "al_dia" for x in r.get("aplazados") or [])
    return {"estado": "ok", "aplicado": bool(r.get("aplicados")) and not r.get("fallidos"), "resumen": resumen}


def _reconciliar(*, aplicar: bool) -> dict:
    from . import actualizaciones_elemento

    return _adaptar(actualizaciones_elemento.automatico(ocioso=True, aplicar_cambios=aplicar))


def pasada(motivo: str, ventana: str, ocioso: bool, decidido) -> None:
    """Dispara y llama una vez a `decidido(estado, codigo)` en cuanto se sabe qué va a pasar."""
    avisado = []

    def avisar(estado: str, codigo: str | None = None) -> None:
        if not avisado:
            avisado.append(estado)
            decidido(estado, codigo)

    def al_cambiar(vista) -> None:
        if vista and (vista.get("lease") or {}).get("pid") == os.getpid():
            avisar("en_marcha")

    try:
        resultado = disparador.disparar(
            _ruta(), motivo, ventana=ventana, ocioso=ocioso, reconciliar=_reconciliar,
            firmado=True, al_cambiar=al_cambiar, cadencia=CADENCIA_S[motivo])
    except disparador.ErrorDisparador as fallo:
        avisar("error", fallo.codigo if fallo.codigo in ERRORES else "orden")
    except OSError:
        avisar("error", "estado")
    else:
        avisar(resultado["estado"])


def _lanzar(motivo: str, ventana: str, ocioso: bool) -> dict:
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) and not rutas.aislado() else []
    paquete = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    # Desde «/»: `-m` antepone el directorio de trabajo a las importaciones y en /private/tmp escribe cualquiera.
    proceso = subprocess.Popen(
        [*lanzador, sys.executable, "-m", "gestor_modelos.autoaprovision", motivo, ventana, "si" if ocioso else "no"],
        cwd="/", stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        start_new_session=True,
        env={**os.environ, "PATH": rutas.PATH_COMPLETO, "PYTHONPATH": paquete, "PYTHONDONTWRITEBYTECODE": "1"})
    with proceso.stdout as salida:
        if not select.select([salida], [], [], DECISION_S)[0]:
            return _vista("lanzado")
        linea = salida.readline()
    try:
        decision = json.loads(linea)
        estado, codigo = decision["estado"], decision["codigo"]
    except (ValueError, KeyError, TypeError):
        return _error("orden")
    return _error(codigo) if codigo else _vista(estado)


def despachar(argv: list[str], stdin=None) -> dict:
    """`disparar --motivo <m> --ventana <id> --ocioso <si|no> --json` y `observar --desde <n> --json`; lo demás, a `puesta_en_marcha`."""
    from . import puesta_en_marcha
    if (respuesta := puesta_en_marcha.despachar(argv, stdin)) is not None:
        return respuesta
    try:
        if len(argv) == 8 and (argv[0], argv[1], argv[3], argv[5], argv[7]) == (
                "disparar", "--motivo", "--ventana", "--ocioso", "--json"):
            motivo, ventana, ocioso = argv[2], argv[4], argv[6]
            if motivo in MOTIVOS and VENTANA.match(ventana) and ocioso in ("si", "no"):
                return _lanzar(MOTIVOS[motivo], ventana, ocioso == "si")
        elif len(argv) == 4 and (argv[0], argv[1], argv[3]) == ("observar", "--desde", "--json") \
                and re.fullmatch(r"[0-9]{1,12}", argv[2]):
            disparador.observar(_ruta(), tiempo=OBSERVACION_S, desde=int(argv[2]))
            return _vista("ok")
        return _error("entrada")
    except OSError:
        return _error("estado")


def _trabajador(argv: list[str]) -> None:
    def decidido(estado: str, codigo: str | None) -> None:
        # Una sola línea para quien lanzó; después nada más puede escribir en su tubería, que se cierra.
        with contextlib.suppress(OSError):
            os.write(1, (json.dumps({"estado": estado, "codigo": codigo}) + "\n").encode())
        nulo = os.open(os.devnull, os.O_WRONLY)
        os.dup2(nulo, 1)
        os.close(nulo)

    motivo, ventana, ocioso = argv
    pasada(motivo, ventana, ocioso == "si", decidido)


if __name__ == "__main__":
    _trabajador(sys.argv[1:])
