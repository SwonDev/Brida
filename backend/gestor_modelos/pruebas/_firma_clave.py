"""Clave P-256 de prueba y confirmaciones firmadas: el patrón Clave/firma de `test_firmas.py`, compartido.

No es un archivo de pruebas (no empieza por `test_`): la suite no lo ejecuta; lo importan las pruebas que
ejecutan caminos de producto con confirmación firmada. Cada clave vive en el sandbox de la prueba (nunca en el HOME
real ni en el llavero): lo que en Brida es el Secure Enclave, aquí es una clave OpenSSL de LibreSSL.
"""
from __future__ import annotations

import base64
import os
import secrets
import stat
import subprocess
from unittest import mock

OPENSSL = "/usr/bin/openssl"


class Clave:
    """Una clave P-256 de prueba (lo que en Brida vive en el Secure Enclave)."""

    def __init__(self, carpeta: str, *, ruta_privada: str | None = None):
        self.carpeta = carpeta
        # Se captura el subprocess.Popen real al crear la clave: algunas pruebas parchean subprocess.run/Popen
        # para cortar la red, y firmar con openssl (un proceso local) no debe caer en ese corte.
        self._popen = subprocess.Popen
        if ruta_privada is None:
            self.priv = os.path.join(carpeta, f"clave-{secrets.token_hex(4)}.pem")
            self._ejecutar([OPENSSL, "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", self.priv])
        else:
            self.priv = os.path.abspath(ruta_privada)
            if not os.path.isfile(self.priv):
                raise AssertionError("la clave privada compartida no existe en el sandbox")
        der = self._ejecutar([OPENSSL, "ec", "-in", self.priv, "-pubout", "-outform", "DER"])
        self.publica = base64.b64encode(der).decode()

    def _ejecutar(self, argv: list) -> bytes:
        proc = self._popen(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        salida, _ = proc.communicate()
        if proc.returncode != 0:
            raise AssertionError(f"openssl falló ({proc.returncode}) en {' '.join(argv[1:])}")
        return salida

    def firmar(self, mensaje: bytes) -> str:
        m = os.path.join(self.carpeta, "m")
        with open(m, "wb") as archivo:
            archivo.write(mensaje)
        sig = self._ejecutar([OPENSSL, "dgst", "-sha256", "-sign", self.priv, m])
        return base64.b64encode(sig).decode()


def sin_firma(prueba) -> None:
    """Para las pruebas que no tratan de la firma: hasta que acaben, `firmas.verificar` acepta cualquier confirmación."""
    parche = mock.patch("gestor_modelos.firmas_verificacion._verificar_sin_ranura", lambda *_a, **_k: None)
    parche.start()
    prueba.addCleanup(parche.stop)
    prueba.exigir_firma = parche.stop   # para la prueba de la misma clase que sí trata de ella


def limpiar_estado(firmas, rutas) -> None:
    """Borra el estado de firmas del sandbox para que la prueba parta sin clave ni nonces previos."""
    for nombre in (firmas.ESTADO, firmas.NONCES, firmas.ESTADO_OPERADOR, firmas.SELLO):
        try:
            os.unlink(rutas.estado(nombre))
        except (FileNotFoundError, NotADirectoryError):
            pass


def registrar(firmas, clave) -> None:
    """Registra la clave de prueba como activa; lanza si el registro falla."""
    error = firmas.registrar({"version_contrato": 1, "clave_publica": clave.publica})["error"]
    if error:
        raise AssertionError(f"no se pudo registrar la clave de prueba: {error}")


def confirmacion(firmas, clave, accion: str, huella: str, *, prefijo: str | None = None,
                 partes=None) -> dict:
    """Confirmación firmada y fresca (dominio real, v1) para `accion` y `huella`.

    La fecha sale de `firmas_nucleo._ahora()`, así vale tanto con el reloj real como con el simulado: la firma
    siempre está dentro del desfase máximo.
    """
    from gestor_modelos import firmas_nucleo
    fecha = firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
    nonce = secrets.token_urlsafe(18)
    valor = clave.firmar(firmas.mensaje(partes or (accion, huella), fecha, nonce,
                                        prefijo or firmas.PREFIJO_CONFIRMACION))
    return {"confirmado": True, "huella": huella,
            "firma": {"algoritmo": firmas.ALGORITMO, "fecha": fecha, "nonce": nonce, "valor": valor}}


def registrar_operador(firmas, clave) -> None:
    """Registra `clave` como clave de OPERADOR activa (la que firman los caminos automáticos).

    Es el PRIMER registro de la historia: no pide firma (como el primero de Brida). La clave debe ser
    distinta de la de Brida; `firmas.verificar` la exige registrada para aceptar una firma de operador.
    """
    error = firmas.registrar_operador({"version_contrato": 1, "clave_publica": clave.publica})["error"]
    if error:
        raise AssertionError(f"no se pudo registrar la clave de operador: {error}")


FIRMADOR_OPERADOR_PY = r'''#!/usr/bin/env python3
"""Firmador falso de operador con el formato REAL de `gestor-operador`.

Lee `{"accion", "huella"}` de stdin (el contrato de `gestor-operador firmar`) y emite por stdout la firma
JSON de operador: `gestor-operador:v1\n<accion>\n<huella>\n<fecha>\n<nonce>` firmada con la clave privada
de operador. La fecha y la clave llegan por entorno (el subprocess hereda `os.environ`): `FIRMA_AUTO_FECHA`
debe coincidir con el `firmas_nucleo._ahora()` parcheado de la prueba para caer dentro del desfase máximo.
"""
import base64
import json
import os
import secrets
import subprocess
import sys
import tempfile

datos = json.loads(sys.stdin.read() or "{}")
accion = str(datos.get("accion") or "")
huella = str(datos.get("huella") or "")
fecha = os.environ["FIRMA_AUTO_FECHA"]
priv = os.environ["FIRMA_AUTO_PRIV"]
prefijo = os.environ.get("FIRMA_AUTO_PREFIJO", "gestor-operador:v1")
nonce = secrets.token_urlsafe(18)
mensaje = "\n".join((prefijo, accion, huella, fecha, nonce)).encode("utf-8")
tmp = tempfile.NamedTemporaryFile(delete=False, dir=os.path.dirname(priv))
try:
    tmp.write(mensaje)
    tmp.close()
    sig = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", priv, tmp.name],
                         capture_output=True, check=True).stdout
finally:
    os.unlink(tmp.name)
print(json.dumps({"algoritmo": "ecdsa-p256-sha256", "fecha": fecha, "nonce": nonce,
                  "valor": base64.b64encode(sig).decode(), "firmante": "operador"}))
'''


def firmador_operador(carpeta: str, clave) -> str:
    """Escribe el firmador falso de operador (formato real) en `carpeta` y devuelve su ruta.

    Úsalo parcheando `gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR` a esta ruta y fijando
    `FIRMA_AUTO_FECHA`/`FIRMA_AUTO_PRIV`/`FIRMA_AUTO_PREFIJO` en el entorno antes de `firmas_auto.firmar`
    (el subprocess del firmador hereda el entorno). La firma producida la acepta `firmas.verificar` real.
    """
    ruta = os.path.join(carpeta, "gestor-operador")
    with open(ruta, "w", encoding="utf-8") as fh:
        fh.write(FIRMADOR_OPERADOR_PY)
    os.chmod(ruta, os.stat(ruta).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return ruta


def preparar_operador(firmas, rutas, carpeta: str):
    """Casa de firmas de operador para una prueba: limpia el estado, registra la clave principal de
    Brida (ledger de nonces y sello) y una clave de OPERADOR distinta, y escribe el firmador falso.

    Devuelve `(clave_operador, ruta_firmador)`. La prueba parchea `gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR`
    a `ruta_firmador`, fija el `firmas_nucleo._ahora()` simulado y el entorno de `entorno_firmador`, y registra la
    limpieza de estado (`limpiar_estado`) como cleanup. Nunca toca el HOME real ni el llavero."""
    limpiar_estado(firmas, rutas)
    registrar(firmas, Clave(carpeta))
    carpeta_op = os.path.join(carpeta, "operador")
    os.makedirs(carpeta_op, exist_ok=True)
    clave_op = Clave(carpeta_op)
    registrar_operador(firmas, clave_op)
    return clave_op, firmador_operador(carpeta, clave_op)


def entorno_firmador(clave_op, prefijo: str, dia: int) -> dict:
    """El entorno del firmador falso para el día simulado `dia` de 2026-12: `FIRMA_AUTO_FECHA` debe coincidir
    con el `firmas_nucleo._ahora()` parcheado de la prueba (mismo datetime) para caer dentro del desfase máximo."""
    import datetime
    ahora = datetime.datetime(2026, 12, dia, tzinfo=datetime.timezone.utc)
    return {"FIRMA_AUTO_FECHA": ahora.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "FIRMA_AUTO_PRIV": clave_op.priv,
            "FIRMA_AUTO_PREFIJO": prefijo}
