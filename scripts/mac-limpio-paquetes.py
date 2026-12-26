"""Hace los paquetes de la prueba de actualización a partir de una Brida.app cualquiera.

`mac-limpio.sh` lo ejecuta fuera del recinto, porque firmar necesita `codesign` y Swift:
`mac-limpio-paquetes.py <Brida.app> <carpeta> <App del repositorio> <puerto>`. Deja en la carpeta:

- `instalada/Brida.app`, la 0.1.0 de quien ya la tiene;
- `entrega/`, la 0.1.1 tal como se publicaría, hecha y sellada con `entrega.sh`;
- `no-arranca/`, una 0.1.2 que pasa todas las comprobaciones y se cierra al abrirla;
- `rebaja/`, la 0.1.0 publicada como si fuera la 0.1.3;
- `instalada-adhoc/`, `entrega-adhoc/` y `no-arranca-adhoc/`, las mismas tres primeras sin certificado (`FIRMA=adhoc`).

Las demás llevan un certificado creado aquí. Todas van selladas con una clave también creada aquí, buscan sus versiones en este
Mac y llevan un identificador que no es el de la Brida instalada: ninguna puede tomarla por suya.
"""
import base64
import concurrent.futures
import hashlib
import os
import plistlib
import re
import subprocess
import sys

import mac_limpio_copia

ORIGEN, BASE, APP, PUERTO = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
IDENTIFICADOR = "dev.swon.brida.actualizacion"
GUIONES = os.path.join(APP, "scripts")
CLAVE = os.path.join(BASE, "clave")
CERTIFICADO = os.path.join(BASE, "certificado")
# Sin el llavero ni las preferencias de quien prueba.
ENTORNO = {**os.environ, "CFFIXED_USER_HOME": BASE, "BRIDA_ENTREGA_DE_PRUEBA": "1"}


def correr(*orden: str, **opciones) -> str:
    r = subprocess.run(orden, capture_output=True, text=True, env=ENTORNO, check=False, **opciones)
    if r.returncode:
        raise SystemExit(f"{os.path.basename(orden[0])} {' '.join(orden[1:3])}: {(r.stderr or r.stdout)[-900:]}")
    return r.stdout


def firma_publicacion(*orden: str) -> str:
    return correr("/usr/bin/xcrun", "swift", os.path.join(GUIONES, "firma-publicacion.swift"), *orden).strip()


def vestir(carpeta: str, version: str, publica: str, identidad: str | None) -> str:
    """Una copia con esa versión, con las mismas partes y el mismo orden que `empaquetar.sh`. Sin identidad, firma ad hoc."""
    app = os.path.join(BASE, carpeta, "Brida.app")
    os.makedirs(os.path.dirname(app))
    correr("/bin/cp", "-Rc", PLANTILLA, app)
    contenido = os.path.join(app, "Contents")
    partes = {"app": contenido, **{nombre: os.path.join(contenido, ruta, "Contents") for nombre, ruta in (
        ("barra", "Library/LoginItems/BridaBarra.app"), ("widget", "PlugIns/BridaWidget.appex"),
        ("compartir", "PlugIns/BridaCompartir.appex"))}}
    for nombre, parte in partes.items():
        ruta = os.path.join(parte, "Info.plist")
        with open(ruta, "rb") as archivo:
            info = plistlib.load(archivo)
        info["CFBundleShortVersionString"] = version
        if nombre == "app":
            info |= {"CFBundleIdentifier": IDENTIFICADOR, "BridaPublicacionesRepositorio": "prueba/normal",
                     "BridaPublicacionesClavePublica": publica,
                     "BridaIdentidadFirma": {"tipo": "proyecto" if identidad else "adhoc", "valor": (identidad or "").lower()},
                     "BridaPruebaActualizacion": {"servidor": f"http://127.0.0.1:{PUERTO}", "reposo": 2, "estreno": 5}}
        with open(ruta, "wb") as archivo:
            plistlib.dump(info, archivo)
    recursos = os.path.join(contenido, "Resources")
    with open(os.path.join(recursos, "backend/gestor_modelos/RELEASE_VERSION"), "w", encoding="utf-8") as archivo:
        archivo.write(version + "\n")
    for idioma in ("es", "en", "zh-Hans"):
        with open(os.path.join(recursos, "Novedades", idioma + ".md"), "w", encoding="utf-8") as archivo:
            archivo.write(f"# {version}\n\n- {idioma}\n")
    if version == "0.1.2":
        ejecutable = os.path.join(contenido, "MacOS/Brida")
        with open(ejecutable, "w", encoding="utf-8") as archivo:
            archivo.write('#!/bin/sh\n[ "$1" = --autocomprobacion-instalacion ]\n')
    correr(sys.executable, "-I", "-B", os.path.join(GUIONES, "manifiesto_paquete.py"), "generar", app, "--version", version)
    firma = [identidad, "--keychain", os.path.join(CERTIFICADO, "firma.keychain-db")] if identidad else ["-"]
    for parte in (*list(partes.values())[1:], contenido):
        correr("/usr/bin/codesign", "--force", "--sign", *firma, "--timestamp=none",
               "--preserve-metadata=entitlements", os.path.dirname(parte))
    return app


