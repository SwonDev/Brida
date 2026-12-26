"""Raíces configurables: raices.json en el directorio de configuración de Brida.

- Con la configuración vigente (sin archivo), las raíces resultantes son las de siempre.
- Un directorio temporal fuera de convención heredada resuelve todas las raíces allí.
- Las raíces se validan: absolutas, existentes o creables, sin «..». Una configuración no válida
  no tumba el import: queda en `rutas.RAICES_ERROR` y las órdenes que necesitan el volumen
  fallan cerradas con un mensaje accionable.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path

FIXTURE_BIBLIOTECAS = Path(__file__).resolve().parents[3] / "App/Tests/GestorModelosTests/Fixtures/bibliotecas.json"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

# La carga del módulo no debe resolver raíces ni consultar `/Volumes`; la guarda mantiene el inventario externo vacío
# durante la importación de la focal por si una regresión vuelve a hacerlo.
_listdir_real = os.listdir


def _listdir_con_volumenes_simulados(ruta):
    try:
        ruta_texto = os.fspath(ruta)
    except TypeError:
        return _listdir_real(ruta)
    return [] if ruta_texto == "/Volumes" else _listdir_real(ruta)


with mock.patch("os.listdir", side_effect=_listdir_con_volumenes_simulados):
    from gestor_modelos import almacenamiento_config, rutas  # noqa: E402

def _escribe_config(directorio, datos):
    config = os.path.join(directorio, "raices.json")
    with open(config, "w", encoding="utf-8") as f:
        json.dump(datos, f)
    return config


class TestTemporalesDeDesarrollo(unittest.TestCase):
    """`rutas.BRIDA_TMP` y el sandbox de pruebas nunca caen en un volumen de red ni en el troncal de datos.

    Sin `BRIDA_TMP`, la regla heredada usaba `<volumen de datos>/tmp`; hoy ese volumen es BibliotecaCompartida por SMB y la
    suite se cuelga al pedir un `flock`. La decisión es que las pruebas usen `<checkout>/tmp` local.
    """

    def _subproceso(self, entorno_extra, antes_de_leer=""):
        env = {k: v for k, v in os.environ.items() if k != "GESTOR_TEST_INTERNO"}
        for var in ("GESTOR_PRUEBA", "GESTOR_PRUEBA_RAIZ", "GESTOR_TMP_PRUEBAS", "BRIDA_TMP", "BRIDA_DATA_ROOT", "BRIDA_PROJECT_ROOT"):
            env.pop(var, None)
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONPATH"] = LIB
        env.update(entorno_extra)
        codigo = (
            "import importlib, os, sys\n"
            f"sys.path.insert(0, {LIB!r})\n"
            "listdir_real = os.listdir\n"
            "def listdir_simulado(ruta):\n"
            "    try: ruta_texto = os.fspath(ruta)\n"
            "    except TypeError: return listdir_real(ruta)\n"
            "    return [] if ruta_texto == os.path.join(os.sep, 'Volumes') else listdir_real(ruta)\n"
            "os.listdir = listdir_simulado\n"
            "from gestor_modelos import almacenamiento_config, rutas\n"
            f"{antes_de_leer}"
            "print('TMP:', rutas.BRIDA_TMP)\n"
            "print('BASE:', rutas.NVME_PRUEBAS_BASE)\n"
        )
        return subprocess.run([sys.executable, "-c", codigo], capture_output=True, text=True,
                              env=env, cwd=LIB, timeout=120)

    def _valor(self, salida, etiqueta):
        for linea in salida.splitlines():
            if linea.startswith(etiqueta):
                return linea[len(etiqueta):].strip()
        raise AssertionError(f"sin línea {etiqueta}: {salida}")

    def test_sin_brida_tmp_el_sandbox_es_local_y_no_es_el_volumen_de_datos(self):
        r = self._subproceso({})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        tmp = self._valor(r.stdout, "TMP:")
        base = self._valor(r.stdout, "BASE:")
        self.assertFalse(tmp.startswith(os.path.join(os.sep, "Volumes")), f"el temporal no debe estar en /Volumes: {tmp}")
        self.assertEqual(os.path.dirname(base), tmp)
        self.assertEqual(base, os.path.join(tmp, "pruebas-gestor"))
        # No se toca nada: la carpeta solo se crea cuando alguien la usa.
        self.assertNotIn("DATOS_ANTIGUOS", tmp)

    def test_una_brida_tmp_de_red_se_rechaza(self):
        # Volumen sintético con la clasificación inyectada: no depende de ningún montaje ni lo sondea. El paquete
        # ya importa `rutas` al cargarse, así que se recarga para repetir la decisión del arranque.
        red = os.path.join(os.environ.get("TMPDIR") or tempfile.gettempdir(), "volumen-red-sintetico", "tmp")
        for estado in ("RED", "INDETERMINADA"):
            with self.subTest(estado=estado):
                r = self._subproceso({}, antes_de_leer=(
                    "real = almacenamiento_config.localidad\n"
                    "almacenamiento_config.localidad = lambda ruta: "
                    f"almacenamiento_config.{estado} if os.fspath(ruta) == {red!r} else real(ruta)\n"
                    f"os.environ['BRIDA_TMP'] = {red!r}\n"
                    "importlib.reload(rutas)\n"
                ))
                self.assertNotEqual(r.returncode, 0)
                self.assertIn("volumen de red", r.stderr)
                self.assertNotIn(red, r.stdout)


class TestSinConfig(unittest.TestCase):
    def test_sin_troncal_deriva_desde_un_inventario_aislado(self):
        with tempfile.TemporaryDirectory(prefix="raices-sin-config-") as d:
            volumenes = os.path.join(d, "volumenes")
            os.makedirs(volumenes)
            nvme = os.path.join(volumenes, rutas.NVME_NO_MONTADO, "AI")
            with mock.patch.object(rutas, "_detectar_nvme", return_value=nvme):
                efectivas = rutas.raices_efectivas(os.path.join(d, "raices.json"))
        self.assertEqual(efectivas["nvme"], nvme)
        self.assertEqual(efectivas["hf_hub"], os.path.join(nvme, "huggingface", "hub"))
        esperado_runtimes = os.path.join(os.path.expanduser("~"), "AI", "runtimes")
        self.assertEqual(efectivas["runtimes"], esperado_runtimes)
        self.assertEqual(efectivas["generaciones"], os.path.join(nvme, "generaciones"))
        self.assertEqual(efectivas["estado"], os.path.join(nvme, "estado", "modelos-motores"))


class TestDeteccionConRaizInyectada(unittest.TestCase):
    def test_elige_el_volumen_con_AI_y_usa_placeholder_si_hay_varios(self):
        with tempfile.TemporaryDirectory(prefix="raices-volumenes-sinteticos-") as volumenes:
            datos = os.path.join(volumenes, "Datos")
            os.makedirs(os.path.join(datos, "AI"))
            os.makedirs(os.path.join(volumenes, "Otro", "datos"))
            acepta_directorio_sintetico = os.path.isdir

            self.assertEqual(
                rutas._detectar_nvme(raiz_volumenes=volumenes, verificar_montaje=acepta_directorio_sintetico,
                                     declaradas=[]),
                os.path.join(datos, "AI"),
            )

            copia = os.path.join(volumenes, "Copia")
            os.makedirs(os.path.join(copia, "AI"))
            self.assertEqual(
                rutas._detectar_nvme(raiz_volumenes=volumenes, verificar_montaje=acepta_directorio_sintetico,
                                     declaradas=[]),
                os.path.join(volumenes, rutas.NVME_NO_MONTADO, "AI"),
            )

    def test_el_marcador_brida_volumen_basta_sin_carpeta_AI(self):
        """La biblioteca se reconoce por la carpeta `AI` o por el marcador `.brida-volumen`, sin
        exigir `directorio histórico concreto` (la forma de convención heredada)."""
        with tempfile.TemporaryDirectory(prefix="raices-marcador-") as volumenes:
            datos = os.path.join(volumenes, "BibliotecaCompartida")
            os.makedirs(os.path.join(datos, "AI"))
            with open(os.path.join(datos, ".brida-volumen"), "w", encoding="utf-8") as f:
                f.write("token\n")
            self.assertEqual(
                rutas._detectar_nvme(raiz_volumenes=volumenes, verificar_montaje=os.path.isdir,
                                     declaradas=[]),
                os.path.join(datos, "AI"),
            )

    def test_un_volumen_sin_AI_ni_marcador_no_sirve(self):
        with tempfile.TemporaryDirectory(prefix="raices-sin-marcador-") as volumenes:
            os.makedirs(os.path.join(volumenes, "Otro", "datos"))
            self.assertEqual(
                rutas._detectar_nvme(raiz_volumenes=volumenes, verificar_montaje=os.path.isdir,
                                     declaradas=[]),
                os.path.join(volumenes, rutas.NVME_NO_MONTADO, "AI"),
            )

    def test_en_prueba_aislada_no_enumera_volumes(self):
        """En prueba aislada la detección del volumen no enumera `/Volumes` del Mac."""
        if not rutas.PRUEBA:
            self.skipTest("solo aplica a prueba aislada")
        listdir_real = os.listdir
        llamadas = []

        def listdir_guardado(ruta, *args, **kwargs):
            if os.fspath(ruta) == "/Volumes":
                llamadas.append(ruta)
                raise AssertionError("se enumeró /Volumes en prueba aislada")
            return listdir_real(ruta, *args, **kwargs)

        with mock.patch.object(rutas.os, "listdir", side_effect=listdir_guardado):
            resultado = rutas._detectar_nvme(declaradas=[], config_almacenamiento={})
        self.assertEqual(llamadas, [])
        self.assertEqual(resultado, os.path.join("/Volumes", rutas.NVME_NO_MONTADO, "AI"))

    def test_la_biblioteca_declarada_manda_sobre_la_deteccion_por_volumen(self):
        """La biblioteca es la del volumen declarado en `almacenamiento.json` (troncal/additional)."""
        with tempfile.TemporaryDirectory(prefix="raices-declarada-") as volumenes:
            otro = os.path.join(volumenes, "Otro")
            os.makedirs(os.path.join(otro, "AI"))
            declarada = os.path.join(volumenes, "Declarada", "AI")
            self.assertEqual(
                rutas._detectar_nvme(raiz_volumenes=volumenes, verificar_montaje=os.path.isdir,
                                     declaradas=[declarada]),
                declarada,
            )

    def test_dos_bibliotecas_declaradas_sin_eleccion_no_se_deciden_por_azar(self):
        with tempfile.TemporaryDirectory(prefix="raices-dos-declaradas-") as volumenes:
            self.assertEqual(
                rutas._detectar_nvme(raiz_volumenes=volumenes, verificar_montaje=os.path.isdir,
                                     declaradas=[os.path.join(volumenes, "A", "AI"),
                                                 os.path.join(volumenes, "B", "AI")]),
                os.path.join(volumenes, rutas.NVME_NO_MONTADO, "AI"),
            )

    def test_troncal_con_uuid_coincidente_elige_entre_dos_candidatos(self):
        with tempfile.TemporaryDirectory(prefix="raices-troncal-valido-") as temporal:
            temporal = os.path.realpath(temporal)
            volumenes = os.path.join(temporal, "volumenes")
            troncal = os.path.join(volumenes, "Troncal")
            adicional = os.path.join(volumenes, "Adicional")
            for volumen in (troncal, adicional):
                os.makedirs(os.path.join(volumen, "AI"))
            config = {
                "version": 1,
                "protegerDiscoInterno": False,
                "troncal": {"nombre": "Troncal", "ruta": troncal, "uuid": "uuid-troncal"},
                "adicionales": [{"tipos": ["modelos"], "volumen": {
                    "nombre": "Adicional", "ruta": adicional, "uuid": "uuid-adicional"}}],
            }

            def es_montaje_sintetico(ruta):
                return ruta == Path(troncal)

            with mock.patch.object(Path, "is_mount", es_montaje_sintetico), \
                 mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value="uuid-troncal"):
                raiz = rutas._detectar_nvme(
                    raiz_volumenes=volumenes,
                    verificar_montaje=os.path.isdir,
                    declaradas=[],
                    config_almacenamiento=config,
                )

            self.assertEqual(raiz, os.path.join(troncal, "AI"))

    def test_troncal_desmontado_falla_cerrado_aunque_haya_candidatos(self):
        with tempfile.TemporaryDirectory(prefix="raices-troncal-desmontado-") as temporal:
            temporal = os.path.realpath(temporal)
            volumenes = os.path.join(temporal, "volumenes")
            troncal = os.path.join(volumenes, "Troncal")
            for nombre in ("Troncal", "Copia"):
                os.makedirs(os.path.join(volumenes, nombre, "AI"))
            config = {"version": 1, "troncal": {
                "nombre": "Troncal", "ruta": troncal, "uuid": "uuid-troncal"}}

            # La identidad debe coincidir para que esta prueba aísle el cerrojo de montaje:
            # si se elimina esa guarda, no puede seguir fallando por un UUID desconocido.
            with mock.patch.object(Path, "is_mount", return_value=False), \
                 mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value="uuid-troncal"):
                raiz = rutas._detectar_nvme(
                    raiz_volumenes=volumenes,
                    verificar_montaje=os.path.isdir,
                    declaradas=[],
                    config_almacenamiento=config,
                )

            self.assertEqual(raiz, os.path.join(volumenes, rutas.NVME_NO_MONTADO, "AI"))

    def test_troncal_con_uuid_distinto_falla_cerrado_aunque_haya_candidatos(self):
        with tempfile.TemporaryDirectory(prefix="raices-troncal-uuid-distinto-") as temporal:
            temporal = os.path.realpath(temporal)
            volumenes = os.path.join(temporal, "volumenes")
            troncal = os.path.join(volumenes, "Troncal")
            for nombre in ("Troncal", "Copia"):
                os.makedirs(os.path.join(volumenes, nombre, "AI"))
            config = {"version": 1, "troncal": {
                "nombre": "Troncal", "ruta": troncal, "uuid": "uuid-anterior"}}

            def es_montaje_sintetico(ruta):
                return ruta == Path(troncal)

            with mock.patch.object(Path, "is_mount", es_montaje_sintetico), \
                 mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value="uuid-actual"):
                estado = almacenamiento_config.verificar_volumen(config["troncal"], config=config)
                raiz = rutas._detectar_nvme(
                    raiz_volumenes=volumenes,
                    verificar_montaje=os.path.isdir,
                    declaradas=[],
                    config_almacenamiento=config,
                )

            self.assertEqual(estado["estado"], almacenamiento_config.SIN_VERIFICAR)
            self.assertEqual(raiz, os.path.join(volumenes, rutas.NVME_NO_MONTADO, "AI"))

    def test_los_adicionales_siguen_siendo_bibliotecas_declaradas(self):
        with tempfile.TemporaryDirectory(prefix="raices-adicionales-validos-") as temporal:
            temporal = os.path.realpath(temporal)
            troncal = os.path.join(temporal, "Troncal")
            adicional = os.path.join(temporal, "Adicional")
            config = {
                "version": 1,
                "troncal": {"ruta": troncal, "uuid": "uuid-troncal"},
                "adicionales": [{"tipos": ["modelos"], "volumen": {
                    "ruta": adicional, "uuid": "uuid-adicional"}}],
            }
            with mock.patch.object(rutas, "montaje_de", side_effect=lambda ruta: {"punto": ruta}), \
                 mock.patch.object(almacenamiento_config, "raiz_modelos",
                                   side_effect=lambda ruta: Path(ruta) / "AI"):
                bibliotecas = rutas._bibliotecas_declaradas(config)

            self.assertEqual(bibliotecas, [str(Path(troncal) / "AI"), str(Path(adicional) / "AI")])

    def test_destino_real_de_importacion_usa_el_volumen_adicional_de_datasets(self):
        from gestor_modelos import datasets_lora

        base_temporal = os.environ.get("BRIDA_TMP")
        with tempfile.TemporaryDirectory(
            prefix="raices-datasets-adicional-",
            dir=base_temporal if base_temporal and os.path.isdir(base_temporal) else None,
        ) as temporal:
            temporal = os.path.realpath(temporal)
            troncal = os.path.join(temporal, "Troncal")
            adicional = os.path.join(temporal, "Adicional")
            os.makedirs(troncal)
            os.makedirs(adicional)
            config = os.path.join(temporal, "almacenamiento.json")
            with open(config, "w", encoding="utf-8") as archivo:
                json.dump({
                    "version": 1,
                    "troncal": {"ruta": troncal, "uuid": "uuid-troncal"},
                    "adicionales": [{"tipos": ["datasets"], "volumen": {
                        "ruta": adicional, "uuid": "uuid-adicional"}}],
                }, archivo)

            def volumen_conectado(asignacion, *, config=None):
                raiz = asignacion["ruta"]
                return {"estado": almacenamiento_config.CONECTADO, "raiz": raiz, "punto": raiz}

            with mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": config}), \
                 mock.patch.object(almacenamiento_config, "verificar_volumen", side_effect=volumen_conectado), \
                 mock.patch.object(datasets_lora, "_en_disco_interno_o_temporal", return_value=False):
                raiz = almacenamiento_config.raiz_biblioteca("datasets")
                # `importar()` consume `destino_de()` antes de reservar y escribir el paquete.
                destino = datasets_lora.destino_de("dataset-lora", "sha256:" + "a" * 64)

            self.assertEqual(Path(raiz), Path(adicional))
            self.assertTrue(destino.startswith(os.path.join(adicional, "AI", "datasets", "lora")))
            self.assertFalse(destino.startswith(troncal))


class TestImportacionPerezosa(unittest.TestCase):
    """La raíz de red solo se verifica cuando una operación la necesita, nunca al importar rutas.py."""

    def _temporal(self, prefijo):
        base_temporal = os.environ.get("BRIDA_TMP")
        return tempfile.TemporaryDirectory(
            prefix=prefijo,
            dir=base_temporal if base_temporal and os.path.isdir(base_temporal) else None,
        )

    def _subproceso(self, directorio, script):
        casa = os.path.join(directorio, "casa")
        tmp = os.path.join(directorio, "tmp")
        os.makedirs(casa)
        os.makedirs(tmp)
        config = os.path.join(directorio, "almacenamiento.json")
        with open(config, "w", encoding="utf-8") as archivo:
            json.dump({"version": 1, "troncal": {
                "nombre": "Red suspendida", "ruta": "/Volumes/Red suspendida",
                "uuid": "red:smbfs://no-responde.invalid/datos"}}, archivo)
        entorno = {
            "HOME": casa,
            "TMPDIR": tmp,
            "PYTHONPATH": LIB,
            "PYTHONDONTWRITEBYTECODE": "1",
            "BRIDA_ALMACENAMIENTO_CONFIG": config,
            "BRIDA_VOLUMENES_RED": os.path.join(directorio, "registro-red.json"),
        }
        paquete = os.path.join(LIB, "gestor_modelos")
        preludio = f'''\
import importlib.util, os, sys, types
gestor_modelos = types.ModuleType("gestor_modelos")
gestor_modelos.__path__ = [{paquete!r}]
gestor_modelos.__package__ = "gestor_modelos"
sys.modules["gestor_modelos"] = gestor_modelos
spec = importlib.util.spec_from_file_location("gestor_modelos.almacenamiento_config", os.path.join({paquete!r}, "almacenamiento_config.py"))
almacenamiento_config = importlib.util.module_from_spec(spec)
sys.modules["gestor_modelos.almacenamiento_config"] = almacenamiento_config
spec.loader.exec_module(almacenamiento_config)
'''
        script = preludio + script
        return subprocess.run([sys.executable, "-c", script], cwd=LIB, env=entorno,
                              capture_output=True, text=True, timeout=5)

    def test_importar_rutas_con_troncal_colgado_tarda_menos_de_un_segundo_y_no_escribe_tofu(self):
        with self._temporal("raices-importacion-colgada-") as temporal:
            marcador = os.path.join(temporal, "token-tofu")
            script = f'''\
import importlib, os, time
verificaciones = []
listados = []
listdir_real = os.listdir
def listdir_guardado(ruta):
    if os.fspath(ruta) == "/Volumes":
        listados.append(ruta)
        raise AssertionError("rutas.py no debe listar /Volumes al importarse")
    return listdir_real(ruta)
os.listdir = listdir_guardado
def verificar_colgado(*args, **kwargs):
    verificaciones.append(True)
    time.sleep(1.25)
    with open({marcador!r}, "w", encoding="utf-8") as salida:
        salida.write("token")
    return {{"estado": almacenamiento_config.CONECTADO,
            "raiz": "/Volumes/Red suspendida", "punto": "/Volumes/Red suspendida"}}
almacenamiento_config.verificar_volumen = verificar_colgado
inicio = time.perf_counter()
importlib.import_module("gestor_modelos.rutas")
elapsed = time.perf_counter() - inicio
print(f"IMPORT_S={{elapsed:.3f}} VERIFICACIONES={{len(verificaciones)}} LISTADOS={{len(listados)}} TOKEN={{os.path.exists({marcador!r})}}")
assert elapsed < 1.0, "la importación excedió 1 s"
assert verificaciones == [], "se verificó el troncal durante la importación"
assert listados == [], "se sondeó /Volumes durante la importación"
assert not os.path.exists({marcador!r}), "la importación escribió el token TOFU"
'''
            resultado = self._subproceso(temporal, script)
            self.assertEqual(resultado.returncode, 0, resultado.stdout + resultado.stderr)
            self.assertIn("VERIFICACIONES=0 LISTADOS=0 TOKEN=False", resultado.stdout)

    def test_primer_acceso_verifica_el_troncal_una_vez_por_proceso(self):
        with self._temporal("raices-primer-uso-") as temporal:
            script = '''\
import importlib
verificaciones = []
def verificar_rapido(*args, **kwargs):
    verificaciones.append(True)
    return {"estado": almacenamiento_config.CONECTADO,
            "raiz": "__ROOT__", "punto": "__ROOT__"}
almacenamiento_config.verificar_volumen = verificar_rapido
rutas = importlib.import_module("gestor_modelos.rutas")
rutas.home_ajeno = lambda: False
assert verificaciones == [], "la importación no debe verificar"
primera = rutas.NVME
segunda = rutas.NVME
print(f"VERIFICACIONES={len(verificaciones)} MISMA_RAIZ={primera == segunda}")
assert len(verificaciones) == 1, "el primer acceso debe verificar una sola vez"
assert primera == segunda
'''.replace("__ROOT__", os.path.join(temporal, "volumen"))
            resultado = self._subproceso(temporal, script)
            self.assertEqual(resultado.returncode, 0, resultado.stdout + resultado.stderr)
            self.assertIn("VERIFICACIONES=1 MISMA_RAIZ=True", resultado.stdout)

    def test_sin_predicado_inyectado_exige_punto_de_montaje(self):
        with tempfile.TemporaryDirectory(prefix="raices-no-montado-") as volumenes:
            datos = os.path.join(volumenes, "Datos")
            os.makedirs(os.path.join(datos, "AI"))
            self.assertEqual(
                rutas._detectar_nvme(raiz_volumenes=volumenes),
                os.path.join(volumenes, rutas.NVME_NO_MONTADO, "AI"),
            )

    def test_la_config_vive_en_el_directorio_de_configuracion_de_brida(self):
        self.assertEqual(rutas.RAICES_CONFIG, os.path.join(rutas.CONFIG_DIR_RAICES, "raices.json"))
        self.assertEqual(os.path.basename(rutas.CONFIG_DIR_RAICES), "brida")


class TestDirectorioTempFueraDelDiscoDeDatos(unittest.TestCase):
    def test_todas_las_raices_resuelven_en_el_directorio_temporal(self):
        with tempfile.TemporaryDirectory(prefix="raices-temp-") as d:
            self.assertNotIn(rutas.NVME, d)
            datos = {
                "nvme": d,
                "hf_hub": os.path.join(d, "hub"),
                "runtimes": os.path.join(d, "runtimes"),
                "generaciones": os.path.join(d, "generaciones"),
                "estado": os.path.join(d, "estado"),
            }
            config = _escribe_config(d, datos)
            efectivas = rutas.raices_efectivas(config)
            self.assertEqual(efectivas["nvme"], os.path.abspath(d))
            self.assertEqual(efectivas["hf_hub"], os.path.join(d, "hub"))
            self.assertEqual(efectivas["runtimes"], os.path.join(d, "runtimes"))
            self.assertEqual(efectivas["generaciones"], os.path.join(d, "generaciones"))
            self.assertEqual(efectivas["estado"], os.path.join(d, "estado"))
            for clave, raiz in efectivas.items():
                self.assertEqual(
                    os.path.commonpath((os.path.abspath(d), raiz)), os.path.abspath(d),
                    f"la raíz «{clave}» ({raiz}) debe quedar dentro del temporal",
                )

    def test_con_solo_nvme_configurado_hf_hub_y_generaciones_derivan_de_el(self):
        with tempfile.TemporaryDirectory(prefix="raices-derivadas-") as d:
            self.assertNotIn(rutas.NVME, d)
            config = _escribe_config(d, {"nvme": d})
            efectivas = rutas.raices_efectivas(config)
            self.assertEqual(efectivas["nvme"], os.path.abspath(d))
            self.assertEqual(efectivas["hf_hub"], os.path.join(d, "huggingface", "hub"))
            self.assertEqual(efectivas["generaciones"], os.path.join(d, "generaciones"))


class TestRaicesInvalidas(unittest.TestCase):
    def test_ruta_relativa_da_error_claro(self):
        with tempfile.TemporaryDirectory(prefix="raices-relativa-") as d:
            config = _escribe_config(d, {"nvme": "relativo/x"})
            with self.assertRaises(rutas.RaicesInvalidas) as ctx:
                rutas.raices_efectivas(config)
        self.assertIn("absoluta", str(ctx.exception))
        self.assertIn("nvme", str(ctx.exception))

    def test_punto_punto_da_error_claro(self):
        with tempfile.TemporaryDirectory(prefix="raices-punto-") as d:
            config = _escribe_config(d, {"nvme": "/tmp/a/../b"})
            with self.assertRaises(rutas.RaicesInvalidas) as ctx:
                rutas.raices_efectivas(config)
        self.assertIn("..", str(ctx.exception))

    def test_clave_desconocida_da_error_claro(self):
        with tempfile.TemporaryDirectory(prefix="raices-desconocida-") as d:
            config = _escribe_config(d, {"nvme": "/tmp/x", "nnuevo": "/tmp/y"})
            with self.assertRaises(rutas.RaicesInvalidas) as ctx:
                rutas.raices_efectivas(config)
        self.assertIn("desconocidas", str(ctx.exception))
        self.assertIn("nnuevo", str(ctx.exception))

    def test_json_invalido_da_error_claro(self):
        with tempfile.TemporaryDirectory(prefix="raices-json-") as d:
            config = os.path.join(d, "raices.json")
            with open(config, "w", encoding="utf-8") as f:
                f.write("no es json")
            with self.assertRaises(rutas.RaicesInvalidas) as ctx:
                rutas.raices_efectivas(config)
        self.assertIn("raices.json", str(ctx.exception))

    def test_existente_que_no_es_directorio_da_error_claro(self):
        with tempfile.TemporaryDirectory(prefix="raices-archivo-") as d:
            archivo = os.path.join(d, "archivo.txt")
            with open(archivo, "w") as f:
                f.write("x")
            config = _escribe_config(d, {"nvme": archivo})
            with self.assertRaises(rutas.RaicesInvalidas) as ctx:
                rutas.raices_efectivas(config)
        self.assertIn("no es un directorio", str(ctx.exception))

    def test_ancestro_archivo_no_se_puede_crear(self):
        with tempfile.TemporaryDirectory(prefix="raices-ancestro-") as d:
            archivo = os.path.join(d, "archivo.txt")
            with open(archivo, "w") as f:
                f.write("x")
            config = _escribe_config(d, {"nvme": os.path.join(archivo, "sub")})
            with self.assertRaises(rutas.RaicesInvalidas) as ctx:
                rutas.raices_efectivas(config)
        self.assertIn("no puede crearse", str(ctx.exception))

    def test_raiz_vacia_da_error_claro(self):
        with tempfile.TemporaryDirectory(prefix="raices-vacia-") as d:
            config = _escribe_config(d, {"nvme": ""})
            with self.assertRaises(rutas.RaicesInvalidas) as ctx:
                rutas.raices_efectivas(config)
        self.assertIn("absoluta", str(ctx.exception))

    def test_el_import_no_se_cae_y_deja_el_error_para_las_ordenes(self):
        with tempfile.TemporaryDirectory(prefix="raices-import-") as d:
            _escribe_config(d, {"nvme": "/tmp/a/../b"})
            codigo = (
                "from gestor_modelos import rutas\n"
                "assert rutas.RAICES_ERROR, 'faltaba el error de configuración'\n"
                "assert 'raices.json' in rutas.RAICES_ERROR, rutas.RAICES_ERROR\n"
                "assert '..' in rutas.RAICES_ERROR, rutas.RAICES_ERROR\n"
                "try:\n"
                "    rutas.exigir_nvme()\n"
                "except rutas.SinNvme as e:\n"
                "    assert 'configuración de la biblioteca' in str(e), e\n"
                "else:\n"
                "    raise SystemExit('debía fallar cerrado')\n"
                "print('importado y cerrado')\n"
            )
            r = subprocess.run(
                [sys.executable, "-c", codigo],
                cwd=LIB,
                env={
                    "PYTHONDONTWRITEBYTECODE": "1",
                    "PYTHONPATH": LIB,
                    "BRIDA_CONFIG_DIR": d,
                    "PATH": "/usr/bin:/bin",
                },
                capture_output=True, text=True, timeout=120,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn("importado y cerrado", r.stdout)


class TestBibliotecaValida(unittest.TestCase):
    """Vale cualquier carpeta de un disco; la del Mac, solo si no está protegido."""

    def test_la_regla_es_la_misma_que_en_la_app_y_en_rust(self):
        with open(FIXTURE_BIBLIOTECAS, encoding="utf-8") as f:
            casos = json.load(f)
        self.assertGreater(len(casos), 8)
        for protegido, campo in ((False, "rechazo"), (True, "rechazo_protegido")):
            with mock.patch.object(rutas, "protege_disco_interno", lambda: protegido):
                for caso in casos:
                    with self.subTest(caso["ruta"], protegido=protegido):
                        self.assertEqual(rutas.rechazo_de_biblioteca(caso["ruta"]), caso[campo])

    def test_nvme_bajo_home_se_rechaza_con_la_proteccion_activa(self):
        home = os.path.expanduser("~")
        with tempfile.TemporaryDirectory(prefix="raices-home-") as d:
            config = _escribe_config(d, {"nvme": os.path.join(home, "AI")})
            with mock.patch.object(rutas, "protege_disco_interno", lambda: True):
                with self.assertRaises(rutas.RaicesInvalidas) as ctx:
                    rutas.raices_efectivas(config)
        self.assertIn("disco del Mac, que está protegido", str(ctx.exception), ctx.exception)
        self.assertIn("nvme", str(ctx.exception), ctx.exception)

    def test_nvme_bajo_home_se_permite_sin_la_proteccion(self):
        """Con `protegerDiscoInterno=false` el usuario puede elegir el disco del Mac; nunca se propone."""
        home = os.path.expanduser("~")
        with tempfile.TemporaryDirectory(prefix="raices-home-") as d:
            config = _escribe_config(d, {"nvme": os.path.join(home, "AI")})
            with mock.patch.object(rutas, "protege_disco_interno", lambda: False):
                valores = rutas.raices_efectivas(config)
        self.assertEqual(valores["nvme"], os.path.join(home, "AI"))

    def test_otra_raiz_bajo_home_siguiendo_aceptada(self):
        # Otra raíz («estado», «runtimes», …) bajo HOME sigue siendo válida: el bloqueo es
        # específico de «nvme», que es la que lleva los pesos.
        home = os.path.expanduser("~")
        with tempfile.TemporaryDirectory(prefix="raices-home-") as d:
            config = _escribe_config(d, {"estado": os.path.join(home, ".pendiente")})
            valores = rutas.raices_efectivas(config)
        self.assertEqual(valores["estado"], os.path.join(home, ".pendiente"))


class TestGuardiaEscriturasSinVolumen(unittest.TestCase):
    """Sin volumen montado, las escrituras paran con un error accionable: nunca se descarga a ~/AI."""

    def setUp(self):
        # Raíz de prueba dentro del espacio reservado: el HOME falso y las configuraciones viven aquí
        # y se borran al terminar; nunca se escribe en el HOME real.
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="raices-prueba-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.home = os.path.join(self.raiz, "home")
        os.makedirs(self.home)

    def _subproceso(self, codigo, entorno_extra=None):
        env = {k: v for k, v in os.environ.items() if k != "GESTOR_TEST_INTERNO"}
        # Simula un entorno aislado: sin pruebas activas, sin config real de Brida.
        for var in ("GESTOR_PRUEBA", "GESTOR_PRUEBA_RAIZ", "GESTOR_TMP_PRUEBAS", "BRIDA_TMP", "BRIDA_DATA_ROOT", "BRIDA_PROJECT_ROOT"):
            env.pop(var, None)
        env.pop("BRIDA_CONFIG_DIR", None)
        env["HOME"] = self.home
        # raices-sinconfig-* cuelga de self.raiz: se borra con ella en addCleanup.
        env["BRIDA_CONFIG_DIR"] = tempfile.mkdtemp(prefix="raices-sinconfig-", dir=self.raiz)
        env.update(entorno_extra or {})
        env["PYTHONPATH"] = LIB
        env.setdefault("PYTHONDONTWRITEBYTECODE", "1")
        env.setdefault("PYTHONPATH", LIB)
        r = subprocess.run(
            [sys.executable, "-c", codigo], capture_output=True, text=True, env=env, cwd=LIB, timeout=120
        )
        return r

    def test_sin_volumen_exigir_nvme_lanza_con_mensaje_accionable(self):
        codigo = f"""
