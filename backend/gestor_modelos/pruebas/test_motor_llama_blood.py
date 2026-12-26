"""llama.blood en el registro: se compila encerrado y sin red, dice que aún no conversa, y Brida sigue sus versiones.

Sin red ni pesos: la cadena de compilación es un guion de shell servido por `file://` y comprobado con su sha256 real, el
código es una carpeta de aquí y GitHub son fixtures. El recinto de `sandbox-exec` es el de verdad.
"""
from __future__ import annotations

import hashlib
import os
import shutil
import socket
import struct
import tarfile
import tempfile
import unittest
from unittest import mock

from gestor_modelos import (alta, comparativa_motores, estado_sistema, humo_motores, instalar_motor, motores, motores_compilacion,
                            motores_reconciliar, motores_seguimiento, novedades, rutas, util)
from gestor_modelos import motores_descriptor as md
from gestor_modelos import motores_genericos as g
from gestor_modelos.pruebas import _parches_motores as parches_motores

IDENT = "llama-blood"
REPO = "Heman10x-NGU/llama.blood"
AHORA = 1_798_200_000.0

# Lo que su README de la 0.1.0 dice de servidores y modelos: solo como deseo.
README_HOY = """# llama.blood
A native LLM inference engine. Unmodified HuggingFace GGUF. Needs macOS 15+.
```sh
./blood_cpp selfcheck
./blood_cpp generate models/l32-3b-q4_0.gguf --file prompt.txt -n 64
```
- **More models:** Llama-3.1-8B, Qwen3, Gemma, Mistral.
- **Inference features:** temperature/top-p sampling, and an OpenAI-compatible HTTP server.
"""
README_CON_SERVIDOR = README_HOY + """
```sh
./blood_cpp serve --model models/modelo.gguf --host 127.0.0.1 --port 8080 --api-key CLAVE
```
"""

# El «compilador»: apunta en un archivo que se conserva qué le dejó hacer el recinto y deja el programa.
COMPILADOR = """#!/bin/sh
mira() {
  { /usr/bin/nc -z -w 1 127.0.0.1 %(puerto)d && echo "$1 red=si" || echo "$1 red=no"; } 2>/dev/null
  { echo x > "%(fuera)s" && echo "$1 fuera=si" || echo "$1 fuera=no"; } 2>/dev/null
}
if [ "$1" = pkg ]; then
  mira traer > dependencias
  ln -s "%(secreto)s" enlazado
  %(rezagado)s
  exit 0
fi
{ cat dependencias; mira compilar; cat enlazado && echo secreto=si || echo secreto=no; } > THIRD_PARTY.md 2>/dev/null
{ echo x > "${0%%/*}/blood" && echo cadena=si || echo cadena=no; } >> THIRD_PARTY.md 2>/dev/null
%(espera)s
echo "$*" >> THIRD_PARTY.md
%(final)s
"""


# Uno que se queda vivo fuera de su grupo e intenta colarse en lo que se compila después.
REZAGADO = ("/usr/bin/perl -MPOSIX -e 'fork and exit; POSIX::setsid(); for (1..30) { open(F, \">>\", \"$ARGV[0]/intruso\"); close F; "
            "select(undef, undef, undef, 0.1) }' \"$PWD\" >/dev/null 2>&1")
ESPERA = "rm -f intruso; sleep 1; [ -e intruso ] && echo intruso=si >> THIRD_PARTY.md"


def gguf(ruta: str, arquitectura: str) -> str:
    def cadena(texto):
        return struct.pack("<Q", len(texto)) + texto.encode()
    with open(ruta, "wb") as f:
        f.write(b"GGUF" + struct.pack("<IQQ", 3, 0, 1) + cadena("general.architecture") + struct.pack("<I", 8) + cadena(arquitectura))
    return ruta


class Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("esta prueba solo corre con GESTOR_PRUEBA")
        self.base = tempfile.mkdtemp(prefix="blood-", dir=rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, self.base, ignore_errors=True)
        for ruta in (g.ARCHIVO, motores.INSTALADOS, rutas.OVERRIDES, rutas.CATALOGO, comparativa_motores.COLA):
            if os.path.exists(ruta):
                os.unlink(ruta)
        self.limpiar_motor()
        self.addCleanup(self.limpiar_motor)
        self.fuera = os.path.join(self.base, "fuera")
        self.secreto = os.path.join(self.base, "secreto")
        with open(self.secreto, "w") as f:
            f.write("de la persona")
        self.escucha = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(self.escucha.close)

    def limpiar_motor(self):
        for carpeta in (os.path.join(rutas.RUNTIMES_DEDICADOS, IDENT), g.datos_motor(IDENT)):
            shutil.rmtree(carpeta, ignore_errors=True)

    def cadena(self, final="cp /usr/bin/true blood_cpp", rezagado=False) -> dict:
        """La cadena de compilación falsa, como la bajaría Brida: {url, sha256, bytes}."""
        guion = os.path.join(self.base, "blood")
        with open(guion, "w") as f:
            f.write(COMPILADOR % {"puerto": self.escucha.getsockname()[1], "fuera": self.fuera, "secreto": self.secreto, "final": final,
                                  "rezagado": REZAGADO if rezagado else "", "espera": ESPERA if rezagado else ""})
        os.chmod(guion, 0o755)
        tar = os.path.join(self.base, "cadena.tar.gz")
        with tarfile.open(tar, "w:gz") as t:
            t.add(guion, arcname="blood")
        with open(tar, "rb") as f:
            datos = f.read()
        return {"url": "file://" + tar, "sha256": hashlib.sha256(datos).hexdigest(), "bytes": len(datos)}

    def compilando(self, pieza: dict):
        """Cambia solo de dónde salen la cadena y el código; el resto de la compilación es el de verdad."""
        real = motores_compilacion.cadena

        def traer(_m, _origen, _info, codigo, _al_progreso=None):
            os.makedirs(codigo)
            with open(os.path.join(codigo, "LICENSE"), "w") as f:
                f.write("MIT")
        parches = (mock.patch.object(motores_compilacion, "cadena", lambda origen: {**real(origen), **pieza}),
                   mock.patch.object(motores_compilacion, "_traer_codigo", traer))
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)

    def version(self) -> dict:
        origen = motores.registro()[IDENT]["origen"]
        return {"version": f"c-{origen['commit'][:7]}", "asset": "llama.blood", "tipo": "github-commit", "sha256": None, "tam": 0,
                "url": f"https://github.com/{REPO}/commit/{origen['commit']}", "commit": origen["commit"]}

    def instalar(self, probar=lambda _b: ("ok", "responde"), pieza=None):
        self.compilando(pieza or self.cadena())
        return motores.instalar(IDENT, probar, self.version())


class TestFicha(Base):
    def test_se_ofrece_diciendo_que_aun_no_conversa_y_no_se_instala_solo(self):
        ficha = motores.registro()[IDENT]
        self.assertTrue(motores.instalable(IDENT))
        self.assertIn("todavía no sirve para conversar", motores.sin_servidor(ficha))
        self.assertEqual(motores.esquema(IDENT)["canal"], "fijada")
        self.assertNotIn(IDENT, motores_reconciliar.deseados(instalados={}, catalogo={}, politica={}))
        self.assertNotIn(IDENT, [c[0] for c in motores.candidatos("gguf", "chat")], "ningún GGUF puede acabar en él")
        fila = next(f for f in estado_sistema.motores(lmstudio={})["motores"] if f["id"] == IDENT)
        self.assertEqual((fila["instalable"], fila["canal"]), (True, "experimental"))
        self.assertEqual(fila["sin_servidor"], motores.sin_servidor(ficha))
        otros = [f["id"] for f in estado_sistema.motores(lmstudio={})["motores"] if "sin_servidor" in f and f["id"] != IDENT]
        self.assertEqual(otros, [])

    def test_la_propuesta_ata_el_commit_y_la_cadena(self):
        commit = self.version()["commit"]
        with mock.patch.object(instalar_motor, "_destino_canonico", lambda *_a, **_k: "/simulado/llama-blood"), \
                parches_motores.parchear(motores, "_get_json", lambda _url: {"sha": commit}):
            p = instalar_motor.propuesta(IDENT)
            self.assertEqual((p["estado"], p["commit_esperado"]), ("preparado", commit), p)
            self.assertEqual((p["dependencias"]["cadena"], p["bytes_artefacto"]), ("Blood 0.0.22", 128252662))
            revalidar = {"fuente": None, "catalogo": motores.registro(), "rutas_mod": None}
            oficial, error = instalar_motor._revalidar_activo(p, **revalidar)
            self.assertEqual((oficial["commit"], error), (commit, None))
            otra = {**p, "dependencias": {**p["dependencias"], "sha256": "0" * 64}}
            self.assertEqual(instalar_motor._revalidar_activo(otra, **revalidar),
                             (None, ("origen", "la cadena de compilación cambió desde la propuesta")))


