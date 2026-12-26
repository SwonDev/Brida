"""El inventario GGUF es de solo lectura y no sigue enlaces simbólicos."""
from __future__ import annotations

import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import candidatos_auto, gguf_locales, lmstudio, rutas
from gestor_modelos.pruebas import casos_deteccion as banco
NVME_PRUEBAS = rutas.NVME_PRUEBAS


class TestGGUFLocales(unittest.TestCase):
    def test_la_cuantizacion_sale_de_la_cabecera_y_no_del_nombre(self):
        with tempfile.TemporaryDirectory(dir=NVME_PRUEBAS) as raiz:
            ruta = os.path.join(raiz, "Q8_0.gguf")
            with open(ruta, "wb") as f:
                f.write(banco.gguf(tipo_archivo=12))
            modelo = gguf_locales.explorar([("fixture", raiz)])['modelos'][0]
            self.assertEqual(modelo["cuantizacion"], "Q3_K_M")
            self.assertIn("GGUF Q3_K_M", modelo["explicación"])

    def test_un_trozo_sin_metadatos_toma_su_cuantizacion_del_nombre(self):
        with tempfile.TemporaryDirectory(dir=NVME_PRUEBAS) as raiz:
            with open(os.path.join(raiz, "Uno-Q4_K_M-00002-of-00002.gguf"), "wb") as f:
                f.write(banco.gguf(None, None, trozo=(1, 2)))
            modelo = gguf_locales.explorar([("fixture", raiz)])["modelos"][0]
            self.assertEqual(modelo["cuantizacion"], "Q4_K_M")

    def test_lista_solo_archivos_regulares_y_no_modifica_ni_sigue_enlaces(self):
        with tempfile.TemporaryDirectory(dir=NVME_PRUEBAS) as raiz, \
                tempfile.TemporaryDirectory(dir=NVME_PRUEBAS) as externo:
            modelo = os.path.join(raiz, "Q4_K_M.gguf")
            with open(modelo, "wb") as f:
                f.write(banco.gguf())
            alias = os.path.join(raiz, "alias.gguf")
            os.symlink(modelo, alias)
            with open(os.path.join(raiz, "README.md"), "w", encoding="utf-8") as f:
                f.write("no es un peso")
            destino = os.path.join(externo, "oculto.gguf")
            with open(destino, "wb") as f:
                f.write(b"no se enumera")
            enlace = os.path.join(raiz, "enlace.gguf")
            os.symlink(destino, enlace)
            sub = os.path.join(raiz, "sub")
            os.symlink(externo, sub)
            antes = os.stat(modelo).st_mtime_ns
            r = gguf_locales.explorar([("fixture", raiz)])
            self.assertEqual(len(r["modelos"]), 1)
            self.assertIn(r["modelos"][0]["ruta"], (modelo, alias))
            self.assertTrue(r["solo_lectura"])
            self.assertEqual(os.stat(modelo).st_mtime_ns, antes)

    def test_limite_validado(self):
        with self.assertRaises(ValueError):
            gguf_locales.explorar([], limite=0)


