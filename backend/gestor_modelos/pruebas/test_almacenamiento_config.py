"""Regresión de rutas literales y lectura aislada de la configuración."""

from __future__ import annotations

import json
import os
import pwd
import re
import subprocess
import struct
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import almacenamiento_config, rutas


RAIZ_BORRADOR = Path(os.environ.get("BRIDA_BORRADOR_ROOT", Path(__file__).resolve().parents[3]))
# Los nombres de tipos admitidos se documentan en la lista blanca. No son rutas
# y por eso el grep solo busca prefijos absolutos de volumen.
PATRON_RUTA = "/" + "Volumes/" + "DiscoTrabajo(/|$|[\"'])"
PATRON_COMPONENTES_RUTA = '"' + "Volumes" + r'",\s*"' + "DiscoTrabajo" + r'",\s*"DATOS_ANTIGUOS"'
# Archivos en los que la prueba busca rutas fijas.
ARCHIVOS_DE_LA_UNIDAD = (
    "App/Sources/GestorModelosCore/Almacenamiento/RaizModelos.swift",
    "App/Tests/GestorModelosTests/AlmacenamientoContratoRaizTests.swift",
    "App/Sources/GestorModelos/VistaAjustes+Almacenamiento.swift",
    "App/Sources/GestorModelos/VistaActividad+Registro.swift",
    "App/Sources/GestorModelos/RegistroActividad.swift",
    "backend/gestor_modelos/almacenamiento_config.py",
    "backend/gestor_modelos/mejora_prompt_modelo.py",
    "backend/gestor_modelos/lanzador_nanoattention.py",
    "backend/gestor_modelos/puertos_prueba.py",
    "backend/gestor_modelos/pruebas/test_almacenamiento_config.py",
    "backend/gestor_modelos/pruebas/test_nanoattention.py",
)
ARCHIVOS_RUTA_PERMITIDOS: dict[str, tuple[str, ...]] = {}
CONTRATO_SWIFT = Path("App") / "Sources" / "GestorModelosCore" / "Almacenamiento" / "RaizModelos.swift"


def _raiz_app() -> Path | None:
    """Raíz del repositorio de la app con el contrato: GESTOR_APP_ROOT, el borrador que contiene este backend o ~/AI/gestor-modelos-app.

    Devuelve None cuando no se encuentra ninguna app (suite backend aislada sin app fusionada): el contrato
    se verifica en la suite Swift tras la fusión, no aquí.
    """
    candidatas: list[Path] = []
    for indicada in (os.environ.get("GESTOR_APP_ROOT"), os.environ.get("BRIDA_BORRADOR_ROOT")):
        if indicada:
            candidatas.append(Path(indicada).expanduser())
    candidatas.append(Path(__file__).resolve().parents[3])
    candidatas.append(Path(pwd.getpwuid(os.getuid()).pw_dir) / "AI" / "gestor-modelos-app")
    for raiz in candidatas:
        if (raiz / CONTRATO_SWIFT).is_file():
            return raiz
    return None


def _constantes_contrato_swift() -> dict[str, str]:
    """Constantes del contrato de la app (solo lectura, sin compilar): las de RaizModelos.swift."""
    raiz = _raiz_app()
    if raiz is None:
        raise LookupError("contrato de la app no disponible en esta suite")
    ruta = raiz / CONTRATO_SWIFT
    constantes = dict(re.findall(r'public static let (\w+) = "([^"]+)"', ruta.read_text(encoding="utf-8")))
    faltan = {"carpetaEnSistema", "subcarpeta", "subcarpetaDatos"} - constantes.keys()
    if faltan:
        raise AssertionError(f"faltan constantes del contrato en {ruta}: {sorted(faltan)}")
    return constantes


