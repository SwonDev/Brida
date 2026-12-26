# portabilidad: fixture sintético — dependencias, licencias y un cargo de mentira.
"""Pruebas de App/scripts/licencias.py con un proyecto mínimo inventado."""

from __future__ import annotations

import hashlib
import importlib.util
import io
import json
import os
import shutil
import sys
import tarfile
import tempfile
import unittest
import unittest.mock
import zipfile
from pathlib import Path

RAIZ = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("licencias", RAIZ / "App/scripts/licencias.py")
licencias = importlib.util.module_from_spec(spec)
sys.modules["licencias"] = licencias
spec.loader.exec_module(licencias)

FUENTES = "App/Sources/GestorModelos/Resources"
CARGO = """#!/bin/sh
case "$1" in
    tree) cat "{raiz}/arbol.txt" ;;
    metadata) cat "{raiz}/metadatos.json" ;;
esac
"""


class ProyectoMinimo(unittest.TestCase):
    def setUp(self):
        temporal = tempfile.TemporaryDirectory()
        self.addCleanup(temporal.cleanup)
        self.raiz = Path(temporal.name)
        self.escribir("LICENSE", "Licencia de Brida")
        self.escribir("App/python/interprete.json", json.dumps({"version": "3.15.3"}))
        self.escribir("NOTICE", "| Moldes | GPL-3.0-only |\n")
        self.escribir("backend/gestor_modelos/motores.json", json.dumps({"_nota": "x", "moldes": {"nombre": "Moldes", "licencia": "GPL-3.0-only"}}))
        self.escribir("backend/gestor_modelos/base_dependencias.json", json.dumps({"componentes": []}))
        self.escribir("backend/gestor_modelos/catalogo_listas_bloqueo.json", json.dumps({"conversor": {"nombre": "Listas", "licencia": "MIT"}}))
        self.escribir("App/python/licencias/LICENSE.cpython.txt", "PSF")
        self.escribir("App/Package.swift", 'dependencies: [.package(url: "https://example.org/Visor.git", exact: "1.0")]')
        self.pin("visor", "1.0")
        self.escribir(f"{FUENTES}/Fuentes/Letra.ttf", "ttf")
        self.escribir(f"{FUENTES}/Fuentes/Letra-OFL.txt", "OFL")
        self.escribir("App/licencias/avisos/Visor.txt", "MIT del visor")
        self.politica = {
            "admitidas": {"MIT": "", "Apache-2.0": "", "OFL-1.1": "", "PSF-2.0": ""},
            "excepciones_spdx": ["LLVM-exception"], "propios": [], "ruedas": {},
            "crates_propios": ["brida-puerta"], "frases_revisadas": {},
            "paquete": {"ejecutables": ["Contents/MacOS/Brida"], "site_packages": ["sitecustomize.py"],
                        "propios": ["Contents/Resources/LICENCIAS-DE-TERCEROS.txt", "Contents/Resources/sbom.cdx.json"]},
            "componentes": [
                {"nombre": "CPython", "tipo": "interprete", "version_de": "App/python/interprete.json",
                 "licencia": "PSF-2.0", "textos": ["App/python/licencias/LICENSE.cpython.txt"]},
                {"nombre": "Visor", "tipo": "swift", "version": "1.0", "licencia": "MIT",
                 "origen": "https://github.com/ejemplo/Visor", "textos": ["App/licencias/avisos/Visor.txt"],
                 "binarios": ["Contents/Frameworks/Visor.framework/Visor"]},
                {"nombre": "Letra", "tipo": "fuente", "version": "1", "licencia": "OFL-1.1",
                 "textos": [f"{FUENTES}/Fuentes/Letra-OFL.txt"], "cubre": [f"{FUENTES}/Fuentes/Letra.ttf"]},
            ],
        }
        self.crates = [("serie", "2.0", "MIT/Apache-2.0")]
        self.rueda("anyio", "1.0", "MIT")
        self.escribir("cargo", CARGO.format(raiz=self.raiz))
        (self.raiz / "cargo").chmod(0o755)
        anterior = os.environ.get("CARGO")
        os.environ["CARGO"] = str(self.raiz / "cargo")
        self.addCleanup(lambda: os.environ.update(CARGO=anterior) if anterior else os.environ.pop("CARGO"))
        self.volcar()
        self.assertEqual(self.orden("generar", "--ruedas", str(self.raiz / "ruedas")), 0)

    def escribir(self, ruta: str, texto: str):
        destino = self.raiz / ruta
        destino.parent.mkdir(parents=True, exist_ok=True)
        destino.write_text(texto, encoding="utf-8")

    def pin(self, nombre: str, version: str):
        self.escribir("App/Package.resolved", json.dumps(
            {"pins": [{"identity": nombre, "state": {"version": version, "revision": "a" * 40}}]}))

    def rueda(self, nombre: str, version: str, licencia: str, **extra: str):
        ruta = self.raiz / f"ruedas/{nombre}-{version}-py3-none-any.whl"
        ruta.parent.mkdir(exist_ok=True)
        with zipfile.ZipFile(ruta, "w") as archivo:
            info = f"{nombre}-{version}.dist-info"
            archivo.writestr(f"{info}/METADATA", f"Name: {nombre}\nVersion: {version}\nLicense-Expression: {licencia}\n\nx")
            archivo.writestr(f"{info}/licenses/LICENSE", "texto de la rueda")
            for destino, contenido in extra.items():
                archivo.writestr(destino.replace("INFO", info).replace("__", "/"), contenido)
        self.fijar(nombre, version, hashlib.sha256(ruta.read_bytes()).hexdigest())

    def fijar(self, nombre: str, version: str, huella: str):
        self.escribir("App/python/requisitos.txt", f"{nombre}=={version} \\\n    --hash=sha256:{huella}\n    # via app\n")

    def volcar(self, locales: set[str] = frozenset()):
        """Escribe la política y lo que respondería cargo."""
        self.escribir("App/licencias/declarados.json", json.dumps(self.politica))
        paquetes = [{"name": "brida-puerta", "version": "0.1.0", "source": None}]
        for nombre, version, licencia in self.crates:
            self.escribir(f"registro/{nombre}/LICENSE-MIT", f"MIT de {nombre}")
            paquetes.append({"name": nombre, "version": version, "source": None if nombre in locales else "registry", "license": licencia,
                             "repository": None, "manifest_path": str(self.raiz / f"registro/{nombre}/Cargo.toml")})
        # Un crate de otra parte del espacio de trabajo: cargo lo describe, pero el binario no lo enlaza.
        paquetes.append({"name": "ajeno", "version": "9.0", "source": "registry", "license": "GPL-3.0-only",
                         "repository": None, "manifest_path": str(self.raiz / "registro/ajeno/Cargo.toml")})
        self.escribir("metadatos.json", json.dumps({"packages": paquetes}))
        self.escribir("arbol.txt", "brida-puerta v0.1.0 (/x)\n" + "".join(f"{n} v{v} (*)\n" for n, v, _ in self.crates))

    def orden(self, *argumentos: str) -> int:
        return licencias.main(["--raiz", str(self.raiz), *argumentos])

    def defectos(self) -> str:
        return "\n".join(licencias.comprobar(self.raiz))

    def inventario(self) -> dict:
        return json.loads((self.raiz / licencias.TERCEROS).read_text(encoding="utf-8"))


