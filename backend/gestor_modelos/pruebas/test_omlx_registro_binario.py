"""OMLX-REG: el binario de oMLX sale del registro de motores (versión activa) en mcode-servidor, mcode-catalogo y el
shim omlx-actualizar. El árbol legado solo responde sin versión activa o sin binario ejecutable, y un `--binario`
explícito gana en los humos y las medidas.

Dos capas: dobles del registro para los casos de borde, y vía real: el `comando_backend` y el `servir_modelo` de
mcode-servidor, el `escanear_omlx` y el `construir` de mcode-catalogo, y el shim y el registrador como procesos,
extraídos o ejecutados tal cual. Los temporales van al sandbox de pruebas; nada arranca ni se escribe en el estado real.
"""
from __future__ import annotations

import ast
import contextlib
import fcntl
import importlib.machinery
import importlib.util
import io
import json
import os
import re
import shutil
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import motores, motores_prueba, puertos_prueba, rutas
from gestor_modelos.pruebas import casos_deteccion as banco
from gestor_modelos.pruebas import entorno
from gestor_modelos.pruebas import _parches_motores as parches_motores

# Último puerto del bloque reservado por la suite (nunca un puerto fijo fuera del bloque).
PUERTO_PRUEBA = puertos_prueba.rango()[-1]

LIB = Path(__file__).resolve().parents[2]
BIN = Path(entorno.binario_repositorio("omlx-actualizar")).parent
RAIZ_REGISTRO = "/NVMETEST/runtimes/omlx-registro"
LEGADO = "~/AI/runtimes/omlx/actual/bin/omlx"
# Copia de la entrada real tomada antes de parchear el registro (los dobles no pueden leerla después).
ENTRADA = json.loads(json.dumps(motores.registro()["omlx"]))


def _entrada() -> dict:
    return json.loads(json.dumps(ENTRADA))


_CARPETA_SANDBOX = motores.carpeta


@contextlib.contextmanager
def _registro_vivo(tmp: Path):
    """Registro de oMLX con una versión activa y su ejecutable, sintético y dentro del sandbox. La vía real
    (mcode-servidor, mcode-catalogo y el shim) lo resuelve por `motores.carpeta`, como en la instalación, pero sin
    depender de lo que haya instalado en este Mac (el resto de motores sigue con el sandbox)."""
    raiz = tmp / "registro-omlx"
    ejecutable = raiz / "0.8.4" / ENTRADA["binario"]
    ejecutable.parent.mkdir(parents=True, exist_ok=True)
    ejecutable.write_text("#!/bin/sh\n", encoding="utf-8")
    os.chmod(ejecutable, 0o755)
    if not (raiz / "actual").is_symlink():
        (raiz / "actual").symlink_to("0.8.4")
    with parches_motores.parchear(motores, "carpeta",
                           lambda ident: str(raiz) if ident == "omlx" else _CARPETA_SANDBOX(ident)):
        yield raiz


def _raiz_tmp() -> str:
    os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
    return rutas.NVME_PRUEBAS


def _ruta_script(nombre: str) -> Path:
    """Un script del checkout, junto al paquete o en su carpeta bin."""
    candidata = LIB / nombre
    return candidata if candidata.exists() else Path(entorno.binario_repositorio(nombre))


_CATALOGO = _ruta_script("mcode-catalogo")


def _extraer(nombre: str, clase: str | None = None) -> ast.FunctionDef:
    return entorno.nodo_servidor(nombre, metodo=bool(clase))


def _funcion(nombre: str, clase: str | None = None, ns: dict | None = None):
    """Compila la función tal como está en el servidor, con su propio espacio de nombres (`ns`)."""
    modulo = ast.Module(body=[_extraer(nombre, clase)], type_ignores=[])
    ast.fix_missing_locations(modulo)
    espacio = dict(ns or {})
    exec(compile(modulo, "mcode-servidor", "exec"), espacio)   # noqa: S102 (código del propio borrador)
    return espacio[nombre]


