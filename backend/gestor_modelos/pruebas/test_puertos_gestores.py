"""Un gestor cuyo puerto ocupa otro programa arranca en otro, y los programas conectados lo siguen.

Los gestores son los de verdad, cada uno en su proceso, en un HOME de usar y tirar y con los puertos del bloque de pruebas.
"""
from __future__ import annotations

import contextlib
import json
import os
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock
from urllib.request import urlopen

from gestor_modelos import procesos, puertos_gestores as pg, puertos_prueba, registro_puertos, rutas

LIB = Path(__file__).resolve().parents[2]
CARPETAS = {"mcode": (".minimax", "mcode-servidor"), "omp": (".omp", "modelos-servidor")}
PLAZO_S = 40

# Un configurador de mentira: apunta para quién se le llamó y con qué puerto.
CONFIGURADOR = '''#!{python}
import json, os, sys
sys.path.insert(0, {lib!r})
from gestor_modelos import puertos_gestores
with open(os.path.expanduser("~/configurado.txt"), "a") as f:
    f.write(os.path.basename(sys.argv[0]) + " " + str(puertos_gestores.puerto({instancia!r})) + "\\n")
'''


def esperar(condicion, plazo: float = PLAZO_S):
    fin = time.monotonic() + plazo
    while time.monotonic() < fin:
        if valor := condicion():
            return valor
        time.sleep(0.1)
    return condicion()


