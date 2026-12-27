"""Las categorías que se llenan solas con lo guardado de X. Mismo archivo y mismas reglas que `CategoriasX.swift`.

Una categoría es un nombre y unas pistas: un enlace (`github.com/anomalyco/blood*`), `@usuario`, una palabra o frase, o
varias cosas a la vez (`blood + anomaly`). Lo puesto o quitado a mano manda sobre las pistas.

La app y este servicio escriben `X/categorias.json`: cada cambio se hace con el cerrojo `.categorias.lock` y se publica
con un cambio de nombre. Un archivo que no se entiende no se toca.
"""
from __future__ import annotations

import fcntl
import json
import os
import re
import tempfile
import time
import unicodedata
import uuid

VERSION = 1
MAXIMAS, MAX_PISTAS, MAX_PISTA, MAX_NOMBRE = 60, 40, 120, 40
MAX_BYTES, MAX_TEXTO = 4 * 1024 * 1024, 16_000
DE_SERIE = (
    ("B10D0000-0000-4000-8000-000000000001", "Blood", (
        "github.com/anomalyco/blood*", "written in blood", "escrito en blood", "bloodlang", "awesome-blood", "blood lang",
        "blood + anomaly", "blood + anomalyco", "blood + opencode", "blood + rune", "blood + rust", "blood + zig", "blood + compiler",
        "blood + compilador", "blood + programming", "blood + language", "blood + lenguaje", "blood + github", "用 blood", "blood + 语言")),
    ("B10D0000-0000-4000-8000-000000000002", "Rune", (
        "github.com/anomalyco/rune*", "github.com/anomalyco/opencode-rune", "github.com/anomalyco/anomaly-rune-ui", "built with rune",
        "hecho con rune", "awesome-rune", "rune-kit", "rune + anomaly", "rune + anomalyco", "rune + opencode", "rune + blood", "rune + rust",
        "rune + gpui", "rune + native ui", "rune + framework", "rune + github", "rune + 框架")),
    ("B10D0000-0000-4000-8000-000000000003", "Rust", (
        "rust", "rustc", "rustlang", "cargo + crate", "crates.io", "github.com/rust-lang/*", "escrito en rust",
        "written in rust", "gpui", "tokio", "tauri", "borrow checker", "用 rust")),
    ("B10D0000-0000-4000-8000-000000000004", "Motores", (
        "mlx", "mlx-lm", "llama.cpp", "ollama", "vllm", "sglang", "lm studio", "omlx", "mtplx",
        "github.com/ggml-org/*", "github.com/ml-explore/*", "inference engine", "motor de inferencia",
        "speculative decoding", "kv cache", "tok/s", "tokens/s", "tokens per second", "quantization", "cuantización",
        "推理引擎", "量化")),
    ("B10D0000-0000-4000-8000-000000000005", "Modelos", (
        "huggingface.co/*", "civitai.com/models/*", "open weights", "open-weight", "pesos abiertos", "gguf",
        "safetensors", "lora", "qwen", "gemma", "llama", "mistral", "deepseek", "glm", "kimi", "text-to-image",
        "text-to-video", "开源模型", "权重")),
    ("B10D0000-0000-4000-8000-000000000006", "Desarrollo", (
        "github.com/*", "gitlab.com/*", "codeberg.org/*", "open source", "open-source", "código abierto", "typescript",
        "javascript", "python", "swift", "swiftui", "sdk", "cli", "compiler", "compilador", "framework", "coding",
        "programar", "developer tools", "开源", "编程")),
    ("B10D0000-0000-4000-8000-000000000007", "IA", (
        "ai", "ia", "llm", "llms", "agent", "agents", "agente", "agentes", "mcp", "prompt", "claude", "chatgpt", "gpt",
        "openai", "anthropic", "gemini", "codex", "machine learning", "inteligencia artificial",
        "artificial intelligence", "人工智能", "大模型", "智能体")),
)


