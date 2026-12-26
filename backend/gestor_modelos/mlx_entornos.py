"""Mantiene MLX al día en cada entorno Python que lo usa.

Para cada entorno con `mlx` instalado (venvs de runtimes, herramientas de uv, mtplx…) calcula la versión más
nueva publicada en PyPI que cumple a la vez:
  · los pines de los paquetes instalados que dependen de `mlx` (mtplx 2.13.3 fija `mlx==0.32.2`);
  · una rueda cp de macOS arm64 cuyo SHA-256 publicado coincide con la descarga;
  · 24 h desde su publicación (la misma protección que `runtimes-locales`).

Y la aplica sin tocar el entorno en uso:
  1. Sombra: las piezas de MLX (`mlx/`, `mlx-X.dist-info`, `mlx_metal-X.dist-info`) se instalan en una carpeta
     aparte con `uv pip install --target`. El entorno no cambia.
  2. Sonda: el mismo script corre con el MLX actual y con la sombra (PYTHONPATH). Mide SDPA causal y empaquetada
     (tiempo y diferencia numérica) y, si hay mlx-lm y un modelo local, la salida greedy de 48 tokens.
  3. Veredicto apto solo si la sombra arranca con la versión pedida, no empeora la velocidad más de un 10 %,
     difiere menos de 5e-3 en SDPA y da los mismos tokens. Sin ese veredicto no se toca nada y la versión queda
     vetada.
  4. Cambio: solo si ningún proceso tiene cargado ese MLX (`lsof`). Renombra las piezas dentro del mismo volumen,
     verifica el resultado (arranque y velocidad) y, si falla, vuelve sola. La versión anterior queda en
     `.mlx-anterior-<versión>` para `volver()`.

La pasada solo corre sin generaciones ni descargas (`pruebas_pesadas`). No reinicia ningún servicio: Inkling
(8811) usa MLX cargado y su cambio solo se aplica cuando no hay procesos con ese MLX.

Uso: `python3 -m gestor_modelos.mlx_entornos --estado` o, por defecto, decide y mide sin cambiar nada
(`--en-seco`); `--aplicar` aplica lo verificado.

La configuración privada de este Mac vive en `~/.config/modelos-locales/mlx-entornos.json` (no en el código).
Claves opcionales: `nvme_ai` (directorio raíz de los runtimes, p. ej. la raíz configurada: se usan sus
`runtimes/` y `uv-tools/`), `raices_extra` (lista de directorios a descubrir), `modelo_prueba` (snapshot del
modelo de prueba de generación), `pines_mantenedor` (mapa de rutas `.venv` → pines que fija el mantenedor y
que sus metadatos no declaran) y `entornos_protegidos` (ids o rutas exactas que nunca se aplican
automáticamente, p. ej. `uv-tools/mtplx`). Sin fichero o sin clave, las raices son solo las herramientas uv
estándar y ninguna protección aplica.
"""

from __future__ import annotations

import hashlib
import json
import os
import platform
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

from . import cantidades, codigo_modelo, rutas, util
from .tabla_procesos import ruta_lsof, salida_ps

H = Path.home()

# Rutas personales (nvme, herramientas extra, pines del mantenedor, modelo de prueba, entornos
# protegidos) viven en `~/.config/modelos-locales/mlx-entornos.json`: este fichero no las lleva.
CONFIG_RUTA = H / ".config/modelos-locales/mlx-entornos.json"

PODADOS = frozenset({".cache", ".git", "node_modules", "__pycache__", "models", "huggingface"})
PROFUNDIDAD_MAX = 6
ESTADO = H / ".minimax/mlx-entornos"
EDAD_MINIMA_H = 24
TOLERANCIA_VELOCIDAD = 0.10
TOLERANCIA_NUMERICA = 5e-3
SONDA_TIMEOUT_S = 900
RONDAS = 3
VIGIA_INTERVALO_H = 6
DISPERSION_MAX = 0.25
MEMORIA_MINIMA_GIB = 16.0

_PACKAGING = None


def _packaging():
    """Los módulos de `packaging`, importados de forma perezosa: el UI no los necesita.

    Lanza RuntimeError con mensaje claro si faltan (p. ej. con un python3 de Homebrew que
    no los trae); la pasada falla con ese mensaje, nunca con un ImportError suelto.
    """
    global _PACKAGING
    if _PACKAGING is not None:
        return _PACKAGING
    try:
        from packaging.requirements import InvalidRequirement, Requirement
        from packaging.specifiers import SpecifierSet
        from packaging.utils import canonicalize_name
        from packaging.version import InvalidVersion, Version
    except ImportError as e:
        raise RuntimeError(
            "el paquete «packaging» no está disponible en este intérprete; instálalo antes de la pasada "
            "(p. ej. `uv pip install packaging`)"
        ) from e
    _PACKAGING = (InvalidRequirement, Requirement, SpecifierSet, canonicalize_name, InvalidVersion, Version)
    return _PACKAGING


def _exigir_packaging() -> None:
    """Pasarela de la pasada: falla con mensaje claro antes de recorrer los entornos."""
    _packaging()


def _sanear(texto, limite: int = 200) -> str:
    """Motivo legible: sin controles de terminal, sin espacios raros, recortado."""
    limpio = re.sub(r"[\x00-\x1f\x7f]+", " ", str(texto if texto is not None else ""))
    limpio = re.sub(r"\s+", " ", limpio).strip()
    return limpio if len(limpio) <= limite else limpio[: limite - 3].rstrip() + "…"


