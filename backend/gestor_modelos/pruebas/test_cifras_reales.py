# portabilidad: fixture sintético — servidores de modelos falsos y cifras inventadas
"""Lo que Brida enseña, contra lo que dice macOS.

Se arrancan servidores de modelos falsos fuera de Brida, con un tamaño conocido, y se leen las mismas órdenes que lee la app.
Lo que contestan se compara con las herramientas del sistema (`ps`, `footprint`, `lsof`, `vm_stat`, `sysctl`), nunca con las
funciones de Brida: si una de ellas se equivoca, aquí no puede equivocarse igual el que la juzga.
"""
from __future__ import annotations

import contextlib
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import cuadre

# Las contesta el original de Python y, si se dice dónde está, el binario que lleva la app: la puerta de Rust lo pasa.
PUERTAS = {"python": "", **({"rust": os.environ["BRIDA_PUERTA_PRUEBA"]} if os.environ.get("BRIDA_PUERTA_PRUEBA") else {})}
BIN = Path(__file__).resolve().parents[2] / "bin"
GIB = 1024 ** 3
MIB = 1024 ** 2
# Reserva memoria y mapea un archivo de pesos, como un motor con el modelo cargado, y escucha en un puerto.
SERVIDOR = """
import mmap, socket, sys
propia = bytearray(int(sys.argv[1]))
propia[::4096] = b"x" * len(propia[::4096])
archivo = open(sys.argv[2], "rb")
pesos = mmap.mmap(archivo.fileno(), 0, prot=mmap.PROT_READ)
sum(pesos[i] for i in range(0, len(pesos), 16384))
s = socket.create_server(("127.0.0.1", 0))
print(s.getsockname()[1], flush=True)
sys.stdin.read()
"""


def sistema(*orden: str) -> str:
    return subprocess.run(orden, capture_output=True, text=True, timeout=60, check=True).stdout


def residente_gib(pid: int) -> float:
    return int(sistema("/bin/ps", "-o", "rss=", "-p", str(pid))) * 1024 / GIB


def huella_gib(pid: int) -> float:
    cifra, unidad = re.search(r"Footprint: ([\d.]+) (KB|MB|GB)", sistema("/usr/bin/footprint", "-p", str(pid))).groups()
    return float(cifra) * {"KB": 1024, "MB": MIB, "GB": GIB}[unidad] / GIB


def en_uso_gib() -> float:
    """La memoria usada del Monitor de Actividad, con las cifras de `vm_stat`."""
    texto = sistema("/usr/bin/vm_stat")
    pagina = int(re.search(r"page size of (\d+)", texto)[1])
    paginas = {k: int(v) for k, v in re.findall(r"^(.+?):\s+(\d+)\.$", texto, re.M)}
    return (paginas["Anonymous pages"] - paginas["Pages purgeable"] + paginas["Pages wired down"]
            + paginas["Pages occupied by compressor"]) * pagina / GIB