class ErrorCategorias(ValueError):
    """No se pudo leer o cambiar. El mensaje es nuestro."""


def _comparable(texto: str) -> str:
    if texto.isascii():   # sin nada que descomponer, da lo mismo y es mucho más rápido
        return texto.lower()
    descompuesto = unicodedata.normalize("NFKD", texto).casefold()
    return "".join(c for c in descompuesto if not unicodedata.combining(c))


def _linea(texto: object) -> str:
    return " ".join("".join(" " if unicodedata.category(c)[0] == "C" or unicodedata.category(c) in ("Zl", "Zp") else c
                            for c in str(texto or "")).split())


def direccion(texto: str) -> str:
    """Una dirección sin lo que no la distingue."""
    resto = texto.lower()
    for principio in ("https://", "http://", "www."):
        resto = resto.removeprefix(principio)
    resto = resto.rstrip("/")
    return "huggingface.co/" + resto[6:] if resto.startswith("hf.co/") else resto


def _contiene(texto: str, palabra: str) -> bool:
    antes = r"(?<![a-z0-9])" if re.match(r"[a-z0-9]", palabra) else ""
    despues = r"(?![a-z0-9])" if re.search(r"[a-z0-9]\Z", palabra) else ""
    return bool(palabra) and re.search(antes + re.escape(palabra) + despues, texto) is not None


class Buscable:
    """Una publicación guardada, preparada para buscar pistas en ella."""

    def __init__(self, elemento: dict):
        def lista(valor: object) -> list[dict]:
            return [x for x in valor if isinstance(x, dict)] if isinstance(valor, list) else []

        raiz = elemento.get("raiz") if isinstance(elemento.get("raiz"), dict) else {}
        marcador = elemento.get("marcador") if isinstance(elemento.get("marcador"), dict) else {}
        publicaciones, entidades = [raiz, *lista(elemento.get("respuestas"))], lista(marcador.get("entidades"))
        enlaces = [str(e.get("url") or "") for p in publicaciones for e in lista(p.get("enlaces")) if not e.get("acortado")]
        enlaces += [u for e in entidades for u in e.get("urlsFuente") or [] if isinstance(u, str)]
        escrito = [str(p.get("texto") or "") for p in publicaciones] + [str(marcador.get("resumen") or "")]
        escrito += [str(e.get("nombre") or "") for e in entidades]
        self.autor = str(raiz.get("usuario") or "").lower()
        self.direcciones = [direccion(e) for e in enlaces if e]
        self.texto = _comparable("\n".join(escrito)[:MAX_TEXTO] + "\n" + "\n".join(self.direcciones))
        self.identificadores = {str(p.get("identificador")) for p in publicaciones if p.get("identificador")}

    def casa(self, categoria: dict) -> bool:
        if self.identificadores & set(categoria["excluidas"]):
            return False
        return bool(self.identificadores & set(categoria["incluidas"])) or any(map(self.lleva, categoria["pistas"]))

    def lleva(self, pista: str) -> bool:
        partes = [p.strip(" ") for p in pista.split(" + ") if p.strip(" ")]
        return bool(partes) and all(map(self._lleva_parte, partes))

    def _lleva_parte(self, parte: str) -> bool:
        if parte.startswith("@"):
            return parte[1:].lower() == self.autor
        if "/" in parte and " " not in parte and ("://" in parte or "." in parte.lstrip("/").split("/", 1)[0]):
            if parte.endswith("*"):
                return any(d.startswith(direccion(parte[:-1])) for d in self.direcciones)
            principio = direccion(parte)
            return any(d == principio or d.startswith(tuple(principio + fin for fin in "/?#")) for d in self.direcciones)
        return _contiene(self.texto, _comparable(parte))


def _de_serie() -> list[dict]:
    return [{"id": id_, "nombre": nombre, "pistas": list(pistas), "incluidas": [], "excluidas": []} for id_, nombre, pistas in DE_SERIE]


