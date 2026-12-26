"""El asistente de reparación corrige/restaura permisos sin seguir enlaces.

Los registros compartidos de firma viven en el volumen; secretos privados como la clave del cursor siguen bajo HOME.

Cada caso corre en un subproceso con HOME, configuración y volumen propios (ver `_volumen_aislado`): ninguna prueba
toca el HOME real ni el volumen real.
"""

from __future__ import annotations

import os
import unittest

from gestor_modelos.pruebas._volumen_aislado import EntornoVolumen

_PREAMBULO = """
import json, os
from gestor_modelos import rutas, asistente_reparacion as ar
"""


class TestPermisosDelAsistente(EntornoVolumen):
    def test_corrige_y_restaura_los_permisos_de_una_clave_privada_del_HOME(self):
        self._volumen_datos("Datos")
        res = self._correr_codigo(_PREAMBULO + """
os.makedirs(rutas.ESTADO_FIRMAS, mode=0o700, exist_ok=True)
ruta = rutas.estado("cursor.key")
open(ruta, "w").write("{}")
os.chmod(ruta, 0o644)
corregir = ar._accion_permisos_corregir({"ruta": ruta, "modo_esperado": 0o600})
modo_tras_corregir = os.stat(ruta).st_mode & 0o777
restaurar = ar._accion_permisos_restaurar({"ruta": ruta, "modo_actual": 0o644})
print(json.dumps({"corregir": corregir, "modo_tras_corregir": modo_tras_corregir,
                  "restaurar": restaurar, "modo_final": os.stat(ruta).st_mode & 0o777}))
""")

        self.assertTrue(res["corregir"]["ok"], res)
        self.assertEqual(res["modo_tras_corregir"], 0o600)
        self.assertTrue(res["restaurar"]["ok"], res)
        self.assertEqual(res["modo_final"], 0o644)

    def test_corrige_los_permisos_de_un_archivo_del_volumen(self):
        self._volumen_datos("Datos")
        res = self._correr_codigo(_PREAMBULO + """
os.makedirs(rutas.ESTADO, exist_ok=True)
ruta = rutas.estado("descargas.json")
open(ruta, "w").write("{}")
os.chmod(ruta, 0o644)
r = ar._accion_permisos_corregir({"ruta": ruta, "modo_esperado": 0o600})
print(json.dumps({"ok": r["ok"], "modo": os.stat(ruta).st_mode & 0o777}))
""")

        self.assertTrue(res["ok"], res)
        self.assertEqual(res["modo"], 0o600)

    def test_rechaza_una_clave_privada_a_traves_de_un_enlace(self):
        self._volumen_datos("Datos")
        res = self._correr_codigo(_PREAMBULO + """
trampa = os.path.join(rutas.H, "trampa-firmas")
os.makedirs(trampa)
os.makedirs(os.path.dirname(rutas.ESTADO_FIRMAS), exist_ok=True)
os.symlink(trampa, rutas.ESTADO_FIRMAS)
ruta = os.path.join(rutas.ESTADO_FIRMAS, "cursor.key")
destino_real = os.path.join(trampa, "cursor.key")
open(destino_real, "w").write("{}")
os.chmod(destino_real, 0o644)
r = ar._accion_permisos_corregir({"ruta": ruta, "modo_esperado": 0o600})
print(json.dumps({"ok": r["ok"], "detalle": r["detalle"], "modo": os.stat(destino_real).st_mode & 0o777}))
""")

        self.assertFalse(res["ok"], res)
        self.assertEqual(res["modo"], 0o644, "el archivo al que apunta el enlace no cambia")

    def test_no_corrige_una_firma_si_un_directorio_padre_es_enlace(self):
        raiz = self._volumen_datos("Datos")
        trampa = os.path.join(raiz, "AI", "trampa-parent-firmas")
        os.makedirs(trampa)
        state = os.path.join(self.casa, ".local", "state")
        os.makedirs(os.path.dirname(state), exist_ok=True)
        os.symlink(trampa, state)
        destino = os.path.join(trampa, "modelos-motores", "cursor.key")
        os.makedirs(os.path.dirname(destino))
        with open(destino, "w", encoding="utf-8") as archivo:
            archivo.write("{}")
        os.chmod(destino, 0o644)

        res = self._correr_codigo(_PREAMBULO + """
r = ar._accion_permisos_corregir({"ruta": rutas.estado_firmas("cursor.key"), "modo_esperado": 0o600})
print(json.dumps({"ok": r["ok"], "detalle": r["detalle"], "modo": os.stat(""" + repr(destino) + """).st_mode & 0o777}))
""")

        self.assertFalse(res["ok"], res)
        self.assertEqual(res["modo"], 0o644)

    def test_detecta_la_carpeta_de_firmas_abierta_y_no_la_cerrada(self):
        self._volumen_datos("Datos")
        res = self._correr_codigo(_PREAMBULO + """
os.makedirs(rutas.ESTADO_FIRMAS, exist_ok=True)
os.chmod(rutas.ESTADO_FIRMAS, 0o755)
abierta = ar._detectar_permisos(ar.Entorno(), 0.0)
os.chmod(rutas.ESTADO_FIRMAS, 0o700)
cerrada = ar._detectar_permisos(ar.Entorno(), 0.0)
print(json.dumps({"abierta": json.dumps(abierta, default=str).count(rutas.ESTADO_FIRMAS) > 0,
                  "cerrada": json.dumps(cerrada, default=str).count(rutas.ESTADO_FIRMAS) > 0}))
""")

        self.assertTrue(res["abierta"], res)
        self.assertFalse(res["cerrada"], res)


if __name__ == "__main__":
    unittest.main()