class _OsSeguro:
    """`os` real salvo las escrituras: el servidor crea enlaces y carpetas en el volumen de datos; aquí solo se anotan."""

    def __init__(self) -> None:
        self.escrituras: list[tuple[str, str]] = []

    def makedirs(self, ruta, *_, **__) -> None:
        self.escrituras.append(("makedirs", str(ruta)))

    def symlink(self, origen, destino) -> None:
        self.escrituras.append(("symlink", str(destino)))

    def unlink(self, ruta) -> None:
        self.escrituras.append(("unlink", str(ruta)))

    def __getattr__(self, nombre):
        return getattr(os, nombre)


class _Gestor:
    catalogo: dict = {}

    def _spec_con_perfil(self, ident, spec):
        return spec


def _comando_backend_real():
    """`Gestor.comando_backend` de mcode-servidor, tal cual, con el registro real y `os` sin escrituras."""
    ns = {"os": _OsSeguro(), "H": os.path.expanduser("~"), "registro_motores": motores,
          "_contexto": mock.Mock(PUERTO_BACKEND=8000), "_RAM_GIB": 128.0, "importlib": importlib,
          "log": lambda mensaje: None}
    for nombre in ("spec_de_motor", "_contexto_llamacpp", "aplicar_plan_rendimiento", "spec_con_perfil_rendimiento",
                   "perfil_rendimiento_en_arranque"):
        ns[nombre] = _funcion(nombre, ns=ns)
    ns["_raiz_datos"] = _funcion("_raiz_datos", ns=ns)
    metodo = _funcion("comando_backend", clase="Gestor", ns=ns)
    return lambda ident, spec, puerto=None: metodo(_Gestor(), ident, spec, puerto)


class _Listo(Exception):
    """Lo lanza el espía de exec_backend: el servidor llegó a ejecutar la orden."""

    def __init__(self, args, spec) -> None:
        super().__init__("listo")
        self.args_orden, self.spec = args, spec


