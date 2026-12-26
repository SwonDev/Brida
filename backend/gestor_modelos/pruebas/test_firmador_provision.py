"""Alta inicial, aval de rotación y aceptación criptográfica del firmador local."""

from __future__ import annotations

import datetime
import os
import secrets
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import firmas_nucleo  # noqa: E402


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso_aislado(self):
        base = os.environ.get("BRIDA_TMP")
        if not base or not os.path.isabs(base):
            self.fail("la prueba necesita BRIDA_TMP absoluto y aislado")
        pruebas = Path(base).resolve() / "pruebas-gestor"
        pruebas.mkdir(parents=True, exist_ok=True)
        sandbox = Path(tempfile.mkdtemp(prefix="firma-operador-", dir=pruebas))
        try:
            hogar = sandbox / "home"
            temporales = sandbox / "tmp"
            aislado = sandbox / "prueba"
            datos = aislado / "datos"
            for carpeta in (hogar, temporales, aislado, datos):
                carpeta.mkdir(parents=True, exist_ok=True)
            claves_excluidas = {
                "GH_TOKEN", "GITHUB_TOKEN", "GITHUB_PERSONAL_ACCESS_TOKEN",
                "BRIDA_FIRMADOR_TEST_PRIV", "BRIDA_FIRMADOR_TEST_HUELLA",
            }
            entorno = {clave: valor for clave, valor in os.environ.items() if clave not in claves_excluidas}
            entorno.update({
                "HOME": str(hogar),
                "TMPDIR": str(temporales),
                "BRIDA_TMP": base,
                "GESTOR_PRUEBA": str(aislado),
                "GESTOR_PRUEBA_RAIZ": str(datos),
                "GESTOR_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            })
            proceso = subprocess.run(
                [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_firmador_provision", "-v"],
                cwd=LIB, capture_output=True, text=True, env=entorno, timeout=90,
            )
            self.assertEqual(proceso.returncode, 0, proceso.stdout[-3000:] + proceso.stderr[-5000:])
            self.assertIn("test_alta_rotacion_y_firmas_reales_en_ambos_dias", proceso.stderr)
            self.assertIn("Ran 3 tests", proceso.stderr)
            self.assertIn("OK (skipped=2)", proceso.stderr)
        finally:
            shutil.rmtree(sandbox, ignore_errors=True)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestProvisionFirmador(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import firmas, firmas_ranuras, rutas
        from gestor_modelos.pruebas import _firma_clave

        if not rutas.aislado():
            self.fail("prueba sin GESTOR_PRUEBA aislado")
        self.firmas = firmas
        self.rutas = rutas
        self.claves = _firma_clave
        self.temporal = tempfile.mkdtemp(prefix="firmas-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.temporal, True)
        self.claves.limpiar_estado(firmas, rutas)
        # Estos datos no son de una ranura: la raíz se fija en una carpeta inexistente que cuelga de `/`, para no
        # depender del volumen real ni abrir carpetas que el sandbox de integración no deja leer.
        anterior = firmas_ranuras.RAIZ_RANURAS
        firmas_ranuras.RAIZ_RANURAS = os.path.join(os.sep, "brida-ranuras-inexistentes")
        self.addCleanup(setattr, firmas_ranuras, "RAIZ_RANURAS", anterior)

    def huella(self, clave):
        return self.firmas._huella_clave(self.firmas._der_clave(clave.publica))

    def firma_operador(self, clave, accion, huella):
        fecha = firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        mensaje = self.firmas.mensaje((accion, huella), fecha, nonce, self.firmas.PREFIJO_OPERADOR)
        return {"confirmado": True, "huella": huella, "firma": {
            "firmante": "operador", "algoritmo": self.firmas.ALGORITMO,
            "fecha": fecha, "nonce": nonce, "valor": clave.firmar(mensaje),
        }}

    def firma_brida_registro(self, clave, huella):
        fecha = firmas_nucleo._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        partes = ("real", "operador.registrar", huella)
        mensaje = self.firmas.mensaje(partes, fecha, nonce, self.firmas.PREFIJO_CONFIRMACION_DOMINIO)
        return {"confirmado": True, "huella": huella, "firma": {
            "firmante": "brida", "algoritmo": self.firmas.ALGORITMO,
            "fecha": fecha, "nonce": nonce, "valor": clave.firmar(mensaje), "dominio": "real",
        }}

    def aceptar_con_guarda(self, clave, huella, fecha):
        f = self.firmas
        momento = datetime.datetime.strptime(fecha, "%Y-%m-%dT%H:%M:%SZ").replace(
            tzinfo=datetime.timezone.utc
        )
        with mock.patch.object(firmas_nucleo, "_ahora", lambda: momento):
            buena = self.firma_operador(clave, "plan.ejecutar", huella)
            por_accion = self.firma_operador(clave, "plan.ejecutar", huella)
            self.assertIsNotNone(f.verificar(por_accion, accion="autopiloto.ejecutar", huella=huella))
            por_huella = self.firma_operador(clave, "plan.ejecutar", huella)
            self.assertIsNotNone(f.verificar(por_huella, accion="plan.ejecutar", huella="sha256:" + "f" * 32))
            self.assertIsNone(f.verificar(buena, accion="plan.ejecutar", huella=huella))

    def test_alta_rotacion_y_firmas_reales_en_ambos_dias(self):
        f = self.firmas
        brida = self.claves.Clave(self.temporal)
        operador_inicial = self.claves.Clave(self.temporal)
        operador_nuevo = self.claves.Clave(self.temporal)

        alta_brida = f.registrar({"version_contrato": 1, "clave_publica": brida.publica})
        self.assertIsNone(alta_brida["error"], alta_brida)
        alta_operador = f.registrar_operador({"version_contrato": 1, "clave_publica": operador_inicial.publica})
        self.assertIsNone(alta_operador["error"], alta_operador)
        self.assertFalse(alta_operador["operador"]["avalada"])

        huella_inicial = self.huella(operador_inicial)
        with mock.patch.object(firmas_nucleo, "_ahora", lambda: datetime.datetime(
            2026, 12, 26, 12, 0, tzinfo=datetime.timezone.utc
        )):
            self.aceptar_con_guarda(operador_inicial, huella_inicial, "2026-12-26T12:00:00Z")
            huella_nueva = self.huella(operador_nuevo)
            firma_rotacion = self.firma_brida_registro(brida, huella_nueva)
            rotacion = f.registrar_operador({
                "version_contrato": 1, "clave_publica": operador_nuevo.publica,
                "confirmacion": firma_rotacion,
            })
            self.assertIsNone(rotacion["error"], rotacion)
            self.assertTrue(rotacion["operador"]["avalada"])
            self.assertEqual(rotacion["operador"]["huella_clave"], huella_nueva)

        with mock.patch.object(firmas_nucleo, "_ahora", lambda: datetime.datetime(
            2026, 12, 27, 12, 0, tzinfo=datetime.timezone.utc
        )):
            self.aceptar_con_guarda(operador_nuevo, huella_nueva, "2026-12-27T12:00:00Z")

    @unittest.skipUnless(os.environ.get("BRIDA_FIRMADOR_TEST_PRIV"),
                         "la clave compartida llega desde la prueba Swift integrada")
    def test_acepta_la_clave_registrada_por_el_provisionador_en_ambos_dias(self):
        ruta_privada = Path(os.environ["BRIDA_FIRMADOR_TEST_PRIV"]).resolve()
        raiz_aislada = Path(os.environ["BRIDA_TMP"]).resolve()
        try:
            ruta_privada.relative_to(raiz_aislada)
        except ValueError:
            self.fail("la clave privada compartida debe permanecer bajo BRIDA_TMP")

        f = self.firmas
        brida = self.claves.Clave(self.temporal)
        clave_operador = self.claves.Clave(self.temporal, ruta_privada=str(ruta_privada))
        self.claves.registrar(f, brida)
        huella = self.huella(clave_operador)
        self.assertEqual(huella, os.environ["BRIDA_FIRMADOR_TEST_HUELLA"])
        alta = f.registrar_operador({"version_contrato": 1, "clave_publica": clave_operador.publica})
        self.assertIsNone(alta["error"], alta)
        self.assertEqual(alta["operador"]["huella_clave"], huella)

        for fecha in ("2026-12-26T12:00:00Z", "2026-12-27T12:00:00Z"):
            momento = datetime.datetime.strptime(fecha, "%Y-%m-%dT%H:%M:%SZ").replace(
                tzinfo=datetime.timezone.utc
            )
            with mock.patch.object(firmas_nucleo, "_ahora", lambda momento=momento: momento):
                self.aceptar_con_guarda(clave_operador, huella, fecha)


if __name__ == "__main__":
    unittest.main()