def publicar_suelto(app: str, carpeta: str, version: str) -> None:
    """Un paquete bien firmado que `entrega.sh` no dejaría hacer."""
    zip_ = os.path.join(BASE, carpeta, f"Brida-{version}.zip")
    os.makedirs(os.path.dirname(zip_), exist_ok=True)
    correr("/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, zip_)
    with open(zip_ + ".sig", "w", encoding="utf-8") as archivo:
        archivo.write(firma_publicacion("firmar", CLAVE, zip_))
    with open(zip_, "rb") as archivo:
        suma = hashlib.file_digest(archivo, "sha256").hexdigest()
    with open(os.path.join(BASE, carpeta, "SHA256SUMS"), "w", encoding="utf-8") as archivo:
        archivo.write(f"{suma}  {os.path.basename(zip_)}\n")


def entregar(app: str, anterior: str, carpeta: str) -> None:
    entrega, salida = os.path.join(GUIONES, "entrega.sh"), os.path.join(BASE, carpeta)
    correr("/bin/sh", entrega, "crear", "--app", app, "--salida", salida)
    correr("/bin/sh", entrega, "sellar", "--salida", salida, "--clave-privada", CLAVE, "--anterior", anterior)
    sin_permiso = {**ENTORNO}
    del sin_permiso["BRIDA_ENTREGA_DE_PRUEBA"]
    r = subprocess.run(["/bin/sh", entrega, "comprobar", "--salida", salida], capture_output=True, text=True, env=sin_permiso, check=False)
    if r.returncode == 0 or "servidor de pruebas" not in r.stderr:
        raise SystemExit("entrega.sh dejaría publicar una copia que busca sus versiones en un servidor de pruebas")


PLANTILLA = os.path.join(BASE, "plantilla", "Brida.app")
os.makedirs(os.path.dirname(PLANTILLA))
correr("/bin/cp", "-Rc", ORIGEN, PLANTILLA)
correr("/bin/chmod", "-R", "u+w", PLANTILLA)
# Los modelos que tenga en marcha quien prueba no son de esta persona: se buscan en otros puertos y con otro «ps».
mac_limpio_copia.puertos_propios(os.path.join(PLANTILLA, "Contents/Resources/backend"))
mac_limpio_copia.sin_auxiliar(os.path.join(PLANTILLA, "Contents/Resources/backend"))
huella = re.search(r"SHA-1: ([0-9A-F]{40})", correr("/bin/sh", os.path.join(GUIONES, "certificado-proyecto.sh"), "crear", CERTIFICADO))
publica = firma_publicacion("crear", CLAVE)
with concurrent.futures.ThreadPoolExecutor() as hilos:
    apps = {carpeta + firma: hilos.submit(vestir, carpeta + firma, version, publica, identidad)
            for carpeta, version in (("instalada", "0.1.0"), ("copia-011", "0.1.1"), ("copia-012", "0.1.2"))
            for firma, identidad in (("", huella[1]), ("-adhoc", None))}
    apps = {carpeta: copia.result() for carpeta, copia in apps.items()}
    for hecho in (*(hilos.submit(entregar, apps["copia-011" + firma], apps["instalada" + firma], "entrega" + firma)
                    for firma in ("", "-adhoc")),
                  *(hilos.submit(publicar_suelto, apps["copia-012" + firma], "no-arranca" + firma, "0.1.2")
                    for firma in ("", "-adhoc")),
                  hilos.submit(publicar_suelto, apps["instalada"], "rebaja", "0.1.3")):
        hecho.result()
with open(os.path.join(BASE, "ajena.sig"), "wb") as archivo:
    archivo.write(base64.b64encode(os.urandom(64)))
print("paquetes hechos")
