# portabilidad: fixture sintético — motores, puertos y errores de mentira para probar el humo
"""El humo repite la prueba en otro puerto si alguien se adelanta, no da por buena la respuesta de otro proceso, no tapa un
motor que se cae y aplaza lo que no es culpa suya (puerto, memoria, disco o red) sin marcar mala la versión."""
from __future__ import annotations

import errno
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

import motores_prueba
from gestor_modelos import (adaptador_omlx, causas_ajenas, claves_motor, comparativa_motores, humo_motores, lanzador_sushi,
                            rutas)

# Un servidor que ofrece DATOS y hace AL_GENERAR cuando le piden texto.
SERVIDOR = """import http.server, json, os, subprocess, sys, time
puerto = int(sys.argv[sys.argv.index("--puerto") + 1])
class API(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(DATOS).encode())
    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        AL_GENERAR
    def log_message(self, *_):
        pass
http.server.HTTPServer(("127.0.0.1", puerto), API).serve_forever()
"""
# Un motor que informa bien de su versión y sus opciones, pero se cierra mientras carga.
MOTOR_ROTO = """#!/bin/sh
case "$1" in
  --version) echo "1.0 build 1, commit abcdef0"; exit 0;;
  --help) echo "--no-update-check --ssd-budget-gb --model-dir --log-file --lora-scaled --lora-init-without-apply \\
--cache-type-k --flash-attn --api-key-file --no-webui --no-slots --parallel"; exit 0;;
esac
sleep 3
exit 9
"""
UN_MODELO = '{"data": [{"id": "m"}]}'


def servidor(datos: str = UN_MODELO, al_generar: str = "os._exit(1)") -> str:
    return SERVIDOR.replace("DATOS", datos).replace("AL_GENERAR", al_generar)


class Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("la prueba de humo requiere GESTOR_PRUEBA")
        self.base = tempfile.mkdtemp(prefix="humo-puerto-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.base, True)

    def ocupar(self, puerto: int, datos: str = UN_MODELO) -> subprocess.Popen:
        """Otro proceso contesta en el puerto."""
        ajeno = subprocess.Popen([sys.executable, "-c", servidor(datos), "--puerto", str(puerto)], start_new_session=True)
        self.addCleanup(ajeno.wait)
        self.addCleanup(ajeno.kill)
        limite = time.monotonic() + 30
        while not causas_ajenas.procesos.escucha(puerto) and time.monotonic() < limite:
            time.sleep(0.05)
        return ajeno

    def con_el_primero_ocupado(self, datos: str = UN_MODELO):
        """El primer puerto que elige la prueba lo toma otro proceso antes de que el motor lo abra."""
        self.elegidos = []

        def elegir(excluir=()):
            puerto = causas_ajenas.puerto_libre(excluir)
            if not self.elegidos:
                self.ocupar(puerto, datos)
            self.elegidos.append(puerto)
            return puerto
        return elegir

    def chat(self, codigo: str) -> tuple[str, str]:
        self.puertos = []

        def intento(puerto: int) -> tuple[str, str]:
            self.puertos.append(puerto)
            fallo, texto = humo_motores._turno_de_chat(
                "falso", "Falso", [sys.executable, "-c", codigo, "--puerto", str(puerto)],
                {"PATH": "/usr/bin:/bin"}, self.base, puerto, "m", "p")
            return fallo or ("ok", texto)
        return humo_motores._con_puerto("Falso", intento, "no hay puerto libre")


class TestPuerto(Base):
    def test_un_motor_que_muere_porque_le_quitan_el_puerto_se_prueba_en_otro(self):
        sano = servidor(al_generar='self.send_response(200); self.end_headers(); self.wfile.write(json.dumps('
                                   '{"model": "m", "choices": [{"message": {"content": "hola"}}]}).encode())')
        with mock.patch.object(humo_motores, "_puerto", self.con_el_primero_ocupado()):
            self.assertEqual(self.chat(sano), ("ok", "hola"))
        self.assertEqual(len(set(self.puertos)), 2)

    def test_la_respuesta_de_otro_proceso_no_da_por_bueno_un_motor_roto(self):
        raiz = Path(self.base) / "1.0"
        (raiz / "ComfyUI").mkdir(parents=True)
        motor = raiz / "motor"
        motor.write_text(MOTOR_ROTO, encoding="utf-8")
        motor.chmod(0o755)
        pesos = Path(self.base) / "pesos"
        pesos.touch()
        fixture = mock.Mock(modelo="m", prompt="p", revision="r" * 40)
        fixture.ruta_modelo.return_value = fixture.ruta_archivo.return_value = str(pesos)
        entorno = {"PATH": "/usr/bin:/bin"}
        humos = {"oMLX": humo_motores._omlx, "Sushi": humo_motores._sushi, "Prism": humo_motores._llamacpp_prism,
                 "Ollama": humo_motores._ollama, "ComfyUI": humo_motores._comfyui}
        for nombre, humo in humos.items():
            with self.subTest(nombre), \
                    mock.patch.object(humo_motores, "_puerto", self.con_el_primero_ocupado('{"data": [], "devices": []}')), \
                    mock.patch.object(humo_motores, "_cargar_fixture", return_value=(fixture, None)), \
                    mock.patch.object(humo_motores, "verificar_cli_ollama", return_value=("ok", "")), \
                    mock.patch.object(rutas, "exigir_nvme"), \
                    mock.patch.object(rutas, "OMLX_SMOKE", os.path.join(self.base, "omlx")), \
                    mock.patch.object(adaptador_omlx, "entorno_omlx", return_value=dict(entorno)), \
                    mock.patch.object(lanzador_sushi, "entorno_servidor", return_value=dict(entorno)):
                estado, detalle = humo(str(motor), str(raiz))
                self.assertEqual(estado, "fallo", detalle)
                self.assertRegex(detalle, f"^{nombre} (terminó|salió)")
                self.assertEqual(len(self.elegidos), 2)

    def test_un_hijo_suelto_del_motor_no_es_otro_proceso_y_se_cierra(self):
        deja_un_hijo = ("import subprocess, sys, time\n"
                        "subprocess.Popen([sys.executable, '-m', 'http.server', sys.argv[2], '--bind', '127.0.0.1'])\n"
                        "time.sleep(2)\nsys.exit(3)\n")
        self.assertEqual(self.chat(deja_un_hijo), ("fallo", "Falso terminó durante el arranque (3)"))
        self.assertEqual(len(self.puertos), 1)
        self.assertEqual(causas_ajenas.procesos.oyentes(self.puertos[0]), [])

    def test_un_motor_que_muere_y_deja_a_su_hijo_con_el_puerto_no_ha_perdido_el_puerto(self):
        puerto = causas_ajenas.puerto_libre()
        motor = subprocess.Popen(
            [sys.executable, "-c", "import socket, subprocess, sys\ns = socket.socket()\n"
             "s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)\n"
             f"s.bind(('127.0.0.1', {puerto}))\ns.listen(1)\n"
             "subprocess.Popen(['/bin/sleep', '60'], pass_fds=[s.fileno()])\nsys.exit(3)"], start_new_session=True)
        self.addCleanup(causas_ajenas.cerrar, motor)
        motor.wait(timeout=30)
        self.assertTrue(causas_ajenas.procesos.escucha(puerto))
        self.assertEqual(causas_ajenas.Vigia(motor, puerto).salida(), 3)

    def test_un_motor_que_se_cierra_solo_falla_a_la_primera(self):
        self.assertEqual(self.chat("raise SystemExit(1)"), ("fallo", "Falso terminó durante el arranque (1)"))
        self.assertEqual(len(self.puertos), 1)

    def test_si_quien_lo_tomo_ya_se_fue_se_repite_pero_no_sin_fin(self):
        choca = "raise SystemExit('[Errno 48] Address already in use')"
        estado, detalle = self.chat(choca)
        self.assertEqual((estado, len(set(self.puertos))), ("fallo", causas_ajenas.SIN_DUENO_MAXIMO), detalle)

    def test_con_todo_el_bloque_ocupado_se_aplaza(self):
        for puerto in causas_ajenas.puertos_prueba.rango():
            ocupado = socket.socket()
            self.addCleanup(ocupado.close)
            ocupado.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            ocupado.bind(("127.0.0.1", puerto))
            ocupado.listen(1)
        self.assertEqual(self.chat("raise SystemExit(1)"), ("aplazada", "no hay puerto libre"))
        self.assertEqual(self.puertos, [])

    def test_cada_puerto_se_intenta_una_sola_vez(self):
        intentos = []

        def intento(puerto: int):
            intentos.append(puerto)
            raise causas_ajenas.PuertoTomado
        self.assertEqual(causas_ajenas.con_puerto("X", intento)[0], "aplazada")
        self.assertEqual(sorted(intentos), sorted(set(intentos)))
        self.assertLessEqual(len(intentos), len(causas_ajenas.puertos_prueba.rango()))

    def test_las_pruebas_con_un_modelo_real_tambien_cambian_de_puerto(self):
        guion = Path(self.base) / "servidor.py"
        guion.write_text("#!" + sys.executable + "\n" + servidor(
            al_generar='self.send_response(200); self.end_headers(); self.wfile.write(json.dumps({"choices": '
                       '[{"message": {"content": "hola"}}], "usage": {"completion_tokens": 3}}).encode())'), encoding="utf-8")
        roto = "import sys, time; time.sleep(3); sys.exit(4)"
        for orden, esperado in (([sys.executable, str(guion)], "ok"), ([sys.executable, "-c", roto], "fallo")):
            with self.subTest(esperado), mock.patch.object(motores_prueba, "ACCESO", "/no/existe"), \
                    mock.patch.object(motores_prueba, "cancelada", return_value=False), \
                    mock.patch.object(motores_prueba, "_puerto_libre", self.con_el_primero_ocupado()):
                estado, detalle, _ = motores_prueba._ejecutar(orden, "m", {}, "falso", None, 8)
                self.assertEqual(estado, esperado, detalle)
                self.assertEqual(len(self.elegidos), 2)

    def test_la_prueba_de_un_motor_de_imagen_no_se_cree_la_respuesta_de_otro(self):
        roto = Path(self.base) / "servidor"
        roto.write_text(MOTOR_ROTO, encoding="utf-8")
        roto.chmod(0o755)
        with mock.patch.object(motores_prueba, "SERVIDOR", str(roto)), \
                mock.patch.object(motores_prueba, "ACCESO", "/no/existe"), \
                mock.patch.object(motores_prueba, "nadie_trabajando", return_value=(True, "")), \
                mock.patch.object(motores_prueba, "cancelada", return_value=False), \
                mock.patch.object(motores_prueba, "_puerto_libre", self.con_el_primero_ocupado()):
            os.makedirs(os.path.dirname(motores_prueba.REGISTRO), exist_ok=True)
            estado, detalle, _ = motores_prueba.probar_imagen_spec.__wrapped__({"motor": "sd-cpp"}, "m")
        self.assertEqual(estado, "fallo")
        self.assertIn("el servidor salió con 9", detalle)
        self.assertEqual(len(self.elegidos), 2)

    def test_la_comparativa_no_culpa_al_motor_de_un_puerto_tomado(self):
        elegir = self.con_el_primero_ocupado()
        spec = {"motores": {"mtplx": {"repo": "a/b", "pesos_gib": 1}}, "contexto": 4096}
        with mock.patch.object(causas_ajenas, "puerto_libre", return_value=elegir()):
            r = comparativa_motores.medir_motor(
                "m", spec, "mtplx", dormir=lambda _s: None, almacenamiento_conectado_fn=lambda: True,
                memoria_fn=lambda: {"disponible_gib": 60}, anotar_fn=lambda *a: None,
                arrancar=lambda *a: subprocess.Popen(["/bin/sleep", "30"], start_new_session=True))
        self.assertEqual((r["ajeno"], r["motivo"]), (True, "otro proceso tiene el puerto de la prueba"))


class TestCausas(Base):
    def test_un_motor_que_se_cae_al_generar_es_un_fallo_y_no_un_corte_de_red(self):
        for al_generar in ("os._exit(1)", "self.connection.close(); os._exit(1)"):
            with self.subTest(al_generar):
                self.assertEqual(self.chat(servidor(al_generar=al_generar))[0], "fallo")
                self.assertEqual(len(self.puertos), 1)

    def test_lo_que_el_motor_deja_escrito_al_cerrarse_cuenta(self):
        for texto, estado in (("OSError: [Errno 28] No space left on device", "aplazada"), ("MemoryError", "aplazada"),
                              ("ImportError: sin_reducir", "fallo")):
            with self.subTest(texto):
                self.assertEqual(self.chat(f"raise SystemExit({texto!r})")[0], estado)

    def test_un_cierre_forzoso_solo_se_aplaza_si_falta_memoria(self):
        for presion, estado in ((4, "aplazada"), (1, "fallo"), (None, "fallo")):
            with self.subTest(presion), mock.patch.object(causas_ajenas.procesos, "presion_memoria", return_value=presion):
                self.assertEqual(self.chat("import os; os.kill(os.getpid(), 9)")[0], estado)

    def test_memoria_disco_y_red_se_aplazan_y_lo_demas_no(self):
        for error, estado in (
            (OSError(errno.ENOSPC, "No space left on device"), "aplazada"),
            (OSError(errno.ENOMEM, "Cannot allocate memory"), "aplazada"),
            (MemoryError(), "aplazada"),
            (urllib.error.URLError(OSError(errno.ENETUNREACH, "Network is unreachable")), "aplazada"),
            (OSError(errno.EACCES, "Permission denied"), "fallo"),
            (ConnectionResetError(errno.ECONNRESET, "Connection reset by peer"), "fallo"),
            (urllib.error.URLError(ConnectionRefusedError(errno.ECONNREFUSED, "Connection refused")), "fallo"),
        ):
            with self.subTest(repr(error)):
                self.assertEqual(causas_ajenas.resultado("no completó la prueba", error=error)[0], estado)

    def test_un_error_del_almacenamiento_no_se_convierte_en_un_fallo_del_motor(self):
        with mock.patch.object(humo_motores, "_probar", side_effect=OSError(errno.EROFS, "Read-only file system")):
            self.assertRaises(OSError, humo_motores.probar, "omlx", "/x/omlx")
        with mock.patch.object(humo_motores, "_probar", side_effect=OSError(errno.ENOSPC, "No space left on device")):
            self.assertEqual(humo_motores.probar("omlx", "/x/omlx")[0], "aplazada")

    def test_la_clave_de_un_motor_no_empieza_por_guion(self):
        puerto, env = causas_ajenas.puerto_libre(), {}
        self.addCleanup(claves_motor.borrar_token, puerto)
        with mock.patch.object(claves_motor.secrets, "token_urlsafe", return_value="--clave-x"):
            claves_motor.proteger(["/x/mkserve", "--port", str(puerto)], "megakernel", env)
        self.assertEqual(list(env.values())[0], "clave-x")


if __name__ == "__main__":
    unittest.main()
