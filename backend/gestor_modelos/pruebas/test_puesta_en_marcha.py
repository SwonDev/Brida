"""Puesta en marcha: del plan al resultado de cada capacidad, con la cola de descargas real y sin red ni motores.

El catálogo es de dos modelos diminutos. Se doblan la consulta y la transferencia del Hub, la instalación del motor y la
primera prueba; el consentimiento, el journal, la cola, las huellas y la reutilización son los de verdad."""

from __future__ import annotations

import hashlib
import io
import itertools
import json
import os
import shutil
import socket
import tempfile
import threading
import time
import unittest
from unittest import mock

from gestor_modelos import almacenamiento, alta, aprovision_consentimiento as consentimiento, aprovision_contrato as contrato
from gestor_modelos import aprovision_ejecutor as ejecutor, aprovision_journal as journal, aprovision_plan as plan
from gestor_modelos import aprovision_prueba, autoaprovision_catalogo as catalogo, credenciales, descargas, espacio
from gestor_modelos import averias_motor, bibliotecas, generar, hardware, hf, instalar_motor, licencias_modelos, lotes, motores, pesos_locales, pesos_presentes, primera_ejecucion, procesos
from gestor_modelos import puesta_en_marcha, rangos, rutas, texto_estudio, util
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

REV = "a" * 40
ESTUDIO_CUBIERTO, GUARDAR = plan._estudio_cubierto, primera_ejecucion.guardar   # las demás pruebas los doblan
_LEER_REAL = catalogo._leer
VOZ, LETRA = b"pesos de voz " * 40, b"pesos con licencia " * 40


def setUpModule():
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA apuntando a una carpeta de pruebas")


def sha(datos: bytes) -> str:
    return hashlib.sha256(datos).hexdigest()


def candidato(ident, capacidad, repo, datos, licencia=None):
    lic = {"identificador": "apache-2.0", "nombre": "Apache 2.0", "url": "https://ejemplo.invalid/l", "consentimiento": "ninguno"}
    if licencia:
        lic = {"identificador": licencia, "nombre": "Licencia propia", "url": "https://ejemplo.invalid/propia",
               "consentimiento": "licencia_especifica", "condicion": "condicion_ace_music", "texto_bytes": 10,
               "texto_sha256": sha(b"texto uno")}
    return {"id": ident, "nombre": ident.title(), "modalidades": [capacidad], "motor": "mlx-audio", "memoria_minima_gib": 8,
            "fuente": {"repo": repo, "revision": REV}, "licencia": lic, "tamano_bytes": len(datos),
            "archivos": [{"ruta": "model.safetensors", "bytes": len(datos), "sha256": sha(datos)}]}


class _Base(unittest.TestCase):
    def setUp(self):
        _firma_clave.sin_firma(self)
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="puesta-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, ignore_errors=True)
        for nombre, valor in (("NVME", self.raiz), ("HF_HUB", os.path.join(self.raiz, "hub")),
                              ("IMAGEN", os.path.join(self.raiz, "imagen")), ("RUNTIMES", os.path.join(self.raiz, "motores"))):
            os.makedirs(valor, exist_ok=True)
            self.doblar(rutas, nombre, valor)
        for ruta in (descargas.COLA, contrato.ruta_manifiesto(), contrato.ruta_journal(), contrato.ruta_journal() + ".punto.json"):
            if os.path.exists(ruta):
                os.unlink(ruta)
        self.doblar(socket.socket, "connect", mock.Mock(side_effect=AssertionError("prueba con red")))
        self.doblar(credenciales, "leer", lambda cual: None)
        self.contenido = {"org/voz": VOZ, "org/letra": LETRA}
        self.catalogo = {"candidatos": [candidato("voz-mini", "tts", "org/voz", VOZ),
                                        candidato("letra-mini", "musica", "org/letra", LETRA, "licencia-propia")],
                         "perfiles": {n: {c: {"tts": ["voz-mini"], "musica": ["letra-mini"]}.get(c, [])
                                          for c in catalogo.CAPACIDADES} for n in catalogo.PERFILES},
                         "motores": {"mlx-audio": {"descarga_bytes": 1000, "ocupa_bytes": 3000}}}
        self.doblar(catalogo, "_leer", lambda: self.catalogo)
        self.doblar(plan, "_estudio_cubierto", lambda *a: None)
        self.motores = set()
        self.doblar(motores, "instalado", lambda ident, *a, **k: ident in self.motores)
        self.doblar(averias_motor, "en_el_disco", lambda ident: plan.motor_instalado(ident))
        self.instalar = self.doblar(ejecutor, "_instalar_motor", mock.Mock(side_effect=self.motores.add))
        self.doblar(hf, "info_modelo", self._info)
        self.doblar(hf, "completar_config", lambda info, token=None: info)
        self.transferencias = self.doblar(hf, "descargar", mock.Mock(side_effect=self._transferir))
        self.doblar(alta, "dar_de_alta", mock.Mock(return_value={"estado": "ok", "detalle": "alta", "ident": "mini"}))
        self.doblar(descargas, "lanzar_trabajador", descargas.trabajar)
        self.lanzar = self.doblar(ejecutor, "lanzar", mock.Mock())
        self.doblar(puesta_en_marcha, "ARRANQUE_S", 0)
        self.probadas = []

    def doblar(self, objeto, nombre, valor):
        parche = parches_motores.parchear(objeto, nombre, valor)
        parche.start()
        self.addCleanup(parche.stop)
        return valor

    def _info(self, repo, revision=None, token=None):
        datos = self.contenido[repo]
        return {"repo": repo, "sha": REV, "gated": False, "licencia": "apache-2.0", "tags": ["mlx"], "library_name": "mlx",
                "config": {"model_type": "qwen3_5"}, "pipeline_tag": "text-generation", "archivos": [{"ruta": "model.safetensors", "tam": len(datos), "sha256": sha(datos)}]}

    def _transferir(self, repo, revision, patrones, *a, **k):
        return self.poner(repo, self.contenido[repo])

    def poner(self, repo, datos, hub=None):
        carpeta = hf._carpeta_repo(hub or rutas.HF_HUB, repo)
        blob, enlace = os.path.join(carpeta, "blobs", sha(datos)), os.path.join(carpeta, "snapshots", REV, "model.safetensors")
        for ruta in (blob, enlace):
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(blob, "wb") as f:
            f.write(datos)
        if not os.path.lexists(enlace):
            os.symlink(os.path.relpath(blob, os.path.dirname(enlace)), enlace)
        return os.path.dirname(enlace)

    def probar(self, capacidad, c, seguir):
        self.probadas.append(capacidad)
        return {"tipo": "audio_voz", "ruta": "/salida.wav"}

    def aceptar(self, *capacidades, licencias=(), **cambios):
        p = puesta_en_marcha.planificar(list(capacidades), [])
        return puesta_en_marcha.confirmar({"version_contrato": 1, "capacidades": list(capacidades), "licencias": list(licencias),
                                           "confirmacion": {"confirmado": True, "huella": p["huella"]}, **cambios})

    def ejecutar(self, espera=0.0, **opciones):
        """`espera`: segundos de cada sondeo. Una instalación que no avanza hace fallar la prueba, no la deja colgada."""
        sondeos = itertools.count()

        def dormir(_):
            if next(sondeos) > 1000:
                raise AssertionError("la instalación no avanza")
            time.sleep(espera)
        return ejecutor.ejecutar(**{"probar": self.probar, "dormir": dormir, **opciones})

    def estado(self, capacidad):
        return next(c for c in puesta_en_marcha.estado()["capacidades"] if c["id"] == capacidad)

    def orden(self, *argv, entra=None):
        return puesta_en_marcha.despachar(list(argv), io.StringIO(json.dumps(entra)) if entra is not None else None)