def leer_config(ruta=None) -> dict:
    """Configuración privada de este Mac (ver docstring de la cabecera); sin fichero, vacío."""
    ruta = ruta if ruta is not None else CONFIG_RUTA
    try:
        datos = json.loads(Path(ruta).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return datos if isinstance(datos, dict) else {}


def raices_config(cfg=None) -> list:
    """Raíces a descubrir, de la configuración (sin rutas personales en el código)."""
    cfg = cfg if cfg is not None else leer_config()
    salida: list = []
    nvme = cfg.get("nvme_ai")
    if isinstance(nvme, str) and nvme.strip():
        base = Path(nvme.strip()).expanduser()
        salida += [base / "runtimes", base / "uv-tools"]
    for extra in cfg.get("raices_extra") or []:
        extra = str(extra).strip()
        if extra:
            salida.append(Path(extra).expanduser())
    if not salida:
        # Sin configuración: solo las herramientas uv estándar, sin rutas personalizadas.
        salida = [H / ".local/share/uv/tools"]
    return salida


def modelo_prueba(cfg=None):
    """Carpeta (snapshot) del modelo de prueba de generación; None si no hay."""
    cfg = cfg if cfg is not None else leer_config()
    v = cfg.get("modelo_prueba")
    if not isinstance(v, str) or not v.strip():
        return None
    return Path(v.strip()).expanduser()


def pines_mantenedor(cfg=None) -> dict:
    """Pines que fija el mantenedor de un entorno (p. ej. megakernel), de la configuración."""
    cfg = cfg if cfg is not None else leer_config()
    salida = {}
    for ruta, pines in (cfg.get("pines_mantenedor") or {}).items():
        if not isinstance(ruta, str) or not ruta.strip():
            continue
        try:
            pines_clean = tuple(tuple(p) for p in (pines or []))
        except (TypeError, ValueError):
            continue
        if pines_clean:
            salida[str(Path(ruta.strip()).expanduser())] = pines_clean
    return salida


def entornos_protegidos(cfg=None) -> frozenset:
    """Entornos que nunca se aplican automáticamente (ids o rutas exactas, de la configuración)."""
    cfg = cfg if cfg is not None else leer_config()
    salida = set()
    for p in cfg.get("entornos_protegidos") or []:
        p = str(p).strip()
        if not p:
            continue
        salida.add(str(Path(p).expanduser()) if p.startswith("/") or p.startswith("~") else p)
    return frozenset(salida)


def _entorno_protegido(e, protegidos) -> bool:
    return e.raiz in protegidos or e.id in protegidos


MEJORAS = (
    {
        "id": "mlx-4983",
        "repo": "ml-explore/mlx",
        "pr": 4983,
        "titulo": "Saltar teselas KV totalmente enmascaradas en SDPA prefill (1,76× causal, hasta 5,6× empaquetado)",
        "busqueda": "SDPA masked KV tiles prefill",
        "frases": ("pull/4983", "fully masked", "fully-masked"),
    },
)


@dataclass(frozen=True)
class Entorno:
    id: str
    raiz: str
    sp: str
    python: str
    py: str
    mlx: str
    pines: tuple[tuple[str, str], ...] = ()
    lm: bool = False

    @property
    def etiqueta_cp(self) -> str:
        return "cp" + self.py.replace(".", "")


@dataclass(frozen=True)
class Decision:
    estado: str
    actual: str
    version: str | None = None
    subida: str | None = None
    url: str | None = None
    sha256: str | None = None
    bloqueo: str | None = None
    mas_nueva: str | None = None


# ── inventario ───────────────────────────────────────────────────────────────────────────────────────────────

def _id(raiz: Path) -> str:
    texto = str(raiz)
    return "~" + texto[len(str(H)):] if texto.startswith(str(H) + "/") else texto


def _site_packages(raiz: Path):
    for actual, dirs, _ in os.walk(raiz, followlinks=False):
        p = Path(actual)
        if p.name == "site-packages":
            yield p
            dirs[:] = []
            continue
        profundidad = len(p.relative_to(raiz).parts)
        dirs[:] = [d for d in dirs if d not in PODADOS and profundidad + 1 <= PROFUNDIDAD_MAX]


def _dists(sp: Path) -> dict[str, tuple[str, Path]]:
    _InvalidRequirement, _Requirement, _SpecifierSet, canonicalize_name, _InvalidVersion, _Version = _packaging()
    out: dict[str, tuple[str, Path]] = {}
    for entrada in os.scandir(sp):
        m = re.fullmatch(r"(.+?)-([^-]+)\.dist-info", entrada.name)
        if m and entrada.is_dir():
            out[canonicalize_name(m.group(1))] = (m.group(2), Path(entrada.path))
    return out


def _pines(dists: dict[str, tuple[str, Path]], py: str) -> tuple[tuple[str, str], ...]:
    InvalidRequirement, Requirement, _SpecifierSet, canonicalize_name, _InvalidVersion, _Version = _packaging()
    marcadores = {
        "sys_platform": "darwin", "platform_system": "Darwin", "platform_machine": "arm64",
        "os_name": "posix", "platform_python_implementation": "CPython", "implementation_name": "cpython",
        "python_version": py, "python_full_version": py + ".0", "extra": "",
    }
    pines = []
    for canon, (_version, ruta) in sorted(dists.items()):
        if canon in ("mlx", "mlx-metal"):
            continue
        try:
            lineas = (ruta / "METADATA").read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        for linea in lineas:
            if not linea.startswith("Requires-Dist:"):
                continue
            try:
                req = Requirement(linea.split(":", 1)[1].strip())
            except InvalidRequirement:
                continue
            if canonicalize_name(req.name) != "mlx":
                continue
            if req.marker is not None and not req.marker.evaluate(marcadores):
                continue
            if str(req.specifier):
                pines.append((str(req.specifier), canon))
    return tuple(pines)


def _entorno(sp: Path, cfg=None) -> Entorno | None:
    m = re.fullmatch(r"python(\d+\.\d+)", sp.parent.name)
    if not m:
        return None
    dists = _dists(sp)
    if "mlx" not in dists:
        return None
    raiz = sp.parents[2]
    python = raiz / "bin" / "python"
    if not python.exists():
        return None
    return Entorno(
        id=_id(raiz), raiz=str(raiz), sp=str(sp), python=str(python), py=m.group(1),
        mlx=dists["mlx"][0], pines=_pines(dists, m.group(1)) + pines_mantenedor(cfg).get(str(raiz), ()),
        lm="mlx-lm" in dists,
    )


def descubrir(raices=None, cfg=None) -> list[Entorno]:
    """Entornos con `mlx` instalado bajo las raíces dadas (sin seguir enlaces ni entrar en cachés)."""
    raices = raices if raices is not None else raices_config(cfg)
    vistos: set[str] = set()
    encontrados = []
    for raiz in raices:
        if not Path(raiz).is_dir():
            continue
        for sp in _site_packages(Path(raiz)):
            real = os.path.realpath(sp)
            if real in vistos:
                continue
            vistos.add(real)
            e = _entorno(Path(real), cfg)
            if e:
                encontrados.append(e)
    return sorted(encontrados, key=lambda e: e.id)


# ── decisión (pura) ──────────────────────────────────────────────────────────────────────────────────────────

def _epoch(iso: str) -> float:
    fecha = datetime.fromisoformat(iso.replace("Z", "+00:00"))
    if fecha.tzinfo is None:
        fecha = fecha.replace(tzinfo=timezone.utc)
    return fecha.timestamp()


def _host_macos() -> tuple[int, int]:
    """Versión de macOS del equipo (p. ej. (27, 2)): la rueda que pip elegiría para él."""
    partes = platform.mac_ver()[0].split(".")
    return int(partes[0]), (int(partes[1]) if len(partes) > 1 else 0)


def _elegir_rueda(archivos: list[dict], patron: str, host: tuple[int, int] | None) -> dict | None:
    """La rueda de la etiqueta macOS más alta que no supera al host, como hace pip. Una variante más antigua
    compila kernels más lentos: la sombra tiene que usar la misma que el MLX instalado."""
    host = host or _host_macos()
    elegida, etiqueta = None, None
    for f in archivos or []:
        m = re.fullmatch(patron, f.get("filename", ""))
        if not m or f.get("yanked"):
            continue
        tag = tuple(int(x) for x in m.group(1).split("_"))
        if tag <= host and (etiqueta is None or tag > etiqueta):
            elegida, etiqueta = f, tag
    return elegida


def rueda_mlx(archivos: list[dict], version: str, etiqueta_cp: str,
              host: tuple[int, int] | None = None) -> dict | None:
    patron = rf"mlx-{re.escape(version)}-{etiqueta_cp}-{etiqueta_cp}-macosx_(\d+_\d+)_arm64\.whl"
    return _elegir_rueda(archivos, patron, host)


def rueda_metal(archivos: list[dict], version: str, host: tuple[int, int] | None = None) -> dict | None:
    return _elegir_rueda(archivos, rf"mlx_metal-{re.escape(version)}-py3-none-macosx_(\d+_\d+)_arm64\.whl", host)


def decidir(e: Entorno, pypi: dict, ahora: float, edad_h: float = EDAD_MINIMA_H) -> Decision:
    """La versión más nueva estable que cumple pines, rueda y edad. Sin tocar nada."""
    _InvalidRequirement, _Requirement, SpecifierSet, _canonicalize_name, InvalidVersion, Version = _packaging()
    actual = Version(e.mlx)
    versiones = []
    for texto, archivos in (pypi.get("releases") or {}).items():
        try:
            v = Version(texto)
        except InvalidVersion:
            continue
        if v.is_prerelease or v.is_devrelease:
            continue
        versiones.append((v, texto, archivos or []))
    versiones.sort(key=lambda x: x[0], reverse=True)
    mas_nueva = versiones[0][1] if versiones else None
    nuevas = [x for x in versiones if x[0] > actual]
    if not nuevas:
        return Decision("al_dia", e.mlx, mas_nueva=mas_nueva)

    bloqueo = None
    esperando = None
    for _v, texto, archivos in nuevas:
        bloqueante = next(((spec, dueno) for spec, dueno in e.pines
                           if not SpecifierSet(spec).contains(texto, prereleases=False)), None)
        if bloqueante:
            bloqueo = bloqueo or f"{bloqueante[1]} exige mlx{bloqueante[0]}"
            continue
        rueda = rueda_mlx(archivos, texto, e.etiqueta_cp)
        if rueda is None:
            continue
        subida = rueda.get("upload_time_iso_8601") or ""
        # reloj: una versión recién publicada espera, diga lo que diga la fecha
        if ahora - _epoch(subida) < edad_h * 3600:
            esperando = esperando or texto
            continue
        return Decision("candidata", e.mlx, version=texto, subida=subida, url=rueda["url"],
                        sha256=(rueda.get("digests") or {}).get("sha256"), mas_nueva=mas_nueva)
    if esperando:
        return Decision("esperando_edad", e.mlx, version=esperando, mas_nueva=mas_nueva)
    if bloqueo:
        return Decision("bloqueada_por_pin", e.mlx, bloqueo=bloqueo, mas_nueva=mas_nueva)
    return Decision("sin_wheel", e.mlx, mas_nueva=mas_nueva)


def _motivo(codigo: str, detalle: str) -> dict:
    """Una razón en código (snake_case) + detalle sanitizado para la UI."""
    return {"codigo": codigo, "detalle": _sanear(detalle)}


def veredicto(base: dict, nueva: dict) -> tuple[bool, list[dict]]:
    """Apto solo si la sombra arranca, no es más lenta del 10 %, coincide numéricamente y da los mismos tokens.

    Las razones van en código (los consumidores no deben filtar frases); el detalle es texto sanitizado.
    """
    if not base.get("ok"):
        return False, [_motivo("no_arranca", f"la versión actual no arranca: {base.get('error')}")]
    if not nueva.get("ok"):
        return False, [_motivo("no_arranca", f"la sombra no arranca: {nueva.get('error')}")]
    razones = []
    for clave, codigo, nombre in (("causal_ms", "causal_mas_lenta", "causal"),
                                 ("packed_ms", "packed_mas_lenta", "empaquetada")):
        if nueva[clave] > base[clave] * (1 + TOLERANCIA_VELOCIDAD):
            razones.append(_motivo(codigo, f"SDPA {nombre}: {nueva[clave]:.2f} ms frente a "
                                           f"{base[clave]:.2f} ms (+{(nueva[clave] / base[clave] - 1) * 100:.0f} %)"))
    diferencia = max(nueva.get("maxdiff_causal", float("inf")), nueva.get("maxdiff_packed", float("inf")))
    if not diferencia <= TOLERANCIA_NUMERICA:
        razones.append(_motivo("diferencia_numerica_alta",
                               f"diferencia numérica en SDPA: {diferencia:.2e} (tolerancia {TOLERANCIA_NUMERICA:.0e})"))
    if base.get("lm_sha"):
        if not nueva.get("lm_sha"):
            razones.append(_motivo("sin_texto", f"la sombra no genera texto: {nueva.get('lm_error')}"))
        elif nueva["lm_sha"] != base["lm_sha"]:
            razones.append(_motivo("salida_distinta", "salida greedy distinta (tokens)"))
        elif nueva.get("lm_tok_s", 0.0) < base.get("lm_tok_s", 0.0) * (1 - TOLERANCIA_VELOCIDAD):
            razones.append(_motivo("generacion_mas_lenta",
                                   f"{nueva.get('lm_tok_s', 0.0):.1f} tok/s frente a "
                                   f"{base.get('lm_tok_s', 0.0):.1f} tok/s"))
    return (not razones), razones


def velocidad_no_empeora(base: dict, nueva: dict) -> bool:
    """Verificación tras el cambio: SDPA no más lenta del 10 % que la medida antes en el mismo equipo."""
    return all(nueva[c] <= base[c] * (1 + TOLERANCIA_VELOCIDAD) for c in ("causal_ms", "packed_ms"))


# ── sonda (corre dentro del propio entorno) ──────────────────────────────────────────────────────────────────

SONDA = r'''
import hashlib, importlib.metadata as md, inspect, json, os, time

def _det(shape, mult):
    import mlx.core as mx
    n = 1
    for s in shape:
        n *= s
    base = mx.arange(n, dtype=mx.int32) % 9973
    v = (base * (mult % 9973)) % 9973
    return (v.astype(mx.float32) / 9973.0 - 0.5).reshape(shape).astype(mx.float16)

def _medir(mx, ref, modo):
    B, H, L, D = 1, 8, 2048, 128
    q = _det((B, H, L, D), 7919)
    k = _det((B, H, L, D), 104729)
    v = _det((B, H, L, D), 1299709)
    escala = D ** -0.5
    pos = mx.arange(L)
    seg = pos // 512
    empaquetada = (seg[:, None] == seg[None, :]) & (pos[:, None] >= pos[None, :])

    def tiempo(fn):
        y = fn()
        mx.eval(y)
        muestras = []
        for _ in range(9):
            t0 = time.perf_counter()
            ys = [fn() for _ in range(10)]
            mx.eval(ys)
            muestras.append((time.perf_counter() - t0) / 10)
            y = ys[-1]
        muestras.sort()
        return muestras[4] * 1000.0, y.astype(mx.float32)

    causal_ms, yc = tiempo(lambda: mx.fast.scaled_dot_product_attention(q, k, v, scale=escala, mask="causal"))
    packed_ms, yp = tiempo(lambda: mx.fast.scaled_dot_product_attention(
        q, k, v, scale=escala, mask=empaquetada[None, None]))
    out = {"causal_ms": causal_ms, "packed_ms": packed_ms}
    if modo == "referencia":
        mx.save_safetensors(ref, {"causal": yc, "packed": yp})
    elif modo == "comparar":
        r = mx.load(ref)
        out["maxdiff_causal"] = float(mx.max(mx.abs(r["causal"] - yc)))
        out["maxdiff_packed"] = float(mx.max(mx.abs(r["packed"] - yp)))
    return out

def _lm(modelo):
    if not modelo:
        return {}
    try:
        from mlx_lm import generate, load
    except Exception as error:
        return {"lm_error": "sin mlx_lm: " + type(error).__name__}
    try:
        modelo_, tok = load(modelo)
        kwargs = {}
        if "sampler" in inspect.signature(generate).parameters:
            from mlx_lm.sample_utils import make_sampler
            kwargs["sampler"] = make_sampler(temp=0.0)
        textos, velocidades = [], []
        for _ in range(3):
            t0 = time.perf_counter()
            texto = generate(modelo_, tok, prompt="Explica en una frase qué es MLX.", max_tokens=48,
                             verbose=False, **kwargs)
            dt = time.perf_counter() - t0
            n = len(tok.encode(texto, add_special_tokens=False))
            textos.append(texto)
            velocidades.append((n / dt) if dt > 0 else 0.0)
        if len(set(textos)) > 1:
            raise RuntimeError("generación no determinista con greedy")
        velocidades.sort()
        return {"lm_sha": hashlib.sha256(textos[0].encode("utf-8")).hexdigest(), "lm_tokens": n,
                "lm_tok_s": velocidades[1]}
    except Exception as error:
        return {"lm_error": type(error).__name__ + ": " + str(error)[:200]}

d = {"ok": False, "error": None}
try:
    import mlx.core as mx
    d["mlx"] = md.version("mlx")
    esperado = os.environ.get("MLX_ESPERADO", "")
    if esperado and d["mlx"] != esperado:
        raise RuntimeError("carga MLX " + d["mlx"] + " y se esperaba " + esperado)
    mx.eval(mx.arange(8) * 2 + 1)
    modo = os.environ["MLX_MODO"]
    if modo != "humo":
        d.update(_medir(mx, os.environ.get("MLX_REF", ""), modo))
    if modo in ("referencia", "comparar"):
        d.update(_lm(os.environ.get("MLX_MODELO", "")))
    d["ok"] = True
except Exception as error:
    d["error"] = type(error).__name__ + ": " + str(error)[:300]
print(json.dumps(d))
'''


def correr_sonda(python: str, *, modo: str, ref: Path | None = None, modelo: str | None = None,
                 pythonpath: str | None = None, esperado: str | None = None) -> dict:
    """Ejecuta la sonda con el Python del entorno, en el cwd privado de Brida y con entorno en lista blanca."""
    entorno = {
        "HOME": str(H), "PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        "TMPDIR": os.environ.get("TMPDIR", "/tmp"), "LANG": "en_US.UTF-8",
        "PYTHONDONTWRITEBYTECODE": "1", "HF_HUB_OFFLINE": "1", "MLX_MODO": modo,
    }
    if ref is not None:
        entorno["MLX_REF"] = str(ref)
    if modelo:
        codigo_modelo.exigir_sin_codigo(modelo)
        entorno["MLX_MODELO"] = modelo
    if esperado:
        entorno["MLX_ESPERADO"] = esperado
    if pythonpath:
        entorno["PYTHONPATH"] = pythonpath
    try:
        # Sin -P a propósito — los entornos descubiertos pueden tener intérpretes anteriores a 3.11, que
        # la rechazan, y -I ignoraría el entorno en lista blanca que la sonda necesita. El cwd es el
        # privado de Brida (cwd_seguro(), 0700 verificado): nada plantado ahí.
        r = subprocess.run([python, "-c", SONDA],  # guarda-cwd: entornos descubiertos pueden ser <3.11 (rechazan -P); cwd_seguro() privado
                           capture_output=True, text=True, timeout=SONDA_TIMEOUT_S, cwd=rutas.cwd_seguro(), env=entorno)
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "tiempo agotado"}
    lineas = [linea for linea in r.stdout.splitlines() if linea.startswith("{")]
    if not lineas:
        return {"ok": False, "error": (r.stderr or "sin salida").strip()[-300:]}
    try:
        return json.loads(lineas[-1])
    except ValueError:
        return {"ok": False, "error": "salida de la sonda ilegible"}


