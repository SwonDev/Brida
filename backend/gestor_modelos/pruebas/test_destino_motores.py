"""El destino de instalación sale de la raíz `runtimes` efectiva y nunca está en red.

Casos:
- Sin `rmod` simulado, de `raices.json` a `rutas.RUNTIMES_DEDICADOS` y a `_destino_canonico`, en un proceso nuevo con
  la tabla de montajes inyectada ANTES de importar `rutas`: (a) biblioteca y caché en NFS con `runtimes` en el Mac →
  oMLX se instala bajo esa carpeta del Mac; (b) biblioteca local con `runtimes` en otra carpeta local → va a la
  elegida.
- Red: una raíz `runtimes` en un montaje de red, directa o tras un enlace local, no es destino.
- La sonda tri-estado va antes de cualquier `islink`/`realpath`; con la red colgada no se llega a llamarlos.
"""

from __future__ import annotations

import contextlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import almacenamiento_config as ac, instalar_motor, motores, rutas  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

# Proceso nuevo: el paquete se registra sin ejecutar su `__init__` para poder inyectar la tabla de montajes antes
# de que `rutas` lea `raices.json` y derive `RUNTIMES_DEDICADOS` al importarse. Ninguna conexión: `_responde` es
# fijo.
PRELUDIO_A1 = r"""
import importlib, json, os, sys, types
lib, base, red = sys.argv[1], sys.argv[2], sys.argv[3]
paquete = types.ModuleType("gestor_modelos")
paquete.__path__ = [os.path.join(lib, "gestor_modelos")]
sys.modules["gestor_modelos"] = paquete
ac = importlib.import_module("gestor_modelos.almacenamiento_config")
tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"}]
if red:
    tabla.append({"punto": red, "tipo": "nfs", "origen": "192.0.2.10:/datos"})
ac.montajes = lambda: list(tabla)
ac._GETFSSTAT = object()
ac._responde = lambda *a, **k: True
rutas = importlib.import_module("gestor_modelos.rutas")
instalar_motor = importlib.import_module("gestor_modelos.instalar_motor")
motores = importlib.import_module("gestor_modelos.motores")
print(json.dumps({"runtimes": rutas.RUNTIMES, "dedicados": rutas.RUNTIMES_DEDICADOS,
                  "dedicado": motores.en_nvme("omlx"), "destino": instalar_motor._destino_canonico("omlx", rutas)}))
"""


def _tabla(*extra):
    return [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"}, *extra]


class _Aislado(unittest.TestCase):
    def setUp(self):
        self.base = os.path.realpath(tempfile.mkdtemp(prefix="r2-destino-", dir=rutas.PRUEBA or None))
        self.addCleanup(shutil.rmtree, self.base, True)
        for vaciar in (ac._vaciar_cache, ac._CACHE_SONDEO.clear):
            vaciar()
            self.addCleanup(vaciar)


class TestA1DeExtremoAExtremo(_Aislado):
    """`RUNTIMES_DEDICADOS` sale de `RUNTIMES`; no hay otra derivación que pueda llevar oMLX a otro sitio."""

    def _instalar_omlx(self, raices: dict, red: str = "") -> dict:
        config = os.path.join(self.base, "config")
        os.makedirs(config)
        with open(os.path.join(config, "raices.json"), "w", encoding="utf-8") as f:
            json.dump(raices, f)
        entorno = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": os.path.join(self.base, "home"),
                   "BRIDA_CONFIG_DIR": config,
                   "BRIDA_ALMACENAMIENTO_CONFIG": os.path.join(self.base, "almacenamiento.json"),
                   "BRIDA_DATA_ROOT": os.path.join(self.base, "datos"), "BRIDA_TMP": os.path.join(self.base, "tmp"),
                   "PYTHONDONTWRITEBYTECODE": "1"}
        os.makedirs(entorno["HOME"])
        r = subprocess.run([sys.executable, "-I", "-B", "-c", PRELUDIO_A1, LIB, self.base, red], capture_output=True,
                           text=True, env=entorno, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])
        return json.loads(r.stdout.strip().splitlines()[-1])

    def test_a_biblioteca_en_nfs_y_runtimes_en_el_mac(self):
        red = os.path.join(self.base, "nfs")
        mac = os.path.join(self.base, "mac", "AI", "runtimes")
        os.makedirs(os.path.join(red, "AI"))
        salida = self._instalar_omlx({"nvme": os.path.join(red, "AI"),
                                      "hf_hub": os.path.join(red, "AI", "huggingface", "hub"), "runtimes": mac,
                                      "generaciones": os.path.join(red, "AI", "generaciones"),
                                      "estado": os.path.join(self.base, "mac", "estado")}, red=red)
        self.assertTrue(salida["dedicado"])
        self.assertEqual(salida["dedicados"], salida["runtimes"])
        self.assertEqual(salida["destino"], os.path.join(mac, "omlx-registro"))

    def test_b_biblioteca_local_y_runtimes_en_otra_carpeta_local(self):
        biblioteca = os.path.join(self.base, "biblioteca", "AI")
        elegida = os.path.join(self.base, "motores-elegidos")
        os.makedirs(biblioteca)
        salida = self._instalar_omlx({"nvme": biblioteca, "runtimes": elegida,
                                      "estado": os.path.join(self.base, "estado")})
        self.assertEqual(salida["dedicados"], elegida)
        self.assertEqual(salida["destino"], os.path.join(elegida, "omlx-registro"))
        self.assertFalse(salida["destino"].startswith(biblioteca + os.sep))


