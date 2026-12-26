"""Cada prueba cubre un ataque o un fallo del diario."""

from __future__ import annotations

import fcntl
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import types
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import aprovision_contrato as ac  # noqa: E402
from gestor_modelos import aprovision_journal as aj  # noqa: E402
from gestor_modelos import rutas  # noqa: E402

HIJO_CARRERA = """
import json, os, sys, time
from gestor_modelos import aprovision_journal as aj
ruta, salida_, destino = sys.argv[1], sys.argv[2], sys.argv[3]
while not os.path.exists(ruta + ".ya"):
    time.sleep(0.005)
try:
    aj.registrar_transicion(ruta, "m", "ausente", destino)
    resultado = "ok"
except aj.ErrorContrato as error:
    resultado = error.codigo
with open(salida_, "w") as fh:
    fh.write(resultado)
"""

HIJO_CERROJO = """
import fcntl, os, sys, time
fd = os.open(sys.argv[1] + ".lock", os.O_RDWR | os.O_CREAT, 0o600)
fcntl.flock(fd, fcntl.LOCK_EX)
open(sys.argv[2], "w").close()
time.sleep(30)
"""

HIJO_ESCRITOR = """
import sys
from gestor_modelos import aprovision_journal as aj
print(aj.registrar_cambio(sys.argv[1], "m", sys.argv[2])["secuencia"])
"""


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="aprovision-journal-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.ruta = os.path.join(self.dir, "journal.jsonl")

    def codigo(self, funcion, *args, **kwargs):
        with self.assertRaises(ac.ErrorContrato) as ctx:  # cualquier otra excepción hace fallar la prueba
            funcion(*args, **kwargs)
        return ctx.exception.codigo

    def secuencias(self):
        return [r["secuencia"] for r in aj.leer_journal(self.ruta)]

    def anadir(self, crudo: bytes):
        with open(self.ruta, "ab") as salida:
            salida.write(crudo)

    def hijo(self, cuerpo: str, *args) -> subprocess.Popen:
        script = os.path.join(self.dir, f"hijo-{len(os.listdir(self.dir))}.py")
        with open(script, "w", encoding="utf-8") as salida:
            salida.write(cuerpo)
        entorno = {**os.environ, "PYTHONPATH": LIB, "PYTHONDONTWRITEBYTECODE": "1"}
        return subprocess.Popen([sys.executable, script, *args], env=entorno, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, text=True)

    def esperar(self, ruta: str) -> bool:
        limite = time.monotonic() + 20
        while not os.path.exists(ruta) and time.monotonic() < limite:
            time.sleep(0.01)
        return os.path.exists(ruta)

    def apartados(self):
        return sorted(n for n in os.listdir(self.dir) if ".corrupto-" in n)


