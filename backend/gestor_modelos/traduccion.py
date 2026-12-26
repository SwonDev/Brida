"""Traducción sin red: catálogo versionado y gestor de paquetes Argos.

`catalogo_traduccion.json` es dato, no código: cada fila declara par, ruta directa o
pivote, motor y versión, revisión, licencias separadas con su fuente y atribución,
procedencia, bytes, SHA-256, URL, estado y los recursos de segmentación de Stanza que el
paquete necesita. Sin expediente completo la fila no se instala y explica la causa.

El gestor instala solo con consentimiento explícito, bajo un cerrojo por paquete, en la
raíz de modelos de `rutas.py`: descarga a staging, verifica bytes y SHA-256, extrae el
paquete a su carpeta, le añade los recursos de Stanza verificados, ejecuta un humo sobre
ESE paquete y conmuta el activo con un único `rename` de enlace. Si falla un paso, incluido
el guardado del estado, se vuelve atrás y el paquete anterior sigue activo.

Por qué los recursos de Stanza van con el paquete: el `stanza/` de un `.argosmodel` trae un
`resources.json` y un tokenizador anteriores a Stanza 1.10.1, que Argos exige y que no los
carga; sin recursos válidos Argos los descarga en CADA traducción. Brida los fija por commit,
los descarga una vez con el consentimiento y el motor corre con `download_method=None`.

Cada fallo devuelve su código: la red caída no es un paquete dañado ni un disco lleno.
"""

from __future__ import annotations

import contextlib
import errno
import functools
import json
import os
import re
import shutil
import time
import zipfile
import zlib

from . import espacio, hf, motores, rutas, util

VERSION_CONTRATO = 1
CATALOGO = os.path.join(os.path.dirname(__file__), "catalogo_traduccion.json")
MAX_TEXTO = 12_000
RE_SHA256 = re.compile(r"^[0-9a-f]{64}$")
RE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
RE_LICENCIA = re.compile(r"^[A-Za-z0-9.+-]{2,40}$")
RE_RUTA = re.compile(r"^(?!.*\.\.)[A-Za-z0-9_][A-Za-z0-9._-]*(/[A-Za-z0-9_][A-Za-z0-9._-]*)*$")
MUTABLES = {"main", "master", "latest", "head", "develop", "dev"}
LICENCIAS_VACIAS = {"", "sin dato", "desconocida", "pendiente", "no disponible", "n/a"}
# Cada licencia SPDX conocida tiene UNA página canónica; la fuente del dato va aparte, en `licencia_fuente`.
LICENCIAS_URL = {
    "CC-BY-4.0": "https://creativecommons.org/licenses/by/4.0/",
    "CC0-1.0": "https://creativecommons.org/publicdomain/zero/1.0/",
    "MIT": "https://opensource.org/license/MIT",
    "Apache-2.0": "https://www.apache.org/licenses/LICENSE-2.0",
}
CAMPOS_OBLIGATORIOS = ("id", "origen", "destino", "motor", "motor_version", "version",
                       "licencia_codigo", "licencia_paquete", "procedencia")
CAMPOS_PLAN = ("id", "origen", "destino", "tipo", "segmentos", "motor", "motor_version", "version",
               "revision", "licencia_codigo", "licencia_paquete", "licencia_fuente", "licencia_url",
               "atribucion", "procedencia", "bytes", "sha256", "url", "recursos")
RESPUESTA_INSTALAR = ("bytes", "sha256", "licencia_codigo", "licencia_paquete", "licencia_fuente", "atribucion",
                      "origen", "destino")
# El humo traduce una frase del idioma de origen: comprueba que el paquete traduce y no devuelve la entrada.
FRASES = {
    "es": "Buenos días, el tren sale a las nueve.",
    "en": "Good morning, the train leaves at nine.",
    "pt": "Bom dia, o comboio parte às nove.",
    "fr": "Bonjour, le train part à neuf heures.",
}
# La misma causa no se repara igual: un hash distinto no mejora reintentando y una red caída sí.
REPARABLES = {"paquete-danado", "activacion"}
NO_REINTENTABLES = {"hash-distinto", "runtime-no-instalado", "espacio"}


class ErrorTraduccion(RuntimeError):
    """Fallo con su código: el CLI nunca responde «error interno» por estas causas."""

    codigo = "traduccion"

    def __init__(self, mensaje: str, **extra):
        super().__init__(mensaje)
        self.extra = extra


