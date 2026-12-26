"""Descarga reanudable por rangos HTTP de los archivos grandes de Hugging Face.

Por qué existe (medido con huggingface_hub 2.4.0 y hf_xet 1.8.0): con Xet, cada intento escribe un `.incomplete`
con un sufijo aleatorio y su caché de trozos no guarda nada, así que una descarga cortada se vuelve a bajar entera;
sin Xet, el cliente HTTP de huggingface_hub iba a 2,4 MB/s. El CDN de HF sí respeta `Range` (206) y con 4
conexiones se llega al tope de la línea (~18 MB/s, lo mismo que Xet). Patrón de atomic-server (ADR «atc downloads
its own models»: rangos, sidecar y verificación antes de renombrar), adaptado a la caché estándar.

- Trozos de 64 MiB con 4 conexiones; cada trozo terminado se apunta en `<blob>.parcial.json`. Al reanudar solo se
  piden los que faltan (como mucho se repiten los trozos que estaban a medias).
- Se escribe en la estructura estándar de la caché de HF dentro de la biblioteca (`blobs/<sha256>` y el enlace de
  `snapshots/<commit>/<ruta>`), nunca con `--local-dir`; huggingface_hub reconoce el archivo y no lo repite.
- SHA-256 completo contra el de la API antes de activar el archivo; si no coincide, se descarta lo parcial.
- El token va en la cabecera solo hacia huggingface.co (`hf.abrir` lo quita al redirigir al CDN).
"""
from __future__ import annotations

import errno
import hashlib
import os
import queue
import re
import threading
import time
import urllib.parse

from . import cache_hf, hf, util

TROZO = 64 * 1024**2
CONEXIONES = 4
UMBRAL = 128 * 1024**2        # por debajo, huggingface_hub (Xet) basta: cortar a medias cuesta poco
REINTENTOS = 3
RECONEXIONES_MAX = 12       # cortes seguidos de un mismo trozo (aunque avance): más allá, se informa del error
SIN_AVANCE_S = 30.0         # sin recibir un byte en este tiempo: se corta la conexión y se reconecta desde donde iba
RE_CONTENT_RANGE = re.compile(r"bytes ([0-9]+)-([0-9]+)/([0-9]+)")
PAUSADO = "@pausado"     # señal interna: la pausa paró la red y los tramos quedan guardados


class Limitador:
    """Caudal máximo compartido por las conexiones de un archivo (token bucket); sin tasa, nunca duerme."""

    def __init__(self, bytes_por_segundo: int, dormir=None):
        self.tasa = max(0, int(bytes_por_segundo or 0))
        self._dormir = dormir or time.sleep
        self._cerrojo = threading.Lock()
        self._presupuesto = float(self.tasa)
        self._marca = time.monotonic()

    def tomar(self, cantidad: int) -> None:
        if self.tasa <= 0 or cantidad <= 0:
            return
        with self._cerrojo:
            ahora = time.monotonic()
            self._presupuesto = min(self.tasa, self._presupuesto + (ahora - self._marca) * self.tasa)
            self._marca = ahora
            falta = cantidad - self._presupuesto
            if falta > 0:
                self._dormir(falta / self.tasa)
                self._marca = time.monotonic()
                self._presupuesto = 0.0
            else:
                self._presupuesto -= cantidad


def con_tope(mb_por_segundo: int | None) -> Limitador | None:
    """El tope que la persona pone a las descargas, en MB/s de disco (1.000.000 de bytes); 0 es sin tope."""
    return Limitador(int(mb_por_segundo) * 1000 ** 2) if mb_por_segundo else None


def parcial(blob: str) -> str:
    return blob + ".parcial"


def estado(blob: str) -> str:
    return blob + ".parcial.json"


def _enlazar(blob: str, enlace: str) -> None:
    os.makedirs(os.path.dirname(enlace), exist_ok=True)
    relativo = os.path.relpath(blob, os.path.dirname(enlace))
    if os.path.lexists(enlace):
        if os.path.realpath(enlace) == os.path.realpath(blob):
            return
        os.unlink(enlace)
    os.symlink(relativo, enlace)


