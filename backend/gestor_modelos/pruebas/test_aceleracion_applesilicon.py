"""Pruebas del complemento Apple Silicon de ComfyUI.

El entorno de ComfyUI es un entorno REAL en disco (pequeño): el «instalador» falso lo
modifica de verdad (añade paquetes, cambia los metadatos de torch) y las pruebas
comparan el contenido byte a byte antes y después de restaurar. Nada de `isdir`.
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

from gestor_modelos import aceleracion_applesilicon as aa
from gestor_modelos import almacenamiento_config, rutas

# Implementaciones y constantes reales, antes de que las pruebas las sustituyan.
_REAL_INSTALAR_DEPENDENCIAS = aa._instalar_dependencias
_REAL_DESCARGAR_RUEDA = aa._descargar_rueda
_REAL_PINS = aa.DEPENDENCIAS_FIJADAS

ARCHIVOS_FUENTE = (
    "install.py",
    "prestartup_script.py",
    "__init__.py",
    "requirements.txt",
    "LICENSE",
)


def contenido(raiz: str) -> str:
    """SHA-256 del contenido completo de un árbol (rutas, enlaces y bytes), sin `__pycache__`."""
    digest = hashlib.sha256()
    for base, carpetas, archivos in os.walk(raiz):
        carpetas[:] = sorted(c for c in carpetas if c != "__pycache__")
        for nombre in sorted(archivos):
            ruta = os.path.join(base, nombre)
            digest.update(os.path.relpath(ruta, raiz).encode() + b"\0")
            if os.path.islink(ruta):
                digest.update(b">" + os.readlink(ruta).encode())
            else:
                with open(ruta, "rb") as fh:
                    digest.update(fh.read())
            digest.update(b"\0")
    return digest.hexdigest()


def escribir(ruta: str, texto: str = "") -> None:
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "w", encoding="utf-8") as fh:
        fh.write(texto)


def dist_info(site: str, nombre: str, version: str, archivos: dict | None = None) -> None:
    """Instala a mano un paquete falso: sus archivos, METADATA y RECORD."""
    carpeta = os.path.join(site, f"{nombre}-{version}.dist-info")
    archivos = archivos or {f"{nombre}/__init__.py": f"# {nombre} {version}\n"}
    for rel, texto in archivos.items():
        escribir(os.path.join(site, rel), texto)
    escribir(os.path.join(carpeta, "METADATA"), f"Name: {nombre}\nVersion: {version}\n")
    registro = "".join(f"{rel},,\n" for rel in archivos) + f"{nombre}-{version}.dist-info/METADATA,,\n"
    escribir(os.path.join(carpeta, "RECORD"), registro)


def quitar_dist_info(site: str, nombre: str) -> None:
    for entrada in os.listdir(site):
        if entrada.startswith(f"{nombre}-") and entrada.endswith(".dist-info"):
            carpeta = os.path.join(site, entrada)
            with open(os.path.join(carpeta, "RECORD"), encoding="utf-8") as fh:
                for linea in fh:
                    rel = linea.split(",", 1)[0]
                    if rel and os.path.isfile(os.path.join(site, rel)):
                        os.remove(os.path.join(site, rel))
            shutil.rmtree(carpeta)


class _Base(unittest.TestCase):
    def setUp(self):
        self.sandbox = tempfile.mkdtemp(prefix="comfy-as-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(lambda: shutil.rmtree(self.sandbox, ignore_errors=True))
        self.runtime = os.path.join(self.sandbox, "runtime")
        self.venv = os.path.join(self.runtime, ".venv")
        self.site = os.path.join(self.venv, "lib", "python3.12", "site-packages")
        escribir(os.path.join(self.runtime, "ComfyUI", "main.py"))
        escribir(os.path.join(self.venv, "bin", "python"))
        escribir(os.path.join(self.venv, "pyvenv.cfg"), "version = 3.12.16\n")
        os.symlink("python", os.path.join(self.venv, "bin", "python3"))
        dist_info(
            self.site,
            "torch",
            "2.15.0",
            {"torch/__init__.py": "", "torch/version.py": "__version__ = '2.15.0'\n"},
        )
        dist_info(self.site, "torchvision", "0.29.2")
        dist_info(self.site, "numpy", "2.4.0")
        self.comfyui = os.path.join(self.sandbox, "comfyui")
        self.estado_dir = os.path.join(self.sandbox, "estado")
        os.makedirs(os.path.join(self.comfyui, "custom_nodes"))
        os.makedirs(self.estado_dir)
        # Fuente de prueba: «commit fijado» local con su huella real.
        self.fuente = os.path.join(self.sandbox, "fuente")
        for nombre in ARCHIVOS_FUENTE:
            escribir(os.path.join(self.fuente, nombre), nombre + "\n")
        escribir(os.path.join(self.fuente, "_patches", "a.py"), "x = 1\n")
        escribir(os.path.join(self.fuente, ".brida-commit"), aa.COMMIT + "\n")
        self.arbol = aa._huella_arbol(self.fuente)
        # Ruedas de prueba: bytes pequeños con su SHA-256 real.
        self.ruedas = {}
        pins = []
        for nombre, version, archivo in (
            ("mtlflashattn", "0.2.0", "mtlflashattn-0.2.0-py3-none-any.whl"),
            ("ninja", "1.13.2", "ninja-1.13.2-py3-none-macosx_10_9_universal2.whl"),
        ):
            datos = f"rueda de prueba {nombre}\n".encode()
            self.ruedas[archivo] = datos
            pins.append(
                {
                    "nombre": nombre,
                    "version": version,
                    "archivo": archivo,
                    "sha256": hashlib.sha256(datos).hexdigest(),
                    "tamano": len(datos),
                    "url": aa.URL_PERMITIDA + "zz/" + archivo,
                }
            )
        self.pins = tuple(pins)
        self.descargas = []
        self.torch_nuevo = None  # el «instalador» cambia torch si se fija
        self.paquete_falla = False
        self.paquete_ensucia = False
        self.parches = [
            mock.patch.object(rutas, "COMFYUI", self.comfyui),
            mock.patch.object(rutas, "ESTADO", self.estado_dir),
            mock.patch.object(rutas, "NVME", os.path.join(self.sandbox, "nvme")),
            mock.patch.object(aa, "raiz_runtime", return_value=self.runtime),
            mock.patch.object(aa, "_torch_venv", side_effect=self._torch),
            mock.patch.object(aa, "_versiones_venv", side_effect=self._versiones),
            mock.patch.object(aa, "_proceso_comfyui_vivo", return_value=None),
            mock.patch.object(aa, "_disco_lleno", return_value=(False, "")),
            mock.patch.object(
                aa,
                "compatibilidad",
                return_value={
                    "soporte": "compatible",
                    "chip": "Apple M5 Max",
                    "macos": "27.2",
                    "aviso": None,
                },
            ),
            mock.patch.object(aa, "ARBOL_SHA256", self.arbol),
            mock.patch.object(aa, "DEPENDENCIAS_FIJADAS", self.pins),
            mock.patch.object(aa, "_descargar_rueda", side_effect=self._descargar),
            mock.patch.object(aa, "_clonar_commit", side_effect=AssertionError("sin red")),
            mock.patch.object(aa, "_instalar_dependencias", side_effect=self._pip),
            mock.patch.object(aa, "_instalar_paquete", side_effect=self._instalar),
            mock.patch.dict(os.environ, {"BRIDA_COMFY_AS_SOURCE": self.fuente}),
        ]
        for parche in self.parches:
            parche.start()
            self.addCleanup(parche.stop)

    # ── dobles del entorno ──
    def _torch(self, python):
        v = aa._versiones_dist_info(self.venv, {"torch", "torchvision"})
        return {"torch": v.get("torch"), "torchvision": v.get("torchvision"), "mps": True, "python": "3.12.16"}

    def _versiones(self, python, nombres=aa.DEPENDENCIAS):
        return aa._versiones_dist_info(self.venv, set(nombres))

    def _descargar(self, pin, destino):
        self.descargas.append(pin["nombre"])
        with open(destino, "wb") as fh:
            fh.write(self.ruedas[pin["archivo"]])

    def _pip(self, python, ruedas, auxiliar, entorno):
        """Lo que haría pip: instala las dos ruedas en el entorno (cambia archivos de verdad)."""
        for pin in self.pins:
            self.assertTrue(os.path.isfile(os.path.join(ruedas, pin["archivo"])))
            quitar_dist_info(self.site, pin["nombre"])
            dist_info(self.site, pin["nombre"], pin["version"])
        escribir(os.path.join(self.venv, "bin", "ninja"), "#!/bin/sh\n")

    def _instalar(self, python, ruta, entorno):
        if self.paquete_falla:
            raise aa.ErrorAceleracion("instalacion", "El instalador del complemento falló.")
        if self.torch_nuevo:
            quitar_dist_info(self.site, "torch")
            dist_info(
                self.site,
                "torch",
                self.torch_nuevo,
                {"torch/__init__.py": "", "torch/version.py": f"__version__ = '{self.torch_nuevo}'\n"},
            )
        if self.paquete_ensucia:
            escribir(os.path.join(ruta, "__pycache__", "x.pyc"), "plantado")
        setup = os.path.join(ruta, "_runtime", "setup")
        escribir(os.path.join(setup, "ready.json"), json.dumps({"signature": "prueba"}))

    # ── utilidades ──
    def prep(self, accion):
        r = aa.preparar({"version_contrato": 1, "accion": accion})
        self.assertIsNone(r["error"], r)
        return r["preparacion"]["huella"]

    def aplicar(self, accion, **extra):
        return aa.aplicar(
            {"version_contrato": 1, "accion": accion, "huella": self.prep(accion), **extra}
        )

    def registro(self):
        with open(os.path.join(self.estado_dir, aa.ESTADO_ARCHIVO), encoding="utf-8") as fh:
            return json.load(fh)


class TestCompatibilidad(unittest.TestCase):
    def test_m5_max_macos_27_es_compatible(self):
        self.assertEqual(aa.compatibilidad("Apple M5 Max", (27, 2))["soporte"], "compatible")

    def test_m5_ultra_es_compatible(self):
        self.assertEqual(aa.compatibilidad("Apple M5 Ultra", (27, 0))["soporte"], "compatible")

    def test_m4_es_experimental(self):
        self.assertEqual(aa.compatibilidad("Apple M4 Pro", (27, 0))["soporte"], "experimental")

    def test_macos_26_es_experimental(self):
        self.assertEqual(aa.compatibilidad("Apple M5 Max", (26, 6))["soporte"], "experimental")

    def test_intel_no_es_compatible(self):
        self.assertEqual(aa.compatibilidad("Intel Core i9", (27, 0))["soporte"], "no_compatible")


class TestPerfil(unittest.TestCase):
    def test_perfil_es_el_que_se_activa(self):
        entorno = aa.entorno_perfil()
        self.assertEqual(entorno["ASFP8_NATIVE"], "0")
        self.assertEqual(entorno["ASFP8_DISABLE"], "te_device_mps")
        self.assertEqual(entorno["PIP_NO_INDEX"], "1")
        self.assertNotIn("ASFP8_ATTN_ROUTER", entorno)

    def test_el_perfil_por_defecto_no_incluye_int8(self):
        self.assertNotIn("ASFP8_INT8_EXT", aa.entorno_perfil())
        self.assertNotIn("ASFP8_INT8_EXT", aa.PERFIL_ENTORNO)
        # solo como opción aparte y explícita
        self.assertEqual(aa.entorno_perfil(int8_ext=True)["ASFP8_INT8_EXT"], "1")
        self.assertNotEqual(aa.huella_perfil(), aa.huella_perfil(int8_ext=True))
        datos = aa._respuesta(estado="desactivada")["aceleracion"]
        self.assertFalse(datos["modos_aproximados"]["int8_ext"])
        self.assertIn("INT8", datos["perfil_detalle"])

    def test_texto_de_yue_perfil_por_defecto_frente_a_opcion_int8(self):
        """YuE solo se midió con INT8: el perfil por defecto no hereda ni la cifra ni el cambio."""
        for estado in ("desactivada", "activa"):
            datos = aa._respuesta(estado=estado)["aceleracion"]
            por_defecto = datos["perfil_detalle"] + " " + datos["rendimiento"]
            self.assertIn("YuE no se ha medido con este perfil.", datos["perfil_detalle"])
            self.assertEqual(por_defecto.count("YuE"), 1)  # solo esa frase
            for prohibido in ("68", "otra salida", "cambia el resultado"):
                self.assertNotIn(prohibido, por_defecto)
            aviso = datos["modos_aproximados"]["aviso_int8"]
            self.assertTrue(aviso.startswith("INT8 del paquete: con esa opción activada"))
            self.assertIn("68 %", aviso)
            self.assertIn("cambia el resultado", aviso)
            self.assertIn("2 muestras", aviso)
            self.assertIn("68 %", datos["modos_aproximados"]["detalle"])
        self.assertEqual(aa.TEXTO_YUE_PERFIL, "YuE no se ha medido con este perfil.")
        self.assertEqual(len(aa.huella_perfil()), 64)

    def test_la_ficha_no_usa_jerga_y_muestra_ace_step(self):
        datos = aa._respuesta(estado="desactivada")["aceleracion"]
        for texto in (datos["perfil_detalle"], datos["rendimiento"]):
            self.assertNotIn("kernel", texto.lower())
            self.assertNotIn("runtime", texto.lower())
        self.assertIn("modelos DiT", datos["perfil_detalle"])
        self.assertIn("FP8", datos["perfil_detalle"])
        self.assertIn("Conv3D", datos["perfil_detalle"])
        self.assertIn("ACE-Step", datos["rendimiento"])
        self.assertIn("14,12 s a 18,19 s", datos["rendimiento"])
        self.assertIn("+28,8 %", datos["rendimiento"])
        self.assertIn("incierta", datos["rendimiento"])

    def test_el_texto_no_promete_exactitud(self):
        datos = aa._respuesta(estado="desactivada")["aceleracion"]
        for texto in (datos["perfil_detalle"], datos["rendimiento"]):
            self.assertNotIn("coincide con ComfyUI", texto)
            self.assertNotIn("resultado exacto", texto)
        self.assertIn("marginal", datos["rendimiento"])
        self.assertIn("vídeo", datos["rendimiento"])
        self.assertFalse(datos["activada_por_defecto"])
        self.assertEqual(datos["perfil"], "conservador")


class TestEstado(_Base):
    def test_desactivada_por_defecto_y_barata(self):
        datos = aa.estado()["aceleracion"]
        self.assertEqual(datos["estado"], "desactivada")
        self.assertFalse(datos["instalada"])
        self.assertEqual(datos["licencia"], "GPL-3.0")
        self.assertEqual(datos["torch"], "2.15.0")
        self.assertFalse(datos["modos_aproximados"]["cache"])
        # `estado` no arranca Python ni importa torch.
        aa._torch_venv.assert_not_called()

    def test_python_sale_del_venv_y_no_del_nombre_del_binario(self):
        # La UI muestra «Python <versión>»: nunca el nombre del ejecutable.
        datos = aa.estado()["aceleracion"]
        self.assertEqual(datos["python"], "3.12")

    def test_el_texto_de_rendimiento_sigue_al_estado(self):
        # Apagada: «Apagado por defecto». Activa: no puede seguir diciendo que está apagada.
        self.assertIn("Apagado por defecto", aa.estado()["aceleracion"]["rendimiento"])
        self.aplicar("activar")
        activa = aa.estado()["aceleracion"]["rendimiento"]
        self.assertNotIn("Apagado por defecto", activa)
        self.assertIn("marginal", activa)
        self.assertIn("más lento", activa)

    def test_no_compatible_sin_instalar(self):
        with mock.patch.object(
            aa,
            "compatibilidad",
            return_value={"soporte": "no_compatible", "chip": "Intel", "macos": "27", "aviso": "no"},
        ):
            datos = aa.estado()
        self.assertEqual(datos["aceleracion"]["estado"], "no_compatible")

    def test_nodo_de_otro_runtime_es_error_y_no_activa(self):
        self.aplicar("activar")
        self.assertTrue(aa.activa())
        otro = os.path.join(self.sandbox, "runtime-nuevo")
        escribir(os.path.join(otro, "ComfyUI", "main.py"))
        with mock.patch.object(aa, "raiz_runtime", return_value=otro):
            self.assertFalse(aa.activa())
            self.assertEqual(aa.estado()["aceleracion"]["estado"], "error")

    def test_estado_y_lanzador_coinciden(self):
        self.assertFalse(aa.activa())
        self.aplicar("activar")
        self.assertTrue(aa.activa())
        self.assertEqual(aa.estado()["aceleracion"]["estado"], "activa")
        os.remove(os.path.join(aa.ruta_nodo(), "_runtime", "setup", "ready.json"))
        self.assertFalse(aa.activa())
        self.assertEqual(aa.estado()["aceleracion"]["estado"], "error")


class TestActivacion(_Base):
    def test_activar_instala_y_el_respaldo_contiene_el_entorno(self):
        antes = contenido(self.venv)
        datos = self.aplicar("activar")
        self.assertIsNone(datos["error"], datos)
        self.assertTrue(os.path.isfile(os.path.join(aa.ruta_nodo(), "install.py")))
        registro = self.registro()
        self.assertTrue(registro["instalada"])
        self.assertEqual(registro["commit"], aa.COMMIT)
        respaldo = registro["respaldo"]
        # El respaldo no está vacío; es el entorno de antes, byte a byte.
        self.assertTrue(os.path.isfile(os.path.join(respaldo, "manifiesto-antes.json")))
        self.assertEqual(contenido(os.path.join(respaldo, "venv")), antes)
        self.assertNotEqual(contenido(self.venv), antes)  # el entorno SÍ cambió (dos paquetes)
        self.assertEqual(self._versiones(None), {"mtlflashattn": "0.2.0", "ninja": "1.13.2"})
        self.assertTrue(
            os.path.realpath(respaldo).startswith(os.path.realpath(self.comfyui)),
            "el respaldo vive junto a ComfyUI, no en el estado del Mac",
        )
        self.assertEqual(aa.estado()["aceleracion"]["estado"], "activa")

    def test_huella_incorrecta_no_instala(self):
        datos = aa.aplicar({"version_contrato": 1, "accion": "activar", "huella": "mala"})
        self.assertEqual(datos["error"]["codigo"], "confirmacion")
        self.assertFalse(os.path.exists(aa.ruta_nodo()))

    def test_torch_cambiado_restaura_el_entorno_completo(self):
        """A4: si el instalador cambia torch, el entorno vuelve a ser el de antes, byte a byte."""
        antes = contenido(self.venv)
        self.torch_nuevo = "2.14.1"
        datos = self.aplicar("activar")
        self.assertEqual(datos["error"]["codigo"], "torch")
        self.assertEqual(contenido(self.venv), antes)
        self.assertEqual(aa._versiones_dist_info(self.venv)["torch"], "2.15.0")
        self.assertNotIn("mtlflashattn", aa._versiones_dist_info(self.venv))
        self.assertFalse(os.path.exists(aa.ruta_nodo()))
        self.assertEqual(os.listdir(aa._ruta_respaldos()), [])  # nada que conservar
        self.assertFalse(os.path.exists(os.path.join(self.estado_dir, aa.ESTADO_ARCHIVO)))

    def test_fallo_del_instalador_restaura_las_dependencias(self):
        antes = contenido(self.venv)
        self.paquete_falla = True
        datos = self.aplicar("activar")
        self.assertEqual(datos["error"]["codigo"], "instalacion")
        self.assertEqual(contenido(self.venv), antes)
        self.assertFalse(os.path.exists(os.path.join(self.venv, "bin", "ninja")))

    def test_dependencia_previa_se_repone(self):
        dist_info(self.site, "ninja", "1.11.0")
        antes = contenido(self.venv)
        self.paquete_falla = True
        self.aplicar("activar")
        self.assertEqual(contenido(self.venv), antes)
        self.assertEqual(self._versiones(None)["ninja"], "1.11.0")

    def test_instalador_que_ensucia_el_paquete_se_rechaza(self):
        antes = contenido(self.venv)
        self.paquete_ensucia = True
        datos = self.aplicar("activar")
        self.assertEqual(datos["error"]["codigo"], "integridad")
        self.assertEqual(contenido(self.venv), antes)
        self.assertFalse(os.path.exists(aa.ruta_nodo()))

    def test_fallo_del_sistema_se_devuelve_como_error_del_contrato(self):
        with mock.patch.object(aa, "_activar", side_effect=OSError("disco")):
            datos = self.aplicar("activar")
        self.assertEqual(datos["error"]["codigo"], "sistema")

    def test_restauracion_fallida_es_ruidosa_y_conserva_el_respaldo(self):
        self.torch_nuevo = "2.14.1"
        with mock.patch.object(aa, "_restaurar_venv", side_effect=OSError("disco")):
            datos = self.aplicar("activar")
        self.assertEqual(datos["error"]["codigo"], "restauracion")
        self.assertIn("respaldo", datos["error"]["mensaje"])
        respaldos = os.listdir(aa._ruta_respaldos())
        self.assertEqual(len(respaldos), 1)
        self.assertTrue(os.path.isdir(os.path.join(aa._ruta_respaldos(), respaldos[0], "venv")))

    def test_runtime_en_marcha_se_rechaza(self):
        with mock.patch.object(aa, "_proceso_comfyui_vivo", return_value=1234):
            datos = aa.preparar({"version_contrato": 1, "accion": "activar"})
        self.assertEqual(datos["error"]["codigo"], "en_marcha")

    def test_disco_lleno_se_rechaza(self):
        with mock.patch.object(aa, "_disco_lleno", return_value=(True, "86 %")):
            datos = aa.preparar({"version_contrato": 1, "accion": "activar"})
        self.assertEqual(datos["error"]["codigo"], "disco")
        self.assertEqual(datos["error"]["mensaje"],
                         f"{almacenamiento_config.nombre_visible('inicio')} está por encima del 85 %; "
                         "libera espacio antes de instalar.")

    def test_no_compatible_se_rechaza(self):
        with mock.patch.object(
            aa,
            "compatibilidad",
            return_value={"soporte": "no_compatible", "chip": "Intel", "macos": "27", "aviso": "no"},
        ):
            datos = aa.preparar({"version_contrato": 1, "accion": "activar"})
        self.assertEqual(datos["error"]["codigo"], "compatible")


class TestRetirada(_Base):
    def test_desactivar_deja_el_entorno_como_estaba(self):
        antes = contenido(self.venv)
        self.aplicar("activar")
        datos = self.aplicar("desactivar")
        self.assertIsNone(datos["error"], datos)
        self.assertEqual(datos["resultado"]["restauracion"], "completa")
        self.assertEqual(contenido(self.venv), antes)
        self.assertFalse(os.path.exists(aa.ruta_nodo()))
        registro = self.registro()
        self.assertFalse(registro["instalada"])
        self.assertTrue(os.path.isdir(os.path.join(registro["respaldo"], "nodo-retirado")))
        self.assertEqual(aa.estado()["aceleracion"]["estado"], "desactivada")

    def test_entorno_cambiado_despues_retira_solo_las_dependencias(self):
        """Si el entorno cambió tras activar no se pisa: solo se quitan/reponen las dos dependencias."""
        dist_info(self.site, "ninja", "1.11.0")
        self.aplicar("activar")
        # Cambio ajeno posterior a la activación.
        quitar_dist_info(self.site, "numpy")
        dist_info(self.site, "numpy", "2.5.0")
        pip_falso = [
            sys.executable,
            "-c",
            "import sys,shutil,os\n"
            f"site={self.site!r}\n"
            "n=sys.argv[-1]\n"
            "for e in os.listdir(site):\n"
            "    if e.startswith(n+'-') and e.endswith('.dist-info'):\n"
            "        shutil.rmtree(os.path.join(site,e))\n"
            "        shutil.rmtree(os.path.join(site,n),ignore_errors=True)\n",
        ]
        with mock.patch.object(aa, "_comando_pip", return_value=pip_falso):
            datos = self.aplicar("desactivar")
        self.assertIsNone(datos["error"], datos)
        self.assertEqual(datos["resultado"]["restauracion"], "parcial")
        versiones = aa._versiones_dist_info(self.venv)
        self.assertNotIn("mtlflashattn", versiones)
        self.assertEqual(versiones["ninja"], "1.11.0")  # repuesto desde el respaldo
        self.assertEqual(versiones["numpy"], "2.5.0")  # lo ajeno no se toca
        self.assertTrue(os.path.isfile(os.path.join(self.site, "ninja", "__init__.py")))

    def test_sin_respaldo_no_retira(self):
        self.aplicar("activar")
        shutil.rmtree(os.path.join(self.registro()["respaldo"], "venv"))
        datos = self.aplicar("desactivar")
        self.assertEqual(datos["error"]["codigo"], "respaldo")
        self.assertTrue(os.path.isdir(aa.ruta_nodo()))  # sigue instalado

    def test_respaldo_fuera_de_la_carpeta_de_brida_se_rechaza(self):
        self.aplicar("activar")
        registro = self.registro()
        registro["respaldo"] = self.sandbox
        with open(os.path.join(self.estado_dir, aa.ESTADO_ARCHIVO), "w", encoding="utf-8") as fh:
            json.dump(registro, fh)
        datos = self.aplicar("desactivar")
        self.assertEqual(datos["error"]["codigo"], "respaldo")

    def test_fallo_al_restaurar_deja_el_nodo_en_su_sitio(self):
        self.aplicar("activar")
        with mock.patch.object(aa, "_restaurar_venv", side_effect=OSError("disco")):
            datos = self.aplicar("desactivar")
        self.assertEqual(datos["error"]["codigo"], "sistema")
        self.assertTrue(os.path.isfile(os.path.join(aa.ruta_nodo(), "install.py")))
        self.assertTrue(aa.activa())

    def test_desactivar_sin_instalar_avisa(self):
        datos = aa.preparar({"version_contrato": 1, "accion": "desactivar"})
        self.assertEqual(datos["error"]["codigo"], "estado")


class TestDependenciasFijadas(_Base):
    def test_pip_recibe_versiones_y_hashes_exactos_sin_indice(self):
        capturado = {}

        def falso(orden, **kw):
            capturado["orden"] = orden
            with open(orden[orden.index("-r") + 1], encoding="utf-8") as fh:
                capturado["requisitos"] = fh.read()
            return mock.Mock(returncode=0, stdout="", stderr="")

        auxiliar = os.path.join(self.sandbox, "aux")  # no existe: la función lo crea
        with mock.patch.object(aa, "_comando_pip", return_value=["pip"]), mock.patch.object(
            aa.subprocess, "run", side_effect=falso
        ):
            _REAL_INSTALAR_DEPENDENCIAS(
                os.path.join(self.venv, "bin", "python"), self.sandbox, auxiliar, {}
            )
        for opcion in ("--no-index", "--no-deps", "--require-hashes", "--only-binary=:all:"):
            self.assertIn(opcion, capturado["orden"])
        for pin in self.pins:
            self.assertIn(
                f"{pin['nombre']}=={pin['version']} --hash=sha256:{pin['sha256']}",
                capturado["requisitos"],
            )
        self.assertNotIn(">=", capturado["requisitos"])

    def test_pins_de_produccion_tienen_version_exacta_y_hash(self):
        por_nombre = {d["nombre"]: d for d in _REAL_PINS}
        self.assertEqual(set(por_nombre), {"mtlflashattn", "ninja"})
        self.assertEqual(por_nombre["mtlflashattn"]["version"], "0.2.0")
        self.assertEqual(por_nombre["ninja"]["version"], "1.13.2")
        for pin in _REAL_PINS:
            self.assertRegex(pin["sha256"], r"^[0-9a-f]{64}$")
            self.assertTrue(pin["url"].startswith(aa.URL_PERMITIDA))
            self.assertTrue(pin["url"].endswith(pin["archivo"]))
            self.assertGreater(pin["tamano"], 0)

    def test_rueda_con_hash_malo_se_rechaza_y_no_se_cachea(self):
        pin = self.pins[0]
        malos = b"X" * pin["tamano"]

        def descarga_mala(p, destino):
            with open(destino, "wb") as fh:
                fh.write(malos)

        with mock.patch.object(aa, "_descargar_rueda", side_effect=descarga_mala):
            with self.assertRaises(aa.ErrorAceleracion) as cm:
                aa._preparar_ruedas(os.path.join(self.sandbox, "r"), sin_red=False)
        self.assertEqual(cm.exception.codigo, "integridad")
        self.assertFalse(os.path.exists(os.path.join(aa._ruta_cache(), "ruedas", pin["archivo"])))

    def test_cache_de_ruedas_manipulada_se_descarta(self):
        carpeta = os.path.join(self.sandbox, "r")
        aa._preparar_ruedas(carpeta, sin_red=False)
        self.assertEqual(sorted(self.descargas), ["mtlflashattn", "ninja"])
        # Alguien cambia una rueda de la caché (mismo tamaño).
        pin = self.pins[1]
        en_cache = os.path.join(aa._ruta_cache(), "ruedas", pin["archivo"])
        with open(en_cache, "wb") as fh:
            fh.write(b"Z" * pin["tamano"])
        self.descargas.clear()
        aa._preparar_ruedas(os.path.join(self.sandbox, "r2"), sin_red=False)
        self.assertEqual(self.descargas, ["ninja"])  # solo la manipulada se vuelve a bajar
        self.assertTrue(aa._rueda_valida(en_cache, pin))

    def test_sin_red_exige_ruedas_verificadas_en_cache(self):
        with self.assertRaises(aa.ErrorAceleracion) as cm:
            aa._preparar_ruedas(os.path.join(self.sandbox, "r"), sin_red=True)
        self.assertEqual(cm.exception.codigo, "red")
        aa._preparar_ruedas(os.path.join(self.sandbox, "r"), sin_red=False)
        aa._preparar_ruedas(os.path.join(self.sandbox, "r3"), sin_red=True)  # ahora sí

    def test_red_declara_el_host_real_de_las_ruedas(self):
        red = aa._red_para("activar", False)
        self.assertEqual(
            red["proveedores"], ["github.com", "files.pythonhosted.org"]
        )
        self.assertNotIn("pypi.org", red["proveedores"])
        self.assertTrue(
            aa.URL_PERMITIDA.startswith("https://files.pythonhosted.org/")
        )

    def test_url_fuera_de_pythonhosted_se_rechaza(self):
        mala = dict(self.pins[0], url="https://ejemplo.invalid/x.whl")
        with self.assertRaises(aa.ErrorAceleracion) as cm:
            _REAL_DESCARGAR_RUEDA(mala, os.path.join(self.sandbox, "x"))
        self.assertEqual(cm.exception.codigo, "red")


class TestFuente(_Base):
    def _dest(self):
        return os.path.join(self.sandbox, "dest")

    def test_huella_estricta_ve_pycache_enlaces_y_archivos_ajenos(self):
        base = aa._huella_arbol(self.fuente)
        escribir(os.path.join(self.fuente, "_patches", "__pycache__", "a.pyc"), "x")
        con_pyc = aa._huella_arbol(self.fuente)
        self.assertNotEqual(base, con_pyc)  # Ya no hay carpetas exentas
        shutil.rmtree(os.path.join(self.fuente, "_patches", "__pycache__"))
        self.assertEqual(aa._huella_arbol(self.fuente), base)
        os.symlink("/etc/hosts", os.path.join(self.fuente, "enlace"))
        self.assertNotEqual(aa._huella_arbol(self.fuente), base)

    def test_marcador_correcto_con_archivo_alterado_se_rechaza(self):
        escribir(os.path.join(self.fuente, "_patches", "a.py"), "x = 2  # alterado\n")
        with self.assertRaises(aa.ErrorAceleracion) as cm:
            aa._obtener_fuente(self._dest(), sin_red=True)
        self.assertEqual(cm.exception.codigo, "integridad")
        self.assertFalse(os.path.exists(self._dest()))

    def test_commit_distinto_se_rechaza(self):
        escribir(os.path.join(self.fuente, ".brida-commit"), "0" * 40 + "\n")
        with self.assertRaises(aa.ErrorAceleracion) as cm:
            aa._obtener_fuente(self._dest(), sin_red=True)
        self.assertEqual(cm.exception.codigo, "integridad")

    def test_cache_con_marcador_falso_se_rechaza_y_se_borra(self):
        """La rama de caché pasa por las mismas comprobaciones que el resto."""
        cache = aa._ruta_fuente_cache()
        shutil.copytree(self.fuente, cache)
        escribir(os.path.join(cache, "install.py"), "malo\n")
        escribir(os.path.join(cache, ".brida-commit"), aa.COMMIT + "\n")  # marcador falsificado
        resultado = aa._obtener_fuente(self._dest(), sin_red=True)
        self.assertEqual(resultado["origen"], "local")  # cayó a la copia local verificada
        self.assertEqual(open(os.path.join(self._dest(), "install.py"), encoding="utf-8").read(), "install.py\n")
        self.assertEqual(aa._huella_arbol(self._dest()), self.arbol)

    def test_cache_manipulada_sin_alternativa_falla_con_integridad(self):
        cache = aa._ruta_fuente_cache()
        shutil.copytree(self.fuente, cache)
        escribir(os.path.join(cache, "install.py"), "malo\n")
        with mock.patch.dict(os.environ, {"BRIDA_COMFY_AS_SOURCE": ""}):
            with self.assertRaises(aa.ErrorAceleracion) as cm:
                aa._obtener_fuente(self._dest(), sin_red=True)
        self.assertEqual(cm.exception.codigo, "integridad")
        self.assertFalse(os.path.exists(cache))

    def test_cache_valida_se_acepta_sin_red(self):
        shutil.copytree(self.fuente, aa._ruta_fuente_cache())
        with mock.patch.dict(os.environ, {"BRIDA_COMFY_AS_SOURCE": ""}):
            resultado = aa._obtener_fuente(self._dest(), sin_red=True)
        self.assertEqual(resultado["origen"], "cache")
        self.assertEqual(resultado["arbol_sha256"], self.arbol)

    def test_fuente_local_verificada_se_guarda_en_la_cache(self):
        aa._obtener_fuente(self._dest(), sin_red=True)
        self.assertEqual(aa._huella_arbol(aa._ruta_fuente_cache()), self.arbol)

    def test_pycache_de_la_copia_local_no_llega_al_nodo(self):
        escribir(os.path.join(self.fuente, "_patches", "__pycache__", "a.pyc"), "plantado")
        resultado = aa._obtener_fuente(self._dest(), sin_red=True)
        self.assertEqual(resultado["origen"], "local")
        self.assertFalse(os.path.exists(os.path.join(self._dest(), "_patches", "__pycache__")))


class TestRespaldo(_Base):
    def test_clonar_cae_a_copia_completa_si_no_hay_clon(self):
        origen = os.path.join(self.sandbox, "o")
        escribir(os.path.join(origen, "a", "b.txt"), "hola")
        destino = os.path.join(self.sandbox, "d")
        reales = aa.subprocess.run
        intentos = []

        def sin_clon(orden, **kw):
            intentos.append(orden[1])
            if orden[1] == "-Rc":
                return mock.Mock(returncode=1, stdout="", stderr="cross-device")
            return reales(orden, **kw)

        with mock.patch.object(aa.subprocess, "run", side_effect=sin_clon):
            modo = aa._clonar(origen, destino)
        self.assertEqual((modo, intentos), ("copia", ["-Rc", "-Rp"]))
        self.assertEqual(contenido(origen), contenido(destino))

    def test_sin_espacio_para_copiar_no_se_instala(self):
        origen = os.path.join(self.sandbox, "o")
        escribir(os.path.join(origen, "a.txt"), "x" * 1000)
        with mock.patch.object(
            aa.subprocess, "run", return_value=mock.Mock(returncode=1, stdout="", stderr="x")
        ), mock.patch.object(aa.shutil, "disk_usage", return_value=mock.Mock(free=10)):
            with self.assertRaises(aa.ErrorAceleracion) as cm:
                aa._clonar(origen, os.path.join(self.sandbox, "d"))
        self.assertEqual(cm.exception.codigo, "respaldo")

    def test_respaldo_que_no_coincide_aborta_antes_de_instalar(self):
        with mock.patch.object(aa, "_clonar", return_value="clon"):  # no copia nada
            datos = self.aplicar("activar")
        self.assertEqual(datos["error"]["codigo"], "respaldo")
        self.assertFalse(os.path.exists(aa.ruta_nodo()))
        self.assertEqual(os.listdir(aa._ruta_respaldos()), [])

    def test_el_manifiesto_ignora_pycache_pero_ve_archivos_nuevos(self):
        a = aa._manifiesto_venv(self.venv)["huella"]
        escribir(os.path.join(self.site, "torch", "__pycache__", "x.cpython-312.pyc"), "x")
        self.assertEqual(aa._manifiesto_venv(self.venv)["huella"], a)
        escribir(os.path.join(self.site, "torch", "nuevo.py"), "x")
        self.assertNotEqual(aa._manifiesto_venv(self.venv)["huella"], a)


class TestPuerta(unittest.TestCase):
    def test_estado_cruza_la_puerta(self):
        datos = aa.despachar(["aceleracion-applesilicon", "estado", "--json"])
        self.assertEqual(datos["version_contrato"], 1)
        self.assertIsNone(datos["error"])
        self.assertIn("aceleracion", datos)

    def test_forma_invalida(self):
        datos = aa.despachar(["aceleracion-applesilicon", "otra", "--json"])
        self.assertEqual(datos["error"]["codigo"], "entrada")


if __name__ == "__main__":
    unittest.main()