@unittest.skipUnless(sys.platform == "darwin", "mide procesos de macOS")
class CifrasReales(unittest.TestCase):
    @contextlib.contextmanager
    def servidor(self, modelo: str, *, propia: int, pesos: int):
        with tempfile.TemporaryDirectory() as carpeta:
            ruta = Path(carpeta) / modelo
            with ruta.open("wb") as archivo:
                archivo.truncate(pesos)
            with subprocess.Popen(["/otra/carpeta/llama-server", "-c", SERVIDOR, str(propia), str(ruta)], executable=sys.executable,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proceso:
                try:
                    puerto = int(proceso.stdout.readline())
                    yield proceso, puerto
                finally:
                    proceso.kill()

    def ordenes(self, *pids: int, puerta: str = "") -> dict[str, dict]:
        """Lo que contesta cada orden, mirando solo esos procesos: los modelos de quien pasa las pruebas no cuentan. La memoria
        del Mac es la de verdad, no la que la suite fija para las demás pruebas."""
        ram = sistema("/usr/sbin/sysctl", "-n", "hw.memsize").strip()
        def pedir(orden: str) -> dict:
            r = subprocess.run([sys.executable, str(BIN / "modelos-control"), orden, "--json"], capture_output=True, text=True,
                               timeout=120, env={**os.environ, "BRIDA_PROGRAMAS_PRUEBA": ",".join(map(str, pids)),
                                                  "BRIDA_PUERTA": puerta, "GESTOR_PRUEBA_RAM": ram})
            self.assertEqual(r.returncode, 0, r.stderr[-800:])
            return json.loads(r.stdout)
        return cuadre.lecturas(pedir)

    def test_un_modelo_abierto_fuera_de_brida_sale_con_lo_que_ocupa_de_verdad(self):
        for quien, puerta in PUERTAS.items():
            with self.subTest(contesta=quien):
                self._comprobar_uno_de_fuera(puerta)

    def _comprobar_uno_de_fuera(self, puerta: str) -> None:
        self.assertTrue(not puerta or os.access(puerta, os.X_OK), f"no está el binario: {puerta}")
        with self.servidor("grande-Q4.gguf", propia=700 * MIB, pesos=500 * MIB) as (proceso, puerto):
            antes = en_uso_gib()
            leido = self.ordenes(proceso.pid, puerta=puerta)
            residente, huella, despues = residente_gib(proceso.pid), huella_gib(proceso.pid), en_uso_gib()
            abierto = sistema("/usr/sbin/lsof", "-nP", "-a", "-p", str(proceso.pid), "-iTCP", "-sTCP:LISTEN")
        app, rendimiento = leido["estado-app"], leido["perfil-rendimiento"]
        for fila, in (app["otros_programas"], rendimiento["convivencia"]["otros_programas"]):
            self.assertEqual((fila["pid"], fila["modelo"], fila["de_brida"]), (proceso.pid, "grande-Q4.gguf", False))
            self.assertAlmostEqual(fila["ram_gib"], residente, delta=0.15)
            self.assertAlmostEqual(fila["ram_gib"], huella + 500 / 1024, delta=0.15)   # la huella no cuenta los pesos mapeados
            self.assertEqual(fila["puertos"], [puerto])
        self.assertIn(f":{puerto} ", abierto)
        self.assertAlmostEqual(rendimiento["convivencia"]["suma_gib"], residente, delta=0.2)
        total = int(sistema("/usr/sbin/sysctl", "-n", "hw.memsize")) / GIB
        self.assertAlmostEqual(app["ram_total_gib"], total, delta=0.1)
        for usada in (app["memoria_usada_gib"], leido["capacidad"]["memoria"]["usada_gib"]):
            self.assertGreater(usada, min(antes, despues) - 3)
            self.assertLess(usada, max(antes, despues) + 3)
        self.assertEqual(cuadre.diferencias(leido, del_sistema=despues), {})

    def test_dos_a_la_vez_se_suman_y_el_que_se_cae_deja_de_contar(self):
        with (self.servidor("uno.gguf", propia=600 * MIB, pesos=300 * MIB) as (uno, _),
              self.servidor("dos.gguf", propia=900 * MIB, pesos=300 * MIB) as (dos, _)):
            los_dos = self.ordenes(uno.pid, dos.pid)
            suma = residente_gib(uno.pid) + residente_gib(dos.pid)
            uno.send_signal(signal.SIGKILL)
            uno.wait()
            queda = self.ordenes(uno.pid, dos.pid)
            de_dos = residente_gib(dos.pid)
        self.assertEqual([p["modelo"] for p in los_dos["estado-app"]["otros_programas"]], ["dos.gguf", "uno.gguf"])
        self.assertAlmostEqual(los_dos["perfil-rendimiento"]["convivencia"]["suma_gib"], suma, delta=0.3)
        self.assertEqual([p["modelo"] for p in queda["estado-app"]["otros_programas"]], ["dos.gguf"])
        self.assertAlmostEqual(queda["perfil-rendimiento"]["convivencia"]["suma_gib"], de_dos, delta=0.2)

    def test_lo_que_queda_para_modelos_baja_lo_que_ocupa_el_de_fuera(self):
        with self.servidor("fuera.gguf", propia=700 * MIB, pesos=300 * MIB) as (proceso, _):
            sin, con = self.ordenes(), self.ordenes(proceso.pid)
            residente = residente_gib(proceso.pid)
        self.assertEqual(sin["estado-app"]["otros_programas"], [])
        cabian, caben = (r["perfil-rendimiento"]["convivencia"] for r in (sin, con))
        self.assertEqual(cabian["presupuesto_gib"], caben["presupuesto_gib"])   # el total del Mac no cambia; lo que queda, sí
        self.assertAlmostEqual(caben["suma_gib"] - cabian["suma_gib"], residente, delta=0.2)


class Cuadre(unittest.TestCase):
    def leido(self, **cambios) -> dict[str, dict]:
        base = {"estado-app": {"ram_total_gib": 128, "memoria_usada_gib": 60.0, "otros_programas": [{"ram_gib": 20.0}],
                               "modelos": [{"id": "m", "activo": True, "ram_gib": 30.0, "contexto": 4096}]},
                "capacidad": {"memoria": {"total_gib": 128, "usada_gib": 60.2, "para_modelos_gib": 92.8},
                              "modelos": [{"id": "m", "cargado": True, "huella_gib": 30.4, "contexto_configurado": 4096}]},
                "perfil-rendimiento": {"ram_gib": 128.0, "activo": "equilibrado",
                                       "perfiles": [{"id": "equilibrado", "presupuesto_gib": 92.8}],
                                       "convivencia": {"presupuesto_gib": 92.8, "otros_programas": [{"ram_gib": 20.1}]}},
                "uso": {"filas": [{"modelo": "m", "decode_tok_s": 50.0, "tiempos": {"decode_tokens": 500, "decode_s": 10.0}}]}}
        for orden, cambio in cambios.items():
            base[orden.replace("_", "-")] = cambio
        return base

    def test_lo_que_coincide_no_avisa(self):
        self.assertEqual(cuadre.diferencias(self.leido(), del_sistema=61.0), {})

    def test_lo_que_queda_no_puede_ser_mas_que_lo_que_falta_por_repartir(self):
        """Rendimiento decía «71 de 93» y a la vez el Asistente, que quedaban 30: los pesos de otro programa no contaban."""
        leido = self.leido()
        leido["perfil-rendimiento"]["convivencia"]["suma_gib"] = 71.1
        for quedan, mal in ((30.5, {"memoria_que_queda": {"capacidad": 30.5, "convivencia": 21.7}}), (21.6, {}), (4.0, {}), (None, {})):
            with self.subTest(quedan):
                leido["capacidad"]["memoria"]["quedan_para_modelos_gib"] = quedan
                self.assertEqual(cuadre.diferencias(leido), mal)

    def test_ve_los_fallos_que_ya_enseno(self):
        """0 GB con un modelo de 51 dentro, 120 GB de tope frente a 92,8, la memoria fijada como usada y la media de medias."""
        leido = self.leido()
        leido["estado-app"]["otros_programas"] = [{"ram_gib": 51.0}]
        leido["perfil-rendimiento"]["convivencia"] = {"presupuesto_gib": 120.0, "otros_programas": []}
        leido["capacidad"]["memoria"]["usada_gib"] = 6.5
        leido["capacidad"]["modelos"][0]["cargado"] = False
        leido["uso"]["filas"][0]["decode_tok_s"] = 254.7
        self.assertEqual(set(cuadre.diferencias(leido, del_sistema=61.0)),
                         {"otros_programas", "memoria_para_modelos", "memoria_en_uso", "encendido:m", "velocidad:m", "modelos_y_mac"})

    def test_la_barra_cuenta_por_su_lado_y_tiene_que_dar_lo_mismo(self):
        self.assertEqual(cuadre.diferencias(self.leido(), barra=50.4), {})
        self.assertEqual(set(cuadre.diferencias(self.leido(), barra=88.0)), {"memoria_de_modelos"})   # sumaba los pesos dos veces
        with tempfile.TemporaryDirectory() as casa, mock.patch.dict(os.environ, HOME=casa):
            self.assertIsNone(cuadre.de_la_barra())
            archivo = Path(casa, ".config/brida/memoria-barra.json")
            archivo.parent.mkdir(parents=True)
            archivo.write_text(json.dumps([{"fecha": 100.0, "gib": 9.0}, {"fecha": 200.0, "gib": 50.4}]))
            de_2001 = 978307200
            self.assertEqual(cuadre.de_la_barra(de_2001 + 210), 50.4)
            self.assertIsNone(cuadre.de_la_barra(de_2001 + 300))   # de otro momento
        # Puede ir por detrás de un modelo que se acaba de apagar: avisa si sigue así en la comprobación siguiente.
        mirar = lambda previo: cuadre.comprobar(lambda orden: self.leido()[orden], previo=previo, dormir=lambda _s: None,  # noqa: E731
                                                sistema=lambda: 60.0, barra=lambda: 88.0)
        primera = mirar(None)
        self.assertEqual((primera["estado"], mirar(primera)["estado"]), ("cuadra", "distinto"))

    def test_un_dato_que_no_se_sabe_no_es_un_cero(self):
        leido = self.leido()
        leido["estado-app"]["memoria_usada_gib"] = None
        leido["capacidad"]["modelos"][0]["huella_gib"] = None
        self.assertEqual(cuadre.diferencias(leido, del_sistema=None), {})

    def test_solo_avisa_si_se_repite_y_dice_que_no_pudo_leer(self):
        mal, bien = self.leido(), self.leido()
        mal["perfil-rendimiento"] = {**mal["perfil-rendimiento"], "ram_gib": 64.0}

        def turnos(*lecturas):
            pendientes = {o: iter([lectura[o] for lectura in lecturas]) for o in cuadre.ORDENES}
            return cuadre.comprobar(lambda orden: next(pendientes[orden]), dormir=lambda _s: None, sistema=lambda: 60.0, barra=lambda: None)

        self.assertEqual(turnos(mal, bien)["estado"], "cuadra")
        dos_veces = turnos(mal, mal)
        self.assertEqual((dos_veces["estado"], [d["que"] for d in dos_veces["diferencias"]]), ("distinto", ["memoria_del_mac"]))
        self.assertIn("64 y 128", cuadre.aviso(dos_veces))
        sin_uso = turnos({**bien, "uso": {}})
        self.assertEqual((sin_uso["estado"], sin_uso["sin_leer"], cuadre.aviso(sin_uso)), ("sin_leer", ["uso"], None))


if __name__ == "__main__":
    unittest.main()
