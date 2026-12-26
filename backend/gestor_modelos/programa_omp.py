"""OMP, el programa principal de Brida: encontrarlo, instalarlo y dejarlo con los modelos de este Mac.

El que ya tenga la persona se usa tal cual: `omp-modelos` solo añade su proveedor a los que ya tenía. Si no hay ninguno, se instala donde alguien lo mantiene al día: con el Tern que
puso Brida, en la carpeta desde la que Tern lo actualiza; sin él, donde lo deja su propio instalador, que se actualiza solo.
"""
from __future__ import annotations

import contextlib
import os
import shutil
import subprocess
import time

from . import agentes_brida, base, pieza_publicada, procesos, puertos_gestores, rutas, terminal_tern, util
from .pieza_publicada import ErrorPieza

PIEZA = "omp"
ARCHIVO = "omp-darwin-arm64"
VECES_INSTALADO = 1   # lo que ocupa ya puesto, en veces lo que se descarga
DE_TERN = os.path.join(terminal_tern.AJUSTES, "omp")
DE_SU_INSTALADOR = os.path.join(rutas.H, ".local/bin/omp")
TAREA = "omp-modelos"
ESPERA_GESTOR_S = 8.0


def localizar() -> str | None:
    candidatos = [DE_SU_INSTALADOR, os.path.join(rutas.H, ".bun/bin/omp"), os.path.join(DE_TERN, "bin/omp")]
    if not rutas.home_ajeno():
        candidatos += ["/opt/homebrew/bin/omp", "/usr/local/bin/omp"]
    return next((c for c in candidatos if rutas.permiso_ruta(c, os.X_OK, archivo=True) == rutas.SI), None)


def estado() -> dict:
    """La versión no se pregunta: habría que abrirlo."""
    ruta = localizar()
    return {"instalada": ruta is not None, "version": None, "ruta": ruta, "retirada": False}


def _dejar_en_tern(binario: str, publicacion) -> None:
    """Con la disposición que usa Tern para el OMP que mantiene. El enlace va el último: sin él, no hay OMP."""
    for carpeta in ("versions", "bin"):
        os.makedirs(os.path.join(DE_TERN, carpeta), mode=0o700)
    os.rename(binario, os.path.join(DE_TERN, "versions", publicacion.version))
    util.guardar_json(os.path.join(DE_TERN, "manager.json"), {"manager": "tern", "name": "Tern"})
    util.guardar_json(os.path.join(DE_TERN, "state.json"), {
        "managed": True, "installed": {"version": publicacion.version, "sha256": publicacion.sha256}})
    os.symlink(os.path.join("..", "versions", publicacion.version), os.path.join(DE_TERN, "bin", "omp"))


def instalar(fila: dict) -> str:
    """Devuelve `ya_estaba` o `instalada`."""
    if localizar():
        return "ya_estaba"
    publicacion = pieza_publicada.ultima(fila, ARCHIVO)
    try:
        binario = pieza_publicada.descargar(PIEZA, publicacion, ocupa=(1 + VECES_INSTALADO) * publicacion.bytes)
        os.chmod(binario, 0o755)
        if not pieza_publicada.firmada(binario, ARCHIVO, terminal_tern.EQUIPO):
            raise ErrorPieza("no_valida", PIEZA)
        sano, version, _ = base._humo(binario, ["--version"], plazo_s=60)   # macOS lo revisa la primera vez que se abre
        if not sano or not base._misma_version(version, publicacion.version):
            raise ErrorPieza("no_valida", PIEZA)
        if terminal_tern.lo_configuro_brida() and not os.path.lexists(DE_TERN):
            try:
                _dejar_en_tern(binario, publicacion)
            except OSError:
                shutil.rmtree(DE_TERN, ignore_errors=True)
                raise
        elif os.path.lexists(DE_SU_INSTALADOR):   # algo que no se puede abrir, pero es de la persona
            raise ErrorPieza("ocupada", PIEZA, ruta="~/.local/bin/omp")
        else:
            os.makedirs(os.path.dirname(DE_SU_INSTALADOR), exist_ok=True)
            os.rename(binario, DE_SU_INSTALADOR)
    finally:
        pieza_publicada.limpiar(PIEZA)
    # Desde ya, para quien lo abra por su cuenta en Tern. OMP está instalado aunque esto falle: se repite al abrirlo.
    with contextlib.suppress(ErrorPieza, OSError):
        preparar()
    return "instalada"


def _responde() -> bool:
    return procesos.http_json(puertos_gestores.puerto("omp"), "/health", 2) is not None


def _espera_respuesta() -> bool:
    limite = time.monotonic() + ESPERA_GESTOR_S
    while not _responde():
        if time.monotonic() >= limite:
            return False
        time.sleep(0.25)
    return True


def _asegurar_gestor() -> None:
    """OMP pide los modelos a su propio gestor. Su tarea lo deja en marcha también para lo que se abra desde Tern. Si no se
    registra (la persona quitó las tareas, o Brida no está en Aplicaciones) o no arranca, se abre para esta vez."""
    if _responde() or (agentes_brida.anadir(TAREA) is not None and _espera_respuesta()):
        return
    subprocess.Popen([rutas.orden_propia("mcode-servidor"), "--instancia", "omp"], start_new_session=True,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if not _espera_respuesta():
        raise ErrorPieza("sin_gestor", PIEZA)


def _estrenar(agente: str) -> None:
    """Un OMP que nadie ha abierto empieza conversando: sin este ajuste, su primer arranque pide iniciar sesión en un
    proveedor. Con `config.yml` o `agent.db`, la persona ya lo usó y su configuración no se toca."""
    os.makedirs(agente, mode=0o700, exist_ok=True)
    config = os.path.join(agente, "config.yml")
    if os.path.lexists(config) or os.path.lexists(os.path.join(agente, "agent.db")):
        return
    with open(os.open(config, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w", encoding="utf-8") as archivo:
        archivo.write("startup:\n  setupWizard: false\n")
    with open(os.path.join(agente, puertos_gestores.MARCA_ESTRENO_OMP), "w", encoding="utf-8"):
        pass


def _modelos_a_mano(agente: str) -> ErrorPieza:
    """Qué archivo de la persona no se ha podido ampliar y cómo se arregla."""
    nombre = next((n for n in ("models.yml", "models.yaml") if os.path.exists(os.path.join(agente, n))), None)
    codigo = "modelos_a_mano" if nombre else "modelos_antiguos"
    return ErrorPieza(codigo, PIEZA, ruta=f"~/.omp/agent/{nombre or 'models.json'}")


def preparar() -> dict:
    """Lo que hace falta para que una conversación nueva funcione a la primera: su gestor en marcha y sus modelos al día."""
    ruta = localizar()
    if ruta is None:
        raise ErrorPieza("falta_programa", PIEZA)
    agente = os.path.join(rutas.H, ".omp/agent")
    _estrenar(agente)   # lo primero: `omp-modelos` ya ejecuta OMP
    _asegurar_gestor()   # antes que los modelos: al arrancar puede mudarse de puerto
    try:
        codigo = subprocess.run([rutas.orden_propia("omp-modelos")], capture_output=True, text=True, timeout=120).returncode
    except subprocess.SubprocessError:
        codigo = None
    if codigo == puertos_gestores.MODELOS_A_MANO:
        raise _modelos_a_mano(agente)
    if codigo != 0:
        raise ErrorPieza("sin_modelos", PIEZA)
    return {"ejecutable": ruta}
