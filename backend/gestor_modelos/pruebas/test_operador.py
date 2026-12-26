"""Clave de operador: lista cerrada de acciones, firmas que no se cruzan con las de Brida, un solo primer registro
sin firma, revocación, «de pruebas» en `generar`, fuera del alcance del Asistente y en el historial. Claves P-256
de prueba con LibreSSL; estado aislado (GESTOR_PRUEBA)."""
from __future__ import annotations

import base64
import datetime
import io
import json
import os
import secrets
import shutil
import subprocess
import sys
import tempfile
import unittest

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import rutas  # noqa: E402
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        sandbox = tempfile.mkdtemp(prefix="gestor-operador-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, sandbox, True)
        volumen = os.path.join(sandbox, "volumen")
        os.makedirs(volumen, exist_ok=True)
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_operador", "-v"], cwd=LIB,
                           capture_output=True, text=True,
                           env={**os.environ, "GESTOR_PRUEBA": sandbox, "GESTOR_PRUEBA_RAIZ": volumen,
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
    def __init__(self, carpeta: str):
        self.carpeta = carpeta
        self.priv = os.path.join(carpeta, f"clave-{secrets.token_hex(4)}.pem")
        subprocess.run(["/usr/bin/openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", self.priv],
                       check=True, capture_output=True)
        der = subprocess.run(["/usr/bin/openssl", "ec", "-in", self.priv, "-pubout", "-outform", "DER"],
                             check=True, capture_output=True).stdout
        self.publica = base64.b64encode(der).decode()

    def firma(self, partes: tuple, prefijo: str, firmante: str | None = None) -> dict:
        fecha = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        m = os.path.join(self.carpeta, "m")
        with open(m, "wb") as f:
            f.write("\n".join((prefijo, *partes, fecha, nonce)).encode())
        sig = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", self.priv, m], check=True,
                             capture_output=True).stdout
        d = {"algoritmo": "ecdsa-p256-sha256", "fecha": fecha, "nonce": nonce, "valor": base64.b64encode(sig).decode()}
        return {**d, "firmante": firmante} if firmante else d


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestOperador(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import firmas, firmas_ranuras, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.f, self.rutas = firmas, rutas
        # estas pruebas ejecutan firmas con PRUEBA y sin ranura (config real), y su envoltorio fija
        # `GESTOR_PRUEBA_RAIZ`. La raíz de ranuras se resuelve al usarla y fallaría cerrado sin volumen real; se conserva
        # el uso sustituyendo `RAIZ_RANURAS` por una raíz bajo el sandbox que no cuelga de ningún dato (nada en /Volumes).
        anterior = firmas_ranuras.RAIZ_RANURAS
        firmas_ranuras.RAIZ_RANURAS = os.path.join(os.environ["GESTOR_PRUEBA"], "ranuras-sin-datos",
                                                   "DATOS_ANTIGUOS", "Brida", "builds", "ranuras")
        self.addCleanup(setattr, firmas_ranuras, "RAIZ_RANURAS", anterior)
        for n in (firmas.ESTADO, firmas.NONCES, firmas.ESTADO_OPERADOR, "operaciones.jsonl"):
            if os.path.exists(rutas.estado(n)):
                os.unlink(rutas.estado(n))
        self.dir = tempfile.mkdtemp(dir=os.environ["GESTOR_PRUEBA"])
        self.brida, self.op = Clave(self.dir), Clave(self.dir)
        self.assertIsNone(firmas.registrar({"version_contrato": 1, "clave_publica": self.brida.publica})["error"])
        self.assertIsNone(firmas.registrar_operador({"version_contrato": 1, "clave_publica": self.op.publica})["error"])

    def conf(self, accion, huella="sha256:" + "a" * 64, clave=None, prefijo="gestor-operador:v1", firmante="operador"):
        return {"confirmado": True, "huella": huella,
                "firma": (clave or self.op).firma((accion, huella), prefijo, firmante)}

    def test_lista_cerrada(self):
        for accion in self.f.ACCIONES_OPERADOR:
            self.assertIsNone(self.f.verificar(self.conf(accion), accion=accion, huella="sha256:" + "a" * 64), accion)
        for accion in ("limpieza.ejecutar", "limpieza.restaurar", "generaciones.borrar", "generaciones.restaurar",
                       "identificar.importar.mover", "identificar.importar.copiar", "identificar.importar.enlazar",
                       "autopiloto.ejecutar", "autopiloto.revertir", "autopiloto.ensayar", "motor.revertir",
                       "actualizar_modelo.revertir", "actualizar_modelo.borrar_anterior", "operador.registrar",
                       "operador.revocar", "pendientes.probar", "ajuste.motor"):
            e = self.f.verificar(self.conf(accion), accion=accion, huella="sha256:" + "a" * 64)
            self.assertIn("solo Brida", (e or {}).get("mensaje", ""), accion)

    def test_firmas_que_no_se_cruzan_y_nonce_de_un_uso(self):
        h = "sha256:" + "b" * 64
        # Brida no puede hacerse pasar por operador, ni el operador por Brida (ni con el prefijo de Brida).
        self.assertIsNotNone(self.f.verificar(self.conf("plan.ejecutar", h, clave=self.brida), accion="plan.ejecutar", huella=h))
        self.assertIsNotNone(self.f.verificar(self.conf("plan.ejecutar", h, firmante=None), accion="plan.ejecutar", huella=h))
        self.assertIsNotNone(self.f.verificar(self.conf("plan.ejecutar", h, prefijo="brida-confirmacion:v1"),
                                              accion="plan.ejecutar", huella=h))
        # La firma del operador vale solo para su acción y su huella, y una sola vez.
        c = self.conf("plan.ejecutar", h)
        self.assertIsNotNone(self.f.verificar(c, accion="generar.componentes", huella=h))
        c = self.conf("plan.ejecutar", h)
        self.assertIsNone(self.f.verificar(c, accion="plan.ejecutar", huella=h))
        self.assertIn("ya se usó", self.f.verificar(c, accion="plan.ejecutar", huella=h)["mensaje"])
        self.assertEqual(self.f.firmante(c), "operador")
        self.assertEqual(self.f.firmante(self.conf("x", h, clave=self.brida, prefijo="brida-confirmacion:v1",
                                                   firmante=None)), "brida")

    def test_guardar_y_descartar_solo_de_pruebas(self):
        from gestor_modelos import generar
        t = {"meta": {"receta": {"origen": None}, "carpeta": "/x"}}
        huella = generar._huella_efimera(t)
        c = self.conf("generar.descartar", huella)
        e = generar._confirmar_efimera({"confirmacion": c}, t, "generar.descartar")
        self.assertIn("generaciones de prueba", (e or {}).get("mensaje", ""))
        t["meta"]["receta"]["origen"] = "operador"
        self.assertIsNone(generar._confirmar_efimera({"confirmacion": self.conf("generar.descartar", huella)}, t,
                                                     "generar.descartar"))
        # Brida sí guarda o descarta cualquiera.
        t["meta"]["receta"]["origen"] = None
        cb = self.conf("generar.descartar", huella, clave=self.brida, prefijo="brida-confirmacion:v1", firmante=None)
        self.assertIsNone(generar._confirmar_efimera({"confirmacion": cb}, t, "generar.descartar"))
        with self.assertRaises(generar.ErrorEntrada):
            generar.validar({"version_contrato": 1, "tipo": "imagen", "modo": "txt2img", "motor_id": "comfyui",
                             "plantilla": {"id": "sdxl-txt2img", "version": 1}, "prompt": "x", "origen": "brida"})

    def test_registro_unico_y_revocacion(self):
        otra = Clave(self.dir)
        e = self.f.registrar_operador({"version_contrato": 1, "clave_publica": otra.publica})["error"]
        self.assertEqual(e["codigo"], "firma")                                   # sustituir exige a Brida
        nueva_huella = self.f._huella_clave(base64.b64decode(otra.publica))
        conf = {"firma": self.brida.firma(("operador.registrar", nueva_huella), "brida-confirmacion:v1")}
        self.assertIsNone(self.f.registrar_operador({"version_contrato": 1, "clave_publica": otra.publica,
                                                     "confirmacion": conf})["error"])
        self.assertEqual(self.f.estado()["operador"]["huella_clave"], nueva_huella)
        self.assertEqual(self.f.registrar_operador({"version_contrato": 1, "clave_publica": self.brida.publica})
                         ["error"]["codigo"], "clave")                         # la de Brida nunca es de operador
        # Revoca la propia clave de operador; volver a registrar exige otra vez a Brida.
        rev = otra.firma((nueva_huella,), "gestor-operador-revocar:v1", "operador")
        self.assertIsNone(self.f.revocar_operador({"version_contrato": 1, "confirmacion": {"firma": rev}})["error"])
        st = self.f.estado()["operador"]
        self.assertEqual((st["registrada"], st["registrada_alguna_vez"]), (False, True))
        self.assertIn("operador registrada", self.f.verificar(self.conf("plan.ejecutar"), accion="plan.ejecutar",
                                                              huella="sha256:" + "a" * 64)["mensaje"])
        self.assertEqual(self.f.registrar_operador({"version_contrato": 1, "clave_publica": self.op.publica})
                         ["error"]["codigo"], "firma")
        self.assertEqual(self.f.revocar_operador({"version_contrato": 1, "confirmacion": {"firma": rev}})
                         ["error"]["codigo"], "estado")

    def test_lo_anotado_va_en_utc_con_su_zona(self):
        import time
        with open(self.rutas.estado("operaciones.jsonl"), encoding="utf-8") as f:
            entradas = [json.loads(linea) for linea in f if linea.strip()]
        fechas = [e["fecha"] for e in entradas if e.get("fuente") == "firma_operador"]
        self.assertTrue(fechas)
        self.assertTrue(all(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", fecha) for fecha in fechas), fechas)
        instante = datetime.datetime.strptime(fechas[-1], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)
        self.assertAlmostEqual(instante.timestamp(), time.time(), delta=60)

    def test_fuera_del_alcance_del_asistente_y_en_el_historial(self):
        from gestor_modelos import app_api, operaciones
        for argv in (["operador", "firmar"], ["firma", "operador", "firmar", "--json-stdin"],
                     ["firma", "firmar", "--json-stdin"]):
            r = app_api.despachar(argv, io.StringIO("{}"))
            self.assertTrue(r is None or r.get("estado") == "error" or r.get("error"), argv)
        modulo = Path(LIB) / "gestor_modelos"
        for ruta in (modulo / "agente.py", *sorted(modulo.glob("app_api*.py"))):
            with open(ruta, encoding="utf-8") as f:
                self.assertNotIn("gestor-operador", f.read().replace("~/.local/libexec/gestor-modelos/operador", ""))
        h = "sha256:" + "c" * 64
        self.assertIsNone(self.f.verificar(self.conf("memoria.calibrar", h), accion="memoria.calibrar", huella=h))
        entradas = [e for e in operaciones.historial()["entradas"] if e["fuente"] == "operador"]
        self.assertEqual({e["titulo"] for e in entradas}, {"Clave de operador registrada", "Firma de operador"})
        self.assertTrue(all(e["firmante"] == "operador" for e in entradas))
        self.assertTrue(any(e["objeto"] == "memoria.calibrar" for e in entradas))


if __name__ == "__main__":
    unittest.main()