class TestCoherencia(Base):
    def test_de_incoherente_y_doble_alta_rechazados_y_el_journal_sigue_legible(self):
        self.assertEqual(aj.registrar_transicion(self.ruta, "m", None, "ausente")["secuencia"], 1)
        self.assertEqual(self.codigo(aj.registrar_transicion, self.ruta, "m", "lista", "descargando"),
                         "transicion_incoherente")
        self.assertEqual(self.codigo(aj.registrar_transicion, self.ruta, "m", None, "planificada"),
                         "transicion_incoherente")
        self.assertEqual(self.secuencias(), [1])
        self.assertEqual(aj.estado_vigente(self.ruta)["m"]["estado"], "ausente")

    def test_registrar_cambio_idempotente_y_reintento_tras_corte_antes_del_acuse(self):
        self.assertEqual(aj.registrar_cambio(self.ruta, "m", "planificada")["de"], None)
        self.assertIsNone(aj.registrar_cambio(self.ruta, "m", "planificada"), "ya está en «a»")
        original = aj._anexar

        def corte(ruta, linea):
            original(ruta, linea)
            raise OSError(5, "corte tras el fsync y antes del acuse")

        with mock.patch.object(aj, "_anexar", corte), self.assertRaises(OSError):
            aj.registrar_cambio(self.ruta, "m", "descargando", clave_idempotencia="job-1:intento-1")
        self.assertIsNone(aj.registrar_cambio(self.ruta, "m", "descargando", clave_idempotencia="job-1:intento-1"))
        self.assertEqual(self.secuencias(), [1, 2], "el reintento con la misma clave no duplica")
        self.assertEqual(self.codigo(aj.registrar_cambio, self.ruta, "m", "preparada",
                                     clave_idempotencia="job-1:intento-1"), "clave_reutilizada")
        aj.registrar_cambio(self.ruta, "m", "preparada")
        self.assertIsNone(aj.registrar_cambio(self.ruta, "m", "descargando", clave_idempotencia="job-1:intento-1"),
                          "un reintento tardío con la clave ya registrada no devuelve el elemento a «descargando»")
        self.assertEqual(self.secuencias(), [1, 2, 3])

    def test_tabla_de_transiciones(self):
        permitidas = [("planificada", "lista"), ("promoviendo", "lista"), ("ocupada", "lista"),
                      ("lista", "planificada"), ("fallo_reparable", "planificada"), ("retirada_por_el_usuario",
                                                                                     "planificada")]
        prohibidas = [("retirada_por_el_usuario", "lista"), ("checksum_fallido", "lista"), ("smoke", "lista"),
                      ("descargando", "lista"), ("retirada_por_el_usuario", "descargando")]
        for i, (de, a) in enumerate(permitidas + prohibidas):
            with self.subTest(de=de, a=a):
                elemento = f"p{i}"
                aj.registrar_cambio(self.ruta, elemento, "desconocido")
                aj.registrar_cambio(self.ruta, elemento, de)
                if (de, a) in permitidas:
                    self.assertEqual(aj.registrar_cambio(self.ruta, elemento, a)["a"], a)
                else:
                    self.assertEqual(self.codigo(aj.registrar_cambio, self.ruta, elemento, a), "transicion_prohibida")
                    self.assertEqual(aj.estado_vigente(self.ruta)[elemento]["estado"], de)

    def test_dos_procesos_desde_ausente_uno_gana_y_el_otro_es_incoherente(self):
        aj.registrar_cambio(self.ruta, "m", "ausente")
        salidas = [os.path.join(self.dir, f"r{i}") for i in range(2)]
        hijos = [self.hijo(HIJO_CARRERA, self.ruta, salidas[0], "descargando"),
                 self.hijo(HIJO_CARRERA, self.ruta, salidas[1], "planificada")]
        time.sleep(0.3)
        open(self.ruta + ".ya", "w").close()
        for hijo in hijos:
            hijo.communicate(timeout=30)
        resultados = sorted(Path(s).read_text() for s in salidas)
        self.assertEqual(resultados, ["ok", "transicion_incoherente"])
        self.assertEqual(self.secuencias(), [1, 2])
        self.assertIn(aj.estado_vigente(self.ruta)["m"]["estado"], ("descargando", "planificada"))