class GestoresDeVerdad(unittest.TestCase):
    def setUp(self):
        # Una ruta corta: el socket de sesiones no admite más de 104 letras.
        temporal = tempfile.TemporaryDirectory(prefix="pg-", dir="/private/tmp")
        self.addCleanup(temporal.cleanup)
        self.casa = Path(os.path.realpath(temporal.name)) / "casa"
        self.base = puertos_prueba.rango().start
        self.puertos = {"mcode": (self.base, self.base + 1), "omp": (self.base + 2, self.base + 3)}
        for carpeta in (".config/modelos-locales", ".config/brida", ".minimax", "nvme/models", "ordenes", "tmp"):
            (self.casa / carpeta).mkdir(parents=True)
        (self.casa / ".config/brida/raices.json").write_text(json.dumps({"nvme": str(self.casa / "nvme")}), encoding="utf-8")
        (self.casa / ".minimax/modelos-locales.json").write_text("{}", encoding="utf-8")
        for instancia, ordenes in pg.CONFIGURADORES.items():
            for orden in ordenes:
                ruta = self.casa / "ordenes" / orden
                if ruta.exists():   # la comparten dos gestores: apunta el puerto del primero, que es el que se prueba
                    continue
                ruta.write_text(CONFIGURADOR.format(python=sys.executable, lib=str(LIB), instancia=instancia), encoding="utf-8")
                ruta.chmod(0o755)
        self.registrar()
        self.procesos: list[subprocess.Popen] = []
        self.addCleanup(self.parar_todo)

    @property
    def registro(self) -> Path:
        return self.casa / ".config/modelos-locales/instancias.json"

    def registrar(self) -> None:
        # Los demás gestores también salen del bloque: con los de fábrica, estos verían los de verdad de este Mac.
        resto = {n: (self.base + 9, self.base + 9) for n in pg.FABRICA if n not in self.puertos}
        self.registro.write_text(json.dumps({n: {"puerto": p, "backend": b} for n, (p, b) in {**resto, **self.puertos}.items()}),
                                 encoding="utf-8")

    def parar_todo(self) -> None:
        for proceso in self.procesos:
            if proceso.poll() is None:
                proceso.send_signal(signal.SIGTERM)
        for proceso in self.procesos:
            with contextlib.suppress(subprocess.TimeoutExpired):
                proceso.wait(10)
            if proceso.poll() is None:
                proceso.kill()
                proceso.wait(10)

    def arrancar(self, instancia: str, programa: Path = LIB / "bin/mcode-servidor") -> subprocess.Popen:
        entorno = {**os.environ, "HOME": str(self.casa), "TMPDIR": str(self.casa / "tmp"), "GESTOR_LIB": str(LIB),
                   "GESTOR_BIN": str(self.casa / "ordenes"), "BRIDA_CONFIG_DIR": str(self.casa / ".config/brida"),
                   "BRIDA_DERIVADO": "1", "PYTHONDONTWRITEBYTECODE": "1", "GESTOR_PUERTOS_PRUEBA_BASE": str(self.base)}
        for clave in ("BRIDA_TMP", "BRIDA_DATA_ROOT", "BRIDA_PROJECT_ROOT", "GESTOR_PRUEBA", "GESTOR_TEST_INTERNO",
                      "GESTOR_TMP_PRUEBAS", "GESTOR_PRUEBA_RAIZ", "MODELOS_LOCALES", "MODELOS_INSTANCIA"):
            entorno.pop(clave, None)
        with open(self.casa / f"{instancia}.salida", "ab") as salida:
            proceso = subprocess.Popen([sys.executable, str(programa), "--instancia", instancia],
                                       env=entorno, stdin=subprocess.DEVNULL, stdout=salida, stderr=salida)
        self.procesos.append(proceso)
        return proceso

    def fila(self, instancia: str) -> tuple[int, int]:
        fila = json.loads(self.registro.read_text(encoding="utf-8"))[instancia]
        return fila["puerto"], fila["backend"]

    def vivo(self, instancia: str) -> bool:
        """El gestor de `instancia` contesta en el puerto que publicó y es el proceso de su pidfile."""
        carpeta, base = CARPETAS[instancia]
        try:
            pid = int((self.casa / carpeta / f"{base}.pid").read_text())
            with urlopen(f"http://127.0.0.1:{self.fila(instancia)[0]}/health", timeout=2) as respuesta:
                return respuesta.status == 200 and procesos.escucha_el_proceso(self.fila(instancia)[0], pid)
        except (OSError, ValueError):
            return False

    def configurados(self, instancia: str, puerto: int) -> bool:
        """Todas las órdenes de `instancia` han apuntado `puerto`. Se espera a la última: la casa se borra al acabar la
        prueba, y una orden que siga arrancando sin ella buscaría los discos de este Mac."""
        apuntes = self.casa / "configurado.txt"
        return bool(esperar(lambda: apuntes.exists() and {f"{orden} {puerto}" for orden in pg.CONFIGURADORES[instancia]} <= set(
            apuntes.read_text(encoding="utf-8").splitlines())))

    def diario(self, instancia: str) -> str:
        carpeta, base = CARPETAS[instancia]
        textos = [r.read_text(encoding="utf-8") for r in (self.casa / f"{instancia}.salida", self.casa / carpeta / f"{base}.log")
                  if r.exists()]
        return "\n".join(textos)

    def test_se_muda_el_que_tiene_el_puerto_ocupado_y_el_otro_conserva_el_suyo(self):
        with socket.create_server(("127.0.0.1", self.puertos["mcode"][0])):
            self.arrancar("mcode")
            self.assertTrue(esperar(lambda: self.vivo("mcode")), self.diario("mcode"))
            nuevos = self.fila("mcode")
            self.assertNotIn(nuevos[0], {p for par in self.puertos.values() for p in par})
            self.assertEqual(nuevos[1], self.puertos["mcode"][1], "el de su motor estaba libre")
            self.arrancar("omp")
            self.assertTrue(esperar(lambda: self.vivo("omp")), self.diario("omp"))
            # Al publicar lo suyo, uno no devuelve al otro a su puerto de antes.
            self.assertEqual(self.fila("mcode"), nuevos)
            self.assertEqual(self.fila("omp"), self.puertos["omp"])
            self.assertTrue(self.configurados("mcode", nuevos[0]), self.diario("mcode"))
            self.assertTrue(self.configurados("omp", self.puertos["omp"][0]), self.diario("omp"))

    def test_dos_arranques_a_la_vez_dejan_un_solo_gestor(self):
        with socket.create_server(("127.0.0.1", self.puertos["mcode"][0])):
            dos = [self.arrancar("mcode"), self.arrancar("mcode")]
            self.assertTrue(esperar(lambda: self.vivo("mcode")), self.diario("mcode"))
            self.assertTrue(esperar(lambda: any(p.poll() is not None for p in dos)), self.diario("mcode"))
            self.assertEqual([p.returncode for p in dos if p.poll() is not None], [0], self.diario("mcode"))
            self.assertTrue(self.vivo("mcode"))
            self.assertTrue(self.configurados("mcode", self.fila("mcode")[0]), self.diario("mcode"))

    def test_al_volver_a_su_puerto_de_fabrica_sus_programas_tambien_vuelven(self):
        fuera = self.base + 4
        self.puertos["mcode"] = (fuera, self.base + 1)
        self.registrar()
        # El gestor de verdad, con un puerto de fábrica que no es el de los gestores de este Mac.
        programa = self.casa / "ordenes/mcode-servidor"
        programa.write_text(
            f"import runpy, sys\nsys.path.insert(0, {str(LIB)!r})\nfrom gestor_modelos import puertos_gestores\n"
            f"puertos_gestores.FABRICA['mcode'] = ({self.base}, {self.base + 1})\n"
            f"runpy.run_path({str(LIB / 'bin/mcode-servidor')!r}, run_name='__main__')\n", encoding="utf-8")
        with socket.create_server(("127.0.0.1", fuera)):
            self.arrancar("mcode", programa)
            self.assertTrue(esperar(lambda: self.vivo("mcode")), self.diario("mcode"))
            self.assertEqual(self.fila("mcode"), (self.base, self.base + 1))
            self.assertTrue(self.configurados("mcode", self.base), self.diario("mcode"))


