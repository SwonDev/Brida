"""Versiones que ofrece el canal: etiquetas y releases de GitHub, ruedas de PyPI, commit fijado y propuestas."""

from __future__ import annotations

import urllib.error
import urllib.request
import re
import subprocess
import time
import unicodedata

from . import util
from . import cliente_github

from .motores_registro import (
    API_GITHUB,
    CANAL_CONGELADA,
    CANAL_FIJADA,
    CANAL_VERIFICADA,
    COMMIT,
    COMPILACION,
    ENTORNO_PYTHON,
    INSTALADOS,
    NOMBRE_SEGURO,
    PYTHON_ENTORNOS,
    SinMotor,
    VERSIONADO_COMPILACIONES,
    VERSION_ESTABLE,
    _clave_version,
    _get_json,
    _numero,
    _sin_v,
    _version_de_etiqueta,
    _version_del_canal,
    base_identidad,
    canal,
    identidad_version,
    nombre_version,
    registro,
    release_es_estable,
    resolver,
)
from .motores_destino import version_instalada
from .motores_vetos import _vetada, pin_revertido, versiones_malas
from .motores_mantenimiento import congelada, ultima_verificada_de, version_fijada_de, version_verificada


def release_estable(ident: str, repo: str, malos, *, abrir=None) -> dict:
    """La release estable más alta de un repo, por el cliente de GitHub (caché y 304): para avisar de los motores
    que instala su propio actualizador. Un motor que el registro declara versionado por compilaciones (`versionado`)
    admite sus compilaciones aunque el feed las marque pre-release; los demás solo ven versiones estables. Devuelve
    solo lo que cambia: {} sin cambios y `limite_hasta` si GitHub limita."""
    try:
        releases, antiguedad = cliente_github.obtener_con_antiguedad(
            f"{API_GITHUB}repos/{repo}/releases?per_page=10", abrir=abrir, plazo=20)
    except urllib.error.HTTPError as e:
        e.close()
        if e.code in (403, 429):
            return {"limite_hasta": time.time() + 3600}
        raise
    if antiguedad is not None:  # 304 o caché servida: nada cambió
        return {}
    versionado = (registro().get(ident) or {}).get("versionado")
    validas = []
    for r in releases:
        etiqueta = str(r.get("tag_name") or "")
        if not NOMBRE_SEGURO.fullmatch(etiqueta) or r.get("draft"):
            continue
        n = _numero(etiqueta)
        if not n or _vetada(nombre_version(etiqueta), malos):
            continue
        if n[0] == "compilacion":
            if versionado == VERSIONADO_COMPILACIONES:  # el registro declara que este motor publica sus compilaciones
                validas.append(((True, n[1]), r))
        elif release_es_estable(r, admite_prerelease=False):
            validas.append(((False, n[1]), r))
    rel = max(validas, key=lambda par: par[0], default=(None, {}))[1]
    # Las notas son Markdown de un tercero: quedan en una línea de texto, sin marcas ni emojis.
    notas = re.sub(r"(?m)^\s*#.*$|[#*`>_|\[\]]+|\([a-z]+://[^)]*\)", " ", (notas_release(rel) or {}).get("texto") or "")
    notas = unicodedata.normalize("NFC", notas)  # compuestas antes de filtrar, o las tildes caerían con «Mn»
    notas = " ".join("".join(c for c in notas if unicodedata.category(c) not in ("So", "Cf", "Mn")).split())
    return {"publicada": rel.get("tag_name"), "fecha": str(rel.get("published_at") or "")[:10] or None,
            "notas": notas[:280] or None}


MAX_NOTAS = 8000


def notas_release(rel) -> dict | None:
    """Las notas de una release de GitHub (su `body`), como texto plano acotado y sin caracteres de control, con el
    enlace a la release. Es Markdown de un tercero: la app lo pinta como texto, nunca como HTML."""
    if not isinstance(rel, dict):
        return None
    cuerpo = rel.get("body") if isinstance(rel.get("body"), str) else ""
    texto = "".join(c for c in cuerpo.replace("\r\n", "\n") if c in "\n\t" or c >= " ").strip()
    texto = re.sub(r"\n{3,}", "\n\n", texto)[:MAX_NOTAS] or None
    url = (
        rel.get("html_url")
        if isinstance(rel.get("html_url"), str)
        and rel["html_url"].startswith("https://github.com/")
        and len(rel["html_url"]) <= 500
        else None
    )
    if not texto and not url:
        return None
    return {
        "fuente": "github",
        "titulo": (str(rel.get("name") or rel.get("tag_name") or "")[:200] or None),
        "texto": texto,
        "url": url,
        "fecha": rel.get("published_at") if isinstance(rel.get("published_at"), str) else None,
    }


# Listados de etiquetas y releases por pasada: una consulta por repo y canal, no una por versión.
_LISTADOS: dict[tuple[str, bool], tuple[float, dict]] = {}


CACHE_CANAL_S = 300


def limpiar_cache_canal() -> None:
    """Vacía la caché de listados para que una pasada nueva vea etiquetas y releases recién publicados."""
    _LISTADOS.clear()


