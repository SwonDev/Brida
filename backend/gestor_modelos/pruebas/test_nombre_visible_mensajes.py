"""Los mensajes que ve el usuario nombran el almacenamiento de datos real, nunca el nombre antiguo del volumen."""

from __future__ import annotations

import contextlib
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import almacenamiento_config, avisos, identidad, idioma, pruebas_pesadas, rutas, voz_servicio  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

CON_TRONCAL = {"version": 1, "troncal": {"nombre": "DatosPrueba", "ruta": "/Volumes/DatosPrueba", "uuid": "x"}}


@contextlib.contextmanager
def _config(config: dict, nvme: str):
    with (
        mock.patch.object(almacenamiento_config, "cargar", return_value=config),
        mock.patch.object(rutas, "NVME", nvme),
    ):
        yield


def _con_troncal():
    return _config(CON_TRONCAL, "/Volumes/DatosPrueba/AI")


@contextlib.contextmanager
def _sin_troncal():
    """Hubo un disco elegido, sin nombre, y ahora no está."""
    with _config({}, f"/Volumes/{rutas.NVME_NO_MONTADO}/AI"), mock.patch.object(rutas, "RAICES_CONFIG", __file__):
        yield


class TestNombreVisibleEnMensajes(unittest.TestCase):
    def test_volumen_desconectado_con_troncal(self):
        with _con_troncal():
            motivo = pruebas_pesadas.ventana({}, montado=False)["motivo"]
        self.assertEqual(motivo, "DatosPrueba no está conectado")

    def test_volumen_desconectado_sin_troncal_usa_la_forma_generica(self):
        with _sin_troncal():
            motivo = pruebas_pesadas.ventana({}, montado=False)["motivo"]
        self.assertEqual(motivo, "El almacenamiento de datos no está conectado")
        self.assertNotIn("DiscoTrabajo", motivo)

    def test_quien_no_ha_elegido_disco_no_tiene_ninguno_desconectado(self):
        with _config({}, f"/Volumes/{rutas.NVME_NO_MONTADO}/AI"), mock.patch.object(rutas, "RAICES_CONFIG", "/no/existe"), \
                mock.patch.object(rutas, "cargar", return_value={}):
            self.assertEqual(almacenamiento_config.aviso_sin_almacen(), "Aún no has elegido dónde guardar los modelos")

    def test_contracciones_en_voz_servicio_y_motores(self):
        from gestor_modelos import migracion, motores

        @contextlib.contextmanager
        def ocupado(_espera_s):
            yield False

        with mock.patch.object(migracion, "cerrojo_de_arranque", ocupado):
            with _con_troncal():
                error = voz_servicio._con_cerrojo(lambda: {})["error"]["mensaje"]
                self.assertEqual(error, "se está moviendo mlx-audio a DatosPrueba; inténtalo cuando termine")
            with _sin_troncal():
                error = voz_servicio._con_cerrojo(lambda: {})["error"]["mensaje"]
                self.assertEqual(
                    error, "se está moviendo mlx-audio al almacenamiento de datos; inténtalo cuando termine"
                )
        # El destino se fija dentro del volumen: la guarda pregunta por el destino real y un runtime dedicado en
        # el disco del Mac sí se instala aunque el volumen esté caído.
        identidad_externa = {"tipo": "externo", "confianza": "verificada", "punto": "/Volumes/DatosPrueba",
                             "volumen": "DatosPrueba", "declarado": True, "motivo": None}
        with (
            parches_motores.parchear(motores, "registro", return_value={"x": {"gestion": "registro"}}),
            parches_motores.parchear(motores, "en_nvme", return_value=True),
            parches_motores.parchear(motores, "carpeta", side_effect=lambda ident: os.path.join(rutas.NVME, ident)),
            parches_motores.parchear(motores, "nvme_montado", return_value=False),
            # Esta prueba mide el nombre visible del volumen; el rechazo de red tiene sus propias pruebas.
            mock.patch("gestor_modelos.almacenamiento_config.identidad_raiz", return_value=identidad_externa),
        ):
            with _con_troncal(), self.assertRaises(motores.SinMotor) as e:
                motores._raiz_fase("x")
            self.assertTrue(str(e.exception).startswith("DatosPrueba no está conectado: "), str(e.exception))
            with _sin_troncal(), self.assertRaises(motores.SinMotor) as e:
                motores._raiz_fase("x")
            self.assertTrue(
                str(e.exception).startswith("El almacenamiento de datos no está conectado: "), str(e.exception)
            )

    def test_el_clasificador_de_avisos_reconoce_el_texto_nuevo(self):
        with _con_troncal():
            texto = pruebas_pesadas.ventana({}, montado=False)["motivo"]
            self.assertTrue(avisos.es_causa_de_entorno(texto))
        with _sin_troncal():
            texto = pruebas_pesadas.ventana({}, montado=False)["motivo"]
            self.assertTrue(avisos.es_causa_de_entorno(texto))
        ya_guardado = f"{identidad.anterior('almacenamiento')} no está montado"
        self.assertTrue(avisos.es_causa_de_entorno(ya_guardado.upper()))
        self.assertFalse(avisos.es_causa_de_entorno("el worker del motor murió por OOM"))


