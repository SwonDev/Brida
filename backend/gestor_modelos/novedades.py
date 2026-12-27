"""Novedades de motores y de X. Nunca instala nada.

- `motores-descubrir --json [--refrescar]`: motores de inferencia para Apple Silicon que el gestor aún no gestiona, buscados
  en GitHub con unas consultas fijas (API pública, sin token) más las novedades de X marcadas como motor. Caché de 24 h; la
  actualización bajo demanda, como mucho una por hora. Se diferencia de `version_disponible`: eso es la versión nueva de un
  motor que YA está; esto, motores que no están.
- `novedades-x --json [--refrescar]`: la app solo lee la caché. La recoge el backend por medio de Brida (`lectura_x`), que lee
  con su navegador y la sesión de la persona, o, si Brida no está abierta y ese programa existe, con
  `agent-reach twitter search`. Las cookies y la sesión se quedan en el navegador de cada uno; aquí no se leen ni se
  guardan. Recogida: en los extras del vigilante, como mucho cada 6 h y solo con todo ocioso; bajo
  demanda desde la app, como mucho una por hora. Las consultas están en un archivo editable
  (`~/.config/modelos-locales/novedades-x.json`). Solo se guardan campos públicos y el enlace; el texto, redactado y
  recortado. Nunca se ejecuta `login`, `setup` ni `update` de agent-reach, y ante un límite no se reintenta. Brida admite 60
  lecturas por hora en total: una pasada gasta como mucho `MAX_LECTURAS_X`, y la siguiente sigue por donde se quedó.
"""
from __future__ import annotations

import datetime as _dt
import json
import unicodedata
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

from . import rutas, util

VERSION_CONTRATO = 1
CACHE_MOTORES = rutas.estado("novedades-motores.json")
CACHE_X = rutas.estado("novedades-x.json")
CERROJO_X = rutas.estado("novedades-x.lock")
CONSULTAS_X = rutas._p(f"{rutas.H}/.config/modelos-locales/novedades-x.json", "novedades-x-config.json")
AGENT_REACH = f"{rutas.H}/.local/bin/agent-reach"

VIGENCIA_MOTORES_S = 24 * 3600
INTERVALO_X_S = 6 * 3600          # recogida periódica (vigilante)
LIMITE_DEMANDA_S = 3600           # «Actualizar» desde la app: una por hora
MAX_ITEMS_X, MAX_RESUMEN = 200, 280
TIEMPO_CONSULTA_X_S = 120
# Entre dos lecturas se deja un hueco: Brida las atiende por orden y la persona también puede pedir la suya.
MAX_LECTURAS_X, PAUSA_LECTURA_S = 20, 2.0

MODALIDADES_B2 = {"texto", "codigo", "imagen", "video", "audio_voz", "musica", "embeddings", "multimodal", "3d"}
TEMAS_TEXTO = {"mlx-community", "lmstudio-community", "unsloth", "qwen", "gemma", "llama", "mistral",
               "deepseek", "inkling", "hy4"}


def _modalidad_consulta(consulta: dict) -> str | None:
    """Modalidad explícita y acotada de la consulta; `tipo` solo distingue motor de modelo."""
    declarada = consulta.get("modalidad")
    if isinstance(declarada, str) and declarada.casefold() in MODALIDADES_B2:
        return declarada.casefold()
    tema = consulta.get("tema")
    if consulta.get("tipo") == "modelo" and isinstance(tema, str) and tema.strip().casefold() in TEMAS_TEXTO:
        return "texto"
    return None


def leer_cache_motores() -> list[dict]:
    """Lee el último descubrimiento guardado; nunca ejecuta la consulta a GitHub."""
    cache = util.leer_json(CACHE_MOTORES, {}) or {}
    items = cache.get("novedades") if isinstance(cache, dict) else None
    return [item for item in items if isinstance(item, dict)] if isinstance(items, list) else []


def catalogo_motores_cache() -> list[dict]:
    """Compone el catálogo con la caché local de GitHub y fichas curadas, sin consultas externas."""
    from . import catalogo_motores, motores_genericos
    integrados = frozenset(str(f.get("repo")).lower() for f in motores_genericos.leer()["motores"].values()
                           if f.get("estado") == "integrado")
    return catalogo_motores.listar(leer_cache_motores(), integrados)

