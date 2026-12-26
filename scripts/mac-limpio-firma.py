"""Alta de la clave local y confirmaciones firmadas de una Brida sin certificado, como las hace su interfaz.

Lo ejecuta `mac-limpio.sh` con el Python de la app: `mac-limpio-firma.py <backend>`. Toda confirmación
exige firma, así que solo vale lo que verifica el auxiliar de la propia app.
"""
import base64
import datetime
import os
import secrets
import subprocess
import sys

sys.path.insert(0, sys.argv[1])
from gestor_modelos import firmas, rutas  # noqa: E402

OPENSSL = firmas.OPENSSL
CLAVES = os.path.join(rutas.H, "Library", "Application Support", "Brida", "seguridad", "claves-locales")
PEM = os.path.join(rutas.H, "clave.pem")


def openssl(*orden: str, entrada: bytes = b"") -> bytes:
    return subprocess.run([OPENSSL, *orden], input=entrada, capture_output=True, check=True).stdout


def crear_clave() -> bytes:
    """Guarda una clave P-256 donde la guarda la app y devuelve su parte pública (SPKI DER)."""
    pem = openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout")
    with open(PEM, "wb") as archivo:
        archivo.write(pem)
    privada = openssl("ec", "-in", PEM, "-outform", "DER")
    os.makedirs(CLAVES, mode=0o700)
    destino = os.path.join(CLAVES, "activa.p256")
    with open(os.open(destino, os.O_WRONLY | os.O_CREAT, 0o600), "wb") as archivo:
        archivo.write(privada[7:39])   # ECPrivateKey: SEQUENCE, versión y los 32 bytes del escalar
    return openssl("ec", "-in", PEM, "-pubout", "-outform", "DER")


def firma(accion: str, huella: str) -> dict:
    fecha = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    nonce = secrets.token_hex(16)
    valor = openssl("dgst", "-sha256", "-sign", PEM, entrada=firmas.mensaje_dominio("real", accion, huella, fecha, nonce))
    return {"algoritmo": firmas.ALGORITMO, "fecha": fecha, "nonce": nonce, "dominio": "real",
            "valor": base64.b64encode(valor).decode("ascii")}


def main() -> None:
    publica = crear_clave()
    alta = firmas.registrar({"version_contrato": 1, "clave_publica": base64.b64encode(publica).decode("ascii"),
                             "alta": firma(firmas.ACCION_ALTA, firmas._huella_clave(publica))})
    assert not alta["error"] and alta["registrada"], alta
    for accion in ("motor.instalar", "plan.ejecutar"):
        huella = "sha256:" + secrets.token_hex(16)
        confirmacion = {"confirmado": True, "huella": huella, "firma": firma(accion, huella)}
        error = firmas.verificar(confirmacion, accion=accion, huella=huella)
        assert error is None, (accion, error)
        assert firmas.verificar(confirmacion, accion=accion, huella=huella), f"{accion}: una firma repetida no vale"
        assert firmas.verificar({"confirmado": True, "huella": huella}, accion=accion, huella=huella), \
            f"{accion}: sin firma no vale"
    print("confirmaciones aceptadas")


main()