class TestPlan(_Base):
    def test_ensena_lo_que_baja_lo_que_ocupa_y_las_licencias(self):
        p = self.orden("plan", "--json", "--capacidades", "tts,musica")

        self.assertEqual((p["estado"], p["cabe"]), ("pendiente", True))
        self.assertEqual([m["id"] for m in p["motores"]], ["mlx-audio"])   # uno para los dos modelos
        self.assertEqual(p["descarga_bytes"], len(VOZ) + len(LETRA) + 1000)
        self.assertEqual(p["ocupa_bytes"], len(VOZ) + len(LETRA) + 3000)
        [licencia] = p["licencias"]
        self.assertEqual((licencia["id"], licencia["aceptada"], licencia["modelos"]), ("licencia-propia", False, ["Letra-Mini"]))
        self.assertEqual(descargas.cola(), [])
        self.assertFalse(os.path.exists(contrato.ruta_manifiesto()))

    def test_el_nombre_del_programa_no_lleva_la_explicacion_en_espanol(self):
        self.doblar(motores, "registro", lambda: {"mlx-audio": {"nombre": "MLX-Audio (programa nativo)"}})
        self.assertEqual([m["nombre"] for m in plan.planificar(["tts"])["motores"]], ["MLX-Audio"])

    def test_lo_que_ya_esta_no_se_vuelve_a_pedir(self):
        self.motores.add("mlx-audio")
        self.poner("org/voz", VOZ)

        p = plan.planificar(["tts"])

        self.assertEqual((p["estado"], p["descarga_bytes"], p["modelos"]), ("listo", 0, []))
        self.assertEqual(p["capacidades"][0]["estado"], "lista")

    def test_un_modelo_cortado_a_medias_no_da_la_capacidad_por_lista(self):
        """Está en la carpeta, así que el inventario lo enseña; pero le falta parte del archivo y no carga."""
        otro = candidato("voz-grande", "tts", "org/voz-grande", VOZ * 2)
        self.catalogo["candidatos"].insert(0, otro)
        for perfil in self.catalogo["perfiles"].values():
            perfil["tts"] = ["voz-grande", "voz-mini"]
        self.motores.add("mlx-audio")
        c = catalogo.candidato("voz-mini")
        en_el_mac = [{"id": f"hf:org/voz@{REV}", "nombre": "org/voz", "revision": REV}]
        self.doblar(generar, "recursos", lambda: en_el_mac)
        self.doblar(plan, "_estudio_cubierto", lambda _cual, inventario: next((r["nombre"] for r in inventario), None))
        self.poner("org/voz", VOZ)
        self.assertEqual(plan.planificar(["tts"])["estado"], "listo", "el instalado sirve, aunque no sea el que se propone")
        with open(pesos_locales.en_cache(c, c["archivos"][0]), "r+b") as f:
            f.truncate(5)
        self.assertEqual(plan.planificar(["tts"])["estado"], "pendiente")
        en_el_mac.append({**en_el_mac[0], "revision": "b" * 40})
        self.assertEqual(plan.planificar(["tts"])["estado"], "listo", "otra versión del mismo modelo sí puede estar entera")

    def test_no_propone_un_chat_a_quien_ya_tiene_uno_aunque_se_llame_de_otra_forma(self):
        self.catalogo["candidatos"].append(candidato("chat-tal", "chat", "comunidad/NemoTal-95B-4bit", b"pesos"))
        for perfil in self.catalogo["perfiles"].values():
            perfil["chat"] = ["chat-tal"]
        self.motores.add("mlx-audio")
        self.doblar(texto_estudio, "listar_modelos", lambda **_: [])
        self.assertEqual([m["nombre"] for m in plan.planificar(["chat"])["modelos"]], ["Chat-Tal"])
        self.doblar(texto_estudio, "listar_modelos",
                    lambda **_: [{"ident": "tal-5", "nombre": "Tal 5 Nano 95B", "vision": True, "motores": ["mlx-audio"]}])
        propuesto = plan.planificar(["chat"])
        self.assertEqual((propuesto["estado"], propuesto["modelos"], propuesto["capacidades"][0]["modelo"]), ("listo", [], "Tal 5 Nano 95B"))

    def test_un_chat_cortado_a_medias_no_da_el_chat_por_listo(self):
        repo, datos = "org/chat", b"pesos de chat " * 40
        self.catalogo["candidatos"].append(candidato("chat-mini", "chat", repo, datos))
        ruta = self.poner(repo, datos)
        self.doblar(util, "leer_json", self._con_catalogo({"mini": {"ruta": ruta}}))
        self.doblar(texto_estudio, "listar_modelos", lambda **_: [{"ident": "mini", "nombre": "Mini", "vision": False, "motores": ["mlx-audio"]}])
        self.motores.add("mlx-audio")
        self.assertEqual(plan._chat_cubierto(False, plan._cortados()), "Mini")
        with open(os.path.join(ruta, "model.safetensors"), "r+b") as f:
            f.truncate(5)
        self.assertIsNone(plan._chat_cubierto(False, plan._cortados()))

    @staticmethod
    def _con_catalogo(modelos):
        leer = util.leer_json
        return lambda ruta, defecto=None: modelos if ruta == rutas.CATALOGO else leer(ruta, defecto)

    def test_un_motor_de_3d_sin_sus_pesos_no_da_el_3d_por_listo(self):
        self.motores.add("trellis-silicon")
        self.assertIsNone(ESTUDIO_CUBIERTO("3d", []))
        with mock.patch.object(pesos_presentes, "del_bloque", lambda bloque: True):
            self.assertEqual(ESTUDIO_CUBIERTO("3d", []), "TRELLIS.2 4B")

    def test_un_modelo_que_esta_en_otra_parte_del_mac_se_aprovecha(self):
        otra = os.path.join(self.raiz, "otra-app")
        os.makedirs(otra)
        with open(os.path.join(otra, "model.safetensors"), "wb") as f:
            f.write(VOZ)
        self.doblar(pesos_locales, "_raices", lambda: [otra])

        [modelo] = plan.planificar(["tts"])["modelos"]
        self.assertEqual((modelo["falta_bytes"], modelo["reutilizado_bytes"]), (0, len(VOZ)))

        self.aceptar("tts")
        self.assertEqual(self.ejecutar(), "terminado")
        self.transferencias.assert_not_called()
        self.assertTrue(os.path.isfile(os.path.join(otra, "model.safetensors")))   # el original sigue en su sitio

    def biblioteca_anterior(self):
        raiz = os.path.join(self.raiz, "disco-anterior")
        anterior = bibliotecas.Biblioteca(raiz, os.path.join(raiz, "huggingface", "hub"), os.path.join(raiz, "imagen"))
        self.doblar(bibliotecas, "anteriores", lambda: [anterior])
        return anterior

    def test_lo_que_se_quedo_en_la_biblioteca_anterior_sirve_donde_esta(self):
        self.motores.add("mlx-audio")
        carpeta = self.poner("org/voz", VOZ, self.biblioteca_anterior().hub)

        self.assertEqual((plan.planificar(["tts"])["estado"], plan.planificar(["tts"])["modelos"]), ("listo", []))
        voz = self.catalogo["candidatos"][0]
        self.assertEqual(pesos_locales.en_cache(voz, voz["archivos"][0]), os.path.join(carpeta, "model.safetensors"))
        self.assertEqual(pesos_locales.adoptar(voz, {}), 0)
        self.assertEqual(os.listdir(rutas.HF_HUB), [])

    def test_un_chat_de_la_biblioteca_anterior_se_aprovecha_sin_bajarlo(self):
        """La cola lo da de alta desde la vigente: hasta entonces hace falta ahí, y sale de la anterior."""
        self.poner("org/voz", VOZ, self.biblioteca_anterior().hub)
        chat = {**self.catalogo["candidatos"][0], "modalidades": ["chat"]}

        faltan = plan.archivos_que_faltan(chat)
        self.assertEqual(faltan, chat["archivos"])
        self.assertEqual(pesos_locales.adoptar(chat, pesos_locales.buscar(faltan)), len(VOZ))
        with mock.patch.object(descargas, "_ya_dado_de_alta", lambda *a: "mini"):
            self.assertTrue(plan.modelo_listo(chat))

    def test_un_archivo_con_el_mismo_nombre_y_tamano_pero_otro_contenido_no_se_usa(self):
        otra = os.path.join(self.raiz, "otra-app")
        os.makedirs(otra)
        with open(os.path.join(otra, "model.safetensors"), "wb") as f:
            f.write(bytes(len(VOZ)))
        self.doblar(pesos_locales, "_raices", lambda: [otra])

        self.aceptar("tts")
        self.assertEqual(self.ejecutar(), "terminado")
        self.transferencias.assert_called_once()

    def test_sin_sitio_se_dice_antes_de_aceptar_y_no_se_puede_aceptar(self):
        self.doblar(espacio, "requerido_bytes", lambda pide: 1 << 60)

        self.assertEqual({k: plan.planificar(["tts"])[k] for k in ("cabe", "motivo")}, {"cabe": False, "motivo": "espacio"})
        self.assertEqual(self.aceptar("tts")["error"]["codigo"], "espacio")

    def test_sin_memoria_se_dice_cuanta_hace_falta(self):
        [fila] = plan.planificar(["tts"], ram_gib=4)["capacidades"]
        self.assertEqual((fila["estado"], fila["memoria_minima_gib"]), ("no_cabe", 8))

    def test_una_capacidad_inventada_es_un_error_de_entrada(self):
        for argv in (("plan", "--json", "--capacidades", "telepatia"), ("plan", "--json", "--capacidades", ""),
                     ("plan", "--json"), ("confirmar",), ("estado",)):
            with self.subTest(argv):
                self.assertEqual(self.orden(*argv)["error"]["codigo"], "entrada")


