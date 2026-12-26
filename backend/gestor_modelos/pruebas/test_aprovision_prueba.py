"""La primera prueba de cada capacidad usa el modelo exacto que se instaló, por el mismo camino que el Estudio.

Sin motores ni red: se dobla solo el proceso que genera; la receta la valida `generar` como cualquier otra."""

from __future__ import annotations

import json
import os
import shutil
import tempfile
import time
import unittest
from unittest import mock

from gestor_modelos import aprovision_consentimiento as consentimiento, aprovision_ejecutor as ejecutor
from gestor_modelos import aprovision_plan as plan, aprovision_prueba as prueba, autoaprovision_catalogo as catalogo
from gestor_modelos import artefactos_busqueda, busqueda_semantica, descargas, embeddings_servicio, generar, generar_trabajos, hardware
from gestor_modelos import hf, medidas, memoria, motores, pesos_locales, procesos, prueba_vision, rutas, trabajos
from gestor_modelos.pruebas import _parches_motores as parches_motores

WAV = b"RIFF\x00\x00\x00\x00WAVE" + bytes(2000)


def _cabecera_safetensors(tam: int) -> bytes:
    """Cabecera de un safetensors que ocupa exactamente `tam` bytes y declara un único tensor de relleno."""
    relleno = max(0, tam - 128)
    for _ in range(8):
        datos = json.dumps({"peso": {"dtype": "U8", "shape": [relleno], "data_offsets": [0, relleno]}},
                           separators=(",", ":")).encode("utf-8")
        ajuste = tam - 8 - len(datos)
        if ajuste == relleno:
            return len(datos).to_bytes(8, "little") + datos
        relleno = ajuste
    raise AssertionError(f"no se puede ajustar una cabecera safetensors a {tam} bytes")


def setUpModule():
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA apuntando a una carpeta de pruebas")


class _Base(unittest.TestCase):
    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="primera-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, ignore_errors=True)
        for nombre, sub in (("NVME", ""), ("HF_HUB", "hub"), ("IMAGEN", "imagen"), ("GENERACIONES", "generaciones")):
            os.makedirs(os.path.join(self.raiz, sub), exist_ok=True)
            self.doblar(rutas, nombre, os.path.join(self.raiz, sub).rstrip("/"))
        self.doblar(motores, "binario", lambda *a, **k: "/x/motor")
        self.doblar(prueba, "SONDEO_S", 0)
        self.lanzados = []
        self.doblar(generar, "_lanzar", self._lanzar)
        self.doblar(generar_trabajos, "_lanzar", self._lanzar)
        self.fin = {"estado": "completado", "error": None}

    def doblar(self, objeto, nombre, valor):
        parche = parches_motores.parchear(objeto, nombre, valor)
        parche.start()
        self.addCleanup(parche.stop)
        return valor

    def _lanzar(self, jid):
        """Lo que haría el proceso del Estudio: leer la receta y dejar una salida."""
        meta = trabajos.leer(jid)["meta"]
        self.lanzados.append(meta["receta"])
        ruta = os.path.join(meta["carpeta"], "salida.txt" if meta["receta"]["modo"] == "stt" else "salida.png")
        with open(ruta, "wb") as f:
            f.write("Hola, qué tal".encode() if ruta.endswith(".txt") else b"\x89PNG\r\n\x1a\n" + bytes(50))
        meta["salidas"] = [{"ruta": ruta}] if self.fin["estado"] == "completado" else []
        meta["error"] = self.fin["error"]
        trabajos.actualizar(jid, estado=self.fin["estado"], meta=meta)

    def poner(self, c):
        """Los archivos del candidato en la caché, con su tamaño y su nombre de blob y una cabecera safetensors válida
        (el Estudio no ofrece pesos dañados)."""
        for pieza in catalogo.piezas(c):
            carpeta = hf._carpeta_repo(rutas.HF_HUB, pieza["fuente"]["repo"])
            for a in pieza["archivos"]:
                blob = os.path.join(carpeta, "blobs", pesos_locales._huella(a))
                enlace = os.path.join(carpeta, "snapshots", pieza["fuente"]["revision"], a["ruta"])
                for ruta in (blob, enlace):
                    os.makedirs(os.path.dirname(ruta), exist_ok=True)
                with open(blob, "wb") as f:
                    f.truncate(a["bytes"])
                    f.write(_cabecera_safetensors(a["bytes"]))
                if not os.path.lexists(enlace):
                    os.symlink(blob, enlace)


