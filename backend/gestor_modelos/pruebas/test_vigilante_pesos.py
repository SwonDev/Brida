"""El vigilante cuida los archivos de los modelos: sospecha del que falla al cargar, los comprueba y los repara."""

from __future__ import annotations

import os
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import autopiloto, averias_motor, centro_salud, reparacion_pesos, trabajos
from gestor_modelos.pruebas import test_vigilante_almacenamiento as base
from gestor_modelos.pruebas import _parches_motores as parches_motores

IDENT = "propio/modelo"
CATALOGO = {IDENT: {"propio": True, "servicio": "ai.prueba", "puerto": 18999, "motor": "mlx", "ruta": "/no/existe"}}

ILEGIBLE = "safetensors_rust.SafetensorError: Error while deserializing header: MetadataIncompleteBuffer\n"


class VigilantePesosTests(unittest.TestCase):
    setUpClass = classmethod(base.VigilanteSinNvmeTests.setUpClass.__func__)

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="vigilante-pesos-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.addCleanup(mock.patch.stopall)
        for nombre in ("log", "notificar"):
            mock.patch.object(self.vg, nombre).start()
        self.vg._COLGADOS.clear()

    def _registro(self, texto: str) -> str:
        ruta = os.path.join(self.dir, "servicio.log")
        with open(ruta, "w", encoding="utf-8") as archivo:
            archivo.write(texto)
        return ruta

    def _caida(self, texto: str):
        """Una pasada con el modelo apagado que salió con error dejando ese registro."""
        self._registro(texto)
        with mock.patch.object(autopiloto, "sospechar") as sospechar:
            self._pasada({"avisos": {}}, servicio=(None, 1))
        return sospechar

    def _pasada(self, est: dict, *, servicio, salud=None) -> None:
        with mock.patch.object(self.vg.mc, "servidores", return_value=[]), \
                mock.patch.object(self.vg.mc, "log_de", return_value=os.path.join(self.dir, "servicio.log")), \
                mock.patch.object(self.vg.mc, "get", return_value=salud), \
                mock.patch.object(self.vg, "servicio_en_vuelo", return_value=True), \
                mock.patch.object(self.vg, "launchd", return_value=servicio):
            self.vg.vigilar_servicios(est, CATALOGO)

    def test_un_modelo_que_no_carga_por_un_archivo_ilegible_queda_bajo_sospecha(self):
        self._caida(ILEGIBLE).assert_called_once_with(IDENT)

    def test_un_servicio_en_marcha_que_no_pudo_leer_los_pesos_queda_bajo_sospecha_una_vez_por_error(self):
        for salud in ({"status": "ok"}, None):
            with self.subTest(salud=salud):
                est, dudosos = {"avisos": {}}, {}
                self._registro("Starting httpd at 127.0.0.1\n")

                def pasada(escrito: str = "", servicio=(4242, None), est=est, salud=salud) -> int:
                    with open(os.path.join(self.dir, "servicio.log"), "a", encoding="utf-8") as registro:
                        registro.write(escrito)
                    antes = sospechar.call_count
                    self._pasada(est, servicio=servicio, salud=salud)
                    return sospechar.call_count - antes

                with mock.patch.object(autopiloto, "sospechosos", lambda dudosos=dudosos: dudosos), \
                        mock.patch.object(autopiloto, "sospechar",
                                          side_effect=lambda ident, dudosos=dudosos: dudosos.update({ident: 0})) as sospechar:
                    self.assertEqual(pasada(), 0)
                    self.assertEqual(pasada(ILEGIBLE), 1)
                    self.assertEqual(pasada(), 0, "el mismo error no cuenta dos veces")
                    self.assertEqual(pasada(ILEGIBLE), 0, "ya está pendiente de comprobar")
                    dudosos.clear()   # comprobado
                    self.assertEqual(pasada("GET /health 200\n"), 0, "lo leído en otra pasada no vuelve a contar")
                    self.assertEqual(pasada(ILEGIBLE), 1)
                    dudosos.clear()
                    self.assertEqual(pasada(ILEGIBLE, servicio=(None, 0)), 1, "se apagó sin error antes de la pasada")

    def test_si_no_se_puede_anotar_la_sospecha_se_vigilan_todos_y_se_anota_en_la_siguiente(self):
        est = {"avisos": {}}
        self._registro(ILEGIBLE)
        otro = {"otro": {**CATALOGO[IDENT], "servicio": "ai.otra", "puerto": 18998}}
        with mock.patch.dict(CATALOGO, otro), mock.patch.object(autopiloto, "sospechosos", return_value={}), \
                mock.patch.object(autopiloto, "sospechar", side_effect=PermissionError(13, "Permission denied")) as sospechar:
            self._pasada(est, servicio=(4242, None))
            self.assertEqual([c.args[0] for c in sospechar.call_args_list], [IDENT, "otro"])
            sospechar.reset_mock(side_effect=True)
            self._pasada(est, servicio=(4242, None))
            self.assertEqual([c.args[0] for c in sospechar.call_args_list], [IDENT, "otro"], "el error no se pierde")
            self._pasada(est, servicio=(4242, None))
            self.assertEqual(sospechar.call_count, 2)

    def test_un_registro_recortado_se_sigue_leyendo(self):
        est = {"avisos": {}}
        self._registro("x" * 50_000)
        with mock.patch.object(autopiloto, "sospechar") as sospechar:
            self._pasada(est, servicio=(4242, None))
            self._registro(ILEGIBLE)
            self._pasada(est, servicio=(4242, None))
        sospechar.assert_called_once_with(IDENT)

    def test_otra_caida_no_levanta_sospecha_sobre_los_archivos(self):
        self._caida("Error: address already in use\n").assert_not_called()

    def test_la_pasada_revisa_los_archivos_y_conserva_su_turno(self):
        def revisar(est, *, reposo, cargados, **_):
            self.assertTrue(reposo)
            self.assertEqual(cargados, {"otro/cargado"})
            est["integridad_turno"] = 123.0

        est = {"avisos": {}}
        with mock.patch.object(self.vg, "motivo_no_reposo", return_value=""), \
                mock.patch.object(reparacion_pesos, "vigilar", side_effect=revisar):
            self.vg.vigilar_pesos(est, {"modelos": [{"id": "otro/cargado", "activo": True}, {"id": IDENT}]})
        self.assertEqual(est["integridad_turno"], 123.0)

    def test_un_disco_que_no_contesta_no_retiene_la_pasada(self):
        import threading
        suelta = threading.Event()
        self.addCleanup(suelta.set)
        est = {"avisos": {}}
        with mock.patch.object(self.vg, "PLAZO_PESOS_S", 0.1), \
                mock.patch.object(self.vg, "motivo_no_reposo", return_value=""), \
                mock.patch.object(reparacion_pesos, "vigilar", side_effect=lambda *_a, **_k: suelta.wait(30)):
            self.vg.vigilar_pesos(est, {"modelos": []})
        self.assertEqual(est, {"avisos": {}})

    def test_comprobar_archivos_en_reposo_no_cuenta_como_trabajo_en_curso(self):
        def trabajo(actor, accion):
            return {"estado": "en_curso", "meta": {"actor": actor, "pasos": [{"accion": accion}]}}

        casos = ((trabajo("vigilante", "verificar_hash"), 0), (trabajo("vigilante", "reparar_archivos"), 1),
                 (trabajo("app", "verificar_hash"), 1))
        for hecho, esperado in casos:
            with self.subTest(hecho["meta"]), mock.patch.object(trabajos, "listar", return_value=[hecho]), \
                    mock.patch.object(trabajos, "vivo", return_value=True):
                self.assertEqual(self.vg._trabajos_vivos(), esperado)

    def test_el_centro_de_salud_dice_que_un_modelo_esta_danado(self):
        from gestor_modelos.asistente_reparacion import id_instancia
        with mock.patch.object(autopiloto, "modelos_danados", return_value={IDENT}):
            [comprobacion] = self.vg._checks_modelos(centro_salud, CATALOGO, 1_800_000_000.0)
        self.assertEqual((comprobacion["id"], comprobacion["estado"], comprobacion["causa"]["codigo"],
                          comprobacion["reparable"]), ("modelos:integridad", "critico", "modelo_corrupto", True))
        self.assertIn({"tipo": "diagnostico", "valor": id_instancia("modelo_corrupto", IDENT)}, comprobacion["evidencias"])

    def test_el_centro_de_salud_nombra_el_modelo_del_estudio_y_el_motor_borrado_y_lleva_a_su_arreglo(self):
        voz = f"hf:org/voz@{'a' * 40}"
        with mock.patch.object(autopiloto, "modelos_danados", return_value={voz: []}), \
                mock.patch.object(autopiloto, "_del_estudio", return_value={voz: {"nombre": "Voz de prueba", "ruta": "/x"}}):
            [modelo] = self.vg._checks_modelos(centro_salud, {}, 1_800_000_000.0)
        self.assertEqual(modelo["evidencias"], [{"tipo": "modelo", "valor": "Voz de prueba"},
                                                {"tipo": "diagnostico", "valor": f"modelo_corrupto:hf:org-voz@{'a' * 40}"}])
        aviso = {"accion": "arreglar:dependencia_faltante:comfyui"}
        [motor] = self.vg._checks_motores(centro_salud, {}, {"avisos": {"motor:comfyui": aviso}})
        self.assertEqual((motor["estado"], motor["causa"]["codigo"], motor["reparable"]), ("critico", "motor_ausente", True))
        self.assertEqual(motor["evidencias"], [{"tipo": "motor", "valor": "ComfyUI"},
                                               {"tipo": "diagnostico", "valor": "dependencia_faltante:comfyui"},
                                               {"tipo": "usos", "valor": ",".join(averias_motor.usos("comfyui"))}])
        self.assertIn("imagen", averias_motor.usos("comfyui"))

    def test_mientras_se_reinstala_un_motor_el_centro_de_salud_lo_dice(self):
        [motor] = self.vg._checks_motores(centro_salud, CATALOGO, {"avisos": {}, "motores_reponiendo": ["comfyui"]})
        self.assertEqual((motor["estado"], motor["causa"]["codigo"], motor["reparable"]), ("aviso", "motor_reinstalando", False))
        self.assertEqual(motor["evidencias"], [{"tipo": "motor", "valor": "ComfyUI"}])

    def test_reinstalar_un_motor_no_tapa_la_averia_de_otro_ni_un_mac_que_solo_tiene_los_del_estudio(self):
        def causa(catalogo: dict, *avisos: str) -> str:
            est = {"avisos": {a: {"texto": "x"} for a in avisos}, "motores_reponiendo": ["comfyui"]}
            [motor] = self.vg._checks_motores(centro_salud, catalogo, est)
            return motor["causa"]["codigo"]
        self.assertEqual(causa(CATALOGO, f"colgado:{IDENT}"), "motor_colgado")
        self.assertEqual(causa(CATALOGO, f"caida:{IDENT}"), "motor_reinstalando")
        self.assertEqual(causa({}), "motor_reinstalando")

    def test_el_motor_de_un_modelo_de_chat_que_se_reinstala_consta_hasta_que_vuelve(self):
        def reponer(est, _ident, spec):
            self.vg._anotar_reponiendo(est, spec["motor"])
        catalogo = {IDENT: {**CATALOGO[IDENT], "binario": os.path.join(self.dir, "motor")}}
        est = {"avisos": {}, "motores_reponiendo": ["comfyui"]}
        with mock.patch.dict(CATALOGO, catalogo), mock.patch.object(self.vg, "reparar_o_avisar_binario", side_effect=reponer):
            for _ in range(2):
                self._pasada(est, servicio=(4242, None))
                self.assertEqual(est["motores_reponiendo"], ["comfyui", "mlx"])
            open(os.path.join(self.dir, "motor"), "w").close()
            self._pasada(est, servicio=(4242, None))
            self.assertEqual(est["motores_reponiendo"], ["comfyui"], "del otro responde quien vigila los del Estudio")
            est["motores_reponiendo"].append("mlx")
            with parches_motores.parchear_motores('registro', dict):
                self.vg.vigilar_motores(est, CATALOGO)
            self.assertEqual(est["motores_reponiendo"], ["mlx"])

    def test_si_el_disco_tarda_el_resultado_de_la_comprobacion_se_cuenta_en_la_siguiente(self):
        import threading
        suelta, pedida = threading.Event(), {"voz": {"nombre": "Voz", "modelos": {"voz": self.dir}, "ts": 1.0}}
        self.addCleanup(suelta.set)
        pedidas, est, real = dict(pedida), {"avisos": {}}, reparacion_pesos._contar_lo_encontrado
        terminado = threading.Event()

        def tarde(copia, avisar):
            real(copia, avisar)
            terminado.set()
            suelta.wait(30)
        nada = {"_atender_danados": mock.DEFAULT, "_comprobar": mock.DEFAULT}
        with mock.patch.object(self.vg, "motivo_no_reposo", return_value=""), \
                mock.patch.multiple(reparacion_pesos, veredicto=lambda *_a, **_k: "archivos_bien", **nada), \
                mock.patch.object(autopiloto, "trabajo_de_pesos", return_value=None), \
                mock.patch.object(autopiloto, "comprobaciones_pedidas", lambda: dict(pedidas)), \
                mock.patch.object(autopiloto, "olvidar_comprobacion", pedidas.pop):
            with mock.patch.object(self.vg, "PLAZO_PESOS_S", 0.2), \
                    mock.patch.object(reparacion_pesos, "_contar_lo_encontrado", tarde):
                self.vg.vigilar_pesos(est, {"modelos": []})
            self.assertTrue(terminado.wait(10))
            self.assertEqual((est["avisos"], pedidas), ({}, pedida), "lo que no llegó a tiempo no consta")
            suelta.set()
            self.vg._COLGADOS["revisar_pesos"].join(10)
            self.vg.vigilar_pesos(est, {"modelos": []})
            self.assertIn("están bien", est["avisos"][reparacion_pesos.AVISO_RESULTADO + "voz"]["texto"])
            est["avisos"].clear()   # la persona lo ha leído
            self.vg.vigilar_pesos(est, {"modelos": []})
        self.assertEqual((est["avisos"], pedidas, est["comprobaciones_contadas"]), ({}, {}, {}), "se cuenta una vez")


if __name__ == "__main__":
    unittest.main()
