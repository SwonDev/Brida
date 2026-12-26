"""Cómo se escribe una cantidad: disco y descargas, de 1.000 en 1.000, como el Finder y Hugging Face; memoria, de 1.024 en
1.024, como el Monitor de Actividad. Las dos dicen «GB».

Hasta un decimal (dos en TB), sin ceros de relleno y con coma en español. Solo escribe: lo que se guarda, se compara o se pasa
a un motor sigue en bytes o en GiB. Gemelo de `brida-nucleo/src/cantidades.rs`; en la app, `FormatoNumeros`."""

from __future__ import annotations

GIB = 1024 ** 3
_UNIDADES = (("B", 0), ("KB", 0), ("MB", 1), ("GB", 1), ("TB", 2))


def cifra(valor: float | None, codigo: str = "es", decimales: int = 1) -> str:
    """El número solo, para una frase en la que dos cifras comparten la unidad."""
    texto = f"{float(valor or 0):.{decimales}f}"
    texto = texto.rstrip("0").rstrip(".") if "." in texto else texto
    return texto.replace(".", ",") if codigo == "es" else texto


def _escrita(bytes_: float | None, base: int, codigo: str) -> str:
    valor, unidad = max(0.0, float(bytes_ or 0)), 0
    while unidad < len(_UNIDADES) - 1 and round(valor) >= base:   # lo que redondeado daría «1000 MB» ya es «1 GB»
        valor, unidad = valor / base, unidad + 1
    nombre, decimales = _UNIDADES[unidad]
    return f"{cifra(valor, codigo, decimales)} {nombre}"


def disco(bytes_: float | None, codigo: str = "es") -> str:
    """Lo que ocupa, se descarga o queda libre en un disco, en bytes."""
    return _escrita(bytes_, 1000, codigo)


def memoria(gib: float | None, codigo: str = "es") -> str:
    """Memoria en GiB."""
    return f"{cifra(gib, codigo)} GB"
