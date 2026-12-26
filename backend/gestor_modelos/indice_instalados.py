"""Índice de lo instalado, con caché persistente: las fichas de Civitai (`*.civitai.json`) de <biblioteca>/imagen y los repos de HF con pesos en
la caché de HF de la biblioteca.

Por qué: `explorar` mira en cada resultado si ya está instalado, y para eso recorría la carpeta de imagen (Civitai)
y listaba la caché de HF en cada llamada. Desde la app ese recorrido llegó a agotar el plazo de 30 s: el hijo quedó parado en `scandir`/`open`
sin red, con la biblioteca frío (USB) o esperando el permiso de volúmenes extraíbles de la app, mientras la misma llamada
desde la terminal tardaba 0,6 s. Ahora:
- `leer()` responde al momento desde `estado/indice-civitai.json`, en ~/.local/state y nunca en la biblioteca. Si es viejo
  (más de 10 min), parcial o no existe, lanza el recálculo en segundo plano y devuelve lo que haya (vacío la primera
  vez): la insignia «instalado» puede llegar con un poco de retraso, pero la consulta nunca espera al disco;
- `anotar(ruta, ficha)` y `anotar_hf(repo)` lo actualizan al descargar, sin esperar al recálculo;
- `recalcular()` recorre la carpeta (sin carpetas ocultas, de runtimes ni de cachés), con cerrojo y prioridad baja.

Lleva la regla con la que se decidió qué está instalado (`pesos_estado.REGLA`). El de otra versión de Brida no vale: no se enseña,
y la primera consulta lo rehace antes de contestar, con un plazo por si el disco no responde.
"""
from __future__ import annotations

import glob
import os
import subprocess
import sys
import time

from . import bibliotecas, funciones_brida, pesos_estado, rutas, util

ARCHIVO = rutas.estado("indice-instalados.json")
DETECTADOS = rutas.estado("detectados.json")   # lo escribe el vigilante: los de la caché que no están en el menú
CERROJO = ARCHIVO + ".lock"
LANZADO = ARCHIVO + ".lanzado"
MAX_EDAD_S = 600
ESPERA_REGLA_S = 10      # lo más que se espera a rehacer un índice hecho con otra regla antes de contestar
RELANZAR_S = 60          # un recálculo lanzado hace menos de esto no se vuelve a lanzar (aunque esté atascado)
VERSION = 1


def _guardado() -> dict | None:
    """Lo que hay en el disco, lo haya decidido la regla que sea."""
    d = util.leer_json(ARCHIVO, None)
    if not isinstance(d, dict) or d.get("version") != VERSION or not isinstance(d.get("sidecars"), list):
        return None
    return d


def vigente() -> dict | None:
    """El índice, si se hizo con la regla de esta Brida."""
    d = _guardado()
    return d if d and d.get("regla") == pesos_estado.REGLA else None


def de_otra_regla() -> bool:
    """Si el índice que hay lo hizo otra versión de Brida, con otra definición de lo que es estar instalado."""
    return vigente() is None and _guardado() is not None


def _vigente(max_edad_s: float, lanzar) -> dict | None:
    """El índice que se puede enseñar. Si no está al día se rehace en segundo plano; solo se espera por el de otra regla."""
    d = vigente()
    if _al_dia(d, max_edad_s):
        return d
    asegurar_recalculo(lanzar)
    if d is None and _guardado() is not None:
        # El plazo cuenta desde que se lanzó: una lista de cincuenta resultados no lo espera cincuenta veces.
        while (d := vigente()) is None and _lanzado_hace(ESPERA_REGLA_S):
            time.sleep(0.05)
    return d


def _lanzado_hace(plazo_s: float) -> bool:
    try:
        return util.reciente(os.path.getmtime(LANZADO), plazo_s)
    except OSError:
        return False


def _al_dia(d: dict | None, max_edad_s: float) -> bool:
    return d is not None and isinstance(d.get("origenes"), dict) and util.reciente(d.get("_t"), max_edad_s) and not d.get("parcial")