# ── descarga, sombra y cambio atómico ────────────────────────────────────────────────────────────────────────

def _json_web(url: str, *, cabeceras: dict | None = None, timeout: int = 60):
    req = urllib.request.Request(url, headers={"User-Agent": "runtimes-locales", **(cabeceras or {})})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def pypi_json(paquete: str) -> dict:
    return _json_web(f"https://pypi.org/pypi/{paquete}/json")


def _sha256(ruta: str) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as fh:
        for trozo in iter(lambda: fh.read(1 << 20), b""):
            h.update(trozo)
    return h.hexdigest()


def _validar_url_pypi(url: str) -> None:
    """La URL de PyPI sale del JSON publicado: solo HTTPS sobre el host oficial de las ruedas."""
    partes = urllib.parse.urlsplit(url)
    if partes.scheme != "https" or partes.netloc != "files.pythonhosted.org":
        raise ValueError(f"URL de descarga no permitida (solo https://files.pythonhosted.org): {url}")


def _descargar(url: str, destino: str, sha256: str, *, urlopen=None) -> None:
    _validar_url_pypi(url)
    req = urllib.request.Request(url, headers={"User-Agent": "runtimes-locales"})
    _urlopen = urlopen or urllib.request.urlopen
    with _urlopen(req, timeout=600) as r, open(destino, "wb") as fh:
        shutil.copyfileobj(r, fh, 1 << 20)
    if _sha256(destino) != sha256:
        raise ValueError(f"la huella de {os.path.basename(destino)} no coincide con la publicada")


