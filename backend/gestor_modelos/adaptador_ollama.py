"""Adaptador del motor Ollama para el gestor (CLI/daemon sin Ollama.app).

El gestor, el vigilante, la app y las pruebas comprueban la salud de cualquier motor con `GET /health`, y Ollama no
tiene esa ruta (sus rutas: /, /api/version, /api/*, /v1/*). En vez de tocar las quince comprobaciones, este
adaptador:
- arranca `ollama serve` en un puerto INTERNO (puerto + 20000), solo en 127.0.0.1, con su HOME y sus temporales junto
  al runtime (`rutas.OLLAMA_ROOT`, en el disco del Mac cuando hay troncal de red) y sus MODELOS en el almacén de
  datos (`rutas.OLLAMA_MODELS`), sin nube (OLLAMA_NO_CLOUD), sin historial y sin actualizador (el servidor no tiene;
  la app, que sí lo tiene, nunca se instala);
- publica en el puerto del gestor el puente común (`puente_openai`): `/health` → `/api/version` de Ollama y el campo
  `model` de las peticiones cambiado por la etiqueta de Ollama;
- con SIGTERM apaga Ollama en el acto (el gestor manda SIGTERM, otro SIGTERM y SIGKILL a los ~8 s): nunca queda un
  Ollama huérfano con el modelo en memoria. Al arrancar, retira un `ollama serve` huérfano de su puerto interno.
Uso: python3 adaptador_ollama.py --puerto P --binario B --modelo-ollama TAG --id ID [--contexto N] [--paralelo K]
"""
from __future__ import annotations

import os
import signal
import shlex
import subprocess
import sys
import time

_LIB = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
if _LIB not in sys.path:
    sys.path.insert(0, _LIB)
from gestor_modelos import atado, puente_openai, rutas  # noqa: E402
from gestor_modelos.tabla_procesos import ruta_lsof, salida_ps, salida_ps_pid  # noqa: E402

HOST_LOCAL = puente_openai.HOST_LOCAL
DESPLAZAMIENTO = 20000


def _args(argv: list[str]) -> dict:
    a = {"contexto": "262144", "paralelo": "1"}
    for i in range(0, len(argv) - 1, 2):
        if argv[i].startswith("--"):
            a[argv[i][2:].replace("-", "_")] = argv[i + 1]
    for clave in ("puerto", "binario", "modelo_ollama", "id"):
        if not a.get(clave):
            raise SystemExit(f"falta --{clave.replace('_', '-')}")
    return a


def _dentro_de(ruta: str, raiz: str) -> bool:
    try:
        return os.path.commonpath((os.path.realpath(ruta), os.path.realpath(raiz))) == os.path.realpath(raiz)
    except ValueError:
        return False


def _exigir_destino(destino: str, que: str) -> None:
    """Falla si el destino real del runtime no está disponible; nunca cae a `~`.

    El daemon de Ollama va con su runtime: si el runtime está en el disco del Mac, no hace falta el volumen de
    datos. Solo si vive dentro de él se exige montado. La decisión es la única del producto
    (`motores.destino_instalable`).
    """
    from gestor_modelos import motores

    if motores.destino_instalable(destino):
        return
    raise SystemExit(f"el destino de {que} no está disponible ({destino}): ni el volumen de datos ni su disco "
                     f"están listos; no se arranca con su estado bajo ~")


def _sandbox_seguro(sandbox: str) -> str:
    """Limita sandboxes temporales a la raíz de datos o al aislamiento de esta prueba."""
    base = os.path.realpath(os.path.abspath(os.path.expanduser(sandbox)))
    permitidas = [rutas.NVME, rutas.NVME_PRUEBAS]
    if rutas.PRUEBA:
        permitidas.append(rutas.PRUEBA)
    if not any(_dentro_de(base, raiz) for raiz in permitidas):
        raise ValueError("el sandbox de Ollama debe estar bajo la raíz de datos o el aislamiento de esta prueba")
    return base