# Consultas iniciales. El archivo editable manda; esto solo lo crea si falta.
CONSULTAS_X_DEFECTO = {
    "version": 1,
    "limite_por_consulta": 10,
    "consultas": [
        {"tipo": "modelo", "tema": "mlx-community", "consulta": "mlx-community new model MLX"},
        {"tipo": "modelo", "tema": "lmstudio-community", "consulta": "lmstudio-community GGUF"},
        {"tipo": "modelo", "tema": "unsloth", "consulta": "unsloth GGUF new model"},
        {"tipo": "modelo", "tema": "Qwen", "consulta": "Qwen new model release"},
        {"tipo": "modelo", "tema": "Gemma", "consulta": "Gemma new model release"},
        {"tipo": "modelo", "tema": "Llama", "consulta": "Llama new model release"},
        {"tipo": "modelo", "tema": "Mistral", "consulta": "Mistral new model release"},
        {"tipo": "modelo", "tema": "DeepSeek", "consulta": "DeepSeek new model release"},
        {"tipo": "modelo", "tema": "Inkling", "consulta": "Inkling 2 model"},
        {"tipo": "modelo", "tema": "Hy4", "consulta": "Hy4 model release"},
        {"tipo": "motor", "tema": "MLX", "consulta": "MLX Apple release"},
        {"tipo": "motor", "tema": "mlx-lm", "consulta": "mlx-lm release"},
        {"tipo": "motor", "tema": "llama.cpp", "consulta": "llama.cpp release"},
        {"tipo": "motor", "tema": "Ollama", "consulta": "Ollama release"},
        {"tipo": "motor", "tema": "MTPLX", "consulta": "MTPLX"},
        {"tipo": "motor", "tema": "oMLX", "consulta": "oMLX release"},
        {"tipo": "motor", "tema": "Atomic", "consulta": "Atomic local AI server"},
        {"tipo": "motor", "tema": "Splash", "consulta": "Splash inference engine"},
        {"tipo": "motor", "tema": "megakernel", "consulta": "megakernel inference Apple Silicon"},
    ],
}

# GitHub: consultas fijas. Solo repos con actividad en los últimos 120 días y al menos 50 estrellas.
CONSULTAS_GITHUB = (
    "topic:llm-inference topic:apple-silicon",
    "topic:mlx topic:inference",
    "topic:mlx topic:llm",
    "topic:llama-cpp topic:macos",
    "topic:inference-server topic:apple-silicon",
    "topic:mlx topic:stable-diffusion",
    "topic:mlx topic:whisper",
    "topic:mlx topic:text-to-speech",
)

# `categoria`: motor_texto|motor_imagen|motor_audio|motor_video|cliente|otro. Regla explicable, solo con los topics y
# la descripción del repo:
# 1. señales de motor: inferencia, servidor, serving, runtime, engine, CLI, API compatible con OpenAI, kernels;
# 2. señales de cliente: app, aplicación de escritorio o móvil, interfaz de chat, cliente, GUI, extensión…;
# 3. con señales de motor y sin señales de cliente → motor. Con las dos, decide la presencia de servidor o CLI
#    (servidor, serving, OpenAI, CLI, runtime, engine): si está, motor; si no, cliente;
# 4. solo señales de cliente → cliente; ninguna → otro;
# 5. la modalidad del motor es la de más señales (en empate, texto > imagen > audio > vídeo); sin ninguna, texto;
# 6. sin señales de motor ni de cliente, una biblioteca de imagen, audio o vídeo sobre MLX, Metal o Core ML cuenta como
#    motor de esa modalidad. No se aplica a texto: ahí sobran herramientas que solo mencionan GGUF o MLX.
SENALES_MOTOR = {
    "inference": r"\binferenc(?:e|ing)\b", "servidor": r"\bserver\b|inference-server", "serving": r"\bserving\b",
    "runtime": r"\bruntime\b", "engine": r"\bengine\b|inference-engine", "cli": r"\bcli\b|command[- ]line",
    "openai": r"openai[- ](?:api|compatible)", "kernels": r"\bkernels?\b"}
SERVIDOR_O_CLI = {"servidor", "serving", "runtime", "engine", "cli", "openai"}
SENALES_CLIENTE = {
    "app": r"\bapps?\b|desktop|\bios\b|ipad|iphone|menu ?bar|macos-app|swiftui|electron",
    "chat-ui": r"chat[- ]?ui|\bgui\b|front-?end|\binterface\b|web ?ui", "cliente": r"\bclient\b",
    "uso_final": r"meeting|notes|translat|dictation|subtitles?|\bassistant\b|\bagents?\b|plugin|extension|obsidian"}
SENALES_MODALIDAD = {
    "motor_texto": r"\bllms?\b|language model|mlx-lm|\bllama|gguf|\btransformers?\b|text-generation|\bqwen|\bgemma|"
                   r"\bvllm\b|\bmoe\b|tokens?/s",
    "motor_imagen": r"diffus|\bflux\b|mflux|image[- ]generation|comfyui|text-to-image|\bsdxl\b",
    "motor_audio": r"whisper|speech|\btts\b|\basr\b|\baudio\b|\bvoice\b|parakeet|kokoro",
    "motor_video": r"\bvideo\b|text-to-video|\bwan2?\b|\bltx"}
PLATAFORMA_APPLE = r"\bmlx\b|pure-mlx|\bmetal\b|core ?ml"
NOMBRE_MODALIDAD = {"motor_texto": "texto", "motor_imagen": "imagen", "motor_audio": "audio", "motor_video": "vídeo"}