class Puerta(ProyectoMinimo):
    def test_en_orden_y_solo_con_lo_que_enlaza_el_binario(self):
        self.assertEqual(self.defectos(), "")
        self.assertEqual([c["nombre"] for c in self.inventario()["componentes"]],
                         ["CPython", "Visor", "serie", "anyio", "Letra"])

    def test_crate_nuevo_sin_entrada(self):
        self.crates.append(("nuevo", "0.1", "MIT"))
        self.volcar()
        self.assertIn("dependencia sin entrada: crate nuevo 0.1", self.defectos())
        self.assertEqual(self.orden("comprobar"), 1)

    def test_licencia_incompatible_aunque_tenga_entrada(self):
        self.crates.append(("copyleft", "0.1", "GPL-3.0-only"))
        self.volcar()
        self.assertEqual(self.orden("generar", "--ruedas", str(self.raiz / "ruedas")), 1)
        self.assertEqual(self.defectos(), "copyleft 0.1: licencia no admitida: GPL-3.0-only")

    def test_paquete_de_python_actualizado_o_annadido(self):
        self.escribir("App/python/requisitos.txt", "anyio==2.0 \\\nnuevo==1.0\n")
        defectos = self.defectos()
        self.assertIn("dependencia sin entrada: python anyio 2.0", defectos)
        self.assertIn("dependencia sin entrada: python nuevo 1.0", defectos)
        self.assertIn("entrada de algo que ya no se usa: python anyio 1.0", defectos)

    def test_crate_ajeno_enlazado_desde_una_carpeta(self):
        self.crates.append(("retocado", "0.1", "GPL-3.0-only"))
        self.volcar(locales={"retocado"})
        self.assertIn("dependencia sin entrada: crate retocado 0.1", self.defectos())
        self.assertEqual(self.orden("generar", "--ruedas", str(self.raiz / "ruedas")), 1)
        self.assertEqual(self.defectos(), "retocado 0.1: licencia no admitida: GPL-3.0-only")

    def test_un_tipo_de_archivo_desconocido_necesita_entrada_en_todo_lo_que_viaja(self):
        ajenos = [f"{carpeta}/ajeno{tipo}" for carpeta in (FUENTES, "App/mcp/brida_mcp", "backend/gestor_modelos")
                  for tipo in (".woff2", ".webp", ".mlpackage", ".onnx", ".safetensors", ".js", ".css", ".pdf", ".m4a", ".ttf", "")]
        for ruta in ajenos:
            self.escribir(ruta, "x")
        self.escribir("backend/gestor_modelos/propio.py", "x = 1")
        self.escribir("backend/bin/orden", "#!/bin/sh\n")
        self.escribir("backend/gestor_modelos/pruebas/no-viaja.bin", "x")
        self.assertEqual(sorted(self.defectos().splitlines()), sorted(f"recurso sin entrada: {ruta}" for ruta in ajenos))

    def test_un_comodin_no_cruza_carpetas(self):
        self.assertTrue(licencias.coincide("a/b.png", "a/*.png"))
        self.assertFalse(licencias.coincide("a/ajeno/b.png", "a/*.png"))
        self.assertTrue(licencias.coincide("a/ajeno/b.png", "a/**"))

    def test_version_de_python_copiada_a_mano_en_el_inventario(self):
        self.fijar("anyio", "9.9.9", "f" * 64)
        inventario = self.inventario()
        next(c for c in inventario["componentes"] if c["nombre"] == "anyio")["version"] = "9.9.9"
        self.escribir(str(licencias.TERCEROS), json.dumps(inventario))
        self.assertEqual(self.defectos(), "la entrada no sale de la rueda fijada: python anyio 9.9.9")

    def test_codigo_que_dice_ser_adaptado_sin_entrada(self):
        frases = {
            "App/Sources/a.swift": "// Port nativo de Olas (Proyecto Ajeno)\nlet x = 1\n",
            "App/Sources/b.metal": "//\n//  Dibujo adaptado\n//  de ejemplo/olas\n",
            "backend/gestor_modelos/c.py": '"""Cálculo.\n\nFórmulas de ejemplo/calculo @0123abc.\n"""\n',
            "backend/rust/app/src/d.rs": "/// Ported from Waves.\n",
            "scripts/e.sh": "# Copyright (c) 2026 Otra Persona\n",
            "scripts/g.py": "# Portado de olas.cpp\n",
            "scripts/h.py": "# Código original: https://github.com/ejemplo/olas\n",
        }
        for ruta, texto in frases.items():
            self.escribir(ruta, texto)
        self.escribir("App/Sources/f.swift", '// Valor derivado de la fila.\nlet s = "adaptado de Olas"\n')
        self.escribir("scripts/i.py", "# Valor derivado de rutas.env.\n# Guía: https://github.com/ejemplo/olas\n")
        self.assertEqual([d.split("»")[0].split(": «")[0] for d in self.defectos().splitlines()],
                         [f"código adaptado sin entrada: {ruta}" for ruta in frases])

        for ruta in list(frases)[1:]:
            (self.raiz / ruta).unlink()
        self.politica["componentes"].append({"nombre": "Otra cosa", "tipo": "biblioteca", "licencia": "MIT",
                                             "textos": ["LICENSE"], "adapta": ["App/Sources/a.swift"]})
        self.volcar()
        self.assertIn("código adaptado sin entrada: App/Sources/a.swift", self.defectos())
        self.politica["componentes"][-1]["nombre"] = "Olas"
        self.volcar()
        self.assertEqual(self.orden("generar", "--ruedas", str(self.raiz / "ruedas")), 0)
        self.escribir("App/Sources/a.swift", "let x = 1\n")
        self.assertEqual(self.defectos(), "Olas: App/Sources/a.swift ya no dice adaptarlo")

    def test_lo_gpl_que_se_descarga_aparte_consta_en_el_aviso(self):
        casos = {"sin fila": "Moldes, GPL-3.0-only, en una frase suelta.\n", "con otra licencia": "| Moldes | MIT |\n",
                 "otro que se llama parecido": "| Moldeseros | GPL-3.0-only |\n"}
        for caso, aviso in casos.items():
            with self.subTest(caso):
                self.escribir("NOTICE", aviso)
                self.assertIn("NOTICE no dice cómo se usa Moldes", self.defectos())
        self.escribir("NOTICE", "| Moldes | GPL-3.0-only |\n")
        self.escribir("backend/gestor_modelos/base_dependencias.json", json.dumps({"componentes": [
            {"id": "video", "licencia": "GPL-2.0-or-later", "instalable_propia": True},
            {"id": "git", "licencia": "GPL-2.0-only", "instalable_propia": False}]}))
        self.assertEqual(self.defectos(), "NOTICE no dice cómo se usa video (GPL-2.0-or-later), que se descarga aparte")

    def test_paquete_swift_remoto_y_local(self):
        self.pin("visor", "2.0")
        self.escribir("App/Package.swift", '.package(path: "Vendor/Otro")')
        self.assertIn("paquete Swift sin entrada: visor 2.0", self.defectos())
        self.assertIn("paquete Swift local sin entrada: Vendor/Otro", self.defectos())

    def test_interprete_actualizado(self):
        self.escribir("App/python/interprete.json", json.dumps({"version": "3.16.0"}))
        self.assertIn("dependencia sin entrada: interprete CPython 3.16.0", self.defectos())

    def test_fuente_icono_y_texto_sin_declarar(self):
        self.escribir(f"{FUENTES}/Fuentes/Otra.otf", "otf")
        self.escribir(f"{FUENTES}/Iconos/ajeno.svg", "<svg/>")
        self.escribir("App/python/licencias/LICENSE.nueva.txt", "nueva")
        defectos = self.defectos()
        self.assertIn(f"recurso sin entrada: {FUENTES}/Fuentes/Otra.otf", defectos)
        self.assertIn(f"recurso sin entrada: {FUENTES}/Iconos/ajeno.svg", defectos)
        self.assertIn("texto de licencia sin componente: App/python/licencias/LICENSE.nueva.txt", defectos)

    def test_entrada_manipulada_o_sin_texto(self):
        inventario = self.inventario()
        inventario["componentes"][2]["licencia"] = "Apache-2.0"
        inventario["componentes"][3]["textos"] = []
        self.escribir(str(licencias.TERCEROS), json.dumps(inventario))
        self.assertIn("la entrada no coincide con la dependencia: crate serie 2.0", self.defectos())
        self.assertIn("anyio 1.0: sin texto de licencia", self.defectos())

    def test_licencia_de_lo_que_un_paquete_nativo_lleva_dentro(self):
        sbom = json.dumps({"components": [{"name": "dentro", "version": "1", "licenses": [{"license": {"id": "GPL-2.0"}}]}]})
        self.rueda("anyio", "1.0", "MIT", nativo_so="", **{"anyio__x.so": "", "INFO__sboms__a.json": sbom})
        self.assertEqual(self.orden("generar", "--ruedas", str(self.raiz / "ruedas")), 1)
        self.assertIn("anyio 1.0 › dentro: licencia no admitida: GPL-2.0", self.defectos())

    def test_los_avisos_de_lo_compilado_dentro_de_un_paquete(self):
        contenido = io.BytesIO()
        with tarfile.open(fileobj=contenido, mode="w:gz") as archivo:
            for nombre, texto in {"dentro-1/LICENSE-MIT": b"MIT de dentro", "dentro-1/src/LICENSE": b"no"}.items():
                miembro = tarfile.TarInfo(nombre)
                miembro.size = len(texto)
                archivo.addfile(miembro, io.BytesIO(texto))
        pieza = {"name": "dentro", "version": "1", "licenses": [{"expression": "MIT"}], "purl": "pkg:cargo/dentro@1",
                 "hashes": [{"alg": "SHA-256", "content": hashlib.sha256(contenido.getvalue()).hexdigest()}]}
        self.rueda("anyio", "1.0", "MIT", **{"anyio__x.so": "", "INFO__sboms__a.json": json.dumps({"components": [pieza]})})
        generar = ("generar", "--ruedas", str(self.raiz / "ruedas"))
        self.assertEqual(self.orden(*generar), 1)
        crates = self.raiz / "crates"
        crates.mkdir()
        (crates / "dentro-1.crate").write_bytes(contenido.getvalue())
        self.assertEqual(self.orden(*generar, "--crates", str(crates)), 0)
        texto = licencias.texto_licencias(self.inventario())
        self.assertIn("MIT de dentro", texto)

        inventario = self.inventario()
        next(c for c in inventario["componentes"] if c["nombre"] == "anyio")["incluye"][0].pop("textos")
        self.escribir(str(licencias.TERCEROS), json.dumps(inventario))
        self.assertEqual(self.defectos(), "anyio 1.0 › dentro: sin texto de licencia")
        (crates / "dentro-1.crate").write_bytes(b"otro")
        self.assertEqual(self.orden(*generar, "--crates", str(crates)), 1)


    def test_un_programa_copiado_ya_compilado_dice_lo_que_lleva_dentro(self):
        fijadas = {"componentes": [{"id": "uv", "version_fijada": "2.0", "sha256": "f" * 64}]}
        self.escribir("App/licencias/avisos/uv.txt", "MIT de uv")
        self.escribir("App/licencias/avisos/dentro.txt", "MIT de dentro")
        self.escribir("dependencias.json", json.dumps(fijadas))
        ruta = self.raiz / "crates/uv-2.0-py3-none-macosx.whl"
        ruta.parent.mkdir()
        pieza = {"name": "dentro", "version": "1", "licenses": [{"expression": "MIT"}], "purl": "pkg:cargo/dentro@1",
                 "hashes": [{"alg": "SHA-256", "content": "0" * 64}]}
        with zipfile.ZipFile(ruta, "w") as archivo:
            archivo.writestr("uv-2.0.dist-info/sboms/uv.json", json.dumps({"components": [pieza]}))
        self.politica["componentes"].append({
            "nombre": "uv", "tipo": "programa", "version_de": "dependencias.json", "licencia": "MIT",
            "textos": ["App/licencias/avisos/uv.txt"], "avisos": {"dentro": "App/licencias/avisos/dentro.txt"},
            "rueda": {"url": f"https://ejemplo.invalid/{ruta.name}", "sha256": hashlib.sha256(ruta.read_bytes()).hexdigest()}})
        self.volcar()
        self.assertIn("dependencia sin entrada: programa uv 2.0", self.defectos())
        self.assertEqual(self.orden("generar", "--ruedas", str(self.raiz / "ruedas"), "--crates", str(ruta.parent)), 0)
        self.assertIn("MIT de dentro", licencias.texto_licencias(self.inventario()))

        inventario = self.inventario()
        next(c for c in inventario["componentes"] if c["nombre"] == "uv").pop("incluye")
        self.escribir(str(licencias.TERCEROS), json.dumps(inventario))
        self.assertIn("la entrada no dice qué lleva dentro: programa uv 2.0", self.defectos())
        fijadas["componentes"][0]["version_fijada"] = "3.0"
        self.escribir("dependencias.json", json.dumps(fijadas))
        with self.assertRaisesRegex(licencias.ErrorLicencias, "la rueda de uv no es la de 3.0"):
            licencias.comprobar(self.raiz)


