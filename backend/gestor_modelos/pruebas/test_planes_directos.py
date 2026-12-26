"""Regresiones de la prueba real de punta a punta. Sin red, sin procesos reales y sin tocar el estado: todo con
dobles."""
from __future__ import annotations

import io
import os
import sys
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import app_api, ejecutar_plan, mantenimiento_app as ma   # noqa: E402


class Api:
    def __init__(self, resultado):
        self.llamadas, self.resultado = [], resultado

    def evaluar(self, *a, **k):
        self.llamadas.append((a, k))
        return self.resultado


def compatibilidad(archivo, formato, api, **mas):
    preparado = {"origen": "hf", "bytes": 2 ** 30, "clasificacion": {"formato": formato, "tipo": "chat"},
                 "plan": {"archivos": [archivo], "bytes": 2 ** 30},
                 "archivos_info": [{"ruta": archivo, "tam": 2 ** 30}], **mas}
    return app_api._compatibilidad(*app_api._encaje_del_plan(preparado, api=api))


class TestB2Compatibilidad(unittest.TestCase):
    def test_llega_el_config_y_su_contexto(self):
        api = Api({"cabe": True, "kv_fuente": "config", "motivo": "cabe"})
        cfg = {"num_hidden_layers": 24, "max_position_embeddings": 32768}
        r = compatibilidad("m.safetensors", "mlx", api, config=cfg)
        (config, _pesos, contexto, _motor, _perfil, _calibra), kw = api.llamadas[0]
        self.assertEqual((config, contexto, kw, r["cabe_ahora"]), (cfg, 32768, {}, True))

    def test_gguf_sin_config_usa_la_cota_y_sin_kv_no_se_sabe(self):
        api = Api({"cabe": False, "kv_fuente": "sin datos: falta num_hidden_layers", "motivo": "no se puede"})
        r = compatibilidad("m.gguf", "gguf", api)
        self.assertEqual(api.llamadas[0][1], {"kv_kib": 32})
        self.assertEqual(api.llamadas[0][0][2], 32768)   # nunca 0
        self.assertIsNone(r["cabe_ahora"])


class TestB2Archivos(unittest.TestCase):
    def test_tamano_de_los_archivos_de_hf(self):
        r = app_api._archivos({"archivos_info": [{"ruta": "q8.gguf", "tam": 675715672, "sha256": "b" * 64}]})
        self.assertEqual(r[0]["bytes"], 675715672)


class TestB10Trabajador(unittest.TestCase):
    def test_el_hijo_encuentra_el_paquete(self):
        with mock.patch("subprocess.Popen") as popen:
            ma._lanzar_trabajador(["python", "-m", "gestor_modelos.mantenimiento_app", "--job", "x"])
        env = popen.call_args.kwargs["env"]
        raiz = os.path.dirname(os.path.dirname(os.path.abspath(ma.__file__)))   # la raíz del paquete que se ejecuta
        self.assertEqual(env["PYTHONPATH"].split(os.pathsep)[0], raiz)

    def test_trabajo_con_el_proceso_muerto_es_fallido(self):
        class TM:
            leer = staticmethod(lambda j: {"id": j, "tipo": "verificar_modelo", "estado": "en_curso",
                                           "meta": {"fase": "aceptado"}})
            vivo = staticmethod(lambda t: False)
        sal = ma.estado("x", trabajos_mod=TM)
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("fallido", "trabajador"))

    def test_verificar_solo_lo_descargado(self):
        import hashlib
        datos = b"pesos"
        info = {"archivos": [{"ruta": "q8.gguf", "tam": len(datos), "sha256": hashlib.sha256(datos).hexdigest()},
                             {"ruta": "q4.gguf", "tam": 10, "sha256": "0" * 64}]}
        d = ma.Deps(catalogo=lambda: {"m": {"origen_descarga": {"fuente": "huggingface", "repo": "o/r",
                                                                        "commit": "a" * 40}}},
                            info=lambda *a: info, credencial=lambda p: None, cache="/no/existe",
                            abrir=lambda ruta: io.BytesIO(datos), existe=lambda ruta: ruta.endswith("q8.gguf"))
        sal, meta = {"estado": "ejecutando", "error": None}, {}
        ma._correr_verificar(sal, meta, None, "x", d, {"modelo_id": "m"}, lambda *a, **k: None, lambda: None)
        self.assertIsNone(sal["error"])
        self.assertEqual(meta["verificacion"], {"archivos": 1, "verificados": 1, "bytes_leidos": len(datos),
                                                "no_descargados": 1})


class TestB8ProgresoPorArchivo(unittest.TestCase):
    def test_los_archivos_salen_del_progreso_real(self):
        plan = {"referencia": {"hf": {"repo": "o/r", "revision": "a" * 40}},
                "archivos": [{"nombre": "q8.gguf", "ruta": "q8.gguf", "bytes": 5, "sha256": "b" * 64}]}
        real = [{"nombre": "q8.gguf", "bytes_total": 5, "bytes_hechos": 5, "sha256_esperado": "b" * 64,
                 "sha256_verificado": True}]

        class TM:
            leer = staticmethod(lambda j: {"id": j, "tipo": "ejecutar_plan", "estado": "completado",
                                           "meta": {"plan_id": "p"}})
            vistos = []

            @classmethod
            def progreso(cls, t, p):
                cls.vistos.append(p)
                return {"archivos": real}

        DM = type("DM", (), {"cola": staticmethod(lambda: [{"id": "x", "estado": "hecho"}])})
        PM = type("PM", (), {"cargar": staticmethod(lambda pid: {"plan": plan})})
        sal = ejecutar_plan.estado("x", trabajos_mod=TM, descargas_mod=DM, planes_mod=PM)
        self.assertEqual(sal["archivos"], real)
        self.assertEqual(TM.vistos[0]["archivos_info"], [{"ruta": "q8.gguf", "tam": 5, "sha256": "b" * 64}])


class TestB3NoSe(unittest.TestCase):
    def test_un_no_lo_se_del_agente_no_es_sin_agente(self):
        import json as _json
        from gestor_modelos import agente

        class Agente:
            modelo, puerto, motivo = "inventado-3b", 1, ""
            def __enter__(self): return self
            def __exit__(self, *a): return False

        cuerpo = _json.dumps({"choices": [{"message": {"content": '{"no_se": true}'}}]}).encode()
        with mock.patch.object(agente, "_Modelo", Agente), mock.patch.object(agente, "_anotar", lambda **k: None), \
                mock.patch("urllib.request.urlopen", side_effect=lambda *a, **k: io.BytesIO(cuerpo)):
            self.assertEqual(agente.consultar("t", "p", lambda d: d, devolver_no_se=True), {"no_se": True})
            self.assertIsNone(agente.consultar("t", "p", lambda d: d))   # los demás llamadores, igual que antes


if __name__ == "__main__":
    unittest.main()
