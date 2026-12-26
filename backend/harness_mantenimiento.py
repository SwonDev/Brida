"""Guardas locales compartidas; nunca cierran ni reinician procesos."""
from __future__ import annotations

import contextlib
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import time


def politica_actualizaciones() -> dict:
    """Preferencia explícita del usuario; el archivo ausente conserva la política anterior."""
    try:
        p = Path.home() / '.config/harnesses/actualizaciones.json'
        d = json.loads(p.read_text())
        if not isinstance(d, dict):
            raise ValueError('política inválida')
        return d
    except (OSError, ValueError):
        return {}


def edad_actualizaciones_h() -> int:
    valor = politica_actualizaciones().get('edad_minima_h', 24)
    return valor if type(valor) is int and valor >= 0 else 24


def intervalo_actualizaciones_s() -> int:
    valor = politica_actualizaciones().get('intervalo_s', 6 * 3600)
    return valor if type(valor) is int and valor >= 300 else 6 * 3600


def espera_maxima_s() -> int:
    """Cuánto se aplaza como mucho una actualización porque su harness sigue abierto (6 h por defecto)."""
    valor = politica_actualizaciones().get('espera_maxima_con_harness_abierto_h', 6)
    return int(valor * 3600) if isinstance(valor, (int, float)) and valor >= 0 else 6 * 3600


def _espera_agotada(nombre: str, abierto: bool) -> bool:
    """Lleva la cuenta de cuánto tiempo seguido está abierto cada harness.

    El usuario casi siempre tiene algún harness abierto: esperar al reposo dejaba
    actualizaciones sin aplicar indefinidamente. Pasada la espera máxima se actualiza igual,
    sin cerrar ninguna sesión: cada sesión abierta conserva lo que ya cargó (pnpm deja cada
    versión en su carpeta, las skills se cambian de forma atómica y los runtimes conservan la
    anterior) y las sesiones nuevas arrancan con lo nuevo.
    """
    ruta = Path.home() / '.local/state/harness-mantenimiento/aplazamientos.json'
    try:
        datos = json.loads(ruta.read_text())
    except (OSError, ValueError):
        datos = {}
    ahora = time.time()
    if not abierto:
        if datos.pop(nombre, None) is not None:
            ruta.write_text(json.dumps(datos, indent=2))
        return False
    desde = datos.setdefault(nombre, ahora)
    if desde == ahora:
        ruta.parent.mkdir(parents=True, exist_ok=True)
        ruta.write_text(json.dumps(datos, indent=2))
    # reloj: adelantarse cortaría una sesión abierta
    return ahora - desde >= espera_maxima_s()


def candidatas_npm_estables(meta: dict) -> list[str]:
    """Solo el canal latest estable; no confunde una publicación atípica con el canal vigente."""
    patron = r'\d+\.\d+\.\d+'
    latest = meta.get('dist-tags', {}).get('latest', '')
    if not isinstance(latest, str) or not re.fullmatch(patron, latest):
        return []
    clave = lambda v: tuple(map(int, v.split('.')))
    return sorted((v for v, datos in meta.get('versions', {}).items()
                   if re.fullmatch(patron, v) and clave(v) <= clave(latest)
                   and not datos.get('deprecated')), key=clave, reverse=True)

# Se inspeccionan ejecutables y rutas de scripts, nunca texto arbitrario de argumentos.
NOMBRES = {
    'mflux': {'mflux-generate', 'mflux-train', 'mflux-info'},
    '@openai/codex': {'codex'},
    'opencode-ai': {'opencode', 'opencode.exe'},
    '@anthropic-ai/claude-code': {'claude', 'claude.exe'},
    '@qwen-code/qwen-code': {'qwen'},
    '@moonshot-ai/kimi-code': {'kimi'},
    'gentle-pi': {'gentle-shell'},
    '@earendil-works/pi-coding-agent': {'gentle-shell'},
    'omp': {'omp'},
    'mcode': {'mcode'},
    'dsh': {'dsh'},
    'hermes': {'hermes', 'programar'},
}
RUTAS = {
    'mflux': r'/uv/tools/mflux/|/mflux/|/\.local/bin/mflux-[\w.-]+$',
    '@openai/codex': r'@openai[+/]codex(?:@|/)|codex-cli/.*/codex$',
    'opencode-ai': r'/opencode-ai/|/opencode-(?:darwin|linux|windows)',
    '@anthropic-ai/claude-code': r'@anthropic-ai[+/]claude-code(?:@|/)|/claude-code-darwin',
    '@qwen-code/qwen-code': r'@qwen-code[+/]qwen-code(?:@|/)|/qwen-code/(?:bundle|dist)',
    '@moonshot-ai/kimi-code': r'@moonshot-ai[+/]kimi-code(?:@|/)',
    'gentle-pi': r'/gentle-pi/bin/gentle-shell\.mjs$|/pi-coding-agent/dist/bundle/cli\.js$',
    '@earendil-works/pi-coding-agent': r'/gentle-pi/bin/gentle-shell\.mjs$|/pi-coding-agent/dist/bundle/cli\.js$',
    'omp': r'/\.bun/bin/omp$|@oh-my-pi[+/]pi-coding-agent|/pi-coding-agent/dist/cli\.js$',
    'mcode': r'@minimax-ai[+/]code(?:@|/)',
    'dsh': r'/deepseek-harness(?:-versiones/[^/]+)?/apps/cli/(?:lib|src)/bin\.[jt]s$',
    'hermes': r'/hermes-agent/|/hermes_cli/|/(?:\.local|\.venv|venv)/bin/hermes$',
}