class AlmacenamientoConfigTests(unittest.TestCase):
    def test_abi_intel_no_usa_simbolos_inode64(self):
        libc = mock.Mock()
        with mock.patch.object(almacenamiento_config.sys, "platform", "darwin"), \
             mock.patch.object(almacenamiento_config.platform, "machine", return_value="x86_64"), \
             mock.patch.object(almacenamiento_config.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "0\n", "")), \
             mock.patch.object(almacenamiento_config.ctypes.util, "find_library", return_value="libc"), \
             mock.patch.object(almacenamiento_config.ctypes, "CDLL", return_value=libc):
            statfs, _getattrlist, getfsstat = almacenamiento_config._resolver_libc()
            self.assertFalse(almacenamiento_config.es_apple_silicon())
        self.assertIsNone(statfs)
        self.assertIsNone(getfsstat)

    def test_apple_silicon_exige_arm64_en_macos(self):
        with mock.patch.object(almacenamiento_config.sys, "platform", "darwin"), \
             mock.patch.object(almacenamiento_config.platform, "machine", return_value="x86_64"), \
             mock.patch.object(almacenamiento_config.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "1\n", "")):
            self.assertTrue(almacenamiento_config.es_apple_silicon())
        with mock.patch.object(almacenamiento_config.sys, "platform", "darwin"), \
             mock.patch.object(almacenamiento_config.platform, "machine", return_value="x86_64"), \
             mock.patch.object(almacenamiento_config.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "0\n", "")):
            self.assertFalse(almacenamiento_config.es_apple_silicon())
        with mock.patch.object(almacenamiento_config.sys, "platform", "darwin"), \
             mock.patch.object(almacenamiento_config.platform, "machine", return_value="arm64"), \
             mock.patch.object(almacenamiento_config.subprocess, "run", side_effect=OSError("sysctl no disponible")):
            self.assertTrue(almacenamiento_config.es_apple_silicon())
        with mock.patch.object(almacenamiento_config.sys, "platform", "linux"), \
             mock.patch.object(almacenamiento_config.platform, "machine", return_value="arm64"):
            self.assertFalse(almacenamiento_config.es_apple_silicon())

    def test_sin_archivo_configurado_no_inventa_raiz(self):
        with mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": str(RAIZ_BORRADOR / "no-existe.json")}):
            self.assertIsNone(almacenamiento_config.raiz_troncal())

    def test_ruta_de_biblioteca_rechaza_componentes_que_salen_de_la_raiz(self):
        self.assertIsNone(almacenamiento_config.ruta_biblioteca("modelos", "..", "fuera"))

    def test_proteccion_activa_rechaza_el_volumen_del_sistema(self):
        with mock.patch.object(almacenamiento_config, "cargar",
                               return_value={"protegerDiscoInterno": True}):
            self.assertIsNone(almacenamiento_config._raiz_montada({"ruta": "/", "uuid": "sistema"}))

    def _volumen_de_prueba(self):
        """Carpeta temporal y el punto de montaje real que la contiene; se omite si es el disco del sistema."""
        carpeta = Path(tempfile.mkdtemp(dir=os.environ.get("TMPDIR") or None)).resolve()
        self.addCleanup(lambda: __import__("shutil").rmtree(carpeta, ignore_errors=True))
        cursor = carpeta
        while cursor != cursor.parent and not cursor.is_mount():
            cursor = cursor.parent
        if cursor == Path("/"):
            self.skipTest("el temporal está en el disco del sistema: no hay un volumen aparte que comprobar")
        return carpeta, cursor

    def _configuracion(self, ruta: Path, uuid: str, **extra):
        archivo = ruta / "almacenamiento.json"
        archivo.write_text(json.dumps({"version": 1, "troncal": {"uuid": uuid, "nombre": "x", "ruta": str(ruta)},
                                       "adicionales": [], **extra}), encoding="utf-8")
        return archivo

    def test_acepta_el_volumen_cuyo_identificador_coincide(self):
        carpeta, montaje = self._volumen_de_prueba()
        real = almacenamiento_config._uuid_del_volumen(montaje)
        self.assertIsNotNone(real, "el identificador real del volumen debe poderse leer")
        archivo = self._configuracion(carpeta, real.lower())
        with mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": str(archivo)}):
            self.assertEqual(almacenamiento_config.raiz_troncal(), carpeta)

    def test_rechaza_otro_disco_en_el_mismo_punto_de_montaje(self):
        carpeta, _montaje = self._volumen_de_prueba()
        archivo = self._configuracion(carpeta, "00000000-0000-0000-0000-000000000000")
        with mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": str(archivo)}):
            self.assertIsNone(almacenamiento_config.raiz_troncal())
            self.assertIsNone(almacenamiento_config.raiz_biblioteca("modelos"))
            self.assertIsNone(almacenamiento_config.ruta_biblioteca("modelos", "modelo.gguf"))

    def test_si_no_se_puede_leer_el_identificador_falla_cerrado(self):
        carpeta, montaje = self._volumen_de_prueba()
        real = almacenamiento_config._uuid_del_volumen(montaje)
        archivo = self._configuracion(carpeta, real)
        with mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": str(archivo)}), \
             mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value=None):
            self.assertIsNone(almacenamiento_config.raiz_troncal())

    def test_disco_interno_exige_su_identificador(self):
        with mock.patch.object(almacenamiento_config, "cargar", return_value={}), \
             mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value="AAAA"):
            self.assertEqual(almacenamiento_config._raiz_montada({"ruta": "/", "uuid": "aaaa"}), Path("/"))
            self.assertIsNone(almacenamiento_config._raiz_montada({"ruta": "/", "uuid": "otro"}))

    # --- La raíz de modelos sigue la MISMA regla que la app (RaizModelos en Swift) ---

    def _troncal(self, ruta: str, uuid: str = "aaaa") -> dict:
        return {"version": 1, "troncal": {"uuid": uuid, "nombre": "x", "ruta": ruta}, "adicionales": []}

    def test_troncal_en_el_disco_interno_deriva_la_carpeta_personal(self):
        """Con el troncal en «/» la raíz de modelos es <casa>/Brida/AI, nunca /AI (volumen de solo lectura)."""
        casa = Path("/Users/prueba")
        with mock.patch.object(almacenamiento_config, "cargar", return_value=self._troncal("/")), \
             mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value="AAAA"), \
             mock.patch.object(almacenamiento_config, "carpeta_personal", return_value=casa):
            self.assertEqual(almacenamiento_config.raiz_troncal(), Path("/"))
            self.assertEqual(almacenamiento_config.raiz_modelos_troncal(), casa / "Brida" / "AI")
            self.assertEqual(almacenamiento_config.raiz_modelos_biblioteca("modelos"), casa / "Brida" / "AI")
            self.assertEqual(almacenamiento_config.raiz_modelos_biblioteca("video"), casa / "Brida" / "AI")
            self.assertEqual(almacenamiento_config.ruta_modelos("modelos", "huggingface", "hub"),
                             casa / "Brida" / "AI" / "huggingface" / "hub")
            self.assertEqual(almacenamiento_config.raiz_escribible(almacenamiento_config.raiz_troncal()), casa)
            self.assertEqual(almacenamiento_config.raiz_datos(almacenamiento_config.raiz_troncal()),
                             casa / "Brida" / "Datos")

    def test_troncal_en_otro_volumen_deriva_el_volumen(self):
        """Con el troncal en un volumen real distinto del sistema, la raíz es <volumen>/AI."""
        carpeta, _montaje = self._volumen_de_prueba()
        archivo = self._configuracion(carpeta, almacenamiento_config._uuid_del_volumen(carpeta))
        with mock.patch.dict(os.environ, {"BRIDA_ALMACENAMIENTO_CONFIG": str(archivo)}):
            self.assertEqual(almacenamiento_config.raiz_modelos_troncal(), carpeta / "AI")
            self.assertEqual(almacenamiento_config.raiz_modelos_biblioteca("modelos"), carpeta / "AI")
            self.assertEqual(almacenamiento_config.raiz_datos(almacenamiento_config.raiz_troncal()),
                             carpeta / "Brida" / "Datos")

    def test_la_regla_pura_deriva_lo_mismo_en_los_tres_casos(self):
        """Troncal en el disco interno, en DiscoTrabajo y en otro volumen: la regla no depende de la máquina."""
        casos = (("/", "/Users/prueba", "/Users/prueba/Brida/AI"),
                 ("/" + "Volumes/DiscoTrabajo", "/Users/prueba", "/" + "Volumes/DiscoTrabajo/AI"),
                 ("/Volumes/Otro disco", "/Users/prueba", "/Volumes/Otro disco/AI"))
        for raiz, casa, esperado in casos:
            with self.subTest(raiz=raiz):
                self.assertEqual(almacenamiento_config.raiz_modelos(raiz, casa), Path(esperado))
                self.assertEqual(almacenamiento_config.raiz_escribible(raiz, casa),
                                 Path(casa if raiz == "/" else raiz))
                self.assertEqual(almacenamiento_config.raiz_datos(raiz, casa),
                                 Path(raiz if raiz != "/" else casa) / "Brida" / "Datos")

    def test_nunca_deriva_una_ruta_en_la_raiz_del_sistema(self):
        for raiz, casa in (("/", "/"), ("/", "/Users"), ("/Users", "/Users/prueba"), ("/Volumes", "/Users/prueba"),
                           ("/System", "/Users/prueba"), ("/private", "/Users/prueba"), ("/etc", "/Users/prueba"),
                           ("relativa", "/Users/prueba")):
            with self.subTest(raiz=raiz, casa=casa):
                self.assertIsNone(almacenamiento_config.raiz_modelos(raiz, casa))
                self.assertIsNone(almacenamiento_config.raiz_datos(raiz, casa))
                self.assertIsNone(almacenamiento_config.raiz_escribible(raiz, casa))

    def test_ruta_modelos_no_sale_de_la_raiz(self):
        with mock.patch.object(almacenamiento_config, "cargar", return_value=self._troncal("/")), \
             mock.patch.object(almacenamiento_config, "_uuid_del_volumen", return_value="AAAA"), \
             mock.patch.object(almacenamiento_config, "carpeta_personal", return_value=Path("/Users/prueba")):
            self.assertIsNone(almacenamiento_config.ruta_modelos("modelos", "..", "fuera"))
            self.assertIsNone(almacenamiento_config.ruta_modelos("modelos", "/absoluta"))
            self.assertIsNone(almacenamiento_config.ruta_modelos("modelos", ""))
            self.assertEqual(almacenamiento_config.ruta_modelos("modelos", "runtimes", "nanoattention"),
                             Path("/Users/prueba/Brida/AI/runtimes/nanoattention"))

    def test_contrato_con_la_app(self):
        """Las constantes del contrato son las mismas en los dos lados y la derivación coincide en los tres casos.

        La app deriva la raíz con RaizModelos.modelos (es lo que escribe como nvme en raices.json); el backend, con
        raiz_modelos. La prueba Swift AlmacenamientoContratoRaizTests ejecuta además este módulo real y compara.
        """
        if _raiz_app() is None:
            self.skipTest("la app no está disponible en esta suite: el contrato se verifica en la suite Swift")
        constantes = _constantes_contrato_swift()
        self.assertEqual(constantes["carpetaEnSistema"], almacenamiento_config.CARPETA_EN_SISTEMA)
        self.assertEqual(constantes["subcarpeta"], almacenamiento_config.SUBCARPETA_MODELOS)
        self.assertEqual(constantes["subcarpetaDatos"], almacenamiento_config.SUBCARPETA_DATOS)
        for raiz, casa in (("/", "/Users/prueba"), ("/" + "Volumes/DiscoTrabajo", "/Users/prueba"),
                           ("/Volumes/Otro disco", "/Users/prueba")):
            with self.subTest(raiz=raiz):
                esperado = (Path(casa) / constantes["carpetaEnSistema"] / constantes["subcarpeta"]
                            if raiz == "/" else Path(raiz) / constantes["subcarpeta"])
                self.assertEqual(almacenamiento_config.raiz_modelos(raiz, casa), esperado)
                self.assertGreater(str(esperado).count("/"), 1, "nunca una ruta en la raíz del sistema")

    def test_los_consumidores_derivan_la_raiz_con_la_funcion_del_contrato(self):
        paquete = Path(almacenamiento_config.__file__).resolve().parent
        for modulo in ("mejora_prompt_modelo", "adaptador_mistral_embed"):
            with self.subTest(modulo=modulo):
                fuente = (paquete / f"{modulo}.py").read_text(encoding="utf-8")
                self.assertRegex(fuente, r"from [\w.]*almacenamiento_config import [^\n]*raiz_modelos_(troncal|biblioteca)")
                self.assertNotRegex(fuente, r"raiz_troncal\(\)\s*/\s*[\"']AI[\"']")
        # Nanoattention vive en la raíz de runtimes dedicados de Brida (`rutas.RUNTIMES_DEDICADOS`), no
        # en la raíz de modelos.
        fuente = (paquete / "lanzador_nanoattention.py").read_text(encoding="utf-8")
        self.assertRegex(fuente, r"from gestor_modelos import [^\n]*\brutas\b")
        self.assertRegex(fuente, r"rutas\.RUNTIMES_DEDICADOS")
        self.assertNotRegex(fuente, r"raiz_modelos_(troncal|biblioteca)|raiz_troncal")

    def test_raices_json_de_alm_conserva_estado_y_rutas_deriva_el_resto(self):
        """El `raices.json` que escribe la aplicación al cambiar de troncal lo acepta `rutas.raices_efectivas`.

        El texto es el que produce `RaicesBackend.contenido` (fijado por la prueba Swift `raicesFormatoExacto`).
        """
        with tempfile.TemporaryDirectory(dir=os.environ.get("GESTOR_PRUEBA")) as carpeta:
            nvme = os.path.join(carpeta, "Nuevo", "AI")
            estado = os.path.join(carpeta, "casa", ".local", "state", "modelos-motores")
            os.makedirs(nvme)
            os.makedirs(estado)
            archivo = os.path.join(carpeta, "raices.json")
            with open(archivo, "w", encoding="utf-8") as f:
                f.write('{\n  "estado" : "%s",\n  "nvme" : "%s"\n}' % (estado, nvme))
            efectivas = rutas.raices_efectivas(archivo)
        self.assertEqual(efectivas["estado"], estado, "el estado compartido no se mueve con el troncal")
        self.assertEqual(efectivas["nvme"], nvme)
        self.assertEqual(efectivas["hf_hub"], os.path.join(nvme, "huggingface", "hub"))
        self.assertEqual(efectivas["generaciones"], os.path.join(nvme, "generaciones"))

    def test_grep_no_encuentra_rutas_nvm_fijas_fuera_de_la_lista_blanca(self):
        # Solo estos archivos: el resto del árbol lo revisan otras pruebas. Así la prueba falla por
        # una ruta fija nueva aquí.
        objetivos = [str(RAIZ_BORRADOR / ruta) for ruta in ARCHIVOS_DE_LA_UNIDAD
                     if (RAIZ_BORRADOR / ruta).is_file()]
        if not objetivos:
            # Sin archivos, grep leería la entrada estándar y la suite se quedaría esperando para siempre.
            self.skipTest(f"ninguno de los archivos de la unidad está bajo {RAIZ_BORRADOR}")
        resultado = subprocess.run(
            ["grep", "-nE", f"{PATRON_RUTA}|{PATRON_COMPONENTES_RUTA}", *objetivos],
            capture_output=True, text=True, check=False, stdin=subprocess.DEVNULL,
        )
        hallazgos = [linea for linea in resultado.stdout.splitlines()
                     if not any(linea.startswith(str(RAIZ_BORRADOR / ruta) + ":")
                                and any(fragmento in linea for fragmento in permitidos)
                                for ruta, permitidos in ARCHIVOS_RUTA_PERMITIDOS.items())]
        self.assertEqual(hallazgos, [], "rutas fijas encontradas por grep:\n" + "\n".join(hallazgos))