def categoria(topics, descripcion) -> tuple[str, str, list[str]]:
    """(categoria, motivo legible, modalidades con señales) según la regla de arriba."""
    texto = " ".join([*(str(t).lower() for t in topics or []), str(descripcion or "").lower()])
    hallar = lambda tabla: [k for k, rx in tabla.items() if re.search(rx, texto)]
    motor, cliente = hallar(SENALES_MOTOR), hallar(SENALES_CLIENTE)
    cuentas = {k: len(re.findall(rx, texto)) for k, rx in SENALES_MODALIDAD.items()}
    modalidades = [k for k in SENALES_MODALIDAD if cuentas[k]]
    if motor and (not cliente or set(motor) & SERVIDOR_O_CLI):
        orden = list(SENALES_MODALIDAD)
        elegida = max(orden, key=lambda k: (cuentas[k], -orden.index(k))) if modalidades else "motor_texto"
        motivo = (f"motor: {', '.join(motor)}" + (f" (pese a: {', '.join(cliente)})" if cliente else "")
                  + f"; modalidad: {NOMBRE_MODALIDAD[elegida]}"
                  + ("" if modalidades else " (sin señal: se supone texto)"))
        return elegida, motivo, modalidades
    no_texto = [k for k in ("motor_imagen", "motor_audio", "motor_video") if cuentas[k]]
    if not cliente and not motor and no_texto and re.search(PLATAFORMA_APPLE, texto):
        elegida = max(no_texto, key=lambda k: cuentas[k])
        return elegida, f"biblioteca de {NOMBRE_MODALIDAD[elegida]} sobre MLX/Metal/Core ML", modalidades
    if cliente:
        return "cliente", f"cliente: {', '.join(cliente)}" + (
            f"; sin servidor ni CLI (solo: {', '.join(motor)})" if motor else "; sin señales de motor"), modalidades
    return "otro", "sin señales de motor ni de cliente", modalidades
ESTADOS_X = {"NEED_LOGIN": "requiere_sesion", "RATE_LIMITED": "limite", "BUSY": "limite",
             "PLATFORM_BLOCKED": "bloqueado", "NEED_SETUP": "sin_configurar"}
# Lo que contesta el lector de Brida, con los mismos nombres.
LECTURAS_X = {"sin_sesion": "requiere_sesion", "descanso": "limite", "ocupado": "limite", "estructura": "bloqueado"}
RE_ENLACE_X = re.compile(r"https://(?:x\.com|twitter\.com)/[A-Za-z0-9_/]{1,120}")
RE_AUTOR = re.compile(r"[A-Za-z0-9_]{1,15}")
RE_REPO = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,99}/[A-Za-z0-9._-]{1,100}")


def _iso(ts=None) -> str:
    return _dt.datetime.fromtimestamp(ts if ts is not None else time.time(), _dt.timezone.utc).isoformat(
        timespec="seconds")


def _fecha(valor) -> str | None:
    """ISO-8601 de las fechas de GitHub («2026-11-24T10:00:00Z») o de X («Sun Nov 22 18:26:21 +0000 2026»)."""
    if not isinstance(valor, str) or len(valor) > 64:
        return None
    for formato in ("%Y-%m-%dT%H:%M:%SZ", "%a %b %d %H:%M:%S %z %Y"):
        try:
            d = _dt.datetime.strptime(valor.strip(), formato)
            return (d if d.tzinfo else d.replace(tzinfo=_dt.timezone.utc)).astimezone(
                _dt.timezone.utc).isoformat(timespec="seconds")
        except ValueError:
            continue
    try:
        return _dt.datetime.fromisoformat(valor.replace("Z", "+00:00")).astimezone(_dt.timezone.utc).isoformat(
            timespec="seconds")
    except ValueError:
        return None


def sin_controles(texto: str) -> str:
    """Fuera los caracteres de control y de formato Unicode (Cc, Cf, Zl, Zp: bidi, ancho cero…), que
    permitirían disfrazar el texto mostrado. Se conservan el salto de línea y el tabulador."""
    return "".join(c for c in texto if c in "\n\t" or unicodedata.category(c) not in ("Cc", "Cf", "Zl", "Zp", "Cs", "Co"))


def _resumen(texto, limite: int = MAX_RESUMEN) -> str | None:
    """Texto ajeno: dato no fiable. Sin controles Unicode, sin credenciales, prompts ni URL (la redacción común de
    `motores`) y recortado."""
    from .estado_sistema import redactar_texto
    return redactar_texto(sin_controles(texto), limite) if isinstance(texto, str) else None


def _salida(estado="ok", **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "capturado": _iso(), "estado": estado, "error": None, **campos}


# ── motores-descubrir ─────────────────────────────────────────────────────────────────────────────────────────
def _repos_gestionados() -> set[str]:
    from . import motores
    gestionados = set()
    for spec in (motores.registro() or {}).values():
        origen = spec.get("origen") if isinstance(spec, dict) else None
        for o in (origen if isinstance(origen, list) else [origen]):
            if isinstance(o, dict) and isinstance(o.get("repo"), str):
                gestionados.add(o["repo"].lower())
    return gestionados


def _get_github(url: str) -> dict:
    """GET a la API pública de GitHub por el cliente único (caché y límite): sin token, con el proxy configurado,
    con plazo y tamaño acotados."""
    from . import cliente_github, hf

    abridor = urllib.request.build_opener(*hf.manejadores_conexion())
    return cliente_github.obtener(url, abrir=abridor.open, plazo=10)


PLAZO_GITHUB_S = 45   # Plazo total para todas las búsquedas