def _lanzar() -> None:
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = {**os.environ, "PYTHONPATH": os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*rutas.orden_python("gestor_modelos.indice_instalados", "--recalcular")], cwd=rutas.cwd_seguro(),
                     env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def asegurar_recalculo(lanzar=None) -> bool:
    """Lanza el recálculo de fondo salvo que se haya lanzado hace menos de RELANZAR_S. True si lo lanzó."""
    if _lanzado_hace(RELANZAR_S):
        return False
    try:
        with open(LANZADO, "w", encoding="utf-8") as f:
            f.write(str(time.time()))
    except OSError:
        return False
    (lanzar or _lanzar)()
    return True


def leer(max_edad_s: float = MAX_EDAD_S, lanzar=None) -> list[dict]:
    """Las fichas conocidas, al momento y sin tocar la biblioteca; si la caché es vieja, parcial o falta, recalcula en
    segundo plano."""
    d = _vigente(max_edad_s, lanzar)
    return list(d["sidecars"]) if d else []


def repos_hf(max_edad_s: float = MAX_EDAD_S, lanzar=None) -> set[str]:
    """Repos de HF (en minúsculas) con pesos en la caché local, al momento y sin tocar la biblioteca."""
    d = _vigente(max_edad_s, lanzar)
    return {str(r).lower() for r in (d or {}).get("repos_hf") or []}


def detectados() -> list[dict] | None:
    """Los modelos de la caché que el vigilante encontró fuera del menú. `None` si aún no ha mirado con esta regla."""
    lista = util.leer_json(DETECTADOS, None)
    if not isinstance(lista, list) or any(isinstance(d, dict) and d.get("regla") != pesos_estado.REGLA for d in lista):
        return None
    return [d for d in lista if isinstance(d, dict)]


def origenes() -> dict[str, str]:
    """{repo de HF con un modelo en la caché: modelo del que sale}, según el último recálculo. No lanza otro."""
    guardados = (vigente() or {}).get("origenes")
    return {r: o for r, o in guardados.items() if isinstance(o, str)} if isinstance(guardados, dict) else {}


def _origenes_en_disco(repos: list[str], hubs: list[str]) -> dict[str, str]:
    from . import origen_modelo
    res = {}
    for repo in repos:
        carpetas = [c for hub in hubs
                    for c in sorted(glob.glob(os.path.join(glob.escape(hub), "models--" + repo.replace("/", "--"), "snapshots", "*")))]
        try:
            origen = origen_modelo.de_disco(repo, carpetas)
        except Exception:   # noqa: BLE001 — la ficha la escribe cualquiera: una que no se entiende no tumba el índice
            continue
        if origen:
            res[repo] = origen
    return res


def _instantaneas(hub: str | None = None) -> dict[str, list[str]]:
    """{repo: sus revisiones en todas las cachés} de los modelos de Hugging Face."""
    repos: dict[str, list[str]] = {}
    for cache in [hub] if hub else bibliotecas.hubs():
        for nombre in rutas.scandir_nombres_acotado(cache)[0]:
            if nombre.startswith("models--"):
                base = os.path.join(cache, nombre, "snapshots")
                suyas = [os.path.join(base, r) for r in sorted(rutas.scandir_nombres_acotado(base)[0]) if not r.startswith(".")]
                repos.setdefault(nombre[len("models--"):].replace("--", "/", 1), []).extend(suyas)
    return {repo: suyas for repo, suyas in sorted(repos.items()) if suyas}


def _instantaneas_de(repo: str) -> list[str]:
    """Las revisiones de un solo repositorio, en todas las cachés."""
    bases = [os.path.join(hub, "models--" + repo.replace("/", "--"), "snapshots") for hub in bibliotecas.hubs()]
    return [os.path.join(b, r) for b in bases for r in sorted(rutas.scandir_nombres_acotado(b)[0]) if not r.startswith(".")]


def _estado_de(repo: str, carpetas: list[str]) -> tuple[str, str | None]:
    """El de un repositorio con sus revisiones. Uno del que Brida usa solo una parte está entero cuando está esa parte."""
    estado, papel = pesos_estado.repositorio(carpetas)
    if estado == pesos_estado.A_MEDIAS and funciones_brida.completo(repo):
        estado = pesos_estado.INSTALADO
    return estado, papel


