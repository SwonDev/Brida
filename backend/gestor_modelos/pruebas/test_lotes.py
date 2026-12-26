"""Descargas conjuntas: qué piezas faltan, con qué condiciones, y una sola confirmación para todas. Sin red."""
# portabilidad: fixture sintético — pesos inventados dentro del entorno aislado
from __future__ import annotations

import os
import shutil
import unittest
from unittest import mock

from gestor_modelos import componentes, fish_conversacion, generar, lotes, motores, rutas
from gestor_modelos.catalogo import generacion
from gestor_modelos.pruebas import _parches_motores as parches_motores

BLOQUES = [{"repo": f"org/{p}", "commit": c * 40, "papel": p, "licencia": f"Licencia {p}", "licencia_url": f"https://huggingface.co/org/{p}",
            "uso_comercial": "no", "catalogo_modelo": True, "archivos": [{"ruta": "config.json", "bytes": 2}, {"ruta": "sub/pesos.safetensors", "bytes": 3}]}
           for p, c in zip(fish_conversacion.PAPELES, "abc")]


class TestLoteFish(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        registro = {**motores.registro(), "mlx-audio": {"pesos": [*BLOQUES, {"repo": "org/otro", "papel": "tts"}]}}
        p = parches_motores.parchear(motores, "registro", lambda: registro)
        p.start()
        self.addCleanup(p.stop)
        for b in BLOQUES:
            self.addCleanup(shutil.rmtree, self.copia(b).split("/snapshots/")[0], True)

    @staticmethod
    def copia(bloque):
        return os.path.join(rutas.HF_HUB, "models--" + bloque["repo"].replace("/", "--"), "snapshots", bloque["commit"])

    def escribir(self, bloque, tam_pesos=3):
        os.makedirs(os.path.join(self.copia(bloque), "sub"), exist_ok=True)
        for ruta, tam in (("config.json", 2), ("sub/pesos.safetensors", tam_pesos)):
            with open(os.path.join(self.copia(bloque), ruta), "wb") as f:
                f.write(b"x" * tam)

    def planificador(self, libres=10_000):
        pedidos = []

        def planificar(entrada):
            pedidos.append(entrada)
            return {"estado": "listo", "plan_id": f"p{len(pedidos)}", "huella": f"h{len(pedidos)}",
                    "destino": {"bytes_necesarios": 5, "bytes_disponibles": libres}, "archivos": [{"sha256": "d" * 64}]}
        return pedidos, planificar

    def pedir(self, planificar=None, lote=lotes.FISH):
        return componentes.componentes({"version_contrato": 1, "lote": lote}, planificar=planificar)

    def test_solo_se_descarga_lo_que_falta_o_esta_a_medias(self):
        self.escribir(BLOQUES[0])
        self.escribir(BLOQUES[1], tam_pesos=1)
        pedidos, planificar = self.planificador()
        r = self.pedir(planificar)
        self.assertEqual((r["estado"], r["titulo"], r["bytes"]), ("preparado", "Fish Realtime1-Mini", 10))
        # Repositorio entero de la lista cerrada: su revisión la fija el registro, no quien lo pide.
        self.assertEqual(pedidos, [{"origen": "hf", "repo": "org/fish-atd"}, {"origen": "hf", "repo": "org/fish-voz"}])
        self.assertEqual([c["uso_comercial"] for c in r["condiciones"]], ["no"] * 3)
        self.assertTrue(r["confirmacion"]["huella"].startswith("sha256:"))

    def test_completo_no_prepara_nada(self):
        for b in BLOQUES:
            self.escribir(b)
        pedidos, planificar = self.planificador()
        r = self.pedir(planificar)
        self.assertEqual((r["estado"], r["grupo_id"], pedidos), ("completo", None, []))

    def test_cada_pieza_cabe_pero_todas_juntas_no(self):
        r = self.pedir(self.planificador(libres=12)[1])
        self.assertEqual((r["estado"], r["error"]["codigo"], r["grupo_id"]), ("error", "espacio", None))

    def test_toda_plantilla_3d_dice_de_donde_sale_su_modelo(self):
        """El Estudio 3D pide el lote de cada plantilla nada más entrar: ninguna puede contestar que no lo conoce."""
        for (ident, version), p in generar.plantillas().items():
            if p["tipo"] != "3d" or not p.get("requiere_modelo"):
                continue
            with self.subTest(plantilla=ident):
                lote = ident if ident in lotes.DE_MOTOR else f"plantilla:{ident}@v{version}"
                descrito = lotes.describir(lote)
                self.assertTrue(descrito["necesarios"] and descrito["condiciones"][0]["licencia"])

    def test_un_lote_desconocido_o_mezclado_se_rechaza(self):
        for lote in ("otro", "../x", 3, None):
            self.assertEqual(self.pedir(lote=lote)["error"]["codigo"], "entrada", lote)
        mezcla = componentes.componentes({"version_contrato": 1, "lote": lotes.FISH, "modelo": "x"})
        self.assertEqual(mezcla["error"]["codigo"], "entrada")


class TestRegistroReal(unittest.TestCase):
    def test_los_tres_modelos_declaran_licencia_y_uso(self):
        d = lotes.describir(lotes.FISH)
        self.assertEqual(len(d["necesarios"]), 3)
        self.assertEqual([c["uso_comercial"] for c in d["condiciones"]], ["con_limite", "con_limite", "no"])
        self.assertGreater(sum(p["bytes"] for p in d["necesarios"]), 90 * 10 ** 9)

    def test_los_motores_3d_enlazan_la_licencia_que_hay_que_aceptar(self):
        for lote, piezas in ((lotes.TRELLIS, 4), (lotes.IDOL, 3)):
            d = lotes.describir(lote)
            self.assertEqual((len(d["necesarios"]), len(d["faltan"])), (piezas, piezas))
            self.assertEqual([(c["repo"].split("-")[0], c["uso_comercial"]) for c in d["condiciones"] if c["acceso"]],
                             [("facebook/dinov3", "con_limite")])
            self.assertEqual({c["uso_comercial"] for c in d["condiciones"] if not c["acceso"]}, {"libre"})

    def test_el_asistente_puede_pedir_todos_los_que_hay(self):
        de_plantillas = {f"plantilla:{ident}@v{version}" for (ident, version), p in generar.plantillas().items()
                         if (p.get("modelo_oficial") or {}).get("repo")}
        self.assertEqual(set(generacion.PACKS), {*lotes.DE_MOTOR, *de_plantillas})

    def test_los_pesos_de_magenta_se_piden_para_su_motor(self):
        pedidos = []

        def planificar(entrada):
            pedidos.append(entrada)
            return {"estado": "listo", "plan_id": "p", "huella": "h", "destino": {"bytes_necesarios": 5}, "archivos": []}
        r = componentes.componentes({"version_contrato": 1, "lote": lotes.MAGENTA}, planificar=planificar)
        # Sin `para_motor` el planificador bajaría el repositorio suelto, sin la lista cerrada.
        self.assertEqual(pedidos, [{"origen": "hf", "repo": "google/magenta-realtime-3", "para_motor": "magenta-rt"}])
        self.assertEqual((r["titulo"], r["condiciones"][0]["uso_comercial"]), ("Magenta RealTime 3", "libre"))


if __name__ == "__main__":
    unittest.main()