class TestBinarioActivoOmlx(unittest.TestCase):
    """Dobles del registro con ficheros reales: la versión activa existe o no, y es ejecutable o no."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="omlx-reg-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        nvme = parches_motores.parchear(motores, "en_nvme", lambda ident: False)
        nvme.start()
        self.addCleanup(nvme.stop)

    def _raiz_con_version(self, ejecutable: bool, raiz: Path | None = None) -> Path:
        raiz = raiz or self.tmp / "omlx-registro"
        ruta = raiz / "0.8.4" / ".venv" / "bin" / "omlx"
        ruta.parent.mkdir(parents=True)
        ruta.write_text("#!/bin/sh\n", encoding="utf-8")
        os.chmod(ruta, 0o755 if ejecutable else 0o644)
        (raiz / "actual").symlink_to("0.8.4")
        return raiz

    def test_con_version_activa_ejecutable_manda_el_registro_aunque_exista_el_legado(self):
        raiz = self._raiz_con_version(ejecutable=True)
        entrada = _entrada()
        with parches_motores.parchear(motores, "registro", lambda: {"omlx": entrada}), \
                parches_motores.parchear(motores, "version_instalada", lambda ident: "0.8.4"), \
                parches_motores.parchear(motores, "carpeta", lambda ident: str(raiz)):
            self.assertEqual(motores.binario_activo("omlx"),
                             os.path.join(str(raiz), "actual", entrada["binario"]))

    def test_binario_del_registro_no_ejecutable_cae_al_legado(self):
        raiz = self._raiz_con_version(ejecutable=False)
        with parches_motores.parchear(motores, "registro", lambda: {"omlx": _entrada()}), \
                parches_motores.parchear(motores, "version_instalada", lambda ident: "0.8.4"), \
                parches_motores.parchear(motores, "carpeta", lambda ident: str(raiz)):
            self.assertEqual(motores.binario_activo("omlx"), os.path.expanduser(LEGADO))

    def test_sin_version_activa_cae_al_legado(self):
        with parches_motores.parchear(motores, "registro", lambda: {"omlx": _entrada()}), \
                parches_motores.parchear(motores, "version_instalada", lambda ident: None), \
                parches_motores.parchear(motores, "carpeta", lambda ident: RAIZ_REGISTRO):
            self.assertEqual(motores.binario_activo("omlx"), os.path.expanduser(LEGADO))

    def test_sin_version_activa_ni_legado_no_hay_binario(self):
        entrada = _entrada()
        del entrada["binario_legado"]
        with parches_motores.parchear(motores, "registro", lambda: {"omlx": entrada}), \
                parches_motores.parchear(motores, "version_instalada", lambda ident: None):
            self.assertIsNone(motores.binario_activo("omlx"))

    def test_nvme_desmontado_no_devuelve_ruta_del_registro(self):
        # Lo que exige el volumen es que la carpeta del registro cuelgue de él (destino real), no la marca `en_nvme`:
        # el registro va dentro de un volumen de datos simulado y desmontado.
        volumen = self.tmp / "volumen" / "AI"
        raiz = self._raiz_con_version(ejecutable=True, raiz=volumen / "runtimes" / "omlx-registro")
        with mock.patch.object(rutas, "NVME", str(volumen)), \
                parches_motores.parchear(motores, "nvme_montado", lambda: False), \
                parches_motores.parchear(motores, "registro", lambda: {"omlx": _entrada()}), \
                parches_motores.parchear(motores, "version_instalada", lambda ident: "0.8.4"), \
                parches_motores.parchear(motores, "carpeta", lambda ident: str(raiz)):
            self.assertIsNone(motores.binario_activo("omlx"))


class TestComandoBackendOmlxViaReal(unittest.TestCase):
    """`comando_backend` de mcode-servidor, extraído del archivo, contra el registro real del Mac."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="omlx-cmd-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.modelo = self.tmp / "modelo"
        self.modelo.mkdir()
        self.spec = {"motor": "omlx", "ruta": str(self.modelo), "pesos_gib": 10,
                     "binario": "/legado/omlx/.venv/bin/omlx"}
        self.orden = _comando_backend_real()

    def test_usa_el_binario_del_registro_y_no_el_de_la_spec(self):
        with _registro_vivo(self.tmp) as raiz:
            argv = self.orden("modelo-prueba", dict(self.spec), PUERTO_PRUEBA)
            esperado = motores.binario_activo("omlx")
        self.assertEqual(argv[0], esperado)
        self.assertTrue(esperado.startswith(str(raiz)))
        self.assertNotIn("/legado/", argv[0])

    def test_binario_forzado_gana_sobre_el_registro(self):
        with _registro_vivo(self.tmp):
            argv = self.orden("modelo-prueba", {**self.spec, "binario_forzado": "/candidato/omlx"}, PUERTO_PRUEBA)
        self.assertEqual(argv[0], "/candidato/omlx")

    def test_sin_version_activa_usa_el_legado_del_registro(self):
        with parches_motores.parchear(motores, "version_instalada", lambda ident: None):
            esperado = motores.binario_activo("omlx")
            argv = self.orden("modelo-prueba", dict(self.spec), PUERTO_PRUEBA)
        self.assertEqual(argv[0], esperado)
        self.assertTrue(argv[0].endswith("omlx/actual/bin/omlx"))   # El legado de oMLX vive bajo «actual»

    def test_sin_binario_en_el_registro_usa_el_de_la_spec(self):
        with parches_motores.parchear(motores, "binario_activo", lambda ident: None):
            argv = self.orden("modelo-prueba", dict(self.spec), PUERTO_PRUEBA)
        self.assertEqual(argv[0], "/legado/omlx/.venv/bin/omlx")