def _uv() -> str:
    from . import base
    ruta = base.ejecutable("uv")
    if not ruta:
        raise RuntimeError("no encuentro uv en las herramientas disponibles para preparar el entorno MLX")
    return ruta


def preparar_etapa(e: Entorno, version: str, *, pypi_fn=pypi_json, descargar=_descargar) -> Path:
    """Sombra de `version`: las piezas de MLX en una carpeta junto al entorno, sin tocarlo."""
    info_mlx = pypi_fn("mlx").get("releases", {}).get(version, [])
    if not info_mlx:
        raise RuntimeError(f"no hay rueda de mlx {version} para {e.etiqueta_cp} en este macOS")
    mlx_info = rueda_mlx(info_mlx, version, e.etiqueta_cp)
    if not mlx_info:
        raise RuntimeError(f"no hay rueda de mlx {version} para {e.etiqueta_cp} en este macOS")
    variante = re.search(r"macosx_(\d+)_(\d+)_arm64", mlx_info["filename"])
    if not variante:
        raise RuntimeError(f"no hay rueda de mlx {version} con variante macOS para {e.etiqueta_cp}")
    metal = rueda_metal(pypi_fn("mlx-metal").get("releases", {}).get(version, []), version,
                        host=(int(variante.group(1)), int(variante.group(2))))
    if not metal:
        raise RuntimeError(f"mlx-metal {version} no tiene la misma variante macOS que mlx")
    if f"macosx_{variante.group(1)}_{variante.group(2)}_arm64" not in metal["filename"]:
        raise RuntimeError(f"mlx-metal {version} no tiene la misma variante macOS que mlx")
    for _info in (mlx_info, metal):
        _validar_url_pypi(_info["url"])
    stage = Path(e.sp).parent / f".mlx-sombra-{version}"
    ruedas = Path(str(stage) + "-ruedas")
    shutil.rmtree(stage, ignore_errors=True)
    shutil.rmtree(ruedas, ignore_errors=True)
    ruedas.mkdir(parents=True)
    try:
        rutas = []
        for info in (mlx_info, metal):
            ruta = ruedas / info["filename"]
            descargar(info["url"], str(ruta), info["digests"]["sha256"])
            rutas.append(str(ruta))
        r = subprocess.run([_uv(), "pip", "install", "--python", e.python, "--target", str(stage),
                            "--no-deps", *rutas], capture_output=True, text=True, timeout=900)
        if r.returncode != 0:
            raise RuntimeError("uv no pudo preparar la sombra: " + (r.stderr or r.stdout)[-300:])
        piezas = _piezas(stage)
        if "mlx" not in piezas or len(piezas) < 3:
            raise RuntimeError("la sombra no contiene las piezas de MLX")
        return stage
    except BaseException:
        shutil.rmtree(stage, ignore_errors=True)
        raise
    finally:
        shutil.rmtree(ruedas, ignore_errors=True)


