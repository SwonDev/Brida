"""La medida real de qwen2.5-0.5b con mlx-serve falló entera porque el relleno de 32K salió de 38 924 tokens con
su tokenizador y el servidor de prueba (contexto 32 768) respondió 400. Ahora el relleno se calibra con el
tokenizador del modelo y una longitud que no cabe se omite sin tumbar el resto."""
from __future__ import annotations

import io
import os
import sys
import unittest
import urllib.error
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import medidas  # noqa: E402

CONTEXTO = 32768


class Srv:
    puerto, modelo = 1, "m"

    def comprobar(self):
        pass


def falso(caracteres_por_token: float, contexto: int = CONTEXTO):
    """Un servidor con el tokenizador dado: rechaza con 400 lo que supera su contexto, como mlx-serve."""
    pedidas = []

    def peticion(puerto, modelo, prompt, max_tokens, *a, **k):
        tokens = int(len(prompt.encode("utf-8")) / caracteres_por_token)
        pedidas.append(tokens)
        if tokens + max_tokens > contexto:
            raise urllib.error.HTTPError("http://x", 400, "exceeds ctx_size", {}, io.BytesIO(b""))
        return {"prompt_tokens": tokens, "ttft_s": 0.5, "ttft_visible_s": 0.5, "total_s": 1.0, "tok_s": 100.0,
                "texto": "x", "completion_tokens": 8, "finish": "stop"}
    return peticion, pedidas


class TestContextoDeLaPrueba(unittest.TestCase):
    def test_tokenizador_mas_denso_omite_la_longitud_que_no_cabe(self):
        peticion, pedidas = falso(2.47)          # Qwen2.5: 96 066 bytes → 38 924 tokens
        with mock.patch.object(medidas, "peticion", peticion):
            b = medidas.barrido_prefill(Srv(), longitudes=(1024, 8192, 32768), contexto=CONTEXTO)
        self.assertEqual(sorted(b["resumen"]), ["1024", "8192"])
        self.assertEqual([o["objetivo"] for o in b["omitidas"]], [32768])
        self.assertTrue(all(t <= CONTEXTO for t in pedidas))   # ni siquiera se intenta: lo descarta la calibración

    def test_un_400_inesperado_omite_esa_longitud_y_sigue(self):
        peticion, _ = falso(2.47)
        srv = Srv()
        srv.tokens_por_byte = 1 / 2.95       # calibración engañosa: el 400 llega de verdad
        with mock.patch.object(medidas, "peticion", peticion):
            b = medidas.barrido_prefill(srv, longitudes=(1024, 32768), contexto=CONTEXTO)
        self.assertEqual(list(b["resumen"]), ["1024"])
        self.assertIn("HTTP 400", b["omitidas"][0]["motivo"])
        self.assertFalse([f for f in b["detalle"] if f["objetivo"] == 32768])

    def test_otro_error_sigue_fallando(self):
        def roto(*a, **k):
            raise urllib.error.HTTPError("http://x", 500, "roto", {}, io.BytesIO(b""))
        srv = Srv()
        srv.tokens_por_byte = 1 / 2.95
        with mock.patch.object(medidas, "peticion", roto), self.assertRaises(urllib.error.HTTPError):
            medidas.barrido_prefill(srv, longitudes=(1024,), contexto=CONTEXTO)

    def test_tokenizador_como_inkling_mide_las_tres(self):
        peticion, _ = falso(2.95)
        with mock.patch.object(medidas, "peticion", peticion):
            b = medidas.barrido_prefill(Srv(), longitudes=(1024, 8192, 32768), contexto=CONTEXTO)
        self.assertEqual(b["omitidas"], [])
        self.assertEqual(len(b["resumen"]), 3)

    def test_decode_salta_la_profundidad_que_no_cabe(self):
        peticion, pedidas = falso(2.47)
        with mock.patch.object(medidas, "peticion", peticion):
            d = medidas.barrido_decode(Srv(), profundidades=(0, 8192, 32768), contexto=CONTEXTO)
        self.assertEqual(sorted(d["resumen"]), ["0", "8192"])
        self.assertTrue(all(t <= CONTEXTO for t in pedidas))


class TestMedirDeVerdad(unittest.TestCase):
    """El cuerpo real de `medir` con un servidor falso: el doble de `medir` de las pruebas de `benchmark-ejecutar` no
    lo recorría y un parámetro nuevo que tapaba una variable local (TypeError) llegó a la medida real."""

    def test_medir_con_las_opciones_de_la_oleada_3(self):
        import motores_prueba as mp

        class Servidor:
            puerto, modelo, carga_s = 1, "m", 2.0

            def __init__(self, *a, **k):
                pass

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

            def comprobar(self):
                pass
        peticion, _ = falso(2.95)
        registradas = []
        with mock.patch.object(medidas, "_Servidor", Servidor), mock.patch.object(medidas, "peticion", peticion), \
                mock.patch.object(mp, "_con_turno", lambda n: (lambda f: f)), \
                mock.patch.object(medidas, "registrar", lambda e: registradas.append(e) or e):
            for perfil in ({"repeticiones": 3}, {"repeticiones": 1, "longitudes": (1024, 8192), "profundidades": (0, 8192)}):
                registradas.clear()
                r = medidas.medir("m", "mlx-serve", largo=False, greedy=False, prefill=True, decode="profundidades" in perfil,
                                  memoria=True, contexto=CONTEXTO, extra={"job_id": "j", "perfil": "x"}, **perfil)
                tipos = [e["tipo"] for e in r]
                self.assertIn("prefill", tipos)
                self.assertTrue(all(e["job_id"] == "j" for e in registradas))
        self.assertEqual([e["pasadas"] for e in registradas if e["tipo"] == "benchmark"], [1])
        self.assertIn("decode-profundidad", [e["tipo"] for e in registradas])


if __name__ == "__main__":
    unittest.main()