def descargar_archivo(repo: str, sha: str, ruta: str, sha256: str | None, tam: int, cache_dir: str,
                      token: str | None = None, al_progreso=None, conexiones: int = CONEXIONES,
                      pausa=None, limitador: Limitador | None = None, solo_hosts_pesos: bool = False,
                      git_oid: str | None = None) -> str:
    """Descarga (o reanuda) un archivo de la caché de HF y devuelve su ruta en la instantánea.

    La referencia es **exactamente una**: el SHA-256 del contenido (LFS y los no LFS con hash calculado) o el `oid`
    git del blob (`sha1("blob <tam>\\0" + contenido)`, el que publica el Hub para los archivos pequeños que no son
    LFS). Se comprueba sobre el temporal antes de publicarlo.

    `al_progreso()` se llama cada `hf.INTERVALO_PROGRESO` s; si devuelve True se guarda lo hecho y se lanza
    `hf.Cancelado`. Con `pausa` puesta los hilos dejan de pedir datos sin descartar los tramos verificados y se
    devuelve `PAUSADO`. `limitador` reparte el tope de bytes/s entre todas las conexiones. Con `solo_hosts_pesos`
    la petición y cada salto de redirección se atan a la allowlist única de pesos (`hf.host_peso_permitido`): lo
    usa la descarga de las listas cerradas."""
    hf._validar_ruta(ruta)
    sha256 = (sha256 or "").lower() or None
    git_oid = (git_oid or "").lower() or None
    if bool(sha256) == bool(git_oid):
        raise ValueError("hace falta exactamente una referencia del archivo: sha256 o git_oid")
    if sha256 and not re.fullmatch(r"[0-9a-f]{64}", sha256):
        raise ValueError("el SHA-256 del archivo no es válido")
    if git_oid and not re.fullmatch(r"[0-9a-f]{40}", git_oid):
        raise ValueError("el oid git del archivo no es válido")
    if not hf.RE_SHA.match(sha or ""):
        raise ValueError("hace falta el commit del archivo")
    if not isinstance(tam, int) or isinstance(tam, bool) or tam <= 0:
        raise ValueError("el tamaño del archivo debe ser positivo")
    referencia = sha256 or git_oid
    carpeta = hf._carpeta_repo(cache_dir, repo)
    blob = os.path.join(carpeta, "blobs", referencia)
    enlace = os.path.join(carpeta, "snapshots", sha, *ruta.split("/"))
    if os.path.isfile(blob) and os.path.getsize(blob) == tam:
        if not git_oid or hf.git_oid_archivo(blob, tam) == git_oid:
            _enlazar(blob, enlace)
            return enlace
        cache_hf.retirar(blob)   # el blob no corresponde a su nombre: se descarta y se vuelve a bajar
    os.makedirs(os.path.dirname(blob), exist_ok=True)
    n = (tam + TROZO - 1) // TROZO
    previo = util.leer_json(estado(blob), None)
    if not isinstance(previo, dict):
        previo = {}
    hashes = {}
    hechos = set()
    if (previo.get("version") == 2 and previo.get("tam") == tam and previo.get("sha256") == sha256
            and previo.get("git_oid") == git_oid
            and previo.get("trozo") == TROZO and os.path.isfile(parcial(blob))
            and os.path.getsize(parcial(blob)) == tam):
        hashes_previos = previo.get("hashes") if isinstance(previo.get("hashes"), dict) else {}
        fd_prev = os.open(parcial(blob), os.O_RDONLY)
        try:
            for i in previo.get("hechos") or []:
                if not isinstance(i, int) or isinstance(i, bool) or not 0 <= i < n:
                    continue
                esperado = hashes_previos.get(str(i))
                if not isinstance(esperado, str) or not re.fullmatch(r"[0-9a-f]{64}", esperado):
                    continue
                inicio = i * TROZO
                longitud = min(TROZO, tam - inicio)
                h = hashlib.sha256()
                pos = 0
                while pos < longitud:
                    bloque = os.pread(fd_prev, min(1 << 20, longitud - pos), inicio + pos)
                    if not bloque:
                        break
                    h.update(bloque)
                    pos += len(bloque)
                if pos == longitud and h.hexdigest() == esperado:
                    hechos.add(i)
                    hashes[str(i)] = esperado
        finally:
            os.close(fd_prev)
    from . import espacio
    ya_descargados = sum(min(TROZO, tam - i * TROZO) for i in hechos)
    espacio.comprobar(cache_dir, tam - ya_descargados)
    fd = os.open(parcial(blob), os.O_RDWR | os.O_CREAT | (0 if hechos else os.O_TRUNC), 0o644)
    try:
        os.ftruncate(fd, tam)
        cola: queue.Queue[int] = queue.Queue()
        for i in range(n):
            if i not in hechos:
                cola.put(i)
        url = hf.url(f"{repo}/resolve/{urllib.parse.quote(sha, safe='')}/{urllib.parse.quote(ruta, safe='/')}")
        cerrojo, parar, errores = threading.Lock(), threading.Event(), []

        def apuntar() -> None:
            util.guardar_json(estado(blob), {"repo": repo, "commit": sha, "ruta": ruta, "tam": tam,
                                             "version": 2, "sha256": sha256, "git_oid": git_oid, "trozo": TROZO,
                                             "hechos": sorted(hechos), "hashes": dict(hashes)})

        def trabajador() -> None:
            while not parar.is_set():
                try:
                    i = cola.get_nowait()
                except queue.Empty:
                    return
                inicio, fin = i * TROZO, min(tam, (i + 1) * TROZO) - 1
                pos = inicio
                h = hashlib.sha256()
                sin_avance = reconexiones = 0
                while pos <= fin:
                    # La pausa deja el hilo esperando sin pedir más bytes; lo ya escrito se conserva.
                    while pausa is not None and pausa.is_set() and not parar.is_set():
                        time.sleep(0.05)
                    if parar.is_set():
                        return
                    antes = pos
                    pausa_en_lectura = False
                    try:
                        # El plazo de espera de cada lectura es el de «sin avance»: si la conexión se queda
                        # atascada, salta y se reconecta desde `pos` sin repetir lo ya escrito.
                        r = hf.abrir(url, token=token, cabeceras={"Range": f"bytes={pos}-{fin}"},
                                     solo_hosts_pesos=solo_hosts_pesos, timeout=SIN_AVANCE_S)
                        try:
                            m = RE_CONTENT_RANGE.fullmatch(str(r.headers.get("Content-Range") or ""))
                            if r.status != 206 or not m or tuple(map(int, m.groups())) != (pos, fin, tam):
                                raise hf.ErrorHf("el servidor no respeta los rangos; no se puede descargar por trozos")
                            # Nunca más allá del rango pedido: un servidor que mande de más no pisa otro trozo.
                            while not parar.is_set() and pos <= fin and (bloque := r.read(min(1 << 20, fin + 1 - pos))):
                                if pausa is not None and pausa.is_set():
                                    # Con la pausa puesta se suelta la conexión HTTP; se retoma al reanudar.
                                    pausa_en_lectura = True
                                    break
                                if parar.is_set():
                                    break
                                if limitador is not None:
                                    limitador.tomar(len(bloque))
                                os.pwrite(fd, bloque, pos)
                                h.update(bloque)
                                pos += len(bloque)
                        finally:
                            r.close()
                    except (OSError, hf.ErrorRemoto) as e:
                        if parar.is_set():
                            return
                        # Sin sitio en el disco, reintentar no arregla nada: sale ya para que la descarga se ponga en pausa.
                        if getattr(e, "errno", None) == errno.ENOSPC or isinstance(e, hf.ErrorHf) and "rangos" in str(e):
                            errores.append(e)
                            parar.set()
                            return
                        sin_avance = 0 if pos > antes else sin_avance + 1
                        reconexiones += 1
                        if sin_avance >= REINTENTOS or reconexiones >= RECONEXIONES_MAX:
                            errores.append(e)
                            parar.set()
                            return
                        time.sleep(2 ** min(sin_avance, 3))
                        continue
                    if parar.is_set():
                        return
                    if pausa_en_lectura:   # arriba espera a que se reanude y vuelve a pedir desde `pos`
                        continue
                    if pos < fin + 1:
                        # La conexión se cerró o se cortó sin terminar el trozo: se reconecta desde `pos`.
                        sin_avance = 0 if pos > antes else sin_avance + 1
                        reconexiones += 1
                        if sin_avance >= REINTENTOS or reconexiones >= RECONEXIONES_MAX:
                            errores.append(hf.ErrorHf(f"trozo {i} incompleto ({pos - inicio} de {fin + 1 - inicio} bytes)"))
                            parar.set()
                            return
                        time.sleep(2 ** min(sin_avance, 3))
                        continue
                with cerrojo:
                    hechos.add(i)
                    hashes[str(i)] = h.hexdigest()
                    try:
                        apuntar()
                    except OSError as e:   # el disco se llenó justo al anotar el trozo
                        errores.append(e)
                        parar.set()
                        return

        hilos = [threading.Thread(target=trabajador, daemon=True) for _ in range(max(1, conexiones))]
        for h in hilos:
            h.start()
        while any(h.is_alive() for h in hilos):
            for h in hilos:
                h.join(timeout=hf.INTERVALO_PROGRESO / max(1, len(hilos)))
            if pausa is not None and pausa.is_set() and not parar.is_set():
                parar.set()
                for h in hilos:
                    h.join()
                with cerrojo:
                    apuntar()
                return PAUSADO
            if al_progreso and not parar.is_set() and al_progreso():
                parar.set()
                for h in hilos:
                    h.join()
                with cerrojo:
                    apuntar()
                raise hf.Cancelado("descarga cancelada; lo ya descargado queda para reanudar")
        if errores:
            raise errores[0]
        if len(hechos) != n:
            raise hf.ErrorHf("la descarga terminó sin todos los trozos; se reanudará")
    finally:
        os.close(fd)
    if sha256:
        h = hashlib.sha256()
        with open(parcial(blob), "rb") as f:
            while bloque := f.read(8 * 1024 * 1024):
                h.update(bloque)
        obtenido, tipo = h.hexdigest(), "SHA-256"
    else:
        obtenido, tipo = hf.git_oid_archivo(parcial(blob), tam), "oid git"
    if obtenido != referencia:
        for r in (parcial(blob), estado(blob)):   # lo nuestro, y no sirve: se descarta
            try:
                os.unlink(r)
            except OSError:
                pass
        raise hf.ErrorIntegridad(f"{ruta}: {tipo} distinto del publicado; descartado")
    cache_hf.sustituir(blob, parcial(blob))
    try:
        os.unlink(estado(blob))
    except OSError:
        pass
    _enlazar(blob, enlace)
    return enlace


def bytes_de(blob: str) -> int:
    """Bytes ya descargados de un archivo que va por rangos y está a medias; 0 si no lo está."""
    e = util.leer_json(estado(blob), {}) or {}
    return min(int(e.get("tam") or 0), len(e.get("hechos") or []) * int(e.get("trozo") or TROZO)) if os.path.isfile(parcial(blob)) else 0


def bytes_hechos(carpeta_blobs: str) -> int:
    """Bytes ya descargados de los archivos que van por rangos (según su `.parcial.json`)."""
    total = 0
    try:
        nombres = os.listdir(carpeta_blobs)
    except OSError:
        return 0
    for nombre in nombres:
        if nombre.endswith(".parcial.json"):
            total += bytes_de(os.path.join(carpeta_blobs, nombre.removesuffix(".parcial.json")))
    return total