class TestServirModeloBinarioExplicito(unittest.TestCase):
    """`--binario` de mcode-servidor llega a la orden que se ejecuta: el humo prueba el candidato, no el activo."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="omlx-servir-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def _ejecutar(self, binario: str):
        catalogo = {"modelo-prueba": {"motor": "omlx", "ruta": str(self.tmp), "pesos_gib": 10,
                                      "binario": "/legado/omlx/.venv/bin/omlx"}}
        orden = _comando_backend_real()

        class _GestorCatalogo:
            def __init__(self) -> None:
                self.catalogo = catalogo

            def refrescar_catalogo(self) -> None:
                pass

            def comando_backend(self, ident, spec, puerto):
                return orden(ident, spec, puerto)

        def espia(args, spec, ident=None):
            raise _Listo(args, spec)

        ns = {"gestor": _GestorCatalogo(), "time": time, "sys": sys, "exec_backend": espia,
              "wired_gib": lambda: 1000.0, "memoria_estimada_gib": lambda ident, spec: (1.0, "medido"),
              "motivo_no_cabe": lambda *a, **k: None, "_hay_exclusivo": lambda ident, spec: False,
              "MOTIVO_SIN_MEDIDA": "sin medida", "motivo_de_espera": lambda ident: None}
        ns["preparar_orden_backend"] = _funcion("preparar_orden_backend", ns=ns)
        servir = _funcion("servir_modelo", ns=ns)
        with contextlib.redirect_stdout(io.StringIO()):
            try:
                servir("modelo-prueba", PUERTO_PRUEBA, None, binario)
            except _Listo as listo:
                return listo
        self.fail("servir_modelo no llegó a ejecutar la orden")

    def test_binario_explicito_se_ejecuta_y_queda_en_la_spec(self):
        listo = self._ejecutar("/candidato/omlx")
        self.assertEqual(listo.args_orden[0], "/candidato/omlx")
        self.assertEqual(listo.spec["binario_forzado"], "/candidato/omlx")


def _cargar(archivo: Path, nombre: str):
    """Carga un script sin extensión .py (mcode-catalogo, omlx-actualizar) como módulo, sin ejecutar su `main`."""
    cargador = importlib.machinery.SourceFileLoader(nombre, str(archivo))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(nombre, cargador))
    cargador.exec_module(modulo)
    return modulo


class _CatalogoReal(unittest.TestCase):
    """Un modelo oMLX de mentira (config.json y pesos) en una carpeta del sandbox, para escanear de verdad."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="omlx-cat-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.modelos = self.tmp / "modelos"
        carpeta = self.modelos / "demo-omlx-prueba"
        carpeta.mkdir(parents=True)
        (carpeta / "config.json").write_text(json.dumps({"model_type": "llama", "max_position_embeddings": 4096}),
                                             encoding="utf-8")
        (carpeta / "model.safetensors").write_bytes(banco.safetensors())
        self.catalogo = _cargar(_CATALOGO, "mcode_catalogo_prueba")
        self.catalogo.MODELOS = str(self.modelos)


class TestEscanearOmlxViaReal(_CatalogoReal):
    def test_escanea_el_modelo_con_el_binario_del_registro_disponible(self):
        with _registro_vivo(self.tmp):
            encontrados = self.catalogo.escanear_omlx()
        self.assertIn("demo-omlx-prueba", encontrados)
        self.assertEqual(encontrados["demo-omlx-prueba"]["ruta"], f"{self.modelos}/demo-omlx-prueba")
        self.assertEqual(encontrados["demo-omlx-prueba"]["contexto"], 4096)

    def test_sin_binario_disponible_no_escanea_nada(self):
        with parches_motores.parchear(motores, "binario_activo", lambda ident: None):
            self.assertEqual(self.catalogo.escanear_omlx(), {})