def _etiquetas_repo(repo: str) -> list[dict]:
    """Etiquetas con sus commits: `git ls-remote` primero (sin API); la API de respaldo si ls-remote falla."""
    try:
        refs = cliente_github.ls_remote(f"https://github.com/{repo}", "refs/tags/*")
    except (RuntimeError, OSError, subprocess.SubprocessError):
        refs = {}
    if refs:
        # Una etiqueta anotada publica dos refs; la que acaba en «^{}» va después y trae el commit.
        commits = {r[len("refs/tags/"):].removesuffix("^{}"): sha for r, sha in sorted(refs.items())}
        return [{"name": nombre, "commit": {"sha": sha}} for nombre, sha in commits.items()]
    return cliente_github.obtener(f"{cliente_github.API_GITHUB}repos/{repo}/tags?per_page=100") or []


def _listados(repo: str, incluir_beta: bool) -> dict:
    clave = (repo, bool(incluir_beta))
    guardado = _LISTADOS.get(clave)
    if guardado and time.monotonic() - guardado[0] < CACHE_CANAL_S:
        return guardado[1]
    tags = _etiquetas_repo(repo)
    try:
        rels = _get_json(f"https://api.github.com/repos/{repo}/releases?per_page=100")
    except Exception:  # noqa: BLE001 - la lista de releases solo aporta fecha y notas: sin ella, la etiqueta vale
        rels = []
    indice = {}
    for rel in rels if isinstance(rels, list) else []:
        if isinstance(rel, dict) and rel.get("tag_name"):
            indice[str(rel["tag_name"])] = rel
    datos = {"tags": tags if isinstance(tags, list) else [], "releases": indice}
    _LISTADOS[clave] = (time.monotonic(), datos)
    return datos


def _etiquetas_utiles(origen: dict, incluir_beta: bool) -> list[dict]:
    """Etiquetas de nombre seguro que el canal admite, solo las del `prefijo_etiqueta` si el repositorio publica
    varios paquetes. Una etiqueta con release en borrador o marcada pre-release no
    entra en el canal estable aunque su nombre parezca estable."""
    res = []
    repo = origen["repo"]
    for tag in _listados(repo, incluir_beta)["tags"]:
        nombre = str((tag or {}).get("name") or "")
        if not nombre.startswith(origen.get("prefijo_etiqueta") or ""):
            continue
        version = _version_de_etiqueta(origen, nombre)
        if not NOMBRE_SEGURO.fullmatch(nombre) or not _version_del_canal(version, incluir_beta):
            continue
        rel = _listados(repo, incluir_beta)["releases"].get(nombre)
        if rel and (rel.get("draft") or (rel.get("prerelease") and not incluir_beta)):
            continue
        res.append(tag)
    return res


def _info_etiqueta(m: dict, repo: str, tag: dict, incluir_beta: bool) -> dict:
    """La ficha de una etiqueta: commit verificado (una etiqueta movida falla cerrado), release si la tiene y notas."""
    nombre = str(tag["name"])
    rel = _listados(repo, incluir_beta)["releases"].get(nombre) or {}
    declarado = str(((tag.get("commit") or {}).get("sha")) or "").lower()
    commit = str((_get_json(f"https://api.github.com/repos/{repo}/commits/{nombre}") or {}).get("sha") or "").lower()
    if not COMMIT.fullmatch(commit):
        raise SinMotor(f"{m['nombre']} {nombre}: no se pudo resolver el commit de la etiqueta; no se instala")
    if declarado and declarado != commit:
        raise SinMotor(
            f"{m['nombre']} {nombre}: la etiqueta apunta a {declarado[:12]} y el commit es "
            f"{commit[:12]}; se movió, no se instala"
        )
    url = f"https://github.com/{repo}/releases/tag/{nombre}" if rel else f"https://github.com/{repo}/tree/{nombre}"
    return {
        "version": _version_de_etiqueta(m.get("origen"), nombre),
        "asset": f"{repo.split('/')[1]}-{nombre}",
        "tipo": "github-tag",
        "url": url,
        "tam": 0,
        "sha256": None,
        "commit": commit,
        "publicada": rel.get("published_at"),
        "notas": notas_release(rel),
    }


def _nombre_etiqueta(origen: dict, version: str) -> str:
    """La etiqueta del repositorio que publica `version`: con su prefijo y con `v` si es una estable sin ella."""
    con_v = version if version.startswith("v") or not VERSION_ESTABLE.fullmatch(version) else f"v{version}"
    return (origen.get("prefijo_etiqueta") or "") + con_v


def _etiqueta_exacta(m: dict, origen: dict, version: str) -> dict:
    """Ficha de una etiqueta concreta, exista o no release. La usa el canal cuando no queda ninguna sin vetar y la
    propuesta de una versión elegida a mano (la vuelta a probar tras un veto)."""
    repo = origen["repo"]
    version = str(version or "")
    nombre = _nombre_etiqueta(origen, version)
    version = nombre.removeprefix(origen.get("prefijo_etiqueta") or "")
    if not NOMBRE_SEGURO.fullmatch(nombre) or not _version_del_canal(version, True):
        raise SinMotor(f"{m['nombre']}: «{version}» no es una etiqueta válida")
    tag = next((t for t in _listados(repo, True)["tags"] if str((t or {}).get("name") or "") == nombre), None)
    if tag is None:
        raise SinMotor(f"{m['nombre']}: la etiqueta {nombre} no existe en {repo}")
    rel = _listados(repo, True)["releases"].get(nombre) or {}
    if rel.get("draft"):
        raise SinMotor(f"{m['nombre']} {nombre}: la release está en borrador; no se instala")
    return _info_etiqueta(m, repo, tag, True)


