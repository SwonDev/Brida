"""Una caché de Hugging Face de mentira con la forma que deja `huggingface_hub`: los archivos pequeños, en cada repositorio;
los grandes, en el almacén común `blobs/<xx>/<hash>`, al que enlaza `models--…/blobs/<sha256>`."""
from __future__ import annotations

import hashlib
import os

COMMIT = "c" * 40


def sha256(datos: bytes) -> str:
    return hashlib.sha256(datos).hexdigest()


class CacheDeMentira:
    def __init__(self, hub: str):
        self.hub = os.path.realpath(hub)
        os.makedirs(os.path.join(self.hub, "blobs"), exist_ok=True)
        with open(os.path.join(self.hub, "blobs", ".huggingface-shared-blobs"), "w") as f:
            f.write("1\n")

    def comun(self, datos: bytes) -> str:
        """Dónde va ese contenido en el almacén común. El nombre es otro hash, de la misma longitud que un sha256."""
        nombre = sha256(b"xet:" + datos)
        return os.path.join(self.hub, "blobs", nombre[:2], nombre)

    def guardar_comun(self, datos: bytes) -> str:
        comun = self.comun(datos)
        os.makedirs(os.path.dirname(comun), exist_ok=True)
        if not os.path.exists(comun):
            with open(comun, "wb") as f:
                f.write(datos)
            os.chmod(comun, 0o444)
        open(comun + ".lock", "a").close()
        return comun

    def carpeta(self, repo: str) -> str:
        """`org/modelo` es un modelo; `kernels:org/nombre`, un repositorio de otro tipo."""
        tipo, _, nombre = repo.rpartition(":")
        return os.path.join(self.hub, f"{tipo or 'models'}--" + nombre.replace("/", "--"))

    def blob(self, repo: str, datos: bytes) -> str:
        return os.path.join(self.carpeta(repo), "blobs", sha256(datos))

    def repo(self, repo: str, comunes: dict[str, bytes], propios: dict[str, bytes] | None = None,
             commit: str = COMMIT) -> str:
        """Añade una revisión con sus archivos y devuelve su instantánea."""
        instantanea = os.path.join(self.carpeta(repo), "snapshots", commit)
        os.makedirs(os.path.join(self.carpeta(repo), "blobs"), exist_ok=True)
        os.makedirs(os.path.join(self.carpeta(repo), "refs"), exist_ok=True)
        with open(os.path.join(self.carpeta(repo), "refs", "main"), "w") as f:
            f.write(commit)
        for ruta, datos in {**(propios or {}), **comunes}.items():
            blob = self.blob(repo, datos)
            if ruta in comunes and not os.path.lexists(blob):
                comun = self.guardar_comun(datos)
                os.symlink(os.path.relpath(comun, os.path.dirname(blob)), blob)
                with open(comun + ".refs", "a") as f:
                    f.write(os.path.relpath(blob, self.hub) + "\n")
            elif ruta not in comunes:
                with open(blob, "wb") as f:
                    f.write(datos)
            enlace = os.path.join(instantanea, ruta)
            os.makedirs(os.path.dirname(enlace), exist_ok=True)
            os.symlink(os.path.relpath(blob, os.path.dirname(enlace)), enlace)
        return instantanea
