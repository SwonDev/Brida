# portabilidad: fixture sintético — rutas inventadas que no existen
"""El cerrojo de `pruebas/__init__.py`: nada se borra ni se mueve fuera de los temporales."""
import os
import shutil
import tempfile
import unittest

AJENA = "/Volumes/disco-inventado/huggingface/hub"


class TestCerrojo(unittest.TestCase):
    def test_fuera_de_los_temporales_no_se_borra_ni_se_mueve(self):
        propia = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, propia, True)
        for intento in (lambda: shutil.rmtree(AJENA, ignore_errors=True), lambda: os.remove(AJENA),
                        lambda: os.rmdir(AJENA), lambda: os.rename(AJENA, propia + "/x"),
                        lambda: os.replace(propia + "/x", AJENA), lambda: shutil.move(AJENA, propia)):
            with self.assertRaisesRegex(RuntimeError, "no es suyo"):
                intento()

    def test_un_enlace_a_otra_carpeta_no_es_una_puerta(self):
        propia = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, propia, True)
        os.symlink("/usr/lib", propia + "/enlace")
        with self.assertRaisesRegex(RuntimeError, "no es suyo"):
            os.remove(propia + "/enlace/nada")
        os.remove(propia + "/enlace")   # el enlace sí es suyo

    def test_dentro_se_borra_con_normalidad(self):
        propia = tempfile.mkdtemp()
        os.makedirs(propia + "/a/b")
        open(propia + "/a/b/c", "w").close()
        os.replace(propia + "/a/b/c", propia + "/a/d")
        shutil.rmtree(propia)
        self.assertFalse(os.path.exists(propia))


if __name__ == "__main__":
    unittest.main()
