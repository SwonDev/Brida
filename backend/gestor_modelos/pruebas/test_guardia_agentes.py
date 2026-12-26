"""Guardia de LaunchAgents: ni /usr/bin/env como programa ni etiquetas temporales nuestras (causa de la avalancha de avisos
«env puede ejecutarse en segundo plano»). Plists sintéticos en una carpeta temporal de DiscoTrabajo."""
import os
import plistlib
import tempfile
import unittest

from gestor_modelos import guardia_agentes as g, rutas

NVME_PRUEBAS = rutas.NVME_PRUEBAS


class TestGuardiaAgentes(unittest.TestCase):
    def setUp(self):
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=NVME_PRUEBAS)

    def tearDown(self):
        self.tmp.cleanup()

    def _plist(self, nombre, datos):
        with open(os.path.join(self.tmp.name, nombre), "wb") as f:
            plistlib.dump(datos, f)

    def test_detecta_env_y_etiquetas_temporales(self):
        self._plist("org.ejemplo.modelo.x.plist", {"Label": "org.ejemplo.modelo.x",
                                                 "ProgramArguments": ["/Applications/A.app/Contents/MacOS/a", "b"]})
        self._plist("org.ejemplo.deepseek-env.plist", {"Label": "org.ejemplo.deepseek-env",
                                                     "ProgramArguments": ["/bin/sh", "-c", "true"]})
        self._plist("com.gestor-modelos.brida-sandbox-ca68c75721f94ccdbbb4f804886084fc.plist", {
            "Label": "com.gestor-modelos.brida-sandbox-ca68c75721f94ccdbbb4f804886084fc",
            "ProgramArguments": ["/usr/bin/env", "-i", "PATH=/usr/bin", "/usr/bin/sandbox-exec"]})
        self._plist("org.ajeno.plist", {"Label": "org.ajeno", "Program": "/usr/bin/env"})
        self._plist("roto.plist", {})
        with open(os.path.join(self.tmp.name, "basura.plist"), "w") as f:
            f.write("no es un plist")
        p = g.revisar(self.tmp.name)
        self.assertEqual(sorted((x["label"], x["nuestro"]) for x in p), [
            ("com.gestor-modelos.brida-sandbox-ca68c75721f94ccdbbb4f804886084fc", True),
            ("com.gestor-modelos.brida-sandbox-ca68c75721f94ccdbbb4f804886084fc", True),
            ("org.ajeno", False)])
        self.assertIn("/usr/bin/env", g.texto(p))

    def test_sin_problemas_y_carpeta_ausente(self):
        self._plist("org.ejemplo.modelos-vigilante.plist", {"Label": "org.ejemplo.modelos-vigilante",
                                                          "ProgramArguments": ["/opt/homebrew/bin/python3.12", "v"]})
        self.assertEqual(g.revisar(self.tmp.name), [])
        self.assertEqual(g.revisar(os.path.join(self.tmp.name, "no-existe")), [])


if __name__ == "__main__":
    unittest.main()
