"""Integración de MTPLX V3 con el humo de motores y el contrato de salud del servidor."""

from __future__ import annotations

import ast
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

from gestor_modelos import ajustes_motores, humo_motores, motores, motores_prueba, rutas, servidor_motor_control
from gestor_modelos.pruebas import entorno


FLAGS_SERVE_V3 = (
    "--model --host --port --no-auth --context-window --kv-quant --speculation --s-mode "
    "--fan-mode --ssd-session-cache --yes"
)
FLAGS_HELP_AVANZADA_V3 = "--model-id --ssd-session-cache-dir --ssd-session-cache-max-size --no-stats-footer"


def _extraer(nombre: str, clase: str | None = None):
    return entorno.nodo_servidor(nombre, metodo=bool(clase))


def _funcion(nombre: str, clase: str | None, espacio: dict):
    nodo = _extraer(nombre, clase)
    modulo = ast.Module(body=[nodo], type_ignores=[])
    ast.fix_missing_locations(modulo)
    exec(compile(modulo, "mcode-servidor", "exec"), espacio)  # noqa: S102
    return espacio[nombre]


class TestHumoMtplxV3(unittest.TestCase):
    def setUp(self) -> None:
        if not rutas.aislado():
            self.fail("MTPLX V3 solo se prueba con las rutas aisladas de GESTOR_PRUEBA")
        os.makedirs(rutas.PRUEBA, mode=0o700, exist_ok=True)
        self.temporal = tempfile.TemporaryDirectory(prefix="mtplx-v3-humo-", dir=rutas.PRUEBA)
        self.addCleanup(self.temporal.cleanup)
        self.raiz = Path(self.temporal.name)
        self.cerrojos = self.raiz / "cerrojos"
        self.cerrojos.mkdir()
        for nombre, fichero in (("TURNO", "prueba.lock"), ("CERROJO_CARGA", "carga.lock")):
            parche = mock.patch.object(motores_prueba, nombre, str(self.cerrojos / fichero))
            parche.start()
            self.addCleanup(parche.stop)
            self.assertTrue(
                Path(getattr(motores_prueba, nombre)).is_relative_to(self.raiz),
                f"{nombre} debe quedar dentro del sandbox temporal de MTPLX",
            )
        self.brida_tmp = self.raiz / "brida-tmp"
        self.brida_tmp.mkdir()
        self.contextos = [
            mock.patch.object(rutas, "RUNTIMES", str(self.raiz / "runtimes")),
            mock.patch.object(rutas, "HF_HUB", str(self.raiz / "modelos")),
            mock.patch.object(rutas, "BRIDA_TMP", str(self.brida_tmp)),
        ]
        for contexto in self.contextos:
            contexto.start()
            self.addCleanup(contexto.stop)
        self.versión = self.raiz / "runtimes" / "mtplx" / "3.0.1"
        self.binario = self.versión / ".venv" / "bin" / "mtplx"
        self.binario.parent.mkdir(parents=True)

    def _cli(
        self,
        versión: str = "3.0.1",
        flags: str = FLAGS_SERVE_V3,
        flags_avanzados: str = FLAGS_HELP_AVANZADA_V3,
    ) -> None:
        contenido = f"""#!/bin/sh
if [ "$1" = "--version" ]; then
  printf '%s\\n' 'mtplx {versión}'
  exit 0
fi
if [ "$1" = "serve" ] && [ "$2" = "--help" ]; then
  printf '%s\\n' 'usage: mtplx serve {flags}'
  exit 0
fi
if [ "$1" = "help" ] && [ "$2" = "flags" ]; then
  printf '%s\\n' '{flags_avanzados}'
  exit 0
fi
exit 9
"""
        self.binario.write_text(contenido, encoding="utf-8")
        self.binario.chmod(0o700)

    def test_humo_sin_modelo_se_conecta_al_registro_y_se_puede_repetir(self):
        self._cli()
        self.assertEqual(motores.registro()["mtplx"]["humo"], "mtplx")
        esperado = ("ok", "MTPLX 3.0.1 responde a --version y documenta serve; sin modelo ni red")
        self.assertEqual(humo_motores.probar("mtplx", str(self.binario)), esperado)
        self.assertEqual(humo_motores.probar("mtplx", str(self.binario)), esperado)
        self.assertFalse((self.brida_tmp / "mtplx").exists(),
                         "el humo no debe dejar cachés persistentes en BRIDA_TMP/mtplx")

    def test_humo_rechaza_version_vieja_y_help_sin_flags_de_v3(self):
        self._cli(versión="2.13.3")
        estado, causa = humo_motores.probar("mtplx", str(self.binario))
        self.assertEqual(estado, "fallo")
        self.assertIn("3.0.1", causa)

        self._cli(flags="--model --model-id --host --port --no-auth --context-window --kv-quant")
        estado, causa = humo_motores.probar("mtplx", str(self.binario))
        self.assertEqual(estado, "fallo")
        self.assertIn("--speculation", causa)