class Terminal(ProyectoMinimo):
    """Lo que se compila aparte, con su propio bloqueo: el motor del terminal."""

    def setUp(self):
        super().setUp()
        self.escribir("backend/terminal/versiones.env", "TERN_VERSION=1.0.4\n")
        self.escribir("backend/terminal/Cargo.lock", "bloqueo 1")
        self.escribir("App/licencias/avisos/tern.txt", "MIT de Tern")
        self.politica["componentes"].append(
            {"nombre": "Tern", "tipo": "programa", "licencia": "MIT", "origen": "https://example.org/tern",
             "bloqueo": "backend/terminal", "textos": ["App/licencias/avisos/tern.txt"]})
        self.volcar()
        for nombre in ("ajena", "sin-enlazar", "tern/lib/suya"):
            self.escribir(f"copia/{nombre}/LICENSE", f"MIT de {nombre}")
        paquetes = [{"name": Path(n).name, "version": "2.0", "license": "MIT", "repository": None,
                     "manifest_path": str(self.raiz / f"copia/{n}/Cargo.toml")} for n in ("ajena", "sin-enlazar", "tern/lib/suya")]
        self.escribir("terminal.json", json.dumps({"packages": paquetes}))
        self.escribir("terminal.txt", "ajena v2.0\nsuya v2.0 (/tern/lib/suya)\n")
        compilar = self.raiz / "backend/terminal/compilar.sh"
        compilar.write_text(f'#!/bin/sh\ncase "$2" in tree) cat "{self.raiz}/terminal.txt" ;; metadata) cat "{self.raiz}/terminal.json" ;; esac\n')
        compilar.chmod(0o755)

    def test_pone_solo_lo_ajeno_que_enlaza_y_conserva_lo_demas(self):
        antes = [c["nombre"] for c in self.inventario()["componentes"]]
        self.assertEqual(self.orden("terminal"), 0)
        componentes = {c["nombre"]: c for c in self.inventario()["componentes"]}
        self.assertEqual(set(componentes), {*antes, "Tern"})
        self.assertEqual(componentes["Tern"]["version"], "1.0.4")
        self.assertEqual([p["nombre"] for p in componentes["Tern"]["incluye"]], ["ajena"])

    def test_un_bloqueo_cambiado_delata_el_inventario_viejo(self):
        self.assertEqual(self.orden("terminal"), 0)
        self.assertEqual(self.defectos(), "")
        self.escribir("backend/terminal/Cargo.lock", "bloqueo 2")
        self.assertIn("la entrada no coincide con la dependencia: programa Tern 1.0.4", self.defectos())