def _piezas(carpeta: Path) -> list[str]:
    return sorted(n for n in os.listdir(carpeta)
                  if n == "mlx" or re.fullmatch(r"mlx(_metal)?-.+\.dist-info", n))


def _version_instalada(sp: Path) -> str | None:
    for n in os.listdir(sp):
        m = re.fullmatch(r"mlx-([^-]+)\.dist-info", n)
        if m:
            return m.group(1)
    return None


def cambiar_piezas(sp: Path, origen: Path, etiqueta_anterior: str, *, verificar) -> None:
    """Pone las piezas de `origen` en `sp` y deja las anteriores en `.mlx-anterior-<etiqueta>`.

    Cada paso es un renombrado dentro del mismo volumen. Si `verificar()` no pasa, se deshace todo.
    """
    anterior = sp / f".mlx-anterior-{etiqueta_anterior}"
    shutil.rmtree(anterior, ignore_errors=True)
    anterior.mkdir()
    quitadas: list[str] = []
    puestas: list[str] = []
    try:
        for n in _piezas(sp):
            os.rename(sp / n, anterior / n)
            quitadas.append(n)
        for n in _piezas(origen):
            os.rename(origen / n, sp / n)
            puestas.append(n)
        if not verificar():
            raise RuntimeError("la verificación posterior al cambio no pasó")
    except BaseException:
        for n in puestas:
            os.rename(sp / n, origen / n)
        for n in quitadas:
            os.rename(anterior / n, sp / n)
        shutil.rmtree(anterior, ignore_errors=True)
        raise
    for vieja in sp.glob(".mlx-anterior-*"):
        if vieja.name != anterior.name:
            shutil.rmtree(vieja, ignore_errors=True)


def volver(sp: Path, *, verificar) -> None:
    """Vuelve a la versión anterior guardada en `.mlx-anterior-*` (la actual queda como nueva anterior)."""
    copias = sorted(sp.glob(".mlx-anterior-*"))
    if not copias:
        raise RuntimeError("no hay versión anterior guardada")
    actual = _version_instalada(sp)
    if not actual:
        raise RuntimeError("no encuentro la versión actual de MLX")
    cambiar_piezas(sp, copias[-1], etiqueta_anterior=actual, verificar=verificar)


def procesos_con_mlx(sp: str) -> list[int]:
    """Procesos con piezas de este MLX mapeadas o abiertas (un cambio no debe pisarlas)."""
    salida = salida_ps([ruta_lsof(), "-nP", "+D", os.path.join(sp, "mlx"), "-Fpn"], timeout=180)
    return pids_con_archivos(salida, "/mlx/")