def etiqueta_exacta(ident: str, version: str) -> dict:
    """Ficha de una versión concreta de un motor de etiquetas, para la propuesta con versión."""
    ident = resolver(ident)
    m = registro().get(ident) or {}
    origen = m.get("origen") or {}
    if origen.get("tipo") != "github-tag":
        raise SinMotor(f"{m.get('nombre', ident)}: su origen no es una etiqueta de GitHub; no admite versión elegida")
    return _etiqueta_exacta(m, origen, version)


def version_exacta(ident: str, version: str) -> dict:
    """Ficha de cualquier versión concreta del registro, para la reprueba de un veto: etiqueta, commit fijado,
    release o rueda. Mantiene la integridad de cada vía (commit de 40 hex, digest publicado o fijado)."""
    ident = resolver(ident)
    m = registro().get(ident) or {}
    origen = m.get("origen") or {}
    tipo = origen.get("tipo")
    version = str(version or "")
    if not NOMBRE_SEGURO.fullmatch(version) or ".." in version:
        raise SinMotor(f"{m.get('nombre', ident)}: «{version}» no es un nombre de versión válido")
    if tipo == "github-tag":
        return _etiqueta_exacta(m, origen, version)
    if tipo == "github-commit":
        corto = base_identidad(version)[2:] if re.fullmatch(r"c-[0-9a-f]{7,40}(\+[A-Za-z0-9.-]+)?", version) else ""
        if not corto:
            raise SinMotor(f"{m.get('nombre', ident)}: {version} no es un commit corto de este motor")
        repo = origen["repo"]
        sha = str((_get_json(f"https://api.github.com/repos/{repo}/commits/{corto}") or {}).get("sha") or "").lower()
        if not COMMIT.fullmatch(sha) or not sha.startswith(corto):
            raise SinMotor(f"{m.get('nombre', ident)} {version}: GitHub no confirma el commit; no se reprueba")
        return {
            "version": version,
            "asset": f"{repo.split('/')[1]}-{version}",
            "tipo": "github-commit",
            "url": f"https://github.com/{repo}/commit/{sha}",
            "tam": _bytes_cadena(origen),
            "sha256": None,
            "commit": sha,
            "publicada": None,
        }
    if tipo == "github-release":
        return _release_exacta(m, origen, re.compile(origen["asset"]), version)
    if tipo == "pypi":
        paquete = origen["paquete"]
        v = _sin_v(version[1:] if version.startswith("v") else version)
        if not VERSION_ESTABLE.fullmatch(v):
            raise SinMotor(f"{m.get('nombre', ident)}: {version} no es una versión estable de PyPI")
        datos = _get_json(f"https://pypi.org/pypi/{paquete}/{v}/json")
        if str((datos.get("info") or {}).get("version") or "") != v:
            raise SinMotor(f"{m.get('nombre', ident)}: PyPI no devuelve la versión {v}; no se reprueba")
        info = _rueda_pypi(m, paquete, v, datos.get("urls") or [])
        info["sha256"] = _digest_esperado_pypi(m, origen, info)
        return info
    raise SinMotor(f"{m.get('nombre', ident)}: origen «{tipo}» sin versión exacta que reprobar")


def _ultima_etiqueta(m: dict, origen: dict, malos: set, incluir_beta: bool = False, ident: str | None = None) -> dict:
    """La última etiqueta estable del canal, también las que aún no tienen release.

    Se listan las etiquetas del repositorio (no `releases/latest`, que solo ve la última publicada), se descartan las
    vetadas y las que no son del canal, y se elige la mayor por versión. El commit se resuelve y se verifica contra la
    etiqueta. Si todas las estables están vetadas, se mantiene la instalada (o la última que pasó el humo) y, si no hay
    ninguna, se falla con un mensaje legible."""
    def version(t: dict) -> str:
        return _version_de_etiqueta(origen, str(t.get("name") or ""))

    utiles = [t for t in _etiquetas_utiles(origen, incluir_beta) if not {version(t), _sin_v(version(t))} & set(malos)]
    if utiles:
        return _info_etiqueta(m, origen["repo"], max(utiles, key=lambda t: _clave_version(version(t))), incluir_beta)
    instalada = version_instalada(ident) if ident else None
    if not instalada and ident:
        # Sin enlace «actual» (runtime perdido o sin montar), la memoria del registro es la última que pasó el humo.
        instalada = ((util.leer_json(INSTALADOS, {}) or {}).get(ident) or {}).get("version")
    if instalada and not _vetada(instalada, malos, ident):
        try:
            return {
                **_etiqueta_exacta(m, origen, instalada),
                "canal": "instalada",
                "motivo": "no hay etiquetas estables sin vetar; se mantiene la instalada",
            }
        except SinMotor:
            pass
    raise SinMotor(
        f"{m['nombre']}: todas las etiquetas estables están anotadas como malas o no valen para el "
        f"canal; no se instala ninguna"
    )