class TestBiblioteca(_Base):
    """Quien estrena el Mac no ha elegido dónde guardar los modelos: se propone este Mac y se crea con el sí."""

    def setUp(self):
        super().setUp()
        self.casa = tempfile.mkdtemp(prefix="casa-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.casa, ignore_errors=True)
        self.ajuste = {}
        self.guardadas = []
        for nombre, valor in (("H", self.casa), ("NVME", rutas.NVME_NO_MONTADO), ("cargar", lambda *a, **k: self.ajuste),
                              ("RAICES_CONFIG", os.path.join(self.casa, "raices.json"))):
            self.doblar(rutas, nombre, valor)
        self.doblar(primera_ejecucion, "guardar", lambda datos: self.guardadas.append(datos["raices"]) or {"error": None})
        self.carpeta = os.path.join(self.casa, "Brida", "AI")

    def test_el_plan_dice_donde_se_guardara_y_no_crea_nada(self):
        p = plan.planificar(["tts"])
        self.assertEqual((p["biblioteca_por_crear"], p["cabe"], p["motivo"]), (self.carpeta, True, None))
        with self.assertRaises(consentimiento.Rechazo):
            consentimiento.confirmar({"capacidades": ["tts"], "licencias": [], "confirmacion": {"confirmado": False}})
        self.assertFalse(os.path.exists(self.carpeta) or self.guardadas)

    def test_con_el_si_queda_elegida_esa_carpeta(self):
        self.aceptar("tts")
        self.assertEqual([r["nvme"] for r in self.guardadas], [self.carpeta])

    def test_con_el_si_se_crea_la_carpeta_que_no_existia(self):
        self.doblar(primera_ejecucion, "guardar", GUARDAR)
        self.assertIsNone(self.aceptar("tts")["error"])
        self.assertTrue(os.path.isdir(self.carpeta))
        with open(rutas.RAICES_CONFIG, encoding="utf-8") as f:
            self.assertEqual(json.load(f)["nvme"], self.carpeta)

    def test_el_si_vale_solo_para_la_carpeta_que_se_enseno(self):
        ensenada = plan.planificar(["tts"])["huella"]
        self.doblar(rutas, "H", os.path.join(self.casa, "otra"))
        self.assertNotEqual(plan.planificar(["tts"])["huella"], ensenada)

    def test_quien_no_ha_elegido_no_tiene_un_disco_desconectado(self):
        self.doblar(almacenamiento, "RAIZ", os.path.join("/Volumes", rutas.NVME_NO_MONTADO, "AI"))
        error = almacenamiento.almacenamiento()["error"]
        self.assertEqual((error["codigo"], error["mensaje"]), ("sin_elegir", "Aún no has elegido dónde guardar los modelos"))
        self.ajuste = {"troncal": {"volumen": "Biblioteca"}}
        self.assertEqual(almacenamiento.almacenamiento()["error"]["codigo"], "no_montado")

    def test_un_disco_elegido_que_no_esta_se_pide_y_no_se_cambia_por_este_mac(self):
        self.ajuste = {"troncal": {"volumen": "Biblioteca"}}
        p = plan.planificar(["tts"])
        self.assertEqual((p["biblioteca_por_crear"], p["cabe"], p["motivo"]), (None, False, "almacenamiento"))


class TestConsentimiento(_Base):
    def assertSinTocarNada(self):
        self.assertEqual(descargas.cola(), [])
        self.transferencias.assert_not_called()
        self.instalar.assert_not_called()

    def test_sin_el_si_no_se_guarda_ni_se_descarga_nada(self):
        huella = plan.planificar(["tts"])["huella"]
        for confirmacion in ({}, {"confirmado": False, "huella": huella}, {"confirmado": "true", "huella": huella},
                             {"confirmado": True, "huella": "sha256:otra"}, {"confirmado": True}):
            with self.subTest(confirmacion):
                r = self.orden("confirmar", "--json-stdin", entra={"version_contrato": 1, "capacidades": ["tts"],
                                                                   "confirmacion": confirmacion})
                self.assertEqual(r["error"]["codigo"], "confirmacion")
        self.assertIsNone(consentimiento.leer())
        self.lanzar.assert_not_called()
        self.assertEqual(self.ejecutar(), "terminado")
        self.assertSinTocarNada()

    def test_una_licencia_sin_aceptar_no_se_acepta_por_la_persona(self):
        r = self.aceptar("tts", "musica")

        self.assertEqual(r["error"]["codigo"], "licencia")
        self.assertIsNone(consentimiento.leer())
        self.lanzar.assert_not_called()
        self.assertSinTocarNada()

    def test_rechazar_la_licencia_deja_fuera_solo_ese_modelo(self):
        p = plan.planificar(["tts", "musica"], ["licencia-propia"])

        self.assertEqual({c["id"]: c["estado"] for c in p["capacidades"]}, {"tts": "por_instalar", "musica": "licencia_rechazada"})
        self.assertEqual(p["licencias"], [])

    def test_una_region_excluida_tiene_estado_propio_y_no_es_licencia_rechazada(self):
        self.catalogo["candidatos"][0]["licencia"] = {
            "identificador": "minimax-h3-community-license-agreement",
            "nombre": "MiniMax H3 Community License Agreement",
            "url": "https://huggingface.co/MiniMaxAI/MiniMax-H3/blob/main/LICENSE",
            "consentimiento": "ninguno"}
        with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value="ES"):
            p = plan.planificar(["tts"])

        [tts] = p["capacidades"]
        self.assertEqual((tts["estado"], tts["modelo"], tts["candidato"], tts["memoria_minima_gib"]),
                         ("no_permitida_en_region", None, None, 8))
        self.assertEqual((p["modelos"], p["licencias"], p["estado"]), ([], [], "listo"))

    def test_si_la_region_no_se_lee_se_ofrece_con_aviso_y_no_como_licencia_rechazada(self):
        self.catalogo["candidatos"][0]["licencia"] = {
            "identificador": "minimax-h3-community-license-agreement",
            "nombre": "MiniMax H3 Community License Agreement",
            "url": "https://huggingface.co/MiniMaxAI/MiniMax-H3/blob/main/LICENSE",
            "consentimiento": "ninguno"}
        with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value=None):
            p = plan.planificar(["tts"])

        [tts] = p["capacidades"]
        self.assertEqual((tts["estado"], tts["candidato"]), ("por_instalar", "voz-mini"))
        [modelo] = p["modelos"]
        self.assertIn("MiniMax H3 Community License Agreement", modelo["licencia"]["aviso"])
        self.assertTrue(any(fragmento in modelo["licencia"]["aviso"].lower()
                            for fragmento in ("no se pudo leer", "could not be read", "无法读取")))
        self.assertEqual(p["estado"], "pendiente")

    def test_el_aviso_de_region_incierta_mira_las_dependencias_sin_duplicar(self):
        h3 = {"identificador": "minimax-h3-community-license-agreement",
              "nombre": "MiniMax H3 Community License Agreement",
              "url": "https://huggingface.co/MiniMaxAI/MiniMax-H3/blob/main/LICENSE",
              "consentimiento": "ninguno"}
        dep_uno = candidato("dep-uno", "tts", "org/dep-uno", VOZ)
        dep_dos = candidato("dep-dos", "tts", "org/dep-dos", VOZ)
        dep_uno["licencia"] = dict(h3)
        dep_dos["licencia"] = dict(h3)
        self.catalogo["candidatos"][0]["dependencias"] = [dep_uno, dep_dos]
        with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value=None):
            p = plan.planificar(["tts"])

        [tts] = p["capacidades"]
        self.assertEqual((tts["estado"], tts["candidato"]), ("por_instalar", "voz-mini"))
        [modelo] = p["modelos"]
        aviso = modelo["licencia"]["aviso"]
        self.assertEqual(aviso.count("MiniMax H3 Community License Agreement"), 1)
        self.assertTrue(any(fragmento in aviso.lower() for fragmento in ("no se pudo leer", "could not be read", "无法读取")))
        self.assertEqual(p["estado"], "pendiente")

    def test_la_licencia_aceptada_queda_con_su_texto_exacto_y_no_se_repite(self):
        self.aceptar("musica", licencias=["licencia-propia"])

        [guardada] = consentimiento.leer()["licencias"]
        self.assertEqual((guardada["id"], guardada["sha256"]), ("licencia-propia", sha(b"texto uno")))
        self.assertTrue(puesta_en_marcha.planificar(["musica"], [])["licencias"][0]["aceptada"])

        self.catalogo["candidatos"][1]["licencia"]["texto_sha256"] = sha(b"texto dos")   # el autor la cambió
        self.assertFalse(puesta_en_marcha.planificar(["musica"], [])["licencias"][0]["aceptada"])

    def test_la_licencia_que_exige_el_motor_se_registra_con_el_mismo_si(self):
        self.doblar(descargas, "ficha_licencia_pesos", lambda repo: {"repo": repo} if repo == "org/letra" else None)
        registrar = self.doblar(descargas, "registrar_aceptacion_local", mock.Mock())

        self.aceptar("tts")
        registrar.assert_not_called()
        self.aceptar("musica", licencias=["licencia-propia"])
        registrar.assert_called_once_with("org/letra", mock.ANY)

    def test_si_el_modelo_cambia_despues_del_si_se_vuelve_a_preguntar(self):
        self.aceptar("tts")
        self.catalogo["candidatos"][0]["fuente"]["revision"] = "b" * 40

        self.assertEqual(self.ejecutar(), "pendiente")
        self.assertEqual((self.estado("tts")["estado"], self.estado("tts")["motivo"]), ("requiere_confirmacion", "cambio"))
        self.assertEqual(puesta_en_marcha.estado()["estado"], "requiere_confirmacion")
        self.assertSinTocarNada()

    def test_un_manifiesto_tocado_a_mano_no_vale_como_si(self):
        self.aceptar("tts")
        m = util.leer_json(contrato.ruta_manifiesto(), None)
        m["modalidades"]["musica"] = "letra-mini"
        m["pines"]["letra-mini"] = catalogo.huella([catalogo.candidato("letra-mini")])
        contrato.guardar(contrato.ruta_manifiesto(), m)

        self.assertEqual(self.ejecutar(), "pendiente")
        self.assertSinTocarNada()
        self.assertFalse(ejecutor.revisar())


