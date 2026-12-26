# portabilidad: fixture sintético — un repositorio mínimo con versiones inventadas y un OSV simulado.
"""La revisión de avisos falla ante lo que no se ha aceptado, lo caducado y lo que no se pudo consultar."""
from __future__ import annotations

import datetime
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

RUTA = Path(__file__).resolve().parents[1] / "avisos.py"
especificacion = importlib.util.spec_from_file_location("avisos", RUTA)
avisos = importlib.util.module_from_spec(especificacion)
especificacion.loader.exec_module(avisos)

HOY = datetime.date(2027, 1, 1)


def osv(vulnerables: dict[tuple[str, str], str]):
    """Un OSV que solo conoce `{(ecosistema, paquete): aviso}`."""
    def consulta(lote):
        return {f["clave"]: [{"id": vulnerables[f["ecosistema"], f["paquete"]]}]
                if (f["ecosistema"], f["paquete"]) in vulnerables else [] for f in lote}
    return consulta


class TestAvisos(unittest.TestCase):
    def setUp(self):
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        self.raiz = Path(carpeta.name)
        self.escribe("backend/rust/Cargo.lock", '[[package]]\nname = "propio"\nversion = "0.1.0"\n\n[[package]]\n'
                     'name = "ajeno"\nversion = "1.2.3"\nsource = "registry+https://ejemplo.test"\n')
        self.escribe("backend/terminal/Cargo.lock", '[[package]]\nname = "pintor"\nversion = "5.0.0"\n'
                     'source = "registry+https://ejemplo.test"\n')
        self.escribe("App/Package.resolved", json.dumps({"pins": [{
            "identity": "visor", "location": "https://ejemplo.test/visor.git", "state": {"version": "2.0.0"}}]}))
        self.escribe("uv.lock", '[[package]]\nname = "herramienta"\nversion = "3.0"\n'
                     'source = { registry = "https://ejemplo.test" }\n')
        for ruta in ("App/python/requisitos.txt", "backend/gestor_modelos/x-requisitos.txt",
                     "backend/gestor_modelos/y_requisitos.lock", "backend/gestor_modelos/locks/z.lock"):
            self.escribe(ruta, "Mi_Paquete[extra]==4.0 \\\n    --hash=sha256:00\n")
        self.acepta([])

    def escribe(self, ruta: str, texto: str):
        destino = self.raiz / ruta
        destino.parent.mkdir(parents=True, exist_ok=True)
        destino.write_text(texto, encoding="utf-8")

    def acepta(self, aceptados: list[dict]):
        self.escribe("scripts/avisos-aceptados.json", json.dumps({"aceptados": aceptados}))

    def revisa(self, vulnerables=None) -> list[str]:
        return avisos.revisar(self.raiz, osv(vulnerables or {}), HOY)["defectos"]

    def aceptacion(self, **cambios) -> dict:
        return {"aviso": "GHSA-1", "paquete": "mi-paquete", "donde": ["App/python/requisitos.txt"],
                "motivo": "no se usa", "caduca": "2027-02-01", **cambios}

    def test_mira_los_tres_lenguajes_y_no_el_codigo_propio(self):
        vistos = {(f["ecosistema"], f["paquete"], f["version"]) for f in avisos.paquetes(self.raiz)}
        self.assertEqual(vistos, {("crates.io", "ajeno", "1.2.3"), ("crates.io", "pintor", "5.0.0"),
                                  ("SwiftURL", "ejemplo.test/visor", "2.0.0"), ("PyPI", "herramienta", "3.0"), ("PyPI", "Mi_Paquete", "4.0")})
        self.assertEqual(self.revisa(), [])

    def test_un_aviso_en_cualquiera_de_ellos_falla(self):
        for hueco in (("crates.io", "ajeno"), ("crates.io", "pintor"), ("SwiftURL", "ejemplo.test/visor"), ("PyPI", "herramienta")):
            with self.subTest(hueco=hueco):
                (defecto,) = self.revisa({hueco: "GHSA-1"})
                self.assertIn("GHSA-1", defecto)

    def test_una_aceptacion_vale_solo_donde_dice(self):
        self.acepta([self.aceptacion()])
        defectos = self.revisa({("PyPI", "Mi_Paquete"): "GHSA-1"})
        self.assertEqual(len(defectos), 3)
        self.assertFalse(any("App/python" in d for d in defectos))
        self.assertEqual(len(self.revisa({("PyPI", "Mi_Paquete"): "GHSA-2"})), 5)

    def test_una_aceptacion_caducada_sin_motivo_o_sobrante_falla(self):
        donde = [f["donde"] for f in avisos.paquetes(self.raiz) if f["paquete"] == "Mi_Paquete"]
        vulnerable = {("PyPI", "Mi_Paquete"): "GHSA-1"}
        for cambios, esperado in (({"caduca": "2026-12-31"}, "caducó"), ({"motivo": " "}, "no dice por qué"), ({}, None)):
            with self.subTest(cambios=cambios):
                self.acepta([self.aceptacion(donde=donde, **cambios)])
                defectos = self.revisa(vulnerable)
                self.assertEqual(len(defectos), 1 if esperado else 0)
                self.assertTrue(esperado is None or esperado in defectos[0])
        self.assertTrue(all("ya no hace falta" in d for d in self.revisa()))
        self.assertEqual(len(self.revisa()), len(donde))

    def test_sin_respuesta_de_osv_no_hay_visto_bueno(self):
        def caido(_):
            raise OSError("sin red")
        with self.assertRaisesRegex(avisos.ErrorAvisos, "sin red"):
            avisos.revisar(self.raiz, caido, HOY)

    def test_un_bloqueo_vacio_o_ausente_no_pasa_por_limpio(self):
        self.escribe("App/python/requisitos.txt", "# nada\n")
        with self.assertRaisesRegex(avisos.ErrorAvisos, "no fija ninguna versión"):
            self.revisa()
        (self.raiz / "App/python/requisitos.txt").unlink()
        with self.assertRaisesRegex(avisos.ErrorAvisos, "no hay ningún archivo"):
            self.revisa()

    def test_los_inventarios_de_motores_se_cuentan_aparte(self):
        self.escribe("datos/suministro/locks/motor.txt", "viejo==1.0\n")
        informe = avisos.revisar(self.raiz, osv({("PyPI", "viejo"): "GHSA-9"}), HOY)
        self.assertEqual((informe["defectos"], informe["inventarios"]), ([], {"revisados": 1, "avisos": 1}))


if __name__ == "__main__":
    unittest.main()