def _buscar_github(get, desde: str, reloj=time.monotonic) -> tuple[list[dict], list[str]]:
    from . import cliente_github

    vistos, errores = {}, []
    fin = reloj() + PLAZO_GITHUB_S
    for q in CONSULTAS_GITHUB:
        if reloj() >= fin:
            errores.append(f"plazo total de {PLAZO_GITHUB_S} s agotado: faltan búsquedas")
            break
        consulta = f"{q} pushed:>={desde} stars:>=50"
        url = "https://api.github.com/search/repositories?" + urllib.parse.urlencode(
            {"q": consulta, "sort": "stars", "order": "desc", "per_page": 20})
        try:
            datos = get(url)
        except urllib.error.HTTPError as e:
            if e.code in (403, 429):   # límite de GitHub: se para, sin reintentar ni insistir
                errores.append(f"GitHub limita las búsquedas ({e.code}); se reintentará en la próxima actualización")
                break
            errores.append(f"GitHub «{q}»: HTTP {e.code}")
            continue
        except Exception as e:   # noqa: BLE001 — una consulta caída no tumba las demás
            detalle = str(e) if isinstance(e, cliente_github.ErrorRespuesta) else type(e).__name__
            errores.append(f"GitHub «{q}»: {detalle}")
            continue
        for r in (datos.get("items") or []) if isinstance(datos, dict) else []:
            repo = r.get("full_name") if isinstance(r, dict) else None
            if not isinstance(repo, str) or not RE_REPO.fullmatch(repo) or repo.lower() in vistos:
                continue
            topics = [t for t in r.get("topics") or [] if isinstance(t, str)][:30]
            cat, motivo, modalidades = categoria(topics, r.get("description"))
            licencia = r.get("license") if isinstance(r.get("license"), dict) else {}
            spdx = licencia.get("spdx_id") if isinstance(licencia.get("spdx_id"), str) else None
            if not spdx or spdx.upper() in {"NOASSERTION", "OTHER"} \
                    or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.+-]{1,63}", spdx, re.ASCII):
                spdx = None
            vistos[repo.lower()] = {
                "nombre": repo.split("/")[1], "repo": repo, "enlace": f"https://github.com/{repo}",
                "fuente": f"github: {q}", "fecha": _fecha(r.get("created_at")),
                "actualizado": _fecha(r.get("pushed_at")), "resumen": _resumen(r.get("description")),
                "estrellas": r.get("stargazers_count") if isinstance(r.get("stargazers_count"), int) else None,
                "topics": topics, "categoria": cat, "categoria_motivo": motivo, "modalidades": modalidades,
                "licencia": spdx, "archivado": r.get("archived") is True}
    return list(vistos.values()), errores


def motores_descubrir(refrescar: bool = False, *, get=None, ahora=None) -> dict:
    ahora = ahora or time.time()
    cache = util.leer_json(CACHE_MOTORES, {}) or {}
    entera = isinstance(cache.get("novedades"), list) and isinstance(cache.get("ts"), (int, float))
    if entera and util.reciente(cache["ts"], LIMITE_DEMANDA_S if refrescar else VIGENCIA_MOTORES_S, ahora):
        sal = _salida(**{k: cache.get(k) or [] for k in ("fuentes", "novedades", "errores")}, desde_cache=True,
                      por_categoria=_por_categoria(cache.get("novedades") or []))
        sal["capturado"] = _iso(float(cache.get("ts") or ahora))
        if refrescar:
            sal["aviso"] = "solo se puede actualizar una vez por hora"
            sal["proximo_permitido"] = _iso(float(cache["ts"]) + LIMITE_DEMANDA_S)
        return _con_red(sal)
    desde = _dt.datetime.fromtimestamp(ahora - 120 * 86400, _dt.timezone.utc).strftime("%Y-%m-%d")
    novedades, errores = _buscar_github(get or _get_github, desde)
    gestionados = _repos_gestionados()
    for n in novedades:
        n["ya_gestionado"] = n["repo"].lower() in gestionados
    for it in (util.leer_json(CACHE_X, {}) or {}).get("items") or []:   # novedades de X marcadas como motor
        if isinstance(it, dict) and it.get("tipo") == "motor":
            # El tema viene de la consulta de motores (todos de texto): su categoría no se adivina por el texto.
            novedades.append({"nombre": it.get("nombre"), "repo": None, "enlace": it.get("enlace"),
                              "fuente": it.get("procedencia"), "fecha": it.get("fecha"), "actualizado": None,
                              "resumen": it.get("resumen"), "estrellas": None, "ya_gestionado": None, "topics": [],
                              "categoria": "motor_texto",
                              "categoria_motivo": f"consulta de motores de X: tema «{it.get('nombre')}»",
                              "modalidades": ["motor_texto"]})
    # Primero los motores (los que la app enseña por defecto), luego por fecha.
    novedades.sort(key=lambda n: n.get("fecha") or "", reverse=True)
    novedades.sort(key=lambda n: not str(n.get("categoria") or "").startswith("motor_"))
    fuentes = [f"GitHub: {q}" for q in CONSULTAS_GITHUB] + ["caché de novedades-x (tipo motor)"]
    datos = {"ts": ahora, "fuentes": fuentes, "novedades": novedades, "errores": errores}
    util.guardar_json(CACHE_MOTORES, datos)
    sal = _salida("ok" if novedades or not errores else "error", fuentes=fuentes, novedades=novedades,
                  errores=errores, desde_cache=False, por_categoria=_por_categoria(novedades))
    if not novedades and errores:
        sal["error"] = {"codigo": "fuentes", "mensaje": "ninguna fuente respondió"}
    return _con_red(sal)


