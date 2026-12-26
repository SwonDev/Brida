"""Pruebas focales del inventario, el manifiesto y la detección de dependencias."""

from __future__ import annotations

import copy
import ast
import contextlib
import io
import json
import os
import re
import runpy
import shlex
import shutil
import sys
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import app_api, app_api_frontera, base, cliente_github, cua_driver, generar, mlx_entornos, motores  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

CONSULTAR_VERSION_REAL = base.consultar_version_y_avisos

PROYECTO = Path(__file__).resolve().parents[3]
# La suite aislada copia el backend sin la app; `GESTOR_APP_ROOT` señala el repositorio completo.
FUENTES = Path(os.environ.get("GESTOR_APP_ROOT") or PROYECTO)
CONTROL = PROYECTO / "backend/bin/modelos-control"


def _b1(datos: dict) -> set[str]:
    ids = {fila["id"] for fila in datos["componentes"]}
    requeridos = {"python-app", "packaging", "gltfkit2", "modelos-control", "uv", "uvx", "ffmpeg",
                  "ffprobe", "gh", "bun", "omp", "tern", "embeddinggemma-2-bf16", "laya-multilingual",
                  "cua-driver"}
    if not requeridos <= ids or "cua-driver" in datos.get("retiradas", {}):
        raise AssertionError("falta una dependencia inventariada o sigue retirada sin consumidor")
    for grupo in ("motores", "servicios", "modelos"):
        if not datos["fuentes_dinamicas"].get(grupo):
            raise AssertionError(f"falta la fuente dinámica de {grupo}")
    return ids


_PROCESOS = {"run", "Popen", "call", "check_call", "check_output", "system", "execvp", "execlp"}
_MODELO = re.compile(r"https?://huggingface\.co/([\w.-]+/[\w.-]+)")
_URL = re.compile(r"https?://([^/\s\"'<>]+)")
_REFERENCIAS = {"schemas.openxmlformats.org", "www.gnu.org", "creativecommons.org",
                "opensource.org", "www.apache.org", "json-schema.org"}


def _literal(nodo, variables, vistos=None):
    vistos = vistos or set()
    if isinstance(nodo, ast.Constant) and isinstance(nodo.value, str):
        return nodo.value
    if isinstance(nodo, ast.Name) and nodo.id not in vistos and nodo.id in variables:
        return _literal(variables[nodo.id], variables, vistos | {nodo.id})
    if isinstance(nodo, (ast.List, ast.Tuple)) and nodo.elts:
        return _literal(nodo.elts[0], variables, vistos)
    if isinstance(nodo, ast.Call) and isinstance(nodo.func, ast.Attribute) and nodo.func.attr == "split":
        return _literal(nodo.func.value, variables, vistos)
    return None


def _comandos_python(texto: str) -> set[str]:
    arbol, modulos, importados, variables = ast.parse(texto), {}, {}, {}
    for nodo in ast.walk(arbol):
        if isinstance(nodo, ast.Import):
            for alias in nodo.names:
                nombre = alias.name.split(".", 1)[0]
                if nombre in {"subprocess", "os", "shutil"}:
                    modulos[alias.asname or nombre] = nombre
        elif isinstance(nodo, ast.ImportFrom) and nodo.module in {"subprocess", "os", "shutil"}:
            importados.update({a.asname or a.name: a.name for a in nodo.names
                               if a.name in _PROCESOS | {"which"}})
        elif isinstance(nodo, ast.Assign):
            for destino in nodo.targets:
                if isinstance(destino, ast.Name):
                    variables[destino.id] = nodo.value
                    if isinstance(nodo.value, ast.Attribute) and isinstance(nodo.value.value, ast.Name):
                        modulo = modulos.get(nodo.value.value.id)
                        if modulo in {"subprocess", "os", "shutil"}:
                            importados[destino.id] = nodo.value.attr
    hallados = set()
    for nodo in ast.walk(arbol):
        if not isinstance(nodo, ast.Call):
            continue
        if isinstance(nodo.func, ast.Attribute) and nodo.func.attr == "ejecutable":
            valor = _literal(nodo.args[0], variables) if nodo.args else None
            if valor:
                hallados.add(Path(valor).name)
            continue
        if isinstance(nodo.func, ast.Attribute) and isinstance(nodo.func.value, ast.Name):
            funcion = nodo.func.attr if modulos.get(nodo.func.value.id) in {"subprocess", "os", "shutil"} else None
        else:
            funcion = importados.get(getattr(nodo.func, "id", ""))
        if funcion not in _PROCESOS | {"which"}:
            continue
        primero = nodo.args[0] if nodo.args else next(
            (k.value for k in nodo.keywords if k.arg in {"args", "command", "argv", "path"}), None)
        valor = _literal(primero, variables)
        if valor is not None:
            orden = shlex.split(valor) if funcion == "system" or isinstance(primero, ast.Call) else [valor]
            if orden:
                hallados.add(Path(orden[0]).name)
    return hallados


def _comandos_swift(texto: str) -> set[str]:
    variables = dict(re.findall(r'\b(?:let|var)\s+(\w+)\s*=\s*"([^"]+)"', texto))
    rutas = re.findall(r"\.executableURL\s*=\s*URL\(fileURLWithPath:\s*([^,\n)]+)", texto)
    comandos = {Path(variables.get(r.strip(), r.strip()[1:-1])).name for r in rutas
                if r.strip() in variables or r.strip().startswith('"') and r.strip().endswith('"')}
    comandos.update(re.findall(r'\b(?:buscarEjecutable|rutaGestionada)\(\s*"([^"]+)', texto))
    return comandos


def _comandos_shell(texto: str) -> set[str]:
    internos = {"if", "then", "else", "elif", "fi", "while", "until", "do", "done", "for", "in",
                "case", "esac", "function", "echo", "printf", "test", "[", "[[", ":", "cd", "set",
                "export", "local", "return", "exit", "break", "continue", "true", "false", "read", "unset", "kill", "{", "}"}
    # Ni los comentarios, ni un programa de `awk` entre comillas en varias líneas, ni las funciones del propio guion son ejecutables.
    texto = re.sub(r"'[^'\n]*\n[^']*'", "''", re.sub(r"(?m)^\s*#.*$", "", texto))
    internos |= set(re.findall(r"(?m)^\s*(\w+)\(\)", texto))
    texto = re.sub(r"(?m)^\s*\w+\(\)", "", texto)
    hallados = set()
    for linea in texto.splitlines():
        for parte in re.split(r"&&|\|\||[;|]\s*", re.sub(r"\$\(([^()]*)\)|`([^`]*)`", " ", linea)):
            try:
                piezas = shlex.split(parte)
            except ValueError:
                continue
            while piezas and (piezas[0] in internos or "=" in piezas[0] or piezas[0] == "!"):
                if piezas.pop(0) in {"echo", "printf", "exit", "return"}:   # lo que sigue es lo que escriben o su código
                    piezas = []
            if piezas and piezas[0] in {"exec", "command", "env"}:
                piezas.pop(0)
            if piezas and not piezas[0].startswith(("$", "-")):
                hallados.add(Path(piezas[0]).name)
    return hallados


def auditar_texto(texto: str, ruta: str, datos: dict) -> list[str]:
    fallos, permitidos = [], set(datos["ejecutables_declarados"])
    tipo = "py" if ruta.endswith(".py") or re.match(r"#!.*python", texto) else (
        "swift" if ruta.endswith(".swift") else "sh" if ruta.endswith(".sh") or re.match(r"#!.*(ba|z|)sh", texto) else "")
    comandos = _comandos_python(texto) if tipo == "py" else _comandos_swift(texto) if tipo == "swift" else (
        _comandos_shell(texto) if tipo == "sh" else set())
    fallos.extend(f"{ruta}: ejecutable no declarado: {c}"
                  for c in sorted(comandos - permitidos - {"python", "python3", "python3.12"}))
    # «captura/…» son los modelos inventados de las capturas: no existen en Hugging Face.
    if ruta not in datos["fuentes_dinamicas"]["modelos"]:
        fallos.extend(f"{ruta}: modelo literal fuera del registro: {m}"
                      for m in _MODELO.findall(texto) if m != "api/models" and not m.startswith("captura/"))
    dominios = (set(datos.get("dominios_declarados", [])) | set(datos.get("dominios_referencia", []))
                | _REFERENCIAS | {"127.0.0.1", "localhost", "[::1]"})
    for host in _URL.findall(texto):
        dominio = host.split(":", 1)[0].lower()
        if re.fullmatch(r"[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?", dominio) and "." in dominio and ".." not in dominio and dominio not in dominios:
            fallos.append(f"{ruta}: servicio/dominio no declarado: {dominio}")
    return fallos