def _versiones_instaladas(ident: str) -> list[str]:
    """Versiones propias conocidas, de la más reciente buena a la más antigua: la activa y la memoria del registro."""
    fila = (util.leer_json(INSTALADOS, {}) or {}).get(ident) or {}
    orden = []
    for v in (
        version_instalada(ident),
        fila.get("version"),
        fila.get("verificada"),
        fila.get("verificada_anterior"),
        *reversed(fila.get("versiones") or []),
    ):
        if isinstance(v, str) and v and v not in orden and NOMBRE_SEGURO.fullmatch(v) and ".." not in v:
            orden.append(v)
    return orden


def _version_anterior_buena(ident: str | None, malos: set, *, excluir: str) -> str | None:
    """La última versión buena anterior a una vetada: la activa o la que quedó en la memoria del registro, nunca la
    propia vetada ni otra vetada. Es la vuelta sola que pide el pin de Haru cuando su humo falla."""
    if not ident:
        return None
    for version in _versiones_instaladas(ident):
        if version != excluir and not _vetada(version, malos, ident):
            return version
    return None


def _commit_de_version(ident: str, repo: str, version: str) -> str:
    """Commit de 40 hexadecimales de una versión `c-<corto>` ya instalada: del estado si lo tiene y, si no, de la API."""
    fila = (util.leer_json(INSTALADOS, {}) or {}).get(ident) or {}
    guardado = str(fila.get("commit") or "").lower()
    if base_identidad(fila.get("version")) == base_identidad(version) and COMMIT.fullmatch(guardado):
        return guardado
    corto = base_identidad(version)[2:] if re.fullmatch(r"c-[0-9a-f]{7,40}(\+[A-Za-z0-9.-]+)?", version) else ""
    if not corto:
        raise SinMotor(f"{ident}: la versión anterior {version} no tiene un commit que resolver")
    resuelto = str((_get_json(f"https://api.github.com/repos/{repo}/commits/{corto}") or {}).get("sha") or "").lower()
    if not COMMIT.fullmatch(resuelto) or not resuelto.startswith(corto):
        raise SinMotor(f"{ident}: GitHub no confirma el commit de la versión anterior {version}; no se ofrece")
    return resuelto


def _bytes_cadena(origen: dict) -> int:
    """Lo que baja un motor que se compila aquí: su cadena. Su código no se sabe antes cuánto ocupa."""
    return int(((origen.get("compilacion") or {}).get("cadena") or {}).get("bytes") or 0)


def _commit_fijado(m: dict, origen: dict, malos: set, ident: str | None = None) -> dict:
    """Seed-VC: un repo sin etiquetas (archivado) se instala desde UN commit fijado en el registro. Se comprueba en la API
    de GitHub que existe y, al instalar, que `git rev-parse HEAD` da ese mismo commit.

    Si el humo del pin falló antes, `pin_revertido` devuelve el commit al que vuelve el canal; manda sobre el del
    registro mientras no se retire la reversión (`restaurar_pin` o la rehabilitación del commit malo). El commit malo
    sigue en `malos`, así que no se reintenta por accidente.

    Si la versión que toca ofrecer está vetada y no hay reversión que la evite, el canal ofrece sola la última versión
    buena anterior (la que sigue instalada), con su commit, en vez de dejar el motor sin nada que ofrecer.

    La versión es la identidad compuesta del registro (`c-8db7003+t2.15`): el mismo código con otras dependencias es
    otra versión, así que un veto del entorno viejo no la bloquea y la instalación vieja migra sola.
    """
    repo = origen["repo"]
    vuelta = pin_revertido(ident) if isinstance(ident, str) and ident else None
    commit = str(vuelta or origen.get("commit") or "").lower()
    if not COMMIT.fullmatch(commit):
        raise SinMotor(f"{m['nombre']}: el registro no fija un commit de 40 hexadecimales")
    # La identidad lleva el sufijo de dependencias del registro cuando lo declara; si cambian (torch 2.8 → 2.15) la
    # identidad cambia y el veto de la vieja no alcanza a la nueva.
    version = identidad_version(m, f"c-{commit[:7]}")
    if _vetada(version, malos, ident if isinstance(ident, str) else None):
        anterior = _version_anterior_buena(ident if isinstance(ident, str) else "", malos, excluir=version)
        if not anterior:
            raise SinMotor(
                f"{m['nombre']} {version} está vetada y no hay una versión anterior buena instalada; no se instala"
                + ("; el pin ya se revirtió" if vuelta else "")
            )
        commit_anterior = _commit_de_version(ident or "", repo, base_identidad(anterior))
        return {
            "version": anterior,
            "asset": f"{repo.split('/')[1]}-{anterior}",
            "tipo": "github-commit",
            "url": f"https://github.com/{repo}/commit/{commit_anterior}",
            "tam": _bytes_cadena(origen),
            "sha256": None,
            "commit": commit_anterior,
            "publicada": None,
            "canal": "anterior",
            "motivo": f"{version} está vetada; se ofrece la última versión buena anterior",
        }
    if (
        str((_get_json(f"https://api.github.com/repos/{repo}/commits/{commit}") or {}).get("sha") or "").lower()
        != commit
    ):
        raise SinMotor(f"{m['nombre']}: GitHub no confirma el commit fijado; no se instala")
    return {
        "version": version,
        "asset": f"{repo.split('/')[1]}-{version}",
        "tipo": "github-commit",
        "url": f"https://github.com/{repo}/commit/{commit}",
        "tam": _bytes_cadena(origen),
        "sha256": None,
        "commit": commit,
        "publicada": None,
    }


