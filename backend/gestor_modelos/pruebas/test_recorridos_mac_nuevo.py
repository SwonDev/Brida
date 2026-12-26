"""Una persona con un Mac recién estrenado pide chat, imagen, vídeo, voz, transcripción y clonación: qué se le propone con
16, 32, 64 y 128 GB. El catálogo, el plan y el registro de motores son los de verdad; el Mac está vacío."""

from __future__ import annotations

import os
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import aprovision_consentimiento as consentimiento, aprovision_contrato as contrato
from gestor_modelos import aprovision_plan as plan, autoaprovision_catalogo as catalogo, espacio, hardware, pesos_locales
from gestor_modelos import puesta_en_marcha, rutas
from gestor_modelos.pruebas import _firma_clave
from gestor_modelos.pruebas import _parches_motores as parches_motores

USOS = ("chat", "imagen", "video", "tts", "clonacion", "stt")
GB = 10**9
VOZ = {"tts": ("tts-qwen3-4bit", "mlx-audio"), "clonacion": ("clonacion-qwen3-4bit", "mlx-audio"),
       "stt": ("stt-cohere-transcribe", "mlx-audio")}
# Lo que se propone sin que la persona elija nada: (modelo, motor); `None`, si su Mac no llega.
PROPUESTO = {
    16: {**VOZ, "chat": ("chat-gemma-4-e4b", "rapid-mlx"), "imagen": ("imagen-flux2-klein-4b", "mflux"), "video": None},
    32: {**VOZ, "chat": ("chat-gemma-4-12b", "rapid-mlx"), "imagen": ("imagen-flux2-klein-4b", "mflux"), "video": None},
    64: {**VOZ, "chat": ("chat-qwen4-35b-a3b", "rapid-mlx"), "imagen": ("imagen-krea2-turbo", "comfyui"),
         "video": ("video-wan22-5b", "comfyui")}}
PROPUESTO[128] = PROPUESTO[64]


