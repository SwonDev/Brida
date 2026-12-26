"""En un Mac sin las herramientas de Apple no hay git: el código de un motor llega como archivo y se comprueba igual."""
from __future__ import annotations

import io
import os
import re
import shutil
import subprocess
import tarfile
import tempfile
import unittest
from unittest import mock

from gestor_modelos import cliente_github, generar, instalar_motor, motores, nodos, rutas, util
from gestor_modelos.pruebas import _parches_motores as parches_motores

COMMIT = "c" * 40


def _archivo(ficheros: dict[str, tuple[str, str]]) -> bytes:
    """El tar.gz que sirve GitHub: todo dentro de una carpeta. `{ruta: (tipo, contenido)}`."""
    salida = io.BytesIO()
    with tarfile.open(fileobj=salida, mode="w:gz") as t:
        for ruta, (tipo, contenido) in ficheros.items():
            m = tarfile.TarInfo(f"motor-{COMMIT}/{ruta}")
            m.mode = 0o775 if tipo == "ejecutable" else 0o664
            if tipo == "enlace":
                m.type, m.linkname = tarfile.SYMTYPE, contenido
                t.addfile(m)
            else:
                m.size = len(contenido.encode())
                t.addfile(m, io.BytesIO(contenido.encode()))
    return salida.getvalue()


# «a.txt», «a/» y «a0»: git ordena una carpeta como si su nombre acabara en «/».
FICHEROS = {"a.txt": ("archivo", "uno\n"), "a/b.py": ("archivo", "print('año')\n"), "a0": ("archivo", ""),
            "setup.sh": ("ejecutable", "#!/bin/sh\n"), "enlace": ("enlace", "a/b.py")}