class TestAlmacenEnEsteMac(unittest.TestCase):
    """Con el almacén en el disco del Mac no hay ningún disco que conectar: falta su carpeta."""

    TEXTOS = {
        "es": "No encuentro la carpeta de modelos en este Mac",
        "en": "The models folder is missing on this Mac",
        "zh-Hans": "在这台 Mac 上找不到模型文件夹",
    }

    def _este_mac(self, casa: str):
        config = {"version": 1, "troncal": {"nombre": "Macintosh HD", "ruta": "/", "uuid": "x"}}
        return _config(config, os.path.join(casa, "Brida", "AI"))

    def test_dice_que_falta_la_carpeta_en_los_tres_idiomas(self):
        with tempfile.TemporaryDirectory() as casa, self._este_mac(casa):
            for codigo, esperado in self.TEXTOS.items():
                with self.subTest(codigo), mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}):
                    motivo = pruebas_pesadas.ventana({}, montado=False)["motivo"]
                    self.assertEqual(motivo, esperado)
                    self.assertTrue(avisos.es_causa_de_entorno(motivo))
                # El aviso pudo guardarse con otro idioma.
                self.assertTrue(avisos.es_causa_de_entorno(esperado))

    def test_sin_troncal_una_biblioteca_de_este_mac_lleva_el_nombre_del_disco(self):
        disco = almacenamiento_config.nombre_del_disco_del_mac()
        with tempfile.TemporaryDirectory() as casa, mock.patch.dict(os.environ, {"HOME": casa}):
            for propia in (os.path.join(casa, "Brida", "AI"), "/Users/Shared/AI"):
                with self.subTest(propia), _config({}, propia):
                    self.assertEqual(almacenamiento_config.nombre_visible("de"), f"de {disco}")
            with _config({}, "/Volumes/DatosPrueba/AI"):
                self.assertEqual(almacenamiento_config.nombre_visible("de"), "del almacenamiento de datos")

    def test_descargar_no_pide_montar_ningun_volumen(self):
        with tempfile.TemporaryDirectory() as casa, self._este_mac(casa), self.assertRaises(rutas.SinNvme) as e:
            rutas.exigir_nvme(ignorar_estado_partido=True)
        self.assertIn(self.TEXTOS["es"], str(e.exception))
        self.assertTrue(str(e.exception).endswith("Elige otra en Almacenamiento y pulsa Reintentar."), str(e.exception))

    def test_un_enlace_a_un_disco_externo_si_pide_conectarlo(self):
        with tempfile.TemporaryDirectory() as casa:
            enlace = os.path.join(casa, "AI")
            os.symlink("/Volumes/DatosPrueba/AI", enlace)
            with _config(CON_TRONCAL, enlace):
                self.assertEqual(almacenamiento_config.aviso_sin_almacen(), "DatosPrueba no está conectado")

    def test_con_un_disco_externo_se_traduce_y_conserva_el_nombre(self):
        esperados = {"es": "DatosPrueba no está conectado", "en": "DatosPrueba isn’t connected",
                     "zh-Hans": "DatosPrueba未连接"}
        self.assertEqual(set(esperados), set(idioma.IDIOMAS))
        with _con_troncal():
            for codigo, esperado in esperados.items():
                with self.subTest(codigo), mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}):
                    self.assertEqual(almacenamiento_config.aviso_sin_almacen(), esperado)

    def test_los_motores_en_otro_disco_se_avisan_con_el_nombre_de_ese_disco(self):
        esperados = {"es": "DiscoViejo no está conectado", "en": "DiscoViejo isn’t connected",
                     "zh-Hans": "DiscoViejo未连接"}
        motores = "/Volumes/DiscoViejo/AI/runtimes"
        with (tempfile.TemporaryDirectory() as casa, self._este_mac(casa),
              mock.patch.object(rutas, "RUNTIMES", motores)):
            for codigo, esperado in esperados.items():
                with self.subTest(codigo), mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}):
                    self.assertEqual(almacenamiento_config.aviso_sin_almacen(motores), esperado)
                self.assertTrue(avisos.es_causa_de_entorno(esperado))