import os, sys
_real_listdir = os.listdir
def fake_listdir(path):
    if path == "/Volumes":
        return []
    return _real_listdir(path)
os.listdir = fake_listdir
sys.path.insert(0, {LIB!r})
from gestor_modelos import rutas
try:
    rutas.exigir_nvme()
    print("exigir_nvme: OK")
except rutas.SinNvme as e:
    print("exigir_nvme:", e)
print("NVME:", rutas.NVME)
print("HOME:", os.path.expanduser("~"))
print("PRUEBA_BASE:", rutas.NVME_PRUEBAS_BASE)
"""
        r = self._subproceso(codigo)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("Elígelo en Almacenamiento y pulsa Reintentar", r.stdout)
        # Sin la raíz configurada montada, rutas.NVME nunca cae a ~/AI: es un placeholder inexistente.
        lineas = r.stdout.splitlines()
        nvme = next(l for l in lineas if l.startswith("NVME: "))[len("NVME: "):]
        casa = next(l for l in lineas if l.startswith("HOME: "))[len("HOME: "):]
        base = next(l for l in lineas if l.startswith("PRUEBA_BASE: "))[len("PRUEBA_BASE: "):]
        self.assertFalse(nvme.startswith(casa), f"NVME no debe caer bajo HOME: {nvme}")
        self.assertFalse(os.path.isdir(nvme), f"la raíz sin volumen no debe existir: {nvme}")
        self.assertFalse(base.startswith(casa), f"la raíz de pruebas no debe caer bajo HOME: {base}")

    def test_sin_volumen_con_config_explicita_no_lanza(self):
        # La raíz explícita vive en el espacio de prueba, fuera del HOME: bajo HOME se
        # rechaza, así que el escenario válido es un volumen sintético fuera del HOME.
        nvme = os.path.join(self.raiz, "nvme-disco")
        os.makedirs(nvme)
        config_dir = tempfile.mkdtemp(prefix="raices-sinconfig-", dir=self.raiz)
        _escribe_config(config_dir, {"nvme": nvme})
        codigo = f"""
import sys; sys.path.insert(0, {LIB!r})
from gestor_modelos import rutas
try:
    rutas.exigir_nvme()
    print("exigir_nvme: OK")
except rutas.SinNvme as e:
    print("exigir_nvme:", e)
print("NVME:", rutas.NVME)
"""
        r = self._subproceso(codigo, {"BRIDA_CONFIG_DIR": config_dir})
        self.assertIn("exigir_nvme: OK", r.stdout, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
