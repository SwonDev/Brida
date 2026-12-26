# portabilidad: fixture sintético — motores, carpetas y versiones inventados
"""Si un motor está, con qué versión y si arranca, según lo que hay de él en el disco. Los mismos casos los contesta Rust."""
from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2]))
from gestor_modelos import motores, motores_estado, procesos, rutas  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores  # noqa: E402

CASOS = json.loads((Path(rutas.__file__).parent / "fixtures_prueba" / "motores-en-disco.json").read_text(encoding="utf-8"))


class MotoresEnDiscoTests(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.raiz = os.path.realpath(t.name)

    def montar(self, caso: dict, casa: str) -> dict:
        def en_su_sitio(texto: str) -> str:
            return texto.replace("{casa}", casa).replace("{motores}", f"{casa}/motores")
        for ruta, que in caso["disco"].items():
            ruta = Path(en_su_sitio(ruta))
            ruta.parent.mkdir(parents=True, exist_ok=True)
            if isinstance(que, dict):
                ruta.symlink_to(que["enlace"])
            else:
                ruta.write_text("#!/bin/sh\n")
                ruta.chmod(0o755 if que == "programa" else 0o644)
        return json.loads(en_su_sitio(json.dumps(caso["motor"])))

    def test_cada_motor_esta_como_esta(self):
        for n, caso in enumerate(CASOS):
            casa = os.path.join(self.raiz, str(n))
            motor = self.montar(caso, casa)
            with self.subTest(caso["caso"]), parches_motores.parchear(motores, "registro", return_value={"uno": motor}), \
                    mock.patch.multiple(rutas, RUNTIMES=f"{casa}/motores", RUNTIMES_DEDICADOS=f"{casa}/motores"), \
                    mock.patch.object(motores_estado, "ARRANQUES", f"{casa}/no-arrancan.json"):
                if caso["no_arranca"]:
                    motores_estado.anotar_arranques({"uno": False})
                if caso["no_arranca"] == "otro":
                    Path(motores_estado.programa("uno")).write_text("#!/bin/sh\nexit 0\n")
                self.assertEqual((motores_estado.estado_programa("uno"), motores.version_instalada("uno")), (caso["estado"], caso["version"]))

    def test_la_version_en_marcha_es_la_del_programa_que_corre_y_no_la_instalada(self):
        os.makedirs(f"{self.raiz}/motores")
        for programa, dicha in ((f"{self.raiz}/motores/uno/1.9.1/motor/uno", ("uno", "1.9.1")),
                                (f"{self.raiz}/motores/uno/versiones/b13702-brida/llama-server", ("uno", "b13702-brida")),
                                (f"{self.raiz}/motores/uno/venv/bin/python3", (None, None)), ("/opt/homebrew/bin/uno", (None, None)),
                                (None, (None, None))):
            with self.subTest(programa), mock.patch.object(rutas, "RUNTIMES", f"{self.raiz}/motores"), \
                    mock.patch.object(procesos, "ruta_ejecutable", return_value=programa):
                self.assertEqual((procesos.carpeta_en_marcha(7), procesos.version_en_marcha(7)), dicha)
        self.assertIsNone(procesos.version_en_marcha(None))

    def test_uno_que_vuelve_a_arrancar_deja_de_estar_roto(self):
        casa = os.path.join(self.raiz, "vuelve")
        motor = self.montar(CASOS[0], casa)
        with parches_motores.parchear(motores, "registro", return_value={"uno": motor}), \
                mock.patch.multiple(rutas, RUNTIMES=f"{casa}/motores", RUNTIMES_DEDICADOS=f"{casa}/motores"), \
                mock.patch.object(motores_estado, "ARRANQUES", f"{casa}/no-arrancan.json"):
            for arranca, estado in ((False, "danado"), (True, "instalado")):
                motores_estado.anotar_arranques({"uno": arranca})
                self.assertEqual(motores_estado.estado_programa("uno"), estado)


if __name__ == "__main__":
    unittest.main()