def entorno_ollama(interno: int, contexto: int, paralelo: int, sandbox: str | None = None) -> dict[str, str]:
    """Entorno sin secretos del daemon: el estado con el runtime y los pesos en el almacén de datos.

    `OLLAMA_MODELS` sale SIEMPRE de `rutas.OLLAMA_MODELS` (el almacén de datos), nunca de `<OLLAMA_ROOT>/models`.
    Antes se componía sobre la raíz del runtime y los pesos acababan en el disco del Mac (o, con troncal de red, en
    `~/AI/runtimes/ollama-run/models`), contra la regla «los modelos solo en el volumen de datos». El runtime, su
    HOME y sus temporales sí van con el runtime. En pruebas, `rutas.OLLAMA_MODELS` ya apunta al sandbox cuando no
    hay sandbox explícito.
    """
    if not isinstance(interno, int) or not 1 <= interno <= 65535:
        raise ValueError("puerto interno no válido")
    if not isinstance(contexto, int) or not 1 <= contexto <= 4_194_304:
        raise ValueError("contexto Ollama no válido")
    if not isinstance(paralelo, int) or not 1 <= paralelo <= 64:
        raise ValueError("paralelismo Ollama no válido")
    base = _sandbox_seguro(sandbox) if sandbox else rutas.OLLAMA_ROOT
    modelos = os.path.join(_sandbox_seguro(sandbox), "models") if sandbox else rutas.OLLAMA_MODELS
    return {
        "PATH": "/usr/bin:/bin", "HOME": os.path.join(base, "home"),
        "TMPDIR": os.path.join(base, "tmp"), "OLLAMA_MODELS": modelos,
        "OLLAMA_HOST": f"{HOST_LOCAL}:{interno}", "OLLAMA_NO_CLOUD": "1", "OLLAMA_NOHISTORY": "1",
        "OLLAMA_KEEP_ALIVE": "-1", "OLLAMA_MAX_LOADED_MODELS": "1",
        "OLLAMA_NUM_PARALLEL": str(paralelo), "OLLAMA_CONTEXT_LENGTH": str(contexto),
        "OLLAMA_FLASH_ATTENTION": "1", "OLLAMA_ORIGINS": f"http://{HOST_LOCAL}",
    }


def _retirar_huerfano(puerto: int, binario: str) -> None:
    """Solo retira un daemon del mismo binario que conservó el puerto interno tras morir su adaptador."""
    ejecutable = os.path.realpath(binario)
    for pid in salida_ps([ruta_lsof(), "-nP", f"-iTCP:{puerto}", "-sTCP:LISTEN", "-t"]).split():
        cmd = salida_ps_pid(pid, ejecutable="/bin/ps", exacta=True)
        try:
            argv = shlex.split(cmd)
        except ValueError:
            continue
        if len(argv) >= 2 and os.path.realpath(argv[0]) == ejecutable and argv[1] == "serve":
            os.kill(int(pid), signal.SIGTERM)
            time.sleep(2)


def main(argv: list[str]) -> int:
    a = _args(argv)
    puerto = int(a["puerto"])
    interno = puerto + DESPLAZAMIENTO
    if not 1 <= puerto <= 65535 or interno > 65535:
        raise SystemExit("puerto del adaptador fuera de rango")
    sandbox = a.get("sandbox")
    if sandbox:
        _sandbox_seguro(sandbox)
    else:
        _exigir_destino(rutas.OLLAMA_ROOT, "Ollama")
        # Los pesos son datos. Sin el volumen montado no se arranca con un `models` local y vacío: el daemon
        # descargaría ahí los pesos e ignoraría los del volumen. Falla cerrado y lo dice.
        try:
            rutas.exigir_nvme()
        except rutas.SinNvme as error:
            raise SystemExit(f"no se arranca Ollama: sus modelos viven en el volumen de datos y no está disponible "
                             f"({error})") from error
    entorno = entorno_ollama(interno, int(a["contexto"]), int(a["paralelo"]), sandbox)
    # El estado del daemon (HOME y temporales) va con su runtime; sus modelos son datos y viven en el almacén.
    for directorio in (entorno["HOME"], entorno["TMPDIR"], entorno["OLLAMA_MODELS"]):
        os.makedirs(directorio, mode=0o700, exist_ok=True)
    os.chmod(entorno["HOME"], 0o700)
    _retirar_huerfano(interno, a["binario"])
    hijo = subprocess.Popen([a["binario"], "serve"], env=entorno, stdout=sys.stdout, stderr=sys.stderr,
                            stdin=subprocess.DEVNULL)
    atado.atar(hijo)
    puente_openai.vigilar(hijo, "ollama serve")
    puente_openai.servidor(puerto, interno, a["id"], lambda: a["modelo_ollama"], "/api/version",
                           "ollama").serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
