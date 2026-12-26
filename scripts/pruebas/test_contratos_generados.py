"""El paso `contratos` cae si lo que la app lee del catálogo del servicio no está al día, aunque el registro esté bien."""
from __future__ import annotations

import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
CORE = Path("App/Sources/GestorModelosCore")
HERRAMIENTAS = CORE / "Resources/herramientas-brida.json"
CATALOGO = Path("App/Tests/GestorModelosTests/Fixtures/catalogo_operaciones_backend.json")


class TestContratosGenerados(unittest.TestCase):
    def setUp(self):
        self.raiz = Path(tempfile.mkdtemp(prefix="contratos-"))
        self.addCleanup(shutil.rmtree, self.raiz, True)
        for carpeta in ("backend", "scripts"):
            (self.raiz / carpeta).symlink_to(REPO / carpeta)
        for carpeta in (CORE / "Contratos", Path("App/scripts")):
            shutil.copytree(REPO / carpeta, self.raiz / carpeta)
        for archivo in (HERRAMIENTAS, CATALOGO, Path("docs/CONTRATOS.md")):
            (self.raiz / archivo).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REPO / archivo, self.raiz / archivo)

    def _paso(self) -> subprocess.CompletedProcess:
        return subprocess.run(["bash", str(REPO / "scripts/ci-pasos.sh"), "contratos", str(self.raiz)], capture_output=True, text=True,
                              timeout=120)

    def test_al_dia_pasa(self):
        r = self._paso()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_un_campo_que_falta_no_pasa(self):
        datos = json.loads((self.raiz / HERRAMIENTAS).read_text(encoding="utf-8"))
        for herramienta in datos["herramientas"]:
            del herramienta["de_fuera"]
        (self.raiz / HERRAMIENTAS).write_text(json.dumps(datos, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        r = self._paso()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("generar-catalogo-operaciones.py", r.stderr)


if __name__ == "__main__":
    unittest.main()