class ActualizacionAplazada(RuntimeError):
    pass


def coincide(nombre: str, comando: str) -> bool:
    try:
        args = shlex.split(comando)
    except ValueError:
        return False
    if not args:
        return False
    ejecutable = Path(args[0]).name
    nombres=NOMBRES.get(nombre,{nombre.rsplit('/',1)[-1]})
    patron=RUTAS.get(nombre,re.escape(nombre).replace('/',r'[+/]')+r'(?:@|/)')
    if nombre == "mflux" and ejecutable.startswith("mflux-"):
        return True
    if ejecutable in nombres:
        return True
    if ejecutable in {'env'}:
        args = args[1:]
        if not args:
            return False
        ejecutable = Path(args[0]).name
    if not re.fullmatch(r'(?:node|bun|python(?:\d+(?:\.\d+)?)?|zsh|bash|sh)', ejecutable):
        return bool(re.search(patron, args[0]))
    if any(a in {'-c', '-e', '--eval', '-'} for a in args[1:]):
        return False
    rutas = [a for a in args[1:8] if a.startswith('/') or a.startswith('./')]
    # Los wrappers del usuario invocan el actualizador antes de abrir la sesión.
    # La sesión real se detecta por su proceso upstream, no por ese wrapper padre.
    return any(re.search(patron, a) for a in rutas)


def procesos_uso(nombre: str, aplazable: bool = True) -> list[int] | None:
    # Ejecución manual: HARNESS_IGNORAR_EN_USO="omp,@anthropic-ai/claude-code" ignora esas
    # sesiones abiertas (cargan sus skills al arrancar). Sin la variable no cambia nada.
    if nombre in {n.strip() for n in os.environ.get('HARNESS_IGNORAR_EN_USO', '').split(',') if n.strip()}:
        return []
    try:
        r = subprocess.run(['ps', '-axo', 'pid=,command='], capture_output=True,
                           text=True, timeout=15, check=True)
        pids = []
        for linea in r.stdout.splitlines():
            campos = linea.strip().split(None, 1)
            if len(campos) == 2 and campos[0].isdigit() and int(campos[0]) != os.getpid():
                if coincide(nombre, campos[1]):
                    pids.append(int(campos[0]))
    except Exception:
        return None
    # Abierto más de la espera máxima: una actualización no se aplaza más (ver _espera_agotada).
    # aplazable=False es para decisiones que nunca deben pisar una sesión abierta, como cambiar
    # el perfil compartido de skills de Codex: ahí el proceso abierto cuenta siempre.
    if not aplazable:
        return pids
    return [] if _espera_agotada(nombre, bool(pids)) else pids


def en_uso(nombre: str, aplazable: bool = True) -> bool:
    pids = procesos_uso(nombre, aplazable)
    return pids is None or bool(pids)


@contextlib.contextmanager
def candado(nombre: str, *, compartido: bool = False, esperar: bool = False):
    carpeta = Path.home() / '.local/state/harness-mantenimiento/locks'
    carpeta.mkdir(parents=True, mode=0o700, exist_ok=True)
    with (carpeta / f'{nombre}.lock').open('a') as fh:
        os.chmod(fh.name, 0o600)
        modo = fcntl.LOCK_SH if compartido else fcntl.LOCK_EX
        try:
            fcntl.flock(fh, modo | (0 if esperar else fcntl.LOCK_NB))
        except BlockingIOError:
            yield None
            return
        try:
            yield fh
        finally:
            fcntl.flock(fh, fcntl.LOCK_UN)
