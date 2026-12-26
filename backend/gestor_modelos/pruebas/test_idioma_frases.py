"""Las respuestas del servicio salen en el idioma de la orden sin tocar lo que lee el programa."""

import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import idioma, idioma_frases, identidad

BACKEND = Path(__file__).resolve().parents[2]


class TestFrases(unittest.TestCase):
    def test_los_casos_comunes_con_rust(self):
        casos = json.loads(Path(__file__).with_name("frases_casos.json").read_text(encoding="utf-8"))
        for espanol, ingles, chino in casos:
            with self.subTest(espanol=espanol):
                self.assertEqual(idioma_frases.traducir(espanol, "en"), ingles)
                self.assertEqual(idioma_frases.traducir(espanol, "zh-Hans"), chino)
                self.assertEqual(idioma_frases.traducir(espanol, "es"), espanol)

    def test_solo_cambia_lo_que_lee_la_persona(self):
        datos = {"estado": "el motor no arrancó", "error": {"codigo": "el motor no arrancó", "mensaje": "el motor no arrancó"},
                 "pasos": ["el motor no arrancó", 3, None], "huella": "abc"}
        dicho = idioma_frases.respuesta(datos, "en")
        self.assertEqual(dicho, {"estado": "el motor no arrancó",
                                 "error": {"codigo": "el motor no arrancó", "mensaje": "the engine didn’t start"},
                                 "pasos": ["the engine didn’t start", 3, None], "huella": "abc"})
        self.assertIs(idioma_frases.respuesta(datos, "es"), datos)
        self.assertEqual(datos["pasos"][0], "el motor no arrancó")

    def test_un_texto_a_medias_no_se_da_por_conocido(self):
        self.assertIsNone(idioma_frases.conocida("el motor no arrancó. La luna es de queso", "en"))
        self.assertEqual(idioma_frases.conocida("falta el prompt; el motor no arrancó", "en"),
                         "the prompt is missing; the engine didn’t start")

    def test_un_texto_con_la_misma_cola_repetida_no_se_eterniza(self):
        for texto in ("x: a" + " no está instalado está dañado" * 23, ": ".join(f"cosa {i} está dañado" for i in range(23))):
            inicio = time.monotonic()
            idioma_frases.traducir.__wrapped__(texto, "en")
            self.assertLess(time.monotonic() - inicio, 2)

    def test_lo_que_escriben_otros_no_se_toca(self):
        datos = {"texto": "el motor no arrancó", "titulo": "Falta el prompt. Un cuento de barcos", "nombre": "por amor",
                 "resumen": "2 menciones en 7 días; la más reciente: No cabe. Falta el prompt para mi barco",
                 "avisos": [{"texto": "el motor no arrancó", "severidad": "error"}]}
        dicho = idioma_frases.respuesta(datos, "en")
        self.assertEqual({k: dicho[k] for k in ("texto", "titulo", "nombre")}, {k: datos[k] for k in ("texto", "titulo", "nombre")})
        self.assertTrue(dicho["resumen"].endswith("No cabe. Falta el prompt para mi barco"), dicho["resumen"])
        self.assertNotIn("menciones", dicho["resumen"])
        self.assertEqual(dicho["avisos"][0]["texto"], "the engine didn’t start")

    def test_una_palabra_suelta_es_un_codigo_salvo_en_su_campo(self):
        datos = {"motivo": "memoria", "paso": "generando", "error": {"mensaje": "necesita 3 GB (medido)"}}
        dicho = idioma_frases.respuesta(datos, "en")
        self.assertEqual((dicho["motivo"], dicho["paso"]), ("memoria", "generating"))

    def test_lo_que_no_pudo_un_actualizador_se_dice_en_los_tres_idiomas(self):
        """La guarda de frases no lee estos programas: si una frase cambia solo en el catálogo, se queda en español."""
        hallados = 0
        for orden in ("qwegn-actualizar", "splash-actualizar", "omlx-actualizar", "motores-registro-actualizar"):
            for linea in re.findall(r'print\(f"([^"\n]*: no (?:se )?(?:pud|pued)\w+ (?:consultar|leer)[^"\n]*)"', (BACKEND / "bin" / orden).read_text("utf-8")):
                texto = re.sub(r"\{[^{}]*\}", "X1", linea)
                hallados += 1
                for codigo in ("en", "zh-Hans"):
                    with self.subTest(orden=orden, texto=texto, codigo=codigo):
                        self.assertIsNotNone(idioma_frases.conocida(texto, codigo))
        self.assertGreaterEqual(hallados, 5)

    def test_cada_frase_se_reconoce_a_si_misma(self):
        """Ninguna frase del catálogo tapa a otra: con sus huecos llenos, cada una da su propia traducción."""
        for archivo in sorted(Path(idioma_frases.CARPETA).glob("*.json")):
            for espanol, dichos in json.loads(archivo.read_text(encoding="utf-8")).items():
                llena = [re.sub(r"\{(\d+)\}", r"xq\1", texto) for texto in (espanol, *dichos)]
                for codigo, esperado in zip(idioma_frases.CODIGOS, llena[1:], strict=True):
                    dicho = idioma_frases._frase(llena[0], codigo, 0)
                    if dicho != esperado:
                        with self.subTest(archivo=archivo.name, espanol=espanol, codigo=codigo):
                            self.assertEqual(dicho, esperado)

    def _orden(self, codigo: str, guion: str, *orden: str) -> str:
        """Lo que escribe `guion` con `m`, los nombres de `modelos-control`, en una orden con ese idioma."""
        r = subprocess.run(
            [sys.executable, "-c", "import json, os, runpy, sys\n"
             f"m = runpy.run_path({str(BACKEND / 'bin' / 'modelos-control')!r}, run_name='orden')\n" + guion, *orden],
            capture_output=True, text=True, timeout=60, cwd=os.environ["HOME"],
            env={**os.environ, "BRIDA_IDIOMA_ORDEN": codigo, "BRIDA_DERIVADO": "1", "PYTHONPATH": str(BACKEND),
                 "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertTrue(r.stdout, r.stderr[-600:])
        return r.stdout

    def test_la_orden_real_contesta_en_su_idioma(self):
        for codigo, esperado, dicho in (("es", "el motivo no es válido", "Proceso cerrado"),
                                        ("en", "the reason isn’t valid", "Process closed"),
                                        ("zh-Hans", "原因无效", "进程已关闭")):
            with self.subTest(codigo=codigo):
                self.assertEqual(json.loads(self._orden(
                    codigo, "sys.stdout.write(m['_json']({'motivo': 'el motivo no es válido'}))")), {"motivo": esperado})
                self.assertEqual(self._orden(codigo, "m['_di']('Proceso cerrado')").strip(), dicho)

    def test_dentro_de_una_orden_todo_esta_en_espanol(self):
        """Los planes, los estados y lo que lee de otra orden no dependen del idioma: la huella es la misma en los tres."""
        guion = ("from gestor_modelos import autopiloto, idioma\n"
                 "idioma.atender_orden()\n"
                 "g = {'elementos': [], 'dependencias': [], 'bloqueos': [autopiloto._bloqueo('sin_motor', 'x', "
                 "idioma.texto('motor_no_instalable'))]}\n"
                 "hijo = os.environ['BRIDA_IDIOMA_ORDEN']\n"
                 "print(autopiloto.huella(autopiloto._canonico({'tipo': 'modelo'}, g, [])), hijo, idioma.de_la_orden(), "
                 "idioma.de_la_persona(), sep='|')")
        dichos = {codigo: self._orden(codigo, guion).strip().split("|") for codigo in ("es", "en", "zh-Hans")}
        self.assertEqual(len({huella for huella, *_ in dichos.values()}), 1, dichos)
        self.assertEqual({codigo: resto for codigo, (_, *resto) in dichos.items()},
                         {codigo: ["es", codigo, codigo] for codigo in dichos})

    def test_lo_que_se_redacta_para_la_persona_sale_en_su_idioma_dentro_de_una_orden(self):
        guion = ("from gestor_modelos import aprovision_prueba, cua_cliente, idioma\n"
                 "idioma.atender_orden()\n"
                 "aprovision_prueba.PRUEBAS = {'x': lambda c, seguir: idioma.texto('prueba_chat')}\n"
                 "class Sesion(cua_cliente.Supervisor):\n"
                 "    def __init__(self): pass\n"
                 "    def responder(self, peticion): return {'accion': idioma.texto('mac_contenido')}\n"
                 "import socket\n"
                 "a, b = socket.socketpair()\n"
                 "a.sendall(b'{}\\n')\n"
                 "Sesion()._conexion(b)\n"
                 "previa = json.loads(a.makefile().readline())['datos']['accion']\n"
                 "print(json.dumps([aprovision_prueba.probar('x', {}), previa, idioma.texto('prueba_chat')]))")
        for codigo in ("en", "zh-Hans"):
            with self.subTest(codigo=codigo):
                self.assertEqual(json.loads(self._orden(codigo, guion)),
                                 [idioma.texto("prueba_chat", codigo=codigo), idioma.texto("mac_contenido", codigo=codigo),
                                  idioma.texto("prueba_chat", codigo="es")])

    def test_un_servicio_sin_idioma_notifica_en_el_de_la_persona(self):
        sin_idioma = {k: v for k, v in os.environ.items() if not k.startswith(("BRIDA_IDIOMA", "LC_", "LANG"))}
        for brida, mac, esperado in ((["zh-Hans"], ["es-ES"], "zh-Hans"), (None, ["en-GB", "es-ES"], "en"),
                                     (None, ["fr-FR", "zh-Hans-CN"], "zh-Hans"), (None, ["fr-FR"], "es"), (None, None, "es")):
            with self.subTest(brida=brida, mac=mac), tempfile.TemporaryDirectory() as home:
                carpeta = Path(home, "Library", "Preferences")
                carpeta.mkdir(parents=True)
                for dominio, idiomas in ((identidad.POR_OMISION, brida), (".GlobalPreferences", mac)):
                    if idiomas:
                        (carpeta / f"{dominio}.plist").write_bytes(plistlib.dumps({"AppleLanguages": idiomas}))
                with mock.patch.dict(os.environ, {**sin_idioma, "HOME": home}, clear=True), \
                        mock.patch.object(identidad, "app_contenedora", return_value=None), \
                        mock.patch.object(idioma, "_locale_del_sistema", return_value=None):
                    self.assertEqual(idioma.de_la_persona(), esperado)
                    self.assertEqual(idioma_frases.para_la_persona("el motor no arrancó"),
                                     idioma_frases.traducir("el motor no arrancó", esperado))

    def test_un_plan_tiene_la_misma_huella_en_los_tres_idiomas(self):
        orden = ("autoaprovision", "plan", "--json", "--capacidades", "tts")
        planes = [json.loads(self._orden(codigo, "sys.argv[0] = 'modelos-control'\nm['main']()", *orden))
                  for codigo in ("es", "en", "zh-Hans")]
        huellas = {plan["huella"] for plan in planes}
        self.assertEqual(len(huellas), 1, planes[0])
        self.assertTrue(huellas.pop().startswith("sha256:"))


if __name__ == "__main__":
    unittest.main()