class TestEjecucion(_Base):
    def test_del_si_al_resultado(self):
        self.assertEqual(puesta_en_marcha.estado()["estado"], "sin_plan")
        self.assertEqual(self.aceptar("tts")["estado"], "pendiente")
        self.lanzar.assert_called_once()
        orden = []
        self.instalar.side_effect = lambda i: (orden.append("motor"), self.motores.add(i))
        self.transferencias.side_effect = lambda *a, **k: (orden.append("pesos"), self._transferir(*a, **k))[1]

        self.assertEqual(self.ejecutar(), "terminado")

        self.assertEqual((orden, self.probadas), (["motor", "pesos"], ["tts"]))
        fila = self.estado("tts")
        self.assertEqual((fila["estado"], fila["hechos_bytes"], fila["resultado"]["ruta"]), ("lista", len(VOZ), "/salida.wav"))
        self.assertEqual(puesta_en_marcha.estado()["estado"], "terminado")
        self.assertEqual(self.ejecutar(), "terminado")   # nada que repetir
        self.assertEqual(self.probadas, ["tts"])

    def test_reanuda_donde_se_corto_sin_repetir_ni_preguntar(self):
        class Apagon(BaseException):
            pass
        self.aceptar("tts")
        self.transferencias.side_effect = Apagon
        with self.assertRaises(Apagon):
            self.ejecutar()
        self.assertEqual(self.instalar.call_count, 1)

        self.transferencias.side_effect = self._transferir
        self.doblar(descargas, "_es_mi_trabajador", lambda t: False)   # el que descargaba ya no existe
        self.assertTrue(ejecutor.revisar())   # lo retoma el vigilante
        self.assertEqual(self.ejecutar(), "terminado")
        self.assertEqual(self.instalar.call_count, 1)
        self.assertEqual(self.estado("tts")["estado"], "lista")

    def test_si_se_borra_el_motor_deja_de_estar_lista_y_reintentar_lo_repone(self):
        self.doblar(motores, "instalable", lambda ident: True)
        self.aceptar("tts")
        self.ejecutar()
        self.assertEqual(self.estado("tts")["estado"], "lista")
        self.motores.clear()
        self.assertEqual((self.estado("tts")["estado"], self.estado("tts")["motivo"]), ("fallo_reparable", "motor_borrado"))
        self.assertTrue(ejecutor.hay_que_seguir())
        self.assertFalse(ejecutor.hay_que_seguir(0), "solo, lo repone el vigilante")
        self.assertEqual(self.ejecutar(), "terminado")
        self.assertEqual((self.estado("tts")["estado"], self.transferencias.call_count), ("lista", 1), "no vuelve a bajar el modelo")

    def test_un_motor_que_quito_la_persona_o_con_su_disco_fuera_no_se_da_por_borrado(self):
        self.doblar(motores, "instalable", lambda ident: True)
        self.aceptar("tts")
        self.ejecutar()
        self.motores.clear()
        registro, caido, carpeta = motores.registro(), rutas.volumen_caido, motores.carpeta("mlx-audio")
        quitado = {**registro, "mlx-audio": {**registro["mlx-audio"], "desinstalado": {"fecha": "2026-12-26"}}}
        for caso, parche in (
                ("desinstalado", parches_motores.parchear(motores, "registro", lambda: quitado)),
                ("disco fuera", mock.patch.object(rutas, "volumen_caido", lambda r: "fuera" if r == carpeta else caido(r)))):
            with self.subTest(caso=caso), parche:
                self.assertNotEqual(self.estado("tts").get("motivo"), "motor_borrado")
                self.assertFalse(ejecutor.hay_que_seguir())

    def test_un_fallo_no_deja_sin_instalar_lo_demas(self):
        self.aceptar("tts", "musica", licencias=["licencia-propia"])

        def probar(capacidad, c, seguir):
            if capacidad == "tts":
                raise RuntimeError("roto")
            return self.probar(capacidad, c, seguir)

        self.assertEqual(self.ejecutar(probar=probar), "pendiente")
        self.assertEqual((self.estado("tts")["estado"], self.estado("musica")["estado"]), ("fallo_reparable", "lista"))
        self.assertFalse(ejecutor.revisar())   # eso lo tiene que mirar la persona
        self.assertEqual(puesta_en_marcha.continuar()["estado"], "pendiente")
        self.assertEqual(self.ejecutar(), "terminado")

    def test_un_corte_de_red_se_reintenta_con_espera(self):
        esperas = []
        self.aceptar("tts")
        self.instalar.side_effect = [ejecutor.Detenida("esperando_red", "red"), ejecutor.Detenida("esperando_red", "red"),
                                     self.motores.add("mlx-audio")]
        self.motores.clear()
        self.doblar(plan, "motor_instalado", lambda i: self.instalar.call_count >= 3)

        self.assertEqual(self.ejecutar(dormir=esperas.append), "terminado")
        self.assertEqual(esperas[:2], [5, 30])

    def test_sin_red_queda_en_espera_y_el_vigilante_lo_repasa_mas_tarde(self):
        self.aceptar("tts")
        self.doblar(hf, "info_modelo", mock.Mock(side_effect=hf.ErrorRed("sin red")))

        self.assertEqual(self.ejecutar(), "pendiente")
        self.assertEqual((self.estado("tts")["estado"], self.estado("tts")["motivo"]), ("esperando_red", "red"))
        self.assertFalse(ejecutor.revisar())
        self.doblar(ejecutor, "REPASO_S", 0)
        self.assertTrue(ejecutor.revisar())

    def test_si_nadie_atiende_la_cola_se_dice_y_no_se_espera_para_siempre(self):
        self.doblar(descargas, "lanzar_trabajador", mock.Mock())
        self.aceptar("tts")
        self.ejecutar()
        fila = self.estado("tts")
        self.assertEqual((fila["estado"], fila["motivo"]), ("fallo_reparable", "inesperado"))
        self.assertEqual(fila["detalle"], "nadie atiende la cola de descargas")

    def test_un_archivo_que_no_es_el_publicado_se_descarta_y_no_se_da_por_bueno(self):
        self.aceptar("tts")

        def malo(repo, revision, patrones, *a, **k):
            carpeta = self.poner(repo, VOZ)
            with open(os.path.realpath(os.path.join(carpeta, "model.safetensors")), "wb") as f:
                f.write(bytes(len(VOZ)))
            return carpeta
        self.transferencias.side_effect = malo

        self.assertEqual(self.ejecutar(), "pendiente")
        self.assertEqual(self.estado("tts")["estado"], "checksum_fallido")
        self.assertEqual((self.probadas, self.transferencias.call_count), ([], 1))
        self.assertFalse(plan.pesos_completos(catalogo.candidato("voz-mini")))

    def test_un_motor_retenido_por_seguridad_se_consulta_y_nunca_se_acepta_solo(self):
        self.doblar(ejecutor, "_instalar_motor", _INSTALAR_MOTOR)
        self.doblar(instalar_motor, "propuesta", lambda i: {"error": {"codigo": "vetada", "mensaje": "CVE"}})
        iniciar = self.doblar(instalar_motor, "iniciar", mock.Mock())
        self.aceptar("tts")

        self.ejecutar()
        self.assertEqual((self.estado("tts")["estado"], self.estado("tts")["motivo"]), ("requiere_confirmacion", "vetado"))
        iniciar.assert_not_called()

    def test_el_motor_se_instala_con_la_huella_de_su_propuesta(self):
        self.doblar(ejecutor, "_instalar_motor", _INSTALAR_MOTOR)
        propuesta = {"error": None, "motor": "mlx-audio", "version": "1", "confirmacion": {"confirmado": False, "motor": "mlx-audio"}}
        self.doblar(instalar_motor, "propuesta", lambda i: dict(propuesta))
        iniciar = self.doblar(instalar_motor, "iniciar", mock.Mock(side_effect=lambda d, **k: (
            self.motores.add(d["motor"]), {"estado": "completado"})[1]))
        self.aceptar("tts")

        self.assertEqual(self.ejecutar(), "terminado")
        [datos] = iniciar.call_args.args
        self.assertEqual(datos["confirmacion"], {"confirmado": True, "motor": "mlx-audio", "huella": instalar_motor.huella(datos)})
        self.assertNotIn("usar_igualmente", datos["confirmacion"])

    def test_dos_a_la_vez_no_instalan_dos_veces(self):
        self.aceptar("tts")
        self.doblar(ejecutor, "ESPERA_TURNO_S", 0.05)
        dentro, seguir, salidas = threading.Event(), threading.Event(), []

        def probar(*a):
            dentro.set()
            seguir.wait(10)
        hilo = threading.Thread(target=lambda: salidas.append(self.ejecutar(probar=probar)))
        hilo.start()
        self.assertTrue(dentro.wait(10))
        self.assertTrue(ejecutor.en_marcha())
        self.assertEqual(puesta_en_marcha.estado()["estado"], "en_marcha")
        self.assertEqual(self.ejecutar(), "ocupado")
        self.assertFalse(ejecutor.revisar())
        seguir.set()
        hilo.join(10)
        self.assertEqual(salidas, ["terminado"])

    def test_lo_que_se_anade_mientras_instala_tambien_se_instala(self):
        self.aceptar("tts")

        def probar(capacidad, c, seguir):
            if capacidad == "tts":
                self.aceptar("musica", licencias=["licencia-propia"])
            return self.probar(capacidad, c, seguir)

        self.assertEqual(self.ejecutar(probar=probar), "terminado")
        self.assertEqual(self.probadas, ["tts", "musica"])