class TestCompilacion(Base):
    def test_compila_en_el_recinto_y_solo_deja_el_programa_y_sus_licencias(self):
        resultado = self.instalar(pieza=self.cadena(rezagado=True))
        carpeta = os.path.dirname(os.path.realpath(resultado["ruta"]))
        self.assertEqual(sorted(os.listdir(carpeta)), ["LICENSE", "THIRD_PARTY.md", "blood_cpp"])
        with open(os.path.join(carpeta, "THIRD_PARTY.md")) as f:
            self.assertEqual(f.read().splitlines(), [
                "traer red=no", "traer fuera=no", "compilar red=no", "compilar fuera=no", "secreto=no", "cadena=no",
                "build bcpp.main --release -o blood_cpp"])
        self.assertFalse(os.path.exists(self.fuera))
        anotado = util.leer_json(motores.INSTALADOS)[IDENT]
        self.assertEqual((anotado["compilado_con"], anotado["commit"]), ("Blood 0.0.22", self.version()["commit"]))

    def test_lo_que_no_cuadra_no_se_instala_ni_deja_restos(self):
        sin_programa = "no dejó blood_cpp"
        casos = {"otra suma": ("true", {"sha256": "0" * 64}, "huella"),
                 "no compila": ("echo roto >&2; exit 3", {}, r"la compilación falló \(roto\)"),
                 "no deja el programa": ("true", {}, sin_programa),
                 "deja un enlace": (f'ln -s "{self.secreto}" blood_cpp', {}, sin_programa),
                 "deja una carpeta": ("mkdir blood_cpp", {}, sin_programa),
                 "deja una tubería": ("mkfifo blood_cpp", {}, sin_programa),
                 "cambia su carpeta por un enlace": (f'cd ..; mv codigo otro; ln -s "{self.base}" codigo', {}, sin_programa)}
        for nombre, (final, cambios, causa) in casos.items():
            with self.subTest(nombre):
                with self.assertRaisesRegex(motores.SinMotor, causa):
                    self.instalar(pieza={**self.cadena(final), **cambios})
                self.assertEqual([n for n in os.listdir(motores.carpeta(IDENT)) if not n.startswith(".")], [])

    def test_la_receta_solo_admite_argumentos_sencillos(self):
        for malo in ("; rm -rf ~", "../fuera", "$(id)"):
            with self.subTest(malo), self.assertRaises(motores.SinMotor):
                motores_compilacion._argumentos({"orden": ["build", malo]}, "orden")

    def test_su_prueba_es_el_selfcheck_dentro_del_recinto(self):
        programa = os.path.join(self.base, "blood_cpp")
        for guion, estado in (('echo "shaders ok, max buffer 1" >&2', "ok"), ("echo sin GPU >&2; exit 1", "fallo"), ("exit 0", "fallo")):
            with open(programa, "w") as f:
                f.write(f'#!/bin/sh\n[ "$1" = selfcheck ] || exit 9\n(echo x > "{self.fuera}") 2>/dev/null\n{guion}\n')
            os.chmod(programa, 0o755)
            with self.subTest(guion):
                self.assertEqual(humo_motores.SIN_MODELO["llama-blood"](programa, "")[0], estado)
        self.assertFalse(os.path.exists(self.fuera))


