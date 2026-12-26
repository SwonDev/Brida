"""`brida-red` mantiene montados los volúmenes de red configurados en Brida.

Sin red ni montajes reales: se sustituyen la tabla de montajes, la sonda TCP y el montaje por dobles, y la
configuración y el estado van a una carpeta temporal.
"""
from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path


def _ruta_agente() -> Path:
    return Path(__file__).resolve().parents[2] / "bin" / "brida-red"


def _cargar(config: Path, estado: Path):
    os.environ["BRIDA_ALMACENAMIENTO_CONFIG"] = str(config)
    os.environ["BRIDA_RED_ESTADO"] = str(estado)
    cargador = importlib.machinery.SourceFileLoader("brida_red_prueba", str(_ruta_agente()))
    spec = importlib.util.spec_from_loader("brida_red_prueba", cargador)
    modulo = importlib.util.module_from_spec(spec)
    cargador.exec_module(modulo)
    return modulo


MOUNT_SMB = "//usuario@192.0.2.10/DatosPrueba on /Volumes/DatosPrueba (smbfs, nodev, nosuid, mounted by x)"


class PruebaBridaRed(unittest.TestCase):
    def setUp(self):
        self._previo = {k: os.environ.get(k) for k in ("BRIDA_ALMACENAMIENTO_CONFIG", "BRIDA_RED_ESTADO")}
        self.tmp = tempfile.TemporaryDirectory()
        base = Path(self.tmp.name)
        self.config, self.estado = base / "almacenamiento.json", base / "estado"
        self.red = _cargar(self.config, self.estado)
        self.montajes: list[str] = []
        self.responde = True
        self.montados: list[str] = []
        self.montar_real, self.analizar_real, self.alcanzar_real = self.red.montar, self.red.montajes_de_red, self.red.alcanzar
        self.red.alcanzar = lambda host, puerto: self.redes if self.responde else None
        self.redes = ["casa"]
        self.red.montajes_de_red = self._montajes

        def montar(vol):
            self.montados.append(vol["id"])
            self.montajes.append(MOUNT_SMB)
            return True, "ok"
        self.red.montar = montar

    def tearDown(self):
        for clave, valor in self._previo.items():
            if valor is None:
                os.environ.pop(clave, None)
            else:
                os.environ[clave] = valor
        self.tmp.cleanup()

    def _montajes(self):
        # Analizador real de la tabla de montajes sobre una salida simulada de /sbin/mount.
        import subprocess
        original = subprocess.run
        subprocess.run = lambda *a, **k: type("R", (), {"stdout": "\n".join(self.montajes)})()
        try:
            return self.analizar_real()
        finally:
            subprocess.run = original

    def _escribir(self, troncal_id: str, ruta: str = "/Volumes/DatosPrueba", extra=None):
        datos = {"version": 1, "troncal": {"ruta": ruta, "uuid": troncal_id}, "adicionales": extra or []}
        self.config.write_text(json.dumps(datos), encoding="utf-8")
        if not (self.estado / "estado.json").exists():   # ya se conectó antes en la red de casa
            self.estado.mkdir(exist_ok=True)
            (self.estado / "estado.json").write_text(json.dumps({"volumenes": {troncal_id: {"redes": ["casa"]}}}), encoding="utf-8")

    def _estado(self):
        return json.loads((self.estado / "estado.json").read_text(encoding="utf-8"))["volumenes"]

    def test_sin_configuracion_no_hace_nada(self):
        self.assertEqual(self.red.pasada(False), 0)
        self.assertFalse((self.estado / "estado.json").exists())
        self.assertEqual(self.montados, [])

    def test_troncal_con_uuid_de_disco_se_ignora(self):
        self._escribir("0DD1FC51-0000-0000-0000-000000000000")
        self.red.pasada(False)
        self.assertEqual(self.montados, [])
        self.assertEqual(self._estado(), {})

    def test_ya_montado_no_remonta_aunque_cambien_las_mayusculas(self):
        self.montajes.append(MOUNT_SMB)
        self._escribir("red:smbfs://192.0.2.10/datosprueba")
        self.red.pasada(False)
        self.assertEqual(self.montados, [])
        self.assertEqual(self._estado()["red:smbfs://192.0.2.10/datosprueba"]["situacion"], "montado")

    def test_desmontado_y_anfitrion_presente_lo_monta(self):
        self._escribir("red:smbfs://192.0.2.10/DatosPrueba")
        self.red.pasada(False)
        self.assertEqual(self.montados, ["red:smbfs://192.0.2.10/DatosPrueba"])
        self.assertEqual(self._estado()["red:smbfs://192.0.2.10/DatosPrueba"]["situacion"], "montado")

    def test_en_otra_red_no_se_monta_hasta_que_la_persona_lo_haga_una_vez(self):
        ident = "red:smbfs://192.0.2.10/DatosPrueba"
        self._escribir(ident)
        self.redes = ["cafetería"]
        for _ in range(2):
            self.red.pasada(False)
        self.assertEqual(self.montados, [])
        self.assertEqual((self._estado()[ident]["situacion"], self._estado()[ident]["redes"]), ("otra_red", ["casa"]))
        self.assertEqual((self.estado / "brida-red.log").read_text(encoding="utf-8").count("en esta red"), 1)
        self.montajes.append(MOUNT_SMB)   # lo conecta desde el Finder
        self.red.pasada(False)
        self.montajes.clear()
        self.red.pasada(False)
        self.assertEqual(self.montados, [ident])
        self.assertEqual(self._estado()[ident]["redes"], ["casa", "cafetería"])

    def test_sin_ninguna_red_conocida_no_monta(self):
        ident = "red:smbfs://192.0.2.10/DatosPrueba"
        self.estado.mkdir()
        (self.estado / "estado.json").write_text(json.dumps({"volumenes": {ident: {"situacion": "sin_respuesta"}}}), encoding="utf-8")
        self._escribir(ident)
        for self.redes in (["casa"], []):
            self.red.pasada(False)
        self.assertEqual(self.montados, [])

    def test_la_red_se_reconoce_por_direcciones_fisicas_o_por_el_tunel(self):
        rutas = {"192.0.2.10": "  interface: en0\n", "198.51.100.7": "    gateway: 192.0.2.1\n  interface: en0\n",
                 "203.0.113.5": "  interface: utun4\n", "default": "    gateway: 192.0.2.1\n  interface: en0\n"}
        fisicas = {"192.0.2.10": "0:1a:2b:3c:4d:5e", "192.0.2.1": "a0:b1:c2:d3:e4:f5"}
        self.red._salida = lambda orden, *resto: (
            rutas[resto[-1]] if orden == "/sbin/route" else f"? ({resto[-1]}) at {fisicas[resto[-1]]} on en0 ifscope [ethernet]\n")
        vecino, detras, tunel, sin_v4 = (self.red.redes_hasta(remota, "192.0.2.99") for remota in (*list(rutas)[:3], None))
        self.assertEqual((len(vecino), len(detras), len(tunel)), (2, 1, 1))
        self.assertEqual(vecino[1:], detras)
        self.assertEqual(sin_v4, detras)
        self.assertFalse(set(tunel) & set(vecino))
        self.assertNotIn("1a:2b", " ".join(vecino))
        self.assertNotEqual(tunel, self.red.redes_hasta("203.0.113.5", "192.0.2.98"))

    def test_alcanzar_un_servidor_de_este_mac(self):
        import socket
        with socket.create_server(("127.0.0.1", 0)) as servidor:
            puerto = servidor.getsockname()[1]
            self.assertEqual(self.alcanzar_real("127.0.0.1", puerto), self.red.redes_hasta("127.0.0.1", "127.0.0.1"))
        self.assertIsNone(self.alcanzar_real("127.0.0.1", puerto))

    def test_anfitrion_ausente_no_intenta_montar(self):
        self.responde = False
        self._escribir("red:smbfs://192.0.2.10/DatosPrueba")
        self.red.pasada(False)
        self.assertEqual(self.montados, [])
        self.assertEqual(self._estado()["red:smbfs://192.0.2.10/DatosPrueba"]["situacion"], "sin_respuesta")

    def test_fallo_espera_antes_de_reintentar(self):
        intentos = []
        self.red.montar = lambda vol: (intentos.append(1), (False, "denegado"))[1]
        self._escribir("red:smbfs://192.0.2.10/DatosPrueba")
        self.red.pasada(False)
        self.red.pasada(False)
        self.assertEqual(len(intentos), 1)
        registro = self._estado()["red:smbfs://192.0.2.10/DatosPrueba"]
        self.assertEqual(registro["fallos"], 1)
        self.assertEqual(registro["situacion"], "esperando")

    def test_url_de_montaje_usa_la_forma_de_la_ruta(self):
        import subprocess
        llamadas, original = [], subprocess.run
        subprocess.run = lambda args, **k: (llamadas.append(args),
                                            type("R", (), {"returncode": 0, "stdout": "", "stderr": ""})())[1]
        try:
            self.montar_real({"tipo": "smbfs", "host": "192.0.2.10", "recurso": "datosprueba",
                              "ruta": "/Volumes/DatosPrueba", "id": "x"})
        finally:
            subprocess.run = original
        self.assertEqual(llamadas[0][-1], "smb://192.0.2.10/DatosPrueba")
        # La URL va como argumento, no dentro del código AppleScript.
        self.assertNotIn("192.0.2.10", llamadas[0][2])

    def test_analiza_nfs_y_descarta_discos_locales(self):
        self.montajes[:] = ["/dev/disk3s1 on /System/Volumes/Data (apfs, local)",
                            "servidor:/exports/datos on /Volumes/datos (nfs, nodev)", MOUNT_SMB]
        montajes = self._montajes()
        self.assertEqual([(m["tipo"], m["host"], m["recurso"]) for m in montajes],
                         [("nfs", "servidor", "exports/datos"), ("smbfs", "192.0.2.10", "DatosPrueba")])

    def test_tras_tres_fallos_se_pausa_hasta_que_vuelva_el_anfitrion(self):
        intentos = []
        self.red.montar = lambda vol: (intentos.append(1), (False, "denegado"))[1]
        self.red.ESPERAS_S = (0, 0)  # sin espera entre intentos para la prueba
        self._escribir("red:smbfs://192.0.2.10/DatosPrueba")
        for _ in range(5):
            self.red.pasada(False)
        self.assertEqual(len(intentos), self.red.MAX_FALLOS)
        self.assertEqual(self._estado()["red:smbfs://192.0.2.10/DatosPrueba"]["situacion"], "pausado")
        self.responde = False  # cable desconectado…
        self.red.pasada(False)
        self.responde = True   # …y reconectado: vuelve a intentarlo
        self.red.pasada(False)
        self.assertEqual(len(intentos), self.red.MAX_FALLOS + 1)

    def test_identificador_con_credenciales_se_descarta_sin_registrarlo(self):
        self._escribir("red:smbfs://usuario:secreto@192.0.2.10/DatosPrueba")
        self.red.pasada(False)
        self.assertEqual(self.montados, [])
        registro = (self.estado / "brida-red.log").read_text(encoding="utf-8")
        self.assertNotIn("secreto", registro)
        self.assertNotIn("secreto", (self.estado / "estado.json").read_text(encoding="utf-8"))

    def test_puerto_explicito_se_sondea_y_no_impide_reconocer_el_montaje(self):
        sondas = []
        self.red.alcanzar = lambda host, puerto: (sondas.append((host, puerto)), self.redes)[1]
        self.montajes.append(MOUNT_SMB)
        self._escribir("red:smbfs://192.0.2.10:445/DatosPrueba")
        self.red.pasada(False)
        self.assertEqual(self.montados, [])
        self.assertEqual(self._estado()["red:smbfs://192.0.2.10:445/DatosPrueba"]["situacion"], "montado")

    def test_una_sola_pasada_a_la_vez(self):
        import fcntl
        self._escribir("red:smbfs://192.0.2.10/DatosPrueba")
        os.makedirs(self.estado, exist_ok=True)
        with open(self.red.CANDADO, "a") as otro:
            fcntl.flock(otro, fcntl.LOCK_EX)
            self.assertEqual(self.red.principal([]), 0)
        self.assertEqual(self.montados, [])

if __name__ == "__main__":
    unittest.main()