class TestMemoria(_Base):
    """Lo que no cabe se dice y no se repite; lo que cabría cerrando programas se dice con sus cifras y no detiene lo demás."""

    def setUp(self):
        super().setUp()
        self.doblar(ejecutor, "REPASO_S", 0)

    def test_un_modelo_que_no_cabe_en_este_mac_no_se_vuelve_a_intentar_solo(self):
        alta.dar_de_alta.side_effect = lambda repo, *a, **k: (_ for _ in ()).throw(alta.NoCabe("no cabe")) \
            if repo == "org/voz" else {"estado": "ok", "detalle": "alta", "ident": "mini"}
        ocupado = mock.Mock(side_effect=aprovision_prueba.NoSupera("aplazada", "hay modelos respondiendo"))
        self.aceptar("tts", "musica", licencias=["licencia-propia"])

        self.assertEqual(self.ejecutar(probar=ocupado), "pendiente")

        intentos = alta.dar_de_alta.call_count
        self.assertEqual((self.estado("tts")["estado"], self.estado("tts")["motivo"]), ("incompatible", "no_cabe"))
        self.assertTrue(ejecutor.revisar())   # por la música, que solo esperaba a que el Mac quedara libre
        self.assertEqual(self.lanzar.call_args.kwargs, {"repaso": 0})
        self.assertEqual(self.ejecutar(repaso=0), "pendiente")
        self.assertEqual((self.estado("tts")["motivo"], self.estado("musica")["estado"]), ("no_cabe", "lista"))
        self.assertEqual(alta.dar_de_alta.call_count, intentos)
        self.assertFalse(ejecutor.revisar())
        self.assertFalse(ejecutor.hay_que_seguir())

    def test_reintentar_no_repite_lo_que_no_cabe_aunque_quede_otra_por_instalar(self):
        alta.dar_de_alta.side_effect = lambda repo, *a, **k: (_ for _ in ()).throw(alta.NoCabe("no cabe")) \
            if repo == "org/voz" else {"estado": "ok", "detalle": "alta", "ident": "mini"}
        self.aceptar("tts", "musica", licencias=["licencia-propia"])
        self.ejecutar(probar=mock.Mock(side_effect=aprovision_prueba.NoSupera("prueba", "no salió")))
        intentos = alta.dar_de_alta.call_count

        self.assertTrue(ejecutor.hay_que_seguir())
        self.assertEqual(self.ejecutar(), "pendiente")

        self.assertEqual((self.estado("tts")["motivo"], self.estado("musica")["estado"]), ("no_cabe", "lista"))
        self.assertEqual(alta.dar_de_alta.call_count, intentos)

    def test_lo_que_no_cabia_se_vuelve_a_probar_si_baja_la_memoria_en_reposo(self):
        reposo = {"wired_reposo_gib": 6.2}
        self.doblar(hardware, "perfil", lambda *a: {**hardware._construir(16, {}), **reposo})
        alta.dar_de_alta.side_effect = alta.NoCabe("no cabe")
        self.aceptar("tts")
        self.ejecutar()
        reposo["wired_reposo_gib"] = 6.4
        self.assertFalse(ejecutor.revisar())

        reposo["wired_reposo_gib"] = 3.0
        alta.dar_de_alta.side_effect = None
        self.assertTrue(ejecutor.revisar())
        self.assertEqual(self.ejecutar(repaso=0), "terminado")

    def test_si_falta_memoria_para_probar_se_dice_cuanta_y_las_demas_siguen(self):
        esperas = []

        def probar(capacidad, c, seguir):
            if capacidad == "tts":
                self.probadas.append(capacidad)
                raise aprovision_prueba.NoSupera("memoria", "poca memoria", {"necesita_gib": 12.0, "hay_gib": 7.5})
            return self.probar(capacidad, c, seguir)

        self.aceptar("tts", "musica", licencias=["licencia-propia"])
        self.assertEqual(self.ejecutar(probar=probar, dormir=esperas.append), "pendiente")

        fila = self.estado("tts")
        self.assertEqual((fila["estado"], fila["motivo"], fila["memoria"]),
                         ("esperando_usuario", "memoria", {"necesita_gib": 12.0, "hay_gib": 7.5}))
        self.assertEqual((self.estado("musica")["estado"], self.estado("musica")["memoria"]), ("lista", None))
        self.assertEqual((self.probadas, [e for e in esperas if e in ejecutor.ESPERAS_S]), (["tts", "musica"], []))
        self.assertTrue(ejecutor.revisar())   # con memoria libre se termina sin preguntar
        self.assertEqual(self.ejecutar(repaso=0), "terminado")

    def test_un_chat_que_no_se_pudo_cargar_por_memoria_da_las_mismas_cifras(self):
        alta.dar_de_alta.return_value = {"estado": "pendiente", "ident": "mini", "detalle": "se probará", "memoria_gib": 12.0}
        self.doblar(hardware, "perfil", lambda *a: hardware._construir(16, {}))
        cableada = self.doblar(procesos, "wired_gib", mock.Mock(return_value=5.0))
        self.aceptar("tts")

        self.ejecutar()
        self.assertEqual((self.estado("tts")["motivo"], self.estado("tts")["memoria"]),
                         ("memoria", {"necesita_gib": 12.0, "hay_gib": 8.0}))

        cableada.return_value = 0.5   # cabe: lo que faltaba era que el Mac estuviera libre
        shutil.rmtree(rutas.HF_HUB)
        puesta_en_marcha.continuar()
        self.ejecutar()
        self.assertEqual((self.estado("tts")["motivo"], self.estado("tts")["memoria"]), ("aplazada", None))


