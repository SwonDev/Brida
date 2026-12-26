# portabilidad: fixture sintético — repositorios, revisiones y carpetas inventados en una caché temporal
"""Lo que un modelo usa desde fuera de la caché no sobra nunca: ni en el inventario, ni al preparar una limpieza, ni justo
antes de borrar. El caso de partida es un modelo montado con enlaces a dos revisiones del mismo repositorio, del que el
catálogo solo nombra el primer trozo."""
from __future__ import annotations

import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import actualizar_modelo, almacenamiento, idioma, limpieza, pesos_en_uso, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave, _sin_procesos  # noqa: E402
from gestor_modelos.pruebas._cache_de_mentira import CacheDeMentira  # noqa: E402

VIEJA, NUEVA = "a" * 40, "b" * 40
TABLA, VISION = b"la tabla que hace de segundo trozo" * 90, b"la vision" * 90
TROZO1, TROZO2 = "M-Q4-00001-of-00002.gguf", "M-Q4-00002-of-00002.gguf"


class Base(unittest.TestCase):
    def setUp(self):
        _firma_clave.sin_firma(self)
        _sin_procesos.poner(self)
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        # `.noindex`: Spotlight abriría lo recién creado y parecería en uso.
        self.v = os.path.realpath(tempfile.mkdtemp(prefix="pesos-", suffix=".noindex", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(shutil.rmtree, self.v, True)
        self.raiz, hub = f"{self.v}/Brida/AI", f"{self.v}/modelos/hf/hub"
        self.agentes, self.conf = f"{self.v}/LaunchAgents", f"{self.v}/conf"
        for carpeta in (f"{self.raiz}/models", f"{self.raiz}/imagen", self.agentes, self.conf, f"{self.v}/papelera"):
            os.makedirs(carpeta)
        self.cache = CacheDeMentira(hub)
        self.catalogo = f"{self.v}/catalogo.json"
        for modulo, nombre, valor in (
                (rutas, "HF_HUB", hub), (rutas, "NVME", self.raiz), (rutas, "IMAGEN", f"{self.raiz}/imagen"),
                (rutas, "CATALOGO", self.catalogo), (rutas, "OVERRIDES", f"{self.v}/ajustes.json"),
                (rutas, "CATALOGO_IMAGEN", f"{self.v}/imagen.json"), (rutas, "exigir_nvme", lambda *a: None),
                (almacenamiento, "HUB", hub), (almacenamiento, "RAIZ", self.raiz), (almacenamiento, "montado", lambda: True),
                (almacenamiento, "OLLAMA", f"{self.raiz}/ollama/models"), (almacenamiento, "CATALOGOS", [self.catalogo]),
                (almacenamiento, "CONSUMIDORES", [(self.conf, 1)]), (limpieza, "LAUNCH_AGENTS", self.agentes),
                (limpieza, "raiz", lambda: self.raiz), (limpieza, "_papelera", lambda carpeta: f"{self.v}/papelera"),
                (pesos_en_uso, "SPLASH", f"{self.v}/Splash/models")):
            parche = mock.patch.object(modulo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        self._catalogo()

    def _catalogo(self, **modelos):
        with open(self.catalogo, "w") as f:
            json.dump(modelos, f)

    def _enlace(self, destino: str, enlace: str) -> str:
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(destino, enlace)
        return enlace

    def _propuestas(self) -> dict[str, dict]:
        return {e["ruta"]: e for e in almacenamiento.calcular()["propuesta_limpieza"]["elementos"]}

    def _toca(self, *partes: str) -> list[str]:
        """Las propuestas que se llevarían alguna de esas rutas."""
        return [r for r, e in self._propuestas().items()
                if any(p == q or p.startswith(q + "/") for p in partes for q in (r, *(e.get("partes") or [])))]


class TestMontaje(Base):
    """El montaje: el trozo 1 sale de la revisión nueva; el 2 es una tabla que solo está en la vieja."""

    def setUp(self):
        super().setUp()
        self.vieja = self.cache.repo("org/m", {"ngram/tabla.gguf": TABLA, "mmproj.gguf": VISION}, commit=VIEJA)
        self.nueva = self.cache.repo("org/m", {TROZO1: b"primer trozo" * 90, "mmproj.gguf": VISION}, commit=NUEVA)
        self.montaje = f"{self.v}/modelos/montajes/m-q4"
        for nombre, destino in ((TROZO1, f"{self.nueva}/{TROZO1}"), (TROZO2, f"{self.vieja}/ngram/tabla.gguf"),
                                ("mmproj.gguf", f"{self.nueva}/mmproj.gguf")):
            self._enlace(destino, f"{self.montaje}/{nombre}")
        self._catalogo(m={"motores": {"splash": {"pesos": f"{self.montaje}/{TROZO1}"}}})
        self.tabla = self.cache.comun(TABLA)
        self.elemento = {"tipo": "revision_antigua", "ruta": self.vieja, "bytes": 1000, "riesgo": "bajo", "motivo": "x",
                         "partes": [self.cache.blob("org/m", TABLA)]}
        self.kw = {"propuesta": lambda: [self.elemento], "sin_uso": lambda d: [], "anteriores": lambda: [],
                   "duplicados": lambda: [], "propios": lambda *a: [], "textos": [], "descarga_viva": lambda: False}

    def _elemento(self):
        return limpieza.preparar({"version_contrato": 1}, **self.kw)["elementos"][0]

    def _ejecutar(self):
        ident = self._elemento()["id"]
        with mock.patch.object(limpieza._Vigia, "motivos", lambda s, e: {}):   # se aprobó cuando aún parecía sobrar
            huella = limpieza.preparar({"version_contrato": 1, "seleccion": [ident]}, **self.kw)["confirmacion"]["huella"]
        return limpieza.ejecutar({"version_contrato": 1, "seleccion": [ident],
                                  "confirmacion": {"confirmado": True, "huella": huella}}, **self.kw)

    def test_el_segundo_trozo_no_sobra(self):
        self.assertEqual(self._toca(self.vieja, self.tabla, self.cache.blob("org/m", TABLA)), [])
        revisiones = {r["revision"]: r["en_uso"] for r in almacenamiento.calcular()["huggingface"][0]["revisiones"]}
        self.assertEqual(revisiones, {VIEJA: True, NUEVA: True})

    def test_una_lectura_guardada_por_otra_version_tampoco_lo_ofrece(self):
        elemento = self._elemento()
        self.assertFalse(elemento["ejecutable"])
        self.assertEqual(elemento["motivo_no_ejecutable"], idioma.texto("limpieza_enlazada", quien="m"))

    def test_se_mira_otra_vez_justo_antes_de_borrar(self):
        self._catalogo()
        shutil.rmtree(self.montaje)
        self.assertTrue(self._elemento()["ejecutable"])
        en_uso = limpieza.en_uso

        def montar_mientras(*a, **k):
            motivo = en_uso(*a, **k)
            self._enlace(f"{self.vieja}/ngram/tabla.gguf", f"{self.montaje}/{TROZO2}")
            return motivo
        with mock.patch.object(limpieza, "en_uso", montar_mientras):
            sal = self._ejecutar()
        self.assertEqual((sal["borrados"], len(sal["omitidos"])), ([], 1), sal)
        self.assertIn("m-q4", sal["omitidos"][0]["motivo"])
        self.assertTrue(os.path.isfile(f"{self.montaje}/{TROZO2}"))

    def test_la_ultima_comprobacion_mira_cada_parte(self):
        self._catalogo()
        shutil.rmtree(self.montaje)
        vigia = limpieza._Vigia()
        self.assertEqual(vigia.motivos([{**self.elemento, "_partes": self.elemento["partes"]}]), {})
        with open(self.tabla, "rb"):
            self.assertEqual(vigia.motivos([{**self.elemento, "_partes": self.elemento["partes"]}]),
                             {self.vieja: idioma.texto("limpieza_abierta")})

    def test_sin_saber_que_archivo_sustituye_a_cual_no_se_ofrece(self):
        """Sin montaje ni nadie que la nombre, la tabla no es la versión anterior de nada."""
        shutil.rmtree(self.montaje)
        self._catalogo(m={"pesos": f"{self.nueva}/{TROZO1}"})
        self.assertEqual(self._toca(self.vieja, self.tabla), [])

    def test_si_no_se_puede_saber_no_se_ofrece_nada(self):
        with mock.patch.object(pesos_en_uso, "leer", side_effect=OSError(5, "no responde")):
            self.assertEqual([r for r in self._propuestas() if r.startswith(self.cache.hub)], [])
            self.assertIn("no responde", self._elemento()["motivo_no_ejecutable"])
        with mock.patch.object(pesos_en_uso, "salida_ps", side_effect=subprocess.TimeoutExpired("ps", 1)):
            self.assertFalse(self._elemento()["ejecutable"])
        with open(self.catalogo, "w") as f:
            f.write("{")
        self.assertFalse(self._elemento()["ejecutable"])

    def test_no_se_borra_la_revision_anterior_si_un_montaje_la_usa(self):
        self.assertIn(idioma.texto("limpieza_enlazada", quien="m"), limpieza.motivo_en_uso(self.vieja))
        trabajo = {"id": "t", "tipo": "actualizar_modelo", "estado": "completado", "actualizado": 1,
                   "meta": {"modelo_id": "otro", "anterior_final": {"ruta": self.vieja, "revision": VIEJA}}}
        with mock.patch.object(actualizar_modelo.trabajos, "listar", lambda: [trabajo]):
            sal = actualizar_modelo.borrar_anterior({"version_contrato": 1, "modelo_id": "otro"})
        self.assertEqual(sal["error"]["codigo"], "en_uso", sal)


class TestFormasDeUsar(Base):
    """Cada forma de usar un blob que ningún repositorio enlaza ya."""

    def setUp(self):
        super().setUp()
        self.suelto = self.cache.guardar_comun(b"un peso suelto" * 90)

    def _libre(self):
        self.assertEqual(self._toca(self.suelto), [self.suelto], "sin nadie que lo use, se ofrece")

    def test_nadie_lo_usa(self):
        self._libre()

    def test_enlace_a_enlace(self):
        intermedio = self._enlace(self.suelto, f"{self.v}/otra-parte/pesos.gguf")
        self._catalogo(m={"pesos": self._enlace(intermedio, f"{self.v}/atajos/m.gguf")})
        self.assertEqual(self._toca(self.suelto), [])

    def test_enlace_duro(self):
        os.link(self.suelto, f"{self.v}/copia-sin-ocupar.gguf")
        self.assertEqual(self._toca(self.suelto), [])

    def test_ruta_en_el_catalogo_con_numero_detras(self):
        self._catalogo(m={"extra_args": ["--lora-scaled", f"{self.suelto}:1.0"]})
        self.assertEqual(self._toca(self.suelto), [])

    def test_borrador_y_vision_que_nadie_nombra_en_la_carpeta_del_modelo(self):
        carpeta = f"{self.v}/aparte/m"
        os.makedirs(carpeta)
        Path(carpeta, "m.gguf").write_bytes(b"pesos")
        self._catalogo(m={"pesos": f"{carpeta}/m.gguf"})
        for nombre in ("mmproj.gguf", "borrador.gguf"):
            with self.subTest(nombre=nombre):
                self._libre()
                self._enlace(self.suelto, f"{carpeta}/{nombre}")
                self.assertEqual(self._toca(self.suelto), [])
                os.unlink(f"{carpeta}/{nombre}")

    def test_trozo_suelto(self):
        self._catalogo(m={"pesos": self._enlace(self.cache.guardar_comun(b"uno" * 90), f"{self.v}/x/{TROZO1}")})
        self._enlace(self.suelto, f"{self.v}/x/{TROZO2}")
        self.assertEqual(self._toca(self.suelto), [])

    def test_receta_de_un_motor(self):
        receta = f"{self.v}/estado motor/lanzar.json"
        os.makedirs(os.path.dirname(receta))
        Path(receta).write_text(json.dumps({"args": ["-m", self.suelto]}))
        self._catalogo(m={"motores": {"strata": {"ruta": receta}}})
        self.assertEqual(self._toca(self.suelto), [])

    def test_servicio_de_launchd(self):
        enlace = self._enlace(self.suelto, f"{self.v}/con espacio/pesos.gguf")
        with open(f"{self.agentes}/otro.programa.plist", "wb") as f:
            plistlib.dump({"ProgramArguments": ["/usr/bin/motor", "--model", enlace]}, f, fmt=plistlib.FMT_BINARY)
        self.assertEqual(self._toca(self.suelto), [])

    def test_configuracion_de_otro_programa(self):
        enlace = self._enlace(self.suelto, f"{self.v}/otro/pesos.gguf")
        Path(self.conf, "motor.toml").write_text(f'modelo = "{enlace}"\n')
        self.assertEqual(self._toca(self.suelto), [])

    def test_lo_que_prepara_splash(self):
        self._enlace(self.suelto, f"{self.v}/Splash/models/.resolved/1f/target/pesos.gguf")
        self.assertEqual(self._toca(self.suelto), [])

    def test_carpeta_enlazada_entera(self):
        instantanea = self.cache.repo("org/entero", {"model.safetensors": b"entero" * 90}, commit=NUEVA)
        self._enlace(instantanea, f"{self.v}/modelos/montajes/entero")
        self.assertEqual(self._toca(instantanea), [])
        ficha = next(r for r in almacenamiento.calcular()["huggingface"] if r["repo"] == "org/entero")
        self.assertFalse(ficha["huerfano"])
        self.assertIn("montajes", ficha["usado_por"][0]["consumidor"])

    def test_nombrar_la_cache_entera_no_es_usar_cada_modelo(self):
        Path(self.conf, "entorno.env").write_text(f'HF_HUB_CACHE="{self.cache.hub}"\nMODELOS="{self.v}/modelos"\n')
        self._libre()


class TestBorrarUnModeloAProposito(Base):
    """Su propio montaje y lo que un motor preparó para él no impiden quitar un modelo que la persona ya no usa."""

    def _montado(self, *compartido_con):
        self.repo = os.path.dirname(os.path.dirname(self.cache.repo("org/m", {"m.gguf": b"pesos" * 90}, commit=NUEVA)))
        pesos = f"{self.repo}/snapshots/{NUEVA}/m.gguf"
        self._enlace(pesos, f"{self.v}/Splash/models/.resolved/1f/target/m.gguf")
        self._enlace(pesos, f"{self.v}/modelos/montajes/m/m.gguf")
        self._catalogo(m={"pesos": f"{self.v}/modelos/montajes/m/m.gguf"}, **{otro: {"pesos": pesos} for otro in compartido_con})
        kw = {"propuesta": lambda: [], "anteriores": lambda: [], "duplicados": lambda: [], "propios": lambda *a: [],
              "textos": [], "descarga_viva": lambda: False,
              "sin_uso": lambda d: [{"tipo": "sin_uso", "ruta": self.repo, "bytes": None, "riesgo": "medio", "motivo": "x",
                                     "modelo_id": "m", "ejecutable_forzado": True}]}
        return limpieza.preparar({"version_contrato": 1}, **kw)["elementos"][0]

    def test_se_puede_quitar(self):
        self.assertTrue((e := self._montado())["ejecutable"], e)

    def test_si_otro_modelo_usa_sus_pesos_no(self):
        self.assertEqual(self._montado("vecino")["motivo_no_ejecutable"], idioma.texto("limpieza_enlazada", quien="vecino"))


if __name__ == "__main__":
    unittest.main()
