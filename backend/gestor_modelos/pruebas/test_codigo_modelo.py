"""Un modelo que trae código no arranca con un motor que lo ejecutaría. Ningún caso ejecuta nada: solo se mira y se rechaza."""
from __future__ import annotations

import json
import os
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

from gestor_modelos import codigo_modelo, conversion_modelos, rutas

AQUI = Path(__file__).resolve().parent
LIB = Path(os.environ.get("GESTOR_LIB") or AQUI.parents[1])


def _servidor():
    """`mcode-servidor` como módulo, para pedirle la orden de un modelo sin arrancarlo."""
    ruta = str(LIB / "bin" / "mcode-servidor")
    especificacion = spec_from_loader("mcode_servidor_codigo", SourceFileLoader("mcode_servidor_codigo", ruta))
    modulo = module_from_spec(especificacion)
    with mock.patch("sys.argv", [ruta]):
        especificacion.loader.exec_module(modulo)
    return modulo


class CodigoDelModelo(unittest.TestCase):
    def setUp(self):
        self.sitio = tempfile.TemporaryDirectory(dir=os.environ.get("BRIDA_TMP") or None)
        self.addCleanup(self.sitio.cleanup)

    def _modelo(self, archivos: dict, nombre: str = "modelo") -> str:
        carpeta = Path(self.sitio.name) / nombre
        for archivo, contenido in archivos.items():
            (carpeta / archivo).parent.mkdir(parents=True, exist_ok=True)
            (carpeta / archivo).write_text(json.dumps(contenido), encoding="utf-8")
        return str(carpeta)

    def test_que_archivo_se_ejecutaria(self):
        for n, caso in enumerate(json.loads((AQUI / "datos_codigo_modelo.json").read_text(encoding="utf-8"))):
            with self.subTest(caso=caso["nombre"]):
                self.assertEqual(codigo_modelo.archivo_con_codigo(self._modelo(caso["archivos"], str(n))), caso["codigo"])

    def test_una_configuracion_enorme_no_pasa_por_vacia(self):
        carpeta = self._modelo({"config.json": {"model_file": "x.py"}})
        with mock.patch.object(codigo_modelo, "_MAX_JSON", 5):
            self.assertEqual(codigo_modelo.archivo_con_codigo(carpeta), "config.json")

    def test_ningun_motor_de_python_lo_arranca(self):
        servidor = _servidor()
        carpeta = self._modelo({"config.json": {"model_file": "x.py"}, "x.py": ""})
        for motor in ("mlx", "mtplx", "omlx", "mlx-vlm", "vllm-mlx", "rapid-mlx", "megakernel", "acestep", "motor-nuevo"):
            for spec in ({"ruta": carpeta}, {"ruta": "/no/existe", "extra_args": ["--draft-model", carpeta]}):
                with self.subTest(motor=motor, spec=spec), self.assertRaises(RuntimeError) as rechazo:
                    servidor.Gestor.comando_backend(mock.MagicMock(_spec_con_perfil=lambda _i, s: s, catalogo={}), "m",
                                                    {"motor": motor, "binario": "/bin/echo", **spec}, 1)
                self.assertIn("x.py", str(rechazo.exception))
        self.assertIsNone(codigo_modelo.motivo("m", {"motor": "llamacpp", "pesos": carpeta}))
        self.assertIsNone(codigo_modelo.motivo("m", {"motor": "nuevo", "adaptador": "generico", "ruta": carpeta}))

    def test_no_se_puede_pedir_confianza_en_los_argumentos(self):
        self.assertIn("--trust-remote-code",
                      codigo_modelo.motivo("m", {"motor": "omlx", "ruta": "/no", "extra_args": ["--trust-remote-code"]}))

    def test_un_mlx_lm_que_no_pregunta_no_sirve(self):
        paquete = Path(self.sitio.name) / "mlx_lm"
        paquete.mkdir()
        (paquete / "__init__.py").write_text("")
        for firma, vale in (("model_path, lazy=False", False), ("model_path, trust_remote_code=False", True)):
            with self.subTest(firma=firma), mock.patch.dict(os.environ, PYTHONPATH=self.sitio.name):
                (paquete / "utils.py").write_text(f"def load_model({firma}): pass\n")
                self.assertIs(codigo_modelo.mlx_lm_pregunta(rutas.PYTHON_CONTROL), vale)

    def test_tampoco_se_convierte(self):
        carpeta = self._modelo({"config.json": {"auto_map": {"AutoModel": "m.M"}}, "m.py": ""})
        with mock.patch.object(conversion_modelos, "_dentro_de_raiz", lambda _r: True):
            plan = conversion_modelos.planificar({"version_contrato": 1, "origen": carpeta, "formato": "mlx",
                                                  "cuantizacion": "4bit"})
        self.assertEqual(plan["error"]["codigo"], "codigo")
        self.assertIn("m.py", plan["error"]["mensaje"])


if __name__ == "__main__":
    unittest.main()
