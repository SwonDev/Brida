"""Una Brida de mentira: recoge los pedidos del buzón de lecturas y contesta lo que diga la prueba, como `BuzonLecturasX.swift`."""
from __future__ import annotations

import json
import os
import threading
from collections.abc import Callable
from pathlib import Path
from unittest import mock


def publicacion(n: int, texto: str, autor: str = "ejemplo", **mas) -> dict:
    """Con los nombres que escribe la app; lo vacío no aparece."""
    return {"id": str(n), "enlace": f"https://x.com/{autor}/status/{n}", "autor": autor, "texto": texto, "fecha": "2026-12-26T10:00:00Z",
            "medios": [], "enlaces": [], **mas}


class BridaLectora:
    """`contestar(pedido)` da los campos de la respuesta, o `None` para no contestar. Los pedidos quedan en `pedidos`.

    Mientras está abierta, el plazo de recogida es largo: con el Mac cargado, uno corto la daría por cerrada."""

    def __init__(self, carpeta: Path, contestar: Callable[[dict], dict | None]):
        from gestor_modelos import lectura_x   # aquí: al importarse mira dónde están los datos
        self.carpeta, self.contestar, self.pedidos, self.permisos = Path(carpeta), contestar, [], []
        self._fin = threading.Event()
        self._hilo = threading.Thread(target=self._atender, daemon=True)
        self._plazo = mock.patch.object(lectura_x, "RECOGIDA_S", 30.0)

    def __enter__(self) -> "BridaLectora":
        self.carpeta.mkdir(mode=0o700, parents=True, exist_ok=True)
        self._plazo.start()
        self._hilo.start()
        return self

    def __exit__(self, *_fallo) -> None:
        self._fin.set()
        self._hilo.join()
        self._plazo.stop()

    def _atender(self) -> None:
        while not self._fin.wait(0.005):
            for pedido in sorted(self.carpeta.glob("pedido-*")):
                if pedido.suffix != ".json":
                    raise AssertionError(f"la app vería a medias {pedido.name}")
                ident = pedido.stem.removeprefix("pedido-")
                self.permisos.append(pedido.stat().st_mode & 0o777)
                datos = json.loads(pedido.read_text("utf-8"))
                pedido.unlink()
                self.pedidos.append(datos)
                respuesta = self.contestar(datos)
                if respuesta is not None:
                    temporal = self.carpeta / f".respuesta-{ident}.tmp"
                    temporal.write_text(json.dumps({"version_contrato": 1, "id": ident, "estado": "ok", "publicaciones": [], **respuesta}), "utf-8")
                    os.replace(temporal, self.carpeta / f"respuesta-{ident}.json")