def _por_categoria(novedades) -> dict:
    cuentas = dict.fromkeys(("motor_texto", "motor_imagen", "motor_audio", "motor_video", "cliente", "otro"), 0)
    for n in novedades or []:
        if isinstance(n, dict) and n.get("categoria") in cuentas:
            cuentas[n["categoria"]] += 1
    return cuentas


def _con_red(sal: dict) -> dict:
    sal["red"] = {"usa": True, "proveedores": ["GitHub"], "peticiones_estimadas": len(CONSULTAS_GITHUB),
                  "coste_conocido": "API pública de GitHub sin token (cupo de búsqueda: 10 por minuto)"}
    sal["instala"] = False
    return sal


# ── novedades-x ───────────────────────────────────────────────────────────────────────────────────────────────
def _consulta_valida(q) -> bool:
    """Una consulta editable nunca puede pasar por opción de agent-reach ni de su backend: sin guion inicial,
    sin controles y acotada. Además se pasa tras «--»."""
    return (isinstance(q, str) and 0 < len(q) <= 100 and not q.lstrip().startswith("-") and q.strip() == q
            and sin_controles(q) == q and "\n" not in q and "\t" not in q)


def consultas_x() -> dict:
    """El archivo editable; si falta, se crea con las consultas iniciales. Uno mal formado no se usa."""
    if not os.path.isfile(CONSULTAS_X):
        try:
            util.guardar_json(CONSULTAS_X, CONSULTAS_X_DEFECTO, modo=0o644)
        except OSError:
            return CONSULTAS_X_DEFECTO
    datos = util.leer_json(CONSULTAS_X, None)
    consultas = (datos or {}).get("consultas") if isinstance(datos, dict) else None
    validas = [c for c in consultas or [] if isinstance(c, dict) and c.get("tipo") in ("modelo", "motor")
               and _consulta_valida(c.get("consulta"))
               and isinstance(c.get("tema"), str) and 0 < len(c["tema"]) <= 60 and sin_controles(c["tema"]) == c["tema"]][:40]
    limite = datos.get("limite_por_consulta") if isinstance(datos, dict) else None
    return {"consultas": validas, "limite_por_consulta": limite if isinstance(limite, int) and 1 <= limite <= 20 else 10,
            "archivo": CONSULTAS_X, "valido": bool(validas)}


def _canal_x(ejecutar) -> dict:
    """Estado del canal de X según `agent-reach doctor --text` (no verifica la sesión ni la toca)."""
    try:
        r = ejecutar([AGENT_REACH, "doctor", "--text"], 60)
    except Exception:   # noqa: BLE001
        return {"estado": "desconocido", "verificado": False}
    for linea in (r.stdout or "").splitlines():
        partes = linea.split()
        if len(partes) >= 2 and partes[1] == "twitter":
            return {"estado": partes[0][:20], "verificado": partes[0] in ("ok", "verified")}
    return {"estado": "desconocido", "verificado": False}


def _destino_recurso(texto: str, tipo: str | None = None) -> dict | None:
    """Reduce enlaces guardados a fichas permitidas; el texto de X nunca pasa a una URL arbitraria."""
    if not isinstance(texto, str) or len(texto) > 20_000:
        return None
    for coincidencia in re.finditer(r"https?://[^\s<>\"']{1,600}", texto, re.IGNORECASE):
        bruto = coincidencia.group(0).rstrip(".,;:!?)]}")
        try:
            partes = urllib.parse.urlsplit(bruto)
            host = (partes.hostname or "").lower()
            puerto = partes.port
        except ValueError:
            continue
        if partes.scheme.lower() != "https" or partes.username or partes.password or puerto is not None:
            continue
        ruta = partes.path.rstrip("/")
        if host in {"huggingface.co", "www.huggingface.co"}:
            m = re.fullmatch(r"/([A-Za-z0-9][A-Za-z0-9_.-]{0,95})/([A-Za-z0-9][A-Za-z0-9_.-]{0,95})", ruta,
                             re.ASCII)
            if m:
                repo = f"{m.group(1)}/{m.group(2)}"
                return {"proveedor": "hf", "identificador": repo, "version": None,
                        "url": f"https://huggingface.co/{repo}"}
        if host in {"civitai.com", "www.civitai.com"}:
            m = re.fullmatch(r"/models/(\d+)(?:/[A-Za-z0-9_-]{1,100})?", ruta, re.ASCII)
            if m:
                version = urllib.parse.parse_qs(partes.query, keep_blank_values=False).get("modelVersionId", [None])[0]
                if version is not None and not re.fullmatch(r"\d{1,20}", version, re.ASCII):
                    version = None
                modelo = m.group(1)
                enlace = f"https://civitai.com/models/{modelo}"
                if version:
                    enlace += f"?modelVersionId={version}"
                return {"proveedor": "civitai", "identificador": modelo, "version": version, "url": enlace}
        if tipo == "motor" and host in {"github.com", "www.github.com"}:
            m = re.fullmatch(r"/([A-Za-z0-9_.-]{1,100})/([A-Za-z0-9_.-]{1,100})", ruta, re.ASCII)
            if m:
                repo = f"{m.group(1)}/{m.group(2)}"
                return {"proveedor": "github", "identificador": repo, "version": None,
                        "url": f"https://github.com/{repo}"}
    return None