def _rueda_sirve_al_python(nombre: str, m: dict) -> bool:
    """Si las etiquetas de la rueda admiten el Python del entorno del motor (`origen.python_binario`, o 3.12).
    Las ruedas compiladas se publican una por versión de Python: la primera de la lista no tiene por qué servir."""
    pedido = re.search(r"3\.(\d+)\Z", str((m.get("origen") or {}).get("python_binario") or PYTHON_ENTORNOS))
    etiquetas = nombre.removesuffix(".whl").split("-")
    if pedido is None or len(etiquetas) < 5:
        return True
    menor, abi = int(pedido.group(1)), etiquetas[-2]
    for etiqueta in etiquetas[-3].split("."):
        cp = re.fullmatch(r"cp3(\d+)", etiqueta)
        if cp is None or int(cp.group(1)) == menor or (abi == "abi3" and int(cp.group(1)) <= menor):
            return True
    return False


def _rueda_pypi(m: dict, paquete: str, version: str, archivos: list) -> dict:
    """La rueda de `version` que sirve a este Mac, con su sha256 publicado por PyPI (`archivos` es la lista de
    ficheros de esa release). Sin rueda válida no hay instalación."""
    norma = re.sub(r"[-_.]+", "_", paquete).lower()
    for f in archivos:
        nombre = str(f.get("filename") or "")
        sha = str((f.get("digests") or {}).get("sha256") or "").lower()
        if (
            f.get("packagetype") == "bdist_wheel"
            and not f.get("yanked")
            and re.fullmatch(r"[0-9a-f]{64}", sha)
            and nombre.lower().startswith(f"{norma}-{version}-")
            and (nombre.endswith("-py3-none-any.whl") or re.search(r"macosx_\d+_\d+_(arm64|universal2)\.whl$", nombre))
            and _rueda_sirve_al_python(nombre, m)
            and str(f.get("url") or "").startswith("https://files.pythonhosted.org/packages/")
        ):
            return {
                "version": version,
                "asset": nombre,
                "tipo": "pypi",
                "url": f["url"],
                "tam": int(f.get("size") or 0),
                "sha256": sha,
                "commit": None,
                "publicada": f.get("upload_time_iso_8601"),
            }
    raise SinMotor(f"{m['nombre']} {version}: no hay una rueda para este Mac con sha256 publicado; no se instala")


SHA256_RUEDA = re.compile(r"[0-9a-f]{64}\Z")


REPO_GITHUB_HTTPS = re.compile(r"https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\Z")


def sha256_rueda_fijada(origen: dict, nombre: str, version: str | None = None) -> str | None:
    """El SHA-256 que el registro guarda para la rueda, si lo declara. Es un dato validado (64 hexadecimales), no una
    nota del catálogo: la instalación lo exige igual al artefacto descargado y la propuesta lo ata en su huella. En el
    canal de la última estable es el de `ultima_verificada`: a otra `version` no le corresponde ninguno."""
    fijada = origen.get("sha256_rueda")
    if fijada is None:
        return None
    if not isinstance(fijada, str) or not SHA256_RUEDA.fullmatch(fijada.lower()):
        raise SinMotor(f"{nombre}: origen.sha256_rueda no es un sha256 de 64 hexadecimales")
    if version is not None and canal(origen) == CANAL_VERIFICADA and _sin_v(version) != ultima_verificada_de(origen, nombre):
        return None
    return fijada.lower()


def attestacion_pep740_esperada(origen: dict, nombre: str) -> dict | None:
    """MOTOR-RAPID: la identidad esperada de la atestación PEP 740 (el repo oficial que la publica), si el registro
    la declara. Se valida aquí para que la propuesta y la instalación fallen cerrado antes de descargar nada."""
    att = origen.get("attestacion_pep740")
    if att is None:
        return None
    if not isinstance(att, dict):
        raise SinMotor(f"{nombre}: origen.attestacion_pep740 no es un objeto")
    repo = str(att.get("repositorio") or "")
    if not REPO_GITHUB_HTTPS.fullmatch(repo):
        raise SinMotor(f"{nombre}: origen.attestacion_pep740.repositorio no es una URL de GitHub válida")
    return {"repositorio": repo}


def _rueda_anterior(m: dict, origen: dict, vetada: str, malos: set, ident: str | None) -> dict:
    """La vuelta sola cuando la rueda que tocaba está vetada: la última buena anterior, y solo con la integridad que
    ya se verificó (la que quedó en el estado al instalarla). Sin ella, con un pin de rueda, falla cerrado."""
    paquete = origen["paquete"]
    anterior = _version_anterior_buena(ident, malos, excluir=vetada)
    if not anterior:
        raise SinMotor(f"{m['nombre']} {vetada}: anotada como mala y sin una versión anterior buena; no se instala")
    datos = _get_json(f"https://pypi.org/pypi/{paquete}/{anterior}/json")
    if str((datos.get("info") or {}).get("version") or "") != anterior:
        raise SinMotor(f"{m['nombre']}: PyPI no devuelve la versión anterior {anterior}; no se ofrece")
    info = _rueda_pypi(m, paquete, anterior, datos.get("urls") or [])
    fila = (util.leer_json(INSTALADOS, {}) or {}).get(ident or "") or {}
    esperado = str(fila.get("sha256") or "").lower() if fila.get("version") == anterior else ""
    if origen.get("sha256_rueda") and not esperado:
        raise SinMotor(f"{m['nombre']} {anterior}: el pin de la rueda no cubre una versión anterior; no se ofrece")
    if esperado and info["sha256"] != esperado:
        raise SinMotor(f"{m['nombre']} {anterior}: el sha256 publicado no coincide con el verificado; no se ofrece")
    return {**info, "canal": "anterior", "motivo": f"{vetada} está vetada; se ofrece la última versión buena anterior"}