class CodigoSinGit(unittest.TestCase):
    def setUp(self):
        self.raiz = self.enterContext(tempfile.TemporaryDirectory(prefix="sin-git-", dir=os.environ["GESTOR_PRUEBA"]))
        self.codigo = os.path.join(self.raiz, "motor")
        self.enterContext(mock.patch.object(rutas, "herramientas_desarrollo", return_value=False))
        self.servido = _archivo(FICHEROS)
        self.enterContext(parches_motores.parchear(motores, "_descargar", self.descargar))

    def descargar(self, url, destino, sha256, tam):
        self.assertEqual((url, sha256, tam),
                         (f"https://codeload.github.com/o/motor/tar.gz/{COMMIT}", None, motores.TOPE_CODIGO))
        with open(destino, "wb") as f:
            f.write(self.servido)

    def arbol_segun_git(self) -> str:
        copia = os.path.join(self.raiz, "con-git")
        with tarfile.open(fileobj=io.BytesIO(self.servido)) as t:
            t.extractall(copia, filter="data")
        copia = os.path.join(copia, os.listdir(copia)[0])
        for orden in (["init", "-q"], ["add", "-A"]):
            subprocess.run(["git", "-C", copia, *orden], check=True, capture_output=True)
        return subprocess.run(["git", "-C", copia, "write-tree"], check=True, capture_output=True, text=True).stdout.strip()

    @unittest.skipUnless(shutil.which("git"), "compara con git")
    def test_calcula_el_mismo_arbol_que_git(self):
        arbol = self.arbol_segun_git()
        motores.descargar_codigo("o/motor", COMMIT, self.codigo, arbol)
        os.makedirs(os.path.join(self.codigo, "vacia"))   # git no guarda carpetas vacías
        self.assertEqual(motores._arbol_git(self.codigo).hex(), arbol)
        self.assertEqual(sorted(os.listdir(self.raiz)), ["con-git", "motor"])

    def test_un_archivo_cambiado_no_se_instala(self):
        motores.descargar_codigo("o/motor", COMMIT, self.codigo, self._arbol())
        for cambio in ({"a.txt": ("archivo", "dos\n")}, {"a.txt": ("ejecutable", "uno\n")}, {"nuevo": ("archivo", "")}):
            self.servido = _archivo({**FICHEROS, **cambio})
            with self.assertRaisesRegex(motores.SinMotor, "no es el del commit"):
                motores.descargar_codigo("o/motor", COMMIT, self.codigo + "-2", self._arbol(FICHEROS))
        self.assertEqual(os.listdir(self.raiz), ["motor"])   # ni el archivo ni lo extraído se quedan

    def _arbol(self, ficheros=None) -> str:
        with tempfile.TemporaryDirectory(dir=os.environ["GESTOR_PRUEBA"]) as d:
            with tarfile.open(fileobj=io.BytesIO(_archivo(ficheros or FICHEROS))) as t:
                t.extractall(d, filter="data")
            return motores._arbol_git(os.path.join(d, os.listdir(d)[0])).hex()

    def test_una_etiqueta_pregunta_el_arbol_a_github_y_un_commit_fijado_lo_trae_del_registro(self):
        base = {"nombre": "Motor", "origen": {"repo": "o/motor", "tipo": "github-tag"}}
        info = {"version": "v1.0", "commit": COMMIT}
        respuesta = {"sha": COMMIT, "tree": {"sha": self._arbol()}}
        with parches_motores.parchear(motores, "_get_json", return_value=respuesta) as api:
            motores._traer_codigo(base, base["origen"], info, self.codigo)
            api.assert_called_once_with(f"https://api.github.com/repos/o/motor/git/commits/{COMMIT}")
            shutil.rmtree(self.codigo)
            fijado = {**base["origen"], "tipo": "github-commit", "arbol": self._arbol()}
            motores._traer_codigo(base, fijado, info, self.codigo)
            api.assert_called_once()
            with self.assertRaisesRegex(motores.SinMotor, "no se pudo comprobar"):
                motores._traer_codigo(base, {**fijado, "arbol": ""}, info, self.codigo + "-2")
            api.return_value = {**respuesta, "sha": "d" * 40}
            with self.assertRaisesRegex(motores.SinMotor, "no se pudo comprobar"):
                motores._traer_codigo(base, base["origen"], info, self.codigo + "-2")

    def test_con_git_se_pide_la_etiqueta_como_se_llama_en_su_repositorio(self):
        """Un repositorio con varios paquetes las publica con prefijo, y la versión que ve la persona no lo lleva."""
        def correr(orden, **_opciones):
            if "clone" in orden:
                pedidas.append(orden[orden.index("--branch") + 1])
            return COMMIT + "\n"
        for origen, version, etiqueta in (({"prefijo_etiqueta": "haru-speech-mlx-"}, "v0.2.1", "haru-speech-mlx-v0.2.1"),
                                          ({"prefijo_etiqueta": "voz-"}, "1.0", "voz-1.0"), ({}, "v0.50.0", "v0.50.0")):
            pedidas = []
            motor = {"nombre": "Motor", "origen": {"repo": "o/motor", "tipo": "github-tag", **origen}}
            with self.subTest(etiqueta), parches_motores.parchear(motores, "_correr", correr), \
                    parches_motores.parchear(motores.rutas, "herramientas_desarrollo", lambda: True):
                self.assertEqual(motores._version_de_etiqueta(motor["origen"], etiqueta), version)
                motores._traer_codigo(motor, motor["origen"], {"version": version, "commit": COMMIT}, self.codigo)
                self.assertEqual(pedidas, [etiqueta])

    def test_todo_commit_fijado_instalable_trae_su_arbol(self):
        faltan = [i for i, m in motores.registro().items() if m.get("gestion") == "registro"
                  and (m.get("origen") or {}).get("tipo") == "github-commit"
                  and not (m.get("requiere") or {}).get("herramientas_apple")
                  and not re.fullmatch(r"[0-9a-f]{40}", str(m["origen"].get("arbol")))]
        self.assertEqual(faltan, [])

    def test_un_motor_que_se_compila_lo_dice_antes_de_descargar_nada(self):
        for ident in ("omlx", "trellis-silicon"):
            self.assertEqual(instalar_motor.propuesta(ident, fuente=self.fail)["error"]["codigo"], "herramientas_apple")
            with self.assertRaises(motores.FaltanHerramientasApple):
                motores.instalar(ident, self.fail)

    def test_nada_ejecuta_git_si_no_esta(self):
        ruta = os.path.join(self.raiz, "pesos.bin")
        with open(ruta, "wb") as f:
            f.write(b"hola\n")
        with mock.patch("subprocess.run", side_effect=AssertionError("abre el diálogo de Apple")):
            self.assertEqual(generar._git_oid_archivo(ruta), "5c1b14949828006ed75a3e8858957f86a2f7e2eb")
            os.symlink(ruta, ruta + ".enlace")             # así están los pesos en la caché de Hugging Face
            self.assertEqual(generar._git_oid_archivo(ruta + ".enlace"), "5c1b14949828006ed75a3e8858957f86a2f7e2eb")
            self.assertEqual(util.blob_git(ruta).hex(), "5c1b14949828006ed75a3e8858957f86a2f7e2eb")
            with self.assertRaises(RuntimeError):
                cliente_github.ls_remote("o/motor")
            with self.assertRaisesRegex(nodos.ErrorNodo, "herramientas de Apple"):
                nodos._git(["fetch"], self.raiz)
            self.assertFalse(nodos._tiene_commit(self.raiz, COMMIT))


if __name__ == "__main__":
    unittest.main()
