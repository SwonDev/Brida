"""Pruebas focales del comando de generación de SBOM."""

from __future__ import annotations

import json
import importlib.util
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


BORRADOR = Path(__file__).resolve().parents[2]
COMANDO = Path(os.environ.get("SBOM_SCRIPT", BORRADOR / "scripts" / "sbom.sh")).resolve()
PRUEBAS = Path(os.environ["GESTOR_PRUEBA"]).resolve()


class PruebasSBOM(unittest.TestCase):
    def setUp(self) -> None:
        self.raiz = Path(tempfile.mkdtemp(prefix="repo-", dir=PRUEBAS))
        self.tmp = self.raiz / "tmp"
        self.tmp.mkdir()
        self.home = Path(tempfile.mkdtemp(prefix="home-", dir=PRUEBAS))
        self.tmp_sistema = Path(tempfile.mkdtemp(prefix="tmp-", dir=PRUEBAS))

    def tearDown(self) -> None:
        shutil.rmtree(self.raiz, ignore_errors=True)
        shutil.rmtree(self.home, ignore_errors=True)
        shutil.rmtree(self.tmp_sistema, ignore_errors=True)

    def entorno(self, path: str | None = None) -> dict[str, str]:
        return {
            "PATH": path or os.environ["PATH"],
            "HOME": str(self.home),
            "TMPDIR": str(self.tmp_sistema),
            "BRIDA_TMP": str(self.tmp / "brida"),
            "GESTOR_PRUEBA": str(PRUEBAS),
            "PYTHONDONTWRITEBYTECODE": "1",
            "SYFT_CHECK_FOR_APP_UPDATE": "false",
            "LANG": "C.UTF-8",
        }

    def prepara_repositorio(self) -> None:
        (self.raiz / "scripts").mkdir()
        log_ci_a = self.tmp / "ci-suministro-a.log"
        (self.raiz / "scripts" / "ci-suministro-a.sh").write_text(
            "#!/bin/sh\n"
            "[ \"${CARGO_NET_OFFLINE:-}\" = true ] || exit 91\n"
            f"printf '%s\\n' \"$*\" \"$CARGO_NET_OFFLINE\" \"$CARGO_TARGET_DIR\" \"$HOME\" > {str(log_ci_a)!r}\n",
            encoding="utf-8",
        )
        crate = self.raiz / "backend" / "rust" / "brida-suministro"
        crate.mkdir(parents=True)
        (crate / "Cargo.toml").write_text("[package]\nname = \"brida-suministro\"\n", encoding="utf-8")
        notice = self.raiz / "datos" / "suministro"
        notice.mkdir(parents=True)
        (notice / "NOTICE.runtimes.json").write_text("{}\n", encoding="utf-8")
        (self.raiz / "pyproject.toml").write_text("[project]\nname='fixture'\n", encoding="utf-8")
        (self.raiz / "uv.lock").write_text("version = 1\n", encoding="utf-8")
        app = self.raiz / "App"
        app.mkdir()
        (app / "Package.resolved").write_text("{}\n", encoding="utf-8")

    def syft_falso(
        self,
        salida: dict[str, object] | None = None,
        version: str = "1.58.0",
        codigo_scan: int = 0,
    ) -> Path:
        binarios = self.raiz / "bin"
        binarios.mkdir(exist_ok=True)
        registro = self.tmp / "syft-falso.jsonl"
        carga = json.dumps(salida or {
            "bomFormat": "CycloneDX",
            "specVersion": "1.5",
            "metadata": {"component": {"name": "Brida"}},
            "components": [
                {
                    "name": "componente-con-licencia",
                    "version": "1.0.0",
                    "purl": "pkg:generic/componente-con-licencia@1.0.0",
                    "licenses": [{"license": {"id": "MIT"}}],
                },
                {
                    "name": "componente-sin-licencia",
                    "version": "2.0.0",
                    "purl": "pkg:generic/componente-sin-licencia@2.0.0",
                    "licenses": [{"license": {"name": "NOASSERTION"}}],
                },
            ],
        })
        codigo = f'''#!/usr/bin/env python3
import json
import sys
from pathlib import Path
REGISTRO = Path({str(registro)!r})
SALIDA = json.loads({carga!r})
VERSION = {version!r}
CODIGO_SCAN = {codigo_scan!r}
argumentos = sys.argv[1:]
with REGISTRO.open("a", encoding="utf-8") as archivo:
    indice_config = argumentos.index("-c") + 1
    configuracion = Path(argumentos[indice_config]).read_text(encoding="utf-8")
    archivo.write(json.dumps({{
        "argumentos": argumentos,
        "configuracion": configuracion,
        "home": __import__("os").environ.get("HOME"),
        "actualizaciones": __import__("os").environ.get("SYFT_CHECK_FOR_APP_UPDATE"),
    }}) + "\\n")
if "version" in argumentos:
    print("Application: syft\\nVersion: " + VERSION)
    raise SystemExit(0)
if "scan" in argumentos:
    if CODIGO_SCAN:
        raise SystemExit(CODIGO_SCAN)
    indice = argumentos.index("-o")
    destino = argumentos[indice + 1].split("=", 1)[1]
    Path(destino).write_text(json.dumps(SALIDA), encoding="utf-8")
    raise SystemExit(0)
raise SystemExit(64)
'''
        ejecutable = binarios / "syft"
        ejecutable.write_text(codigo, encoding="utf-8")
        ejecutable.chmod(0o755)
        return binarios

    @staticmethod
    def uv_lock(nombre: str) -> str:
        return (
            'version = 1\nrevision = 1\nrequires-python = ">=3.12"\n\n'
            f'[[package]]\nname = "{nombre}"\nversion = "1.0.0"\n'
            'source = { registry = "https://pypi.org/simple" }\n'
        )

    def ejecuta(self, *args: str, path: str | None = None) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["/bin/bash", str(COMANDO), "--raiz", str(self.raiz), *args],
            cwd=self.raiz,
            env=self.entorno(path),
            check=False,
            capture_output=True,
            text=True,
            timeout=30,
        )

    def test_perfil_sin_red_bloquea_conexiones(self) -> None:
        especificacion = importlib.util.spec_from_file_location("sbom_prueba", BORRADOR / "scripts" / "sbom.py")
        self.assertIsNotNone(especificacion and especificacion.loader)
        sbom = importlib.util.module_from_spec(especificacion)
        especificacion.loader.exec_module(sbom)
        sandbox = shutil.which("sandbox-exec", path=os.environ["PATH"])
        self.assertIsNotNone(sandbox, "la prueba necesita sandbox-exec")
        with socket.socket() as servidor:
            servidor.bind(("127.0.0.1", 0))
            servidor.listen(1)
            puerto = servidor.getsockname()[1]
            codigo = f"import socket; socket.create_connection(('127.0.0.1', {puerto}), timeout=3)"
            proceso = subprocess.run(
                [str(sandbox), "-p", sbom.PERFIL_SIN_RED, sys.executable, "-c", codigo],
                env=self.entorno(),
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
        self.assertNotEqual(proceso.returncode, 0, "el perfil sin red permitió conectar con loopback")

    def test_informa_cuando_falta_dependencia_de_ci_a(self) -> None:
        resultado = self.ejecuta()
        self.assertNotEqual(resultado.returncode, 0)
        self.assertIn("CI-SUMINISTRO-A", resultado.stderr)
        self.assertFalse((self.raiz / "builds" / "sbom" / "sbom.json").exists())

    def test_rechaza_destino_fuera_del_repositorio_y_enlace_que_escapa(self) -> None:
        self.prepara_repositorio()
        fuera = PRUEBAS / "fuera.json"
        resultado = self.ejecuta("--salida", str(fuera))
        self.assertNotEqual(resultado.returncode, 0)
        self.assertIn("dentro del repositorio", resultado.stderr)
        self.assertFalse(fuera.exists())

        enlace = self.raiz / "tmp" / "escape.json"
        enlace.symlink_to(fuera)
        resultado_enlace = self.ejecuta("--salida", str(enlace))
        self.assertNotEqual(resultado_enlace.returncode, 0)
        self.assertIn("dentro del repositorio", resultado_enlace.stderr)

    def test_genera_cyclonedx_resumen_y_avisos_sin_licencia(self) -> None:
        self.prepara_repositorio()
        binarios = self.syft_falso()
        salida = self.raiz / "tmp" / "sbom.json"
        resultado = self.ejecuta("--salida", str(salida), path=f"{binarios}:{os.environ['PATH']}")
        self.assertEqual(resultado.returncode, 0, resultado.stderr)
        sbom = json.loads(salida.read_text(encoding="utf-8"))
        self.assertEqual(sbom["specVersion"], "1.5")
        resumen = salida.with_name("sbom-resumen.txt").read_text(encoding="utf-8")
        tabla = salida.with_name("sbom-licencias.tsv").read_text(encoding="utf-8")
        self.assertIn("NOASSERTION", resumen)
        self.assertIn("NOASSERTION", tabla)
        self.assertIn("no constituyen dictamen legal", resumen.lower())
        self.assertIn("Syft utilizado: 1.58.0", resumen)
        self.assertNotIn("/Users/", resumen + tabla + salida.read_text(encoding="utf-8"))
        log_ci_a = (self.tmp / "ci-suministro-a.log").read_text(encoding="utf-8").splitlines()
        self.assertEqual(log_ci_a[0], f"verificar --root {self.raiz}")
        self.assertEqual(log_ci_a[1], "true")
        self.assertIn("/tmp/sbom/generacion-", log_ci_a[2])
        self.assertTrue(log_ci_a[3].endswith("/home"))
        registros = [json.loads(line) for line in (self.tmp / "syft-falso.jsonl").read_text().splitlines()]
        etapas = ["version" if "version" in registro["argumentos"] else "scan" for registro in registros]
        self.assertEqual(["version", "scan"], etapas)
        for registro in registros:
            self.assertIn("-c", registro["argumentos"])
            texto = registro["configuracion"]
            self.assertIn("check-for-app-update: false", texto)
            self.assertIn("enrich: []", texto)
            for carpeta in (
                "builds", "tmp", "almacen-bases", ".commandcode", ".impeccable", ".git",
                "node_modules", "__pycache__", ".venv", ".build",
            ):
                self.assertIn(f'"**/{carpeta}/**"', texto)
            self.assertTrue(registro["home"].endswith("/home"))
            self.assertIn("/tmp/sbom/generacion-", registro["home"])
            self.assertEqual(registro["actualizaciones"], "false")

    def test_rechaza_enlace_simbolico_en_salida_companera(self) -> None:
        self.prepara_repositorio()
        destino_real = self.tmp / "destino-real.txt"
        destino_real.write_text("contenido original\n", encoding="utf-8")
        (self.tmp / "sbom-resumen.txt").symlink_to(destino_real)
        binarios = self.syft_falso()
        salida = self.tmp / "sbom.json"
        resultado = self.ejecuta("--salida", str(salida), path=f"{binarios}:{os.environ['PATH']}")
        self.assertNotEqual(resultado.returncode, 0)
        self.assertIn("enlaces simbólicos", resultado.stderr)
        self.assertEqual(destino_real.read_text(encoding="utf-8"), "contenido original\n")

    def test_rechaza_salida_sobre_notice_canonica(self) -> None:
        self.prepara_repositorio()
        notice = self.raiz / "datos" / "suministro" / "NOTICE.runtimes.json"
        contenido_original = '{"estado":"intacto"}\n'
        notice.write_text(contenido_original, encoding="utf-8")
        binarios = self.syft_falso()
        resultado = self.ejecuta(
            "--salida", str(notice), path=f"{binarios}:{os.environ['PATH']}"
        )
        self.assertNotEqual(resultado.returncode, 0)
        self.assertIn("solo puede escribir en builds/ o tmp/", resultado.stderr)
        self.assertEqual(notice.read_text(encoding="utf-8"), contenido_original)

    def test_acepta_version_minima_y_posteriores_y_anota_resumen(self) -> None:
        self.prepara_repositorio()
        salida = self.raiz / "tmp" / "sbom.json"
        for version in ("1.58.0", "1.59.3"):
            with self.subTest(version=version):
                binarios = self.syft_falso(version=version)
                resultado = self.ejecuta(
                    "--salida", str(salida), path=f"{binarios}:{os.environ['PATH']}"
                )
                self.assertEqual(resultado.returncode, 0, resultado.stderr)
                resumen = salida.with_name("sbom-resumen.txt").read_text(encoding="utf-8")
                self.assertIn(f"Syft utilizado: {version}", resumen)

    def test_version_syft_distinta_y_fallo_de_generacion_conservan_salidas(self) -> None:
        self.prepara_repositorio()
        salida = self.raiz / "tmp" / "sbom.json"
        previas = {
            salida: "SBOM anterior\n",
            salida.with_name("sbom-resumen.txt"): "Resumen anterior\n",
            salida.with_name("sbom-licencias.tsv"): "Tabla anterior\n",
        }
        for ruta, contenido in previas.items():
            ruta.write_text(contenido, encoding="utf-8")

        for incompatible in ("1.57.2", "2.0.0"):
            binarios_version = self.syft_falso(version=incompatible)
            version = self.ejecuta(
                "--salida", str(salida), path=f"{binarios_version}:{os.environ['PATH']}"
            )
            self.assertNotEqual(version.returncode, 0)
            self.assertIn("se requiere Syft >= 1.58.0 y < 2.0.0", version.stderr)
            self.assertIn(f"versión encontrada: {incompatible}", version.stderr)
            for ruta, contenido in previas.items():
                self.assertEqual(ruta.read_text(encoding="utf-8"), contenido)

        binarios_fallo = self.syft_falso(codigo_scan=17)
        fallo = self.ejecuta("--salida", str(salida), path=f"{binarios_fallo}:{os.environ['PATH']}")
        self.assertNotEqual(fallo.returncode, 0)
        self.assertIn("scan terminó con código 17", fallo.stderr)
        for ruta, contenido in previas.items():
            self.assertEqual(ruta.read_text(encoding="utf-8"), contenido)
        self.assertEqual(list(salida.parent.glob(".*.tmp")), [])

    def test_falla_sin_syft_y_no_intenta_instalarlo(self) -> None:
        self.prepara_repositorio()
        salida = self.raiz / "tmp" / "sbom.json"
        ruta_sin_syft = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        resultado = self.ejecuta("--salida", str(salida), path=ruta_sin_syft)
        self.assertNotEqual(resultado.returncode, 0)
        self.assertIn("Syft no está instalado", resultado.stderr)
        self.assertIn("No se instala automáticamente", resultado.stderr)
        self.assertIn("Syft >= 1.58.0 y < 2.0.0", resultado.stderr)
        self.assertFalse(salida.exists())

    def test_fallo_del_verificador_ci_a_conserva_salidas_previas(self) -> None:
        self.prepara_repositorio()
        (self.raiz / "scripts" / "ci-suministro-a.sh").write_text("#!/bin/sh\nexit 29\n", encoding="utf-8")
        salida = self.raiz / "tmp" / "sbom.json"
        previas = {
            salida: "SBOM anterior\n",
            salida.with_name("sbom-resumen.txt"): "Resumen anterior\n",
            salida.with_name("sbom-licencias.tsv"): "Tabla anterior\n",
        }
        for ruta, contenido in previas.items():
            ruta.write_text(contenido, encoding="utf-8")
        binarios = self.syft_falso()
        resultado = self.ejecuta("--salida", str(salida), path=f"{binarios}:{os.environ['PATH']}")
        self.assertNotEqual(resultado.returncode, 0)
        self.assertIn("CI-SUMINISTRO-A terminó con código 29", resultado.stderr)
        for ruta, contenido in previas.items():
            self.assertEqual(ruta.read_text(encoding="utf-8"), contenido)
        registros = [json.loads(line) for line in (self.tmp / "syft-falso.jsonl").read_text().splitlines()]
        self.assertEqual(len(registros), 1)
        self.assertIn("version", registros[0]["argumentos"])

    def test_fallo_a_mitad_de_publicacion_restaura_las_tres_salidas(self) -> None:
        especificacion = importlib.util.spec_from_file_location("sbom_prueba", BORRADOR / "scripts" / "sbom.py")
        self.assertIsNotNone(especificacion and especificacion.loader)
        sbom = importlib.util.module_from_spec(especificacion)
        especificacion.loader.exec_module(sbom)
        destinos = [self.tmp / nombre for nombre in ("sbom.json", "sbom-resumen.txt", "sbom-licencias.tsv")]
        anteriores = ["SBOM anterior\n", "Resumen anterior\n", "Tabla anterior\n"]
        for ruta, contenido in zip(destinos, anteriores, strict=True):
            ruta.write_text(contenido, encoding="utf-8")

        reemplazo_real = os.replace
        llamadas = 0

        def reemplazo_con_fallo(origen: str | os.PathLike[str], destino: str | os.PathLike[str]) -> None:
            nonlocal llamadas
            llamadas += 1
            if llamadas == 2:
                raise OSError("fallo simulado en el segundo reemplazo")
            reemplazo_real(origen, destino)

        with mock.patch.object(sbom.os, "replace", side_effect=reemplazo_con_fallo):
            with self.assertRaisesRegex(sbom.ErrorSBOM, "se restauraron las salidas anteriores"):
                nuevos = ("SBOM nuevo\n", "Resumen nuevo\n", "Tabla nueva\n")
                sbom.confirmar_salidas(dict(zip(destinos, nuevos, strict=True)))

        self.assertEqual([ruta.read_text(encoding="utf-8") for ruta in destinos], anteriores)
        self.assertEqual(list(self.tmp.glob(".*.tmp")), [])
        self.assertEqual(list(self.tmp.glob(".*.bak")), [])

    def test_si_la_restauracion_falla_conserva_el_respaldo_recuperable(self) -> None:
        especificacion = importlib.util.spec_from_file_location("sbom_prueba", BORRADOR / "scripts" / "sbom.py")
        self.assertIsNotNone(especificacion and especificacion.loader)
        sbom = importlib.util.module_from_spec(especificacion)
        especificacion.loader.exec_module(sbom)
        destinos = [self.tmp / nombre for nombre in ("sbom.json", "sbom-resumen.txt", "sbom-licencias.tsv")]
        anteriores = ["SBOM anterior\n", "Resumen anterior\n", "Tabla anterior\n"]
        for ruta, contenido in zip(destinos, anteriores, strict=True):
            ruta.write_text(contenido, encoding="utf-8")

        reemplazo_real = os.replace
        llamadas = 0

        def reemplazo_con_dos_fallos(origen: str | os.PathLike[str], destino: str | os.PathLike[str]) -> None:
            nonlocal llamadas
            llamadas += 1
            if llamadas in (2, 3):
                raise OSError("fallo simulado al publicar y restaurar")
            reemplazo_real(origen, destino)

        with mock.patch.object(sbom.os, "replace", side_effect=reemplazo_con_dos_fallos):
            with self.assertRaisesRegex(sbom.ErrorSBOM, "respaldos conservados"):
                nuevos = ("SBOM nuevo\n", "Resumen nuevo\n", "Tabla nueva\n")
                sbom.confirmar_salidas(dict(zip(destinos, nuevos, strict=True)))

        respaldos = list(self.tmp.glob(".sbom.json.*.bak"))
        self.assertEqual(len(respaldos), 1)
        self.assertEqual(respaldos[0].read_text(encoding="utf-8"), anteriores[0])
        self.assertEqual(destinos[1].read_text(encoding="utf-8"), anteriores[1])
        self.assertEqual(destinos[2].read_text(encoding="utf-8"), anteriores[2])

    def test_rechaza_rutas_de_usuario_en_nombre_ubicacion_y_metadata(self) -> None:
        self.prepara_repositorio()
        salida = {
            "bomFormat": "CycloneDX",
            "specVersion": "1.5",
            "metadata": {
                "component": {"name": "Brida"},
                "tools": {"components": [{"name": "$HOME/.cache/syft"}]},
            },
            "components": [
                {
                    "name": "/Users/usuario-prueba/paquete",
                    "version": "1.0.0",
                    "evidence": {"occurrences": [{"location": str(self.home / "src" / "paquete")}]},
                    "properties": [{"name": "ruta.expandida", "value": "~/proyecto"}],
                }
            ],
        }
        binarios = self.syft_falso(salida=salida)
        destino = self.raiz / "tmp" / "sbom.json"
        anteriores = {
            destino: "SBOM anterior\n",
            destino.with_name("sbom-resumen.txt"): "Resumen anterior\n",
            destino.with_name("sbom-licencias.tsv"): "Tabla anterior\n",
        }
        for ruta, contenido in anteriores.items():
            ruta.write_text(contenido, encoding="utf-8")
        resultado = self.ejecuta("--salida", str(destino), path=f"{binarios}:{os.environ['PATH']}")
        self.assertNotEqual(resultado.returncode, 0)
        self.assertIn("contiene una ruta de usuario", resultado.stderr)
        for ruta, contenido in anteriores.items():
            self.assertEqual(ruta.read_text(encoding="utf-8"), contenido)

    def test_syft_excluye_senales_en_todas_las_carpetas_a_cualquier_profundidad(self) -> None:
        self.prepara_repositorio()
        (self.raiz / "uv.lock").write_text(self.uv_lock("fixture-visible"), encoding="utf-8")
        (self.raiz / "App" / "Package.resolved").write_text(
            json.dumps({
                "pins": [{
                    "identity": "fixture-swift",
                    "kind": "remoteSourceControl",
                    "location": "https://example.invalid/fixture-swift.git",
                    "state": {"revision": "a" * 40, "version": "1.0.0"},
                }],
                "version": 3,
            }),
            encoding="utf-8",
        )
        excluidas = (
            "builds", "tmp", "almacen-bases", ".commandcode", ".impeccable", ".git",
            "node_modules", "__pycache__", ".venv", ".build",
        )
        esperados = []
        for carpeta in excluidas:
            nombre = "centinela-" + carpeta.replace(".", "punto-").replace("_", "-")
            lock = self.raiz / "nivel-a" / carpeta / "nivel-b" / "uv.lock"
            lock.parent.mkdir(parents=True)
            lock.write_text(self.uv_lock(nombre), encoding="utf-8")
            if carpeta == "__pycache__":
                (lock.parent / "package.json").write_text(
                    json.dumps({"name": nombre, "version": "1.0.0"}), encoding="utf-8"
                )
            esperados.append(nombre)

        syft = shutil.which("syft", path=os.environ["PATH"])
        sandbox = shutil.which("sandbox-exec", path=os.environ["PATH"])
        self.assertIsNotNone(syft, "la prueba necesita el Syft fijado, no instala herramientas")
        self.assertIsNotNone(sandbox, "la prueba necesita sandbox-exec para bloquear la red")
        base = self.tmp / "base-sin-exclusiones.json"
        configuracion_base = self.tmp / "base-sin-exclusiones.yaml"
        configuracion_base.write_text("check-for-app-update: false\nenrich: []\nexclude: []\n", encoding="utf-8")
        proceso_base = subprocess.run(
            [
                sandbox, "-p", "(version 1)(deny network-outbound)(deny network-inbound)(allow default)",
                syft, "-c", str(configuracion_base), "scan", f"dir:{self.raiz}", "--base-path", str(self.raiz),
                "--source-name", "Fixture", "-o", f"cyclonedx-json@1.5={base}",
            ],
            cwd=self.raiz,
            env=self.entorno(),
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )
        self.assertEqual(proceso_base.returncode, 0, proceso_base.stderr)
        nombres_base = {
            componente.get("name")
            for componente in json.loads(base.read_text(encoding="utf-8")).get("components", [])
        }
        self.assertIn("fixture-visible", nombres_base)
        self.assertIn("fixture-swift", nombres_base, f"Package.resolved no apareció: {sorted(nombres_base)}")
        presentes_en_base = set(esperados) & nombres_base
        por_defecto_omitidos = set(esperados) - presentes_en_base
        self.assertEqual(por_defecto_omitidos, {"centinela---pycache--"})

        salida = self.raiz / "tmp" / "generado.json"
        resultado = self.ejecuta("--salida", str(salida))
        self.assertEqual(resultado.returncode, 0, resultado.stderr)
        bom = json.loads(salida.read_text(encoding="utf-8"))
        nombres = {componente.get("name") for componente in bom.get("components", [])}
        self.assertIn("fixture-visible", nombres)
        self.assertIn("fixture-swift", nombres)
        for centinela in esperados:
            self.assertNotIn(centinela, nombres)
        self.assertTrue(presentes_en_base, "los centinelas detectables deben ser visibles sin exclusiones")


if __name__ == "__main__":
    unittest.main()