class TestConstruirOmlxViaReal(_CatalogoReal):
    def test_override_no_reintroduce_el_binario_legado(self):
        overrides = self.tmp / "overrides.json"
        overrides.write_text(json.dumps({"override-omlx-prueba": {
            "motor": "omlx", "binario": "/legado/omlx/.venv/bin/omlx",
            "ruta": f"{self.modelos}/demo-omlx-prueba", "pesos": f"{self.modelos}/demo-omlx-prueba"}}),
            encoding="utf-8")
        self.catalogo.OVERRIDES = str(overrides)
        with contextlib.ExitStack() as pila, _registro_vivo(self.tmp):
            for nombre in ("escanear_gguf", "escanear_mlx", "escanear_qwegn", "escanear_mtplx"):
                if hasattr(self.catalogo, nombre):
                    pila.enter_context(mock.patch.object(self.catalogo, nombre, lambda _carpetas: {}))
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                publicado = self.catalogo.construir()
            esperado = motores.binario_activo("omlx")
        self.assertEqual(publicado["override-omlx-prueba"]["binario"], esperado)
        self.assertEqual(publicado["override-omlx-prueba"]["origen"], "override")
        self.assertEqual(publicado["demo-omlx-prueba"]["binario"], esperado)


class TestShimOmlxActualizar(unittest.TestCase):
    """`omlx-actualizar --verificar` es de solo lectura; sin el registrador da un mensaje, no una traza."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="omlx-shim-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.shim = _cargar(BIN / "omlx-actualizar", "omlx_actualizar_prueba")

    def test_verificar_sin_version_activa_informa_y_no_delega(self):
        with parches_motores.parchear(motores, "version_instalada", lambda ident: None), \
                mock.patch("os.execv", side_effect=AssertionError("--verificar no debe delegar")), \
                contextlib.redirect_stdout(io.StringIO()) as salida:
            rc = self.shim.verificar()
        self.assertEqual(rc, 1)
        self.assertIn("sin versión activa", salida.getvalue())

    def test_main_con_verificar_no_delega(self):
        # Fija el despacho de --verificar en main(): sin esta rama, el shim delegaría en el registrador.
        with parches_motores.parchear(motores, "version_instalada", lambda ident: None), \
                mock.patch.object(sys, "argv", ["omlx-actualizar", "--verificar"]), \
                mock.patch("os.execv", side_effect=AssertionError("--verificar no debe delegar")), \
                contextlib.redirect_stdout(io.StringIO()) as salida:
            self.assertEqual(self.shim.main(), 1)
        self.assertIn("sin versión activa", salida.getvalue())

    def test_verificar_con_version_valida_no_escribe_el_estado(self):
        estado = Path(motores_prueba.ESTADO)
        antes = estado.read_bytes() if estado.exists() else None
        with _registro_vivo(self.tmp), \
                parches_motores.parchear(motores, "ultima_version", side_effect=OSError("sin red en la prueba")), \
                mock.patch("os.execv", side_effect=AssertionError("--verificar no debe delegar")), \
                contextlib.redirect_stdout(io.StringIO()) as salida:
            rc = self.shim.verificar()
        despues = estado.read_bytes() if estado.exists() else None
        self.assertEqual(rc, 0)
        self.assertIn("válida", salida.getvalue())
        self.assertEqual(antes, despues)

    def test_sin_registrador_da_un_mensaje_y_no_una_traza(self):
        with mock.patch.object(self.shim, "REGISTRADOR", str(self.tmp / "no-existe")), \
                mock.patch("os.execv", side_effect=AssertionError("no debe delegar")), \
                mock.patch.object(sys, "argv", ["omlx-actualizar"]), \
                contextlib.redirect_stdout(io.StringIO()) as salida:
            rc = self.shim.main()
        self.assertEqual(rc, 1)
        self.assertIn("falta", salida.getvalue())


class TestRegistradorCandado(unittest.TestCase):
    """Dos pasadas no se pisan: con una en curso, la segunda sale sin ejecutar ninguna pasada."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="omlx-candado-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    @unittest.skipUnless((BIN / "motores-registro-actualizar").exists(), "sin registrador en el borrador")
    def test_con_una_pasada_en_curso_la_segunda_sale_sin_actuar(self):
        reg = _cargar(BIN / "motores-registro-actualizar", "registrador_prueba")
        candado = self.tmp / "motores-registro-actualizar.lock"
        reg.CANDADO = str(candado)
        pasadas = []
        reg._pasada = lambda: pasadas.append(1) or 0   # el espía sustituye la pasada real (sin red ni instalaciones)
        with open(candado, "a", encoding="utf-8") as fh:
            fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)   # la «primera pasada» aún corre
            with contextlib.redirect_stdout(io.StringIO()) as salida:
                rc = reg.main()
        self.assertEqual(rc, 0)
        self.assertEqual(pasadas, [])
        self.assertIn("ya hay una actualización en marcha", salida.getvalue())
        with contextlib.redirect_stdout(io.StringIO()):   # candado libre: la pasada corre una vez
            self.assertEqual(reg.main(), 0)
        self.assertEqual(pasadas, [1])