class TestRutaLMStudioUnificada(unittest.TestCase):
    """El escaneo GGUF usa la ruta que resuelve lmstudio.py."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="gguf-lm-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.tmp, True)
        # Esta clase parchea rutas.aislado a False y el escáner recorre el camino real; la
        # casa del proceso y las raíces de caché quedan fijadas a fixtures dentro de self.tmp
        # para no mirar la casa real fuera de la suite.
        casa = os.path.join(self.tmp, "casa")
        os.makedirs(casa)
        os.makedirs(os.path.join(self.tmp, "hf"))
        os.makedirs(os.path.join(self.tmp, "llamacpp"))
        parche = mock.patch.dict(os.environ, {
            "HOME": casa,
            "HF_HUB_CACHE": os.path.join(self.tmp, "hf"),
            "LLAMA_CACHE": os.path.join(self.tmp, "llamacpp"),
            "MODELS_DIRECTORY": "",
        })
        parche.start()
        self.addCleanup(parche.stop)

    def _casa_lmstudio(self, crudo=None):
        """Casa falsa de LM Studio: carpeta propia con un GGUF y su JSON interno."""
        raiz = os.path.join(self.tmp, "lmstudio")
        interno = os.path.join(raiz, ".internal")
        os.makedirs(interno)
        propios = os.path.join(self.tmp, "propios")
        os.makedirs(propios)
        with open(os.path.join(propios, "m.gguf"), "wb") as f:
            f.write(banco.gguf())
        with open(os.path.join(interno, "models-dir.json"), "w", encoding="utf-8") as f:
            f.write(crudo if crudo is not None else json.dumps({"path": propios}))
        return raiz, propios

    def test_se_escane_la_resuelta_y_la_raiz_legada_de_lmstudio(self):
        """La raíz antigua de las instalaciones antiguas se sigue escaneando junto a la
        configurada y la actual (autodetección); la prueba que la excluía se invierte."""
        raiz, propios = self._casa_lmstudio()
        legada = os.path.join(os.environ["HOME"], "Library", "Application Support",
                              "LM Studio", "models")
        os.makedirs(legada)
        with open(os.path.join(legada, "legado.gguf"), "wb") as f:
            f.write(banco.gguf())
        with mock.patch.object(rutas, "aislado", lambda: False), \
                mock.patch.dict(os.environ, {"LMSTUDIO_HOME": raiz}):
            roots, avisos = gguf_locales._rutas_configuradas()
            r = gguf_locales.explorar(roots)
        self.assertIn(("LM Studio", os.path.realpath(propios)), roots)
        self.assertIn(("LM Studio", os.path.realpath(legada)), roots)
        self.assertEqual(avisos, [])
        self.assertEqual([m["nombre"] for m in r["modelos"]], ["legado.gguf", "m.gguf"])

    def test_formato_cambiado_viaja_como_aviso_sin_romper_el_escaneo(self):
        raiz, _propios = self._casa_lmstudio(crudo="{roto")
        predeterminada = os.path.join(raiz, "models")
        os.makedirs(predeterminada)
        with open(os.path.join(predeterminada, "m.gguf"), "wb") as f:
            f.write(banco.gguf())
        with mock.patch.object(rutas, "aislado", lambda: False), \
                mock.patch.dict(os.environ, {"LMSTUDIO_HOME": raiz}):
            roots, avisos = gguf_locales._rutas_configuradas()
        self.assertTrue(avisos)
        self.assertIn("cambió el formato", avisos[0])
        self.assertIn(("LM Studio", os.path.realpath(predeterminada)), roots)

    def test_explorar_descubre_en_la_carpeta_personalizada(self):
        raiz, propios = self._casa_lmstudio()
        with mock.patch.object(rutas, "aislado", lambda: False), \
                mock.patch.dict(os.environ, {"LMSTUDIO_HOME": raiz}):
            roots, _avisos = gguf_locales._rutas_configuradas()
        r = gguf_locales.explorar(roots)
        lm = next(m for m in r["modelos"] if m["nombre"] == "m.gguf")
        self.assertEqual(lm["fuente"], "LM Studio")
        self.assertEqual(lm["formato"], "gguf")
        self.assertEqual(r["avisos"], [])

    def test_explorar_con_raices_explicitas_no_da_avisos(self):
        r = gguf_locales.explorar([("fixture", self.tmp)])
        self.assertEqual(r["avisos"], [])

    def test_carpeta_personalizada_con_guisapo_se_escanea(self):
        """La carpeta configurada con `~` se expande contra la casa del proceso (HOME
        parcheado a self.tmp) y el escaneo la descubre."""
        raiz = os.path.join(self.tmp, "lmstudio-guisapo")
        os.makedirs(os.path.join(raiz, ".internal"))
        propios = os.path.join(self.tmp, "propios-guisapo")
        os.makedirs(propios)
        with open(os.path.join(propios, "m.gguf"), "wb") as f:
            f.write(banco.gguf())
        with open(os.path.join(raiz, ".internal", "models-dir.json"), "w", encoding="utf-8") as f:
            f.write(json.dumps({"path": "~/propios-guisapo"}))
        with mock.patch.dict(os.environ, {"HOME": self.tmp}):
            resueltas = lmstudio.resuelve_modelos(raiz)
        self.assertEqual(resueltas["fuente"], "configurada")
        self.assertEqual(resueltas["ruta"], os.path.realpath(propios))
        r = gguf_locales.explorar([("LM Studio", resueltas["ruta"])])
        self.assertEqual([m["nombre"] for m in r["modelos"]], ["m.gguf"])
        self.assertEqual(r["avisos"], [])


class TestContratoCandidatos(unittest.TestCase):
    """Contrato común de las AUTO-*: cada candidato sale con la forma de `candidatos_auto`."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="gguf-contrato-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_cada_candidato_lleva_la_forma_comun(self):
        raiz = os.path.join(self.tmp, "raiz")
        os.makedirs(raiz)
        ruta = os.path.join(raiz, "m.gguf")
        with open(ruta, "wb") as f:
            f.write(banco.gguf())
        r = gguf_locales.explorar([("LM Studio", raiz)])
        self.assertEqual(len(r["modelos"]), 1)
        m = r["modelos"][0]
        for campo in candidatos_auto.CAMPOS:
            self.assertIn(campo, m)
        st = os.stat(ruta)
        self.assertEqual(m["origen"], "LM Studio")
        self.assertEqual(m["formato"], "gguf")
        self.assertEqual(m["ruta_real"], os.path.realpath(ruta))
        self.assertEqual(m["identidad"], {"dispositivo": st.st_dev, "inodo": st.st_ino,
                                          "tamaño": st.st_size, "mtime": st.st_mtime})
        self.assertEqual(m["componentes"], [ruta])
        self.assertFalse(m["verificado"])
        self.assertTrue(m["adoptable"])
        self.assertIsInstance(m["explicación"], str)
        self.assertTrue(m["explicación"].strip())
        # Las claves que ya consume la app no se pierden.
        self.assertEqual(m["ruta"], ruta)
        self.assertEqual(m["nombre"], "m.gguf")
        self.assertEqual(m["fuente"], "LM Studio")
        self.assertEqual(m["bytes"], st.st_size)

    def test_sin_permiso_de_lectura_no_es_adoptable(self):
        raiz = os.path.join(self.tmp, "sin-acceso")
        os.makedirs(raiz)
        ruta = os.path.join(raiz, "m.gguf")
        with open(ruta, "wb") as f:
            f.write(banco.gguf())
        os.chmod(ruta, 0o000)
        r = gguf_locales.explorar([("fixture", raiz)])
        self.assertEqual(len(r["modelos"]), 1)
        m = r["modelos"][0]
        self.assertFalse(m["adoptable"])
        self.assertIn("no adoptable", m["explicación"])
        os.chmod(ruta, 0o600)


if __name__ == "__main__":
    unittest.main()
