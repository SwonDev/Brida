"""`backend/terminal/al-dia.sh`: una versión nueva de Tern entra sola o dice qué se rompe, y un fallo no toca nada.

Los guiones son los de verdad. De mentira son Tern (un repositorio de cuatro archivos), Rust y las dos comprobaciones del proyecto.
"""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

RAIZ = Path(__file__).resolve().parents[2]
TERMINAL = Path("backend/terminal")
VISTA = "app/tern/src/view/surface.rs"

# Lo que hacen `rustup`, `rustc` y `cargo`, lo justo para que `compilar.sh` llegue al final. «Compila» el humo que diga el código de Tern.
RUSTUP = '#!/bin/sh\nexit 0\n'
RUSTC = '#!/bin/sh\necho "commit-hash: rusta"\n'
CARGO = '''#!/bin/sh
case "$1" in
    build)
        d="$CARGO_TARGET_DIR/aarch64-apple-darwin/release"; mkdir -p "$d"
        cp tern/lib/motor.rs "$d/libbrida_terminal.dylib"
        printf '#!/bin/sh\\n' > "$d/brida-terminal-sesion"; chmod +x "$d/brida-terminal-sesion"
        { echo '#!/bin/sh'; echo 'echo "anterior: ${3:+sí}" >&2'; grep '^exit' tern/lib/motor.rs; } > "$d/brida-terminal-humo"
        chmod +x "$d/brida-terminal-humo" ;;
    test) ! grep -q PRUEBA_ROTA tern/lib/motor.rs || { echo "test la_vista ... FAILED"; exit 101; } ;;
esac
'''


def git(carpeta: Path, *orden: str) -> str:
    return subprocess.run(["git", "-C", carpeta, *orden], check=True, capture_output=True, text=True, env=entorno()).stdout.strip()