class TestProbarSpecBinarioExplicito(unittest.TestCase):
    """`--probar-spec` de mcode-servidor: una spec que nombra su binario de oMLX lo prueba, no el del registro."""

    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="omlx-spec-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_la_spec_con_binario_candidato_lo_ejecuta(self):
        ruta_spec = self.tmp / "spec.json"
        ruta_spec.write_text(json.dumps({"id": "modelo-prueba", "motor": "omlx", "ruta": str(self.tmp),
                                         "pesos_gib": 10, "binario": "/candidato/omlx"}), encoding="utf-8")

        class _GestorVacio:
            def refrescar_catalogo(self) -> None:
                pass

            def comando_backend(self, ident, spec, puerto):
                return _comando_backend_real()(ident, spec, puerto)

        def espia(args, spec, ident=None):
            raise _Listo(args, spec)

        ns = {"gestor": _GestorVacio(), "json": json, "re": re, "sys": sys, "time": time,
              "_puertos_prueba": lambda: puertos_prueba.rango(), "exec_backend": espia,
              "wired_gib": lambda: 1000.0, "memoria_estimada_gib": lambda ident, spec: (1.0, "medido"),
              "motivo_no_cabe": lambda *a, **k: None, "_hay_exclusivo": lambda ident, spec: False,
              "MOTIVO_SIN_MEDIDA": "sin medida", "motivo_de_espera": lambda ident: None}
        ns["preparar_orden_backend"] = _funcion("preparar_orden_backend", ns=ns)
        probar = _funcion("probar_spec", ns=ns)
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            try:
                probar(str(ruta_spec), PUERTO_PRUEBA)
            except _Listo as listo:
                self.assertEqual(listo.args_orden[0], "/candidato/omlx")
                return
        self.fail("probar_spec no llegó a ejecutar la orden")


class TestConstruirOmlxMotoresViaReal(_CatalogoReal):
    """Un override con varios motores (como Hy4): el submotor oMLX también publica el binario del registro."""

    def test_submotor_omlx_publica_el_binario_del_registro(self):
        ruta = f"{self.modelos}/demo-omlx-prueba"
        overrides = self.tmp / "overrides.json"
        overrides.write_text(json.dumps({"override-multi-prueba": {
            "motor_elegido": "omlx",
            "motores": {"omlx": {"motor": "omlx", "binario": "/legado/omlx/.venv/bin/omlx", "ruta": ruta, "pesos": ruta},
                        "llamacpp": {"motor": "llamacpp", "binario": "/opt/homebrew/bin/llama-server",
                                     "ruta": ruta, "pesos": ruta}}}}), encoding="utf-8")
        self.catalogo.OVERRIDES = str(overrides)
        with contextlib.ExitStack() as pila, _registro_vivo(self.tmp):
            for nombre in ("escanear_gguf", "escanear_mlx", "escanear_qwegn", "escanear_mtplx"):
                if hasattr(self.catalogo, nombre):
                    pila.enter_context(mock.patch.object(self.catalogo, nombre, lambda _carpetas: {}))
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                publicado = self.catalogo.construir()
            esperado = motores.binario_activo("omlx")
        entrada = publicado["override-multi-prueba"]
        self.assertEqual(entrada["binario"], esperado)
        self.assertEqual(entrada["motores"]["omlx"]["binario"], esperado)


if __name__ == "__main__":
    unittest.main()