class MudanzasALaVez(GestoresDeVerdad):
    """Al iniciar sesión, launchd arranca todos los gestores juntos. Con otra cuenta que ya usa sus puertos, se mudan a la vez."""

    VUELTAS = 16

    def setUp(self):
        super().setUp()
        for orden in (self.casa / "ordenes").iterdir():   # aquí no se mira la configuración de los programas
            orden.write_text("#!/bin/sh\n", encoding="utf-8")

    def comprobar(self, ocupados: list[int]) -> None:
        with contextlib.ExitStack() as pila:
            for puerto in ocupados:
                pila.enter_context(socket.create_server(("127.0.0.1", puerto)))
            for vuelta in range(self.VUELTAS):
                self.registrar()
                self.arrancar("mcode"), self.arrancar("omp")
                self.assertTrue(esperar(lambda: self.vivo("mcode") and self.vivo("omp")),
                                f"vuelta {vuelta}\n{self.diario('mcode')}\n{self.diario('omp')}")
                cuatro = [*self.fila("mcode"), *self.fila("omp")]
                self.assertEqual(len(set(cuatro) - set(ocupados)), 4, f"vuelta {vuelta}: {cuatro}")
                self.parar_todo()
                self.procesos.clear()

    def test_con_los_cuatro_puertos_ocupados_nadie_comparte(self):
        self.comprobar([p for par in self.puertos.values() for p in par])

    def test_con_los_de_los_motores_ocupados_nadie_comparte(self):
        self.comprobar([par[1] for par in self.puertos.values()])


# Las del gestor solo se ejecutan en su clase.
for _nombre in [n for n in vars(GestoresDeVerdad) if n.startswith("test_")]:
    setattr(MudanzasALaVez, _nombre, None)