class RegistroVolumenRedTests(unittest.TestCase):
    """Regresión de importación: `_cerrojo_registro_red` usaba `util` sin importarlo y la alta de un
    volumen de red aún no registrado moría con NameError. Aquí se recorre la vía de verificación de volúmenes
    SMB completa (token ausente → alta → registro), sin tocar ninguna red."""

    RED = "red:smbfs://192.0.2.2/RecursosCompartidos"

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=os.environ["BRIDA_TMP"])
        self.addCleanup(self.tmp.cleanup)

    def test_alta_de_un_volumen_sin_registro_recorre_el_cerrojo_del_registro(self):
        punto = os.path.join(self.tmp.name, "volumen")
        os.makedirs(punto)
        registro = os.path.join(self.tmp.name, "registro", "volumenes-red.json")
        with mock.patch.dict(os.environ, {"BRIDA_VOLUMENES_RED": registro}):
            self.assertIsNone(almacenamiento_config.verificar_token_red(Path(punto), self.RED))
        marca = Path(punto, almacenamiento_config.ARCHIVO_TOKEN_RED)
        self.assertTrue(marca.is_file(), "el volumen adoptado no dejó su marca de identidad")
        self.assertEqual(len(marca.read_text(encoding="utf-8").strip()), 2 * almacenamiento_config._BYTES_TOKEN)
        self.assertTrue(Path(registro).is_file(), "el registro de volúmenes de red no se guardó")
        # Con el registro ya hecho, la segunda verificación adopta la marca existente por la vía rápida.
        with mock.patch.dict(os.environ, {"BRIDA_VOLUMENES_RED": registro}):
            self.assertIsNone(almacenamiento_config.verificar_token_red(Path(punto), self.RED))


