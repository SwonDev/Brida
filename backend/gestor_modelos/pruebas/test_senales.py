"""Señales tipadas con peso y frescura en las recomendaciones. Sin red: cachés fijas."""
from __future__ import annotations

import datetime as dt
import os
import sys
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import motores, senales  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

AHORA = dt.datetime(2026, 11, 24, 22, 0, tzinfo=dt.timezone.utc)
REG = {"mlx-serve": {"origen": {"repo": "ddalcu/mlx-serve"}}, "llamacpp": {"origen": {"repo": "ggml-org/llama.cpp"}}}
DATOS = {"fecha": "2026-11-24 20:00", "candidatos": [
    {"repo": "OsaurusAI/Inkling-2-Mini-JANGH2", "motor": "mlx-serve", "vision": False, "puntuacion": 0.9,
     "tendencia_hf": {"trending_score": 40, "likes": 10, "modificado": "2026-11-23T10:00:00.000Z"}},
    {"repo": "org/Otro-Modelo-7B", "motor": "llamacpp", "vision": True, "puntuacion": 0.8,
     "tendencia_hf": {"trending_score": 10, "likes": 99, "modificado": "2026-09-01T00:00:00Z"}},
    {"repo": "org/Sin-Tendencia", "motor": "mlx-serve", "vision": False, "puntuacion": 0.1}]}
MOTORES = {"ts": AHORA.timestamp() - 3600, "novedades": [
    {"repo": "ddalcu/mlx-serve", "fecha": "2026-02-17T01:55:20+00:00", "actualizado": "2026-11-23T22:00:00+00:00",
     "nombre": "mlx-serve", "enlace": "https://github.com/ddalcu/mlx-serve", "fuente": "github", "resumen": "x"}]}
X = {"ts": AHORA.timestamp() - 7200, "items": [
    {"nombre": "Inkling", "fecha": "2026-11-24T21:00:00+00:00", "resumen": "new benches! inkling 2 mini on m5",
     "enlace": "https://x.com/a/1", "procedencia": "agent-reach"},
    {"nombre": "Inkling", "fecha": "2026-11-10T21:00:00+00:00", "resumen": "inkling 2 mini viejo",
     "enlace": "https://x.com/a/2", "procedencia": "agent-reach"},
    {"nombre": "Otro", "fecha": "2026-11-24T21:00:00+00:00", "resumen": "algo sobre modelos en general"}]}