def auditar_fuentes(raiz: Path, datos: dict) -> list[str]:
    fuentes = []
    for carpeta in (raiz / "backend/gestor_modelos", raiz / "App/Sources", raiz / "App/mcp"):
        if carpeta.exists():
            fuentes.extend(p for p in carpeta.rglob("*") if p.is_file() and p.suffix in {".py", ".swift", ".sh"}
                           and not p.name.startswith(("test_", "pruebas_"))
                           and not {"pruebas", "tests"}.intersection(p.parts))
    fuentes.extend(p for p in (raiz / "backend/bin/modelos-control", raiz / "backend/bin/mcode-servidor") if p.is_file())
    fallos = []
    for ruta in fuentes:
        try:
            texto = ruta.read_text(encoding="utf-8")
        except (OSError, UnicodeError) as fallo:
            fallos.append(f"{ruta}: no se pudo leer ({type(fallo).__name__})")
            continue
        fallos.extend(auditar_texto(texto, ruta.relative_to(raiz).as_posix(), datos))
    return fallos


def _fila_prueba(ident: str = "python-app", *, actualizacion: dict | None = None) -> dict:
    """Fila mínima de componente válida para probar `base.estado_version` sin red."""
    return {"id": ident, "nivel": "base", "origen": "prueba-aislada", "version_minima": None,
            "version_fijada": None, "sha256": None, "licencia": None, "bytes": None,
            "humo": {}, "opcional": False, "instalable_propia": False, "resolutor": "prueba-aislada",
            "sin_fijacion_motivo": "pieza de prueba sin licencia ni versión mínima declaradas",
            "actualizacion": actualizacion}


def _manifiesto_prueba(*filas: dict) -> dict:
    """Manifiesto inline mínimo y válido: no lee el manifiesto real ni consulta la red."""
    return {"version_contrato": 1, "niveles": ["arranque", "base", "al_usarlo"],
            "componentes": list(filas), "ejecutables_declarados": [],
            "fuentes_dinamicas": {"motores": {}, "servicios": {}, "modelos": {}}}