class Expresiones(unittest.TestCase):
    politica = {"admitidas": {"MIT": "", "Apache-2.0": "", "Unicode-3.0": ""}, "excepciones_spdx": ["LLVM-exception"]}

    def test_alternativas_y_conjuntos(self):
        for expresion, vale in {
            "MIT": True, "GPL-3.0-only OR MIT": True, "GPL-3.0-only AND MIT": False,
            "(MIT OR GPL-3.0-only) AND Unicode-3.0": True, "Apache-2.0 WITH LLVM-exception": True,
            "Apache-2.0 WITH Otra-exception": False, "GPL-2.0-only WITH LLVM-exception": False,
        }.items():
            with self.subTest(expresion):
                self.assertIs(licencias.admitida(expresion, self.politica), vale)

    def test_mal_escritas(self):
        for expresion in ("MIT OR", "(MIT", "MIT Apache-2.0", "AND MIT", "MIT)"):
            with self.subTest(expresion), self.assertRaises(licencias.ErrorLicencias):
                licencias.admitida(expresion, self.politica)


class Paquete(ProyectoMinimo):
    def setUp(self):
        super().setUp()
        self.app = self.raiz / "Brida.app"
        recursos = "Brida.app/Contents/Resources"
        for nombre in ("LICENSE", "NOTICE"):
            self.escribir(f"{recursos}/{nombre}", "x")
        self.sitio = f"{recursos}/python/lib/python3.15/site-packages"
        ficha = f"{self.sitio}/anyio-1.0.dist-info"
        with zipfile.ZipFile(self.raiz / "ruedas/anyio-1.0-py3-none-any.whl") as archivo:
            archivo.extractall(self.raiz / self.sitio)
        self.escribir(f"{self.sitio}/anyio/__init__.py", "x")
        self.escribir(f"{self.sitio}/sitecustomize.py", "x")
        self.escribir(f"{ficha}/RECORD", "".join(f"{ruta},,\n" for ruta in (
            "anyio-1.0.dist-info/METADATA", "anyio-1.0.dist-info/RECORD", "anyio-1.0.dist-info/licenses/LICENSE",
            "anyio/__init__.py", "../../../bin/anyio")))
        self.binario("Brida.app/Contents/MacOS/Brida")
        self.escribir(f"{recursos}/Fuentes/Letra.ttf", "x")
        self.binario("Brida.app/Contents/Frameworks/Visor.framework/Visor")
        self.interprete()
        self.orden("texto", str(self.raiz / recursos / "LICENCIAS-DE-TERCEROS.txt"))
        self.orden("sbom", str(self.raiz / recursos / "sbom.cdx.json"), "--version", "1.0")

    def interprete(self):
        """El archivo fijado en la caché y, en el paquete, lo que deja `preparar.sh` a partir de él."""
        cache = self.raiz / "cache"
        cache.mkdir()
        archivo = cache / "cpython-3.15.3-1-arm64.tar.gz"
        with tarfile.open(archivo, "w:gz") as contenido:
            for nombre in ("bin/python3.15", "lib/python3.15/os.py", "lib/python3.15/tkinter/ausente.py"):
                contenido.addfile(tarfile.TarInfo(f"python/{nombre}"))
        self.escribir("App/python/interprete.json", json.dumps({
            "version": "3.15.3", "publicacion": "1", "arquitectura": "arm64",
            "sha256": hashlib.sha256(archivo.read_bytes()).hexdigest()}))
        entorno = unittest.mock.patch.dict(os.environ, {"BRIDA_CACHE_EMPAQUETADO": str(cache)})
        entorno.start()
        self.addCleanup(entorno.stop)
        python = "Brida.app/Contents/Resources/python"
        self.binario(f"{python}/bin/python3.15")
        for nombre in ("lib/python3.15/os.py", "lib/python3.15/__pycache__/os.cpython-315.pyc", "pyvenv.cfg",
                       "licencias/LICENSE.cpython.txt"):
            self.escribir(f"{python}/{nombre}", "x")

    def binario(self, ruta: str):
        (self.raiz / ruta).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy("/usr/bin/true", self.raiz / ruta)

    def test_completo(self):
        self.assertEqual(licencias.verificar_app(self.app, self.raiz), [])
        texto = (self.app / "Contents/Resources/LICENCIAS-DE-TERCEROS.txt").read_text(encoding="utf-8")
        for esperado in ("serie 2.0", "MIT OR Apache-2.0", "MIT de serie", "MIT del visor", "texto de la rueda"):
            self.assertIn(esperado, texto)
        sbom = json.loads((self.app / "Contents/Resources/sbom.cdx.json").read_text(encoding="utf-8"))
        self.assertEqual({c["purl"] for c in sbom["components"]},
                         {"pkg:generic/cpython@3.15.3", "pkg:swift/github.com/ejemplo/Visor@1.0", "pkg:cargo/serie@2.0",
                          "pkg:pypi/anyio@1.0", "pkg:generic/letra@1"})
        self.assertEqual(sbom, licencias.sbom(self.inventario(), "1.0"))

    def test_lo_que_no_estaba_en_el_inventario(self):
        self.escribir(f"{self.sitio}/colado-3.0.dist-info/METADATA", "x")
        self.escribir(f"{self.sitio}/sin_ficha/__init__.py", "x")
        self.escribir(f"{self.sitio}/anyio/vendorizado.py", "x")
        for ruta in ("Frameworks/Colado.framework/Colado", "Frameworks/suelta.dylib", "Helpers/ajeno", "MacOS/ajeno",
                     "Resources/python/lib/python3.15/lib-dynload/ajena.so"):
            self.binario(f"Brida.app/Contents/{ruta}")
        self.escribir("Brida.app/Contents/PlugIns/W.appex/Contents/Resources/Colada.ttf", "x")
        self.escribir("Brida.app/Contents/Resources/modelo.onnx", "x")
        for ruta in ("lib/python3.15/ajeno/__init__.py", "lib/python3.15/__pycache__/ajeno.cpython-315.pyc", "bin/python3-ajeno"):
            self.escribir(f"Brida.app/Contents/Resources/python/{ruta}", "x")
        (self.app / "Contents/Resources/LICENSE").unlink()
        self.assertEqual(licencias.verificar_app(self.app, self.raiz), [
            "falta LICENSE en el paquete", "paquete de Python sin entrada: colado 3.0",
            "archivo de Python sin paquete: anyio/vendorizado.py",
            "archivo de Python sin paquete: colado-3.0.dist-info/METADATA",
            "archivo de Python sin paquete: sin_ficha/__init__.py",
            "binario sin entrada: Contents/Frameworks/Colado.framework/Colado",
            "binario sin entrada: Contents/Frameworks/suelta.dylib", "binario sin entrada: Contents/Helpers/ajeno",
            "binario sin entrada: Contents/MacOS/ajeno",
            "archivo sin entrada: Contents/PlugIns/W.appex/Contents/Resources/Colada.ttf",
            "archivo sin entrada: Contents/Resources/modelo.onnx",
            *(f"archivo ajeno al intérprete: Contents/Resources/python/{ruta}" for ruta in (
                "bin/python3-ajeno", "lib/python3.15/__pycache__/ajeno.cpython-315.pyc", "lib/python3.15/ajeno/__init__.py",
                "lib/python3.15/lib-dynload/ajena.so"))])

    def test_sin_el_archivo_fijado_del_interprete_no_se_da_por_bueno(self):
        (self.raiz / "cache/cpython-3.15.3-1-arm64.tar.gz").write_bytes(b"otro")
        self.assertEqual(self.orden("verificar-app", str(self.app)), 1)

    def test_un_paquete_instalado_con_otra_licencia_o_sin_su_texto(self):
        ficha = self.raiz / self.sitio / "anyio-1.0.dist-info"
        (ficha / "METADATA").write_text("Name: anyio\nVersion: 1.0\nLicense-Expression: GPL-3.0-only\n\nx")
        (ficha / "licenses/LICENSE").write_text("otro texto")
        self.assertEqual(licencias.verificar_app(self.app, self.raiz), [
            f"anyio 1.0 no coincide con su entrada: {clave}" for clave in ("declara", "licencia", "textos")])


class CatalogosDeVerdad(unittest.TestCase):
    def test_un_catalogo_de_textos_nuevo_esta_declarado_antes_de_empaquetar(self):
        propios = licencias.leer_politica(RAIZ)["paquete"]["propios"]
        catalogos = {Path(ruta).stem for ruta in licencias.recorrer(RAIZ, licencias.VIAJAN) if ruta.endswith(".xcstrings")}
        self.assertIn("Localizable", catalogos)
        faltan = [nombre for nombre in sorted(catalogos)
                  if not any(licencias.coincide(f"Contents/Resources/es.lproj/{nombre}.strings", patron) for patron in propios)]
        self.assertEqual(faltan, [])


if __name__ == "__main__":
    unittest.main()