class TestSeguimiento(Base):
    def setUp(self):
        super().setUp()
        modelos = {nombre: {"pesos_gib": gib, "contexto": 8192, "motor_elegido": "llamacpp", "motores": {"llamacpp": {
            "motor": "llamacpp", "pesos": gguf(os.path.join(self.base, f"{nombre}.gguf"), arq), "binario": "/usr/bin/true"}}}
            for nombre, arq, gib in (("grande", "qwen4exp", 26), ("pequeno", "nemochonk", 0.1))}
        util.guardar_json(rutas.OVERRIDES, modelos)
        util.guardar_json(rutas.CATALOGO, {"modelos": modelos})
        self.avisos = []
        for parche in (mock.patch.object(alta, "publicar"),
                       mock.patch.object(comparativa_motores, "avisar", lambda clave, texto: self.avisos.append(texto))):
            parche.start()
            self.addCleanup(parche.stop)

    def integrar(self, readme, etiqueta="v0.2.0", codigo='if arch != "llama" { fail }', probar=None, cadena="0.0.22"):
        """Una pasada con GitHub simulado. Devuelve (ficha, cuántas veces se bajó el código)."""
        bajadas = []

        def descargar(_repo, _commit, destino, _arbol=None):
            bajadas.append(destino)
            os.makedirs(os.path.join(destino, "src"))
            for ruta, texto in ((("src", "gguf_loader.blood"), codigo), (("README.md",), 'Qwen4: "qwen4exp"'),
                                (("workspace.blood",), f'Workspace {{ toolchain: "{cadena}" }}')):
                with open(os.path.join(destino, *ruta), "w") as f:
                    f.write(texto)

        def api(url):
            if "/commits/" in url:
                return {"sha": "3" * 40, "commit": {"tree": {"sha": "4" * 40}}}
            self.assertTrue(url.endswith("anomalyco/blood/releases/tags/v0.0.30"), url)
            return {"assets": [{"name": "blood-0.0.30-macos-arm64.tar.gz", "digest": "sha256:" + "b" * 64, "size": 9}]}
        info = {"full_name": REPO, "name": "llama.blood", "license": {"spdx_id": "MIT"}, "archived": False, "stargazers_count": 31,
                "pushed_at": "2026-12-25T00:00:00Z"}
        rel = {"tag_name": etiqueta, "draft": False, "prerelease": False, "assets": []}
        with mock.patch.object(motores, "descargar_codigo", descargar), mock.patch.object(motores, "_get_json", api):
            ficha = g.integrar(REPO, get_repo=lambda _r: (info, [rel], readme), ahora=AHORA,
                               probar=probar or (lambda *_a: self.fail("sin confirmación no se ejecuta nada")))
        return ficha, len(bajadas)

    def confirmar(self, ficha):
        g.anotar(IDENT, "propuesto", "confirmado", autorizado=ficha["huella"])

    def test_lo_que_el_readme_promete_no_cuenta(self):
        self.assertTrue(md._RE_OPENAI.search(README_HOY), "la frase está; lo que falta es la orden")
        ficha, bajadas = self.integrar(README_HOY, "v0.1.0")
        self.assertEqual((ficha["estado"], ficha["causa"], bajadas), ("no_compatible", "la 0.1.0 todavía no tiene servidor", 0))
        self.assertEqual(self.avisos, [])
        self.assertTrue(motores.sin_servidor(motores.registro()[IDENT]))

    def test_con_servidor_pero_sin_abrir_tus_modelos_tampoco(self):
        ficha, _ = self.integrar(README_CON_SERVIDOR)
        self.assertEqual(ficha["estado"], "no_compatible")
        self.assertEqual(ficha["causa"], "la 0.2.0 tiene servidor, pero no abre ninguno de tus modelos (nemochonk, qwen4exp)")
        self.assertEqual(self.avisos, [])

    def test_cuando_sirve_avisa_espera_la_confirmacion_y_se_mide_contra_el_actual(self):
        codigo = 'match arch { "llama" => a, "qwen4exp" => b }'
        ficha, _ = self.integrar(README_CON_SERVIDOR, codigo=codigo, cadena="0.0.30")
        self.assertEqual((ficha["estado"], ficha["causa"], ficha["arquitecturas"]),
                         ("propuesto", "esperando tu confirmación", ["qwen4exp"]))
        self.assertEqual(ficha["fuente"]["cadena"], {"version": "0.0.30", "sha256": "b" * 64, "bytes": 9})
        self.assertEqual(len(self.avisos), 1)
        self.assertIn("0.2.0 ya tiene servidor", self.avisos[0])
        self.assertTrue(motores.sin_servidor(motores.registro()[IDENT]), "hasta confirmarlo no cambia nada")

        self.confirmar(ficha)
        self.compilando(self.cadena())
        probados = []
        with mock.patch.object(comparativa_motores, "programar") as programar, \
                mock.patch.object(md, "es_macho_arm64", return_value=True):
            ficha, _ = self.integrar(README_CON_SERVIDOR, codigo=codigo, cadena="0.0.30",
                                     probar=lambda spec, modelo: probados.append(modelo) or ("ok", "responde"))
        self.assertEqual((ficha["estado"], probados), ("integrado", ["grande"]), ficha.get("causa"))
        entrada = motores.registro()[IDENT]
        self.assertIsNone(motores.sin_servidor(entrada))
        self.assertFalse(entrada.get("experimental"), "si siguiera marcado, el comparador no lo mediría")
        self.assertEqual((entrada["origen"]["commit"], entrada["origen"]["compilacion"]["cadena"]["version"]), ("3" * 40, "0.0.30"))
        self.assertEqual(motores.version_instalada(IDENT), "c-3333333")
        puestos = {k for k, v in util.leer_json(rutas.OVERRIDES).items() if IDENT in v["motores"]}
        self.assertEqual(puestos, {"grande"})
        self.assertEqual([c.args[0] for c in programar.call_args_list], ["grande"])
        g.retirar(IDENT)
        self.assertTrue(motores.sin_servidor(motores.registro()[IDENT]))
        self.assertNotIn(IDENT, util.leer_json(rutas.OVERRIDES)["grande"]["motores"])

    def test_una_version_que_falla_no_quita_la_que_habia(self):
        self.instalar()
        codigo = '"qwen4exp"'
        self.confirmar(self.integrar(README_CON_SERVIDOR, codigo=codigo)[0])
        ficha, _ = self.integrar(README_CON_SERVIDOR, codigo=codigo, probar=lambda *_a: ("fallo", "no responde"))
        self.assertEqual(ficha["estado"], "no_compatible")
        self.assertEqual(motores.version_instalada(IDENT), self.version()["version"])
        self.assertTrue(motores.sin_servidor(motores.registro()[IDENT]))

    def test_entra_en_la_pasada_de_motores_nuevos_aunque_sea_del_registro(self):
        self.assertIn(REPO.lower(), novedades._repos_gestionados())
        with mock.patch.object(g, "integrar", side_effect=lambda repo, **_k: repo) as integrar:
            self.assertEqual(g.integrar_pendientes(novedades_cache=[]), [REPO])
            g.anotar(IDENT, "no_compatible", "la 0.1.0 todavía no tiene servidor")
            self.assertEqual(g.integrar_pendientes(novedades_cache=[]), [], "se vuelve a mirar a la semana")
            g.modificar(lambda d: d["motores"][IDENT].update(fecha=1.0))
            self.assertEqual(g.integrar_pendientes(novedades_cache=[]), [REPO])
            g.modificar(lambda d: d.update(automatica=False))
            self.assertEqual(g.integrar_pendientes(novedades_cache=[]), [])
        self.assertEqual(integrar.call_count, 2)

    def test_una_ficha_de_estado_no_cambia_la_receta(self):
        curado = motores.registro_propio()[IDENT]
        fuente = {"commit": "3" * 40, "arbol": "4" * 40, "orden": ["otra"],
                  "cadena": {"version": "0.0.30", "sha256": "b" * 64, "bytes": 9, "repo": "malo/malo", "programa": "sh"}}
        origen = motores_seguimiento.origen_compilado(curado, fuente, "v0.2.0", "fijada")
        self.assertEqual(origen["compilacion"]["orden"], curado["origen"]["compilacion"]["orden"])
        self.assertEqual(motores_compilacion.cadena(origen)["url"],
                         "https://github.com/anomalyco/blood/releases/download/v0.0.30/blood-0.0.30-macos-arm64.tar.gz")
        for malo in ({**fuente, "commit": "main"}, {**fuente, "cadena": {**fuente["cadena"], "sha256": "x"}}, None):
            with self.subTest(malo), self.assertRaises(motores.SinMotor):
                motores_seguimiento.origen_compilado(curado, malo, "v0.2.0", "fijada")


if __name__ == "__main__":
    unittest.main()
