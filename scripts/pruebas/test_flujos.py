"""Los flujos de GitHub solo ejecutan lo que está fijado y no pueden escribir en el repositorio."""

import re
import unittest
from pathlib import Path

RAIZ = Path(__file__).resolve().parents[2]
FLUJOS = sorted((RAIZ / ".github" / "workflows").glob("*.y*ml"))
USO = re.compile(r"^\s*(?:-\s+)?uses:\s*(\S+)(.*)$", re.M)
FIJADA = re.compile(r"[\w.-]+/[\w./-]+@[0-9a-f]{40}")


def defectos(texto: str) -> list[str]:
    malos = [f"acción sin fijar: {accion}" for accion, resto in USO.findall(texto)
             if not FIJADA.fullmatch(accion) or not re.match(r"\s+# v\d", resto)]
    if not re.search(r"^permissions:\n  contents: read\n\n", texto, re.M):
        malos.append("los permisos no son solo de lectura")
    malos += [f"permiso o disparador peligroso: {peligro}" for peligro in
              ("pull_request_target", "write-all", ": write", "secrets.", "workflow_run") if peligro in texto]
    if texto.count("actions/checkout@") != texto.count("persist-credentials: false"):
        malos.append("un checkout deja la credencial en el disco")
    malos += [f"instalación sin versión: {linea.strip()}" for linea in texto.splitlines()
              if re.search(r"cargo install|toolchain install|pip3? install|brew install|npm ", linea)
              and not re.search(r'"\$VERSION_\w+"', linea)]
    malos += [f"descarga ejecutada sin comprobar: {linea.strip()}" for linea in texto.splitlines()
              if re.search(r"curl .*\|", linea)]
    malos += [f"cargo sin --locked: {linea.strip()}" for linea in texto.splitlines()
              if re.search(r"cargo (?:build|test|clippy|install)\b", linea) and "--locked" not in linea]
    malos += [f"imagen flotante: {imagen}" for imagen in re.findall(r"runs-on:\s*(\S+)", texto) if "latest" in imagen]
    return malos


class Flujos(unittest.TestCase):
    def test_todo_va_fijado_y_sin_permisos(self):
        self.assertTrue(FLUJOS)
        for flujo in FLUJOS:
            with self.subTest(flujo=flujo.name):
                self.assertEqual(defectos(flujo.read_text(encoding="utf-8")), [])

    def test_los_guiones_que_llama_existen(self):
        """En el repositorio público faltan los que solo sirven a quien mantiene el proyecto."""
        raiz = FLUJOS[0].resolve().parents[2]
        for flujo in FLUJOS:
            texto = flujo.read_text(encoding="utf-8")
            guiones = set(re.findall(r"\b(?:App|backend|scripts)/[\w./-]+\.(?:py|sh|swift)\b", texto))
            for lista in re.findall(r"for prueba in ([\w ]+); do", texto):
                guiones |= {f"scripts/pruebas/test_{nombre}.py" for nombre in lista.split()}
            with self.subTest(flujo=flujo.name):
                self.assertEqual(sorted(g for g in guiones if not (raiz / g).is_file()), [])

    def test_cada_descuido_se_detecta(self):
        bueno = FLUJOS[0].read_text(encoding="utf-8")
        for antes, despues in (
            (re.search(r"@[0-9a-f]{40}", bueno).group(), "@v7"),
            ("contents: read", "contents: write"),
            ("pull_request:", "pull_request_target:"),
            ("persist-credentials: false", "persist-credentials: true"),
            ('cargo install cargo-deny --version "$VERSION_CARGO_DENY" --locked', "cargo install cargo-deny --locked"),
            ("cargo test --locked", "cargo test"),
            ("runs-on: xcode-27", "runs-on: macos-latest"),
        ):
            with self.subTest(despues=despues):
                self.assertIn(antes, bueno)
                self.assertNotEqual(defectos(bueno.replace(antes, despues, 1)), [])

    def test_los_guiones_que_llaman_los_flujos_existen(self):
        for flujo in FLUJOS:
            texto = flujo.read_text(encoding="utf-8")
            for ruta in set(re.findall(r"(?<![\w/$.])((?:scripts|App|backend)/[\w./-]+\.(?:sh|py))", texto)):
                self.assertTrue((RAIZ / ruta).is_file(), ruta)


if __name__ == "__main__":
    unittest.main()
