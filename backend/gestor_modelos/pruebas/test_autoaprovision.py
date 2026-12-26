"""El verbo `autoaprovision` dispara sin bloquear, no aplica nada sin firma y publica sin sondeo.

Dos niveles: en proceso, con el `automatico()` real y su autorización por elemento (solo se doblan los efectos), y
por el CLI real sobre una copia desechable del paquete, para medir el camino desacoplado con procesos de verdad.
"""

from __future__ import annotations

import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import actualizaciones_elemento as ae  # noqa: E402
from gestor_modelos import aprovision_disparador as ad  # noqa: E402
from gestor_modelos import autoaprovision as aap  # noqa: E402
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

MOTOR = {"id": "motor:prueba", "categoria": "motor", "estado": "actualizacion", "instalada": "1", "disponible": "2"}


class DiarioFalso:
    notas: list = []

    def __init__(self, _ruta):
        pass

    def anotar(self, elemento, nuevo, *, motivo=None, datos=None):
        self.notas.append(nuevo)


class EnProceso(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("prueba sin GESTOR_PRUEBA: no se escribe el estado real")
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        carpeta = tempfile.mkdtemp(prefix="uap14b-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, carpeta, ignore_errors=True)
        self.ruta = os.path.join(carpeta, "disparador.json")
        DiarioFalso.notas = []
        for parche in (mock.patch.object(aap, "_ruta", return_value=self.ruta),
                       mock.patch.object(ad, "Diario", DiarioFalso)):
            parche.start()
            self.addCleanup(parche.stop)

    def efectos(self, *, sin_automatico: str | None = None):
        """`automatico()` y `_autorizada()` reales; se doblan la red, la lista de elementos y la instalación."""
        aplicar = mock.Mock(return_value={"estado": "completado"})
        motores = mock.Mock()
        motores.motivo_sin_automatico.return_value = sin_automatico
        parches = (
            mock.patch.object(ae, "_colaboradores", return_value={"motores": motores, "hay_sitio": lambda: (False, "")}),
            mock.patch.object(ae, "_pasada_mantenedores"),   # los motores con mantenedor propio, en `test_al_dia`
            mock.patch.object(ae, "comprobar"),
            mock.patch.object(ae, "elementos", return_value={"elementos": [dict(MOTOR)]}),
            mock.patch.object(ae, "_aplicar_auto", aplicar),
            mock.patch.object(ae, "_leer", return_value={"canales": {}, "global": {}, "comprobado": {},
                                                         "snapshots": {}}),
            mock.patch.object(ae, "_guardar"),
        )
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        return aplicar

    def pasada(self, *, motivo="apertura", ocioso=True):
        decisiones = []
        aap.pasada(motivo, "v1", ocioso, lambda estado, codigo: decisiones.append((estado, codigo)))
        return decisiones

    def test_con_firma_obligatoria_no_se_aplica_lo_que_no_tiene_sello(self):
        aplicar = self.efectos()
        self.pasada()
        aplicar.assert_not_called()
        self.assertEqual(ad.estado(self.ruta)["ultima"]["resumen"]["pendientes"], 1)
        self.assertEqual(DiarioFalso.notas, ["planificada", "preparada"])

    def test_con_firma_y_sello_vigente_se_aplica(self):
        aplicar = self.efectos()
        with mock.patch.object(ae, "_autorizada", return_value=(True, None)):
            self.pasada()
        aplicar.assert_called_once()
        self.assertTrue(ad.estado(self.ruta)["ultima"]["aplicar"])
        self.assertEqual(DiarioFalso.notas, ["planificada", "lista"])

    def test_un_motor_de_actualizacion_manual_queda_para_el_usuario_aunque_haya_sello(self):
        aplicar = self.efectos(sin_automatico="sin vuelta atrás probada")
        with mock.patch.object(ae, "_autorizada", return_value=(True, None)):
            self.pasada()
        aplicar.assert_not_called()
        resumen = ad.estado(self.ruta)["ultima"]["resumen"]
        self.assertEqual(resumen["actualizacion_manual"], 1)
        self.assertEqual(resumen["omitidos"], 0)

    def test_contrato_separa_actualizacion_manual_de_otros_omitidos(self):
        salida = aap._adaptar({"estado": "ok", "omitidos": [
            {"motivo": "solo acción manual explícita: sin reversión"},
            {"motivo": "pesos: la descarga siempre pide confirmación"},
        ]})
        self.assertEqual(salida["resumen"]["actualizacion_manual"], 1)
        self.assertEqual(salida["resumen"]["omitidos"], 1)
        self.assertEqual(salida["resumen"]["version_resumen"], 2)

    def test_espera_progresiva_con_reloj_inyectado_y_eventos_pendientes(self):
        ahora = [1000.0]
        reloj = lambda: (ahora[0], ahora[0])
        fallos = []

        def reconciliar(**_):
            fallos.append(ahora[0])
            return {"estado": "error"}

        def disparar(motivo="apertura", evento="evento"):
            return ad.disparar(self.ruta, motivo, ventana="v1", ocioso=True, reconciliar=reconciliar,
                               diario=DiarioFalso(self.ruta), evento=evento, reloj=reloj, cadencia=0)

        with mock.patch.object(ad.random, "uniform", side_effect=lambda _minimo, maximo: maximo):
            self.assertEqual(disparar()["estado"], "error")
            self.assertEqual(ad.estado(self.ruta)["reintento"]["fallos"], 1)
            limite = ad.estado(self.ruta)["reintento"]["hasta"]
            self.assertEqual(limite - ahora[0], 66.0)

            ahora[0] += 5
            for n in range(5):
                self.assertEqual(disparar(evento=f"rafaga-{n}")["estado"], "espera_progresiva")
            self.assertEqual(len(fallos), 1)
            self.assertIsNotNone(ad.estado(self.ruta)["pendiente"])

            ahora[0] = limite - 0.1
            self.assertEqual(disparar(evento="antes-del-limite")["estado"], "espera_progresiva")
            self.assertEqual(len(fallos), 1)
            ahora[0] = limite
            self.assertEqual(disparar(evento="limite")["estado"], "error")
            self.assertEqual(len(fallos), 2)
            self.assertEqual(ad.estado(self.ruta)["reintento"]["fallos"], 2)
            self.assertEqual(ad.estado(self.ruta)["reintento"]["hasta"] - ahora[0], 132.0)

            for n in range(3, 8):
                ahora[0] = ad.estado(self.ruta)["reintento"]["hasta"]
                self.assertEqual(disparar(evento=f"fallo-{n}")["estado"], "error")
                self.assertEqual(ad.estado(self.ruta)["reintento"]["fallos"], n)
            self.assertEqual(ad.estado(self.ruta)["reintento"]["hasta"] - ahora[0], 3600.0)
            self.assertEqual(len(fallos), 7)

    def test_espera_se_reinicia_tras_exito_y_solicitud_explicita(self):
        ahora = [2000.0]
        reloj = lambda: (ahora[0], ahora[0])
        resultado = {"estado": "error"}

        def reconciliar(**_):
            return dict(resultado)

        def disparar(motivo="apertura", evento="evento"):
            return ad.disparar(self.ruta, motivo, ventana="v1", ocioso=True, reconciliar=reconciliar,
                               diario=DiarioFalso(self.ruta), evento=evento, reloj=reloj, cadencia=0)

        with mock.patch.object(ad.random, "uniform", return_value=0):
            disparar()
            ahora[0] = ad.estado(self.ruta)["reintento"]["hasta"]
            disparar(evento="segundo")
            self.assertEqual(ad.estado(self.ruta)["reintento"]["fallos"], 2)

            resultado.update(estado="ok", aplicado=False)
            self.assertEqual(disparar(motivo="reintento", evento="manual")["estado"], "ok")
            self.assertEqual(ad.estado(self.ruta)["reintento"], {"fallos": 0, "hasta": 0.0})

            resultado.clear()
            resultado["estado"] = "error"
            disparar(evento="tras-manual")
            self.assertEqual(ad.estado(self.ruta)["reintento"]["fallos"], 1)
            resultado.update(estado="ok", aplicado=False)
            ahora[0] = ad.estado(self.ruta)["reintento"]["hasta"]
            self.assertEqual(disparar(evento="tras-espera")["estado"], "ok")
            self.assertEqual(ad.estado(self.ruta)["reintento"], {"fallos": 0, "hasta": 0.0})

    def test_solicitud_explicita_puede_ignorar_la_espera(self):
        ahora = [3000.0]
        reloj = lambda: (ahora[0], ahora[0])
        resultado = {"estado": "error"}
        llamadas = []

        def reconciliar(**_):
            llamadas.append(ahora[0])
            return dict(resultado)

        def disparar(motivo="apertura", evento="evento"):
            return ad.disparar(self.ruta, motivo, ventana="v1", ocioso=True, reconciliar=reconciliar,
                               diario=DiarioFalso(self.ruta), evento=evento, reloj=reloj, cadencia=0)

        with mock.patch.object(ad.random, "uniform", return_value=0):
            self.assertEqual(disparar()["estado"], "error")
            limite = ad.estado(self.ruta)["reintento"]["hasta"]
            resultado.update(estado="ok", aplicado=False)
            self.assertEqual(disparar(motivo="reintento", evento="manual")["estado"], "ok")
        self.assertEqual(llamadas, [3000.0, 3000.0])
        self.assertGreater(limite, ahora[0])
        self.assertEqual(ad.estado(self.ruta)["reintento"], {"fallos": 0, "hasta": 0.0})

    def test_no_ocioso_pospone_sin_comprobar_nada(self):
        aplicar = self.efectos()
        self.assertEqual(self.pasada(ocioso=False), [("aplazado", None)])
        ae.comprobar.assert_not_called()
        aplicar.assert_not_called()
        self.assertIsNotNone(ad.estado(self.ruta)["pendiente"])

    def test_sin_registro_de_uap01_falla_cerrado(self):
        aplicar = self.efectos()
        with mock.patch.object(ad, "Diario", side_effect=ImportError("aprovision_journal")):
            self.assertEqual(self.pasada(), [("error", "journal")])
        ae.comprobar.assert_not_called()
        aplicar.assert_not_called()

    def test_estado_imposible_de_escribir_es_un_error_tipado(self):
        self.efectos()
        bloqueo = os.path.join(os.path.dirname(self.ruta), "archivo")
        Path(bloqueo).write_text("no es una carpeta")
        with mock.patch.object(aap, "_ruta", return_value=os.path.join(bloqueo, "disparador.json")):
            self.assertEqual(self.pasada(), [("error", "estado")])
        ae.comprobar.assert_not_called()

    def envejecer(self, segundos: float) -> None:
        """Retrasa las marcas de tiempo guardadas, como si hubiera pasado ese rato desde la última pasada."""
        datos = json.loads(Path(self.ruta).read_text(encoding="utf-8"))
        datos["ultima"]["fecha"] -= segundos
        datos["eventos"] = {clave: fecha - segundos for clave, fecha in datos["eventos"].items()}
        Path(self.ruta).write_text(json.dumps(datos), encoding="utf-8")

    def test_volver_al_estudio_o_quedar_en_reposo_no_repite_las_consultas_antes_de_su_cadencia(self):
        self.efectos()
        for motivo in ("apertura", "area", "ocio"):
            with self.subTest(motivo=motivo):
                Path(self.ruta).unlink(missing_ok=True)
                self.assertEqual(self.pasada(motivo=motivo), [("en_marcha", None)])
                self.envejecer(aap.CADENCIA_S[motivo] - 60)
                self.assertEqual(self.pasada(motivo=motivo), [("duplicado", None)])
                self.envejecer(120)
                self.assertEqual(self.pasada(motivo=motivo), [("en_marcha", None)])
        cadencias_automaticas = [plazo for motivo, plazo in aap.CADENCIA_S.items() if motivo != "reintento"]
        self.assertGreater(min(cadencias_automaticas), ad.DEDUP_S)

    def test_lo_aplazado_se_drena_sin_esperar_la_cadencia(self):
        self.efectos()
        self.pasada()
        self.assertEqual(self.pasada(motivo="area", ocioso=False), [("aplazado", None)])
        self.assertEqual(self.pasada(motivo="ocio"), [("en_marcha", None)])
        self.assertEqual(ad.estado(self.ruta)["ultima"]["clave"], "area:v1:")

    def test_adaptador_solo_confirma_lo_aplicado_sin_fallos(self):
        self.assertTrue(aap._adaptar({"estado": "ok", "aplicados": [1]})["aplicado"])
        self.assertFalse(aap._adaptar({"estado": "ok", "aplicados": [1], "fallidos": [1]})["aplicado"])
        self.assertFalse(aap._adaptar({"estado": "ok", "aplazados": [{}]})["aplicado"])
        aplazados = [{"estado": "al_dia"}, {"motivo": "pasada en seco"}]
        self.assertEqual(aap._adaptar({"estado": "ok", "aplazados": aplazados})["resumen"]["aplazados"], 1)
        self.assertEqual(aap._adaptar({"estado": "aplazado"}), {"estado": "aplazado"})

    def test_observar_no_pierde_la_publicacion_anterior_a_la_espera(self):
        ad._guardar(self.ruta, {**ad._BASE, "eventos": {}}, 1.0, 1.0)
        inicio = time.monotonic()
        self.assertIsNotNone(ad.observar(self.ruta, tiempo=5, desde=ad.cursor(self.ruta) - 1))
        self.assertLess(time.monotonic() - inicio, 1)
        self.assertIsNone(ad.observar(self.ruta, tiempo=0.2, desde=ad.cursor(self.ruta)))

    def test_el_trabajador_no_arranca_en_una_carpeta_donde_pueda_escribir_otro(self):
        with mock.patch.object(subprocess, "Popen", side_effect=OSError("no se lanza")) as lanzar:
            aap.despachar(["disparar", "--motivo", "ocio", "--ventana", "v1", "--ocioso", "si", "--json"])
        carpeta = lanzar.call_args.kwargs["cwd"]
        self.assertFalse(os.stat(carpeta).st_mode & stat.S_IWOTH, carpeta)

    def test_entradas_fuera_de_contrato_no_lanzan_ningun_proceso(self):
        base = ["disparar", "--motivo", "abrir-estudio", "--ventana", "v1", "--ocioso", "si", "--json"]
        malas = [
            [], ["disparar"], base[:-1], base + ["--firmado"], base[:-1] + ["--firmado", "si", "--json"],
            base[:4] + ["con espacios"] + base[5:],
            base[:4] + ["v" * 65] + base[5:], base[:4] + ["../v"] + base[5:], base[:6] + ["quizá"] + base[7:],
            ["observar", "--desde", "-1", "--json"], ["observar", "--desde", "9" * 13, "--json"],
            ["observar", "--desde", "١", "--json"],
        ]
        with mock.patch.object(subprocess, "Popen", side_effect=AssertionError("no debe lanzar")):
            for argv in malas:
                with self.subTest(argv=argv):
                    self.assertEqual(aap.despachar(argv)["error"]["codigo"], "entrada")

    def test_cli_acepta_reintento_explicito(self):
        with mock.patch.object(subprocess, "Popen", side_effect=OSError("prueba")) as lanzar:
            self.assertEqual(aap.despachar(["disparar", "--motivo", "reintento", "--ventana", "v1",
                                            "--ocioso", "si", "--json"])["error"]["codigo"], "estado")
        self.assertIn("reintento", lanzar.call_args.args[0])


DOBLE = '''

def automatico(*, ocioso, aplicar_cambios=True, **_):
    import os, time
    base = os.environ["GESTOR_PRUEBA"]
    with open(os.path.join(base, "llamadas"), "a") as salida:
        salida.write(f"{ocioso} {aplicar_cambios}\\n")
    limite = time.time() + 60   # si la prueba cae antes de soltar, el trabajador no queda vivo para siempre
    while not os.path.exists(os.path.join(base, "seguir")) and time.time() < limite:
        time.sleep(0.05)
    return {"estado": "ok", "aplicados": [], "pendientes": [{"elemento": "motor:prueba"}]}
'''
DIARIO_DOBLE = '''
def leer_journal(ruta):
    return ruta

def estado_actual(_ruta):
    return {}

def registrar_cambio(ruta, elemento, nuevo, **_):
    with open(ruta, "a") as salida:
        salida.write(nuevo + "\\n")

def registrar_transicion(ruta, elemento, previo, nuevo, **_):
    return registrar_cambio(ruta, elemento, nuevo)
'''


class PorElCLI(unittest.TestCase):
    """El CLI real, con el trabajador desacoplado; `automatico()` y el registro son dobles en la copia."""

    @classmethod
    def setUpClass(cls):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        cls.copia = tempfile.mkdtemp(prefix="uap14b-copia-", dir=rutas.NVME_PRUEBAS)
        cls.addClassCleanup(shutil.rmtree, cls.copia, ignore_errors=True)
        paquete = os.path.join(cls.copia, "gestor_modelos")
        shutil.copytree(os.path.join(LIB, "gestor_modelos"), paquete,
                        ignore=shutil.ignore_patterns("pruebas", "__pycache__"))
        with open(os.path.join(paquete, "actualizaciones_elemento.py"), "a", encoding="utf-8") as salida:
            salida.write(DOBLE)
        Path(paquete, "aprovision_journal.py").write_text(DIARIO_DOBLE, encoding="utf-8")

    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="uap14b-cli-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.base, ignore_errors=True)
        self.addCleanup(self.soltar)
        casa = os.path.join(self.base, "casa")
        os.mkdir(casa)
        self.env = entorno.entorno_aislado(sandbox=self.base, GESTOR_LIB=self.copia, HOME=casa, PYTHONDONTWRITEBYTECODE="1")

    def soltar(self):
        """Deja terminar al trabajador antes de borrar su carpeta: ninguna prueba deja procesos vivos."""
        Path(self.base, "seguir").touch()
        limite = time.monotonic() + 20
        while time.monotonic() < limite:
            vista = self.cli("observar", "--desde", "0")
            if not vista.get("en_curso"):
                return
            time.sleep(0.1)
        self.fail("el trabajador no terminó")

    def cli(self, *argv):
        r = subprocess.run(
            [sys.executable, os.path.join(entorno.binarios(LIB), "modelos-control"), "autoaprovision", *argv,
             "--json"], capture_output=True, text=True, env=self.env, timeout=25)
        return json.loads(r.stdout)

    def disparar(self, ventana="v1", ocioso="si", motivo="abrir-estudio"):
        return self.cli("disparar", "--motivo", motivo, "--ventana", ventana, "--ocioso", ocioso)

    def llamadas(self):
        try:
            return Path(self.base, "llamadas").read_text().splitlines()
        except FileNotFoundError:
            return []

    def test_responde_sin_esperar_la_pasada_y_una_segunda_ventana_no_lanza_otra(self):
        inicio = time.monotonic()
        primera = self.disparar()
        self.assertLess(time.monotonic() - inicio, 8, "el CLI no puede esperar a la pasada ni retener su salida")
        self.assertEqual((primera["estado"], primera["en_curso"], primera["error"]), ("en_marcha", True, None))
        segunda = self.disparar(ventana="v2", motivo="pestana")
        self.assertEqual((segunda["estado"], segunda["en_curso"], segunda["pendiente"]), ("ocupado", True, True))

        visto = []
        hilo = threading.Thread(target=lambda: visto.append(self.cli("observar", "--desde", str(segunda["cursor"]))))
        hilo.start()
        time.sleep(0.5)
        self.assertEqual(visto, [], "sin publicación nueva, observar espera")
        Path(self.base, "seguir").touch()
        hilo.join(15)
        self.assertGreater(visto[0]["cursor"], segunda["cursor"])

        self.soltar()
        final = self.cli("observar", "--desde", "0")
        self.assertEqual((final["en_curso"], final["pendiente"]), (False, False))
        self.assertEqual(final["ultima"], {"estado": "ok", "aplicado": False, "error": None,
                                           "resumen": {"aplicados": 0, "pendientes": 1, "fallidos": 0, "sin_motor_de_crear": 0,
                                                       "aplazados": 0, "omitidos": 0, "version_resumen": 2,
                                                       "actualizacion_manual": 0}})
        # La primera pasada y la drenada del evento que llegó durante ella: nunca dos a la vez.
        self.assertEqual(self.llamadas(), ["True True", "True True"])
        journals = list(Path(self.base).rglob("*.journal.jsonl"))
        self.assertEqual(len(journals), 1, "el trabajador usó el journal de su copia")
        self.assertEqual(journals[0].read_text().splitlines(),
                         ["planificada", "preparada"] * 2,
                         "cada pasada conserva el contrato del journal")


    def test_no_ocioso_aplaza_sin_llamar_al_reconciliador(self):
        r = self.disparar(ocioso="no")
        self.assertEqual((r["estado"], r["en_curso"], r["pendiente"]), ("aplazado", False, True))
        self.assertEqual(self.llamadas(), [])


if __name__ == "__main__":
    unittest.main()