class TestConexionMtplxV3(unittest.TestCase):
    def setUp(self) -> None:
        if not rutas.aislado():
            self.fail("MTPLX V3 solo se prueba con las rutas aisladas de GESTOR_PRUEBA")
        os.makedirs(rutas.PRUEBA, mode=0o700, exist_ok=True)
        self.temporal = tempfile.TemporaryDirectory(prefix="mtplx-v3-conexion-", dir=rutas.PRUEBA)
        self.addCleanup(self.temporal.cleanup)
        self.raiz = Path(self.temporal.name)

    def _comando_backend(self):
        sesiones = self.raiz / "sesiones"
        espacio = {
            "os": os,
            "sys": sys,
            "H": str(self.raiz / "home"), "LIB": str(self.raiz / "home/.local/lib"),
            "INSTANCIA": "mcode",
            "_raiz_datos": lambda *partes: str(sesiones.joinpath(*partes)),
            "perfil_rendimiento_en_arranque": lambda _ident, spec, _catalogo: spec,
        }
        previo = list(sys.path)
        self.addCleanup(lambda: sys.path.__setitem__(slice(None), previo))
        metodo = _funcion("comando_backend", "Gestor", espacio)

        class Gestor:
            catalogo = {}

            def _spec_con_perfil(self, _ident, spec):
                return spec

        return metodo, Gestor()

    def test_comando_backend_aplica_defaults_v3_filtra_flags_legacy_y_solo_habilita_s_mode_explicito(self):
        metodo, gestor = self._comando_backend()
        spec = {
            "motor": "mtplx",
            "binario": str(self.raiz / "bin" / "mtplx"),
            "ruta": str(self.raiz / "modelo"),
            "extra_args": ["--kv-quant", "q8", "--speculation=off", "--s-mode", "--temperature", "0.2"],
        }
        with mock.patch.object(ajustes_motores, "ajustes_efectivos", return_value={"mtplx_s_mode": "off"}):
            orden = metodo(gestor, "qwen4-35b-a3b-mtplx-optimized-speed", spec, 8891)
        self.assertEqual(orden[orden.index("--kv-quant") + 1], "off")
        self.assertEqual(orden[orden.index("--speculation") + 1], "auto")
        self.assertNotIn("--s-mode", orden)
        self.assertEqual(orden[-2:], ["--temperature", "0.2"])
        self.assertFalse(
            (self.raiz / "sesiones" / "mtplx" / "sesiones" / "qwen4-35b-a3b-mtplx-optimized-speed").exists(),
            "preparar la orden no crea la carpeta de sesiones; se crea al arrancar",
        )

        with mock.patch.object(ajustes_motores, "ajustes_efectivos", return_value={"mtplx_s_mode": "standard"}):
            orden = metodo(gestor, "qwen4-35b-a3b-mtplx-optimized-speed", spec, 8891)
        self.assertIn("--s-mode", orden)
        self.assertNotIn("--kv-quant", orden)
        self.assertEqual(orden[orden.index("--speculation") + 1], "auto")

    def test_entorno_backend_crea_las_sesiones_solo_al_arrancar(self):
        metodo, gestor = self._comando_backend()
        ident = "qwen4-35b-a3b-mtplx-optimized-speed"
        sesiones = self.raiz / "sesiones" / "mtplx" / "sesiones" / ident
        spec = {
            "motor": "mtplx",
            "binario": str(self.raiz / "bin" / "mtplx"),
            "ruta": str(self.raiz / "modelo"),
        }
        with mock.patch.object(ajustes_motores, "ajustes_efectivos", return_value={"mtplx_s_mode": "off"}):
            metodo(gestor, ident, spec, 8891)
        self.assertFalse(sesiones.exists(), "preparar la orden no escribe la carpeta de sesiones")

        espacio = {
            "os": os,
            "sys": sys,
            "H": str(self.raiz / "home"), "LIB": str(self.raiz / "home/.local/lib"),
            "PRIVACIDAD_MTPLX": str(self.raiz / "privacidad_mtplx"),
            "_raiz_datos": lambda *partes: str((self.raiz / "sesiones").joinpath(*partes)),
        }
        entorno_backend = _funcion("entorno_backend", None, espacio)
        temporal = self.raiz / "brida-tmp"
        with mock.patch.object(rutas, "BRIDA_TMP", str(temporal)), \
                mock.patch.object(rutas, "HF_HUB", str(self.raiz / "modelos")):
            entorno = entorno_backend(spec, ident)
        self.assertTrue(sesiones.is_dir(), "arrancar sí crea la carpeta de sesiones")
        self.assertEqual(os.path.commonpath((str(temporal), entorno["TMPDIR"])), str(temporal))

    def test_comando_backend_resuelve_la_raiz_hf_a_refs_main_antes_de_lanzar_mtplx(self):
        metodo, gestor = self._comando_backend()
        raiz_hf = self.raiz / "models--Youssofal--Qwen4-35B-A3B-MTPLX-Optimized-Speed"
        revision = "a7c3f271bac2facd612acce4235035114755eb3b"
        snapshot = raiz_hf / "snapshots" / revision
        snapshot.mkdir(parents=True)
        referencia = raiz_hf / "refs" / "main"
        referencia.parent.mkdir(parents=True)
        referencia.write_text(revision + "\n", encoding="ascii")
        (snapshot / "config.json").write_text('{"model_type":"qwen4_moe"}\n', encoding="utf-8")
        spec = {
            "motor": "mtplx",
            "binario": str(self.raiz / "bin" / "mtplx"),
            "ruta": str(raiz_hf),
        }

        with mock.patch.object(ajustes_motores, "ajustes_efectivos", return_value={"mtplx_s_mode": "off"}):
            orden = metodo(gestor, "qwen4-35b-a3b-mtplx-optimized-speed", spec, 8891)

        self.assertEqual(orden[orden.index("--model") + 1], str(snapshot))

    def test_comando_backend_expone_como_error_legible_una_referencia_hf_invalida(self):
        metodo, gestor = self._comando_backend()
        raiz_hf = self.raiz / "models--org--modelo"
        referencia = raiz_hf / "refs" / "main"
        referencia.parent.mkdir(parents=True)
        referencia.write_text("revision-no-valida\n", encoding="ascii")
        spec = {
            "motor": "mtplx",
            "binario": str(self.raiz / "bin" / "mtplx"),
            "ruta": str(raiz_hf),
        }

        with mock.patch.object(ajustes_motores, "ajustes_efectivos", return_value={"mtplx_s_mode": "off"}):
            with self.assertRaisesRegex(RuntimeError, "MTPLX.*refs/main"):
                metodo(gestor, "qwen4-35b-a3b-mtplx-optimized-speed", spec, 8891)

    def test_preparar_orden_backend_muestra_el_motivo_y_no_lanza_con_configuracion_invalida(self):
        def backend_invalido(*_args):
            raise RuntimeError("La referencia refs/main de la caché Hugging Face no es válida.")

        preparar = _funcion(
            "preparar_orden_backend",
            None,
            {"gestor": SimpleNamespace(comando_backend=backend_invalido), "sys": sys},
        )
        with mock.patch("sys.stderr", new_callable=io.StringIO) as error:
            orden = preparar("qwen4-35b-a3b-mtplx-optimized-speed", {"motor": "mtplx"}, 8891)

        self.assertIsNone(orden)
        self.assertIn("No se pudo preparar el motor mtplx", error.getvalue())
        self.assertIn("refs/main", error.getvalue())

    def test_health_publicado_llega_a_la_ficha_del_servidor(self):
        salud = {
            "estado": "degradado",
            "motivo": "presupuesto de memoria",
            "motor_nativo": False,
            "version_motor_nativo": "0.6.4",
            "cobertura_rondas_pct": 71.5,
            "modo_generacion": "MTP",
            "drafter_activo": False,
            "motivo_drafter_no_disponible": "memoria insuficiente",
            "motivo_vuelta_atras": "presupuesto de memoria",
        }
        gestor = SimpleNamespace(
            backend_modelo="qwen4-35b-a3b-mtplx-optimized-speed",
            catalogo={"qwen4-35b-a3b-mtplx-optimized-speed": {"motor": "mtplx"}},
            sesiones=1,
            en_vuelo=0,
            kv=SimpleNamespace(estado=lambda: {}),
            respondiendo=lambda: {},
            puerto_activo=8891,
            contexto_efectivo=None,
            paralelismo_efectivo=None,
            contexto_aviso=None,
            motor_activo=lambda: ("mtplx", None),
        )
        publicado = {}
        espacio = {"gestor": gestor, "INSTANCIA": "mcode", "GRACIA": 0,
                   "cuerpo_http": SimpleNamespace(leer=lambda _handler: b""),
                   "consultar_health_mtplx": lambda puerto: salud}
        obtener = _funcion("do_GET", "Handler", espacio)

        class Handler:
            path = "/health"

            def _json(self, datos):
                publicado.update(datos)

        obtener(Handler())
        self.assertEqual(publicado["salud_mtplx"], salud)

        datos = {"puerto": 8890, "etiqueta": None, "simulada": False}
        conector = mock.patch.object(servidor_motor_control, "_salud_gracia_simulada",
                                     return_value={"status": "ok", "motor": "mtplx", "salud_mtplx": salud})
        with (conector,
              mock.patch.object(servidor_motor_control, "_nombre", return_value="Motor local"),
              mock.patch.object(servidor_motor_control, "_efectivo_guardado", return_value=None),
              mock.patch.object(servidor_motor_control.ajustes, "versiones",
                                return_value={"version_activa": "3.0.0", "versiones": [], "conmutable": False}),
              mock.patch.object(servidor_motor_control, "_ajustes_de", return_value={}),
              mock.patch.object(servidor_motor_control, "_limites_de", return_value={}),
              mock.patch.object(servidor_motor_control.ajustes, "auto_de", return_value={}),
              mock.patch.object(servidor_motor_control.ajustes, "ruta_log", return_value=None)):
            ficha = servidor_motor_control._ficha_de("mcode", datos)
        self.assertEqual(ficha["salud_mtplx"], salud)


if __name__ == "__main__":
    unittest.main()