def _tipo(nombre: str, codigo: str) -> type:
    return type(nombre, (ErrorTraduccion,), {"codigo": codigo})


PaqueteDanado = _tipo("PaqueteDanado", "paquete-danado")
HashDistinto = _tipo("HashDistinto", "hash-distinto")
DescargaFallida = _tipo("DescargaFallida", "descarga-fallida")
RuntimeNoInstalado = _tipo("RuntimeNoInstalado", "runtime-no-instalado")
FalloRuntime = _tipo("FalloRuntime", "runtime")
FalloActivacion = _tipo("FalloActivacion", "activacion")
SinEspacio = _tipo("SinEspacio", "espacio")
ErrorAlmacenamiento = _tipo("ErrorAlmacenamiento", "almacenamiento")
Ocupado = _tipo("Ocupado", "ocupado")


def _ok(**datos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None, **datos}


def _error(codigo: str, mensaje: str, **extra) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error",
            "error": {"codigo": codigo, "mensaje": mensaje}, **extra}


def _tipado(funcion):
    """Convierte lo tipado en su respuesta y cualquier `OSError` en `almacenamiento`: nunca «error interno»."""

    @functools.wraps(funcion)
    def interior(*args, **kwargs):
        try:
            return funcion(*args, **kwargs)
        except ErrorTraduccion as e:
            return _error(e.codigo, str(e), reparar=e.codigo in REPARABLES,
                          reintentar=e.codigo not in NO_REINTENTABLES, **e.extra)
        except OSError as e:
            return _error("almacenamiento", f"error de almacenamiento: {e}", reparar=False, reintentar=True)

    return interior


