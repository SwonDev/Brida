"""Huella de los motores con procesos hijos.

Magnitude se sirve por un adaptador (adaptador → `serve` → servicio → motor): la huella del PID del adaptador es ~0 y la
memoria real está en sus hijos. `huella_motor_gib` suma el árbol para esos motores, y `capacidad` no anota puntos
«medidos» de un motor sin contrastar con la memoria cableada (la guardia sigue con la estimación por pesos y KV)."""
import json
import mmap
import os
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import memoria, procesos


def _buf(bytes_huella: int) -> bytes:
    b = bytearray(4096)
    struct.pack_into("<Q", b, procesos._OFF_FOOTPRINT, bytes_huella)
    return bytes(b)


class TestHuellaArbol(unittest.TestCase):
    def test_suma_el_arbol_solo_en_los_motores_que_lo_piden(self):
        huellas = {10: 0.3 * 1024**3, 11: 1 * 1024**3, 12: 62 * 1024**3}
        with mock.patch.object(procesos, "descendientes", return_value={10, 11, 12}), \
                mock.patch.object(procesos, "_rusage", side_effect=lambda p: _buf(int(huellas[p])) if p in huellas else None):
            self.assertEqual(procesos.huella_motor_gib(10, "magnitude"), 63.3)
            self.assertEqual(procesos.huella_motor_gib(10, "ollama"), 63.3)
            self.assertEqual(procesos.huella_motor_gib(10, "llamacpp"), 0.3)   # solo su PID: lo de siempre
        with mock.patch.object(procesos, "descendientes", return_value={99}), \
                mock.patch.object(procesos, "_rusage", return_value=None):
            self.assertIsNone(procesos.huella_motor_gib(99, "magnitude"))

    def test_descendientes_reales(self):
        hijo = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"])
        try:
            self.assertIn(hijo.pid, procesos.descendientes(os.getpid()))
            self.assertIn(os.getpid(), procesos.descendientes(os.getpid()))
            self.assertGreaterEqual(procesos.huella_motor_gib(os.getpid(), "magnitude"),
                                    procesos.huella_gib(os.getpid()))
        finally:
            hijo.kill()
            hijo.wait()