def _item_x(it: dict, c: dict, ahora: float, procedencia: str = "agent-reach twitter search «{}»") -> dict | None:
    enlace = it.get("url")
    if not isinstance(enlace, str) or not RE_ENLACE_X.fullmatch(enlace):
        return None
    autor = it.get("author") if isinstance(it.get("author"), str) and RE_AUTOR.fullmatch(it["author"]) else None
    texto = it.get("text") or it.get("title") or ""
    return {"tipo": c["tipo"], "nombre": c["tema"], "enlace": enlace, "autor": autor,
            "fecha": _fecha(it.get("published_at")), "resumen": _resumen(texto),
            "destino": _destino_recurso("\n".join([texto, *it.get("enlaces", ())]), c.get("tipo")), "modalidad": _modalidad_consulta(c),
            "procedencia": procedencia.format(_resumen(c["consulta"], 100) or ""),
            "capturado": _iso(ahora)}


MOTIVO_ENLACE_NO_GUARDADO = "enlace_no_guardado"
MOTIVO_REPO_SIN_VERIFICAR = "repo_sin_verificar"
RE_REPO_EN_TEXTO = re.compile(r"(?<![\w./-])[A-Za-z][\w.-]{0,95}/[A-Za-z][\w.-]{1,95}(?![\w/-])")
UNIDADES_EN_TEXTO = {"s", "sec", "tok", "tokens", "audio", "min", "seg", "gb", "gib", "ms", "mb"}


def _destino_de_cache(item: dict) -> tuple[dict | None, str | None]:
    """Resuelve entradas antiguas sin destino con datos guardados, sin red ni cambios en la caché."""
    from . import catalogo_motores
    texto = f"{item.get('nombre') or ''} {item.get('resumen') or ''}"
    destino = _destino_recurso(texto, item.get("tipo"))
    if destino:
        return destino, None
    nombre = str(item.get("nombre") or "").strip().casefold()
    for ficha in catalogo_motores.listar([]):
        if nombre and nombre in {str(ficha["nombre"]).casefold(), str(ficha["id"]).casefold()}:
            repo = ficha["repo"]
            return ({"proveedor": "github", "identificador": repo, "version": None,
                     "url": f"https://github.com/{repo}"}, None)
    if any(m.split("/")[1].casefold() not in UNIDADES_EN_TEXTO for m in RE_REPO_EN_TEXTO.findall(texto)):
        return None, MOTIVO_REPO_SIN_VERIFICAR
    return None, MOTIVO_ENLACE_NO_GUARDADO


def _con_destino(item: dict) -> dict:
    """Añade destino y modalidad declarada en memoria; no migra el archivo de caché."""
    if isinstance(item.get("destino"), dict):
        destino, motivo = item["destino"], None
    else:
        destino, motivo = _destino_de_cache(item)
    modalidad = item.get("modalidad")
    if not isinstance(modalidad, str) or modalidad not in MODALIDADES_B2:
        modalidad = _modalidad_consulta({"tipo": item.get("tipo"), "tema": item.get("nombre")})
    return {**item, "destino": destino, "destino_motivo": motivo, "modalidad": modalidad}


def _resumen_destinos(items: list[dict]) -> dict:
    motivos: dict[str, int] = {}
    for item in items:
        if item.get("destino") is None:
            clave = item.get("destino_motivo") or MOTIVO_ENLACE_NO_GUARDADO
            motivos[clave] = motivos.get(clave, 0) + 1
    return {"total": len(items), "con_ficha": len(items) - sum(motivos.values()), "motivos": motivos}