class TestPausa(_Base):
    """Una descarga en pausa se dice, se reanuda y no detiene a las demás. El trabajador de la cola corre en su hilo."""

    def setUp(self):
        super().setUp()
        self.hilos = []
        self.doblar(descargas, "lanzar_trabajador", self._trabajador)
        self.doblar(descargas, "_es_mi_trabajador", lambda t: bool(t.get("pid")))
        self.doblar(descargas.os, "killpg", mock.Mock(side_effect=AssertionError("se cortó al trabajador")))
        self.addCleanup(lambda: [h.join(10) for h in self.hilos])
        self.pausar = True

        def transferir(repo, *a, **k):
            if repo == "org/voz" and self.pausar:
                descargas.pausar(self.fila())
                k["pausa"].set()
                return rangos.PAUSADO
            return self._transferir(repo, *a, **k)
        self.transferencias.side_effect = transferir
        self.aceptar("tts", "musica", licencias=["licencia-propia"])

    def _trabajador(self):
        self.hilos.append(threading.Thread(target=descargas.trabajar, daemon=True))
        self.hilos[-1].start()

    def fila(self):
        [pin] = ejecutor.pines(catalogo.candidato("voz-mini"))
        return ejecutor.fila(pin)["id"]

    def reanudar(self):
        self.pausar = False
        descargas.reanudar(self.fila())

    def ejecutar(self, **opciones):
        return super().ejecutar(espera=0.01, **opciones)

    def test_las_demas_se_instalan_y_al_reanudar_se_termina(self):
        self.assertEqual(self.ejecutar(), "pendiente")

        fila = self.estado("tts")
        self.assertEqual((fila["estado"], fila["motivo"], fila["en_pausa"]), ("esperando_usuario", "pausada", [self.fila()]))
        self.assertEqual((self.estado("musica")["estado"], self.estado("musica")["en_pausa"]), ("lista", []))
        self.doblar(ejecutor, "REPASO_S", 0)
        self.assertFalse(ejecutor.revisar())   # la pausa la quita la persona

        self.reanudar()
        self.assertTrue(ejecutor.revisar())
        self.assertEqual(self.ejecutar(repaso=0), "terminado")

    def test_si_se_reanuda_mientras_se_instala_otra_se_retoma_en_la_misma_pasada(self):
        def probar(capacidad, c, seguir):
            if capacidad == "musica":
                self.reanudar()
            return self.probar(capacidad, c, seguir)

        self.assertEqual(self.ejecutar(probar=probar), "terminado")
        self.assertEqual(self.probadas, ["musica", "tts"])

    def test_cancelar_la_que_esta_en_pausa_no_corta_la_que_se_descarga(self):
        self.assertEqual(self.ejecutar(), "pendiente")
        descargas.cancelar(self.fila())
        self.assertEqual({f["entrada"]["pin"]["fuente"]["repo"]: f["estado"] for f in descargas.cola()},
                         {"org/voz": "cancelado", "org/letra": "hecho"})

    def test_lo_que_se_cancela_en_pausa_no_se_vuelve_a_bajar_hasta_que_la_persona_lo_pide(self):
        self.doblar(ejecutor, "REPASO_S", 0)
        self.assertEqual(self.ejecutar(), "pendiente")
        descargas.cancelar(self.fila())
        self.pausar = False

        self.assertEqual((self.estado("tts")["motivo"], self.estado("tts")["en_pausa"]), ("cancelada", []))
        self.assertFalse(ejecutor.revisar())
        puesta_en_marcha.seguir()   # la app al abrirse, o al reanudar otra descarga
        self.lanzar.assert_called_once()   # solo la del sí
        self.assertEqual(self.ejecutar(repaso=0), "pendiente")
        self.assertEqual(len(descargas.cola()), 2)

        puesta_en_marcha.continuar()   # «Reintentar»
        self.assertEqual(self.lanzar.call_args.kwargs, {"repaso": None})
        self.assertEqual(self.ejecutar(), "terminado")

    def test_lo_que_se_cancela_mientras_se_instala_otra_no_se_baja_en_esa_pasada(self):
        def probar(capacidad, c, seguir):
            if capacidad == "musica":
                self.pausar = False
                descargas.cancelar(self.fila())
            return self.probar(capacidad, c, seguir)

        self.assertEqual(self.ejecutar(probar=probar), "pendiente")
        self.assertEqual((self.probadas, self.estado("tts")["motivo"]), (["musica"], "cancelada"))