def _leer(ruta: str, falta_ok: bool = False):
    """JSON de `ruta`. Un fallo de lectura es `OSError`; un JSON roto, `almacenamiento`."""
    try:
        with open(ruta, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        if falta_ok:
            return {}
        raise
    except ValueError as e:
        raise ErrorAlmacenamiento(f"{os.path.basename(ruta)} no es un JSON válido: {e}") from e


def _catalogo(catalogo: dict | None = None, ruta: str | None = None) -> dict:
    datos = catalogo if isinstance(catalogo, dict) else _leer(ruta or CATALOGO)
    return datos if isinstance(datos, dict) else {}


def _filas(catalogo: dict) -> list[dict]:
    return catalogo["paquetes"] if isinstance(catalogo.get("paquetes"), list) else []


def _id_seguro(ident) -> bool:
    """Un id del catálogo es un nombre simple: sin `..`, sin separadores ni ruta absoluta."""
    return isinstance(ident, str) and bool(RE_ID.match(ident)) and ".." not in ident


def _buscar(ident, catalogo: dict) -> dict | None:
    return next((p for p in _filas(catalogo) if _id_seguro(ident) and p.get("id") == ident), None)


def _raiz(raiz: str | None) -> str:
    return os.path.abspath(raiz) if raiz else os.path.join(rutas.NVME, "traduccion")


def _t(p: dict, campo: str) -> str:
    valor = p.get(campo)
    return valor.strip() if isinstance(valor, str) else ""


def _bytes_validos(n) -> bool:
    return isinstance(n, int) and not isinstance(n, bool) and n > 0


def _recurso_valido(r) -> bool:
    return (isinstance(r, dict) and bool(RE_RUTA.match(str(r.get("ruta")))) and _t(r, "url").startswith("https://")
            and _bytes_validos(r.get("bytes")) and bool(RE_SHA256.match(str(r.get("sha256")))))


def _defectos(p: dict, catalogo: dict | None = None) -> list[str]:
    """Defectos del expediente; vacía si el paquete se puede instalar.

    Con `catalogo` también valida la cadena del pivote: primer segmento del origen
    declarado, último al destino declarado y cada uno encadenado con el siguiente.
    """
    fallos = [f"falta {c}" for c in CAMPOS_OBLIGATORIOS if not _t(p, c)]
    tipo, licencia, url, recursos = p.get("tipo"), _t(p, "licencia_paquete"), _t(p, "licencia_url"), p.get("recursos")
    vacia, propio = licencia.lower() in LICENCIAS_VACIAS, tipo != "pivote"  # el pivote no tiene archivo propio que bajar
    reglas = (  # las comunes se evalúan SIEMPRE, también en el pivote: ninguna rama sale antes de comprobarlas
        (tipo not in ("directo", "pivote"), "tipo debe ser directo o pivote"),
        (vacia, "licencia del paquete ausente o sin verificar"),
        (not vacia and not RE_LICENCIA.match(licencia), "la licencia del paquete debe ser una etiqueta SPDX, no una frase"),
        (url != LICENCIAS_URL.get(licencia, url), f"la URL de la licencia no es la canónica de {licencia}"),
        (not url.startswith("https://"), "falta la URL de la fuente de la licencia"),
        (_t(p, "revision").lower() in MUTABLES | {""}, "revisión ausente o mutable"),
        (not _t(p, "licencia_fuente"), "falta la fuente de la licencia del paquete"),
        (not _t(p, "atribucion"), "falta la atribución del paquete"),
        (p.get("estado") != "disponible", str(p.get("causa") or "paquete no disponible")),
        (propio and not _bytes_validos(p.get("bytes")), "bytes esperados ausentes"),
        (propio and not RE_SHA256.match(str(p.get("sha256"))), "SHA-256 esperado ausente"),
        (propio and not _t(p, "url").startswith("https://"), "URL https ausente"),
        (propio and (not isinstance(recursos, list) or not recursos or not all(map(_recurso_valido, recursos))),
         "faltan los recursos de segmentación de Stanza (ruta, URL https, bytes y SHA-256)"),
    )
    pivote = _defectos_pivote(p, catalogo) if not propio and catalogo is not None else []
    return fallos + [mensaje for falla, mensaje in reglas if falla] + pivote


def _defectos_pivote(p: dict, catalogo: dict) -> list[str]:
    segmentos = p.get("segmentos")
    if not isinstance(segmentos, list) or len(segmentos) < 2 or not all(isinstance(s, str) and s for s in segmentos):
        return ["un pivote debe declarar al menos dos segmentos"]
    fallos, esperado = [], p.get("origen")
    for ident in segmentos:
        seg = _buscar(ident, catalogo)
        if seg is None:
            return [f"segmento inexistente: {ident}"]
        if seg.get("tipo") != "directo":
            fallos.append(f"el segmento {ident} no es directo")
        if seg.get("origen") != esperado:
            fallos.append(f"el segmento {ident} no continúa desde «{esperado}»")
        if otros := _defectos(seg):
            return [*fallos, f"segmento no disponible: {ident} ({'; '.join(otros)})"]
        esperado = seg.get("destino")
    if esperado != p.get("destino"):
        fallos.append(f"la cadena termina en «{esperado}» y no en «{p.get('destino')}»")
    return fallos


@_tipado
def listar(catalogo: dict | None = None, ruta: str | None = None) -> dict:
    """Catálogo visible; no instala, no descarga y no exige volumen."""
    datos = _catalogo(catalogo, ruta)
    paquetes = []
    for p in _filas(datos):
        fallos = _defectos(p, datos)
        paquetes.append({**p, "disponible": not fallos, "defectos": fallos or None,
                         "causa": p.get("causa") or ("; ".join(fallos) or None),
                         "requiere_aceptacion": p.get("tipo") == "pivote"})
    return _ok(catalogo=datos.get("version_catalogo"), indice_commit=datos.get("indice_commit"),
               verificado=datos.get("verificado"), runtime=datos.get("runtime"), stanza=datos.get("stanza"),
               paquetes=paquetes)


@_tipado
def preparar(ident: str, *, catalogo=None, ruta=None, raiz=None, libre: int | None = None) -> dict:
    """Plan de instalación sin descargar ni crear tareas: el paquete y todos sus recursos. No escribe nada."""
    datos = _catalogo(catalogo, ruta)
    p = _buscar(ident, datos)
    if p is None:
        return _error("no-existe", f"no hay paquete de traducción «{ident}» en el catálogo")
    if fallos := _defectos(p, datos):
        return _error("no-disponible", f"«{ident}» no está disponible: {'; '.join(fallos)}",
                      causa=p.get("causa"), paquete=ident)
    if p.get("tipo") == "pivote":
        return _error("pivote", "un pivote se instala por sus segmentos, no como paquete único",
                      segmentos=p.get("segmentos") or [])
    if raiz is None:
        try:
            rutas.exigir_nvme()
        except rutas.SinNvme as e:
            return _error("volumen-no-montado", str(e), paquete=ident)
    base = _raiz(raiz)
    total = p["bytes"] + sum(r["bytes"] for r in p["recursos"])
    try:
        cupo = espacio.comprobar(base, total, libre=libre)
    except (OSError, RuntimeError, ValueError) as e:
        return _error("espacio", str(e), paquete=ident)
    return {"version_contrato": VERSION_CONTRATO, "estado": "consentimiento-requerido", "error": None,
            "requiere_consentimiento": True, "paquete": ident, **{k: p.get(k) for k in CAMPOS_PLAN},
            "bytes_total": total, "destino_final": os.path.join(base, "paquetes", ident),
            "staging": os.path.join(base, ".staging", ident), "espacio": cupo}


def _descargar(url: str, destino: str, bytes_esperados: int, sha256: str) -> None:
    """Descarga https con la primitiva de motores, que verifica el SHA-256 y el tope de tamaño.

    El SHA-256 del manifiesto es la garantía real de contenido: ni un esquema débil ni una
    redirección pueden colar otro archivo.
    """
    if not url.startswith("https://"):
        raise DescargaFallida("la descarga debe ser https")
    try:
        motores._descargar(url, destino, sha256, bytes_esperados)
    except motores.SinMotor as e:
        raise HashDistinto(str(e)) from e
    except OSError as e:
        raise DescargaFallida(f"la descarga no se completó: {e}") from e


def _traer(fila: dict, destino: str, descargar) -> None:
    """Descarga un archivo del manifiesto (paquete o recurso) y exige sus bytes y su SHA-256 exactos."""
    os.makedirs(os.path.dirname(destino), exist_ok=True)
    descargar(fila["url"], destino, fila["bytes"], fila["sha256"])
    if os.path.getsize(destino) != fila["bytes"] or hf.sha256_archivo(destino) != fila["sha256"]:
        raise HashDistinto("el tamaño o la huella no coinciden tras la descarga")


def _runtime_argos():
    """Adaptador real: Argos se ejecuta en un subproceso con sus datos dentro de Brida."""
    from . import traduccion_argos

    return traduccion_argos.Adaptador()


def _limpiar(ruta: str) -> None:
    shutil.rmtree(ruta, ignore_errors=True)


@contextlib.contextmanager
def _bloqueo(base: str, ident: str):
    """Un solo trabajo por paquete: instalar, reparar y cancelar se excluyen sin esperas entre procesos."""
    os.makedirs(os.path.join(base, ".bloqueos"), exist_ok=True)
    with util.cerrojo(os.path.join(base, ".bloqueos", ident + ".lock"), no_bloqueante=True,
                      plazo_s=0.05) as cerrojo:
        if not cerrojo.adquirido:
            raise Ocupado(f"«{ident}» ya tiene otra orden en curso; espera a que termine", paquete=ident)
        yield


def _extraer(archivo: str, destino: str, p: dict) -> None:
    """Extrae el `.argosmodel`, lo aplana si trae carpeta y comprueba que el par declarado es el suyo.

    `paquete-danado` es solo para el ZIP o sus metadatos; un fallo de disco conserva su causa.
    """
    os.makedirs(destino, exist_ok=True)
    try:
        motores._extraer_zip(archivo, destino)
        raiz = next((d for d in (destino, *(os.path.join(destino, n) for n in os.listdir(destino)))
                     if os.path.isfile(os.path.join(d, "metadata.json"))), None)
        if raiz is None:
            raise PaqueteDanado("el paquete no trae un metadata.json en su raíz")
        if raiz != destino:
            for nombre in os.listdir(raiz):
                shutil.move(os.path.join(raiz, nombre), os.path.join(destino, nombre))
            os.rmdir(raiz)
        with open(os.path.join(destino, "metadata.json"), encoding="utf-8") as f:
            meta = json.load(f)
        par = (meta["from_code"], meta["to_code"])
    except ErrorTraduccion:
        raise
    except OSError as e:
        causa = SinEspacio if e.errno in (errno.ENOSPC, errno.EDQUOT) else FalloActivacion
        raise causa(f"no se pudo escribir el paquete en disco: {e}") from e
    except (zipfile.BadZipFile, zlib.error, EOFError, NotImplementedError, RuntimeError, ValueError, KeyError,
            TypeError) as e:
        raise PaqueteDanado(f"el paquete no se pudo extraer o su metadata.json no es válido: {e!r}") from e
    if par != (p["origen"], p["destino"]):
        raise PaqueteDanado("el par del paquete no coincide con la fila del catálogo: "
                            f"{par[0]}→{par[1]} frente a {p['origen']}→{p['destino']}")


def _humo(p: dict, carpeta: str, staging: str, runtime) -> None:
    """Traduce una frase con el paquete recién extraído: SOLO ese paquete está visible."""
    humo = os.path.join(staging, "humo")
    paquetes = os.path.join(humo, "packages")
    os.makedirs(paquetes)
    os.symlink(carpeta, os.path.join(paquetes, p["id"]))
    frase = FRASES.get(p["origen"]) or FRASES["es"]
    try:
        salida = runtime.traducir(frase, p["origen"], p["destino"], paquetes)
    except ErrorTraduccion:
        raise
    except Exception as e:  # noqa: BLE001 - el runtime puede fallar de muchas formas
        raise FalloRuntime(f"el humo de traducción no se pudo ejecutar: {e}") from e
    finally:
        _limpiar(humo)
    if not isinstance(salida, str) or not salida.strip() or salida.strip().lower() == frase.strip().lower():
        raise PaqueteDanado("el humo no tradujo la frase (texto vacío o la propia entrada); el paquete no sirve")


def _enlazar(enlace: str, destino: str) -> None:
    """Deja `enlace` apuntando a `destino` con UN único rename atómico."""
    tmp = enlace + ".nuevo"
    if os.path.lexists(tmp):
        os.unlink(tmp)
    os.symlink(destino, tmp)
    try:
        os.replace(tmp, enlace)
    except OSError:
        os.unlink(tmp)
        raise


def _activar(p: dict, base: str, estado_path: str, version: str) -> dict:
    """Conmuta el activo y guarda el estado; si algo falla, deja el anterior y retira la versión nueva."""
    enlace = os.path.join(base, "paquetes", p["id"])
    anterior = os.readlink(enlace) if os.path.islink(enlace) else None
    try:
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        _enlazar(enlace, os.path.join("..", ".versiones", version))
    except OSError as e:
        raise FalloActivacion(f"no se pudo conmutar el paquete; sigue activo el anterior: {e}") from e
    try:
        estado = _leer(estado_path, falta_ok=True)
        estado = estado if isinstance(estado, dict) else {}
        estado.setdefault("activos", {})[f"{p['origen']}->{p['destino']}"] = p["id"]
        estado.setdefault("versiones", {})[p["id"]] = version
        estado["actualizado"] = time.strftime("%Y-%m-%dT%H:%M:%S%z")
        util.guardar_json(estado_path, estado, modo=0o600)
    except (OSError, ErrorTraduccion) as e:
        if anterior:
            _enlazar(enlace, anterior)
        else:
            os.unlink(enlace)
        _limpiar(os.path.join(base, ".versiones", version))
        raise ErrorAlmacenamiento(f"no se pudo guardar el estado; se restauró el paquete anterior: {e}") from e
    versiones = os.path.join(base, ".versiones")  # sin residuos de 285 MB: solo queda la versión activa de este id
    for nombre in os.listdir(versiones):
        if nombre != version and re.fullmatch(re.escape(p["id"]) + r"-\d+", nombre):
            _limpiar(os.path.join(versiones, nombre))
    return {"destino": enlace, "anterior": anterior}


@_tipado
def instalar(ident: str, datos: dict | None = None, *, catalogo=None, ruta=None, raiz=None, estado_path=None,
             descargar=None, runtime=None, libre=None) -> dict:
    """Instala solo con `consentimiento: true`; sin él devuelve el plan, no descarga."""
    datos = datos if isinstance(datos, dict) else {}
    cat = _catalogo(catalogo, ruta)
    plan = preparar(ident, catalogo=cat, raiz=raiz, libre=libre)
    if plan.get("estado") == "error" or datos.get("consentimiento") is not True:
        return plan
    p, base = _buscar(ident, cat), _raiz(raiz)
    estado = os.path.abspath(estado_path) if estado_path else rutas.estado("traduccion.json")
    staging, version = plan["staging"], f"{ident}-{int(time.time() * 1000)}"
    carpeta = os.path.join(base, ".versiones", version)
    with _bloqueo(base, ident):
        try:
            _limpiar(staging)
            os.makedirs(staging)
            archivo = os.path.join(staging, ident + ".argosmodel")
            _traer(p, archivo, descargar or _descargar)
            _extraer(archivo, carpeta, p)
            for recurso in p["recursos"]:
                _traer(recurso, os.path.join(carpeta, "stanza", recurso["ruta"]), descargar or _descargar)
            _humo(p, carpeta, staging, runtime or _runtime_argos())
            activado = _activar(p, base, estado, version)
        except Exception as e:  # noqa: BLE001 - lo no clasificado (red, runtime) es una descarga fallida
            _limpiar(staging)
            _limpiar(carpeta)
            if isinstance(e, ErrorTraduccion):
                e.extra.setdefault("paquete", ident)
            if isinstance(e, (ErrorTraduccion, OSError)):
                raise
            raise DescargaFallida(f"«{ident}» no se instaló: {e}", paquete=ident) from e
        _limpiar(staging)
    return _ok(paquete=ident, bytes_total=plan["bytes_total"], activo=activado["destino"], anterior=activado["anterior"],
               version=version, **{c: p.get(c) for c in RESPUESTA_INSTALAR})


reparar = instalar  # reintenta la misma revisión y conserva la activa hasta que el humo pase


@_tipado
def cancelar(ident: str, *, catalogo=None, ruta=None, raiz: str | None = None) -> dict:
    """Limpia solo el staging de `ident`; nunca toca el paquete activo ni la fuente."""
    cat = _catalogo(catalogo, ruta)
    if _buscar(ident, cat) is None:
        return _error("no-existe", f"no hay paquete de traducción «{ident}» en el catálogo")
    base = os.path.realpath(_raiz(raiz))
    carpeta = os.path.join(base, ".staging")
    staging = os.path.realpath(os.path.join(carpeta, ident))
    if not staging.startswith(carpeta + os.sep):
        return _error("entrada", f"«{ident}» no se confina al staging de traducción")
    with _bloqueo(base, ident):
        existia = os.path.isdir(staging)
        _limpiar(staging)
    return _ok(paquete=ident, staging_limpiado=existia, activo=False)


def _ruta_activa(ident: str, base: str) -> str | None:
    """El activo es su enlace en `paquetes/` y tiene que ser un paquete extraído completo."""
    ruta = os.path.join(base, "paquetes", ident)
    return ruta if os.path.isfile(os.path.join(ruta, "metadata.json")) else None


def _fila_del_par(filas: list[dict], origen, destino, tipo: str) -> dict | None:
    return next((p for p in filas if (p.get("origen"), p.get("destino"), p.get("tipo")) == (origen, destino, tipo)), None)


@_tipado
def traducir(texto: str, origen: str, destino: str, *, acepto_pivote: bool = False, catalogo=None, ruta=None,
             raiz=None, runtime=None) -> dict:
    """Traduce con el paquete activo; si solo hay pivote, lo declara y exige aceptación."""
    if not isinstance(texto, str) or not texto.strip() or len(texto) > MAX_TEXTO:
        return _error("entrada", f"el texto debe tener entre 1 y {MAX_TEXTO} caracteres")
    datos = _catalogo(catalogo, ruta)
    base, filas = _raiz(raiz), _filas(datos)
    directo = _fila_del_par(filas, origen, destino, "directo")
    fila = directo or _fila_del_par(filas, origen, destino, "pivote")
    if fila is None:
        return _error("par-no-disponible", f"no hay ruta de traducción {origen}→{destino}")
    ids = [fila["id"]] if directo else fila.get("segmentos") or []
    if fallos := _defectos(fila, datos):
        codigo = "no-disponible" if directo else "pivote-no-disponible"
        return _error(codigo, f"{origen}→{destino} no está disponible", causa="; ".join(fallos), segmentos=ids)
    if not directo and not acepto_pivote:
        return _error("pivote-requiere-aceptacion", "la traducción usa pivote por inglés; confirma dos segmentos",
                      pivote=True, segmentos=ids, paquete=fila["id"])
    for ident in ids:
        if _ruta_activa(ident, base) is None:
            return _error("paquete-no-instalado", f"instala primero {ident}")
    motor, actual = runtime or _runtime_argos(), texto
    try:
        for ident in ids:
            p = _buscar(ident, datos)
            actual = motor.traducir(actual, p["origen"], p["destino"], os.path.join(base, "paquetes"))
    except (ErrorTraduccion, OSError):
        raise
    except Exception as e:  # noqa: BLE001 - el runtime puede fallar de cualquier forma
        return _error("runtime", f"el runtime no pudo traducir: {e}")
    return _ok(texto=actual, origen=origen, destino=destino, paquete=fila["id"], pivote=not directo,
               **({} if directo else {"segmentos": ids}))