# PYTHONDONTWRITEBYTECODE vía para que los procesos aparte no dejen .pyc junto a las fuentes (la suite lo fija en el padre).
ENTORNO_PERMITIDO = ("HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "PYTHONDONTWRITEBYTECODE")


def entorno_minimo(**extra) -> dict:
    """A los procesos de red solo llega una lista cerrada de variables (nada de credenciales heredadas)."""
    return {**{k: os.environ[k] for k in ENTORNO_PERMITIDO if k in os.environ}, "PATH": rutas.PATH_COMPLETO, **extra}


def _ejecutar_real(orden, timeout):
    return subprocess.run(orden, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL,
                          cwd=rutas.cwd_seguro(), env=entorno_minimo())


def _con_brida(cfg: dict, previa: dict, ahora: float) -> dict | None:
    """Una pasada con el lector de Brida; `None` si no está abierta. Para ante lo que otra lectura no va a cambiar."""
    from . import lectura_x
    if not lectura_x.hay_buzon():
        return None
    consultas = cfg["consultas"]
    primera = previa.get("siguiente") if isinstance(previa.get("siguiente"), int) else 0
    orden = [(primera + n) % len(consultas) for n in range(min(len(consultas), MAX_LECTURAS_X))]
    estado, motivo, items, errores, leidas, seguidos = "ok", None, [], [], 0, 0
    siguiente = (primera + len(orden)) % len(consultas) if consultas else 0
    for numero, puesto in enumerate(orden):
        c = consultas[puesto]
        if numero:
            time.sleep(PAUSA_LECTURA_S)
        leido = lectura_x.leer("buscar", c["consulta"], limite=cfg["limite_por_consulta"])
        if leido["estado"] in ("ok", "vacia"):
            leidas, seguidos = leidas + 1, 0
            items += [x for x in (_item_x({"url": p["enlace"], "author": p["autor"], "published_at": p["fecha"], "text": p["texto"],
                                           "enlaces": p["enlaces"]}, c, ahora, "Brida, búsqueda en X «{}»")
                                  for p in leido["publicaciones"]) if x]
            continue
        if leido["estado"] == "no_disponible" and not numero:
            return None
        seguidos += 1
        errores.append(f"«{c['tema']}»: {leido['mensaje']}")
        if leido["estado"] in lectura_x.PARAN or seguidos > 1:
            siguiente = puesto
            # Lo ya leído vale; sin haber entrado en X no hay más que decir hasta que la persona entre.
            if not leidas or leido["estado"] == "sin_sesion":
                estado, motivo = LECTURAS_X.get(leido["estado"], "error"), leido["mensaje"]
            break
    if estado == "ok" and not leidas and errores:
        estado, motivo = "error", None
    return {"estado": estado, "motivo": motivo, "items": items, "errores": errores, "siguiente": siguiente, "lector": "brida",
            "canal": {"estado": estado, "verificado": estado == "ok"}}


def recoger_x(*, ejecutar=None, ahora=None) -> dict:
    """Una pasada por las consultas. Para en seco ante sesión, límite, bloqueo o falta de configuración."""
    ahora = ahora or time.time()
    previa = util.leer_json(CACHE_X, {}) or {}
    cfg = consultas_x()
    recogido = _con_brida(cfg, previa, ahora)
    if recogido is None:
        if not os.path.isfile(AGENT_REACH) and ejecutar is None:
            datos = {**previa, "estado": "no_disponible", "ultimo_intento": ahora, "recogiendo": False, "lector": "brida", "motivo": None,
                     "canal": {"estado": "cerrada", "verificado": False}}
            util.guardar_json(CACHE_X, datos)
            return datos
        recogido = {**_con_agent_reach(cfg, ejecutar or _ejecutar_real, ahora), "siguiente": previa.get("siguiente", 0)}
    vistos, juntos = set(), []
    for it in recogido.pop("items") + [x for x in previa.get("items") or [] if isinstance(x, dict)]:
        if it.get("enlace") not in vistos:
            vistos.add(it.get("enlace"))
            juntos.append(it)
    juntos.sort(key=lambda x: x.get("fecha") or "", reverse=True)
    datos = {**recogido, "ultimo_intento": ahora, "ts": ahora if recogido["estado"] == "ok" else previa.get("ts"),
             "recogiendo": False, "errores": recogido["errores"][:20],
             "consultas": [c["consulta"] for c in cfg["consultas"]], "items": juntos[:MAX_ITEMS_X]}
    util.guardar_json(CACHE_X, datos)
    return datos


def _con_agent_reach(cfg: dict, ejecutar, ahora: float) -> dict:
    estado, items, errores = "ok", [], []
    for c in cfg["consultas"]:
        try:
            r = ejecutar([AGENT_REACH, "twitter", "search", "--limit", str(cfg["limite_por_consulta"]), "--",
                          c["consulta"]], TIEMPO_CONSULTA_X_S)
            d = json.loads(r.stdout or "{}")
        except subprocess.TimeoutExpired:
            errores.append(f"«{c['tema']}»: sin respuesta en {TIEMPO_CONSULTA_X_S} s")
            continue
        except (ValueError, OSError) as e:
            errores.append(f"«{c['tema']}»: {type(e).__name__}")
            continue
        if not isinstance(d, dict) or d.get("ok") is not True:
            codigo = ((d or {}).get("error") or {}).get("code") if isinstance(d, dict) else None
            if codigo in ESTADOS_X:
                estado = ESTADOS_X[codigo]
                break   # nunca se reintenta ni se cambia de cuenta o de backend
            errores.append(f"«{c['tema']}»: {str(codigo or 'error')[:40]}")
            continue
        items += [x for x in (_item_x(it, c, ahora) for it in d.get("items") or [] if isinstance(it, dict)) if x]
    if estado == "ok" and not items and errores:
        estado = "error"
    return {"estado": estado, "motivo": None, "items": items, "errores": errores, "lector": "agent-reach", "canal": _canal_x(ejecutar)}


def _en_marcha() -> bool:
    """¿Hay una recogida con el cerrojo tomado? (una que murió a medias no lo retiene)."""
    with util.cerrojo(CERROJO_X, no_bloqueante=True, plazo_s=0.05) as cerrojo:
        return not cerrojo.adquirido


def _lanzar_recogida(lanzar=None) -> bool:
    """El que lanza toma el cerrojo y se lo pasa al hijo (mismo descriptor heredado), así que entre comprobar
    y recoger nadie más puede lanzar otra. False si ya hay una en marcha."""
    os.makedirs(os.path.dirname(CERROJO_X), exist_ok=True)
    with util.cerrojo(CERROJO_X, no_bloqueante=True, plazo_s=0.05) as cerrojo:
        if not cerrojo.adquirido:
            return False
        previa = util.leer_json(CACHE_X, {}) or {}
        util.guardar_json(CACHE_X, {**previa, "recogiendo": True, "ultimo_intento": time.time()})
        raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        entorno = entorno_minimo(PYTHONPATH=os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p))
        (lanzar or subprocess.Popen)([*rutas.orden_python("gestor_modelos.novedades", "--recoger-x",
                                      "--cerrojo-fd", str(cerrojo.descriptor))],
                                     start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                     stderr=subprocess.DEVNULL, cwd=rutas.cwd_seguro(), env=entorno,
                                     pass_fds=(cerrojo.descriptor,))
    return True