class TestEntradas(Base):
    def test_f3_entradas_hostiles_del_journal_salen_tipadas(self):
        anidado = valor = {}
        for _ in range(5000):
            valor["x"] = {}
            valor = valor["x"]
        casos = [
            ({"datos": {"s": {1, 2}}}, "tipo"), ({"datos": {"b": b"x"}}, "tipo"),
            ({"datos": {"offset": float("nan")}}, "valor"), ({"datos": {"x": float("inf")}}, "valor"),
            ({"datos": anidado}, "profundidad"), ({"motivo": "\ud800"}, "valor"), ({"datos": []}, "valor"),
            ({"intento": True}, "tipo"), ({"huella": "zz"}, "valor"), ({"datos": {c: "y" * 3000 for c in "xyz"}}, "tamano"),
            ({"ahora": "mañana por la tarde"}, "valor"), ({"job_id": "a\nb"}, "valor"), ({"plazo": -1}, "tipo"),
        ]
        for opciones, esperado in casos:
            with self.subTest(opciones=repr(opciones)[:60]):
                self.assertEqual(self.codigo(aj.registrar_cambio, self.ruta, "m", "planificada", **opciones), esperado)
        self.assertEqual(self.codigo(aj.registrar_cambio, self.ruta, 7, "planificada"), "tipo")
        self.assertEqual(self.codigo(aj.registrar_cambio, self.ruta, "m", "inventado"), "estado")
        self.assertFalse(os.path.exists(self.ruta), "nada se escribe si la entrada es inválida")

    def test_nan_en_disco_se_rechaza_al_leer(self):
        aj.registrar_cambio(self.ruta, "m", "planificada", datos={"offset": 1})
        linea = Path(self.ruta).read_text(encoding="utf-8").replace('"offset":1', '"offset":NaN').replace(
            '"secuencia":1', '"secuencia":2').replace('"de":null', '"de":"planificada"').replace(
            '"a":"planificada"', '"a":"descargando"')
        self.anadir(linea.encode())
        self.assertEqual(self.secuencias(), [1], "la última línea con NaN no se acepta")
        aj.registrar_cambio(self.ruta, "m", "descargando")
        self.assertEqual(self.secuencias(), [1, 2])
        self.assertNotIn(b"NaN", Path(self.ruta).read_bytes())

    def test_secretos_redactados_en_motivo_y_datos_con_relectura(self):
        motivo = "curl -H 'Authorization: Bearer hf_ABCDEF'"
        datos = {"token": "hf_ABC", "url": "https://u:pass@h/x?token=abc", "ok": "hf_" + "Ab3" * 12}
        registro = aj.registrar_cambio(self.ruta, "m", "planificada", motivo=motivo, datos=datos)
        aj.registrar_cambio(self.ruta, "m", "descargando", datos={"offset": 10})
        crudo = Path(self.ruta).read_text(encoding="utf-8")
        for secreto in ("hf_ABC", "ABCDEF", "u:pass@", "token=abc", "Ab3Ab3"):
            self.assertNotIn(secreto, crudo)
        self.assertEqual(registro["datos"]["token"], "[redactado]")
        self.assertEqual(self.secuencias(), [1, 2], "lo redactado se relee sin rechazos")

    def test_ids_del_journal_rechazan_y_mensajes_redactan_los_seis_tipos(self):
        from gestor_modelos.pruebas.test_aprovision_contrato import SECRETOS
        for tipo, token in SECRETOS.items():
            for campo, opciones in (("elemento", {}), ("clave_idempotencia", {"clave_idempotencia": token}),
                                    ("job_id", {"job_id": token})):
                with self.subTest(tipo=tipo, campo=campo):
                    elemento = token if campo == "elemento" else "m"
                    self.assertEqual(self.codigo(aj.registrar_cambio, self.ruta, elemento, "ausente", **opciones),
                                     "secreto")
            with self.subTest(tipo=tipo, campo="motivo y datos"):
                aj.registrar_cambio(self.ruta, f"e-{tipo}", "ausente", motivo=f"falló: {token}",
                                    datos={"salida": f"/Volumes/x/{token}", "lista": [token]})
        crudo = Path(self.ruta).read_text(encoding="utf-8")
        for token in SECRETOS.values():
            self.assertNotIn(token.split()[-1][-12:], crudo)
        self.assertEqual(len(aj.leer_journal(self.ruta)), len(SECRETOS), "lo redactado se relee sin rechazos")

    def test_credential_credencial_y_contrasena_en_el_journal(self):
        """Regresión de la redacción de secretos."""
        from gestor_modelos.pruebas.test_aprovision_contrato import ASIGNACIONES, VALOR_FALSO
        for i, (nombre, asignacion) in enumerate(ASIGNACIONES.items()):
            for campo, opciones in (("elemento", {}), ("clave_idempotencia", {"clave_idempotencia": asignacion}),
                                    ("job_id", {"job_id": asignacion})):
                with self.subTest(nombre=nombre, campo=campo):
                    elemento = asignacion if campo == "elemento" else "m"
                    self.assertEqual(self.codigo(aj.registrar_cambio, self.ruta, elemento, "ausente", **opciones),
                                     "secreto")
            with self.subTest(nombre=nombre, campo="motivo, datos y clave de datos"):
                aj.registrar_cambio(self.ruta, f"e{i}", "ausente", motivo=f"falló: {asignacion}",
                                    datos={"salida": asignacion, "lista": [asignacion], nombre: VALOR_FALSO})
        self.assertNotIn(VALOR_FALSO, Path(self.ruta).read_text(encoding="utf-8"))
        self.assertEqual(len(aj.leer_journal(self.ruta)), len(ASIGNACIONES), "lo redactado se relee sin rechazos")