def repos_con_pesos(hub: str | None = None) -> dict[str, str]:
    """{repo: su estado} de los que tienen algún archivo de pesos, sean de un modelo, de una pieza suya o a medias."""
    estados = {repo: _estado_de(repo, suyas) for repo, suyas in _instantaneas(hub).items()}
    return {repo: estado for repo, (estado, papel) in estados.items() if papel or estado != pesos_estado.NO_INSTALADO}


def _enteros(hub: str | None = None) -> list[str]:
    """Los que están instalados. Del que ahora no se puede mirar vale lo último que se supo: su disco puede volver."""
    antes = set((_guardado() or {}).get("repos_hf") or [])
    return [repo for repo, estado in repos_con_pesos(hub).items()
            if estado == pesos_estado.INSTALADO or estado == pesos_estado.NO_SE_SABE and repo in antes]


def _guardar(sidecars: list[dict], parcial: bool = False, repos: list[str] | None = None,
             origenes: dict[str, str] | None = None) -> None:
    d = (vigente() or {}) if repos is None or origenes is None else {}
    repos = list(d.get("repos_hf") or []) if repos is None else repos
    origenes = d.get("origenes") or {} if origenes is None else origenes
    util.guardar_json(ARCHIVO, {"version": VERSION, "regla": pesos_estado.REGLA, "_t": time.time(), "calculado": time.strftime("%F %T"),
                                "parcial": parcial, "sidecars": sidecars, "repos_hf": sorted(set(repos)),
                                "origenes": dict(sorted(origenes.items()))}, 0o600)


def recalcular(raiz: str | None = None, hub: str | None = None) -> list[dict] | None:
    """Recorre la carpeta y guarda. None si ya hay otro recálculo en marcha (cerrojo ocupado)."""
    from .actualizaciones import _sidecars_civitai
    with util.cerrojo(CERROJO, no_bloqueante=True, plazo_s=0.05) as cerrojo:
        if not cerrojo.adquirido:
            return None
        sidecars = _sidecars_civitai(raiz)
        repos = _enteros(hub)
        _guardar(sidecars, repos=repos, origenes=_origenes_en_disco(repos, [hub] if hub else bibliotecas.hubs()))
        return sidecars


def anotar(ruta: str, ficha: dict) -> None:
    """Una ficha recién escrita entra (o se actualiza) en el índice al momento. Nunca lanza."""
    try:
        if not (isinstance(ficha, dict) and isinstance(ficha.get("modelo_id"), int)
                and isinstance(ficha.get("version_id"), int)):
            return
        with util.cerrojo(CERROJO + ".anotar"):
            d = vigente()
            sidecars = [s for s in (d["sidecars"] if d else []) if s.get("_ruta") != ruta]
            sidecars.append({**ficha, "_ruta": ruta})
            # Sin un recorrido completo previo, el índice queda «parcial» y la próxima lectura lo recalcula.
            _guardar(sidecars, parcial=d is None or bool(d.get("parcial")))
    except Exception:   # noqa: BLE001 — el índice nunca rompe una descarga
        pass


def anotar_hf(repo: str) -> None:
    """Un repo de HF recién descargado entra en el índice al momento, si lo que se bajó es un modelo entero. Nunca lanza."""
    try:
        if not isinstance(repo, str) or "/" not in repo:
            return
        if _estado_de(repo, _instantaneas().get(repo, []))[0] != pesos_estado.INSTALADO:
            return
        with util.cerrojo(CERROJO + ".anotar"):
            d = vigente()
            _guardar(list((d or {}).get("sidecars") or []), parcial=d is None or bool(d.get("parcial")),
                     repos=list((d or {}).get("repos_hf") or []) + [repo],
                     origenes={**((d or {}).get("origenes") or {}), **_origenes_en_disco([repo], bibliotecas.hubs())})
    except Exception:   # noqa: BLE001
        pass


if __name__ == "__main__":
    if sys.argv[1:] != ["--recalcular"]:
        raise SystemExit("uso: python3 -m gestor_modelos.indice_instalados --recalcular")
    os.nice(10)
    recalcular()