class TestEstudio(_Base):
    def test_comfyui_encuentra_todas_las_piezas_del_modelo_instalado(self):
        for ident, capacidad in (("imagen-krea2-turbo", "imagen"), ("video-wan22-5b", "video"),
                                 ("musica-ace-step-15", "musica")):
            with self.subTest(ident):
                c = catalogo.candidato(ident)
                self.poner(c)
                self.assertFalse(plan.modelo_listo(c))   # descargado, pero ComfyUI aún no lo ve
                ejecutor._enlazar_comfyui(c)
                self.assertTrue(plan.modelo_listo(c))

                r = prueba.probar(capacidad, c)

                receta = self.lanzados[-1]
                self.assertTrue(os.path.isfile(r["ruta"]))
                self.assertIn(receta["modelo"]["sha256"], {a["sha256"] for a in c["archivos"]})
                self.assertEqual(receta["plantilla"]["id"], c["prueba"]["plantilla"])
                for clave, valor in c["prueba"]["parametros"].items():
                    self.assertEqual(receta["parametros"][clave], valor)

    def test_el_3d_usa_a_alguien_creado_aqui_y_sin_imagen_espera_una_foto(self):
        tres_d, imagen = catalogo.candidato("3d-idol"), catalogo.candidato("imagen-krea2-turbo")
        for c in (tres_d, imagen):
            self.poner(c)
            ejecutor._enlazar_comfyui(c)
        self.doblar(consentimiento, "leer", lambda: {"modalidades": {"3d": tres_d["id"]}, "salidas": {}})
        self.assertIsNone(prueba.probar("3d", tres_d))
        self.assertEqual(self.lanzados, [])

        self.doblar(consentimiento, "leer", lambda: {"modalidades": {"imagen": imagen["id"]}, "salidas": {"imagen": {}}})
        prueba.probar("3d", tres_d)
        self.assertEqual([r["tipo"] for r in self.lanzados], ["imagen", "3d"])

    def test_clonar_no_se_prueba_sin_la_voz_y_el_permiso_de_la_persona(self):
        self.assertIsNone(prueba.probar("clonacion", catalogo.candidato("clonacion-qwen3-4bit")))
        self.assertEqual(self.lanzados, [])

    def _transcribir(self, salidas):
        self.doblar(consentimiento, "leer", lambda: {"modalidades": {}, "salidas": salidas})
        self.doblar(prueba, "_receta", lambda c: (generar.plantillas()[("cohere-stt", 1)], {"id": "x", "revision": "y"}))
        self.iniciar = self.doblar(generar, "iniciar", mock.Mock(side_effect=self._terminada))
        return prueba.probar("stt", catalogo.candidato("stt-cohere-transcribe"))

    def _terminada(self, datos):
        ruta = os.path.join(self.raiz, "transcripcion.txt")
        with open(ruta, "w", encoding="utf-8") as f:
            f.write("Hola, qué tal\n")
        return {"estado": "completado", "job_id": "j", "salidas": [{"ruta": ruta}]}

    def test_transcribe_la_voz_que_acaba_de_crear(self):
        voz = os.path.join(rutas.GENERACIONES, "voz.wav")
        with open(voz, "wb") as f:
            f.write(WAV)
        r = self._transcribir({"tts": {"ruta": voz, "prompt": "Hola"}})
        self.assertEqual((r["tipo"], r["texto"], r["prompt"]), ("texto", "Hola, qué tal", "Hola"))
        self.assertEqual(self.iniciar.call_args.args[0]["entradas"], [{"rol": "audio", "ruta": voz}])

    def test_sin_voz_creada_transcribe_una_del_sistema(self):
        def decir(orden, **k):
            if "-v" in orden:   # esa voz no está en este Mac
                return mock.Mock(returncode=1)
            with open(orden[orden.index("-o") + 1], "wb") as f:
                f.write(WAV)
            return mock.Mock(returncode=0)
        self.doblar(prueba.subprocess, "run", decir)
        self._transcribir({})
        [entrada] = self.iniciar.call_args.args[0]["entradas"]
        self.assertTrue(entrada["ruta"].startswith(rutas.GENERACIONES))

    def test_un_fallo_del_estudio_llega_con_su_causa(self):
        c = catalogo.candidato("musica-ace-step-15")
        self.poner(c)
        ejecutor._enlazar_comfyui(c)
        self.fin = {"estado": "fallido", "error": {"codigo": "motor", "mensaje": "no arrancó"}}
        with self.assertRaises(prueba.NoSupera) as e:
            prueba.probar("musica", c)
        self.assertEqual((e.exception.codigo, str(e.exception)), ("prueba", "no arrancó"))

    def test_cancelar_a_mitad_para_la_generacion(self):
        self.doblar(prueba, "_receta", lambda c: (generar.plantillas()[("krea2-txt2img", 1)], {}))
        self.doblar(generar, "iniciar", lambda datos: {"estado": "ejecutando", "job_id": "j1"})
        cancelar = self.doblar(generar, "cancelar", mock.Mock())
        with self.assertRaises(ejecutor.Cancelada):
            prueba.probar("imagen", catalogo.candidato("imagen-krea2-turbo"), mock.Mock(side_effect=ejecutor.Cancelada))
        cancelar.assert_called_once_with("j1")

    def _esperando(self, causa, hace):
        """Una generación que lleva `hace` segundos en la cola del Estudio y, después, termina."""
        self.doblar(prueba, "_receta", lambda c: (generar.plantillas()[("krea2-txt2img", 1)], {}))
        self.doblar(generar, "iniciar", lambda datos: {
            "estado": "ejecutando", "job_id": "j1", "espera": {
                "causa": causa, "motivo": "poca memoria", "desde": time.time() - hace, "necesita_gib": 12.3, "libre_gib": 7.5}})
        self.doblar(generar, "estado", lambda jid: {"estado": "completado", "job_id": jid, "salidas": [{"ruta": "/x.png"}]})
        return self.doblar(generar, "cancelar", mock.Mock())

    def test_si_la_memoria_no_se_libera_se_dice_cuanta_falta_y_no_se_queda_en_cola(self):
        cancelar = self._esperando("memoria", prueba.ESPERA_MEMORIA_S + 1)
        with self.assertRaises(prueba.NoSupera) as e:
            prueba.probar("imagen", catalogo.candidato("imagen-krea2-turbo"))
        self.assertEqual((e.exception.codigo, e.exception.datos), ("memoria", {"necesita_gib": 12.3, "hay_gib": 7.5}))
        cancelar.assert_called_once_with("j1")

    def test_esperar_al_motor_o_un_momento_a_la_memoria_no_es_un_fallo(self):
        for causa, hace in (("motor", 500), ("memoria", 1)):
            with self.subTest(causa):
                cancelar = self._esperando(causa, hace)
                self.assertEqual(prueba.probar("imagen", catalogo.candidato("imagen-krea2-turbo"))["ruta"], "/x.png")
                cancelar.assert_not_called()