class TestDestinoDesdeLaRaizEfectiva(_Aislado):
    def test_un_motor_del_registro_y_un_dedicado_van_a_la_raiz_runtimes(self):
        raiz = os.path.join(self.base, "AI", "runtimes")
        with mock.patch.object(rutas, "RUNTIMES", raiz), mock.patch.object(rutas, "RUNTIMES_DEDICADOS", raiz):
            for motor in ("comfyui", "seed-vc"):
                self.assertEqual(instalar_motor._destino_canonico(motor, rutas), os.path.join(raiz, motor))

    def test_un_motor_del_registro_admite_la_raiz_por_defecto_dentro_de_la_biblioteca(self):
        """El producto pone `runtimes` en `<nvme>/runtimes` con biblioteca local; `instalar_motor` no lo
        contradice."""
        biblioteca = os.path.join(self.base, "AI")
        raiz = os.path.join(biblioteca, "runtimes")
        os.makedirs(raiz)
        with mock.patch.object(rutas, "NVME", biblioteca), mock.patch.object(rutas, "RUNTIMES", raiz), \
                mock.patch.object(rutas, "RUNTIMES_DEDICADOS", raiz):
            self.assertEqual(instalar_motor._destino_canonico("comfyui", rutas), os.path.join(raiz, "comfyui"))

    def test_el_nombre_del_registro_no_puede_salir_de_la_raiz(self):
        self.assertIsNone(instalar_motor._destino_canonico("inventado", rutas, {"inventado": {"carpeta": "../fuera"}}))


class TestRaizEnRed(_Aislado):
    def setUp(self):
        super().setUp()
        self.red = os.path.join(self.base, "nfs")
        os.makedirs(os.path.join(self.red, "runtimes"))
        self.responde = True
        for parche in (mock.patch.object(ac, "montajes", return_value=_tabla({"punto": self.red, "tipo": "nfs",
                                                                               "origen": "192.0.2.10:/datos"})),
                       mock.patch.object(ac, "_GETFSSTAT", object()),
                       mock.patch.object(ac, "_responde", side_effect=lambda *a, **k: self.responde)):
            parche.start()
            self.addCleanup(parche.stop)

    def _destino(self, raiz):
        with mock.patch.object(rutas, "RUNTIMES", raiz), mock.patch.object(rutas, "RUNTIMES_DEDICADOS", raiz):
            return instalar_motor._destino_canonico("comfyui", rutas)

    def test_una_raiz_en_red_no_es_destino(self):
        self.assertIsNone(self._destino(os.path.join(self.red, "runtimes")))

    def test_un_enlace_local_hacia_la_red_no_es_destino(self):
        """Ni la raíz enlazada ni una raíz bajo una carpeta local enlazada a la red."""
        enlace = os.path.join(self.base, "motores")
        os.symlink(os.path.join(self.red, "runtimes"), enlace)
        carpeta = os.path.join(self.base, "carpeta-local")
        os.symlink(self.red, carpeta)
        original = ac.identidad_raiz
        for raiz in (enlace, os.path.join(carpeta, "runtimes")):
            identidades = []

            def clasificar(ruta, **opciones):
                identidad = original(ruta, **opciones)
                identidades.append((os.path.normpath(ruta), identidad))
                return identidad

            with self.subTest(raiz=raiz), mock.patch.object(ac, "identidad_raiz", side_effect=clasificar):
                self.assertIsNone(self._destino(raiz))
            ruta_real = os.path.normpath(os.path.join(self.red, "runtimes", "comfyui"))
            self.assertIn((ruta_real, mock.ANY), identidades)
            self.assertTrue(any(ruta == ruta_real and identidad["tipo"] == "red"
                                for ruta, identidad in identidades))

    def test_un_enlace_roto_no_es_destino(self):
        """Un enlace colgante no se interpreta como una carpeta nueva que `motor instalar` pueda
        crear encima."""
        enlace = os.path.join(self.base, "runtimes-roto")
        destino_ausente = os.path.join(self.base, "destino-ausente")
        os.symlink(destino_ausente, enlace)
        self.assertIsNone(self._destino(enlace))
        self.assertFalse(os.path.lexists(destino_ausente))

    def test_una_raiz_local_si_es_destino(self):
        local = os.path.join(self.base, "mac", "runtimes")
        self.assertEqual(self._destino(local), os.path.join(local, "comfyui"))


