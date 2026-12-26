"""La guarda de los motores ve un nombre distinto, una cifra vieja y un motor sin decidir cómo se protege."""
import importlib.util
import unittest
from pathlib import Path

_ESPEC = importlib.util.spec_from_file_location("guarda_motores", Path(__file__).resolve().parent.parent / "guarda-motores.py")
guarda = importlib.util.module_from_spec(_ESPEC)
_ESPEC.loader.exec_module(guarda)

APP = 'static var motoresConocidos: [String: String] { [\n "uno": "ACE Music", "dos": "uzu",\n] }'
README = "# Brida\n\n### Saber qué cabe\n\nCada ficha lo dice.\n\n### 2 motores, 1 instalable\n\nBrida conoce 2 motores. Puede instalar 1.\n\nOtra cosa: 7.\n"


class TestGuardaMotores(unittest.TestCase):
    def test_todo_coincide(self):
        self.assertEqual(guarda.fallos({"uno": "ACE Music", "dos": "uzu"}, 1, APP, {"README.md": README}), [])

    def test_un_nombre_distinto_y_uno_que_falta(self):
        self.assertEqual(len(guarda.fallos({"uno": "Acemusic", "tres": "YuE"}, 1, APP, {"README.md": README})), 2)

    def test_una_cifra_vieja(self):
        self.assertEqual(len(guarda.fallos({"uno": "ACE Music", "dos": "uzu"}, 2, APP, {"README.md": README})), 1)

    def test_las_cifras_de_los_cambios_y_de_las_notas(self):
        casos = {
            "- 39 motores conocidos y 30 instalables, como uzu.": 0, "- 39 known engines, 30 of them installable, such as uzu.": 0,
            "- 收录 39 种引擎，其中 30 种可安装，例如 uzu。": 0, "- Instalar 30 motores, como uzu.": 0,
            "- 38 motores conocidos y 30 instalables, como uzu.": 1, "- 收录 39 种引擎，其中 29 种可安装，例如 uzu。": 1,
            "- Install 29 engines, such as uzu.": 1, "- Muchos motores.": 1,
        }
        for texto, cuantos in casos.items():
            with self.subTest(texto):
                self.assertEqual(len(guarda.cifras_sueltas({"CHANGELOG.md": texto}, 39, 30)), cuantos)

    def test_aplica_escribe_las_cifras_que_da_el_registro(self):
        bien = {
            "- 41 motores conocidos y 32 instalables, como uzu.": "- 41 motores conocidos y 32 instalables, como uzu.",
            "- 41 known engines, 32 of them installable, such as uzu.": "- 41 known engines, 32 of them installable, such as uzu.",
            "- 收录 41 种引擎，其中 32 种可安装，例如 uzu。": "- 收录 41 种引擎，其中 32 种可安装，例如 uzu。",
            "- Install 32 engines, such as uzu.": "- Install 32 engines, such as uzu.",
        }
        for texto, esperado in bien.items():
            with self.subTest(texto):
                self.assertEqual(guarda.escribe_cifras(texto, 41, 32), esperado)
        viejas = {
            "- 41 motores conocidos y 30 instalables, como uzu.": "- 41 motores conocidos y 32 instalables, como uzu.",
            "- 39 known engines, 30 of them installable, such as uzu.": "- 41 known engines, 32 of them installable, such as uzu.",
            "- 收录 39 种引擎，其中 30 种可安装，例如 uzu。": "- 收录 41 种引擎，其中 32 种可安装，例如 uzu。",
            "- Install 30 engines, such as uzu.": "- Install 32 engines, such as uzu.",
            "- Instalar 30 motores, como uzu.": "- Instalar 32 motores, como uzu.",
            "- 安装 30 种引擎，例如 uzu。": "- 安装 32 种引擎，例如 uzu。",
        }
        for texto, esperado in viejas.items():
            with self.subTest(texto):
                nuevo = guarda.escribe_cifras(texto, 41, 32)
                self.assertEqual(nuevo, esperado)
                self.assertEqual(guarda.cifras_sueltas({"x.md": nuevo}, 41, 32), [])
        self.assertEqual(guarda.escribe_cifras("- Muchos motores.", 41, 32), "- Muchos motores.")

    def test_un_motor_sin_decidir_como_se_protege(self):
        nombres = {"uno": "Uno", "dos": "Dos", "tres": "Tres"}
        tablas = {"VARIABLES": {"uno"}, "CON_GUARDIA": set(), "ABIERTOS": {"dos"}, "SIN_SERVIDOR": {"tres"}}
        ordenes = 'if motor == "uno":\n if motor == "dos":'
        seguridad = {"SECURITY.md": "- **Los motores que contestan sin clave:** Dos.\n- **Otra cosa:** Uno."}
        casos = {
            "bien": (nombres, tablas, ordenes, seguridad, 0),
            "nuevo en el registro": ({**nombres, "cuatro": "Cuatro"}, tablas, ordenes, seguridad, 1),
            "nuevo en el gestor": (nombres, tablas, ordenes + 'motor == "cinco"', seguridad, 1),
            "en dos tablas": (nombres, {**tablas, "CON_GUARDIA": {"uno"}}, ordenes, seguridad, 1),
            "arranca y dice que no": (nombres, tablas, ordenes + 'motor == "tres"', seguridad, 1),
            "retirado": ({"uno": "Uno", "dos": "Dos"}, tablas, ordenes, seguridad, 1),
            "abierto sin decirlo": (nombres, tablas, ordenes, {"SECURITY.md": "- **Engines that answer without a key:** none."}, 1),
            "nombre pegado al chino": (nombres, tablas, ordenes, {"SECURITY.zh-Hans.md": "- **无需密钥即可应答的引擎：** 还有Dos，它保持开放。"}, 0),
        }
        for caso, (*datos, cuantos) in casos.items():
            with self.subTest(caso):
                self.assertEqual(len(guarda.sin_proteger(*datos)), cuantos)


if __name__ == "__main__":
    unittest.main()