class MacNuevo(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA apuntando a una carpeta de pruebas")
        _firma_clave.sin_firma(self)
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="mac-nuevo-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, raiz, ignore_errors=True)
        for nombre, valor in (("NVME", raiz), ("HF_HUB", os.path.join(raiz, "hub")), ("IMAGEN", os.path.join(raiz, "imagen")),
                              ("RUNTIMES", os.path.join(raiz, "motores"))):
            os.makedirs(valor, exist_ok=True)
            self.doblar(rutas, nombre, valor)
        self.doblar(pesos_locales, "_raices", lambda: [])
        self.libre = 900 * GB
        self.doblar(plan, "_libre", lambda carpeta: (1, self.libre))
        for ruta in (contrato.ruta_manifiesto(), contrato.ruta_journal()):
            if os.path.exists(ruta):
                os.unlink(ruta)

    def doblar(self, objeto, nombre, valor) -> None:
        parche = parches_motores.parchear(objeto, nombre, valor)
        parche.start()
        self.addCleanup(parche.stop)

    def con(self, ram: int, usos=USOS, **opciones) -> dict:
        return plan.planificar(usos, ram_gib=ram, **opciones)

    def fila(self, p: dict, uso: str) -> dict:
        return next(c for c in p["capacidades"] if c["id"] == uso)

    def test_lo_que_se_propone_con_cada_memoria(self):
        for ram, esperado in PROPUESTO.items():
            p = self.con(ram)
            for uso in USOS:
                with self.subTest(ram=ram, uso=uso):
                    c = catalogo.candidato(self.fila(p, uso)["candidato"])
                    self.assertEqual(c and (c["id"], c["motor"]), esperado[uso])
            self.assertTrue(p["cabe"])
            self.assertEqual({m["id"] for m in p["motores"]}, {plan.motor_real(x[1]) for x in esperado.values() if x},
                             "se instalan los motores de lo elegido y ninguno más")

    def test_sin_memoria_para_el_video_se_dice_cuanta_hace_falta_y_lo_demas_sigue(self):
        for ram in (16, 32):
            fila = self.fila(self.con(ram), "video")
            self.assertEqual((fila["estado"], fila["memoria_minima_gib"]), (plan.NO_CABE, 48))

    def test_se_puede_empezar_ligero(self):
        p = self.con(64)
        self.assertEqual([(o["id"], o["modelo"], round(o["bytes"] / 2**30, 1), o["elegida"]) for o in self.fila(p, "chat")["opciones"]],
                         [("capaz", "Qwen4 35B A3B", 30.0, True), ("ligera", "Gemma 4 12B", 10.3, False)])
        ligero = self.con(64, ligeras=["chat"])
        self.assertEqual(self.fila(ligero, "chat")["candidato"], "chat-gemma-4-12b")
        self.assertEqual(self.fila(ligero, "imagen"), self.fila(p, "imagen"), "solo cambia el uso que se pide")
        self.assertLess(ligero["descarga_bytes"], p["descarga_bytes"])
        self.assertNotEqual(ligero["huella"], p["huella"], "el sí a uno no vale para el otro")

    def test_el_modelo_ligero_del_chat_sirve_tambien_para_ver_y_se_baja_una_vez(self):
        p = self.con(64, ("chat", "vlm"), ligeras=["chat"])
        self.assertEqual([m["id"] for m in p["modelos"]], ["chat-gemma-4-12b"])

    def test_sin_alternativa_no_se_ofrece_elegir(self):
        self.assertEqual([c["opciones"] for c in self.con(16)["capacidades"]], [[]] * len(USOS))

    def test_el_si_guarda_la_version_ligera_que_se_enseno(self):
        self.doblar(hardware, "perfil", lambda: {"ram_gib": 64.0})
        datos = {"version_contrato": 1, "capacidades": ["chat"], "ligeras": ["chat"]}
        huella = puesta_en_marcha.planificar(["chat"], [], ["chat"])["huella"]
        otra = {**datos, "ligeras": [], "confirmacion": {"confirmado": True, "huella": huella}}
        with self.assertRaises(consentimiento.Rechazo):
            consentimiento.confirmar(otra)
        m = consentimiento.confirmar({**datos, "confirmacion": {"confirmado": True, "huella": huella}})
        self.assertEqual(m["modalidades"], {"chat": "chat-gemma-4-12b"})

    def test_la_orden_admite_la_version_ligera(self):
        base = ["plan", "--json", "--capacidades", "chat"]
        for cola, listas in (([], ([], [])), (["--ligeras", "chat"], ([], ["chat"])),
                             (["--rechazadas", "x,y", "--ligeras", "chat"], (["x", "y"], ["chat"]))):
            self.assertEqual(puesta_en_marcha._listas([*base, *cola]), [["chat"], *listas])
        for mala in (["--ligeras"], ["--ligeras", "chat", "--rechazadas", "x"], ["--otra", "x"]):
            self.assertIsNone(puesta_en_marcha._listas([*base, *mala]))
        self.assertEqual(puesta_en_marcha.despachar([*base, "--ligeras", "telepatia"])["error"]["codigo"], "entrada")

    def test_sin_sitio_se_dice_cuanto_hay_que_liberar(self):
        """El sitio que se deja libre también cuenta: con lo que falta liberado, cabe."""
        ocupa = self.con(16)["ocupa_bytes"]
        self.libre = ocupa + GB
        p = self.con(16)
        self.assertEqual((p["cabe"], p["motivo"], p["faltan_bytes"]), (False, "espacio", espacio.requerido_bytes(ocupa) - self.libre))
        self.libre += p["faltan_bytes"]
        p = self.con(16)
        self.assertEqual((p["cabe"], p["faltan_bytes"]), (True, 0))


if __name__ == "__main__":
    unittest.main()
