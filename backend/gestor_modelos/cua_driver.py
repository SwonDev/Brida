"""Cua Driver como componente gestionado por Brida: detectar, instalar, verificar, actualizar, reparar y retirar, con
estado honrado. La sesión que lo usa y su manifiesto están en `cua_cliente`."""
from __future__ import annotations

import base64
import contextlib
import ctypes
import fcntl
import json
import os
import re
import shutil
import subprocess
import tarfile
import time
import urllib.request

from . import motores, motores_entorno, rutas, util

VERSION_CONTRATO = 1
REPO = "trycua/cua"
VERSION_FIJADA = "0.76.2"   # última versión del canal oficial estable comprobada
SHA256_FIJADA = "0537e6ab6e97fff056eb1ce02d93af4e5d4161102805db606e93e9f22b7500c0"
MIN_COMPATIBLE = "0.28.0"   # el perfil stdio MCP llegó en 0.28.0 (docs de Cua)
ASSET = "cua-driver-rs-{v}-darwin-arm64.tar.gz"
CANAL_ESTABLE = "https://registry.npmjs.org/@trycua/cua-driver/latest"
UA = "descarga-local/1.0"   # genérico: nunca el nombre del proyecto ni datos del usuario
# Telemetría: el driver la trae activada; DO_NOT_TRACK manda sobre todo y CUA_TELEMETRY=0 la apaga.
TELEMETRIA_SIN = {"DO_NOT_TRACK": "1", "CUA_TELEMETRY": "0"}
_CLAVES_ENTORNO = ("PATH", "HOME", "USER", "LOGNAME", "SHELL", "LANG", "TMPDIR",
                   "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "CUA_HOME")
_RUTA_COMPONENTE = "cua-driver-componente.json"
_RUTA_SESION = "cua-driver-sesion.json"   # la escribe `cua_cliente` y la lee estado()
_APP_USUARIO_DEFAULT = ("/Applications/CuaDriver.app/Contents/MacOS/cua-driver",)  # las pruebas la parchean a
_VERSION = re.compile(r"\d+\.\d+\.\d+\Z")

class ErrorCua(RuntimeError):
    def __init__(self, codigo: str, detalle: str):
        super().__init__(f"{codigo}: {detalle}")
        self.codigo, self.detalle = codigo, detalle

def _ok(estado: str, **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": estado, "error": None, **campos}

def _raiz() -> str:
    return os.path.join(rutas.RUNTIMES_DEDICADOS, "cua-driver")

def _menor(a: str, b: str) -> bool:
    def trio(v):
        try:
            return tuple(int(p) for p in v.split(".")[:3])
        except ValueError:
            return (0,)
    return trio(a) < trio(b)

def _pid_sesion(pid, driver) -> bool:
    """¿La sesión registrada sigue viva? PID vivo y su command contiene el driver; lo reutiliza el cliente."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except OSError:
        return False
    if not driver:
        return True
    try:
        cmd = subprocess.run(["ps", "-p", str(pid), "-o", "args="], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return False
    return driver in cmd

def entorno_driver(extra: dict | None = None) -> dict:
    """Entorno del hijo driver: mínimo, sin secretos heredados, y telemetría apagada."""
    env = {k: os.environ[k] for k in _CLAVES_ENTORNO if k in os.environ}
    env.update(TELEMETRIA_SIN)
    env.update(extra or {})
    return env

def probar_version(ruta: str, plazo: float = 10.0) -> str | None:
    """Versión que reporta el binario (`--version` es finito y de solo lectura); None si no responde."""
    try:
        r = subprocess.run([ruta, "--version"], capture_output=True, text=True,
                           timeout=plazo, env=entorno_driver())
    except (OSError, subprocess.SubprocessError):
        return None
    m = re.search(r"(\d+\.\d+\.\d+)", r.stdout or "") if r.returncode == 0 else None
    return m.group(1) if m else None

def firma_valida(ruta: str) -> bool:
    """¿La firma de código verifica estricta? codesign del sistema; la suma fijada atasca el origen."""
    try:
        return subprocess.run(["codesign", "--verify", "--strict", ruta],
                              capture_output=True, timeout=30).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False

def permisos_concedidos() -> bool:
    """Accesibilidad y Grabación de pantalla sin diálogo: APIs de solo lectura de ServicioPermisosBrida."""
    def _leer(ruta: str, nombre: str) -> bool:
        try:
            return bool(getattr(ctypes.CDLL(ruta), nombre)())
        except OSError:
            return False
    return _leer("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
                 "AXIsProcessTrusted") and _leer(
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
        "CGPreflightScreenCaptureAccess")

def argv_sesion(ruta: str, anfitrion: str | None = None) -> list[str]:
    """Arranque elegido: `mcp --direct` atribuye TCC al anfitrión que invoca (Brida), no al daemon."""
    return [ruta, "mcp", "--direct"] + (["--host-bundle-id", anfitrion] if anfitrion else [])

def detectar(*, raiz: str | None = None, aplicaciones: list[str] | None = None) -> dict:
    """Detección por capacidad y versión : gana la copia sana y compatible; la del usuario antes que la
    propia (si el Mac ya tiene uno válido, se usa ese). Si ninguna sirve, `instalar: True`."""
    candidatas: list[dict] = []
    vistos: set[str] = set()

    def anadir(origen: str, ruta: str | None) -> None:
        if not ruta or not os.path.isfile(ruta) or rutas.permiso_ruta(ruta, os.X_OK, archivo=True) != rutas.SI:
            return
        real = os.path.realpath(ruta)
        if real in vistos:
            return
        vistos.add(real)
        version = probar_version(ruta)
        candidatas.append({"origen": origen, "ruta": ruta, "version": version, "sano": version is not None,
                           "compatible": version is not None and not _menor(version, MIN_COMPATIBLE)})

    raiz = raiz or _raiz()
    est = util.leer_json(rutas.estado(_RUTA_COMPONENTE), None)
    if isinstance(est, dict):
        anadir("brida", est.get("ruta"))
    try:
        versiones = [v for v in os.listdir(raiz) if _VERSION.fullmatch(v)]
        for v in sorted(versiones, key=lambda s: tuple(int(p) for p in s.split(".")), reverse=True):
            anadir("brida", os.path.join(raiz, v, "cua-driver"))
    except OSError:
        pass   # la raíz aún no existe: no hay copia propia; no es un error
    anadir("usuario", shutil.which("cua-driver"))
    for p in aplicaciones if aplicaciones is not None else _APP_USUARIO_DEFAULT:
        anadir("usuario", p)
    sanas = [c for c in candidatas if c["sano"] and c["compatible"]]
    copia = next((c for c in sanas if c["origen"] == "usuario"), None) or next((c for c in sanas), None)
    return {"copia": copia, "instalar": copia is None,
            "motivo": None if copia else "no hay un Cua Driver compatible y sano en el Mac"}

def _descargar_compartido(url: str, destino: str) -> str:
    """Descarga por el descargador compartido de motores: calcula la suma sin comparar; la suma fijada del pin
    la compara `instalar` (código «suma») y el bundle sigstore verifica las demás versiones."""
    return motores._descargar(url, destino, None, 0)

def _extraer_binario(tar: str, carpeta: str) -> str:
    """Extrae SOLO `cua-driver` con seguridad (sin rutas absolutas, `..` ni enlaces; extractfile nunca
    extract). La CuaDriver.app del tarball se ignora: no se copia a /Applications (copia del usuario)."""
    ruta = os.path.join(carpeta, "cua-driver")
    with tarfile.open(tar) as t:
        candidatos = [m for m in t.getmembers() if m.isfile() and os.path.basename(m.name) == "cua-driver"
                      and not m.name.startswith("/") and ".." not in m.name.split("/")
                      and not any(p.endswith(".app") for p in m.name.split("/"))]
        if not candidatos:
            raise ErrorCua("artefacto", "el tarball de la release no trae un binario `cua-driver` seguro")
        m = min(candidatos, key=lambda cand: len(cand.name.split("/")))
        os.makedirs(carpeta, exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(t.extractfile(m).read())
        os.chmod(ruta, 0o755)
        return ruta

@contextlib.contextmanager
def _cerrojo():
    ruta = rutas.estado("cua-driver.lock")
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    fd = os.open(ruta, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)

# Origen verificado con sigstore. La release publica `*.sigstore.json` (cosign) por artefacto y
# `SHA256SUMS.sigstore.json`; el bundle se reconstruye en v0.1 (hoja en x509CertificateChain) y se verifica
# contra la identidad del workflow que firmó. Falla cerrado: sin verificación no se instala.
WORKFLOW = "https://github.com/trycua/cua/.github/workflows/cd-rust-cua-driver.yml"
ISSUER_OIDC = "https://token.actions.githubusercontent.com"
SIGSTORE_V = "sigstore==4.6.0"


def _identidad_workflow(version: str) -> str:
    """La identidad OIDC que firmó la release: el workflow de CD de cua-driver-rs en su etiqueta."""
    return f"{WORKFLOW}@refs/tags/cua-driver-rs-v{version}"


def _h2b(hexa: str) -> str:
    """Hex → base64, como esperan los campos ProtoBytes del bundle."""
    return base64.b64encode(bytes.fromhex(hexa)).decode()


def _bundle_sigstore(cosign: dict, rekor: dict, digest_hex: str) -> dict:
    """Reconstruye el bundle sigstore v0.1 verificador desde el cosign de la release y la entrada de Rekor.
    La hoja va en `x509CertificateChain.certificates[0]` (v0.1); la suma es la del artefacto verificado."""
    pem = cosign["cert"]                      # PEM de la hoja Fulcio, ya empaquetado por cosign
    der = subprocess.run(["openssl", "x509", "-inform", "PEM", "-outform", "DER"],
                         input=pem.encode(), capture_output=True, timeout=30).stdout
    cert_b64 = base64.b64encode(der).decode()
    uuid, entrada = next(iter(rekor.items()))
    ver = entrada["verification"]
    ip = ver["inclusionProof"]
    return {
        "mediaType": "application/vnd.dev.sigstore.bundle+json;version=0.1",
        "verificationMaterial": {
            "x509CertificateChain": {"certificates": [{"rawBytes": cert_b64}]},
            "tlogEntries": [{
                "logIndex": str(entrada["logIndex"]),
                "logId": {"keyId": _h2b(entrada["logID"])},
                "kindVersion": {"kind": "hashedrekord", "version": "0.0.1"},
                "integratedTime": str(entrada["integratedTime"]),
                "inclusionPromise": {"signedEntryTimestamp": ver["signedEntryTimestamp"]},
                "inclusionProof": {
                    "logIndex": str(ip["logIndex"]),
                    "rootHash": _h2b(ip["rootHash"]),
                    "treeSize": str(ip["treeSize"]),
                    "hashes": [_h2b(h) for h in ip["hashes"]],
                    "checkpoint": {"envelope": ip["checkpoint"]},
                },
                "canonicalizedBody": entrada["body"],
            }],
        },
        "messageSignature": {
            "messageDigest": {"algorithm": "SHA2_256", "digest": _h2b(digest_hex)},
            "signature": cosign["base64Signature"],
        },
    }


def _verificar_sigstore(bundle: dict, version: str, digest_hex: str, bundle_ruta: str,
                        trust_config: str | None = None, offline: bool = False) -> None:
    """Verifica el bundle con el CLI sigstore y lo deja escrito en `bundle_ruta` (junto al binario). Falla
    cerrado con código propio si no verifica: un bundle falso, una identidad ajena o una suma distinta hacen
    fallar la instalación. La producción verifica en línea (raíz al día por TUF); `offline` — solo las pruebas —
    verifica sin red con la raíz que empaqueta sigstore; ninguna ruta de producción pasa `offline`."""
    with open(bundle_ruta, "w", encoding="utf-8") as fh:
        json.dump(bundle, fh)
    raiz = motores_entorno._RAIZ_CACHE or rutas.estado("cua-driver")
    entorno = {**motores.entorno_instalacion(raiz), "UV_CACHE_DIR": os.path.join(raiz, "uv")}
    try:
        orden = [motores._uvx(), "--from", SIGSTORE_V, "sigstore"]
        if trust_config:
            orden += ["--trust-config", trust_config]
        orden += ["verify", "identity"]
        if offline:
            orden.append("--offline")
        orden += ["--bundle", bundle_ruta,
                  "--cert-identity", _identidad_workflow(version),
                  "--cert-oidc-issuer", ISSUER_OIDC, f"sha256:{digest_hex}"]
        r = subprocess.run(orden, capture_output=True, text=True, timeout=600, env=entorno)
    except motores.SinMotor as e:
        raise ErrorCua("origen", "no se pudo contactar con Rekor/uvx; reintenta más tarde") from e
    except (OSError, subprocess.SubprocessError) as e:
        raise ErrorCua("origen", f"no se pudo verificar la firma ({type(e).__name__}); se reintentará") from e
    if r.returncode != 0:
        detalle = (r.stderr or r.stdout).strip()[-300:]
        raise ErrorCua("origen", f"no se pudo verificar la firma ({detalle}); se reintentará")

def _origen_verificado(version: str, tag: str, asset: str, suma: str, incoming: str,
                       descargar, trust_config: str | None = None) -> str:
    """Verifica el origen de la release no fijada con su bundle sigstore. Descarga el cosign que la propia
    release publica, trae la entrada de Rekor que lo anotó, reconstruye el bundle v0.1 y lo verifica contra
    la identidad del workflow. Devuelve la ruta del bundle (queda junto al binario). Falla cerrado."""
    cosign_ruta = os.path.join(incoming, "asset.sigstore.json")
    try:
        descargar(f"https://github.com/{REPO}/releases/download/{tag}/{asset}.sigstore.json", cosign_ruta)
    except (OSError, motores.SinMotor) as e:
        raise ErrorCua("origen", "no se pudo descargar el bundle de firma de la release; reintenta más tarde") from e
    with open(cosign_ruta, encoding="utf-8") as fh:
        cosign = json.load(fh)
    log_index = str(cosign["rekorBundle"]["Payload"]["logIndex"])
    rekor_ruta = os.path.join(incoming, "rekor.json")
    try:
        descargar(f"https://rekor.sigstore.dev/api/v1/log/entries?logIndex={log_index}", rekor_ruta)
    except (OSError, motores.SinMotor) as e:
        raise ErrorCua("origen", "no se pudo contactar con Rekor; reintenta más tarde") from e
    with open(rekor_ruta, encoding="utf-8") as fh:
        rekor = json.load(fh)
    bundle = _bundle_sigstore(cosign, rekor, suma)
    os.unlink(cosign_ruta)   # el cosign y la entrada de Rekor ya están dentro del bundle
    os.unlink(rekor_ruta)
    bundle_ruta = os.path.join(incoming, "bundle.sigstore.json")
    _verificar_sigstore(bundle, version, suma, bundle_ruta, trust_config)
    return bundle_ruta

def instalar(version: str | None = None, *, descargar=None) -> dict:
    """Instala la copia propia de Brida bajo runtimes dedicados; falla cerrado y solo borra su staging.
    No toca la copia del usuario ni /Applications."""
    version = version or VERSION_FIJADA
    if not _VERSION.fullmatch(version):
        raise ErrorCua("version", f"versión no válida: {version}")
    raiz = _raiz()
    with _cerrojo():
        if not motores.destino_instalable(raiz):
            raise ErrorCua("destino", "el destino de runtimes no admite instalaciones en esta Mac")
        tag = f"cua-driver-rs-v{version}"
        asset = ASSET.format(v=version)
        descargar = descargar or _descargar_compartido
        incoming = os.path.join(raiz, f"{version}.incoming")
        shutil.rmtree(incoming, ignore_errors=True)
        os.makedirs(incoming, exist_ok=True)
        try:
            tar = os.path.join(incoming, "asset.tar.gz")
            try:
                suma = descargar(f"https://github.com/{REPO}/releases/download/{tag}/{asset}", tar)
            except (OSError, motores.SinMotor) as e:
                raise ErrorCua("artefacto",
                               f"no se pudo descargar el artefacto de la release ({type(e).__name__}); reintenta más tarde") from e
            esperada = SHA256_FIJADA if version == VERSION_FIJADA else None
            if esperada is not None and suma != esperada:
                raise ErrorCua("suma", f"la suma del artefacto {version} no coincide con la oficial")
            bundle = None
            if version != VERSION_FIJADA:
                bundle = _origen_verificado(version, tag, asset, suma, incoming, descargar)
            binario = _extraer_binario(tar, incoming)
            os.unlink(tar)   # el tarball ya se extrajo: la copia promovida queda solo con el binario
            if not firma_valida(binario):
                raise ErrorCua("firma", "la firma de código del binario no verifica")
            reportada = probar_version(binario)
            if reportada != version:
                raise ErrorCua("humo", f"el binario reporta {reportada or 'nada'}; se esperaba {version}")
            destino = os.path.join(raiz, version)
            if os.path.isdir(destino):
                shutil.rmtree(destino)   # solo lo que instaló Brida
            os.rename(incoming, destino)
            util.guardar_json(rutas.estado(_RUTA_COMPONENTE), {"version_contrato": VERSION_CONTRATO,
                "version": version, "ruta": os.path.join(destino, "cua-driver"), "sha256": suma,
                "bundle": os.path.join(destino, "bundle.sigstore.json") if bundle else None,
                "instalado": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())})
            return _ok("instalado", version=version, ruta=destino, sha256=suma)
        except BaseException:
            shutil.rmtree(incoming, ignore_errors=True)   # solo su staging
            raise

def verificar() -> dict:
    """La copia propia sigue sana: existe, firma verifica y la versión reportada es la fijada."""
    est = util.leer_json(rutas.estado(_RUTA_COMPONENTE), None)
    if not isinstance(est, dict) or not est.get("ruta"):
        return {"sano": False, "motivo": "no hay componente instalado por Brida"}
    ruta = est["ruta"]
    if not os.path.isfile(ruta) or rutas.permiso_ruta(ruta, os.X_OK, archivo=True) != rutas.SI:
        return {"sano": False, "motivo": f"el binario {ruta} no existe o no es ejecutable"}
    if not firma_valida(ruta):
        return {"sano": False, "motivo": "la firma de código del binario no verifica"}
    version = probar_version(ruta)
    if version != est.get("version"):
        return {"sano": False, "motivo": f"el binario reporta {version or 'nada'}; se esperaba {est.get('version')}"}
    return {"sano": True, "motivo": "componente sano", "version": version}

def _instalar_con_respaldo(objetivo: str) -> dict:
    """Instala `objetivo`; si su artefacto ya no trae suma/artefacto, cae al pin de respaldo."""
    try:
        return instalar(objetivo)
    except ErrorCua as e:
        if e.codigo in ("artefacto", "suma") and objetivo != VERSION_FIJADA:
            return instalar(VERSION_FIJADA)
        raise

def _ultima_estable() -> str | None:
    """Última estable oficial del canal (npm dist-tag latest); None si no se puede consultar."""
    req = urllib.request.Request(CANAL_ESTABLE, headers={"User-Agent": UA})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            datos = json.load(r)
    except (OSError, ValueError):
        return None
    v = datos.get("version") if isinstance(datos, dict) else None
    return v if isinstance(v, str) and _VERSION.fullmatch(v) else None

def actualizar(*, resolver=None) -> dict:
    """Renueva el pin con la última estable oficial del canal. La copia del usuario nunca se actualiza
    (C1); si la suya sigue sana y compatible, se reutiliza tal cual."""
    ultima = (resolver or _ultima_estable)()
    est = util.leer_json(rutas.estado(_RUTA_COMPONENTE), None)
    instalada = est.get("version") if isinstance(est, dict) else None
    d = detectar()
    if d["copia"] and d["copia"]["origen"] == "usuario":
        return _ok("al-dia", version=d["copia"]["version"],
                   motivo="se reutiliza la copia del usuario sana; Brida no la actualiza ni la cambia")
    if instalada and (ultima is None or not _menor(instalada, ultima)) and verificar()["sano"]:
        return _ok("al-dia", version=instalada, motivo="la copia propia ya es la última estable sana")
    objetivo = ultima if ultima and not _menor(ultima, MIN_COMPATIBLE) else (instalada or VERSION_FIJADA)
    return _instalar_con_respaldo(objetivo)

def reparar() -> dict:
    """Repara la copia propia: si está sana no hace nada; si falta o falla, reinstala (pin de respaldo)."""
    est = util.leer_json(rutas.estado(_RUTA_COMPONENTE), None)
    instalada = est.get("version") if isinstance(est, dict) else None
    if verificar()["sano"]:
        return _ok("al-dia", version=instalada, motivo="la copia propia ya estaba sana")
    return _instalar_con_respaldo(instalada or VERSION_FIJADA)

def retirar() -> dict:
    """Retira SOLO lo que instaló Brida: su raíz de runtimes, su estado y su sesión. Los vecinos sobreviven."""
    from . import cua_cliente
    cua_cliente.cerrar()   # nadie se queda manejando una app con un driver retirado
    raiz = _raiz()
    quitados = []
    with _cerrojo():
        if os.path.isdir(raiz):
            for v in sorted(os.listdir(raiz)):
                carpeta = os.path.join(raiz, v)
                if os.path.isdir(carpeta):
                    shutil.rmtree(carpeta)
                    quitados.append(v)
        if os.path.exists(rutas.estado(_RUTA_COMPONENTE)):
            os.unlink(rutas.estado(_RUTA_COMPONENTE))   # solo el estado de este componente
            quitados.append(_RUTA_COMPONENTE)
    # Tras soltar el cerrojo, retira el cerrojo y la caché uv de la verificación (sin residuos)
    cerrojo = rutas.estado("cua-driver.lock")
    if os.path.exists(cerrojo):
        os.unlink(cerrojo)
    cache_uv = rutas.estado("cua-driver")
    if os.path.isdir(cache_uv):
        shutil.rmtree(cache_uv)
    return _ok("retirado", quitados=quitados)

def estado(*, permisos=None) -> dict:
    """Estado honrado y accionable: sin instalar, sin permisos, listo, trabajando o roto."""
    est = util.leer_json(rutas.estado(_RUTA_SESION), None)
    pid = est.get("pid") if isinstance(est, dict) else None
    if isinstance(pid, int) and _pid_sesion(pid, est.get("driver")):
        return _ok("trabajando", sesion={"pid": pid, "driver": est.get("driver")}, acciones=["cancelar"])
    copia = detectar()["copia"]
    propia = util.leer_json(rutas.estado(_RUTA_COMPONENTE), None)
    if isinstance(propia, dict) and propia.get("ruta") and not verificar()["sano"]:
        return _ok("rota", copia=copia, acciones=["reparar"],
                   motivo="la copia propia de Brida no responde o falla la verificación")
    if copia is None:
        return _ok("sin_instalar", copia=None, acciones=["instalar"],
                   motivo="no hay un Cua Driver compatible y sano en el Mac")
    if copia["origen"] == "brida" and not verificar()["sano"]:
        return _ok("rota", copia=copia, acciones=["reparar"], motivo="la copia propia falla la verificación")
    if not (permisos if permisos is not None else permisos_concedidos)():
        return _ok("sin_permisos", copia=copia, acciones=["pedir-permisos"],
                   motivo="Accesibilidad y/o Grabación de pantalla sin conceder a Brida")
    return _ok("lista", copia=copia, acciones=[])