class Dependencias(unittest.TestCase):
    def setUp(self):
        self.parche_consulta = mock.patch.object(
            base, "consultar_version_y_avisos",
            side_effect=lambda pieza, version: {"ultima": pieza.get("version_fijada") or version,
                                                "avisos": []})
        self.parche_consulta.start()
        self.addCleanup(self.parche_consulta.stop)

    def manifiesto(self):
        return base.cargar_manifiesto(PROYECTO / "backend/gestor_modelos/base_dependencias.json")

    def fila(self, estado, ident="uv"):
        return next(f for f in estado["dependencias"] if f["id"] == ident)

    def fixture(self):
        prueba = Path(os.environ["GESTOR_PRUEBA"]).resolve()
        raiz = (prueba / "base-fixture").resolve()
        externo = raiz / "externo/bin/uv"
        marca, vacio = raiz / ".fixture-propia", raiz / "vacio"
        vecino = externo.parent / "herramienta-vecina"
        rutas = [raiz, marca, vacio, raiz / "externo", externo.parent, externo,
                 Path(str(externo) + ".version"), vecino]
        print("Rutas de prueba:\n" + "\n".join(str(r) for r in rutas))
        if not raiz.is_relative_to(prueba):
            raise AssertionError(f"fixture fuera del espacio de pruebas: {raiz}")
        marca = raiz / ".fixture-propia"
        if raiz.exists() and not marca.is_file():
            raise AssertionError("la ruta de fixture ya existe y no pertenece a esta prueba")
        return raiz, externo, marca, vecino

    @staticmethod
    def escribir_ejecutable(ruta: Path, version: str) -> None:
        ruta.parent.mkdir(parents=True, exist_ok=True)
        ruta.write_text('#!/bin/sh\ncat "$0.version"\n', encoding="utf-8")
        ruta.chmod(0o700)
        Path(str(ruta) + ".version").write_text(version + "\n", encoding="utf-8")

    def test_inventario_cubre_fuentes_de_codigo(self):
        datos = self.manifiesto()
        ids = _b1(datos)
        self.assertIn("uv", ids)
        mutado = copy.deepcopy(datos)
        mutado["componentes"] = [f for f in mutado["componentes"] if f["id"] != "python-app"]
        with self.assertRaises(AssertionError):
            _b1(mutado)

    def test_manifiesto_tiene_niveles_y_campos(self):
        datos = self.manifiesto()
        self.assertEqual(datos["niveles"], ["arranque", "base", "al_usarlo"])
        self.assertTrue(all(base.CAMPOS <= fila.keys() for fila in datos["componentes"]))
        mutado = copy.deepcopy(datos)
        del mutado["componentes"][0]["sha256"]
        with self.assertRaises(base.ManifiestoInvalido):
            base.validar_manifiesto(mutado)

    def test_declara_licencia_y_version_minima_o_su_motivo(self):
        datos = self.manifiesto()
        filas = {fila["id"]: fila for fila in datos["componentes"]}
        for ident in ("mcode-servidor", "modelos-control", "git", "gh", "omp",
                      "embeddinggemma-2-bf16", "laya-multilingual",
                      "catalogos-motores-modelos-servicios", "cua-driver"):
            with self.subTest(componente=ident):
                fila = filas[ident]
                motivo = fila["sin_fijacion_motivo"] or ""
                self.assertTrue(fila["licencia"] or "licencia" in motivo.lower())
                self.assertTrue(fila["version_minima"] or "versión mínima" in motivo.lower())

        mutado = copy.deepcopy(datos)
        next(f for f in mutado["componentes"] if f["id"] == "gh")["licencia"] = None
        with self.assertRaisesRegex(base.ManifiestoInvalido, "licencia"):
            base.validar_manifiesto(mutado)
        mutado = copy.deepcopy(datos)
        next(f for f in mutado["componentes"] if f["id"] == "catalogos-motores-modelos-servicios")[
            "sin_fijacion_motivo"] = "Conjunto dinámico sin versión mínima"
        with self.assertRaisesRegex(base.ManifiestoInvalido, "licencia"):
            base.validar_manifiesto(mutado)
        mutado = copy.deepcopy(datos)
        next(f for f in mutado["componentes"] if f["id"] == "embeddinggemma-2-bf16")[
            "sin_fijacion_motivo"] = None
        with self.assertRaisesRegex(base.ManifiestoInvalido, "versión mínima"):
            base.validar_manifiesto(mutado)
        mutado = copy.deepcopy(datos)
        next(f for f in mutado["componentes"] if f["id"] == "uv")["sha256"] = None
        with self.assertRaises(base.ManifiestoInvalido):
            base.validar_manifiesto(mutado)
        mutado = copy.deepcopy(datos)
        next(f for f in mutado["componentes"] if f["id"] == "catalogos-motores-modelos-servicios")["sin_fijacion_motivo"] = None
        with self.assertRaises(base.ManifiestoInvalido):
            base.validar_manifiesto(mutado)
        mutado = copy.deepcopy(datos)
        del mutado["componentes"][0]["sin_fijacion_motivo"]
        with self.assertRaises(base.ManifiestoInvalido):
            base.validar_manifiesto(mutado)

    def test_cua_driver_base_sin_copia_activa_instalacion_propia(self):
        datos = self.manifiesto()
        pieza = next(f for f in datos["componentes"] if f["id"] == "cua-driver")
        self.assertEqual(pieza["nivel"], "base")
        self.assertFalse(pieza["opcional"])
        self.assertTrue(pieza["instalable_propia"])
        self.assertEqual(pieza["version_fijada"], cua_driver.VERSION_FIJADA)
        self.assertEqual(pieza["sha256"], cua_driver.SHA256_FIJADA)
        self.assertEqual(pieza["humo"], {"tipo": "version", "argumentos": ["--version"]})

        raiz, _externo, marca, _vecino = self.fixture()
        self.addCleanup(shutil.rmtree, raiz, True)
        marca.parent.mkdir(parents=True, exist_ok=True)
        marca.write_text("propiedad de esta prueba\n", encoding="utf-8")
        casa = raiz / "home"
        casa.mkdir()
        manifiesto = dict(datos, componentes=[pieza], ejecutables_declarados=["cua-driver"])
        with mock.patch.object(base, "_DIRECTORIOS_USUARIO", ()), \
                mock.patch.dict(os.environ, {"HOME": str(casa)}):
            resultado = base.estado(manifiesto=manifiesto, path="", casa=casa,
                                    incluir_registros=False)

        pendiente = self.fila(resultado, "cua-driver")
        self.assertEqual(pendiente["estado"], "instalacion_propia_pendiente")
        self.assertEqual(pendiente["decision"], "instalar_propia")
        self.assertEqual(pendiente["version_fijada"], cua_driver.VERSION_FIJADA)
        self.assertIsNone(pendiente["ruta"])
        self.assertIn("cua-driver", resultado["resumen"]["faltantes"])
        self.assertFalse(any(c in str(resultado).lower() for c in ("preguntar", "confirmar instalación")))

        # La petición automática llama al instalador al faltar una copia; no abre una confirmación.
        with mock.patch.object(cua_driver, "_raiz", return_value=str(raiz / "runtimes")), \
                mock.patch.object(cua_driver, "_APP_USUARIO_DEFAULT", ()), \
                mock.patch.object(cua_driver.shutil, "which", return_value=None), \
                mock.patch.object(cua_driver, "instalar", return_value={"estado": "instalado"}) as instalar:
            deteccion = cua_driver.detectar()
            self.assertTrue(deteccion["instalar"])
            instalacion = cua_driver.actualizar(resolver=lambda: cua_driver.VERSION_FIJADA)
        self.assertEqual(instalacion["estado"], "instalado")
        instalar.assert_called_once_with(cua_driver.VERSION_FIJADA)

    def test_fuente_npm_lee_dist_tag_estable_y_consulta_osv(self):
        # Este criterio ejercita la consulta real; el resto de la clase fija OSV en setUp.
        self.parche_consulta.stop()
        self.addCleanup(self.parche_consulta.start)
        pieza = next(f for f in self.manifiesto()["componentes"] if f["id"] == "cua-driver")
        llamadas = []

        def solicitar(url, cuerpo):
            llamadas.append((url, cuerpo))
            if url == pieza["actualizacion"]["version_url"]:
                return {"version": "0.76.2"}
            return {"vulns": []}

        resultado = base.consultar_version_y_avisos(pieza, "0.76.2", solicitar=solicitar)
        self.assertEqual(resultado, {"ultima": "0.76.2", "avisos": []})
        self.assertEqual(llamadas[0][0], "https://registry.npmjs.org/@trycua/cua-driver/latest")
        consulta = json.loads(llamadas[1][1])
        self.assertEqual(consulta, {"package": {"name": "@trycua/cua-driver", "ecosystem": "npm"},
                                    "version": "0.76.2"})

    def test_fuente_github_etiquetas_lee_la_ultima_estable_de_las_etiquetas(self):
        # Parsea las etiquetas de la API de GitHub con fuente inyectada (sin red), como el criterio npm.
        self.parche_consulta.stop()
        self.addCleanup(self.parche_consulta.start)
        pieza = _fila_prueba("gltfkit2", actualizacion={
            "tipo": "github-etiquetas",
            "version_url": "https://api.github.com/repos/warrenm/GLTFKit2/tags",
            "ecosistema": "GIT",
            "paquete": "https://github.com/warrenm/GLTFKit2.git",
            "version_tag_prefix": ""})

        def solicitar(url, cuerpo):
            if url == pieza["actualizacion"]["version_url"]:
                return [{"name": "0.5.13"}, {"name": "0.5.15-beta"}, {"name": "0.5.15"}, {"name": "0.6.0-rc1"}, {"name": "0.5.14"}]
            return {"vulns": []}

        resultado = base.consultar_version_y_avisos(pieza, "0.5.13", solicitar=solicitar)
        self.assertEqual(resultado, {"ultima": "0.5.15", "avisos": []})

    def test_modelos_control_del_bundle_aparece_y_su_ausencia_se_detecta(self):
        datos = self.manifiesto()
        raiz, _externo, marca, _vecino = self.fixture()
        self.addCleanup(shutil.rmtree, raiz, True)
        marca.parent.mkdir(parents=True, exist_ok=True)
        marca.write_text("propiedad de esta prueba\n", encoding="utf-8")
        binarios = raiz / "backend/bin"
        binarios.mkdir(parents=True)
        empaquetado = binarios / "modelos-control"
        empaquetado.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        empaquetado.chmod(0o700)
        falso_base = raiz / "backend/gestor_modelos/base.py"
        falso_base.parent.mkdir(parents=True)
        falso_base.write_text("", encoding="utf-8")
        with mock.patch.object(base, "__file__", str(falso_base)), \
             mock.patch.object(base, "_DIRECTORIOS_USUARIO", ()), \
             mock.patch.dict(os.environ, {"HOME": str(raiz / "home")}):
            (raiz / "home").mkdir()
            completo = base.estado(manifiesto=datos, path="", incluir_registros=False)
            self.assertEqual(self.fila(completo, "modelos-control")["estado"], "presente")
            empaquetado.unlink()
            ausente = base.estado(manifiesto=datos, path="", incluir_registros=False)
        self.assertEqual(self.fila(ausente, "modelos-control")["estado"], "pendiente")
        self.assertIn("modelos-control", ausente["resumen"]["faltantes"])

    def _tres_uv(self, versiones):
        """Un `uv` en la app, otro en la carpeta del usuario y otro en el almacén de Brida, con su versión cada uno."""
        raiz = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="tres-uv-", dir=os.environ["GESTOR_PRUEBA"])))
        de = {"app": raiz / "app/uv", "usuario": raiz / "casa/.local/bin/uv", "almacen": raiz / "almacen/uv/actual/uv"}
        for sitio, version in versiones.items():
            self.escribir_ejecutable(de[sitio], version)
        self.enterContext(mock.patch.object(base, "_DIRECTORIOS_USUARIO", ()))
        self.enterContext(mock.patch.object(base.rutas, "RUNTIMES", str(raiz / "almacen")))
        self.enterContext(mock.patch.object(base.rutas, "herramienta_app", lambda n: str(raiz / "app" / n)))

        def resolver(vulnerables=()):
            aviso = {"id": "CVE-9", "versiones_corregidas": ["9.9.9"]}
            elegido = base.ejecutable("uv", path="", casa=raiz / "casa", consultar=lambda _p, v: {
                "ultima": "9.9.9", "avisos": [aviso] if v in vulnerables else []})
            return next((s for s, ruta in de.items() if str(ruta) == elegido), elegido)
        return resolver

    def test_el_uv_de_la_app_va_delante_y_el_del_almacen_detras(self):
        self.assertEqual(self._tres_uv({"app": "1.0.1", "usuario": "1.0.2", "almacen": "1.0.3"})(), "app")
        self.assertEqual(self._tres_uv({"usuario": "1.0.2", "almacen": "1.0.3"})(), "usuario")
        self.assertEqual(self._tres_uv({"almacen": "1.0.3"})(), "almacen")

    def test_un_uv_vulnerable_en_la_app_solo_se_usa_si_no_hay_otro_sano(self):
        self.assertEqual(self._tres_uv({"app": "1.0.1", "almacen": "1.0.3"})({"1.0.1"}), "almacen")
        self.assertEqual(self._tres_uv({"app": "1.0.1", "usuario": "1.0.2"})({"1.0.1", "1.0.2"}), "app")
        self.assertIsNone(self._tres_uv({"usuario": "1.0.2"})({"1.0.2"}))

    def test_herramientas_versionables_declaran_fuente_oficial_y_osv(self):
        datos = self.manifiesto()
        versionables = {"python-app", "packaging", "bun", "ffmpeg", "ffprobe", "gh", "git", "omp", "tern", "uv", "uvx"}
        filas = {fila["id"]: fila for fila in datos["componentes"]}
        self.assertTrue(versionables <= filas.keys())
        for ident in versionables:
            with self.subTest(herramienta=ident):
                fuente = filas[ident]["actualizacion"]
                self.assertTrue(fuente["version_url"].startswith("https://"))
                self.assertTrue(fuente["ecosistema"])
                self.assertTrue(fuente["paquete"])
                if fuente["ecosistema"] == "GIT":
                    self.assertRegex(fuente["paquete"], r"^https://[^/]+/[^/?#]+(?:/[^/?#]+)?(?:\.git)?$")
                    self.assertIsInstance(fuente.get("version_tag_prefix"), str)
                    host = fuente["paquete"].split("/", 3)[2]
                    self.assertIn(host, datos["dominios_declarados"])

        bun = filas["bun"]["actualizacion"]
        mutado = copy.deepcopy(self.manifiesto())
        next(f for f in mutado["componentes"] if f["id"] == "bun")["actualizacion"].pop("version_tag_prefix")
        with self.assertRaisesRegex(base.ManifiestoInvalido, "etiqueta"):
            base.validar_manifiesto(mutado)
        mutado = copy.deepcopy(self.manifiesto())
        next(f for f in mutado["componentes"] if f["id"] == "bun")["actualizacion"]["paquete"] = \
            "http://github.com/oven-sh/bun.git"
        with self.assertRaisesRegex(base.ManifiestoInvalido, "HTTPS"):
            base.validar_manifiesto(mutado)
        self.assertEqual(bun["ecosistema"], "GIT")

    def test_fuentes_de_consulta_rechazan_http_y_dominios_no_declarados(self):
        for url in ("http://api.github.com/repos/oven-sh/bun/releases/latest",
                    "https://ejemplo.invalid/actualidad"):
            with self.subTest(url=url), self.assertRaisesRegex(ValueError, "fuentes oficiales HTTPS"):
                base._solicitar_json(url, None)

    def test_redireccion_se_rechaza_antes_de_enviar_la_segunda_peticion(self):
        destinos = []

        def construir_abridor(manejador):
            class Abridor:
                def open(self, solicitud, timeout):
                    destinos.append(solicitud.full_url)
                    manejador.redirect_request(
                        solicitud, object(), 302, "Found", {}, "https://ajeno.invalid/datos")
            return Abridor()

        with mock.patch.object(base.urllib.request, "build_opener", side_effect=construir_abridor):
            with mock.patch.object(base.urllib.request, "urlopen",
                                   side_effect=AssertionError("no debe usar el abridor global")):
                with self.assertRaisesRegex(ValueError, "redirigió fuera de los dominios"):
                    base._solicitar_json("https://ffmpeg.org/download.html", None)
        self.assertEqual(destinos, ["https://ffmpeg.org/download.html"])

    def test_humo_rechaza_version_preliminar(self):
        proceso = subprocess.CompletedProcess([], 0, stdout="uv 0.13.14rc1", stderr="")
        sano, version, motivo = base._humo("/usr/bin/uv", ["--version"], ejecutar=lambda *_a, **_kw: proceso)
        self.assertFalse(sano)
        self.assertIsNone(version)
        self.assertIn("humo", motivo)

    def test_resolutor_no_prueba_un_montaje_que_no_responde(self):
        raiz, externo, marca, _vecino = self.fixture()
        self.addCleanup(shutil.rmtree, raiz, True)
        marca.parent.mkdir(parents=True, exist_ok=True)
        marca.write_text("propiedad de esta prueba\n", encoding="utf-8")
        self.escribir_ejecutable(externo.with_name("bun"), "1.4.5")
        with mock.patch.object(base, "_DIRECTORIOS_USUARIO", ()), \
             parches_motores.parchear(motores, "_no_responde", return_value=True) as no_responde:
            ruta = base.ejecutable("bun", path=str(externo.parent), casa=raiz)
        self.assertTrue(no_responde.called)
        self.assertIsNone(ruta)

    def test_detecta_roto_y_reutiliza_al_repararse(self):
        raiz, externo, marca, vecino = self.fixture()
        def limpiar():
            if raiz.exists():
                if raiz.is_symlink() or not (raiz / ".fixture-propia").is_file():
                    raise AssertionError("la limpieza no reconoce la propiedad de la fixture")
                shutil.rmtree(raiz)
        self.addCleanup(limpiar)
        aislamiento_rutas = mock.patch.object(base, "_DIRECTORIOS_USUARIO", ())
        aislamiento_rutas.start()
        self.addCleanup(aislamiento_rutas.stop)
        marca.parent.mkdir(parents=True, exist_ok=True)
        marca.write_text("propiedad de esta prueba\n", encoding="utf-8")
        vacio = raiz / "vacio"
        vacio.mkdir(exist_ok=True)
        datos = self.manifiesto()
        uv = next(f for f in datos["componentes"] if f["id"] == "uv")

        def estado_por_cli(path):
            salida = io.StringIO()
            original_argv = sys.argv
            lector_real = base.estado

            def leer_fixture():
                return lector_real(manifiesto=datos, path=path, incluir_registros=False)

            try:
                sys.argv = [str(CONTROL), "base", "estado", "--json"]
                with mock.patch.object(base, "estado", side_effect=leer_fixture):
                    with mock.patch.object(app_api_frontera, "_arrancar_backend",
                                           side_effect=AssertionError("la lectura no debe instalar")):
                        with contextlib.redirect_stdout(salida):
                            try:
                                runpy.run_path(str(CONTROL), run_name="__main__")
                            except SystemExit as cierre:
                                self.assertEqual(cierre.code, 0)
            finally:
                sys.argv = original_argv
            return json.loads(salida.getvalue())

        sin_herramientas = estado_por_cli(str(vacio))
        pendiente = self.fila(sin_herramientas)
        self.assertEqual(pendiente["estado"], "instalacion_propia_pendiente")
        self.assertEqual(pendiente["decision"], "instalar_propia")
        self.assertEqual(pendiente["version_fijada"], uv["version_fijada"])
        self.assertEqual(pendiente["sha256"], uv["sha256"])
        self.assertIsNone(pendiente["ruta"])
        self.assertFalse((raiz / "gestionada").exists())
        self.escribir_ejecutable(externo, "salida sin versión")
        degradada = estado_por_cli(str(externo.parent))
        self.assertEqual(self.fila(degradada)["estado"], "instalacion_propia_pendiente")
        self.assertEqual(self.fila(degradada)["decision"], "instalar_propia")
        self.assertEqual(self.fila(degradada)["motivo"], "no está disponible")
        self.assertIsNone(self.fila(degradada)["ruta"])
        self.assertIsNone(base.ejecutable("uv", path=str(externo.parent)))
        Path(str(externo) + ".version").write_text("0.13.14\n", encoding="utf-8")
        reparada = estado_por_cli(str(externo.parent))
        self.assertEqual(self.fila(reparada)["estado"], "reutilizada")
        self.assertEqual(self.fila(reparada)["ruta"], str(externo))
        self.assertEqual(base.ejecutable("uv", path=str(externo.parent)), str(externo))
        vecino.write_text("debe sobrevivir", encoding="utf-8")
        Path(str(externo) + ".version").unlink()
        externo.unlink()
        self.assertTrue(vecino.is_file())
        desaparecida = estado_por_cli(str(externo.parent))
        self.assertEqual(self.fila(desaparecida)["estado"], "instalacion_propia_pendiente")
        self.assertEqual(self.fila(desaparecida)["decision"], "instalar_propia")
        self.assertIsNone(base.ejecutable("uv", path=str(externo.parent)))

    def test_mac_con_todas_las_herramientas_sanas_las_reutiliza(self):
        raiz, _externo, marca, _vecino = self.fixture()

        def limpiar():
            if raiz.exists():
                if raiz.is_symlink() or not marca.is_file():
                    raise AssertionError("la limpieza no reconoce la propiedad de la fixture")
                shutil.rmtree(raiz)

        self.addCleanup(limpiar)
        marca.parent.mkdir(parents=True, exist_ok=True)
        marca.write_text("propiedad de esta prueba\n", encoding="utf-8")
        binarios = raiz / "todo/bin"
        datos = self.manifiesto()
        herramientas = [f for f in datos["componentes"]
                        if f["id"] in datos["ejecutables_declarados"]
                        and f["id"] != "mcode-servidor"]
        destinos = [raiz / "todo", binarios]
        for pieza in herramientas:
            ejecutable = binarios / pieza["id"]
            destinos.extend((ejecutable, Path(str(ejecutable) + ".version")))
        raiz_real = raiz.resolve()
        print("Rutas completas de la fixture:\n" + "\n".join(
            str(destino.resolve()) for destino in destinos))
        if any(not destino.resolve().is_relative_to(raiz_real) for destino in destinos):
            raise AssertionError("la fixture completa sale de su carpeta propia")
        binarios.mkdir(parents=True)
        for pieza in herramientas:
            version = pieza["version_fijada"] or pieza["version_minima"] or "1.0.0"
            self.escribir_ejecutable(binarios / pieza["id"], version)

        resultado = base.estado(manifiesto=datos, path=str(binarios), incluir_registros=False)

        estados = {fila["id"]: fila["estado"] for fila in resultado["dependencias"]}
        self.assertTrue(herramientas)
        self.assertEqual(estados["modelos-control"], "presente")
        self.assertTrue(all(estados[f["id"]] ==
                            ("reutilizada_con_aviso" if f["id"] in {"ffmpeg", "ffprobe"} else "reutilizada")
                            for f in herramientas if f["id"] != "modelos-control"), estados)
        ffmpeg = self.fila(resultado, "ffmpeg")
        self.assertEqual(ffmpeg["estado_version"], "versión sin comprobar")
        self.assertEqual(ffmpeg["decision"], "usar_con_aviso")
        self.assertEqual(ffmpeg["aviso"], base.AVISO_FFMPEG_SIN_COMPROBAR)
        ffprobe = self.fila(resultado, "ffprobe")
        self.assertEqual(ffprobe["estado_version"], "versión sin comprobar")
        self.assertEqual(ffprobe["decision"], "usar_con_aviso")
        self.assertEqual(ffprobe["aviso"], base.AVISO_FFMPEG_SIN_COMPROBAR)
        self.assertTrue(all(f["id"] not in resultado["resumen"]["faltantes"] for f in herramientas))

    def test_guarda_rechaza_ejecutable_servicio_y_modelo_no_declarados(self):
        self.assertEqual(auditar_fuentes(FUENTES, self.manifiesto()), [])
        datos = self.manifiesto()
        cambios = (
            ('import subprocess\nsubprocess.run(["herramienta-ajena"])', "backend/gestor_modelos/nuevo.py", "herramienta-ajena"),
            ('proceso = Process()\nproceso.executableURL = URL(fileURLWithPath: "/usr/bin/herramienta-ajena")',
             "App/Sources/Nuevo.swift", "herramienta-ajena"),
            ('from gestor_modelos import base\nbase.ejecutable("herramienta-ajena")',
             "backend/gestor_modelos/nuevo.py", "herramienta-ajena"),
            ('let ruta = rutaGestionada("herramienta-ajena")',
             "App/Sources/Nuevo.swift", "herramienta-ajena"),
            ('import subprocess as proceso\norden = "herramienta-ajena"\nproceso.run([orden])',
             "backend/gestor_modelos/nuevo.py", "herramienta-ajena"),
            ('import os as sistema\norden = "herramienta-ajena --version"\nsistema.system(orden)',
             "backend/gestor_modelos/nuevo.py", "herramienta-ajena"),
            ('let ruta = "/usr/bin/herramienta-ajena"\nproceso.executableURL = URL(fileURLWithPath: ruta)',
             "App/Sources/Nuevo.swift", "herramienta-ajena"),
            ('#!/bin/sh\n/usr/bin/herramienta-ajena --version', "backend/bin/nuevo.sh", "herramienta-ajena"),
            ('url = "https://servicio-ajeno.invalid/api"', "backend/gestor_modelos/nuevo.py", "servicio-ajeno.invalid"),
            ('repo = "https://huggingface.co/usuario-prueba/modelo"', "backend/gestor_modelos/nuevo.py", "usuario-prueba/modelo"),
        )
        for texto, ruta, esperado in cambios:
            with self.subTest(recurso=esperado):
                fallos = auditar_texto(texto, ruta, datos)
                self.assertTrue(any(esperado in fallo for fallo in fallos), fallos)
        mutado = copy.deepcopy(datos)
        mutado["ejecutables_declarados"].remove("gh")
        self.assertTrue(any("gh" in f for f in auditar_fuentes(PROYECTO, mutado)))

    def test_estado_esta_expuesto_por_el_cli_y_la_app_sin_recuperacion(self):
        from gestor_modelos import base as modulo_base

        respuesta = {"version_contrato": 1, "estado": "ok", "dependencias": [], "resumen": {}}
        with mock.patch.object(app_api_frontera, "_arrancar_backend", side_effect=AssertionError("no debe escribir")):
            with mock.patch.object(modulo_base, "estado", return_value=respuesta) as lector:
                self.assertEqual(app_api.despachar(["base", "estado", "--json"]), respuesta)
                lector.assert_called_once_with()
        cli = CONTROL.read_text(encoding="utf-8")
        forma = "base estado --json | json"
        self.assertIn(forma, cli)
        self.assertNotIn(forma, cli.replace(forma, "", 1))

    def test_estado_version_rechaza_un_componente_fuera_del_manifiesto(self):
        manifiesto = _manifiesto_prueba(_fila_prueba("python-app"))

        def consultar(_pieza, _version):
            raise AssertionError("no debe consultar ninguna fuente para un componente desconocido")

        resultado = base.estado_version("no-existe", "3.12.16", manifiesto=manifiesto,
                                        consultar=consultar)
        self.assertEqual(resultado, {"version_contrato": 1, "estado": "error",
                                     "error": {"codigo": "entrada",
                                               "mensaje": "el componente «no-existe» no está en el manifiesto de base"}})

    def test_estado_version_juzga_la_version_consultada_con_fuente_inyectada(self):
        fila = _fila_prueba("python-app", actualizacion={
            "tipo": "pypi", "version_url": "https://pypi.org/pypi/packaging/json",
            "ecosistema": "PyPI", "paquete": "packaging"})
        manifiesto = _manifiesto_prueba(fila)
        casos = (
            ("3.12.16", {"ultima": "3.12.16", "avisos": []},
             "al_dia", "3.12.16", []),
            ("3.12.16", {"ultima": "3.13.0", "avisos": []},
             "desactualizada", "3.13.0", []),
            ("3.12.16", {"ultima": "3.13.0",
                         "avisos": [{"id": "CVE-2026-137076", "versiones_corregidas": ["3.12.17"]}]},
             "vulnerable", "3.13.0", [{"id": "CVE-2026-137076", "versiones_corregidas": ["3.12.17"]}]),
        )
        for version, fuente, esperado, ultima, avisos in casos:
            with self.subTest(estado=esperado):
                llamadas = []

                def consultar(_pieza, _version):
                    llamadas.append((_pieza, _version))
                    return fuente

                resultado = base.estado_version("python-app", version, manifiesto=manifiesto,
                                                consultar=consultar)
                self.assertEqual(resultado, {"version_contrato": 1, "estado": "ok", "error": None,
                                             "estado_version": esperado,
                                             "ultima_version_estable": ultima,
                                             "avisos_seguridad": avisos})
                self.assertEqual(llamadas, [(fila, version)])

    def test_estado_version_sin_fuente_o_sin_red_queda_sin_comprobar(self):
        # Sin fuente declarada, la consulta real devuelve None/None sin tocar la red; se quita el
        # parche de la clase solo para este tramo, como en test_fuente_npm_lee_dist_tag_estable_y_consulta_osv.
        self.parche_consulta.stop()
        self.addCleanup(self.parche_consulta.start)
        sin_fuente = base.estado_version("python-app", "3.12.16",
                                         manifiesto=_manifiesto_prueba(_fila_prueba("python-app")))
        self.assertEqual(sin_fuente, {"version_contrato": 1, "estado": "ok", "error": None,
                                      "estado_version": "versión sin comprobar",
                                      "ultima_version_estable": None, "avisos_seguridad": []})

        con_fuente = base.estado_version(
            "python-app", "3.12.16", manifiesto=_manifiesto_prueba(_fila_prueba(
                "python-app", actualizacion={"tipo": "pypi",
                                             "version_url": "https://pypi.org/pypi/packaging/json",
                                             "ecosistema": "PyPI", "paquete": "packaging"})),
            consultar=lambda _pieza, _version: {"ultima": None, "avisos": None})
        self.assertEqual(con_fuente, {"version_contrato": 1, "estado": "ok", "error": None,
                                      "estado_version": "versión sin comprobar",
                                      "ultima_version_estable": None, "avisos_seguridad": []})

    def test_herramientas_personales_ausentes_no_bloquean(self):
        with tempfile.TemporaryDirectory(prefix="python-personal-", dir=os.environ["GESTOR_PRUEBA"]) as casa:
            carpeta = Path(casa, ".local/bin")
            carpeta.mkdir(parents=True)
            uv = carpeta / "uv"
            self.escribir_ejecutable(uv, "0.13.14")
            with mock.patch.dict(os.environ, {"HOME": casa, "PATH": "/usr/bin:/bin"}), \
                 mock.patch.object(base, "_DIRECTORIOS_USUARIO", ()):
                self.assertEqual(motores._uv(), str(uv))
                self.assertEqual(mlx_entornos._uv(), str(uv))
                self.assertEqual(base.ejecutable("uv"), str(uv))
        with tempfile.TemporaryDirectory(prefix="rutas-sistema-", dir=os.environ["GESTOR_PRUEBA"]) as casa:
            directorio = Path(casa, "directorio-de-prueba")
            uv = directorio / "uv"
            self.escribir_ejecutable(uv, "0.13.14")
            with mock.patch.dict(os.environ, {"HOME": casa, "PATH": "/usr/bin:/bin"}), \
                 mock.patch.object(base, "_DIRECTORIOS_USUARIO", (str(directorio),)):
                self.assertEqual(base.ejecutable("uv", path="/usr/bin:/bin", casa=casa), str(uv))
                self.assertEqual(motores._uv(), str(uv))
                self.assertEqual(mlx_entornos._uv(), str(uv))
        with mock.patch.dict(os.environ, {"PATH": ""}), \
             mock.patch.object(base, "_DIRECTORIOS_USUARIO", ()):
            self.assertIsNone(cliente_github._gh())
            with self.assertRaises(motores.SinMotor):
                motores._uv()
            with self.assertRaises(motores.SinMotor):
                motores._uvx()
            with self.assertRaisesRegex(RuntimeError, "uv"):
                mlx_entornos._uv()
            datos = self.manifiesto()
            estado = base.estado(manifiesto=datos, path="", incluir_registros=False)
            self.assertEqual(estado["estado"], "ok")
            self.assertEqual(self.fila(estado, "gh")["estado"], "opcional_ausente")
            self.assertNotIn("gh", estado["resumen"]["faltantes"])
            self.assertEqual(self.fila(estado)["decision"], "instalar_propia")
            mutado = copy.deepcopy(datos)
            next(f for f in mutado["componentes"] if f["id"] == "gh")["opcional"] = False
            exigida = base.estado(manifiesto=mutado, path="", incluir_registros=False)
            self.assertEqual(self.fila(exigida, "gh")["estado"], "pendiente")
            self.assertIn("gh", exigida["resumen"]["faltantes"])

    def test_sin_xcode_no_se_pregunta_nada_al_git_de_macos(self):
        for hay, esperado in ((False, False), (True, True)):
            with mock.patch.object(base.rutas, "herramientas_desarrollo", return_value=hay), \
                    mock.patch.object(base.shutil, "which", side_effect=lambda c, path=None: f"/usr/bin/{c}"):
                self.assertIs("/usr/bin/git" in base._rutas_candidatas("git", "/usr/bin", "/home/neutra"), esperado)
                self.assertIn("/usr/bin/footprint", base._rutas_candidatas("footprint", "/usr/bin", "/home/neutra"))

    def test_rutas_candidatas_incluyen_homebrew_con_path_minimo(self):
        with mock.patch.object(base, "_buscar", return_value=None):
            candidatas = base._rutas_candidatas("uv", "/usr/bin:/bin", "/home/neutra")
        self.assertIn("/opt/homebrew/bin/uv", candidatas)
        self.assertIn("/usr/local/bin/uv", candidatas)

    def test_resolutor_python_encuentra_bun_bin_y_no_declara_limpio_un_tag_git_vacio(self):
        with tempfile.TemporaryDirectory(prefix="bun-personal-", dir=os.environ["GESTOR_PRUEBA"]) as casa:
            bun = Path(casa, ".bun/bin/bun")
            self.escribir_ejecutable(bun, "1.4.5")
            sano = lambda _pieza, version: {"ultima": "1.4.5", "avisos": []}
            with mock.patch.dict(os.environ, {"HOME": casa, "PATH": "/usr/bin:/bin"}), \
                 mock.patch.object(base, "_DIRECTORIOS_USUARIO", ()):
                self.assertEqual(base.ejecutable("bun", path="/usr/bin:/bin", casa=casa, consultar=sano),
                                 str(bun))
                estado = base._estado_version(
                    next(f for f in self.manifiesto()["componentes"] if f["id"] == "bun"),
                    "1.4.5", sano)
            self.assertEqual(estado["estado_version"], "versión sin comprobar")

    def test_ffmpeg_sin_correccion_se_usa_con_aviso_y_con_correccion_se_resuelve(self):
        raiz, externo, marca, _vecino = self.fixture()
        self.addCleanup(shutil.rmtree, raiz, True)
        parche = mock.patch.object(base, "_DIRECTORIOS_USUARIO", ())
        parche.start()
        self.addCleanup(parche.stop)
        marca.parent.mkdir(parents=True, exist_ok=True)
        marca.write_text("propiedad de esta prueba\n", encoding="utf-8")
        ffmpeg = externo.with_name("ffmpeg")
        self.escribir_ejecutable(ffmpeg, "9.1")
        datos = self.manifiesto()
        manifiesto = dict(datos, componentes=[next(f for f in datos["componentes"] if f["id"] == "ffmpeg")],
                          ejecutables_declarados=["ffmpeg"])

        def sin_correccion(_pieza, _version):
            return {"ultima": "9.1", "avisos": [{"id": "CVE-2026-137076", "versiones_corregidas": []}]}

        fila = self.fila(base.estado(manifiesto=manifiesto, path=str(ffmpeg.parent), casa=raiz,
                                    consultar=sin_correccion, incluir_registros=False), "ffmpeg")
        self.assertEqual(fila["estado"], "reutilizada_con_aviso")
        self.assertEqual(fila["estado_version"], "vulnerable_sin_corrección")
        self.assertEqual(fila["decision"], "usar_con_aviso")
        self.assertEqual(fila["ruta"], str(ffmpeg))
        self.assertEqual(fila["aviso"], base.AVISO_FFMPEG_SIN_CORRECCION)
        self.assertEqual(fila["aviso"],
                         "FFmpeg 9.1 tiene un aviso de seguridad. No hay una versión corregida disponible; "
                         "Brida lo actualizará automáticamente en cuanto exista.")
        self.assertEqual(base.ejecutable("ffmpeg", path=str(ffmpeg.parent), casa=raiz,
                                         consultar=sin_correccion), str(ffmpeg))

        sin_indice = self.fila(base.estado(
            manifiesto=manifiesto, path=str(ffmpeg.parent), casa=raiz,
            consultar=lambda _pieza, _version: {"ultima": "9.1", "avisos": []},
            incluir_registros=False), "ffmpeg")
        self.assertEqual(sin_indice["estado"], "reutilizada_con_aviso")
        self.assertEqual(sin_indice["estado_version"], "versión sin comprobar")
        self.assertEqual(sin_indice["decision"], "usar_con_aviso")
        self.assertEqual(sin_indice["aviso"], base.AVISO_FFMPEG_SIN_COMPROBAR)

        antigua = raiz / "ruta-antigua/bin/ffmpeg"
        ultima = raiz / "home/.local/bin/ffmpeg"
        self.escribir_ejecutable(antigua, "9.0.3")
        self.escribir_ejecutable(ultima, "9.1")

        def sin_tag_indexado_o_correccion(_pieza, version):
            if version == "9.0.3":
                return {"ultima": "9.1", "avisos": []}
            return sin_correccion(_pieza, version)

        rutas = f"{antigua.parent}:{ffmpeg.parent}"
        self.assertEqual(base.ejecutable("ffmpeg", path=rutas, casa=raiz / "home",
                                         consultar=sin_tag_indexado_o_correccion), str(ultima))

        pieza_ffmpeg = manifiesto["componentes"][0]
        varias_alertas = base._estado_version(pieza_ffmpeg, "9.1", lambda *_: {
            "ultima": "9.1", "avisos": [
                {"id": "CVE-corregido", "versiones_corregidas": ["9.1"]},
                {"id": "CVE-sin-correccion", "versiones_corregidas": []},
            ]})
        self.assertEqual(varias_alertas["estado_version"], "vulnerable_sin_corrección")

        con_correccion = lambda _pieza, _version: {
            "ultima": "9.2", "avisos": [{"id": "CVE-2026-137076", "versiones_corregidas": ["9.1.1"]}]}
        corregible = self.fila(base.estado(manifiesto=manifiesto, path=str(ffmpeg.parent), casa=raiz,
                                            consultar=con_correccion, incluir_registros=False), "ffmpeg")
        self.assertEqual(corregible["estado_version"], "vulnerable")
        self.assertEqual(corregible["decision"], "resolver_dependencia")
        self.assertIsNone(corregible["ruta"])
        self.assertEqual(corregible["aviso"],
                         "FFmpeg 9.1 tiene un aviso de seguridad. Hay una versión corregida disponible; "
                         "Brida lo está actualizando automáticamente.")
        self.assertNotIn("resolver la dependencia", corregible["aviso"])
        self.assertIsNone(base.ejecutable("ffmpeg", path=str(ffmpeg.parent), casa=raiz,
                                          consultar=con_correccion))

    def test_ffprobe_sin_correccion_se_reutiliza_con_aviso_y_ruta(self):
        raiz, externo, marca, _vecino = self.fixture()
        self.addCleanup(shutil.rmtree, raiz, True)
        parche = mock.patch.object(base, "_DIRECTORIOS_USUARIO", ())
        parche.start()
        self.addCleanup(parche.stop)
        marca.parent.mkdir(parents=True, exist_ok=True)
        marca.write_text("propiedad de esta prueba\n", encoding="utf-8")
        datos = self.manifiesto()
        identificadores = ("ffmpeg", "ffprobe")
        filas = [next(f for f in datos["componentes"] if f["id"] == ident)
                 for ident in identificadores]
        binarios = []
        for ident in identificadores:
            ruta = externo.with_name(ident)
            self.escribir_ejecutable(ruta, "9.1")
            binarios.append(ruta)
        manifiesto = dict(datos, componentes=filas, ejecutables_declarados=list(identificadores))

        def sin_correccion(_pieza, _version):
            return {"ultima": "9.1", "avisos": [{"id": "CVE-2026-137076", "versiones_corregidas": []}]}

        estado = base.estado(manifiesto=manifiesto, path=str(externo.parent), casa=raiz,
                             consultar=sin_correccion, incluir_registros=False)
        for ident, ruta in zip(identificadores, binarios):
            fila = self.fila(estado, ident)
            self.assertEqual(fila["estado"], "reutilizada_con_aviso", ident)
            self.assertEqual(fila["estado_version"], "vulnerable_sin_corrección", ident)
            self.assertEqual(fila["decision"], "usar_con_aviso", ident)
            self.assertEqual(fila["ruta"], str(ruta), ident)
        self.assertEqual(base.ejecutable("ffprobe", path=str(externo.parent), casa=raiz,
                                          consultar=sin_correccion), str(binarios[1]))

    def test_ffprobe_sin_version_comprobada_recibe_aviso(self):
        raiz, externo, marca, _vecino = self.fixture()
        self.addCleanup(shutil.rmtree, raiz, True)
        parche = mock.patch.object(base, "_DIRECTORIOS_USUARIO", ())
        parche.start()
        self.addCleanup(parche.stop)
        marca.parent.mkdir(parents=True, exist_ok=True)
        marca.write_text("propiedad de esta prueba\n", encoding="utf-8")
        ffprobe = externo.with_name("ffprobe")
        self.escribir_ejecutable(ffprobe, "9.1")
        datos = self.manifiesto()
        manifiesto = dict(
            datos,
            componentes=[next(f for f in datos["componentes"] if f["id"] == "ffprobe")],
            ejecutables_declarados=["ffprobe"],
        )
        estado = base.estado(
            manifiesto=manifiesto,
            path=str(ffprobe.parent),
            casa=raiz,
            consultar=lambda _pieza, _version: {"ultima": "9.1", "avisos": []},
            incluir_registros=False,
        )
        fila = self.fila(estado, "ffprobe")
        self.assertEqual(fila["estado"], "reutilizada_con_aviso")
        self.assertEqual(fila["estado_version"], "versión sin comprobar")
        self.assertEqual(fila["decision"], "usar_con_aviso")
        self.assertEqual(fila["ruta"], str(ffprobe))
        self.assertEqual(fila["aviso"], base.AVISO_FFMPEG_SIN_COMPROBAR)
        self.assertEqual(base.ejecutable("ffprobe", path=str(ffprobe.parent), casa=raiz,
                                         consultar=lambda _pieza, _version: {"ultima": "9.1", "avisos": []}),
                         str(ffprobe))

    def test_cache_de_version_y_avisos_protege_lectura_y_escritura_con_cerrojo(self):
        pieza = next(f for f in self.manifiesto()["componentes"] if f["id"] == "ffmpeg")
        llamadas = []

        class CerrojoObservado:
            tomado = False
            entradas = 0

            def __enter__(self):
                if self.tomado:
                    raise AssertionError("el cerrojo se adquirió dos veces")
                self.tomado = True
                self.entradas += 1
                return self

            def __exit__(self, *_):
                self.tomado = False

        cerrojo = CerrojoObservado()

        class CacheProtegida(dict):
            def _validar(self):
                if not cerrojo.tomado:
                    raise AssertionError("la caché se leyó o escribió sin tomar el cerrojo")

            def get(self, clave, defecto=None):
                self._validar()
                return super().get(clave, defecto)

            def __setitem__(self, clave, valor):
                self._validar()
                return super().__setitem__(clave, valor)

        def solicitar(url, cuerpo):
            llamadas.append((url, cuerpo))
            if url == pieza["actualizacion"]["version_url"]:
                return b"<h2>FFmpeg 9.1</h2>"
            return {"vulns": []}

        with mock.patch.object(base, "_CACHE_CONSULTAS_LOCK", cerrojo), \
             mock.patch.object(base, "_CACHE_CONSULTAS", CacheProtegida()), \
             mock.patch.object(base, "_solicitar_json", side_effect=solicitar):
            primera = CONSULTAR_VERSION_REAL(pieza, "9.1")
            segunda = CONSULTAR_VERSION_REAL(pieza, "9.1")

        self.assertEqual(primera, {"ultima": "9.1", "avisos": []})
        self.assertEqual(segunda, primera)
        self.assertEqual(len(llamadas), 2, "la segunda consulta debe usar la caché")
        self.assertEqual(cerrojo.entradas, 3, "lectura fresca, escritura y lectura en caché")

    def test_cache_de_error_expira_a_los_cinco_segundos(self):
        pieza = next(f for f in self.manifiesto()["componentes"] if f["id"] == "ffmpeg")
        llamadas = []

        def solicitar(url, cuerpo):
            llamadas.append((url, cuerpo))
            if url == pieza["actualizacion"]["version_url"]:
                return b"<h2>FFmpeg 9.1</h2>"
            raise OSError("OSV sin respuesta simulada")

        with mock.patch.object(base, "_CACHE_CONSULTAS", {}), \
             mock.patch.object(base.time, "monotonic", side_effect=[0.0, 0.0, 4.9, 5.1, 5.1]), \
             mock.patch.object(base, "_solicitar_json", side_effect=solicitar):
            primera = CONSULTAR_VERSION_REAL(pieza, "9.1")
            antes_de_cinco = CONSULTAR_VERSION_REAL(pieza, "9.1")
            tras_vencer = CONSULTAR_VERSION_REAL(pieza, "9.1")

        self.assertEqual(primera, {"ultima": None, "avisos": None})
        self.assertEqual(antes_de_cinco, primera)
        self.assertEqual(tras_vencer, primera)
        self.assertEqual(len(llamadas), 4, "el segundo intento usa caché; el tercero renueva el error vencido")

    def test_version_estable_vulnerable_y_sin_red_no_apagan_una_version_sana(self):
        raiz, externo, marca, _vecino = self.fixture()
        self.addCleanup(shutil.rmtree, raiz, True)
        aislamiento_rutas = mock.patch.object(base, "_DIRECTORIOS_USUARIO", ())
        aislamiento_rutas.start()
        self.addCleanup(aislamiento_rutas.stop)
        marca.parent.mkdir(parents=True, exist_ok=True)
        marca.write_text("propiedad de esta prueba\n", encoding="utf-8")
        datos = self.manifiesto()
        bun = next(f for f in datos["componentes"] if f["id"] == "bun")
        self.escribir_ejecutable(externo.with_name("bun"), "1.4.4")
        binarios = externo.parent

        def consultar(pieza, version):
            return {"ultima": "1.4.5", "avisos": []}

        desactualizada = base.estado(manifiesto=datos, path=str(binarios), casa=raiz,
                                     consultar=consultar, incluir_registros=False)
        fila = self.fila(desactualizada, "bun")
        self.assertEqual(fila["estado"], "reutilizada")
        self.assertEqual(fila["estado_version"], "versión sin comprobar")
        self.assertEqual(base.ejecutable("bun", path=str(binarios), casa=raiz, consultar=consultar),
                         str(binarios / "bun"))
        packaging = next(f for f in datos["componentes"] if f["id"] == "packaging")
        version_pypi = base._estado_version(
            packaging, "26.4", lambda _pieza, _version: {"ultima": "26.5", "avisos": []})
        self.assertEqual(version_pypi["estado_version"], "desactualizada")

        def vulnerable(_pieza, version):
            avisos = [{"id": "GHSA-prueba"}] if version == "1.4.4" else []
            return {"ultima": "1.4.5", "avisos": avisos}

        fila_vulnerable = base.estado(manifiesto=datos, path=str(binarios), casa=raiz,
                                      consultar=vulnerable, incluir_registros=False)
        self.assertEqual(self.fila(fila_vulnerable, "bun")["estado"], "instalacion_propia_pendiente")
        self.assertEqual(self.fila(fila_vulnerable, "bun")["decision"], "instalar_propia")
        self.assertEqual(self.fila(fila_vulnerable, "bun")["version_externa_vulnerable"], "1.4.4")
        self.assertIn("bun", fila_vulnerable["resumen"]["faltantes"])
        self.assertIsNone(base.ejecutable("bun", path=str(binarios), casa=raiz, consultar=vulnerable))

        pinned_vulnerable = lambda pieza, version: {
            "ultima": "1.4.5", "avisos": [{"id": "GHSA-prueba"}] if pieza["id"] == "bun" else []}
        with mock.patch.object(base, "_DIRECTORIOS_USUARIO", ()):
            sin_copia = base.estado(manifiesto=datos, path="", casa=raiz,
                                    consultar=pinned_vulnerable, incluir_registros=False)
        self.assertEqual(self.fila(sin_copia, "bun")["estado"], "vulnerable")
        self.assertEqual(self.fila(sin_copia, "bun")["decision"], "resolver_dependencia")
        self.assertIn("bun", sin_copia["resumen"]["faltantes"])

        sin_red = lambda _pieza, _version: {"ultima": None, "avisos": None}
        fila_sin_red = base.estado(manifiesto=datos, path=str(binarios), casa=raiz,
                                  consultar=sin_red, incluir_registros=False)
        self.assertEqual(self.fila(fila_sin_red, "bun")["estado_version"], "versión sin comprobar")
        self.assertEqual(base.ejecutable("bun", path=str(binarios), casa=raiz, consultar=sin_red),
                         str(binarios / "bun"))

    def test_python_consulta_la_ultima_estable_de_su_rama_y_sus_avisos(self):
        pieza = next(f for f in self.manifiesto()["componentes"] if f["id"] == "python-app")
        llamadas = []

        def solicitar(url, cuerpo):
            llamadas.append((url, cuerpo))
            if url == pieza["actualizacion"]["version_url"]:
                return b"<a>Python 3.15.3</a><a>Python 3.12.15</a><a>Python 3.12.16</a>"
            return {"vulns": []}

        resultado = CONSULTAR_VERSION_REAL(pieza, "3.12.15", solicitar=solicitar)
        self.assertEqual(resultado, {"ultima": "3.12.16", "avisos": []})
        self.assertEqual(len(llamadas), 2)
        consulta = json.loads(llamadas[1][1])
        self.assertEqual(consulta["package"], {"name": "https://github.com/python/cpython.git", "ecosystem": "GIT"})
        self.assertEqual(consulta["version"], "v3.12.15")

    def test_pypi_elige_la_ultima_estable_publicada_y_usable(self):
        pieza = next(f for f in self.manifiesto()["componentes"] if f["id"] == "packaging")
        respuestas = iter((
            {"info": {"version": "27.0rc1"}, "releases": {
                "26.4": [{"yanked": False}], "26.5": [{"yanked": False}],
                "26.9": [{"yanked": True}], "27.0rc1": [{"yanked": False}]}},
            {"vulns": []},
        ))
        resultado = CONSULTAR_VERSION_REAL(pieza, "26.4", solicitar=lambda _url, _cuerpo: next(respuestas))
        self.assertEqual(resultado, {"ultima": "26.5", "avisos": []})

    def test_git_consulta_la_ultima_version_en_git_scm_y_osv(self):
        pieza = next(f for f in self.manifiesto()["componentes"] if f["id"] == "git")
        llamadas = []

        def solicitar(url, cuerpo):
            llamadas.append((url, cuerpo))
            if url == pieza["actualizacion"]["version_url"]:
                return b"<p>Latest version: 2.56.1</p>"
            return {"vulns": []}

        resultado = CONSULTAR_VERSION_REAL(pieza, "2.54.0", solicitar=solicitar)
        self.assertEqual(resultado, {"ultima": "2.56.1", "avisos": []})
        self.assertEqual(len(llamadas), 2)

    def test_ffmpeg_y_ffprobe_consultan_el_paquete_osv_canonico(self):
        datos = self.manifiesto()
        for ident in ("ffmpeg", "ffprobe"):
            pieza = next(f for f in datos["componentes"] if f["id"] == ident)
            llamadas = []

            def solicitar(url, cuerpo):
                llamadas.append((url, cuerpo))
                if url == pieza["actualizacion"]["version_url"]:
                    return b"<h2>FFmpeg 9.1</h2>"
                return {"vulns": [{"id": "CVE-2026-137076", "summary": "versión afectada",
                                   "affected": [{"ranges": [{"events": [
                                       {"introduced": "0"}, {"fixed": "n9.1.1"}]}]}]}]}

            resultado = CONSULTAR_VERSION_REAL(pieza, "9.1", solicitar=solicitar)
            consulta = json.loads(llamadas[1][1])
            self.assertEqual(consulta["package"], {
                "name": "https://github.com/ffmpeg/ffmpeg", "ecosystem": "GIT"})
            self.assertEqual(consulta["version"], "n9.1")
            self.assertEqual(resultado["ultima"], "9.1")
            self.assertEqual(resultado["avisos"][0]["id"], "CVE-2026-137076")
            self.assertEqual(resultado["avisos"][0]["versiones_corregidas"], ["9.1.1"])

    def test_requiere_motor_ignora_un_valor_que_no_es_una_lista(self):
        with parches_motores.parchear(motores, "registro", return_value={"uzu": {"origen": {"requiere": {"motor": "uv"}}}}), \
             mock.patch.object(base, "ejecutable", side_effect=AssertionError("no debe iterar un objeto")):
            generar._requiere_motor("uzu")

    def test_instalador_bloquea_intel_antes_de_preparar_cualquier_ruta(self):
        instalador = PROYECTO / "App/scripts/instalar.sh"
        helper = PROYECTO / "App/scripts/arquitectura.sh"
        texto = instalador.read_text(encoding="utf-8")
        self.assertIn('brida_exigir_apple_silicon || exit 2', texto)
        self.assertLess(texto.index('brida_exigir_apple_silicon || exit 2'), texto.index('rutas-brida.sh'))
        self.assertLess(texto.index('brida_exigir_apple_silicon || exit 2'), texto.index('mkdir -p "$BRIDA_TMP"'))
        rechazado = subprocess.run(["/bin/bash", "-c", '. "$1"; brida_exigir_apple_silicon x86_64 0',
                                    "bash", str(helper)], capture_output=True, text=True, timeout=3)
        rosetta = subprocess.run(["/bin/bash", "-c", '. "$1"; brida_exigir_apple_silicon x86_64 1',
                                  "bash", str(helper)], capture_output=True, text=True, timeout=3)
        aceptado = subprocess.run(["/bin/bash", "-c", '. "$1"; brida_exigir_apple_silicon arm64 0',
                                   "bash", str(helper)], capture_output=True, text=True, timeout=3)
        self.assertEqual(rechazado.returncode, 1)
        self.assertIn("Apple Silicon", rechazado.stderr)
        self.assertEqual(rosetta.returncode, 0)
        self.assertEqual(aceptado.returncode, 0)


if __name__ == "__main__":
    unittest.main()