class TestMontajeCaeAntesDeLaInstalacion(_Aislado):
    def test_se_revalida_antes_de_crear_la_etapa(self):
        """Si el volumen cae tras resolver el destino, el límite de `motores.instalar` falla antes de escribir."""
        ident = "comfyui"
        raiz = os.path.join(self.base, "AI", "runtimes")
        destino = os.path.join(raiz, ident)
        os.makedirs(raiz)
        entrada = {"nombre": "ComfyUI de prueba", "gestion": "registro", "clase": "runtime_dedicado",
                   "binario": "comfy", "origen": {"tipo": "pypi", "paquete": "comfyui-prueba"}}
        with mock.patch.object(rutas, "RUNTIMES", raiz), mock.patch.object(rutas, "RUNTIMES_DEDICADOS", raiz), \
                mock.patch.object(rutas, "NVME", os.path.join(self.base, "AI")), \
                parches_motores.parchear(motores, "registro", return_value={ident: entrada}), \
                parches_motores.parchear(motores, "destino_instalable", side_effect=[True, False]) as comprobar, \
                parches_motores.parchear(motores, "fase_motor", side_effect=lambda *a, **k: contextlib.nullcontext()), \
                parches_motores.parchear(motores, "_instalar_en_etapa",
                                  side_effect=AssertionError("se alcanzó la escritura tras perder el volumen")):
            self.assertEqual(instalar_motor._destino_canonico(ident, rutas), destino)
            with self.assertRaises(motores.SinMotor):
                motores.instalar(ident, lambda _binario: ("ok", "prueba"),
                                 {"version": "1.0.0", "asset": "comfyui.whl", "sha256": "a" * 64})
        self.assertEqual(comprobar.call_count, 2)
        self.assertFalse(os.path.exists(destino), "la instalación no creó la raíz bajo el montaje perdido")


class TestSondaAntesDeResolver(_Aislado):
    """`_destino_canonico` no llama a `islink` ni a `realpath` antes de la sonda tri-estado."""

    def _espiar(self, llamadas):
        estado_ruta, islink, realpath = ac.estado_ruta, os.path.islink, os.path.realpath

        def anotar(nombre, real):
            def funcion(*a, **k):
                llamadas.append(nombre)
                return real(*a, **k)
            return funcion

        return (mock.patch.object(ac, "estado_ruta", side_effect=anotar("estado_ruta", estado_ruta)),
                mock.patch.object(instalar_motor.os.path, "islink", side_effect=anotar("islink", islink)),
                mock.patch.object(instalar_motor.os.path, "realpath", side_effect=anotar("realpath", realpath)))

    def test_la_sonda_va_primero(self):
        llamadas = []
        raiz = os.path.join(self.base, "runtimes")
        a, b, c = self._espiar(llamadas)
        with a, b, c, mock.patch.object(rutas, "RUNTIMES", raiz), mock.patch.object(rutas, "RUNTIMES_DEDICADOS", raiz):
            instalar_motor._destino_canonico("comfyui", rutas)
        self.assertEqual(llamadas[0], "estado_ruta", llamadas)

    def test_con_la_red_colgada_no_se_resuelve_nada(self):
        red = os.path.join(self.base, "nfs")
        os.makedirs(red)
        enlace = os.path.join(self.base, "motores")
        os.symlink(os.path.join(red, "runtimes"), enlace)
        for raiz in (os.path.join(red, "runtimes"), enlace):
            with self.subTest(raiz=raiz):
                ac._vaciar_cache()
                ac._CACHE_SONDEO.clear()
                llamadas = []
                a, b, c = self._espiar(llamadas)
                tabla = _tabla({"punto": red, "tipo": "nfs", "origen": "192.0.2.10:/datos"})
                with a, b, c, mock.patch.object(ac, "montajes", return_value=tabla), \
                        mock.patch.object(ac, "_GETFSSTAT", object()), \
                        mock.patch.object(ac, "_responde", return_value=False), \
                        mock.patch.object(rutas, "RUNTIMES", raiz), \
                        mock.patch.object(rutas, "RUNTIMES_DEDICADOS", raiz):
                    self.assertIsNone(instalar_motor._destino_canonico("comfyui", rutas))
                self.assertEqual(llamadas[0], "estado_ruta", llamadas)
                self.assertNotIn("realpath", llamadas)
                if raiz != enlace:   # el enlace es local: leerlo (`islink`) tras la sonda no toca la red
                    self.assertNotIn("islink", llamadas)


if __name__ == "__main__":
    unittest.main()