def pids_con_archivos(salida: str, fragmento: str) -> list[int]:
    pid = None
    encontrados: set[int] = set()
    for linea in salida.splitlines():
        if linea.startswith("p") and linea[1:].isdigit():
            pid = int(linea[1:])
        elif linea.startswith("n") and fragmento in linea and pid is not None:
            encontrados.add(pid)
    return sorted(encontrados)


# ── prueba en sombra, cambio y medidas ──────────────────────────────────────────────────────────────────────

def _medianas(rondas: list[dict]) -> dict:
    """Mediana de SDPA sobre las rondas que arrancaron; el resto (tokens, diferencias) sale de la primera."""
    ok = [r for r in rondas if r.get("ok")] or rondas
    base = dict(ok[0])
    for clave in ("causal_ms", "packed_ms"):
        base[clave] = statistics.median(r[clave] for r in ok)
    return base


def decidir_prueba(bases: list[dict], nuevas: list[dict]) -> tuple[str, list[dict]]:
    """Veredicto sobre las rondas intercaladas. «inconcluso» si una serie se dispersa más de un 25 %: el ruido
    del equipo no debe vetar una versión ni aplicarla; se repite en la siguiente pasada."""
    if not all(r.get("ok") for r in bases):
        error = next(r for r in bases if not r.get("ok")).get("error")
        return "no_apto", [_motivo("no_arranca", f"la versión actual no arranca: {error}")]
    if not all(r.get("ok") for r in nuevas):
        error = next(r for r in nuevas if not r.get("ok")).get("error")
        return "no_apto", [_motivo("no_arranca", f"la sombra no arranca: {error}")]
    for serie, nombre in ((bases, "versión actual"), (nuevas, "sombra")):
        for clave in ("causal_ms", "packed_ms"):
            valores = [r[clave] for r in serie]
            if max(valores) > min(valores) * (1 + DISPERSION_MAX):
                return "inconcluso", [_motivo("medidas_inestables", f"la {nombre} dispersa por {clave}: "
                                                                   f"{min(valores):.2f}–{max(valores):.2f} ms")]
    apto, razones = veredicto(_medianas(bases), _medianas(nuevas))
    return ("apto" if apto else "no_apto"), razones


def _rondas(e: Entorno, stage: Path, version: str, modelo: str | None, trabajo: Path) -> tuple[list, list]:
    """RONDAS pares (actual, sombra) intercaladas. La primera mide también la diferencia numérica y los tokens."""
    ref = trabajo / "referencia.safetensors"
    bases, nuevas = [], []
    for i in range(RONDAS):
        if i == 0:
            bases.append(correr_sonda(e.python, modo="referencia", ref=ref, modelo=modelo, esperado=e.mlx))
            nuevas.append(correr_sonda(e.python, modo="comparar", ref=ref, modelo=modelo,
                                       pythonpath=str(stage), esperado=version))
        else:
            bases.append(correr_sonda(e.python, modo="medir", esperado=e.mlx))
            nuevas.append(correr_sonda(e.python, modo="medir", pythonpath=str(stage), esperado=version))
    return bases, nuevas


def probar(e: Entorno, stage: Path, *, version: str, modelo: str | None) -> dict:
    """Rondas con el MLX actual y con la sombra, cada una en un proceso nuevo, y el veredicto sobre ellas."""
    trabajo = Path(tempfile.mkdtemp(prefix="mlx-prueba-"))
    try:
        bases, nuevas = _rondas(e, stage, version, modelo, trabajo)
    finally:
        shutil.rmtree(trabajo, ignore_errors=True)
    estado, razones = decidir_prueba(bases, nuevas)
    return {"estado": estado, "apto": estado == "apto", "razones": razones,
            "base": _medianas(bases), "nueva": _medianas(nuevas), "rondas": {"base": bases, "nueva": nuevas}}


def medir_version(e: Entorno, version: str, *, pypi_fn=pypi_json) -> dict:
    """Antes y después de SDPA con `version` (sombra) frente al MLX instalado en `e`, en rondas. No cambia nada."""
    stage = preparar_etapa(e, version, pypi_fn=pypi_fn)
    trabajo = Path(tempfile.mkdtemp(prefix="mlx-medida-"))
    try:
        bases, nuevas = _rondas(e, stage, version, None, trabajo)
    finally:
        shutil.rmtree(trabajo, ignore_errors=True)
        shutil.rmtree(stage, ignore_errors=True)
    if not all(r.get("ok") for r in bases + nuevas):
        fallo = next(r for r in bases + nuevas if not r.get("ok"))
        return {"version": version, "ok": False, "error": fallo.get("error")}
    antes, despues = _medianas(bases), _medianas(nuevas)
    return {
        "version": version, "ok": True, "mlx_antes": e.mlx, "rondas": len(bases),
        "causal_antes_ms": round(antes["causal_ms"], 2), "causal_despues_ms": round(despues["causal_ms"], 2),
        "factor_causal": round(antes["causal_ms"] / despues["causal_ms"], 2),
        "packed_antes_ms": round(antes["packed_ms"], 2), "packed_despues_ms": round(despues["packed_ms"], 2),
        "factor_empaquetado": round(antes["packed_ms"] / despues["packed_ms"], 2),
        "maxdiff": max(nuevas[0]["maxdiff_causal"], nuevas[0]["maxdiff_packed"]),
    }


def _modelo_prueba(cfg=None) -> str | None:
    ruta = modelo_prueba(cfg)
    if ruta is None:
        return None
    snapshots = sorted((ruta / "snapshots").glob("*")) if (ruta / "snapshots").is_dir() else []
    return str(snapshots[0]) if snapshots else None