def _ultima_pypi(m: dict, origen: dict, malos: set, incluir_beta: bool = False, ident: str | None = None) -> dict:
    """La versión de PyPI del canal, con rueda pura (`py3-none-any`) o de macOS arm64 y su sha256.

    `fijada` pide esa release exacta y jamás ofrece otra. `ultima-estable-verificada` elige la última estable con
    rueda y hash y nunca baja de `ultima_verificada` (si el listado no la trae, se pide su release exacta). El canal
    `estable` conserva el comportamiento anterior: la última que publica PyPI, sin pre-releases salvo Beta.

    Si lo que tocaba ofrecer (el pin o el suelo verificado) está vetado, se vuelve a la última rueda buena anterior
    (`_rueda_anterior`)."""
    paquete = origen["paquete"]
    canal_m = canal(origen)
    if canal_m in (CANAL_FIJADA, CANAL_CONGELADA):
        fijada = version_fijada_de(origen, m["nombre"])
        if fijada is None:
            raise SinMotor(f"{m['nombre']}: el canal {canal_m} exige version_fijada")
        version = _sin_v(fijada)
        if not VERSION_ESTABLE.fullmatch(version):
            raise SinMotor(f"{m['nombre']}: version_fijada no es una versión estable")
        if _vetada(version, malos, ident):
            if canal_m == CANAL_CONGELADA:  # una congelación es una decisión explícita: no se mueve ni se sustituye
                raise SinMotor(f"{m['nombre']} {version}: anotada como mala")
            return _rueda_anterior(m, origen, version, malos, ident)
        datos = _get_json(f"https://pypi.org/pypi/{paquete}/{version}/json")
        if str((datos.get("info") or {}).get("version") or "") != version:
            raise SinMotor(f"{m['nombre']}: PyPI no devuelve la versión fijada {version}; no se instala")
        return _rueda_pypi(m, paquete, version, datos.get("urls") or [])
    datos = _get_json(f"https://pypi.org/pypi/{paquete}/json")
    if canal_m == CANAL_VERIFICADA:
        piso = ultima_verificada_de(origen, m["nombre"])
        if piso is None:
            raise SinMotor(f"{m['nombre']}: el canal {CANAL_VERIFICADA} exige ultima_verificada")
        candidatas = [
            v
            for v in (datos.get("releases") or {})
            if _version_del_canal(v, incluir_beta) and not _vetada(v, malos, ident)
        ]
        version = max(candidatas, key=_clave_version) if candidatas else ""
        if not version or _clave_version(version) < _clave_version(piso):
            version = _sin_v(piso)
            if _vetada(version, malos, ident):
                return _rueda_anterior(m, origen, version, malos, ident)
            datos = _get_json(f"https://pypi.org/pypi/{paquete}/{version}/json")
            if str((datos.get("info") or {}).get("version") or "") != version:
                raise SinMotor(f"{m['nombre']}: PyPI no devuelve la versión verificada {version}; no se instala")
            return _rueda_pypi(m, paquete, version, datos.get("urls") or [])
        return _rueda_pypi(m, paquete, version, (datos.get("releases") or {}).get(version) or [])
    if incluir_beta:
        candidatas = [v for v in (datos.get("releases") or {}) if _version_del_canal(v, True) and v not in malos]
        version = max(candidatas, key=_clave_version) if candidatas else ""
    else:
        version = str((datos.get("info") or {}).get("version") or "")
    if not _version_del_canal(version, incluir_beta) or _vetada(version, malos, ident):
        raise SinMotor(
            f"{m['nombre']}: la última versión de PyPI ({version or '?'}) no vale para el canal o está "
            f"anotada como mala"
        )
    return _rueda_pypi(m, paquete, version, (datos.get("releases") or {}).get(version) or [])


def _info_asset(rel: dict, a: dict, version: str) -> dict:
    return {
        "version": version,
        "asset": a["name"],
        "url": a["browser_download_url"],
        "tam": int(a.get("size") or 0),
        "sha256": a["digest"][7:].lower(),
        "publicada": rel.get("published_at"),
        "notas": notas_release(rel),
    }


def _asset_con_digest(rel: dict, patron) -> dict | None:
    for a in rel.get("assets") or []:
        if patron.fullmatch(a.get("name") or "") and str(a.get("digest") or "").startswith("sha256:"):
            return a
    return None