class TestNombreVisibleEnMensajesBackend(unittest.TestCase):
    """Los mensajes de la fila nombran el almacenamiento real, no el nombre antiguo."""

    def test_generaciones_papelera(self):
        from gestor_modelos import generaciones

        with tempfile.TemporaryDirectory() as fuera, tempfile.TemporaryDirectory() as raiz:
            with mock.patch.object(generaciones, "_raiz_papelera", lambda: raiz):
                with _sin_troncal():
                    _, generico = generaciones._en_papelera({"papelera": fuera})
                with _con_troncal():
                    _, troncal = generaciones._en_papelera({"papelera": fuera})
        self.assertEqual(generico, "no está en la papelera del almacenamiento de datos")
        self.assertEqual(troncal, "no está en la papelera de DatosPrueba")

    def test_operaciones_reversible_migracion(self):
        from gestor_modelos import motores, operaciones

        t = {
            "id": "job1",
            "estado": "completado",
            "meta": {"modo": "migrar", "origenes_conservados": ["falso"], "huella": "h"},
        }
        with parches_motores.parchear(motores, "en_nvme", return_value=True):
            with _sin_troncal():
                generico = operaciones._reversible_migracion(t)["descripcion"]
            with _con_troncal():
                troncal = operaciones._reversible_migracion(t)["descripcion"]
        self.assertEqual(
            generico,
            "la ubicación vuelve a ~/AI/runtimes y la copia en el almacenamiento de datos se conserva como .revertido",
        )
        self.assertEqual(
            troncal, "la ubicación vuelve a ~/AI/runtimes y la copia en DatosPrueba se conserva como .revertido"
        )

    def test_adaptador_mistral_rutas_y_variante(self):
        from gestor_modelos import adaptador_mistral_embed as ad

        rm = mock.Mock()
        rm.HF_HUB, rm.NVME, rm.NVME_PRUEBAS, rm.PRUEBA = "/no-existe-hf", "/no-existe-nvme", "/no-existe-pruebas", None
        with _sin_troncal(), self.assertRaises(ValueError) as e:
            ad._validar_sandbox("/etc", rm)
        self.assertEqual(
            str(e.exception),
            "el sandbox de Mistral Multimodal Embed debe vivir bajo el almacenamiento de datos o GESTOR_PRUEBA",
        )
        with _con_troncal(), self.assertRaises(ValueError) as e:
            ad._validar_sandbox("/etc", rm)
        self.assertEqual(
            str(e.exception), "el sandbox de Mistral Multimodal Embed debe vivir bajo DatosPrueba o GESTOR_PRUEBA"
        )
        with _sin_troncal(), self.assertRaises(ValueError) as e:
            ad._validar_modelo("https://ejemplo/pesos", rm)
        self.assertEqual(
            str(e.exception), "los pesos deben ser una carpeta local en el almacenamiento de datos, nunca una URL"
        )
        with tempfile.TemporaryDirectory() as pesos:
            with _con_troncal(), self.assertRaises(ValueError) as e:
                ad._validar_modelo(pesos, rm)
        self.assertEqual(
            str(e.exception), "los pesos de Mistral Multimodal Embed deben estar bajo DatosPrueba o GESTOR_PRUEBA"
        )
        with mock.patch.object(ad, "snapshot_local", side_effect=lambda v, **kw: v == "bf16"):
            with _sin_troncal():
                variante, motivo = ad.elegir_variante(
                    disponible_gib=20.0, presion=0, exigir_local=True, medir_sistema=False
                )
            self.assertIsNone(variante)
            self.assertEqual(
                motivo,
                "No hay suficiente memoria libre para el modo de máxima precisión "
                "(20.0 GB libres) y falta la versión ligera en el almacenamiento de datos.",
            )
            with _con_troncal():
                variante, motivo = ad.elegir_variante(
                    disponible_gib=20.0, presion=0, exigir_local=True, medir_sistema=False
                )
            self.assertEqual(
                motivo,
                "No hay suficiente memoria libre para el modo de máxima precisión "
                "(20.0 GB libres) y falta la versión ligera en DatosPrueba.",
            )

    def test_motor_mflux_sonda_sin_sitio(self):
        from gestor_modelos import motor_mflux

        with mock.patch.object(motor_mflux, "_entorno_sonda", side_effect=OSError("sin espacio")):
            with _sin_troncal():
                generico = motor_mflux._sondar("/bin/false")["motivo"]
            with _con_troncal():
                troncal = motor_mflux._sondar("/bin/false")["motivo"]
        self.assertEqual(generico, "no hay sitio para la sonda en el almacenamiento de datos (OSError)")
        self.assertEqual(troncal, "no hay sitio para la sonda en DatosPrueba (OSError)")

    def test_haru_referencia_fuera_de_generaciones(self):
        from gestor_modelos import generar, haru_servicio

        datos = {"version_contrato": 1, "referencia": "/etc/hosts", "consentimiento": "propia"}
        with _sin_troncal(), self.assertRaises(generar.ErrorEntrada) as e:
            haru_servicio._validar(datos)
        self.assertEqual(
            str(e.exception),
            "referencia: WAV, FLAC o MP3 de hasta 67,1 MB bajo AI/generaciones del almacenamiento de datos",
        )
        with _con_troncal(), self.assertRaises(generar.ErrorEntrada) as e:
            haru_servicio._validar(datos)
        self.assertEqual(
            str(e.exception), "referencia: WAV, FLAC o MP3 de hasta 67,1 MB bajo AI/generaciones de DatosPrueba"
        )

    def test_conversion_origen_fuera_de_la_raiz(self):
        from gestor_modelos import conversion_modelos as cv

        datos = {"version_contrato": cv.VERSION_CONTRATO, "origen": "/etc/hosts"}
        with _sin_troncal():
            generico = cv.planificar(datos)["error"]["mensaje"]
        with _con_troncal():
            troncal = cv.planificar(datos)["error"]["mensaje"]
        self.assertEqual(generico, "El origen no existe o está fuera de la raíz de modelos del almacenamiento de datos")
        self.assertEqual(troncal, "El origen no existe o está fuera de la raíz de modelos de DatosPrueba")

    def test_migracion_prompt_de_prueba_funcional(self):
        from gestor_modelos import generar, migracion

        recs = [{"motor": "mlx-audio", "familia": "qwen3_tts_custom",
                 "id": "Qwen3-TTS-12Hz-1.7B-Base", "revision": "r1",
                 "plantillas": ["qwen3tts-tts@v1"]}]
        with mock.patch.object(generar, "recursos", return_value=recs):
            with _sin_troncal():
                generico = migracion._peticion_funcional("mlx-audio")["prompt"]
            with _con_troncal():
                troncal = migracion._peticion_funcional("mlx-audio")["prompt"]
        self.assertEqual(generico, "Prueba del gestor tras mover el motor al almacenamiento de datos.")
        self.assertEqual(troncal, "Prueba del gestor tras mover el motor a DatosPrueba.")

    def test_artefactos_pesos_mistral_no_descargados(self):
        from gestor_modelos import adaptador_mistral_embed, artefactos_busqueda

        with (
            mock.patch.object(adaptador_mistral_embed, "elegir_variante", return_value=(None, None)),
            mock.patch.object(adaptador_mistral_embed, "snapshot_local", return_value=None),
        ):
            with _sin_troncal():
                generico = artefactos_busqueda._modelos_disponibles_resumen()[1]["motivo"]
            with _con_troncal():
                troncal = artefactos_busqueda._modelos_disponibles_resumen()[1]["motivo"]
        self.assertEqual(generico, "pesos de Mistral Multimodal Embed no descargados en el almacenamiento de datos")
        self.assertEqual(troncal, "pesos de Mistral Multimodal Embed no descargados en DatosPrueba")

    def test_aceleracion_disco_por_encima_del_85(self):
        from gestor_modelos import aceleracion_applesilicon as aa

        with tempfile.TemporaryDirectory() as raiz:
            principal = os.path.join(raiz, "principal")
            with open(principal, "wb") as f:
                f.write(b"x")
            with (
                mock.patch.object(aa, "_principal", lambda r: principal),
                mock.patch.object(aa, "_nodo_instalado", lambda *a: False),
                mock.patch.object(aa, "_comprobar_runtime_libre", lambda r: None),
                mock.patch.object(aa, "_disco_lleno", lambda r: (True, "86 %")),
            ):
                with _sin_troncal(), self.assertRaises(aa.ErrorAceleracion) as e:
                    aa._comprobar_puede_activar(raiz)
                generico = str(e.exception)
                with _con_troncal(), self.assertRaises(aa.ErrorAceleracion) as e:
                    aa._comprobar_puede_activar(raiz)
                troncal = str(e.exception)
        self.assertEqual(
            generico, "El almacenamiento de datos está por encima del 85 %; libera espacio antes de instalar."
        )
        self.assertEqual(troncal, "DatosPrueba está por encima del 85 %; libera espacio antes de instalar.")

    def test_descripcion_modelo_volumen_no_disponible(self):
        from gestor_modelos import descripcion_modelo, rutas

        entrada = {
            "operacion": "describir_modelo",
            "id": "m1",
            "nombre": "Modelo",
            "tarjeta": {"descripcion": "un modelo de prueba"},
        }
        with mock.patch.object(rutas, "exigir_nvme", side_effect=OSError("no montado")):
            with _sin_troncal():
                generico = descripcion_modelo.operar(entrada)["mensaje"]
            with _con_troncal():
                troncal = descripcion_modelo.operar(entrada)["mensaje"]
        self.assertEqual(generico, "El almacenamiento de datos no está disponible; no se ha guardado la ficha.")
        self.assertEqual(troncal, "DatosPrueba no está disponible; no se ha guardado la ficha.")

    def test_vlm_servicio_pesos_fuera(self):
        from gestor_modelos import generar, motores, vlm_servicio

        datos = {"version_contrato": 1, "modelo": "inkling-2-mini"}
        with (
            mock.patch.object(generar, "en_uso", return_value=[]),
            parches_motores.parchear(motores, "binario", return_value="/bin/sh"),
            mock.patch.object(vlm_servicio, "_snapshot", return_value=None),
        ):
            with _sin_troncal():
                generico = vlm_servicio.iniciar(datos)["error"]["mensaje"]
            with _con_troncal():
                troncal = vlm_servicio.iniciar(datos)["error"]["mensaje"]
        self.assertEqual(generico, "los pesos de inkling-2-mini no están en el almacenamiento de datos")
        self.assertEqual(troncal, "los pesos de inkling-2-mini no están en DatosPrueba")

    def test_nombre_del_punto_de_montaje(self):
        self.assertEqual(almacenamiento_config._nombre_del_punto("/Volumes/DatosPrueba"), "DatosPrueba")
        self.assertIsNone(almacenamiento_config._nombre_del_punto("/"))


if __name__ == "__main__":
    unittest.main()
