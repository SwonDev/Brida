"""«El mejor modelo para este Mac», con ideas del recomendador de Magnitude.

Velocidad a una profundidad de referencia (32K), niveles objetivo/usable/lento, la cuantización de más calidad que llega
al objetivo (o, si ninguna, la de más calidad que cabe) y el tiempo de carga según el disco medido. Los archivos de
prueba van a una carpeta temporal del espacio de pruebas (`rutas.NVME_PRUEBAS`)."""
import json
import os
import tempfile
import time
import unittest
from unittest import mock

from gestor_modelos import ajuste, disco, recomendaciones, senales, rutas

PERFIL = {"ancho_banda_gbs": 614.0, "techo_wired_gib": 115.0, "wired_reposo_gib": 6.0}
NVME_PRUEBAS = rutas.NVME_PRUEBAS
G = 1024**3


def _gguf(ruta: str, tam: int) -> dict:
    return {"ruta": ruta, "tam": tam, "sha256": "0" * 64}


class TestVelocidad(unittest.TestCase):
    def test_la_kv_a_profundidad_baja_la_velocidad(self):
        sin = ajuste.tok_s_a_profundidad(5.0, None, 32768, PERFIL)
        con = ajuste.tok_s_a_profundidad(5.0, 192, 32768, PERFIL)   # 192 KiB/token × 32K = 6 GiB de KV leída
        self.assertAlmostEqual(sin, ajuste.tok_s(5.0, PERFIL))
        self.assertAlmostEqual(con, ajuste.tok_s(11.0, PERFIL))
        self.assertLess(con, sin)

    def test_niveles(self):
        self.assertEqual([ajuste.nivel(v) for v in (None, 0.5, 1, 9.9, 10, 80)],
                         ["sin_dato", "lento", "usable", "usable", "objetivo", "objetivo"])

    def test_evaluar_da_la_velocidad_de_referencia(self):
        ev = ajuste.evaluar(None, 5.0, 262144, "llamacpp", PERFIL, kv_kib=64.0)
        self.assertEqual(ev["profundidad_ref"], 32768)
        self.assertLess(ev["tok_s_ref"], ev["tok_s"])
        ev = ajuste.evaluar(None, 5.0, 16384, "llamacpp", PERFIL, kv_kib=64.0)   # modelo de 16K: su propio máximo
        self.assertEqual(ev["profundidad_ref"], 16384)


class TestPoliticaCuantizacion(unittest.TestCase):
    INFO = {"archivos": [_gguf("M-Q8_0.gguf", 60 * G), _gguf("M-Q4_K_M.gguf", 30 * G), _gguf("M-Q3_K_M.gguf", 22 * G)]}

    def _elegir(self, ancho):
        return recomendaciones.elegir_gguf(self.INFO, {}, 32768, "llamacpp", {**PERFIL, "ancho_banda_gbs": ancho},
                                           {"llamacpp": 0.55})

    def test_la_de_mas_calidad_que_llega_al_objetivo(self):
        # A 800 GB/s, Q8_0 (60 GiB) cabe pero no llega a 10 tok/s a 32K; Q4_K_M sí.
        plan, politica = self._elegir(800.0)
        self.assertEqual((plan["cuantizacion"], politica), ("Q4_K_M", "objetivo"))

    def test_si_ninguna_llega_la_de_mas_calidad_que_cabe(self):
        plan, politica = self._elegir(300.0)
        self.assertEqual((plan["cuantizacion"], politica), ("Q8_0", "cabe"))


    def test_alternativa_mas_pequena_con_su_velocidad(self):
        plan, _ = self._elegir(800.0)   # Q4_K_M
        alt = recomendaciones.alternativa_menor(self.INFO, plan, {}, 32768, "llamacpp",
                                                {**PERFIL, "ancho_banda_gbs": 800.0}, {"llamacpp": 0.55})
        self.assertEqual((alt["cuantizacion"], alt["bytes"], alt["nivel"]), ("Q3_K_M", 22 * G, "objetivo"))
        self.assertGreater(alt["tok_s_ref"], 10)
        menor = {**plan, "cuantizacion": "Q3_K_M", "bytes": 22 * G}
        self.assertIsNone(recomendaciones.alternativa_menor(self.INFO, menor, {}, 32768, "llamacpp", PERFIL, None))


class TestPorQue(unittest.TestCase):
    def test_velocidad_a_la_profundidad_y_aviso_por_debajo_del_objetivo(self):
        c = {"tok_s": 60, "tok_s_ref": 45.2, "profundidad_ref": 32768, "nivel": "objetivo", "senales": []}
        self.assertIn("~45 tok/s a 32K", senales._por_que(c))
        self.assertNotIn("objetivo", senales._por_que(c))
        c.update(tok_s_ref=6.1, nivel="usable")
        self.assertIn("~6 tok/s a 32K · por debajo del objetivo de 10 tok/s", senales._por_que(c))