class TestChatYDocumentos(_Base):
    def test_el_chat_responde_a_una_pregunta_y_se_aplaza_si_el_mac_esta_ocupado(self):
        c = catalogo.candidato("chat-gemma-4-e4b")
        self.doblar(prueba, "_identificador_chat", lambda c: "gemma")
        servidor = self.doblar(medidas, "_Servidor", mock.MagicMock())
        self.doblar(medidas, "_pedir", lambda srv, *a: {"texto": " Soy tu asistente. "})
        self.assertEqual(prueba.probar("chat", c)["texto"], "Soy tu asistente.")
        servidor.assert_called_once_with("gemma", "rapid-mlx")

        servidor.return_value.__enter__.side_effect = medidas.Aplazada("hay modelos respondiendo")
        with self.assertRaises(prueba.NoSupera) as e:
            prueba.probar("chat", c)
        self.assertEqual(e.exception.codigo, "aplazada")

        # 11 GiB de pesos en un Mac de 16 GB: el techo son 13 y los programas abiertos ya ocupan 6.
        self.doblar(memoria, "catalogo", lambda: {"gemma": {"pesos_gib": 11.0, "kv_kib_por_token": 0.0, "contexto": 32768}})
        self.doblar(hardware, "perfil", lambda *a: hardware._construir(16, {}))
        self.doblar(procesos, "wired_gib", lambda: 6.0)
        with self.assertRaises(prueba.NoSupera) as e:
            prueba.probar("chat", c)
        self.assertEqual((e.exception.codigo, e.exception.datos["hay_gib"]), ("memoria", 7.0))
        self.assertGreaterEqual(e.exception.datos["necesita_gib"], 11.0)

    def test_ver_imagenes_exige_reconocer_el_dibujo_y_no_solo_contestar(self):
        c = catalogo.candidato("chat-gemma-4-e4b")
        self.doblar(prueba, "_identificador_chat", lambda c: "gemma")
        servidor = self.doblar(medidas, "_Servidor", mock.MagicMock()).return_value.__enter__.return_value
        servidor.configure_mock(ident="gemma", motor="rapid-mlx", modelo="gemma", puerto=8890)
        ve, fija = ["rojo", "círculo", "3"], ["Rojo.", "Rojo.", "Rojo."]
        for respuestas, supera in ((ve, True), (fija, False)):
            self.doblar(prueba_vision, "_pregunta", mock.Mock(side_effect=[(r, True) for r in respuestas]))
            with self.subTest(respuestas):
                if supera:
                    self.assertIn("3", prueba.probar("vlm", c)["texto"])
                else:
                    with self.assertRaises(prueba.NoSupera) as e:
                        prueba.probar("vlm", c)
                    self.assertEqual(e.exception.codigo, "prueba")

    def test_el_chat_publica_el_catalogo_si_el_modelo_recien_instalado_no_figura(self):
        c = catalogo.candidato("chat-gemma-4-e4b")
        self.doblar(descargas, "_ya_dado_de_alta", lambda repo, revision: "gemma")
        ejecutar = self.doblar(prueba.subprocess, "run", mock.Mock())
        publicado = self.doblar(prueba.util, "leer_json", mock.Mock(return_value=None))
        self.assertEqual(prueba._identificador_chat(c), "gemma")
        self.assertEqual(ejecutar.call_args.args[0], [rutas.orden_propia("mcode-catalogo")])
        publicado.return_value = {"gemma": {}}
        prueba._identificador_chat(c)
        ejecutar.assert_called_once()

    def test_los_documentos_arrancan_su_servicio_al_usarlo(self):
        lanzadas = []
        self.doblar(embeddings_servicio, "instalado", lambda: True)
        self.doblar(embeddings_servicio.procesos, "escucha", lambda p: False)
        self.doblar(embeddings_servicio, "_responde", lambda: bool(lanzadas))

        def lanzar(orden):
            lanzadas.append(orden)
            return mock.Mock(poll=lambda: None)
        for _ in range(2):
            self.assertEqual(embeddings_servicio.asegurar(lanzar=lanzar), "http://127.0.0.1:8829")
        [orden] = lanzadas
        self.assertEqual(orden[orden.index("--reposo") + 1], "300")

    def test_sin_modelo_o_con_el_puerto_de_otro_no_se_lanza_nada(self):
        lanzar = mock.Mock()
        self.doblar(embeddings_servicio, "_responde", lambda: False)
        self.doblar(embeddings_servicio, "instalado", lambda: False)
        with self.assertRaises(embeddings_servicio.NoDisponible):
            embeddings_servicio.asegurar(lanzar=lanzar)
        self.doblar(embeddings_servicio, "instalado", lambda: True)
        self.doblar(embeddings_servicio.procesos, "escucha", lambda p: True)
        with self.assertRaises(embeddings_servicio.NoDisponible):
            embeddings_servicio.asegurar(lanzar=lanzar)
        lanzar.assert_not_called()

    def test_un_programa_que_se_hace_pasar_por_el_servicio_no_recibe_los_documentos(self):
        servicio = embeddings_servicio
        self.doblar(servicio, "instalado", lambda: True)
        self.doblar(servicio.procesos, "http_json", lambda *a: {"status": "ok", "model": "mistral-multimodal-embed-1b"})
        self.doblar(servicio.procesos, "escucha", lambda p: True)
        for pids, orden in ((None, ""), ([], ""), ([41], "/usr/bin/python3 -m http.server 8829")):
            self.doblar(servicio.procesos, "oyentes", lambda _p, pids=pids: pids)
            self.doblar(servicio.procesos, "orden_de", lambda pid, orden=orden: orden)
            with self.assertRaises(servicio.NoDisponible):
                servicio.asegurar(lanzar=mock.Mock())

    def test_si_otro_programa_se_queda_con_el_puerto_a_mitad_no_se_le_manda_nada_mas(self):
        servicio = embeddings_servicio
        self.doblar(servicio.procesos, "oyentes", lambda _p: [41])
        self.doblar(servicio.procesos, "orden_de", lambda pid: "/usr/bin/python3 -m http.server 8829")
        enviar = self.doblar(busqueda_semantica.urllib.request, "build_opener", mock.Mock())
        self.assertIsNone(busqueda_semantica._post_embeddings(servicio.URL, {"input": ["privado"]}, 1))
        with self.assertRaises(servicio.NoDisponible):
            artefactos_busqueda._pedir_embed(servicio.URL + "/v1", {"inputs": ["privado"]}, 1)
        enviar.assert_not_called()

    def test_la_galeria_dice_por_que_no_puede_buscar_con_el_servicio_de_brida(self):
        self.doblar(embeddings_servicio, "asegurar", mock.Mock(side_effect=embeddings_servicio.NoDisponible("puerto ocupado")))
        with mock.patch.dict(os.environ):
            os.environ.pop("GESTOR_MISTRAL_EMBED_URL", None)
            r = artefactos_busqueda.consultar({"consulta": {"texto": "un faro"},
                                               "modelo_embed": artefactos_busqueda.MODELO_MISTRAL})
        self.assertEqual(r["error"], {"codigo": "servicio", "mensaje": "puerto ocupado"})


if __name__ == "__main__":
    unittest.main()