class Registro(unittest.TestCase):
    def setUp(self):
        temporal = tempfile.TemporaryDirectory()
        self.addCleanup(temporal.cleanup)
        self.casa = Path(temporal.name)
        for objeto, nombre, valor in ((pg, "archivo", lambda: str(self.casa / "instancias.json")), (rutas, "H", str(self.casa))):
            parche = mock.patch.object(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def test_publicar_no_devuelve_a_otro_gestor_a_donde_estaba_antes_de_mudarse(self):
        leidas_antes = {"mcode": {"puerto": 8790, "backend": 8791}, "omp": {"puerto": 8792, "backend": 8793},
                        "dsh": {"puerto": 8798, "backend": 8799}}
        pg.publicar({"mcode": {"puerto": 8930, "backend": 8791}}, "mcode")
        pg.publicar(leidas_antes, "omp")
        self.assertEqual(pg.leer(), {**leidas_antes, "mcode": {"puerto": 8930, "backend": 8791}})

    def test_consta_el_programa_que_sigue_con_el_puerto_de_antes_hasta_que_se_cambia(self):
        pg.publicar({"programar": {"puerto": 8930, "backend": 8797}, "omp": {"puerto": 8792, "backend": 8793}}, "omp")
        hermes = self.casa / pg.CONFIGURACIONES["programar"]
        codigo = mock.Mock()
        with mock.patch.object(pg.subprocess, "run", return_value=codigo):
            for codigo.returncode, instalado, pendiente in ((1, False, False), (74, True, True), (75, True, False), (1, True, True),
                                                            (0, True, False)):
                with self.subTest(codigo=codigo.returncode, instalado=instalado):
                    if instalado:
                        hermes.parent.mkdir(parents=True, exist_ok=True)
                        hermes.touch()
                    pg.configurar_programas("programar")
                    self.assertEqual({p["id"]: p["pendiente"] for p in pg.resumen()["programas"]},
                                     {n: n == "programar" and pendiente for n in pg.FABRICA if n not in pg.SIN_MUDANZA})
        self.assertEqual(pg.leer()["programar"], {"puerto": 8930, "backend": 8797})


class Eleccion(unittest.TestCase):
    """Las reglas, con los puertos ocupados de mentira y en la cuenta de verdad."""

    def setUp(self):
        self.ocupados: set[int] = set()
        self.registro: dict = {}
        self.modelos: dict = {}
        for objeto, nombre, valor in ((registro_puertos, "puerto_ocupado", lambda p: p in self.ocupados),
                                      (registro_puertos, "leer", lambda *_: self.modelos), (pg, "leer", lambda: self.registro),
                                      (procesos, "oyentes", lambda _p: []), (rutas, "home_ajeno", lambda: False),
                                      (rutas, "aislado", lambda: False)):
            parche = mock.patch.object(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def test_sin_nadie_en_su_puerto_se_queda(self):
        self.assertEqual(pg.elegir("omp", (8792, 8793)), (8792, 8793))

    def test_vuelve_al_de_fabrica_antes_que_ir_a_otro(self):
        self.ocupados = {8930}
        self.assertEqual(pg.elegir("mcode", (8930, 8791)), (8790, 8791))

    def test_no_coge_el_de_otro_gestor_ni_el_de_un_modelo_aunque_esten_libres(self):
        self.ocupados = {8790}
        self.registro = {"omp": {"puerto": 8930, "backend": 8931}}
        self.modelos = {"m": {"puerto": 8932}}
        self.assertEqual(pg.elegir("mcode", (8790, 8791)), (8933, 8791))

    def test_el_del_segundo_equipo_no_se_muda_porque_su_tunel_lo_lleva_escrito(self):
        self.ocupados = {8800}
        with self.assertRaises(pg.SinPuerto) as fallo:
            pg.elegir("studio", (8800, 8801))
        self.assertEqual(fallo.exception.puerto, 8800)
        self.ocupados = {8801}
        self.assertEqual(pg.elegir("studio", (8800, 8801)), (8800, 8930))

    def test_sin_ninguno_libre_se_dice_cual_esta_ocupado(self):
        self.ocupados = {8790, *pg.BLOQUE}
        with self.assertRaisesRegex(pg.SinPuerto, "8790 está ocupado"):
            pg.elegir("mcode", (8790, 8791))

    def test_en_la_casa_de_una_prueba_nadie_deja_los_puertos_de_verdad(self):
        self.ocupados = {8790}
        with mock.patch.object(rutas, "home_ajeno", lambda: True), self.assertRaises(pg.SinPuerto):
            pg.elegir("mcode", (8790, 8791))

    def test_un_registro_estropeado_no_deja_a_nadie_sin_puerto(self):
        self.registro = {"mcode": {"puerto": "x"}, "omp": 3, "dsh": {"puerto": 8940, "backend": 8941}}
        self.assertEqual(pg.vigentes(), {**pg.FABRICA, "dsh": (8940, 8941)})

    def test_un_modelo_nunca_recibe_el_puerto_de_un_gestor_ni_el_de_la_api(self):
        catalogo = {"a": {}}
        with mock.patch.object(rutas, "ajuste", lambda _c: None):
            plan = registro_puertos.planificar(catalogo, {}, rango=(8790, 8960), ocupado=lambda _p: False)
        self.assertEqual(plan["a"]["puerto"], 8802)
        with self.assertRaises(registro_puertos.RangoAgotado):
            registro_puertos.planificar(catalogo, {}, rango=(8920, 8949), ocupado=lambda _p: False)


if __name__ == "__main__":
    unittest.main()