def actualizar_entorno(e: Entorno, *, ahora: float, log, en_seco: bool = True, pypi_fn=pypi_json,
                       estado_dir: Path = ESTADO, puede_aplicar: bool = True, cfg=None) -> dict:
    """Decide, prueba en sombra y, si es apto y no hay procesos con ese MLX, lo cambia."""
    d = decidir(e, pypi_fn("mlx"), ahora)
    res = {"id": e.id, "mlx": e.mlx, "estado": d.estado, "version": d.version, "bloqueo": d.bloqueo,
           "mas_nueva": d.mas_nueva, "py": e.py, "lm": e.lm}
    if d.estado != "candidata":
        if d.estado == "bloqueada_por_pin":
            log(f"MLX {e.mlx} en {e.id}: bloqueado; {d.bloqueo} (la más nueva es {d.mas_nueva})")
        return res
    razon = vetada(_leer(estado_dir / "vetos.json", {}), e.id, d.version, ahora)
    if razon:
        return {**res, "estado": "vetada", "detalle": razon}

    stage = preparar_etapa(e, d.version, pypi_fn=pypi_fn)
    try:
        prueba = probar(e, stage, version=d.version, modelo=_modelo_prueba(cfg) if e.lm else None)
        res.update({"apto": prueba["apto"], "razones": prueba["razones"]})
        _guardar(estado_dir / "evidencia" / f"{_slug(e.id)}-{d.version}.json",
                 {"decision": d.__dict__, "entorno": e.__dict__, "prueba": prueba, "fecha": ahora})
        if prueba["estado"] == "inconcluso":
            log(f"MLX {d.version} en {e.id}: medidas inestables; se repiten en la próxima pasada")
            return {**res, "estado": "inconcluso",
                    "detalle": "; ".join(r["detalle"] for r in prueba["razones"])}
        if not prueba["apto"]:
            vetos = _leer(estado_dir / "vetos.json", {})
            codigos = "; ".join(r["codigo"] for r in prueba["razones"])
            vetos.setdefault(e.id, {})[d.version] = {"razon": codigos, "fecha": ahora}
            _guardar(estado_dir / "vetos.json", vetos)
            log(f"MLX {d.version} en {e.id}: no sirve ({codigos})")
            return {**res, "estado": "no_apta"}
        if en_seco:
            log(f"MLX {d.version} en {e.id}: sirve (en seco, no se cambia)")
            return {**res, "estado": "apta_en_seco"}
        if not puede_aplicar:
            log(f"MLX {d.version} en {e.id}: sirve, aplazado (espera una ventana sin agentes trabajando)")
            return {**res, "estado": "aplazada", "detalle": "espera ventana sin agentes trabajando"}
        pids = procesos_con_mlx(e.sp)
        if pids:
            log(f"MLX {d.version} en {e.id}: sirve, aplazado (procesos con MLX cargado: {pids})")
            return {**res, "estado": "aplazada", "detalle": f"procesos con MLX cargado: {pids}"}
        bases = prueba["rondas"]["base"]
        cambiar_piezas(Path(e.sp), stage, etiqueta_anterior=e.mlx,
                       verificar=lambda: _verificacion_posterior(e, d.version, bases))
        log(f"MLX {e.mlx} → {d.version} en {e.id} (la anterior queda de respaldo)")
        return {**res, "estado": "actualizada"}
    finally:
        shutil.rmtree(stage, ignore_errors=True)


def _verificacion_posterior(e: Entorno, version: str, bases: list[dict]) -> bool:
    """Tras el cambio: arranca con la versión nueva y su mediana no es más lenta que antes (si no, se vuelve)."""
    medidas = [correr_sonda(e.python, modo="medir", esperado=version) for _ in range(RONDAS)]
    if not all(m.get("ok") for m in medidas):
        return False
    return velocidad_no_empeora(_medianas(bases), _medianas(medidas))


def vetada(vetos: dict, id_: str, version: str, ahora: float) -> str | None:
    """Razón del rechazo si sigue vigente. Vence a las 24 h: el ruido de una medida no bloquea para siempre."""
    registro = vetos.get(id_, {}).get(version)
    # reloj: una versión que falló sigue vetada
    if registro and ahora - registro["fecha"] < EDAD_MINIMA_H * 3600:
        return registro["razon"]
    return None


def _slug(texto: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "_", texto).strip("_")


# ── vigía de mejoras ─────────────────────────────────────────────────────────────────────────────────────────

def _gh(ruta: str):
    from . import cliente_github
    return cliente_github.obtener(f"https://api.github.com/{ruta}", plazo=30)


def _menciona(texto: str, frases: tuple[str, ...]) -> bool:
    """Una frase exacta de la mejora (la PR o su título), nunca palabras sueltas: las notas de versión están llenas de SDPA."""
    minusculas = texto.lower()
    return any(f in minusculas for f in frases)


def evaluar_mejora(m: dict, gh) -> dict:
    """Estado de una mejora de MLX: fusionada, sucesor fusionado, publicada en una versión o pendiente."""
    pr = gh(f"repos/{m['repo']}/pulls/{m['pr']}")
    if pr.get("merged_at"):
        return {"estado": "fusionada", "pr": m["pr"], "fecha": pr["merged_at"], "url": pr.get("html_url")}
    q = urllib.parse.quote(f"repo:{m['repo']} is:pr is:merged {m['busqueda']}")
    for item in (gh(f"search/issues?q={q}&per_page=5") or {}).get("items") or []:
        if item.get("number") != m["pr"] and _menciona(item.get("title") or "", m["frases"]):
            return {"estado": "sucesor", "pr": item["number"], "fecha": item.get("closed_at"),
                    "url": item.get("html_url")}
    for rel in gh(f"repos/{m['repo']}/releases?per_page=10") or []:
        if rel.get("prerelease") or rel.get("draft"):
            continue
        if _menciona(rel.get("body") or "", m["frases"]):
            return {"estado": "publicada", "version": rel["tag_name"].lstrip("v"),
                    "fecha": rel.get("published_at"), "url": rel.get("html_url")}
    return {"estado": "pendiente", "pr": m["pr"], "pr_estado": pr.get("state")}


def vigilar_mejoras(log, *, estado_dir: Path, gh, ahora: float, benchmark=None) -> list[dict]:
    """Estado de cada mejora seguida; si ya hay versión publicada, mide antes y después (una vez por versión)."""
    previo = {m["id"]: m for m in _leer(estado_dir / "mejoras.json", [])}
    salida = []
    for m in MEJORAS:
        anterior = previo.get(m["id"], {})
        if anterior and util.reciente(anterior.get("visto"), VIGIA_INTERVALO_H * 3600, ahora):
            salida.append(anterior)   # como mucho una consulta a GitHub cada 6 h (límite de la API sin token)
            continue
        try:
            r = evaluar_mejora(m, gh)
        except Exception as error:
            if anterior:   # límite de la API o red caída: se conserva lo último visto y se reintenta después
                salida.append({**anterior, "detalle": f"GitHub no responde ({type(error).__name__}, límite o red); "
                                                       "se conserva el último estado"})
                continue
            r = {"estado": "error", "detalle": f"{type(error).__name__}: {str(error)[:160]}"}
        item = {"id": m["id"], "titulo": m["titulo"], **r, "visto": 0 if r.get("estado") == "error" else ahora}
        if r.get("estado") == "publicada":
            if anterior.get("version") == r["version"] and anterior.get("medida"):
                item["medida"] = anterior["medida"]
            elif benchmark is not None:
                item["medida"] = benchmark(r["version"])
        if r.get("estado") != anterior.get("estado") or r.get("version") != anterior.get("version"):
            log(f"mejora {m['id']}: {r.get('estado')}" + (f" en {r['version']}" if r.get("version") else ""))
        salida.append(item)
    _guardar(estado_dir / "mejoras.json", salida)
    return salida