def _textos(valor: object) -> bool:
    return isinstance(valor, list) and all(isinstance(x, str) for x in valor)


def leer(archivo: str) -> list[dict]:
    """Las categorías de la persona; sin archivo, las de serie."""
    try:
        if os.path.getsize(archivo) > MAX_BYTES:
            raise ErrorCategorias("El archivo de categorías de X no se puede leer.")
        with open(archivo, encoding="utf-8") as abierto:
            datos = json.load(abierto)
    except FileNotFoundError:
        return _de_serie()
    except (OSError, ValueError) as e:
        raise ErrorCategorias("El archivo de categorías de X no se puede leer.") from e
    categorias = datos.get("categorias") if isinstance(datos, dict) and datos.get("version") == VERSION else None
    if not isinstance(categorias, list) or not all(
            isinstance(c, dict) and isinstance(c.get("id"), str) and isinstance(c.get("nombre"), str)
            and all(_textos(c.get(campo)) for campo in ("pistas", "incluidas", "excluidas")) for c in categorias):
        raise ErrorCategorias("El archivo de categorías de X no se puede leer.")
    return categorias


def _pistas(crudas: list[str]) -> list[str]:
    limpias: dict[str, str] = {}
    for cruda in crudas:
        pista = _linea(cruda)
        if any(c.isalnum() for c in pista) and len(pista) <= MAX_PISTA:
            limpias.setdefault(_comparable(pista), pista)
    return list(limpias.values())[:MAX_PISTAS]


def guardar(archivo: str, nombre: str, pistas: list[str], publicaciones: list[str]) -> dict:
    """Crea la categoría, o añade a la que ya se llama así. Nunca quita: eso se hace en la app."""
    nombre = _linea(nombre)
    if not 1 <= len(nombre) <= MAX_NOMBRE:
        raise ErrorCategorias(f"El nombre de la categoría debe tener de 1 a {MAX_NOMBRE} letras.")
    os.makedirs(os.path.dirname(archivo), exist_ok=True)
    descriptor = os.open(os.path.join(os.path.dirname(archivo), ".categorias.lock"),
                         os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        for intento in range(6):
            try:
                fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if intento == 5:
                    raise ErrorCategorias("Otro cambio de categorías está en marcha. Vuelve a probar.") from None
                time.sleep(0.05)
        categorias = leer(archivo)
        categoria = next((c for c in categorias if _comparable(c["nombre"]) == _comparable(nombre)), None)
        nueva = categoria is None
        if categoria is None:
            if len(categorias) >= MAXIMAS:
                raise ErrorCategorias(f"Ya hay {MAXIMAS} categorías. Quita alguna para crear otra.")
            categoria = {"id": str(uuid.uuid4()).upper(), "nombre": nombre, "pistas": [], "incluidas": [], "excluidas": []}
            categorias.append(categoria)
        categoria["pistas"] = _pistas([*categoria["pistas"], *pistas])
        categoria["incluidas"] = sorted({*categoria["incluidas"], *publicaciones})
        categoria["excluidas"] = sorted(set(categoria["excluidas"]) - set(publicaciones))
        if not categoria["pistas"] and not categoria["incluidas"]:
            categoria["pistas"] = [nombre]
        publicar(archivo, {"version": VERSION, "categorias": categorias})
        return {**categoria, "nueva": nueva}
    finally:
        os.close(descriptor)


def publicar(archivo: str, datos: dict) -> None:
    """Escribe un archivo de la app con un cambio de nombre y solo para la persona (0600): nunca queda a medias."""
    descriptor, temporal = tempfile.mkstemp(dir=os.path.dirname(archivo), prefix=f".{os.path.basename(archivo)}.", suffix=".tmp")
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as abierto:
            json.dump(datos, abierto, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
            abierto.flush()
            os.fsync(abierto.fileno())
        os.replace(temporal, archivo)
    except BaseException:
        os.unlink(temporal)
        raise