class TestDisco(unittest.TestCase):
    def setUp(self):

        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=NVME_PRUEBAS)
        blobs = os.path.join(self.tmp.name, "models--o--m", "blobs")
        os.makedirs(blobs)
        with open(os.path.join(blobs, "abc"), "wb") as f:
            f.truncate(64 << 20)
        self.archivo = os.path.join(self.tmp.name, "disco-modelos.json")

    def tearDown(self):
        self.tmp.cleanup()

    def _parches(self, residente):
        return (mock.patch.object(disco, "LECTURA", 8 << 20), mock.patch.object(disco, "BLOQUE", 1 << 20),
                mock.patch.object(disco, "ARCHIVO", self.archivo),
                mock.patch.object(disco, "residencia", return_value=residente))

    def test_mide_un_tramo_fuera_de_memoria_y_estima_la_carga(self):
        a, b, c, d = self._parches(0.0)
        with a, b, c, d:
            r = disco.medir(self.tmp.name)
            # El volumen es el de la carpeta medida, sea cual sea el disco del espacio de pruebas.
            self.assertEqual(r["volumen"], disco.volumen_de(self.tmp.name))
            self.assertGreater(r["lectura_gbs"], 0)
            self.assertEqual(disco.leer(), r)
        self.assertEqual(disco.carga_s(2e9, {"lectura_gbs": 1.0}), 2.0)
        self.assertIsNone(disco.carga_s(None, {"lectura_gbs": 1.0}))

    def test_no_usa_la_medida_de_otro_volumen(self):
        antigua = {"volumen": "VolumenDePrueba-RV02", "lectura_gbs": 0.96, "medido": "2026-11-25 22:45:43"}
        with mock.patch.object(disco, "ARCHIVO", self.archivo):
            with open(self.archivo, "w", encoding="utf-8") as f:
                json.dump(antigua, f)
            self.assertIsNone(disco.leer())
            self.assertIsNone(disco.carga_s(18.8e9))
            with open(self.archivo, "w", encoding="utf-8") as f:
                json.dump({**antigua, "volumen": disco.volumen_de(rutas.HF_HUB)}, f)
            self.assertEqual(disco.leer(), {**antigua, "volumen": disco.volumen_de(rutas.HF_HUB)})
            self.assertEqual(disco.carga_s(18.8e9), round(18.8e9 / (0.96 * 1e9), 1))
            with open(self.archivo, "w", encoding="utf-8") as f:
                json.dump({"lectura_gbs": 1.0}, f)
            self.assertEqual(disco.leer(), {"lectura_gbs": 1.0})

    def test_volumen_de_una_ruta(self):
        self.assertEqual(disco.volumen_de("/Volumes/VolumenDePrueba-RV01/AI/m.gguf"), "VolumenDePrueba-RV01")
        self.assertEqual(disco.volumen_de("/Users/u/AI/modelos-mac/m.gguf"), "interno")
        self.assertEqual(disco.volumen_de("/Volumes"), "interno")

    def test_si_todo_esta_en_memoria_no_mide(self):
        a, b, c, d = self._parches(1.0)
        with a, b, c, d, self.assertRaises(RuntimeError):
            disco.medir(self.tmp.name)
        self.assertFalse(os.path.exists(self.archivo))