class TestRegistroDanado(_Base):
    def test_volver_a_elegir_arregla_un_registro_ilegible(self):
        registro = (contrato.ruta_manifiesto(), contrato.ruta_journal(), contrato.ruta_journal() + ".punto.json")
        for ruta in registro:
            with self.subTest(os.path.basename(ruta)):
                self.aceptar("tts")
                bueno = b""
                if os.path.exists(ruta):
                    with open(ruta, "rb") as f:
                        bueno = f.read()
                with open(ruta, "wb") as f:
                    f.write(b"{roto\n" + bueno)
                journal._CACHE.clear()   # lo lee otro proceso, después del corte
                self.assertFalse(ejecutor.revisar())   # el vigilante no se cae con él

                p = self.orden("plan", "--json", "--capacidades", "tts")
                r = self.orden("confirmar", "--json-stdin", entra={
                    "version_contrato": 1, "capacidades": ["tts"], "licencias": [],
                    "confirmacion": {"confirmado": True, "huella": p["huella"]}})

                self.assertIsNone(r["error"])
                self.assertEqual(self.ejecutar(), "terminado")
                self.assertEqual(self.estado("tts")["estado"], "lista")
                carpeta, nombre = os.path.split(ruta)
                self.assertTrue([n for n in os.listdir(carpeta) if n.startswith(nombre + ".corrupto-")])
            shutil.rmtree(rutas.HF_HUB)
            os.makedirs(rutas.HF_HUB)
            for otra in registro:
                if os.path.exists(otra):
                    os.unlink(otra)


