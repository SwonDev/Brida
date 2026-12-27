"""«Actualizar todos los motores»: ninguno corta a los demás y cada uno sale en el resumen con lo que le ha pasado y por qué."""
from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import actualizar_motores as todos
from gestor_modelos import instalar_motor, mantenedores, motores, motores_prueba, motores_reconciliar, procedencia, rutas, util
from gestor_modelos import actualizaciones_elemento as ae
from gestor_modelos.pruebas import _parches_motores as parches_motores

REGISTRO = {
    "omlx": {"nombre": "oMLX", "gestion": "registro"},
    "qwegn": {"nombre": "Qwegn", "gestion": "actualizador"},
    "mtplx": {"nombre": "MTPLX", "gestion": "registro"},
    "comfyui": {"nombre": "ComfyUI", "gestion": "registro"},
    "sushi": {"nombre": "Sushi", "gestion": "registro"},
    "ollama": {"nombre": "Ollama", "gestion": "registro", "desinstalado": {"version": "1"}},
}


class Base(unittest.TestCase):
    def setUp(self):
        self.assertTrue(rutas.aislado())
        for ruta in (motores_prueba.ESTADO, todos.RESUMEN):
            Path(ruta).unlink(missing_ok=True)
        self.carpeta = tempfile.TemporaryDirectory(dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(self.carpeta.cleanup)
        self.marca = os.path.join(self.carpeta.name, "actualizando")
        self.versiones = {i: "1.0" for i in REGISTRO}
        self.publicada = {i: "2.0" for i in REGISTRO} | {"sushi": "1.0"}
        self.errores: dict[str, Exception] = {}
        for nombre, valor in (("registro", lambda: REGISTRO), ("instalado", lambda i: True), ("adoptar_legados", lambda: []),
                              ("version_instalada", self.versiones.get), ("activa_autorizada", lambda i: False),
                              ("veto_vigente", lambda i, v: None),
                              ("ultima_version", lambda i: {"version": self.publicada[i], "tam": 1})):
            self.parchear(motores, nombre, valor)
        self.parchear(procedencia, "motivo_de", lambda i: None)
        self.parchear(motores_reconciliar, "autorizado_para_instalar", lambda i: (True, None))
        self.parchear(motores_reconciliar, "guardas_instalacion", lambda i, tam=0: (True, ""))
        self.parchear(ae, "_instalar_motor_auto", self.instalar)
        self.mantenedor = self.parchear(mantenedores, "poner_al_dia", mock.Mock(
            return_value={"estado": "aplazado", "de": "1.0", "a": "1.0", "motivo": "hay modelos cargados: Demo"}))
        self.aviso = self.parchear(todos, "frase", mock.Mock(wraps=todos.frase))
        self.avisado = mock.patch("gestor_modelos.avisos.registrar_aviso_vigilante")
        self.registrar = self.avisado.start()
        self.addCleanup(self.avisado.stop)

    def parchear(self, objeto, nombre, valor):
        p = parches_motores.parchear(objeto, nombre, valor) if objeto is motores else mock.patch.object(objeto, nombre, valor)
        p.start()
        self.addCleanup(p.stop)
        return valor

    def instalar(self, ident, info, _probar):
        if ident in self.errores:
            raise self.errores[ident]
        return {"version": info["version"]}

    def pasada(self) -> dict[str, dict]:
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}):
            return {f["id"]: f for f in todos.pasada(self.marca)}


class TestTodos(Base):
    def test_el_fallo_de_uno_no_corta_y_cada_uno_dice_lo_suyo(self):
        self.errores = {"omlx": motores.PruebaNoSuperada("no arranca"),
                        "mtplx": motores.AvisosSinArreglo("trae avisos (pillow==13: GHSA-1)", ["pillow==13: GHSA-1"])}
        filas = self.pasada()
        self.assertEqual({i: f["estado"] for i, f in filas.items()},
                         {"omlx": "fallido", "qwegn": "aplazado", "mtplx": "retenido", "comfyui": "completado", "sushi": "al_dia"})
        self.assertEqual((filas["comfyui"]["de"], filas["comfyui"]["a"]), ("1.0", "2.0"))
        texto = self.registrar.call_args.args[1]
        for dicho in ("ComfyUI: actualizado de 1.0 a 2.0", "Qwegn: aplazado", "hay modelos cargados: Demo", "MTPLX: sigue en 1.0",
                      "GHSA-1", "oMLX: no se pudo actualizar (no arranca)", "Al día: Sushi"):
            self.assertIn(dicho, texto)
        self.assertFalse(os.path.exists(self.marca))
        self.assertEqual(len(util.leer_json(todos.RESUMEN, {})["motores"]), 5)

    def test_no_abre_lo_que_esta_cerrado_por_seguridad(self):
        self.parchear(motores, "veto_vigente", lambda i, v: {"causa": "cve", "motivo": "CVE-1", "cves": ["CVE-1"]})
        self.assertEqual((self.pasada()["qwegn"]["estado"], self.mantenedor.called), ("retenido", False))

    def test_lo_ocupado_o_sin_red_no_condena_la_version(self):
        self.errores = {"omlx": motores.Aplazada("hay modelos respondiendo"), "comfyui": OSError("disco lleno")}
        self.parchear(motores_reconciliar, "guardas_instalacion", lambda i, tam=0: (i != "mtplx", "hay una generación en curso"))
        filas = self.pasada()
        self.assertEqual((filas["omlx"]["estado"], filas["mtplx"]["estado"]), ("aplazado", "aplazado"))
        for ident in ("omlx", "mtplx", "comfyui"):
            self.assertFalse(motores_prueba.fallo_reciente(ident, "2.0"), ident)

    def test_uno_roto_no_deja_a_los_demas_sin_mirar(self):
        self.parchear(motores, "ultima_version", mock.Mock(side_effect=ValueError("raro")))
        self.assertEqual({f["estado"] for i, f in self.pasada().items() if i != "qwegn"}, {"fallido"})
        self.assertEqual(self.mantenedor.call_count, 1)


class TestPedirUno(Base):
    def test_se_puede_pedir_tambien_el_que_ya_esta_instalado(self):
        """El Asistente recibía «motor no instalable desde el registro» al pedir actualizar Splash o Qwegn."""
        for ident in instalar_motor.MANTENEDORES:
            self.assertEqual(instalar_motor.via(ident, {"gestion": "actualizador"}), "mantenedor", ident)

    def test_lo_que_dice_su_actualizador_es_lo_que_ve_la_persona(self):
        pedir = lambda: instalar_motor._con_mantenedor("qwegn", None, al_progreso=lambda _t: None)  # noqa: E731
        self.parchear(procedencia, "como_enlace", lambda raiz: None)
        with self.assertRaisesRegex(motores.Aplazada, "hay modelos cargados"):
            pedir()
        self.mantenedor.return_value = {"estado": "fallido", "de": "1.0", "a": "1.0", "motivo": "no compila"}
        with self.assertRaisesRegex(motores.SinMotor, "no compila"):
            pedir()
        self.mantenedor.return_value = {"estado": "completado", "de": "1.0", "a": "2.0", "motivo": "genera"}
        self.assertEqual(pedir(), {"version": "2.0", "paso": "genera"})


if __name__ == "__main__":
    unittest.main()