def novedades_x(refrescar: bool = False, *, ahora=None, lanzar=None) -> dict:
    ahora = ahora or time.time()
    cache = util.leer_json(CACHE_X, {}) or {}
    cfg = consultas_x()
    items = [_con_destino(it) for it in cache.get("items") or [] if isinstance(it, dict)]
    items.sort(key=lambda item: item.get("fecha") or "", reverse=True)
    items.sort(key=lambda item: item.get("destino") is None)
    from . import lectura_x
    con_brida = lectura_x.hay_buzon()
    instalado = con_brida or os.path.isfile(AGENT_REACH)
    lector = cache.get("lector") or ("agent-reach" if cache.get("ts") or not con_brida else "brida")
    canal = cache.get("canal") or {"estado": "desconocido", "verificado": False}
    sal = _salida(cache.get("estado") or "sin_datos" if instalado else "no_disponible",
                  canal=canal if instalado else {"estado": "no_instalado", "verificado": False},
                  consultas=[c["consulta"] for c in cfg["consultas"]], archivo_consultas=cfg["archivo"],
                  items=items, errores=list(cache.get("errores") or []),
                  recogiendo=bool(cache.get("recogiendo")) and (
                      _en_marcha() or util.reciente(cache.get("ultimo_intento"), 30, ahora)),
                  ultima_recogida=_iso(float(cache["ts"])) if cache.get("ts") else None)
    if refrescar and instalado:
        ultimo = float(cache.get("ultimo_intento") or 0)
        # Con Brida cerrada no se llegó a pedir nada: al abrirla no hay que esperar.
        if util.reciente(ultimo, LIMITE_DEMANDA_S, ahora) and cache.get("estado") != "no_disponible":
            sal["aviso"] = "solo se puede actualizar una vez por hora"
            sal["proximo_permitido"] = _iso(ultimo + LIMITE_DEMANDA_S)
        elif not cfg["valido"]:
            sal["aviso"] = "el archivo de consultas no tiene ninguna consulta válida"
        elif _lanzar_recogida(lanzar):
            sal["recogiendo"] = True
        else:
            sal["aviso"] = "ya hay una recogida en marcha"
    if sal["estado"] in ("requiere_sesion", "limite", "bloqueado", "sin_configurar", "no_disponible"):
        sal["error"] = {"codigo": sal["estado"], "mensaje": lector == "brida" and instalado and cache.get("motivo") or {
            "requiere_sesion": "X pide iniciar sesión en agent-reach (agent-reach login twitter); el gestor no lo hace",
            "limite": "X limita las peticiones; se reintentará en la próxima recogida",
            "bloqueado": "X bloquea la consulta; no se insiste",
            "sin_configurar": "el canal de X de agent-reach no está configurado",
            "no_disponible": "Para leer las novedades de X, abre Brida y entra en X. "
                             "Para guardar una publicación no hace falta: compártela con Brida desde el menú Compartir o "
                             "guárdala desde la sección X."}[sal["estado"]]}
    sal["red"] = {"usa": bool(refrescar and sal["recogiendo"]), "proveedores": ["X (Brida)" if lector == "brida" else "X (agent-reach)"],
                  "peticiones_estimadas": len(cfg["consultas"]) if refrescar else 0, "coste_conocido": None}
    sal["destinos"] = _resumen_destinos(items)
    from . import catalogo_motores
    sal["catalogo_motores"] = catalogo_motores_cache()
    sal["catalogo_version"] = catalogo_motores.VERSION_CATALOGO
    return sal


def quizas_recoger_x(ocioso: bool, *, ahora=None, lanzar=None) -> bool:
    """Para los extras del vigilante: como mucho cada 6 h y solo con todo ocioso. Si Brida estaba cerrada, se mira cada hora."""
    from . import lectura_x
    if not ocioso or not (lectura_x.hay_buzon() or os.path.isfile(AGENT_REACH)):
        return False
    ahora = ahora or time.time()
    cache = util.leer_json(CACHE_X, {}) or {}
    espera = LIMITE_DEMANDA_S if cache.get("estado") == "no_disponible" else INTERVALO_X_S
    if util.reciente(cache.get("ultimo_intento"), espera, ahora) or not consultas_x()["valido"]:
        return False
    return _lanzar_recogida(lanzar)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--recoger-x"]:
        if sys.argv[2:3] == ["--cerrojo-fd"] and len(sys.argv) == 4 and sys.argv[3].isdigit():
            recoger_x()   # el cerrojo viene tomado por quien lanzó (descriptor heredado)
        else:
            with util.cerrojo(CERROJO_X, no_bloqueante=True, plazo_s=0.05) as cerrojo:
                if not cerrojo.adquirido:
                    sys.exit(0)   # otra recogida en marcha
                recoger_x()
