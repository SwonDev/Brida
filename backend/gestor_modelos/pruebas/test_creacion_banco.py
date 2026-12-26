"""El banco de creación pide lo que el backend admite y cuenta lo que pasa, sin modelos."""
from __future__ import annotations

import os
import tempfile
import unittest
import wave
from unittest import mock

from gestor_modelos import creacion_banco, generar, rutas


class BancoDeCreacion(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="banco-", dir=os.environ.get("GESTOR_PRUEBA"))
        self.addCleanup(tmp.cleanup)
        self.generaciones = os.path.realpath(tmp.name)
        parche = mock.patch.object(rutas, "GENERACIONES", self.generaciones)
        parche.start()
        self.addCleanup(parche.stop)

    def medir(self, caso, resultado=None, **k):
        """Mide con un doble que valida cada petición contra su plantilla, como hará el backend."""
        peticiones = []

        def correr(peticion):
            plantilla = generar.plantillas()[(peticion["plantilla"]["id"], peticion["plantilla"]["version"])]
            for clave in ("tipo", "modo"):
                self.assertEqual(plantilla[clave], peticion[clave])
            self.assertEqual(plantilla["motor"], peticion["motor_id"])
            generar._parametros(plantilla["parametros"], peticion.get("parametros"))
            generar._entradas(peticion, plantilla)
            peticiones.append(peticion)
            return resultado(peticion, len(peticiones)) if resultado else {
                "estado": "completado", "segundos": 1.0, "metricas": {}, "salidas": ["x"], "error": None}
        return creacion_banco.medir(caso, correr=correr, **k), peticiones

    def test_el_acompanamiento_mide_los_tres_papeles_con_la_misma_pista(self):
        r, peticiones = self.medir("acompanamiento")
        self.assertEqual([f["nombre"] for f in r["filas"]], ["bass", "drums", "bass+drums"])
        self.assertTrue(r["completo"])
        self.assertEqual(len({p["entradas"][0]["ruta"] for p in peticiones}), 1)
        self.assertEqual(os.listdir(os.path.join(self.generaciones, "entradas")), [])

    def test_ideogram_edita_dos_veces_el_resultado_anterior(self):
        def resultado(_peticion, n):
            ruta = os.path.join(self.generaciones, f"{n}.png")
            with open(ruta, "wb") as f:
                f.write(b"\x89PNG\r\n\x1a\n" + bytes(20))
            return {"estado": "completado", "segundos": 1.0, "metricas": {}, "salidas": [ruta], "error": None}
        r, peticiones = self.medir("ideogram", resultado)
        self.assertTrue(r["completo"])
        self.assertEqual([p["modo"] for p in peticiones], ["txt2img", "img2img", "img2img"])
        self.assertEqual([os.path.basename(p["entradas"][0]["ruta"]) for p in peticiones[1:]], ["1.png", "2.png"])

    def test_ideogram_no_sigue_editando_si_no_hay_imagen(self):
        fallo = {"estado": "error", "segundos": 0.1, "metricas": None, "salidas": [], "error": {"codigo": "recurso"}}
        r, peticiones = self.medir("ideogram", lambda *_: fallo)
        self.assertEqual((len(peticiones), r["completo"]), (1, False))

    def test_los_motores_3d_reciben_las_mismas_imagenes(self):
        r, peticiones = self.medir("3d")
        self.assertEqual([f["nombre"] for f in r["filas"]],
                         ["trellis-malla · 512 · bodegón", "trellis-malla · 1024 · bodegón", "idol-splat · bodegón"])
        self.assertEqual(len({p["entradas"][0]["ruta"] for p in peticiones}), 1)
        propias = []
        for nombre in ("silla.PNG", "zapato.png"):
            propias.append(os.path.join(self.generaciones, nombre))
            creacion_banco._imagen(propias[-1], 8)
        r, peticiones = self.medir("3d", imagenes=propias)
        self.assertEqual((len(r["filas"]), r["completo"]), (6, True))
        self.assertEqual(r["filas"][3]["nombre"], "trellis-malla · 1024 · zapato.png")
        self.assertEqual(sorted(os.listdir(self.generaciones)), ["entradas", "silla.PNG", "zapato.png"])

    def test_se_mide_el_modelo_instalado_y_si_no_esta_se_dice_cual_falta(self):
        peticion = {"plantilla": {"id": "ideogram46-txt2img", "version": 1}}
        with mock.patch.object(generar, "recursos", return_value=[]), mock.patch.object(generar, "iniciar") as iniciar:
            r = creacion_banco.correr(peticion)
        self.assertFalse(iniciar.called)
        self.assertIn("ideogram46-txt2img", r["error"]["mensaje"])
        instalado = {"id": "diffusion_models/i.safetensors", "motor": "comfyui", "carpeta": "diffusion_models",
                     "familia": "ideogram46", "sha256": "a" * 64}
        with mock.patch.object(generar, "recursos", return_value=[instalado]), \
                mock.patch.object(generar, "iniciar", return_value={"estado": "completado", "salidas": []}) as iniciar:
            creacion_banco.correr(peticion)
        self.assertEqual(iniciar.call_args.args[0]["modelo"], {"id": instalado["id"], "sha256": "a" * 64})

    def test_la_pista_es_reproducible(self):
        a, b = (os.path.join(self.generaciones, n) for n in ("a.wav", "b.wav"))
        for ruta in (a, b):
            creacion_banco._pista(ruta, 2)
        with open(a, "rb") as x, open(b, "rb") as y:
            self.assertEqual(x.read(), y.read())
        with wave.open(a) as f:
            self.assertEqual((f.getnchannels(), f.getframerate()), (2, 48_000))
            self.assertGreater(max(abs(int.from_bytes(f.readframes(1)[:2], "little", signed=True)) for _ in range(2000)), 2000)

    def test_lo_que_falta_se_cuenta_y_no_da_la_medida_por_buena(self):
        falta = {"codigo": "motor", "mensaje": "magenta-rt no está instalado"}
        with mock.patch.object(generar, "iniciar", return_value={"estado": "error", "error": falta, "salidas": []}):
            r = creacion_banco.medir("acompanamiento")
        self.assertFalse(r["completo"])
        self.assertEqual([f["error"] for f in r["filas"]], [falta] * 3)

    def test_espera_a_que_termine_el_trabajo(self):
        estados = iter([{"estado": "ejecutando", "job_id": "j"},
                        {"estado": "completado", "job_id": "j", "metricas": {"factor_tiempo_real": 1.4}, "salidas": [{"ruta": "/s.wav"}]}])
        with mock.patch.object(generar, "iniciar", return_value={"estado": "aceptado", "job_id": "j"}), \
                mock.patch.object(generar, "estado", side_effect=lambda _: next(estados)):
            r = creacion_banco.correr({"plantilla": {"id": "magenta-rt-acompanamiento", "version": 1}}, dormir=lambda _: None)
        self.assertEqual((r["estado"], r["metricas"], r["salidas"]), ("completado", {"factor_tiempo_real": 1.4}, ["/s.wav"]))


if __name__ == "__main__":
    unittest.main()
