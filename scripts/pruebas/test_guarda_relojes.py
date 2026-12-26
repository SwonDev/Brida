#!/usr/bin/env python3
"""La guarda de relojes ve la hora del Mac restada a mano, en Python y en Rust, y no confunde lo que mide bien."""

import importlib.util
import unittest
from pathlib import Path

_ESPEC = importlib.util.spec_from_file_location("guarda", Path(__file__).resolve().parent.parent / "guarda-relojes.py")
guarda = importlib.util.module_from_spec(_ESPEC)
_ESPEC.loader.exec_module(guarda)


def python(*cuerpo: str) -> str:
    return "def f(ahora, marca):\n" + "".join(f"    {linea}\n" for linea in cuerpo)


def rust(*cuerpo: str) -> str:
    return "fn f(ahora: f64, marca: f64) -> bool {\n" + "".join(f"    {linea}\n" for linea in cuerpo) + "}\n"


class TestGuarda(unittest.TestCase):
    def test_en_python(self):
        for cuerpo in (["return ahora - marca < 60"], ["return time.time() - float(marca or 0) >= 60"], ["return marca > ahora - 60"],
                       ["edad = ahora - marca", "return edad < 60"], ["edad = max(0.0, time.time() - marca)", "return edad <= 60"],
                       ["limite = time.time() - 60", "return marca < limite"],
                       ["return [m for m in marca if ahora - m < 60]"], ["return 0 <= ahora - marca < 60"],
                       ["hace = datetime.now() - marca", "return hace.total_seconds() > 60"]):
            with self.subTest(cuerpo=cuerpo):
                self.assertEqual(len(guarda.revisa(python(*cuerpo), rust=False)), 1)

    def test_lo_que_esta_bien_en_python(self):
        for cuerpo in (["return util.reciente(marca, 60, ahora)"], ["t0 = time.monotonic()", "return time.monotonic() - t0 < 60"],
                       ["ahora = time.monotonic()", "return ahora - marca < 60"], ["inicio = time.time()", "return time.time() - inicio < 60"],
                       ["edad = ahora - marca", "return edad"], ["buenas = [m for m in marca if util.reciente(m, 60)]", "return len(buenas) > 3"]):
            with self.subTest(cuerpo=cuerpo):
                self.assertEqual(guarda.revisa(python(*cuerpo), rust=False), [])

    def test_en_rust(self):
        for cuerpo in (["ahora - marca < 60.0"], ["(0.0..60.0).contains(&(ahora - marca))"], ["ahora.saturating_sub(marca) < 60"],
                       ["let edad = ahora - marca;", "edad < 60.0"], ["SystemTime::now().duration_since(marca).is_ok_and(|e| e < PLAZO)"],
                       ["(ahora() - marca).max(0.0) <= 60.0"], ["marca.elapsed().is_ok_and(|e| e < PLAZO)"]):
            with self.subTest(cuerpo=cuerpo):
                self.assertEqual(len(guarda.revisa(rust(*cuerpo), rust=True)), 1)

    def test_lo_que_esta_bien_en_rust(self):
        for cuerpo in (["util::reciente(marca, 60.0, ahora)"], ["let ahora = Instant::now();", "ahora.duration_since(marca) < PLAZO"],
                       ["let s = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());", "s > 3"],
                       ["// ahora - marca < 60.0", "true"], ['"ahora - marca < 60"']):
            with self.subTest(cuerpo=cuerpo):
                self.assertEqual(guarda.revisa(rust(*cuerpo), rust=True), [])
        self.assertEqual(guarda.revisa("#[cfg(test)]\nmod pruebas {\n    fn f() { ahora - marca < 60.0; }\n}\n", rust=True), [])

    def test_la_marca_exime_con_motivo_y_solo_donde_hace_falta(self):
        self.assertEqual(guarda.revisa(python("return ahora - marca < 60  # reloj: sin saber su edad no se borra"), rust=False), [])
        self.assertEqual(guarda.revisa(python("# reloj: está arrancando", "return ahora - marca < 60"), rust=False), [])
        self.assertEqual(guarda.revisa(rust("// reloj: está arrancando", "ahora - marca < 60.0"), rust=True), [])
        self.assertIn("motivo", guarda.revisa(python("return ahora - marca < 60  # reloj:"), rust=False)[0])
        self.assertIn("ya no exime", guarda.revisa(python("return marca  # reloj: está arrancando"), rust=False)[0])
        dos = python("a = ahora - marca < 60  # reloj: está arrancando", "return ahora - marca < 90")
        self.assertEqual(len(guarda.revisa(dos, rust=False)), 1, "la marca de una línea no vale para la siguiente")

    def test_un_archivo_que_no_se_entiende_no_pasa(self):
        with self.assertRaises(SyntaxError):
            guarda.revisa("def f(:\n", rust=False)

    def test_mira_el_servicio_entero(self):
        vistos = {p.relative_to(guarda.RAIZ).as_posix() for p in guarda.archivos()}
        for ruta in ("backend/harness_mantenimiento.py", "backend/bin/modelos-vigilante", "backend/gestor_modelos/novedades.py",
                     "backend/gestor_modelos/servidor/memoria.py", "backend/rust/brida-ordenes/src/runtimes_locales.rs",
                     "App/mcp/brida_mcp/confirmaciones.py"):
            self.assertIn(ruta, vistos)


if __name__ == "__main__":
    unittest.main()