# ── estado, cerrojo y pasada ─────────────────────────────────────────────────────────────────────────────────

def _leer(ruta: Path, defecto):
    try:
        return json.loads(ruta.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return defecto


def _guardar(ruta: Path, datos) -> None:
    ruta.parent.mkdir(parents=True, exist_ok=True)
    tmp = ruta.with_suffix(ruta.suffix + ".tmp")
    tmp.write_text(json.dumps(datos, indent=2, ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, ruta)


@contextmanager
def _cerrojo(ruta: Path):
    with util.cerrojo(str(ruta), no_bloqueante=True, plazo_s=0.05) as cerrojo:
        yield cerrojo.adquirido


def ventana_ociosa(*, procesos: int | None = None,
                    memoria_libre_gib: float | None = None) -> tuple[str | None, str | None]:
    """(motivo para no correr la pasada, motivo para no aplicar cambios); None = sin impedimento.

    Las sondas son ligeras (segundos, un modelo de 0,5 B) y solo esperan a generaciones, descargas,
    benchmarks o poca memoria.
    """
    from gestor_modelos import pruebas_pesadas as pp

    n = pp.procesos_ocupados() if procesos is None else procesos
    if n:
        return f"{n} proceso(s) de generación, descarga o benchmark en marcha", None
    libre = _memoria_libre_gib() if memoria_libre_gib is None else memoria_libre_gib
    if libre is not None and libre < MEMORIA_MINIMA_GIB:
        return f"memoria libre {cantidades.memoria(libre)} (mínimo {cantidades.memoria(MEMORIA_MINIMA_GIB)})", None
    return None, None


def _memoria_libre_gib() -> float | None:
    """Disponible = libre + inactiva + especulativa + purgable (no solo páginas libres)."""
    try:
        salida = subprocess.run(["vm_stat"], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    tam = re.search(r"page size of (\d+) bytes", salida)
    if not tam:
        return None
    paginas = 0
    for clave in ("Pages free", "Pages inactive", "Pages speculative", "Pages purgeable"):
        m = re.search(rf"{clave}:\s+(\d+)\.", salida)
        paginas += int(m.group(1)) if m else 0
    return paginas * int(tam.group(1)) / 2**30


def pasada(log, *, en_seco: bool = True, ahora: float | None = None, estado_dir: Path = ESTADO,
           ventana=None, raices=None, cfg=None, pypi_fn=pypi_json, gh=_gh) -> dict:
    """Una vuelta completa: entornos, vigía de mejoras y JSON de estado para Brida. Nunca reinicia servicios.

    Seco por defecto: decide y mide, no cambia nada. `en_seco=False` aplica lo verificado
    (nunca los entornos protegidos de la configuración).
    """
    _exigir_packaging()
    ahora = time.time() if ahora is None else ahora
    estado_dir.mkdir(parents=True, exist_ok=True)
    with _cerrojo(estado_dir / "pasada.lock") as libre:
        previo = _leer(estado_dir / "estado.json", {})
        if not libre:
            return {**previo, "estado": "ocupada", "generado": ahora}
        motivo, impide_aplicar = (ventana or ventana_ociosa)()
        if motivo:
            log(f"MLX: espero ventana ociosa ({motivo})")
            estado = {"entornos": [], "mejoras": [], **previo, "estado": "espera", "motivo": motivo,
                      "generado": ahora}
            _guardar(estado_dir / "estado.json", estado)
            return estado
        entornos = descubrir(raices, cfg)
        protegidos = entornos_protegidos(cfg)
        resultados = []
        for e in entornos:
            if _entorno_protegido(e, protegidos):
                resultados.append({"id": e.id, "mlx": e.mlx, "estado": "protegido",
                                   "detalle": "entorno protegido de la configuración; no se aplica automáticamente"})
                continue
            try:
                resultados.append(actualizar_entorno(e, ahora=ahora, log=log, en_seco=en_seco,
                                                     pypi_fn=pypi_fn, estado_dir=estado_dir,
                                                     puede_aplicar=impide_aplicar is None, cfg=cfg))
            except Exception as error:
                resultados.append({"id": e.id, "mlx": e.mlx, "estado": "error",
                                   "detalle": _sanear(f"{type(error).__name__}: {error}")})
                log(f"MLX en {e.id}: {type(error).__name__}: {_sanear(error)}")
        benchmark = None
        if entornos:
            referencia = next((x for x in entornos if x.py == "3.12"), entornos[0])
            benchmark = lambda version: medir_version(referencia, version, pypi_fn=pypi_fn)  # noqa: E731
        mejoras = vigilar_mejoras(log, estado_dir=estado_dir, gh=gh, ahora=ahora, benchmark=benchmark)
        estado = {"estado": "lista", "generado": ahora, "entornos": resultados, "mejoras": mejoras,
                  "modo": "en_seco" if en_seco else "aplicar"}
        _guardar(estado_dir / "estado.json", estado)
        return estado


def leer_estado(estado_dir: Path = ESTADO) -> dict:
    """Último estado de la pasada; lo leen el mantenedor, el CLI y Brida."""
    return _leer(estado_dir / "estado.json", {"estado": "sin datos"})


def estado_legible(estado: dict) -> str:
    lineas = [f"MLX · {estado.get('estado', '?')}"]
    if estado.get("motivo"):
        lineas.append(f"  motivo: {estado['motivo']}")
    for e in estado.get("entornos", []):
        lineas.append(f"  {e['id']}: MLX {e['mlx']} · {e['estado']}"
                      + (f" → {e['version']}" if e.get("version") else "")
                      + (f" · {e['bloqueo']}" if e.get("bloqueo") else ""))
    for m in estado.get("mejoras", []):
        lineas.append(f"  {m['id']}: {m.get('estado')}" + (f" en {m['version']}" if m.get("version") else ""))
    return "\n".join(lineas)


def main(argv: list[str]) -> int:
    if "--estado" in argv:
        print(estado_legible(leer_estado()))
        return 0
    if "--aplicar" in argv and "--en-seco" in argv:
        print("--aplicar y --en-seco son incompatibles", file=sys.stderr)
        return 2
    try:
        estado = pasada(print, en_seco="--aplicar" not in argv)
    except RuntimeError as error:
        print(f"MLX: {error}", file=sys.stderr)
        return 2
    print(estado_legible(estado))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