class AlmacenConectadoTests(unittest.TestCase):
    """Con el disco del Mac como almacén no hay montaje que esperar: Brida decía que «no está conectado»."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=os.environ["BRIDA_TMP"])
        self.addCleanup(self.tmp.cleanup)
        self.raiz = os.path.join(os.path.realpath(self.tmp.name), "Brida", "AI")

    def _conectado(self, volumen: str = "/") -> bool:
        with mock.patch.object(almacenamiento_config, "_volumen_de_la_ruta", return_value=volumen):
            return almacenamiento_config.almacen_conectado(self.raiz)

    def test_el_disco_del_mac_esta_conectado_si_la_carpeta_existe(self):
        self.assertFalse(self._conectado())
        os.makedirs(self.raiz)
        self.assertTrue(self._conectado())

    def test_la_carpeta_vacia_de_un_volumen_desmontado_no_cuenta(self):
        os.makedirs(self.raiz)
        self.assertFalse(self._conectado("/Volumes/Datos"))
        with mock.patch.object(os.path, "ismount", return_value=True):
            self.assertTrue(self._conectado("/Volumes/Datos"))

    def test_una_carpeta_profunda_de_un_volumen_montado_esta_conectada(self):
        os.makedirs(self.raiz)
        with mock.patch.object(os.path, "ismount", side_effect=lambda ruta: ruta == "/Volumes/Datos"), \
             mock.patch.object(almacenamiento_config, "_volumen_de_la_ruta", return_value="/Volumes/Datos"):
            self.assertEqual(almacenamiento_config.volumen_del_almacen(self.raiz), "/Volumes/Datos")

    def test_el_disco_del_mac_se_llama_como_en_el_finder(self):
        def leer(_ruta, _atributos, buffer, _longitud, _opciones):
            nombre = "Disco de Ana".encode() + b"\0"
            buffer.raw = struct.pack("=IiI", 12 + len(nombre), 8, len(nombre)) + nombre
            return 0
        with mock.patch.object(almacenamiento_config, "_GETATTRLIST", leer):
            self.assertEqual(almacenamiento_config.nombre_del_disco_del_mac(), "Disco de Ana")

    def test_sin_nombre_de_disco_se_dice_este_mac(self):
        with mock.patch.object(almacenamiento_config, "_GETATTRLIST", None), \
             mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "en"}):
            self.assertEqual(almacenamiento_config.nombre_del_disco_del_mac(), "this Mac")

    def test_un_enlace_a_un_volumen_ausente_no_cuenta(self):
        os.makedirs(os.path.dirname(self.raiz))
        os.symlink("/Volumes/brida-disco-ausente/AI", self.raiz)
        self.assertFalse(almacenamiento_config.almacen_conectado(self.raiz))

    def test_lo_que_no_responde_no_cuenta(self):
        os.makedirs(self.raiz)
        with mock.patch.object(almacenamiento_config, "inaccesible", return_value=True):
            self.assertFalse(self._conectado())


if __name__ == "__main__":
    unittest.main()