def entorno(**mas: str) -> dict[str, str]:
    limpio = {k: v for k, v in os.environ.items() if not k.startswith(("BRIDA_", "GIT_", "CARGO_", "RUSTUP_"))}
    quien = {f"GIT_{papel}_{que}": valor for papel in ("AUTHOR", "COMMITTER") for que, valor in (("NAME", "Prueba"), ("EMAIL", "p@ejemplo.test"))}
    return limpio | quien | {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_SYSTEM": os.devnull} | mas


class AlDia(unittest.TestCase):
    def setUp(self):
        temporal = tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR"))
        self.addCleanup(temporal.cleanup)
        base = Path(temporal.name).resolve()
        self.tern, self.brida, self.cache = base / "tern", base / "brida", base / "cache"
        self.runtime = base / "rust"
        for nombre, guion in (("rustup", RUSTUP), ("rustc", RUSTC), ("cargo", CARGO)):
            self.escribir(self.runtime / "cargo/bin" / nombre, guion, 0o755)

        self.tern.mkdir()
        git(self.tern, "init", "-q")
        git(self.tern, "config", "uploadpack.allowAnySHA1InWant", "true")
        self.publicar("v1.0.0", {"rust-toolchain.toml": '[toolchain]\nchannel = "nightly-x"\n', "Cargo.lock": "# bloqueo\n",
                                 "lib/motor.rs": "uno\ndos\ntres\n", VISTA: "vista\n"})

        for rel in ("al-dia.sh", "seguir-version.sh", "compilar.sh", "seguido.txt"):
            destino = self.brida / TERMINAL / rel
            destino.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(RAIZ / TERMINAL / rel, destino)
        (self.brida / "App/scripts").mkdir(parents=True)
        shutil.copy2(RAIZ / "App/scripts/rutas-brida.sh", self.brida / "App/scripts")
        self.escribir(self.brida / "App/scripts/licencias.py", "import pathlib; pathlib.Path('licencias').write_text('al día')\n")
        self.escribir(self.brida / "scripts/ci-pasos.sh", 'grep -q "al día" licencias\n')
        self.escribir(self.brida / ".gitignore", "/builds/\n/tmp/\n")
        for pieza in ("humo", "motor", "protocolo", "sesion"):
            self.escribir(self.brida / TERMINAL / pieza / "src.rs", "// nuestro\n")
        self.escribir(self.brida / TERMINAL / "Cargo.toml", "[workspace]\n")
        self.escribir(self.brida / TERMINAL / "Cargo.lock", "# bloqueo\n")
        self.escribir(self.brida / TERMINAL / "parches/01-dos.patch",
                      "--- a/lib/motor.rs\n+++ b/lib/motor.rs\n@@ -1,3 +1,3 @@\n uno\n-dos\n+dos, de Brida\n tres\n")
        revision = git(self.tern, "rev-parse", "v1.0.0^{commit}")
        self.escribir(self.brida / TERMINAL / "versiones.env",
                      f"# fijado\nTERN_VERSION=1.0.0\nTERN_REVISION={revision}\nTERN_ARBOL={git(self.tern, 'rev-parse', 'v1.0.0^{tree}')}\n"
                      "RUST_CANAL=nightly-x\nRUST_REVISION=rusta\n")
        git(self.brida, "init", "-q", "-b", "main")
        git(self.brida, "add", "-A")
        git(self.brida, "commit", "-q", "-m", "Brida")

    def escribir(self, ruta: Path, texto: str, modo: int = 0o644) -> None:
        ruta.parent.mkdir(parents=True, exist_ok=True)
        ruta.write_text(texto, encoding="utf-8")
        ruta.chmod(modo)

    def publicar(self, etiqueta: str, cambios: dict[str, str]) -> None:
        for rel, texto in cambios.items():
            self.escribir(self.tern / rel, texto)
        git(self.tern, "add", "-A")
        git(self.tern, "commit", "-q", "-m", etiqueta)
        git(self.tern, "tag", etiqueta)

    def guion(self, nombre: str, *orden: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run([self.brida / TERMINAL / nombre, *orden], capture_output=True, text=True, timeout=120, cwd="/", env=entorno(
            BRIDA_TERN_FUENTE=str(self.tern), BRIDA_CACHE_EMPAQUETADO=str(self.cache), BRIDA_RUST_RUNTIME=str(self.runtime)))

    def al_dia(self, codigo: int) -> str:
        """Lo que dice, tras comprobar que el árbol en el que se trabaja no ha cambiado."""
        antes = git(self.brida, "rev-parse", "HEAD")
        hecho = self.guion("al-dia.sh")
        dicho = hecho.stdout + hecho.stderr
        self.assertEqual(hecho.returncode, codigo, dicho)
        self.assertEqual((git(self.brida, "rev-parse", "HEAD"), git(self.brida, "status", "--porcelain")), (antes, ""))
        self.assertEqual(len(git(self.brida, "worktree", "list").splitlines()), 1, "la copia se borra")
        self.assertFalse((self.brida / "builds/terminal-al-dia/builds").exists(), "y lo que compiló")
        return dicho

    def ramas(self) -> list[str]:
        return git(self.brida, "branch", "--format=%(refname:short)", "--list", "terminal/*").splitlines()

    def test_al_dia_no_hace_nada(self):
        # Ni las de otras piezas ni las previas son una versión de Tern.
        git(self.tern, "tag", "sdk/go/tern/v9.0.0")
        git(self.tern, "tag", "v2.0.0-rc.1")
        self.assertIn("1.0.0: al día", self.al_dia(0))
        self.assertEqual(self.ramas(), [])

    def test_una_version_que_funciona_entra_en_su_rama(self):
        self.publicar("v1.0.9", {"lib/otro.rs": "nuevo\n"})
        self.publicar("v1.0.10", {"lib/otro.rs": "más nuevo\n"})
        self.assertEqual(self.guion("compilar.sh").returncode, 0)
        self.assertIn("1.0.0 → 1.0.10: entra", self.al_dia(0))
        self.assertEqual(self.ramas(), ["terminal/tern-1.0.10"])
        rama = self.ramas()[0]
        self.assertEqual(git(self.brida, "diff", "--name-only", "main", rama).splitlines(), ["backend/terminal/versiones.env", "licencias"])
        fijado = git(self.brida, "show", f"{rama}:backend/terminal/versiones.env")
        self.assertIn(f"TERN_VERSION=1.0.10\nTERN_REVISION={git(self.tern, 'rev-parse', 'v1.0.10^{commit}')}", fijado)
        registro = (self.brida / "builds/terminal-al-dia/registro.txt").read_text(encoding="utf-8")
        self.assertIn("anterior: sí", registro, "la prueba de humo abre también una sesión de la versión de ahora")
        self.assertIn("falta fusionarla", self.al_dia(75), "lo repite hasta que alguien la fusione")
        git(self.brida, "merge", "-q", rama)
        self.assertIn("1.0.10: al día", self.al_dia(0))

    def test_un_parche_que_no_casa_se_dice_y_no_se_repite(self):
        self.publicar("v1.0.1", {"lib/motor.rs": "uno\notro dos\ntres\n"})
        dicho = self.al_dia(75)
        self.assertIn("01-dos.patch no casa con Tern 1.0.1", dicho)
        self.assertIn("no pasa: los parches de Brida", dicho)
        self.assertEqual(self.ramas(), [])
        registro = self.brida / "builds/terminal-al-dia/registro.txt"
        registro.unlink()
        self.assertIn("01-dos.patch no casa", self.al_dia(75))
        self.assertFalse(registro.exists(), "no lo prueba otra vez")
        self.publicar("v1.0.2", {"lib/motor.rs": "uno\ndos\ntres\n"})
        self.assertIn("1.0.2: entra", self.al_dia(0))

    def test_lo_que_no_pasa_el_humo_o_las_pruebas_no_entra(self):
        self.publicar("v1.0.1", {"lib/motor.rs": "uno\ndos\ntres\nexit 1\n"})
        dicho = self.al_dia(75)
        self.assertIn("no pasa: compilar y la prueba de humo", dicho)
        self.assertEqual([c.name for c in self.cache.glob("terminal-*")], [], "lo que no pasa no se guarda")
        self.publicar("v1.0.2", {"lib/motor.rs": "uno\ndos\ntres\n// PRUEBA_ROTA\n"})
        self.assertIn("test la_vista ... FAILED", self.al_dia(75))
        self.assertEqual(self.ramas(), [])

    def test_si_cambia_lo_que_imitamos_hay_que_leerlo(self):
        self.publicar("v1.0.1", {VISTA: "vista nueva\n"})
        dicho = self.al_dia(75)
        self.assertIn("funciona y está en la rama terminal/tern-1.0.1", dicho)
        diferencia = (self.brida / "builds/terminal-al-dia/seguido-1.0.1.diff").read_text(encoding="utf-8")
        self.assertIn("+vista nueva", diferencia)
        self.assertEqual(self.ramas(), ["terminal/tern-1.0.1"])
        self.assertEqual(self.al_dia(75), dicho.splitlines()[-1] + "\n", "la segunda vez también pide que se lea, sin volver a probarla")

    def test_con_cambios_sin_confirmar_espera(self):
        self.publicar("v1.0.1", {"lib/otro.rs": "nuevo\n"})
        (self.brida / TERMINAL / "motor/src.rs").write_text("// a medias\n", encoding="utf-8")
        hecho = self.guion("al-dia.sh")
        self.assertEqual((hecho.returncode, self.ramas()), (75, []))
        self.assertIn("sin confirmar", hecho.stderr)

    def test_sin_red_no_dice_que_esta_al_dia(self):
        shutil.rmtree(self.tern)
        self.assertIn("no se puede preguntar", self.al_dia(75))


if __name__ == "__main__":
    unittest.main()