def _release_exacta(m: dict, origen: dict, patron, version: str) -> dict:
    """La release de una versión concreta (la congelada, o la última verificada si el canal no ofrece nada mejor)."""
    etiqueta = _nombre_etiqueta(origen, version)
    version = _sin_v(version)
    rel = _get_json(f"https://api.github.com/repos/{origen['repo']}/releases/tags/{etiqueta}")
    if rel.get("draft"):
        raise SinMotor(f"{m['nombre']} {version}: la release está en borrador; no se instala")
    # Quien numera sus compilaciones las publica todas como previas: fijada una por su etiqueta, la marca no dice nada.
    compilacion = m.get("versionado") == VERSIONADO_COMPILACIONES and COMPILACION.fullmatch(version)
    if rel.get("prerelease") and not compilacion:
        raise SinMotor(f"{m['nombre']} {version}: la release está marcada como pre-release; no se instala")
    a = _asset_con_digest(rel, patron)
    if not a:
        raise SinMotor(f"{m['nombre']} {version}: la release no publica el artefacto con hash; no se instala")
    info = _info_asset(rel, a, version)
    # Fijada también la huella, manda la del registro: quien pudiera cambiar la release no puede cambiar lo que se instala.
    if origen.get("sha256") and _sin_v(str(origen.get("version_fijada") or "")) == version and info["sha256"] != origen["sha256"]:
        raise SinMotor(f"{m['nombre']} {version}: la release no es la que fija el registro; no se instala")
    return info


def _ultima_fijada(ident: str, m: dict, origen: dict, patron, malos: set, incluir_beta: bool) -> dict:
    """Release del canal cuando hay pin o congelación. `fijada`/`congelada` piden la etiqueta exacta (sin red de más
    ni otra oferta). `ultima-estable-verificada` elige la mejor estable con digest que no esté anotada como mala y
    nunca por debajo de la última verificada (estado o `ultima_verificada`). Las RC, dev y post no entran en el canal
    estable aunque GitHub no las marque como pre-release."""
    canal_m = canal(origen)
    fijada = version_fijada_de(origen, m["nombre"])
    motivo = congelada(origen)
    if canal_m == CANAL_CONGELADA:
        if fijada is None:
            raise SinMotor(f"{m['nombre']}: una congelación exige version_fijada")
        return {**_release_exacta(m, origen, patron, fijada), "canal": CANAL_CONGELADA, "motivo": motivo}
    if canal_m == CANAL_FIJADA:
        if fijada is None:
            raise SinMotor(f"{m['nombre']}: el canal fijado exige version_fijada")
        if _vetada(fijada, malos, ident):
            anterior = _version_anterior_buena(ident, malos, excluir=_sin_v(fijada))
            if not anterior:
                raise SinMotor(f"{m['nombre']} {fijada}: anotada como mala y sin una versión anterior buena")
            motivo_pin = f"{fijada} está vetada; se ofrece la última versión buena anterior"
            return {**_release_exacta(m, origen, patron, anterior), "canal": "anterior", "motivo": motivo_pin}
        return {**_release_exacta(m, origen, patron, fijada), "canal": CANAL_FIJADA, "fijada": fijada}
    verificada = version_verificada(ident) or ultima_verificada_de(origen, m["nombre"])
    if verificada is None:
        raise SinMotor(f"{m['nombre']}: el canal {CANAL_VERIFICADA} exige ultima_verificada")
    compilaciones = m.get("versionado") == VERSIONADO_COMPILACIONES
    if COMPILACION.fullmatch(verificada) and not compilaciones:
        raise SinMotor(f"{m['nombre']}: {verificada} no es una versión estable y el registro no declara compilaciones")
    mejor = None
    for rel in _get_json(f"https://api.github.com/repos/{origen['repo']}/releases?per_page=20"):
        etiqueta = str(rel.get("tag_name") or "")
        version = _sin_v(_version_de_etiqueta(origen, etiqueta))
        if (
            rel.get("draft")
            or etiqueta in malos
            or version in malos
            or (rel.get("prerelease") and not incluir_beta)
            or not (
                _version_del_canal(version, incluir_beta)
                or (compilaciones and COMPILACION.fullmatch(version))
            )
        ):
            continue
        a = _asset_con_digest(rel, patron)
        if a and (mejor is None or _clave_version(version) > _clave_version(mejor[0])):
            mejor = (version, rel, a)
    motivo_anterior = None
    if mejor is not None and _clave_version(mejor[0]) >= _clave_version(verificada):
        info = _info_asset(mejor[1], mejor[2], mejor[0])
    elif _vetada(verificada, malos, ident):
        # La fijada (o la última verificada) está vetada por un humo fallido; se ofrece sola la última buena
        # anterior en lugar de dejar el motor sin candidato.
        motivo_anterior = f"{verificada} está vetada; se ofrece la última versión buena anterior"
        if mejor is not None:
            info = _info_asset(mejor[1], mejor[2], mejor[0])
        else:
            anterior = _version_anterior_buena(ident, malos, excluir=_sin_v(verificada))
            if not anterior:
                raise SinMotor(
                    f"{m['nombre']} {verificada}: está vetada y no hay una versión anterior buena "
                    f"instalada; no se instala"
                )
            info = _release_exacta(m, origen, patron, anterior)
            return {**info, "canal": CANAL_VERIFICADA, "verificada": info["version"], "motivo": motivo_anterior}
    else:
        info = _release_exacta(m, origen, patron, verificada)
    return {
        **info,
        "canal": CANAL_VERIFICADA,
        "verificada": info["version"] if motivo_anterior else verificada,
        **({"motivo": motivo_anterior} if motivo_anterior else {}),
    }