class TestDisco(Base):
    def test_leer_no_escribe_y_el_registro_3_no_se_pierde(self):
        aj.registrar_cambio(self.ruta, "m", "planificada")
        aj.registrar_cambio(self.ruta, "m", "descargando")
        self.anadir(b'{"version_esquema":1,"secuencia":3,"fecha":"2026-12-07T12:00:00+00:00","el')
        antes = (os.stat(self.ruta).st_ino, hashlib.sha256(Path(self.ruta).read_bytes()).hexdigest())
        self.assertEqual(self.secuencias(), [1, 2])
        self.assertEqual(antes, (os.stat(self.ruta).st_ino, hashlib.sha256(Path(self.ruta).read_bytes()).hexdigest()))
        escritor = self.hijo(HIJO_ESCRITOR, self.ruta, "preparada")
        lecturas = [self.secuencias() for _ in range(20)]  # lectores concurrentes con el escritor de otro proceso
        salida, error = escritor.communicate(timeout=30)
        self.assertEqual((salida.strip(), error), ("3", ""))
        self.assertTrue(all(s in ([1, 2], [1, 2, 3]) for s in lecturas))
        self.assertEqual(self.secuencias(), [1, 2, 3])
        self.assertEqual(len(self.apartados()), 1, "la cola cortada queda como evidencia")

    def test_colas_completas_pero_ilegibles_se_descartan(self):
        for i, cola in enumerate((b"\x00" * 64 + b"\n", b'{"x":1}\r\n', b'{"ver\n', b"\n\n", b'{"x":1}\n{"ver')):
            with self.subTest(cola=cola[:12]):
                self.ruta = os.path.join(self.dir, f"j{i}.jsonl")
                aj.registrar_cambio(self.ruta, "m", "planificada")
                aj.registrar_cambio(self.ruta, "m", "descargando")
                self.anadir(cola)
                self.assertEqual(self.secuencias(), [1, 2])
                self.assertEqual(aj.registrar_cambio(self.ruta, "m", "preparada")["secuencia"], 3)
                self.assertNotIn(cola, Path(self.ruta).read_bytes())
                self.assertEqual(self.secuencias(), [1, 2, 3])
        self.assertEqual(len(self.apartados()), 5, "cada cola queda apartada como evidencia")

    def test_corrupcion_interior_y_cuarentena(self):
        for estado in ("planificada", "descargando", "preparada"):
            aj.registrar_cambio(self.ruta, "m", estado)
        aj.registrar_cambio(self.ruta, "n", "planificada")
        lineas = Path(self.ruta).read_bytes().split(b"\n")
        lineas[2] = b"\x00" * 10
        with open(self.ruta, "wb") as salida:
            salida.write(b"\n".join(lineas))
        original = Path(self.ruta).read_bytes()
        self.assertEqual(self.codigo(aj.leer_journal, self.ruta), "journal_corrupto")
        self.assertEqual(self.codigo(aj.registrar_cambio, self.ruta, "m", "instalando"), "journal_corrupto")
        destino = aj.cuarentena(self.ruta)
        self.assertEqual(Path(destino).read_bytes(), original, "la evidencia se conserva íntegra")
        self.assertEqual(aj.estado_vigente(self.ruta)["m"]["estado"], "descargando", "prefijo válido conservado")
        self.assertEqual(aj.registrar_cambio(self.ruta, "m", "preparada")["secuencia"], 5, "> máxima apartada (4)")
        self.assertEqual(self.codigo(aj.desde, self.ruta, 4), "rotado")
        self.assertEqual([r["secuencia"] for r in aj.desde(self.ruta, 5)], [5])
        self.anadir(b"\x00\n")
        aj.registrar_cambio(self.ruta, "m", "instalando")
        self.anadir(b"x\n")
        aj.registrar_cambio(self.ruta, "m", "configurando")
        with open(self.ruta, "ab") as salida:
            salida.write(b"x\n" + Path(self.ruta).read_bytes().split(b"\n")[0] + b"\n")
        segundo = aj.cuarentena(self.ruta)
        self.assertEqual(aj.registrar_cambio(self.ruta, "m", "smoke")["secuencia"], 8, "> máxima apartada (7)")
        fijo = aj._dt.datetime(2026, 12, 8, tzinfo=aj._dt.timezone.utc)
        reloj = types.SimpleNamespace(datetime=types.SimpleNamespace(now=lambda tz=None: fijo), timezone=aj._dt.timezone)
        mismos = []
        with mock.patch.object(aj, "_dt", reloj):
            for _ in range(2):
                with open(self.ruta, "ab") as salida:
                    salida.write(b"basura\n{}\n")
                mismos.append(aj.cuarentena(self.ruta))
        self.assertEqual(len({destino, segundo, *mismos}), 4, "dos apartados en el mismo instante no se pisan")

    def test_rotacion_conserva_estado_secuencia_y_claves(self):
        with mock.patch.object(aj, "MAX_REGISTROS", 4):
            estados = ["planificada", "descargando", "preparada", "instalando", "configurando", "smoke",
                       "promoviendo", "lista", "planificada", "lista"]
            for i, estado in enumerate(estados):
                aj.registrar_cambio(self.ruta, "m", estado, clave_idempotencia=f"k{i}")
                aj.registrar_cambio(self.ruta, f"e{i}", "ausente")
            vigente = aj.estado_vigente(self.ruta)
            aj._CACHE.clear()  # otro proceso: sin caché, desde el punto de control
            self.assertEqual(aj.estado_vigente(self.ruta), vigente)
            self.assertEqual(vigente["m"]["estado"], "lista")
            self.assertIsNone(aj.registrar_cambio(self.ruta, "m", "planificada", clave_idempotencia="k0"),
                              "la clave sobrevive a la rotación")
            self.assertEqual(aj.registrar_cambio(self.ruta, "m", "planificada")["secuencia"], 21)
        punto = json.loads(Path(self.ruta + ".punto.json").read_text(encoding="utf-8"))
        self.assertEqual(punto["secuencia"], 20)
        self.assertTrue(os.path.exists(self.ruta + ".1"))
        self.assertEqual(self.codigo(aj.desde, self.ruta, 20), "rotado")
        self.assertEqual(aj.ultimo(self.ruta, "e0"), {"elemento": "e0", "de": None, "a": "ausente",
                                                      "fecha": vigente["e0"]["fecha"], "secuencia": 2})
        self.assertEqual(self.secuencias(), [21])

    def test_corte_entre_punto_y_renombrado_no_duplica(self):
        real = os.replace

        def mover(origen, destino):
            if destino.endswith(".1"):
                raise OSError(5, "corte al mover el segmento")
            return real(origen, destino)

        with mock.patch.object(aj, "MAX_REGISTROS", 3), mock.patch.object(aj.os, "replace", mover):
            for estado in ("planificada", "descargando"):
                aj.registrar_cambio(self.ruta, "m", estado)
            self.assertEqual(self.codigo(aj.registrar_cambio, self.ruta, "m", "preparada"), "io")
        self.assertEqual(json.loads(Path(self.ruta + ".punto.json").read_text(encoding="utf-8"))["secuencia"], 3)
        self.assertEqual(self.secuencias(), [], "lo que ya está en el punto no se repite")
        self.assertEqual(aj.registrar_cambio(self.ruta, "m", "instalando")["secuencia"], 4)
        self.assertEqual(aj.estado_vigente(self.ruta)["m"]["estado"], "instalando")

    def test_permisos_de_carpeta_cerrojo_journal_y_punto(self):
        anterior = os.umask(0o022)
        self.addCleanup(os.umask, anterior)
        ajena = os.path.join(self.dir, "ajena")
        os.mkdir(ajena, 0o755)
        ruta = os.path.join(ajena, "aprovision", "journal.jsonl")
        with mock.patch.object(aj, "MAX_REGISTROS", 1):
            aj.registrar_cambio(ruta, "m", "planificada")
            aj.registrar_cambio(ruta, "m", "lista")
        modos = {n: stat.S_IMODE(os.stat(os.path.join(ajena, "aprovision", n)).st_mode)
                 for n in os.listdir(os.path.join(ajena, "aprovision"))}
        self.assertEqual(modos, {"journal.jsonl.lock": 0o600, "journal.jsonl.punto.json": 0o600,
                                 "journal.jsonl.1": 0o600})
        self.assertEqual(stat.S_IMODE(os.stat(os.path.dirname(ruta)).st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(os.stat(ajena).st_mode), 0o755)
        aj.registrar_cambio(ruta, "m", "planificada")
        self.assertEqual(stat.S_IMODE(os.stat(ruta).st_mode), 0o600)

    def test_cerrojo_retenido_devuelve_ocupado_dentro_del_plazo_y_io_tipado(self):
        listo = os.path.join(self.dir, "listo")
        retenedor = self.hijo(HIJO_CERROJO, self.ruta, listo)
        try:
            self.assertTrue(self.esperar(listo))
            inicio = time.monotonic()
            self.assertEqual(self.codigo(aj.registrar_cambio, self.ruta, "m", "planificada", plazo=0.3), "ocupado")
            self.assertLess(time.monotonic() - inicio, 2.0)
            self.assertEqual(self.codigo(aj.cuarentena, self.ruta, plazo=0), "ocupado")
        finally:
            retenedor.kill()
            retenedor.communicate(timeout=10)
        self.assertEqual(aj.registrar_cambio(self.ruta, "m", "planificada")["secuencia"], 1, "libre al morir")
        carpeta = os.path.join(self.dir, "es-carpeta.jsonl")
        os.mkdir(carpeta)
        self.assertEqual(self.codigo(aj.leer_journal, carpeta), "io")
        self.assertEqual(self.codigo(aj.registrar_cambio, carpeta, "m", "planificada"), "io")
        os.chmod(self.ruta, 0)
        self.addCleanup(os.chmod, self.ruta, 0o600)
        aj._CACHE.clear()
        if os.geteuid() != 0:
            self.assertEqual(self.codigo(aj.leer_journal, self.ruta), "io")

    def test_consultas_y_registro_incompleto(self):
        self.assertIsNone(aj.ultimo(self.ruta))
        aj.registrar_cambio(self.ruta, "m", "planificada")
        aj.registrar_cambio(self.ruta, "n", "ausente")
        aj.registrar_cambio(self.ruta, "m", "descargando", job_id="job-1", intento=2, huella="a" * 64)
        self.assertEqual(aj.ultimo(self.ruta)["secuencia"], 3)
        self.assertEqual(aj.ultimo(self.ruta, "n")["a"], "ausente")
        self.assertIsNone(aj.ultimo(self.ruta, "x"))
        self.assertEqual([r["secuencia"] for r in aj.desde(self.ruta, 2)], [2, 3])
        self.assertEqual(aj.leer_journal(self.ruta)[2]["job_id"], "job-1")
        self.assertEqual(self.codigo(aj.desde, self.ruta, 0), "valor")
        for roto in ({"elemento": "m", "a": "lista"}, {"de": None, "a": "lista"}, {"elemento": ["x"], "de": None,
                                                                                   "a": "lista"}, "texto"):
            self.assertEqual(self.codigo(aj.estado_actual, [roto]), "journal_corrupto")
        self.assertEqual(aj.estado_actual(aj.leer_journal(self.ruta))["m"]["estado"], "descargando")
        aj.leer_journal(self.ruta)[0]["a"] = "mutado"
        self.assertEqual(aj.leer_journal(self.ruta)[0]["a"], "planificada", "la caché no se comparte")

    def test_el_anexo_sincroniza_con_full_fsync(self):
        llamadas = []
        with mock.patch.object(ac.fcntl, "fcntl", side_effect=lambda fd, op: llamadas.append(op)):
            aj.registrar_cambio(self.ruta, "m", "planificada")
        self.assertGreaterEqual(llamadas.count(fcntl.F_FULLFSYNC), 1)

    def test_cada_escritura_solo_lee_lo_nuevo(self):
        for i in range(80):
            aj.registrar_cambio(self.ruta, "m", ("planificada", "descargando")[i % 2])
        self.assertGreater(os.path.getsize(self.ruta), 2 * aj.MAX_REGISTRO)
        with mock.patch.object(aj, "_plegar", wraps=aj._plegar) as plegar:
            aj.registrar_cambio(self.ruta, "m", "planificada")
        leido = sum(len(llamada.args[1]) for llamada in plegar.call_args_list)
        self.assertLess(leido, 1024, "cada escritura solo lee su propia línea, no el segmento")


if __name__ == "__main__":
    unittest.main()