class TestSenales(unittest.TestCase):
    def adjuntar(self, datos=DATOS):
        with parches_motores.parchear(motores, "registro", lambda: REG):
            return senales.adjuntar(datos, motores_cache=MOTORES, x_cache=X, ahora=AHORA)

    def test_pesos_fuentes_y_frescura(self):
        r = self.adjuntar()
        a, b, c = r["candidatos"]
        por = {s["fuente"]: s for s in a["senales"]}
        self.assertEqual(set(por), {"hf", "release", "x"})
        self.assertEqual(por["hf"]["peso"], 1.0)                             # el de más trendingScore
        self.assertEqual(por["release"]["fecha"], "2026-11-23T22:00:00+00:00")   # actividad, no la creación
        self.assertAlmostEqual(por["release"]["peso"], 1 - 1 / 30, places=3)
        self.assertEqual(por["x"]["frescura"], "fresca")
        self.assertIn("1 menciones", por["x"]["resumen"])                    # la de hace 14 días no cuenta
        self.assertEqual(por["x"]["menciones"], 1)
        self.assertNotIn("menciones", por["hf"])
        self.assertTrue(0 < por["x"]["peso"] < 1)                            # satura, no es un recuento
        hb = next(s for s in b["senales"] if s["fuente"] == "hf")
        self.assertEqual((hb["peso"], hb["modalidad"], hb["frescura"]), (0.25, "multimodal", "fresca"))   # captura
        self.assertIn("2026-09-01", hb["resumen"])
        self.assertEqual(c["senales"], [{"fuente": "release", **{k: v for k, v in c["senales"][0].items()
                                                                 if k != "fuente"}}])   # sin hf ni x
        self.assertNotIn("leaderboard", {s["fuente"] for x in r["candidatos"] for s in x["senales"]})   # sin evaluaciones
        self.assertEqual(set(r["frescura"]), {"hf", "release", "x"})
        self.assertEqual(r["frescura"]["x"]["edad_h"], 2.0)
        self.assertIn("leaderboard", r["pesos_regla"])
        self.assertEqual([x["puntuacion"] for x in r["candidatos"]], [0.9, 0.8, 0.1])   # el orden no cambia

    def test_no_casa_palabras_sueltas_y_no_muta_la_entrada(self):
        datos = {"fecha": "f", "candidatos": [{"repo": "org/Mini-2B", "motor": "llamacpp", "vision": False}]}
        r = self.adjuntar(datos)
        self.assertEqual([s["fuente"] for s in r["candidatos"][0]["senales"]], [])   # «mini2b» < 8 letras
        self.assertNotIn("senales", DATOS["candidatos"][0])

    def test_leaderboard_solo_compara_benchmarks_compartidos_y_linea_de_por_que(self):
        """La señal de evaluaciones autodeclaradas y la línea de «por qué» con la memoria a 32K."""
        def ev(repo, valores, propio=True, verificados=0):
            return {"repo": repo, "propio": propio, "verificados": verificados, "resultados": [
                {"dataset": d, "tarea": t, "valor": v, "verificado": False, "fecha": "2026-11-0" + str(i + 1)}
                for i, (d, t, v) in enumerate(valores)]}
        datos = {"fecha": "2026-11-24 20:00", "candidatos": [
            {"repo": "org/A-8B", "motor": "llamacpp", "vision": False, "tok_s": 45.0, "contexto": 131072,
             "a_32k": {"contexto": 32768, "memoria_gib": 12.04, "margen_gib": 87.7, "cabe": True},
             "evaluaciones": ev("org/A-8B", [("Idavidrein/gpqa", "diamond", 41.2), ("cais/hle", None, 9.0)])},
            {"repo": "org/B-8B", "motor": "llamacpp", "vision": False,
             "a_32k": {"contexto": 32768, "memoria_gib": 20.0, "margen_gib": 1.0, "cabe": True},
             "evaluaciones": ev("Base/B", [("Idavidrein/gpqa", "diamond", 55.0)], propio=False)},
            {"repo": "org/C-8B", "motor": "llamacpp", "vision": False,
             "evaluaciones": ev("org/C-8B", [("otro/bench", None, 70.0)])},
            {"repo": "org/D-8B", "motor": "llamacpp", "vision": False, "contexto": 65536},
            # Otra cuantización del mismo base que B: no es un rival más en el ranking.
            {"repo": "org/B-8B-8bit", "motor": "llamacpp", "vision": False,
             "evaluaciones": ev("Base/B", [("Idavidrein/gpqa", "diamond", 55.0)], propio=False)}]}
        r = self.adjuntar(datos)
        lb = {c["repo"]: next((s for s in c["senales"] if s["fuente"] == "leaderboard"), None) for c in r["candidatos"]}
        self.assertEqual((lb["org/A-8B"]["peso"], lb["org/B-8B"]["peso"]), (0.0, 1.0))   # gpqa: B primero
        self.assertIn("gpqa/diamond 41,20: 2.º de 2", lb["org/A-8B"]["resumen"])
        self.assertIn("de su modelo base Base/B", lb["org/B-8B"]["resumen"])
        self.assertEqual(lb["org/C-8B"]["peso"], 0.1)                            # sin benchmark compartido
        self.assertIn("autodeclarados", lb["org/C-8B"]["procedencia"])
        self.assertIsNone(lb["org/D-8B"])                                        # sin resultados, no se emite
        self.assertEqual(lb["org/B-8B-8bit"]["peso"], 1.0)
        a, b, c, d, _ = r["candidatos"]
        self.assertTrue(a["por_que"].startswith("cabe a 32K con 12 GB (margen 87,7 GB) · ~45 tok/s"), a["por_que"])
        self.assertIn("evaluaciones (1,00)", b["por_que"])
        self.assertEqual(d["por_que"], "cabe con 64K de contexto")              # caché antigua: sin a_32k
        self.assertIsNone(d["a_32k"])

    def test_evaluaciones_del_repo_o_de_su_base(self):
        from gestor_modelos import recomendaciones
        def get(repo, token):
            return {"org/cuant-4bit": {"evalResults": None, "baseModels": {"relation": "quantized",
                                                                            "models": [{"id": "org/base"}]}},
                    "org/base": {"evalResults": [
                        {"verified": True, "data": {"dataset": {"id": "Idavidrein/gpqa", "task_id": "diamond"},
                                                    "value": 41.2, "date": "2026-06-30",
                                                    "source": {"url": "javascript:x", "name": "n"}}},
                        {"data": {"dataset": {"id": "no válido"}, "value": 1}},
                        {"data": {"dataset": {"id": "a/b"}, "value": True}}]}}.get(repo, {})
        e = recomendaciones.evaluaciones("org/cuant-4bit", None, get=get)
        self.assertEqual((e["repo"], e["propio"], e["verificados"], len(e["resultados"])), ("org/base", False, 1, 1))
        self.assertIsNone(e["resultados"][0]["fuente_url"])                      # solo https
        self.assertIsNone(recomendaciones.evaluaciones("org/nada", None, get=get))

    def test_guardia_de_pesos_no_estandar(self):
        from gestor_modelos import recomendaciones as r
        gib = 1024 ** 3
        st = [{"ruta": "model.safetensors", "tam": 16 * gib}]
        self.assertTrue(r.pesos_no_estandar(st[:0] + [{"ruta": "layer_01_packed.npz", "tam": gib}], 0))
        self.assertTrue(r.pesos_no_estandar([*st, {"ruta": "w.npy", "tam": 17 * gib}], 16 * gib))
        # Un pytorch_model.bin duplicado en fp32 (el doble) o un optimizer.pt no descartan unos safetensors completos.
        self.assertFalse(r.pesos_no_estandar([*st, {"ruta": "pytorch_model.bin", "tam": 32 * gib},
                                              {"ruta": "optimizer.pt", "tam": 8 * gib}], 16 * gib))
        self.assertTrue(r.pesos_no_estandar([{"ruta": "embed.safetensors", "tam": gib // 100},
                                             {"ruta": "pytorch_model.bin", "tam": 16 * gib}], gib // 100))
        # Capas enteras en `.bin` que no son una copia: Brida no las baja y el modelo no arrancaría.
        frias = [{"ruta": f"layer_{n:02d}_cold.bin", "tam": gib // 2} for n in range(20)]
        self.assertTrue(r.pesos_no_estandar([{"ruta": "model.safetensors", "tam": 3 * gib},
                                             {"ruta": "ple_ngram.bin", "tam": 4 * gib}, *frias], 3 * gib))
        self.assertFalse(r.pesos_no_estandar([*st, {"ruta": "tokenizer.bin", "tam": gib // 10}], 16 * gib))
        # Los mismos pesos en los dos formatos, archivo por archivo; en otra carpeta no es su pareja.
        self.assertFalse(r.pesos_no_estandar(
            [{"ruta": "kokoro-v1_0.safetensors", "tam": 290}, {"ruta": "kokoro-v1_0.pth", "tam": 330},
             {"ruta": "voices/af_heart.safetensors", "tam": 21}, {"ruta": "voices/AF_heart.pt", "tam": 25}], 311))
        self.assertTrue(r.pesos_no_estandar([{"ruta": "a/w.safetensors", "tam": 100}, {"ruta": "b/w.pt", "tam": 90}], 100))

    def test_en_un_mac_con_poca_memoria_se_buscan_modelos_de_su_tamano(self):
        from gestor_modelos import recomendaciones as r
        self.assertEqual([r.parametros_a_medida({"techo_wired_gib": t, "wired_reposo_gib": 6.0})
                          for t in (9.8, 14.7, 19.6, 30.0, 5.0, None)],
                         ["min:2B,max:3B", "min:4B,max:8B", "min:7B,max:13B", None, "min:1B,max:1B", None])

    def test_sin_cachés_no_falla(self):
        with parches_motores.parchear(motores, "registro", lambda: REG):
            r = senales.adjuntar({"candidatos": []}, motores_cache={}, x_cache={}, ahora=AHORA)
        self.assertEqual((r["candidatos"], r["frescura"]["x"]["capturado"]), ([], None))


if __name__ == "__main__":
    unittest.main()