def ultima_version(ident: str, *, incluir_beta: bool = False, malos: set | None = None) -> dict:
    """Última release del canal (Estable por defecto: sin borradores ni pre-releases) con asset y `digest`. Con
    `malos` se resuelve contra ese conjunto en vez de leer los vetos: `set()` da la versión que habría sin ellos."""
    m = registro()[ident]
    origen = m.get("origen") or {}
    if ident == "uzu":
        from . import lanzador_uzu

        return lanzador_uzu.ultima_version(incluir_beta=incluir_beta, malos=malos)
    if origen.get("tipo") in ENTORNO_PYTHON:
        malos = versiones_malas(ident) if malos is None else malos
        if origen["tipo"] == "github-commit":  # un commit fijado no tiene canal: es el pin del registro
            return _commit_fijado(m, origen, malos, ident)
        return (
            _ultima_etiqueta(m, origen, malos, incluir_beta, ident)
            if origen["tipo"] == "github-tag"
            else _ultima_pypi(m, origen, malos, incluir_beta, ident)
        )
    if origen.get("tipo") != "github-release":
        raise SinMotor(f"{m['nombre']}: origen «{origen.get('tipo')}» no admite instalación automática")
    patron = re.compile(origen["asset"])
    malos = versiones_malas(ident) if malos is None else malos
    if canal(origen) in (CANAL_FIJADA, CANAL_CONGELADA, CANAL_VERIFICADA):
        return _ultima_fijada(ident, m, origen, patron, malos, incluir_beta)
    for rel in _get_json(f"https://api.github.com/repos/{origen['repo']}/releases?per_page=20"):
        etiqueta = str(rel.get("tag_name") or "")
        if rel.get("draft") or _version_de_etiqueta(origen, etiqueta) in malos:
            continue
        if not incluir_beta:
            # Magnitude declara un prefijo de etiqueta en su registro; la semver de la release vive tras él.
            release_para_canal = {**rel, "tag_name": _version_de_etiqueta(origen, etiqueta)}
            if not release_es_estable(release_para_canal):
                continue
        for a in rel.get("assets") or []:
            if patron.fullmatch(a.get("name") or "") and str(a.get("digest") or "").startswith("sha256:"):
                return {
                    "version": rel["tag_name"],
                    "asset": a["name"],
                    "url": a["browser_download_url"],
                    "tam": int(a.get("size") or 0),
                    "sha256": a["digest"][7:].lower(),
                    "publicada": rel.get("published_at"),
                    "notas": notas_release(rel),
                }
    raise SinMotor(f"{m['nombre']}: no hay ninguna release estable con hash publicado; no se instala")


def desfase_fijada(ident: str) -> dict | None:
    """Para un motor con canal `fijada` de PyPI: la última estable estrictamente posterior a su `version_fijada`,
    con la rueda y el digest que PyPI publica para ella. Sirve al aviso de «versión fijada atrasada»: una versión
    fijada no puede quedarse atrás sin que la ficha lo muestre con su motivo. Devuelve None si el origen no es un
    pin de PyPI, si no hay nada posterior, o si lo posterior no trae rueda válida para este Mac. El sha256 viaja
    para que la instalación verifique la rueda nueva, y la identidad de atestación del registro queda disponible
    para comprobar la atestación PEP 740 al instalar."""
    m = registro().get(resolver(ident)) or {}
    origen = m.get("origen") or {}
    try:
        if canal(origen) != CANAL_FIJADA or origen.get("tipo") != "pypi":
            return None
        fijada = version_fijada_de(origen, m.get("nombre") or ident)
    except SinMotor:
        return None
    if fijada is None:
        return None
    paquete = origen.get("paquete")
    if not isinstance(paquete, str) or not paquete:
        return None
    datos = _get_json(f"https://pypi.org/pypi/{paquete}/json")
    releases = datos.get("releases") or {}
    malos = versiones_malas(ident)
    candidatas = [v for v in releases
                  if _version_del_canal(v, False) and not _vetada(v, malos, ident)
                  and _clave_version(v) > _clave_version(_sin_v(fijada))]
    for version in sorted(candidatas, key=_clave_version, reverse=True):
        try:
            info = _rueda_pypi(m, paquete, version, releases.get(version) or [])
        except SinMotor:
            continue   # esa versión no trae rueda para este Mac; se prueba la siguiente posterior
        return {**info, "fijada": _sin_v(fijada),
                "attestacion": attestacion_pep740_esperada(origen, m.get("nombre") or ident)}
    return None


def _digest_esperado_pypi(m: dict, origen: dict, info: dict) -> str:
    """El sha256 contra el que se verifica la rueda descargada. Si el registro guarda el de esa versión
    (`origen.sha256_rueda`), falla cerrado cuando PyPI publica otro; si no, se usa el publicado."""
    fijada = sha256_rueda_fijada(origen, m.get("nombre", ""), info.get("version"))
    publicado = str(info.get("sha256") or "").lower()
    if fijada is not None and publicado != fijada:
        raise SinMotor(
            f"{m.get('nombre', '')} {info.get('version', '?')}: el sha256 que publica PyPI "
            f"({publicado[:12]}…) no coincide con el fijado en el registro ({fijada[:12]}…); "
            f"el pin está desfasado, no se instala"
        )
    return fijada or publicado