class TestRelojAtrasado(unittest.TestCase):
    """Una marca de tiempo en el futuro (reloj del Mac atrasado) no vuelve joven ni bloquea para siempre la lista."""

    def test_recomendados_con_marca_futura_se_regenera(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            ruta = os.path.join(tmp, "recomendados.json")
            with open(ruta, "w", encoding="utf-8") as f:
                f.write("{}")
            futuro = time.time() + 7200
            os.utime(ruta, (futuro, futuro))
            with mock.patch.object(recomendaciones, "SALIDA", ruta):
                self.assertTrue(recomendaciones.vieja())

    def test_el_reintento_con_marca_futura_no_bloquea_el_recalculo(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            intento = os.path.join(tmp, "intento.json")
            ahora = time.time()
            with open(intento, "w", encoding="utf-8") as f:
                json.dump({"ts": ahora + 7200}, f)
            lanzados = []
            with mock.patch.object(recomendaciones, "INTENTO", intento), \
                    mock.patch.object(recomendaciones, "vieja", lambda horas=12: True), \
                    mock.patch.object(rutas, "aislado", lambda: False):
                self.assertTrue(recomendaciones.quizas_recalcular(
                    ahora=ahora, lanzar=lambda orden, **k: lanzados.append(orden)))
            self.assertEqual(len(lanzados), 1)

    def test_una_lista_ordenada_con_otro_criterio_se_rehace_sin_esperar(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            lista, lanzados = os.path.join(tmp, "lista.json"), []
            with mock.patch.object(recomendaciones, "SALIDA", lista), \
                    mock.patch.object(recomendaciones, "INTENTO", os.path.join(tmp, "intento.json")):
                for criterio in (recomendaciones.CRITERIO, None):
                    with open(lista, "w", encoding="utf-8") as f:
                        json.dump({"candidatos": [], **({"criterio": criterio} if criterio else {})}, f)
                    recomendaciones.quizas_recalcular(lanzar=lambda orden, **k: lanzados.append(orden[1:]))
            self.assertEqual(lanzados, [[]], "la de ahora no, la de antes sí, aunque sea de hace un momento")


class TestAprovechaElMac(unittest.TestCase):
    """Lo primero de la lista en Macs de cada memoria, con candidatos de tamaños y descargas de verdad."""

    # repo, GB en disco, GB en memoria con 32K, parámetros que declara, ve imágenes, descargas
    CANDIDATOS = [("lab/Mini-2B-8bit", 2.1, 4, 2.0e9, True, 700_000), ("lab/Bonsai-27B-1bit", 5.2, 8.5, 1.7e9, False, 909_109),
                  ("lab/Nano-8B-4bit", 4.9, 7.5, 8.0e9, True, 1_200_000), ("lab/Bonsai-27B-2bit", 8.5, 11.8, 27.4e9, False, 912_638),
                  ("lab/Medio-14B-4bit", 9.0, 12.5, 14e9, True, 400_000), ("lab/Inkling-26B-8bit", 18.1, 25.1, 26.4e9, True, 1_858_512),
                  ("lab/Qwen-35B-6bit", 32.2, 38, 56e9, True, 2_117_091), ("lab/Ornith-35B", 69.3, 74, 34.7e9, False, 387_465),
                  ("lab/Nemo-95B-4bit", 58.5, 63, 100.2e9, True, 22_620)]
    TECHO = {16: 11, 32: 22, 64: 46, 128: 96}

    def _primero(self, ram: int) -> dict:
        return recomendaciones._del_mejor_al_peor([
            {"repo": repo, "bytes": int(gb * 1e9), "parametros": parametros, "vision": vision, "descargas": descargas, "tok_s": 120,
             "nivel": "objetivo", "motivo": ""}
            for repo, gb, memoria, parametros, vision, descargas in self.CANDIDATOS if memoria <= self.TECHO[ram]], {})[0][0]

    def test_cuanta_mas_memoria_mas_capaz_es_lo_recomendado(self):
        primeros = {ram: self._primero(ram) for ram in self.TECHO}
        pesos = [c["bytes"] for c in primeros.values()]
        self.assertEqual(pesos, sorted(set(pesos)), {ram: c["repo"] for ram, c in primeros.items()})
        for ram, c in primeros.items():
            self.assertTrue(c["vision"], f"{ram} GB: el de solo texto no reúne más que otro de su tamaño")
            self.assertGreater(c["bytes"] / 1e9, self.TECHO[ram] / 3, f"{ram} GB: {c['repo']} deja el Mac sin aprovechar")

    # Lo que lee por palabra cada uno, en GB: los que reparten su trabajo entre expertos leen una parte. Los demás, enteros.
    ACTIVOS = {"lab/Inkling-26B-8bit": 3.0, "lab/Qwen-35B-6bit": 3.0, "lab/Ornith-35B": 6.0, "lab/Nemo-95B-4bit": 8.0}

    def test_con_la_velocidad_de_cada_chip_un_mac_grande_no_se_queda_con_uno_pequeno(self):
        """Primero van los que contestan deprisa: ni así un Mac de 64 o 128 GB recomienda uno que cabría en uno de 16."""
        from gestor_modelos import ajuste
        for ram, ancho in ((64, 273), (64, 400), (128, 546), (128, 800)):
            with self.subTest(ram=ram, ancho=ancho):
                cands = []
                for repo, gb, memoria, parametros, vision, descargas in self.CANDIDATOS:
                    if memoria > self.TECHO[ram]:
                        continue
                    lee, chip = self.ACTIVOS.get(repo, gb) / ajuste.GB_POR_GIB, {"ancho_banda_gbs": ancho}
                    cands.append({"repo": repo, "bytes": int(gb * 1e9), "parametros": parametros, "vision": vision, "descargas": descargas,
                                  "tok_s": ajuste.tok_s(lee, chip), "motivo": "",
                                  "nivel": ajuste.nivel(ajuste.tok_s_a_profundidad(lee, 60, ajuste.PROFUNDIDAD_REFERENCIA, chip))})
                primero = recomendaciones._del_mejor_al_peor(cands, {})[0][0]
                self.assertGreater(primero["bytes"], 18e9, primero["repo"])
                self.assertTrue(primero["vision"], primero["repo"])

    def test_sin_cuantizar_no_cuenta_por_mas_capaz(self):
        entero, a_8_bits = ({"bytes": int(b), "parametros": 34.7e9} for b in (69.4e9, 34.7e9))
        self.assertEqual(recomendaciones._peso_util(entero), recomendaciones._peso_util(a_8_bits))
        self.assertEqual(recomendaciones._peso_util({"bytes": 38e9, "parametros": 12.6e9}), 38e9, "los que declara uno cuantizado engañan")


if __name__ == "__main__":
    unittest.main()
