"""Confirmación firmada: claves P-256 reales de LibreSSL en el estado aislado. Compatibilidad sin clave, firma
obligatoria con clave, una firma por acción y huella, de un solo uso y con hora; rotación con la clave anterior."""
from __future__ import annotations

import base64
import datetime
import os
import secrets
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import firmas_nucleo, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_firmas", "-v"], cwd=LIB,
                           capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-firmas-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class Clave:
    """Una clave P-256 de prueba (lo que en Brida vive en el Secure Enclave)."""

    def __init__(self, carpeta: str):
        self.carpeta = carpeta
        self.priv = os.path.join(carpeta, f"clave-{secrets.token_hex(4)}.pem")
        subprocess.run(["/usr/bin/openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", self.priv],
                       check=True, capture_output=True)
        der = subprocess.run(["/usr/bin/openssl", "ec", "-in", self.priv, "-pubout", "-outform", "DER"],
                             check=True, capture_output=True).stdout
        self.publica = base64.b64encode(der).decode()

    def firmar(self, mensaje: bytes) -> str:
        m = os.path.join(self.carpeta, "m")
        with open(m, "wb") as archivo:
            archivo.write(mensaje)
        sig = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", self.priv, m], check=True,
                             capture_output=True).stdout
        return base64.b64encode(sig).decode()


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestFirmas(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import firmas, firmas_ranuras, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.f = firmas
        # estas pruebas ejecutan firmas con PRUEBA y sin ranura (config real). La raíz de ranuras
        # se resuelve al usarla y fallaría cerrado con `GESTOR_PRUEBA_RAIZ` activo; se conserva el uso sustituyendo
        # `RAIZ_RANURAS` por una raíz bajo el sandbox que no cuelga de ningún dato (nada en /Volumes).
        anterior = firmas_ranuras.RAIZ_RANURAS
        firmas_ranuras.RAIZ_RANURAS = os.path.join(os.environ["GESTOR_PRUEBA"], "ranuras-sin-datos",
                                                   "DATOS_ANTIGUOS", "Brida", "builds", "ranuras")
        self.addCleanup(setattr, firmas_ranuras, "RAIZ_RANURAS", anterior)
        for n in (firmas.ESTADO, firmas.NONCES):
            if os.path.exists(rutas.estado(n)):
                os.unlink(rutas.estado(n))
        self.tmp = tempfile.mkdtemp(prefix="claves-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.clave = Clave(self.tmp)

    def firma(self, clave, accion, huella, *, fecha=None, nonce=None, prefijo="brida-confirmacion:v1", partes=None):
        fecha = fecha or firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = nonce or secrets.token_urlsafe(18)
        valor = clave.firmar(self.f.mensaje(partes or (accion, huella), fecha, nonce, prefijo))
        return {"algoritmo": "ecdsa-p256-sha256", "fecha": fecha, "nonce": nonce, "valor": valor}

    def test_sin_firma_no_vale_haya_o_no_clave_registrada(self):
        conf = {"confirmado": True, "huella": "sha256:h"}
        self.assertEqual((self.f.estado()["modo"], self.f.estado()["registrada"]), ("obligatoria", False))
        self.assertEqual(self.f.verificar(conf, accion="plan.ejecutar", huella="sha256:h")["codigo"], "firma")
        self.assertIsNone(self.f.registrar({"version_contrato": 1, "clave_publica": self.clave.publica})["error"])
        e = self.f.estado()
        self.assertEqual((e["modo"], e["registrada"]), ("obligatoria", True))
        self.assertTrue(e["huella_clave"].startswith("sha256:"))
        self.assertEqual(self.f.verificar(conf, accion="plan.ejecutar", huella="sha256:h")["codigo"], "firma")

    def test_firma_por_accion_huella_hora_y_un_solo_uso(self):
        self.f.registrar({"version_contrato": 1, "clave_publica": self.clave.publica})
        buena = self.firma(self.clave, "autopiloto.ejecutar", "sha256:h")
        self.assertIsNone(self.f.verificar({"confirmado": True, "firma": buena}, accion="autopiloto.ejecutar", huella="sha256:h"))
        self.assertIn("ya se usó", self.f.verificar({"firma": buena}, accion="autopiloto.ejecutar", huella="sha256:h")["mensaje"])
        otra = self.firma(self.clave, "autopiloto.ejecutar", "sha256:h")
        for accion, huella in (("autopiloto.revertir", "sha256:h"), ("autopiloto.ejecutar", "sha256:otra")):
            self.assertIsNotNone(self.f.verificar({"firma": otra}, accion=accion, huella=huella), (accion, huella))
        vieja = self.firma(self.clave, "plan.ejecutar", "sha256:h", fecha="2026-01-01T00:00:00Z")
        self.assertIn("fecha", self.f.verificar({"firma": vieja}, accion="plan.ejecutar", huella="sha256:h")["mensaje"])
        ajena = self.firma(Clave(self.tmp), "plan.ejecutar", "sha256:h")          # otra clave: no es la de Brida
        self.assertIsNotNone(self.f.verificar({"firma": ajena}, accion="plan.ejecutar", huella="sha256:h"))
        for mala in ({**otra, "algoritmo": "hmac-sha256"}, {**otra, "nonce": "corto"}, {**otra, "extra": 1}, "texto"):
            self.assertIsNotNone(self.f.verificar({"firma": mala}, accion="plan.ejecutar", huella="sha256:h"), mala)
        self.assertIsNotNone(self.f.verificar({"firma": otra}, accion="accion.inventada", huella="sha256:h"))

    def test_registro_y_rotacion(self):
        for mala in ("no-es-base64!", base64.b64encode(b"x" * 91).decode(), ""):
            self.assertEqual(self.f.registrar({"version_contrato": 1, "clave_publica": mala})["error"]["codigo"], "clave")
        self.f.registrar({"version_contrato": 1, "clave_publica": self.clave.publica})
        nueva = Clave(self.tmp)
        self.assertEqual(self.f.registrar({"version_contrato": 1, "clave_publica": nueva.publica})["error"]["codigo"], "firma")
        mal = self.firma(nueva, None, None, prefijo="brida-rotacion:v1", partes=(nueva.publica,))      # firmada por la nueva
        self.assertEqual(self.f.registrar({"version_contrato": 1, "clave_publica": nueva.publica, "rotacion": mal}
                                          )["error"]["codigo"], "firma")
        bien = self.firma(self.clave, None, None, prefijo="brida-rotacion:v1", partes=(nueva.publica,))
        antes = self.f.estado()["huella_clave"]
        self.assertIsNone(self.f.registrar({"version_contrato": 1, "clave_publica": nueva.publica, "rotacion": bien})["error"])
        self.assertNotEqual(self.f.estado()["huella_clave"], antes)

    def test_ejecutar_del_autopiloto_exige_la_firma_con_clave(self):
        from gestor_modelos import app_api, autopiloto, motores, rutas
        from gestor_modelos.pruebas import _firma_clave
        self.f.registrar({"version_contrato": 1, "clave_publica": self.clave.publica})
        commit = "51383efd921027683c89e5348211d93ff12ac2a8"

        def propuesta(ident):
            return {"estado": "preparado", "motor": ident, "version": "c-51383ef", "commit_esperado": commit,
                    "sha256_esperado": None, "artefacto": "seed-vc-c-51383ef", "bytes_artefacto": 0,
                    "destino": {"ruta": f"{rutas.NVME_PRUEBAS}/runtimes/{ident}"},
                    "dependencias": {"politica": "uv …", "corte": "2026-11-25T00:00:00Z", "python": "3.12",
                                     "requisitos": ["torch==2.8.0"], "sdist_permitidos": [{"paquete": "argbind"}]},
                    "confirmacion": {"requerida": True, "huella": "h9", "confirmado": False}}

        registro = motores.registro()
        sin_veto = {k: ({**v, "bloqueo": None} if isinstance(v, dict) else v) for k, v in registro.items()}
        momento = firmas_nucleo._ahora()
        lanzados = []
        with parches_motores.parchear(motores, "registro", lambda: sin_veto), \
                parches_motores.parchear(motores, "instalado", lambda i: i in ("comfyui", "mlx-audio")), \
                parches_motores.parchear(motores, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda _: type("U", (), {"free": 900 * 1024 ** 3})()), \
                mock.patch.object(firmas_nucleo, "_ahora", lambda: momento):
            plan = autopiloto.plan({"version_contrato": 1, "objetivo": {"tipo": "runtime_dedicado", "id": "seed-vc"}},
                                   b9=propuesta)
            self.assertEqual(plan["estado"], "listo", plan)
            entrada = {"version_contrato": 1, "plan_id": plan["plan_id"], "huella": plan["huella"]}
            sin_firma = autopiloto.ejecutar({**entrada,
                                             "confirmacion": {"confirmado": True, "huella": plan["huella"]}},
                                            b9=propuesta, lanzar=lanzados.append)
            self.assertEqual(sin_firma["error"]["codigo"], "firma")

            cambiada = lambda ident: {**propuesta(ident), "commit_esperado": "c" * 40}
            firma_obsoleta = _firma_clave.confirmacion(self.f, self.clave, "autopiloto.ejecutar", plan["huella"])
            obsoleto = autopiloto.ejecutar({**entrada, "confirmacion": firma_obsoleta}, b9=cambiada,
                                           lanzar=lanzados.append)
            self.assertEqual(obsoleto["estado"], "obsoleto")
            self.assertEqual(lanzados, [])

            confirmacion = _firma_clave.confirmacion(self.f, self.clave, "autopiloto.ejecutar", plan["huella"])
            sal = autopiloto.ejecutar({**entrada, "confirmacion": confirmacion}, b9=propuesta,
                                      lanzar=lanzados.append)
        self.assertEqual((sal["estado"], sal["tipo"], lanzados),
                         ("aceptado", "autopiloto", [sal["job_id"]]))
        self.assertEqual(app_api.despachar(["firma", "estado", "--json"])["modo"], "obligatoria")


if __name__ == "__main__":
    unittest.main()