class TestEspacio(_Base):
    def test_un_modelo_que_esta_en_otro_disco_no_se_copia_si_no_cabe(self):
        otra = os.path.join(self.raiz, "otro-disco")
        os.makedirs(otra)
        with open(os.path.join(otra, "model.safetensors"), "wb") as f:
            f.write(VOZ)
        self.doblar(pesos_locales, "_raices", lambda: [otra])
        self.aceptar("tts")
        adoptar = self.doblar(pesos_locales, "adoptar", mock.Mock())
        self.doblar(plan, "_libre", lambda ruta: (-1, len(VOZ) // 2))   # la biblioteca, en otro volumen y casi lleno

        self.assertEqual(self.ejecutar(), "pendiente")

        self.assertEqual((self.estado("tts")["estado"], self.estado("tts")["motivo"]), ("esperando_espacio", "espacio"))
        adoptar.assert_not_called()
        self.transferencias.assert_not_called()

    def test_dice_cuanto_falta_ahora_y_deja_de_faltar_al_hacer_sitio(self):
        self.aceptar("tts")
        libre = self.doblar(plan, "_libre", mock.Mock(return_value=(-1, 0)))
        self.assertEqual(self.ejecutar(), "pendiente")
        self.assertEqual(self.estado("tts")["faltan_bytes"], espacio.requerido_bytes(len(VOZ)))
        libre.return_value = (-1, espacio.requerido_bytes(len(VOZ)) - 100)
        self.assertEqual(self.estado("tts")["faltan_bytes"], 100)
        libre.return_value = (-1, espacio.requerido_bytes(len(VOZ)))
        self.assertEqual(self.estado("tts")["faltan_bytes"], 0)
        libre.return_value = None
        self.assertIsNone(self.estado("tts")["faltan_bytes"], "con el disco fuera no se sabe")


    def test_lo_ya_bajado_no_se_pide_dos_veces_al_disco(self):
        blob = os.path.join(hf._carpeta_repo(rutas.HF_HUB, "org/voz"), "blobs", sha(VOZ))
        os.makedirs(os.path.dirname(blob))
        with open(rangos.parcial(blob), "wb") as f:
            f.truncate(len(VOZ))
        with open(rangos.estado(blob), "w") as f:
            json.dump({"version": 2, "tam": len(VOZ), "trozo": 100, "hechos": [0, 1, 2]}, f)
        resto = len(VOZ) - 300
        self.doblar(plan, "_libre", mock.Mock(return_value=(-1, espacio.requerido_bytes(resto))))
        pide = self.doblar(descargas, "_espacio", mock.Mock())
        self.motores.add("mlx-audio")
        self.assertEqual(puesta_en_marcha.planificar(["tts"], [])["descarga_bytes"], resto)
        self.aceptar("tts")
        self.assertEqual(self.ejecutar(), "terminado")
        self.assertEqual(pide.call_args.args[0], resto, "la cola hace la misma cuenta")

    def test_si_el_disco_se_llena_a_mitad_dice_cuanto_falta_y_no_insiste(self):
        self.aceptar("tts")
        libre = self.doblar(plan, "_libre", mock.Mock(return_value=(-1, espacio.requerido_bytes(len(VOZ)))))

        def llenar(*a, **k):
            libre.return_value = (-1, 0)
            raise OSError(28, "No space left on device")

        self.transferencias.side_effect = llenar
        self.assertEqual(self.ejecutar(), "pendiente")
        fila = self.estado("tts")
        self.assertEqual((fila["motivo"], fila["faltan_bytes"]), ("espacio", espacio.requerido_bytes(len(VOZ))))
        self.assertEqual(self.transferencias.call_count, 1)


class TestMasCapaz(_Base):
    def test_con_el_ligero_ya_conversando_se_ofrece_el_mas_capaz_hasta_tenerlo(self):
        grande = b"pesos del grande " * 90
        self.contenido.update({"org/ligero": VOZ, "org/grande": grande})
        self.catalogo["candidatos"] = [candidato("ligero", "chat", "org/ligero", VOZ), candidato("grande", "chat", "org/grande", grande)]
        for perfil in self.catalogo["perfiles"].values():
            perfil.update(dict.fromkeys(catalogo.CAPACIDADES, []), chat=["grande", "ligero"])
        self.doblar(plan, "_chat_cubierto", lambda *a: None)
        altas = self.doblar(plan, "_dado_de_alta", mock.Mock(return_value=True))
        p = puesta_en_marcha.planificar(["chat"], [], ["chat"])
        puesta_en_marcha.confirmar({"version_contrato": 1, "capacidades": ["chat"], "licencias": [], "ligeras": ["chat"],
                                    "confirmacion": {"confirmado": True, "huella": p["huella"]}})
        self.assertIsNone(self.estado("chat")["mas_capaz"], "todavía no se conversa")
        self.assertEqual(self.ejecutar(), "terminado")
        self.assertEqual(self.estado("chat")["mas_capaz"], {"modelo": "Grande", "repo": "org/grande", "revision": REV, "bytes": len(grande)})
        fila = {"id": "x", "estado": "descargando", "entrada": {"origen": "hf", "repo": "org/grande", "revision": REV}}
        with mock.patch.object(descargas, "cola", lambda: [fila]):
            self.assertIsNone(self.estado("chat")["mas_capaz"], "ya se está bajando")
            fila["estado"] = "fallo"
            self.assertIsNotNone(self.estado("chat")["mas_capaz"], "si falla, se vuelve a ofrecer")
        for falta in (1, None):
            with mock.patch.object(puesta_en_marcha, "_faltan", lambda pide, falta=falta: falta):
                self.assertIsNone(self.estado("chat")["mas_capaz"], "sin sitio, o sin saberlo, no se ofrece")
        self.poner("org/grande", grande)
        altas.side_effect = lambda c: c["id"] == "ligero"
        self.assertIsNone(self.estado("chat")["mas_capaz"], "ya está en el disco, aunque su alta no saliera")

    def test_por_memoria_cada_mac_empieza_por_el_ligero_y_solo_se_ofrece_otro_si_lo_hay(self):
        self.doblar(catalogo, "_leer", _LEER_REAL)
        self.doblar(plan, "_chat_cubierto", lambda *a: None)
        esperado = {16: ("chat-gemma-4-e4b", None), 32: ("chat-gemma-4-e4b", "chat-gemma-4-12b"),
                    64: ("chat-gemma-4-12b", "chat-qwen4-35b-a3b"), 128: ("chat-gemma-4-12b", "chat-qwen4-35b-a3b")}
        for ram, (ligero, capaz) in esperado.items():
            with self.subTest(ram):
                chat = plan.planificar(["chat"], (), ["chat", "vlm"], ram_gib=ram)["capacidades"][0]
                self.assertEqual(chat["candidato"], ligero)
                self.assertEqual([o["elegida"] for o in chat["opciones"]], [False, True] if capaz else [])
                self.doblar(hardware, "perfil", lambda ram=ram: {"ram_gib": ram})
                with mock.patch.object(puesta_en_marcha, "_faltan", lambda pide: 0):
                    oferta = puesta_en_marcha._mas_capaz("chat", catalogo.candidato(ligero))
                self.assertEqual(oferta and oferta["repo"], capaz and catalogo.candidato(capaz)["fuente"]["repo"])


class TestParar(_Base):
    def test_quitar_funciona_aunque_el_sello_ya_no_valga_y_no_lo_renueva(self):
        self.aceptar("tts")
        self.ejecutar()
        self.aceptar("musica", licencias=["licencia-propia"])
        m = util.leer_json(contrato.ruta_manifiesto(), None)
        m["perfil"]["sello"] = "sello de otra clave"
        contrato.guardar(contrato.ruta_manifiesto(), m)

        r = self.orden("parar", "--json")

        self.assertEqual([c["id"] for c in r["capacidades"]], ["tts"])
        self.assertFalse(consentimiento.vigente(consentimiento.leer()))
        self.assertTrue(consentimiento.pendiente_de_confirmar(consentimiento.leer(), "voz-mini"))

    def test_quita_lo_que_falta_y_conserva_lo_que_funciona(self):
        self.aceptar("tts")
        self.ejecutar()
        self.aceptar("musica", licencias=["licencia-propia"])
        self.doblar(descargas, "lanzar_trabajador", lambda: None)
        [pin] = ejecutor.pines(catalogo.candidato("letra-mini"))
        fila = ejecutor._encolar(pin)
        medio = rangos.parcial(os.path.join(hf._carpeta_repo(rutas.HF_HUB, "org/letra"), "blobs", sha(LETRA)))
        os.makedirs(os.path.dirname(medio))
        with open(medio, "wb") as f:
            f.write(b"a medias")

        r = self.orden("parar", "--json")

        self.assertEqual((r["estado"], [c["id"] for c in r["capacidades"]]), ("terminado", ["tts"]))
        self.assertEqual(next(f["estado"] for f in descargas.cola() if f["id"] == fila), "cancelado")
        self.assertFalse(os.path.exists(medio))
        self.assertTrue(plan.pesos_completos(catalogo.candidato("voz-mini")))
        self.assertEqual(consentimiento.leer()["motores"]["requeridos"], ["mlx-audio"])
        self.assertEqual(self.ejecutar(), "terminado")
        self.assertEqual(self.probadas, ["tts"])

    def test_descartar_borra_tambien_lo_que_dejo_a_medias_una_descarga_que_fallo_y_dice_cuanto_es(self):
        self.aceptar("musica", licencias=["licencia-propia"])
        self.doblar(descargas, "lanzar_trabajador", lambda: None)
        [pin] = ejecutor.pines(catalogo.candidato("letra-mini"))
        fila = ejecutor._encolar(pin)
        descargas._actualizar(fila, estado="fallo", mensaje="disco lleno")
        medio = rangos.parcial(os.path.join(hf._carpeta_repo(rutas.HF_HUB, "org/letra"), "blobs", sha(LETRA)))
        os.makedirs(os.path.dirname(medio))
        with open(medio, "wb") as f:
            f.write(b"x" * 8192)
            f.truncate(1 << 30)   # reservado entero, con dos bloques bajados
        self.assertTrue(8192 <= self.estado("musica")["a_medias_bytes"] < 1 << 20, self.estado("musica")["a_medias_bytes"])

        self.assertEqual(self.orden("parar", "--json")["estado"], "sin_plan")
        self.assertFalse(os.path.exists(medio))

    def test_descartar_no_toca_lo_que_otra_descarga_esta_trayendo(self):
        self.aceptar("musica", licencias=["licencia-propia"])
        medio = rangos.parcial(os.path.join(hf._carpeta_repo(rutas.HF_HUB, "org/letra"), "blobs", sha(LETRA)))
        os.makedirs(os.path.dirname(medio))
        with open(medio, "wb") as f:
            f.write(b"a medias")
        self.doblar(descargas, "cola", lambda: [{"id": "otra", "estado": "descargando", "entrada": {"origen": "hf", "repo": "org/letra"}}])

        self.orden("parar", "--json")
        self.assertTrue(os.path.exists(medio))

    def tramos(self, repo, datos, hechos=1):
        """Un archivo grande a medias, como lo deja `rangos`: reservado entero, con `hechos` trozos bajados."""
        blob = os.path.join(hf._carpeta_repo(rutas.HF_HUB, repo), "blobs", sha(datos))
        os.makedirs(os.path.dirname(blob), exist_ok=True)
        with open(rangos.parcial(blob), "wb") as f:
            f.write(b"x" * 8192)
        with open(rangos.estado(blob), "w") as f:
            json.dump({"version": 2, "tam": len(datos), "trozo": 100, "hechos": list(range(hechos))}, f)
        return rangos.parcial(blob)

    def test_descartar_no_borra_lo_que_ya_estaba_a_medias_al_aceptar(self):
        medio = self.tramos("org/letra", LETRA)   # de una descarga suya que falló; su fila ya caducó en la cola
        self.aceptar("musica", licencias=["licencia-propia"])
        self.assertEqual(self.estado("musica")["a_medias_bytes"], 0, "no anuncia que borra lo que no va a borrar")
        self.aceptar("musica", licencias=["licencia-propia"])   # aceptarlo otra vez no lo hace suyo
        self.orden("parar", "--json")
        self.assertTrue(os.path.exists(medio))

    def test_descartar_no_borra_ni_cancela_lo_que_la_persona_pidio_por_su_cuenta(self):
        for estado, entrada in (("fallo", {"origen": "hf", "repo": "org/letra"}), ("cancelado", {"origen": "hf", "repo": "Org/Letra"}),
                                ("descargando", {"origen": "hf", "repo": "org/letra", "para_motor": "acemusic"})):
            with self.subTest(estado):
                self.aceptar("musica", licencias=["licencia-propia"])
                fila = descargas.encolar(entrada, {})
                descargas._actualizar(fila["id"], estado=estado)
                medio = self.tramos("org/letra", LETRA)
                self.assertEqual(self.estado("musica")["a_medias_bytes"], 0)
                self.orden("parar", "--json")
                self.assertTrue(os.path.exists(medio))
                self.assertEqual([f["estado"] for f in descargas.cola() if f["id"] == fila["id"]], [estado])
                os.unlink(medio)
                descargas._guardar([])

    def test_descartar_borra_lo_suyo_aunque_su_fila_ya_no_este_en_la_cola(self):
        self.aceptar("musica", licencias=["licencia-propia"])
        medio = self.tramos("org/letra", LETRA)
        self.assertGreater(self.estado("musica")["a_medias_bytes"], 0)
        self.orden("parar", "--json")
        self.assertFalse(os.path.exists(medio) or os.path.exists(medio + ".json"))

    def test_lo_que_ya_bajo_entero_se_dice_y_se_queda(self):
        self.aceptar("musica", licencias=["licencia-propia"])
        self.assertEqual(self.estado("musica")["enteros_bytes"], 0)
        self.poner("org/letra", LETRA)
        self.assertEqual(self.estado("musica")["enteros_bytes"], len(LETRA))
        self.orden("parar", "--json")
        self.assertEqual(pesos_locales.faltan(catalogo.candidato("letra-mini")), [])

    def test_parar_a_mitad_de_la_prueba_la_corta_y_no_queda_como_fallo(self):
        self.aceptar("tts")

        def probar(capacidad, c, seguir):
            puesta_en_marcha.parar()
            seguir()
            self.fail("siguió después de cancelar")

        self.assertEqual(self.ejecutar(probar=probar), "terminado")
        self.assertEqual(puesta_en_marcha.estado()["estado"], "sin_plan")
        vigente = journal.estado_vigente(contrato.ruta_journal())["capacidad:tts"]["estado"]
        self.assertEqual(vigente, "retirada_por_el_usuario")

        shutil.rmtree(rutas.HF_HUB)
        self.aceptar("tts")   # y se puede volver a pedir
        self.assertEqual(self.ejecutar(), "terminado")
        self.assertEqual(self.estado("tts")["estado"], "lista")


_INSTALAR_MOTOR = ejecutor._instalar_motor


if __name__ == "__main__":
    unittest.main()