class TestPesosMapeados(unittest.TestCase):
    def test_los_pesos_de_la_cache_de_hugging_face_cuentan_aunque_no_digan_que_son_un_gguf(self):
        sha = "0a" * 32
        for ruta, vale in ((f"/m/hub/blobs/0a/{sha}", True), (f"/m/models--o--r/blobs/{sha}", True), ("/m/a.GGUF", True),
                           ("/m/.ollama/models/blobs/sha256-abc", True), (f"/m/models--o--r/blobs/{'c' * 40}", False), (f"/m/{sha}", False)):
            with self.subTest(ruta):
                self.assertIs(procesos._es_archivo_de_pesos(ruta), vale)

    def test_el_sistema_da_los_pesos_que_mapea_este_proceso(self):
        tamano = 8 * 1024**2
        with tempfile.TemporaryDirectory() as carpeta:
            for nombre in ("prueba.gguf", "otro.bin"):
                Path(carpeta, nombre).write_bytes(b"\x07" * tamano)
            with open(Path(carpeta, "prueba.gguf"), "rb") as pesos, open(Path(carpeta, "otro.bin"), "rb") as otro, \
                    mmap.mmap(pesos.fileno(), 0, access=mmap.ACCESS_READ) as mapa, \
                    mmap.mmap(otro.fileno(), 0, access=mmap.ACCESS_READ) as ajeno:
                self.assertEqual(sum(mapa[::4096]) + sum(ajeno[::4096]), 2 * 7 * tamano // 4096)
                medidos = procesos.pesos_mapeados(os.getpid(), "ollama")
        self.assertEqual([(Path(r).name, b) for r, b in medidos.items() if Path(carpeta).name in r],
                         [("prueba.gguf", tamano)])

    def test_un_proceso_que_no_existe_no_vale_cero(self):
        with mock.patch.object(procesos, "descendientes", return_value={2**30}):
            self.assertIsNone(procesos.pesos_mapeados(2**30, "ollama"))
            self.assertEqual(procesos.pesos_mapeados(2**30, "llamacpp"), {})


class TestMemoriaDeOllama(unittest.TestCase):
    """Los casos de `memoria_ollama.json` valen también para la barra (`MemoriaModelosBarraTests`): las dos cuentas dan
    la misma cifra."""

    def _ram(self, caso: dict, motor: str) -> float | None:
        from gestor_modelos import estado
        arbol = {p["pid"]: p for p in caso["procesos"]}

        def descendientes(pid):
            return {pid}.union(*(descendientes(p) for p in arbol if arbol[p]["padre"] == pid))

        def rusage(pid):
            huella = arbol[pid]["huella_gib"]
            return None if huella is None else _buf(round(huella * 1024**3))

        def mapeados(pid):
            pesos = arbol[pid]["pesos_gib"]
            return None if pesos is None else {ruta: round(gib * 1024**3) for ruta, gib in pesos.items()}

        spec = {"motor": motor, "pesos_gib": 5.0, "motores": {}}
        puertos = {11 + n: pid for n, pid in enumerate(caso["servidores"])}
        with mock.patch.multiple(procesos, descendientes=descendientes, _raiz_del_grupo=lambda pid: pid,
                                 _rusage=rusage, _pesos_mapeados_de=mapeados, escucha=lambda p: True), \
                mock.patch.multiple(estado, catalogo=lambda: {"orca": spec}, _pids_de=lambda p: puertos,
                                    instancias=lambda: {f"i{p}": (p - 10, p) for p in puertos},
                                    _json_local=lambda p, ruta: {"modelo": "orca"}, opciones_contexto=lambda s: []), \
                mock.patch.multiple(memoria, catalogo=lambda: {"orca": spec}, _kv_en_uso=lambda puerto: None):
            return estado.estado_menu()["modelos"][0]["ram_gib"]

    def test_los_mismos_casos_que_la_barra(self):
        datos = json.loads((Path(__file__).parent / "fixtures/memoria_ollama.json").read_text(encoding="utf-8"))
        for caso in datos["casos"]:
            with self.subTest(caso["nombre"]):
                self.assertEqual(self._ram(caso, datos["motor"]), caso["ram_gib"])


class TestMemoriaDelMenu(unittest.TestCase):
    """`estado_menu` da la memoria real de cada modelo: su huella más los pesos mapeados, y nada si falta un dato."""

    ORCA = {"motor": "llamacpp", "pesos_gib": 5.0, "motores": {}}

    def _modelo(self, spec: dict, huellas: dict) -> tuple[dict, dict]:
        from types import SimpleNamespace

        from gestor_modelos import estado
        falso = SimpleNamespace(escucha=lambda p: True, inicio=lambda pid: 1, wired_gib=lambda: 1.0,
                                huella_motor_gib=lambda pid, motor=None: huellas.get(pid),
                                pesos_mapeados=procesos.pesos_mapeados, ram_total_gib=lambda: 128,
                                memoria_usada_gib=lambda: 40.0, presion_memoria=lambda: 1)
        with mock.patch.object(estado, "catalogo", lambda: {"orca": spec}), \
                mock.patch.object(estado, "instancias", lambda: {"omp": (1, 11), "hermes": (2, 12)}), \
                mock.patch.object(estado, "_proc", falso), \
                mock.patch.object(estado, "_pids_de", lambda puertos: {11: 101, 12: 102}), \
                mock.patch.object(estado, "_json_local", lambda p, ruta: {"modelo": "orca"}), \
                mock.patch.object(estado, "opciones_contexto", lambda s: []), \
                mock.patch.object(memoria, "catalogo", lambda: {"orca": spec}), \
                mock.patch.object(memoria, "_kv_en_uso", lambda puerto: None):
            return estado.estado_menu()["modelos"][0], memoria.en_vivo()["modelos"]["orca"]

    def test_los_pesos_mapeados_cuentan_una_vez(self):
        ficha, vivo = self._modelo(self.ORCA, {101: 0.6, 102: 0.8})
        self.assertEqual(ficha["ram_gib"], 6.4)
        self.assertAlmostEqual(ficha["huella_gib"], 1.4)
        # La reserva de los chats suma los pesos por su cuenta: recibe la huella sola.
        self.assertAlmostEqual(vivo["huella_gib"], 1.4)

    def test_los_motores_que_copian_los_pesos_no_los_suman(self):
        self.assertEqual(self._modelo({**self.ORCA, "motor": "omlx"}, {101: 6.0, 102: 6.0})[0]["ram_gib"], 12.0)
        sin_mmap = {**self.ORCA, "extra_args": ["--no-mmap"]}
        self.assertEqual(self._modelo(sin_mmap, {101: 6.0, 102: 6.0})[0]["ram_gib"], 12.0)

    def test_una_instancia_sin_medir_deja_el_modelo_sin_dato(self):
        ficha, _ = self._modelo(self.ORCA, {101: 0.6})
        self.assertTrue(ficha["activo"])
        self.assertIsNone(ficha["ram_gib"])


class TestArbolDesdeElFrontal(unittest.TestCase):
    def test_megakernel_suma_desde_el_lider_del_grupo(self):
        # Lanzador en su propia sesión (como lo arranca el gestor) con dos hijos: «frontal» (el que escucha) y «motor».
        codigo = ("import subprocess, sys, time\n"
                  "f = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)'])\n"
                  "m = subprocess.Popen([sys.executable, '-c', 'x = bytearray(64 << 20); import time; time.sleep(30)'])\n"
                  "print(f.pid, m.pid, flush=True); time.sleep(30)\n")
        lanzador = subprocess.Popen([sys.executable, "-c", codigo], stdout=subprocess.PIPE, text=True,
                                    start_new_session=True)
        try:
            frontal, motor = map(int, lanzador.stdout.readline().split())
            self.assertEqual(procesos._raiz_del_grupo(frontal), lanzador.pid)
            fin = time.monotonic() + 10   # el motor dice su PID antes de haber pedido la memoria
            while not (arbol := procesos.huella_motor_gib(frontal, "megakernel")) and time.monotonic() < fin:
                time.sleep(0.05)
            solo = procesos.huella_gib(frontal)
            self.assertGreater(arbol, solo)   # incluye el motor (64 MiB) y el lanzador, no solo el frontal
        finally:
            os.killpg(lanzador.pid, 9)
            lanzador.wait()


class TestSinCalibrar(unittest.TestCase):
    def test_no_anota_magnitude(self):
        with mock.patch.object(memoria.util, "guardar_json") as guardar, \
                mock.patch.object(memoria, "modelo", return_value={"origen": "estimado"}):
            self.assertEqual(memoria.anotar("qwen3.8-flash-next", "magnitude", 32768, 0.1), {"origen": "estimado"})
            memoria.observar("qwen3.8-flash-next", "magnitude", 32768, 0.1)
        guardar.assert_not_called()


if __name__ == "__main__":
    unittest.main()
