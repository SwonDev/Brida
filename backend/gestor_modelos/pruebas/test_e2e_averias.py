# portabilidad: fixture sintético — motor, modelo, repositorio y discos inventados en una carpeta temporal
"""Las tres averías que Brida tiene que resolver sola, de principio a fin: se borra un motor, se corrompe un archivo de
un modelo y se desmonta un disco. En cada una, el vigilante la encuentra, el aviso lleva al arreglo, el Asistente lo
aplica con la firma de la persona y todo vuelve a funcionar.

Son de mentira el motor (un guion que se ejecuta), el servidor de descargas y los discos. El resto es el producto."""
from __future__ import annotations

import datetime
import io
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import types
import unittest
import urllib.error
from contextlib import redirect_stderr
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos.pruebas import _firma_clave, entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

PLAZO_S = 10   # con un disco que no responde, ninguna operación puede quedarse esperando


class TestAveriasAislado(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_e2e_averias", "-v"],
                           cwd=LIB, capture_output=True, text=True, timeout=180,
                           env={**os.environ, **entorno.entorno_aislado("gestor-averias-"), "GESTOR_TEST_INTERNO": "1",
                                "PYTHONDONTWRITEBYTECODE": "1", "BRIDA_IDIOMA_ORDEN": "es"})
        self.assertEqual(r.returncode, 0, r.stderr[-5000:])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class Base(unittest.TestCase):
    DIA = 26

    def setUp(self):
        from gestor_modelos import asistente_reparacion as ar, autopiloto, firmas, firmas_auto, firmas_nucleo, rutas, trabajos
        from gestor_modelos.pruebas.test_vigilante_almacenamiento import _cargar_vigilante
        self.ar, self.ap, self.firmas, self.rutas, self.trabajos = ar, autopiloto, firmas, rutas, trabajos
        os.makedirs(rutas.ESTADO, mode=0o700, exist_ok=True)   # privada, como la crea Brida
        shutil.rmtree(autopiloto._dir(), ignore_errors=True)
        for t in trabajos.listar():
            os.unlink(trabajos._ruta(t["id"]))
        self.casa = tempfile.mkdtemp(prefix="casa-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.casa, True)
        os.makedirs(os.path.join(self.casa, ".config", "modelos-locales"))
        with mock.patch.dict(os.environ, {"HOME": self.casa}):
            self.vg = _cargar_vigilante()
        operador, firmador = _firma_clave.preparar_operador(firmas, rutas, self.casa)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        self.clave = _firma_clave.Clave(self.casa, ruta_privada=str(next(Path(self.casa).glob("clave-*.pem"))))
        ahora = datetime.datetime(2026, 12, self.DIA, tzinfo=datetime.timezone.utc)
        self.parchear(mock.patch.object(firmas_nucleo, "_ahora", lambda: ahora),
                      mock.patch.object(firmas_auto, "RUTA_FIRMANDO_OPERADOR", firmador),
                      mock.patch.dict(os.environ, _firma_clave.entorno_firmador(operador, firmas.PREFIJO_OPERADOR, self.DIA)),
                      mock.patch.object(self.vg, "log"), mock.patch.object(self.vg, "notificar"))

        class SinServicios(ar.Entorno):
            """El entorno de verdad, sin preguntar a launchd."""
            espera_servicio_s = 0

            def agente(self, etiqueta):
                return {"cargado": False, "estado": "desconocido", "pid": None, "ultimo_codigo": None, "runs": None}

            def plist_existe(self, etiqueta):
                return False
        self.entorno = SinServicios()

    def parchear(self, *parches) -> None:
        for p in parches:
            p.start()
            self.addCleanup(p.stop)

    def pulsar(self, aviso: dict) -> dict:
        """Lo que hace la app con el botón del aviso: pide el plan de esa avería, lo firma y lo aplica."""
        self.assertTrue(str(aviso.get("accion")).startswith("arreglar:"), aviso)
        plan = self.ar.plan_reparacion(aviso["accion"].removeprefix("arreglar:"), entorno=self.entorno)
        self.assertEqual(plan["estado"], "preparado", plan)
        confirmacion = _firma_clave.confirmacion(self.firmas, self.clave, self.ar.ACCION_FIRMA, plan["huella"])
        return self.ar.aplicar_reparacion(plan["plan_id"], {"version_contrato": 1, "confirmacion": confirmacion},
                                          entorno=self.entorno)


class TestMotorBorrado(Base):
    def setUp(self):
        super().setUp()
        from gestor_modelos import app_api, instalar_motor, motores, motores_autoinstalar
        self.motores = motores
        self.base = os.path.join(self.casa, "AI", "runtimes", "motor-x")
        self.binario = os.path.join(self.base, "actual", "motor-x")
        spec = {"nombre": "Motor X", "gestion": "registro", "binario": "motor-x",
                "origen": {"tipo": "github-release", "repo": "org/motor-x"}}
        self.modelo = {"nombre": "Modelo 1", "motor": "motor-x", "binario": self.binario}
        self.version = {"version": "1.0", "asset": "motor-x.tar.gz", "sha256": "a" * 64, "tam": 1000,
                        "url": "https://github.com/org/motor-x/releases/download/1.0/motor-x.tar.gz"}
        self.con_red = True

        def consultar(_motor, _version=None):
            if not self.con_red:
                raise urllib.error.URLError("sin conexión")
            return dict(self.version)

        def descargar(_url, destino, *_a, **_k):
            with tarfile.open(destino, "w:gz") as t:
                guion = b"#!/bin/sh\necho motor-x 1.0\n"
                info = tarfile.TarInfo("motor-x")
                info.size, info.mode = len(guion), 0o755
                t.addfile(info, io.BytesIO(guion))

        class Orden:
            """`modelos-control` en este mismo proceso, con la misma entrada y salida que en el suyo."""
            def __init__(self, argv, **_k):
                self.argv, self.stdin = argv[1:], io.StringIO()
                self.stdin.close = lambda: app_api.despachar(self.argv, io.StringIO(self.stdin.getvalue()))

            @classmethod
            def run(cls, argv, **_k):
                return types.SimpleNamespace(stdout=json.dumps(app_api.despachar(argv[1:])), returncode=0)
        ordenes = types.SimpleNamespace(run=Orden.run, Popen=Orden, PIPE=subprocess.PIPE, DEVNULL=subprocess.DEVNULL)
        self.parchear(
            parches_motores.parchear(motores, "registro", lambda: {"motor-x": spec}),
            parches_motores.parchear(motores, "registro_propio", lambda: {"motor-x": spec}),
            mock.patch("gestor_modelos.motores_reconciliar._lo_necesita_un_modelo", lambda _m: True),
            parches_motores.parchear(motores, "carpeta", lambda _m: self.base),
            parches_motores.parchear(motores, "_exigir_destino", lambda *_a: None),
            parches_motores.parchear(motores, "ultima_version", consultar),
            parches_motores.parchear(motores, "version_exacta", consultar),
            parches_motores.parchear(motores, "_descargar", descargar),
            parches_motores.parchear(motores, "_exigir_firma", lambda *_a: None),
            mock.patch.object(instalar_motor, "_destino_canonico", lambda *_a: self.base),
            mock.patch.object(instalar_motor, "_turno_real", lambda _m, b, _modelo=None: ("ok", self.arranca(b))),
            mock.patch.object(motores_autoinstalar, "subprocess", ordenes),
            mock.patch.object(type(self.entorno), "catalogo", lambda _s: {"m1": self.modelo}))
        self.est: dict = {"avisos": {}}
        motores_autoinstalar.lanzar("motor-x")
        self.assertEqual(self.arranca(self.binario), "motor-x 1.0")

    @staticmethod
    def arranca(binario: str) -> str:
        return subprocess.run([binario], capture_output=True, text=True, timeout=10, check=True).stdout.strip()

    def borrar(self) -> None:
        shutil.rmtree(self.base)

    def pasada(self) -> dict:
        self.vg.reparar_o_avisar_binario(self.est, "m1", self.modelo)
        return self.est["avisos"]

    def test_se_reinstala_solo_y_no_molesta(self):
        self.borrar()
        self.assertEqual(self.pasada(), {})
        self.assertEqual(self.arranca(self.binario), "motor-x 1.0")
        self.assertEqual(self.ar.diagnosticar(entorno=self.entorno)["diagnosticos"], [])

    def test_si_la_descarga_falla_a_medias_avisa_en_la_pasada_siguiente(self):
        self.borrar()
        self.parchear(parches_motores.parchear(self.motores, "_descargar", side_effect=OSError("se cortó la conexión")))
        self.pasada()
        aviso = self.pasada()["binario:m1"]
        self.assertEqual(aviso["accion"], "arreglar:dependencia_faltante:motor-x")

    def test_si_la_instalacion_no_llega_a_empezar_avisa_en_minutos(self):
        from gestor_modelos import motores_autoinstalar
        self.borrar()
        for t in self.trabajos.listar():   # la instalación con la que empieza la prueba
            os.unlink(self.trabajos._ruta(t["id"]))
        self.parchear(mock.patch.object(motores_autoinstalar, "lanzar"))   # el proceso muere sin dejar constancia
        self.assertEqual([self.pasada(), self.pasada()], [{}, {}], "puede estar preparándose")
        self.est["reinstalaciones"]["motor-x"]["fecha"] -= self.vg.MARGEN_REINSTALACION_S + 1
        self.assertEqual(self.pasada()["binario:m1"]["accion"], "arreglar:dependencia_faltante:motor-x")

    def test_mientras_se_instala_no_avisa_ni_lo_lanza_otra_vez(self):
        self.borrar()
        os.makedirs(self.base)   # la instalación acaba de tocar su carpeta
        en_marcha = {"id": "t1", "creado": time.time(), "error": None, "activo": True}
        self.parchear(mock.patch.object(self.ar.averias_motor, "instalacion", lambda _m: en_marcha))
        with mock.patch.object(self.vg, "_lanzar_b9", return_value=True) as lanzar:
            self.assertEqual([self.pasada(), self.pasada()], [{}, {}])
        self.assertEqual(self.est["motores_reponiendo"], ["motor-x"], "Salud lo nombra")
        lanzar.assert_not_called()

    def test_si_no_puede_solo_avisa_y_el_boton_lo_arregla(self):
        self.borrar()
        self.con_red = False
        aviso = self.pasada()["binario:m1"]
        self.assertEqual(aviso["accion"], "arreglar:dependencia_faltante:motor-x")
        sin_red = self.pulsar(aviso)
        self.assertNotEqual(sin_red["estado"], "aplicado")
        self.assertFalse(os.path.exists(self.binario))
        self.con_red = True
        r = self.pulsar(aviso)
        self.assertEqual(r["estado"], "aplicado", r)
        self.assertTrue(r["verificacion"]["ok"], r)
        self.assertEqual(self.arranca(self.binario), "motor-x 1.0")
        self.assertEqual(self.ar.diagnosticar(entorno=self.entorno)["diagnosticos"], [])


class TestMotorDelEstudioBorrado(TestMotorBorrado):
    """El mismo motor sin ningún modelo del catálogo que lo nombre: solo se abre al generar una imagen."""

    def setUp(self):
        super().setUp()
        self.motores.registro()["motor-x"]["modalidades"] = ["imagen"]
        self.parchear(mock.patch.object(type(self.entorno), "catalogo", lambda _s: {}))
        self.pasada()   # con el motor puesto: así sabe el vigilante que estaba

    def pasada(self) -> dict:
        self.vg.vigilar_motores(self.est, {})
        self.vg.guardar_json(self.vg.ESTADO, self.est)
        return {k.replace("motor:motor-x", "binario:m1"): v for k, v in self.est["avisos"].items()}

    def test_se_explica_que_falta_y_para_que_se_usa(self):
        self.borrar()
        self.con_red = False
        self.assertIn("Pulsa «Arreglar»", self.pasada()["binario:m1"]["texto"])
        averia = self.ar.diagnosticar(entorno=self.entorno)["diagnosticos"][0]
        self.assertEqual(averia["causa_probable"], "Motor X estaba instalado y ya no está; hace falta para imagen")

    def test_el_centro_de_salud_sabe_cual_se_esta_instalando(self):
        self.borrar()
        os.makedirs(self.base)
        self.parchear(mock.patch.object(self.ar.averias_motor, "instalacion", lambda _m: {"creado": time.time(), "activo": True}))
        self.pasada()
        self.assertEqual(self.est["motores_reponiendo"], ["motor-x"])

    def test_al_volver_la_red_se_repone_solo(self):
        self.borrar()
        self.con_red = False
        self.assertTrue(self.pasada())
        self.con_red = True
        self.assertEqual(self.pasada(), {})
        self.assertEqual(self.arranca(self.binario), "motor-x 1.0")

    def test_uno_retenido_por_seguridad_sigue_en_el_disco_y_no_falta(self):
        with parches_motores.parchear(self.motores, "bloqueo_vigente", lambda *_a: "aviso de seguridad"), \
                mock.patch.object(self.vg, "prueba_humo") as humo:
            self.assertFalse(self.motores.instalado("motor-x"), "no se puede usar")
            self.assertEqual(self.pasada(), {})
            self.assertEqual(self.ar.diagnosticar(entorno=self.entorno)["diagnosticos"], [])
        humo.assert_not_called()
        self.assertEqual(self.est["motores_vistos"], ["motor-x"])

    def test_si_solo_se_perdio_el_enlace_se_vuelve_a_enlazar_sin_descargar(self):
        self.con_red = False
        os.unlink(os.path.join(self.base, "actual"))
        self.assertEqual(self.pasada(), {}, "una carpeta recién tocada puede ser una actualización: se espera")
        self.assertFalse(os.path.exists(self.binario))
        self.parchear(mock.patch.object(self.vg, "actualizacion_en_curso", lambda *_a, **_k: False))
        with mock.patch.object(self.vg, "prueba_humo", return_value=("aplazada", "sin memoria")) as humo:
            self.assertEqual([self.pasada(), self.pasada()], [{}, {}])
        self.assertEqual((humo.call_count, self.est.get("reinstalaciones", {})), (1, {}), "espera a que haya memoria")
        self.est["motores_humo"]["motor-x"] = 0
        self.assertEqual(self.pasada(), {})
        self.assertEqual(self.arranca(self.binario), "motor-x 1.0")

    def test_el_que_quito_la_persona_no_se_repone(self):
        self.borrar()
        self.motores.registro()["motor-x"]["desinstalado"] = {"fecha": "2026-12-26"}
        self.assertEqual(self.pasada(), {})
        self.assertEqual(self.est["motores_vistos"], [], "deja de echarse en falta")
        self.assertFalse(os.path.exists(self.binario))
        self.assertEqual(self.ar.diagnosticar(entorno=self.entorno)["diagnosticos"], [])


class TestArchivoCorrupto(Base):
    def setUp(self):
        super().setUp()
        from gestor_modelos import espacio, reparacion_pesos
        from gestor_modelos.pruebas._hub_de_mentira import TROZO, HubDeMentira
        self.rp = reparacion_pesos
        self.malo, self.sano = "model-00001.safetensors", "model-00002.safetensors"
        self.hub = HubDeMentira(self, self.casa, "org/demo", {
            self.malo: os.urandom(5 * TROZO + 123), self.sano: os.urandom(TROZO)})
        catalogo = {"demo": {"ruta": self.hub.instantanea, "nombre": "Demo"}}
        self.solo = True
        ajuste = self.rutas.ajuste
        self.parchear(
            mock.patch.object(self.ap, "_catalogo", lambda: catalogo),
            mock.patch.object(self.ap, "en_uso", lambda _i: None),
            mock.patch.object(self.ap, "_lanzar", lambda jid: self.ap.ejecutar_trabajo(jid)),
            mock.patch.object(espacio, "comprobar", lambda *_a, **_k: {}),
            mock.patch.object(type(self.entorno), "catalogo", lambda _s: catalogo),
            mock.patch.object(self.rutas, "ajuste", lambda c: self.solo if c == "reparar_modelos_solo" else ajuste(c)))
        self.est: dict = {"avisos": {}}
        self.ahora = time.time()

    def pasada(self) -> dict:
        self.ahora += 60
        self.rp.vigilar(self.est, reposo=True, cargados=set(), avisar=self.vg.avisar, quitar_aviso=self.vg.quitar_aviso,
                        registrar=self.vg.log, ahora=self.ahora)
        return self.est["avisos"]

    def _sano(self) -> None:
        self.assertEqual(self.hub.leer(self.malo), self.hub.archivos[self.malo])
        self.assertTrue(self.ap.verificar_integridad("demo", self.hub.instantanea)["ok"])
        self.assertEqual({archivo for archivo, _ in self.hub.servidos}, {self.malo})
        self.assertEqual(self.pasada(), {})
        self.assertEqual(self.ar.diagnosticar(entorno=self.entorno)["diagnosticos"], [])

    def test_lo_encuentra_en_reposo_y_lo_repara_solo(self):
        self.hub.danar(self.malo)
        for _ in range(3):
            self.assertEqual(self.pasada(), {})
        self._sano()

    def test_con_el_ajuste_de_preguntar_el_boton_lo_repara_y_un_corte_no_pierde_lo_bajado(self):
        from gestor_modelos import rangos
        self.solo = False
        danado = self.hub.danar(self.malo)
        self.pasada()
        aviso = self.pasada()["integridad:demo"]
        self.hub.tramos_antes_de_cortar = 2
        with mock.patch.object(rangos, "CONEXIONES", 1):
            cortada = self.pulsar(aviso)
        self.assertNotEqual(cortada["estado"], "aplicado", cortada)
        self.assertEqual(self.hub.leer(self.malo), danado, "a medias, el modelo sigue como estaba")
        bajados = list(self.hub.servidos)
        self.assertTrue(bajados)
        self.hub.tramos_antes_de_cortar = None
        r = self.pulsar(self.pasada()["integridad:demo"])
        self.assertEqual(r["estado"], "aplicado", r)
        self.assertEqual(len(self.hub.servidos), len(set(self.hub.servidos)), "volvió a bajar tramos que ya tenía")
        self._sano()


class TestArchivoDelEstudioCorrupto(TestArchivoCorrupto):
    """El mismo archivo en un modelo de voz: no está en el catálogo ni tiene servicio."""

    def setUp(self):
        super().setUp()
        from gestor_modelos import bibliotecas, generar, generar_recursos
        self.ident = f"hf:org/demo@{os.path.basename(self.hub.instantanea)}"
        recurso = {"id": self.ident, "nombre": "org/demo", "motor": "mlx-audio", "revision": self.hub.instantanea.rsplit("/", 1)[1]}
        recurso |= self.enlace()
        self.recorridos = 0

        def recursos() -> list[dict]:
            self.recorridos += 1
            return [recurso, *({**recurso, "id": f"hf:org/otro{n}@{'c' * 40}", "revision": "c" * 40} for n in range(20))]
        self.parchear(mock.patch.object(self.ap, "_catalogo", lambda: {}),
                      mock.patch.object(bibliotecas, "snapshot", lambda repo, _rev: self.hub.instantanea if repo == "org/demo" else "/no"),
                      mock.patch.object(generar, "en_disco", recursos),
                      mock.patch.object(generar_recursos, "en_disco", recursos),
                      mock.patch.object(type(self.entorno), "catalogo", lambda _s: {}))

    def enlace(self) -> dict:
        return {}

    def test_elegir_a_cual_le_toca_recorre_el_disco_una_vez(self):
        self.recorridos = 0
        self.assertEqual(self.rp._siguiente(self.ahora, set()), self.ident)
        self.assertEqual(self.recorridos, 1)

    def pasada(self) -> dict:
        return {k.replace(self.ident, "demo"): v for k, v in super().pasada().items()}

    def _sano(self) -> None:
        self.assertEqual(self.ap._del_estudio()[self.ident]["nombre"], "org/demo")
        self.assertTrue(self.ap.verificar_integridad(self.ident, self.ap.ruta_modelo(self.ident))["ok"])
        super()._sano()

    def test_si_falla_al_generar_se_comprueba_y_se_repara_enseguida(self):
        from gestor_modelos import generar
        self.hub.danar(self.malo)
        receta = {"modelo": {"id": self.ident}, "componentes": {}}
        self.assertIsNone(generar._archivo_ilegible(receta, "el motor terminó con código 1"))
        self.assertIn("Brida los está comprobando", self.fallar_al_generar())
        for _ in range(3):
            self.con_actividad()
        self.assertIn("org/demo tenía un archivo dañado y Brida lo ha vuelto a descargar", self.resultado())
        self._sano()

    def fallar_al_generar(self) -> str:
        from gestor_modelos import generar
        return generar._archivo_ilegible({"modelo": {"id": self.ident}, "componentes": {}},
                                         "SafetensorError: Error while deserializing header")

    def con_actividad(self) -> None:
        self.ahora += 60
        self.rp.vigilar(self.est, reposo=False, cargados=set(), avisar=self.vg.avisar,
                        quitar_aviso=self.vg.quitar_aviso, registrar=self.vg.log, ahora=self.ahora)

    def resultado(self) -> str:
        """Lo que se avisó de la comprobación pedida, que la persona ya ha leído."""
        return self.est["avisos"].pop(self.rp.AVISO_RESULTADO + self.ident)["texto"]

    def test_si_los_archivos_estan_bien_se_dice_y_no_se_vuelven_a_comprobar(self):
        self.fallar_al_generar()
        for _ in range(2):
            self.con_actividad()
        self.assertIn("Los archivos de org/demo están bien", self.resultado())
        self.assertIn("Los archivos de org/demo están bien", self.fallar_al_generar())
        self.con_actividad()
        self.assertEqual((self.est["avisos"], self.hub.servidos), ({}, []))

    def test_uno_que_se_ve_estropeado_no_se_ofrece_y_se_repara_sin_que_nadie_tropiece_con_el(self):
        from gestor_modelos import generar, generar_recursos, pesos_estado
        self.hub.danar(self.malo)
        entero = lambda: self.hub.leer(self.malo) == self.hub.archivos[self.malo]  # noqa: E731
        de = generar_recursos.donde({**next(r for r in generar.en_disco() if r["id"] == self.ident)})
        self.parchear(mock.patch.object(pesos_estado, "sin_danos", lambda ruta: ruta != de or entero()))
        self.assertEqual([r["id"] for r in generar_recursos.danados()], [self.ident])
        self.assertNotIn(self.ident, [r["id"] for r in generar.recursos()])
        for _ in range(3):
            self.con_actividad()
        self.assertIn(self.ident, [r["id"] for r in generar.recursos()])
        self.ahora += self.rp.REINTENTO_BREVE_S
        self.con_actividad()
        self.assertEqual((self.est["avisos"], self.ap.sospechosos()), ({}, {}), "y no se vuelve a pedir")

    def test_si_hay_que_preguntar_espera_al_boton_y_despues_dice_que_ya_esta(self):
        self.solo = False
        self.hub.danar(self.malo)
        self.fallar_al_generar()
        for _ in range(3):
            self.con_actividad()
        self.assertEqual([c.replace(self.ident, "demo") for c in self.est["avisos"]], ["integridad:demo"])
        self.assertIn("está dañado", self.fallar_al_generar())
        self.assertEqual(self.pulsar(self.est["avisos"][f"integridad:{self.ident}"])["estado"], "aplicado")
        self.con_actividad()
        self.assertIn("lo ha vuelto a descargar", self.resultado())

    def test_con_el_disco_fuera_se_dice_y_no_se_da_por_danado(self):
        fuera = "El disco «Modelos» no está conectado."
        with mock.patch.object(self.rutas, "volumen_caido", lambda _r: fuera):
            self.assertEqual(self.fallar_al_generar(), fuera)
        self.assertEqual((self.ap.comprobaciones_pedidas(), self.ap.sospechosos()), ({}, {}))

    def test_un_modelo_que_ya_no_se_ve_no_promete_una_comprobacion(self):
        from gestor_modelos import bibliotecas, generar
        self.parchear(mock.patch.object(generar, "en_disco", list))   # con su disco fuera no sale en la lista
        self.assertIsNone(self.fallar_al_generar(), "con su disco puesto, se dice el error del motor")
        fuera, sitio = "El disco «Modelos» no está conectado.", bibliotecas.todas()[-1].imagen
        with mock.patch.object(self.rutas, "volumen_caido", lambda r: fuera if r == sitio else None):
            self.assertEqual(self.fallar_al_generar(), fuera)
        self.assertEqual(self.ap.comprobaciones_pedidas(), {})

    def _ocupado_y_luego_libre(self) -> str:
        """El motor sigue generando cuando toca comprobar: no se cuenta nada hasta poder hacerlo."""
        from gestor_modelos import generar
        self.assertIn("Brida los está comprobando", self.fallar_al_generar())
        with mock.patch.object(generar, "motor_ocupado", lambda _m: True):
            self.con_actividad()
            self.con_actividad()
        self.assertEqual(self.est["avisos"], {})
        self.ahora += self.rp.REINTENTO_BREVE_S
        for _ in range(3):
            self.con_actividad()
        return self.resultado()

    def test_con_el_motor_ocupado_se_espera_y_se_cuenta_que_estan_bien(self):
        self.assertIn("están bien", self._ocupado_y_luego_libre())

    def test_con_el_motor_ocupado_se_espera_y_se_cuenta_que_se_ha_reparado(self):
        self.hub.danar(self.malo)
        self.assertIn("lo ha vuelto a descargar", self._ocupado_y_luego_libre())

    def test_de_un_modelo_borrado_no_queda_nada_que_contar(self):
        self.solo = False
        self.hub.danar(self.malo)
        self.fallar_al_generar()
        for _ in range(2):
            self.con_actividad()
        with mock.patch.object(self.ap, "catalogo_pesos", dict):
            shutil.rmtree(self.hub.carpeta)
            self.con_actividad()
        self.assertEqual([c for c in self.est["avisos"] if c.startswith(self.rp.AVISO_RESULTADO)], [])
        self.assertEqual(self.ap.comprobaciones_pedidas(), {})

    def test_si_no_se_puede_ni_mirar_el_trabajo_dice_su_fallo(self):
        with mock.patch.object(self.ap, "pedir_comprobacion", side_effect=OSError("disco lleno")):
            self.assertIsNone(self.fallar_al_generar())

    def test_lo_que_se_sabe_de_varios_modelos_no_da_por_bueno_lo_que_no_se_ha_podido_mirar(self):
        def ficha(ok=True, referencia=2):
            return {"verificada": True, "fecha": self.ap._ahora(), "ok": ok, "con_referencia": referencia, "archivos": 2}
        bien, sin_huella, danado = ficha(), ficha(referencia=1), ficha(ok=False)
        for piezas, esperado in (([bien, bien], "archivos_bien"), ([bien, sin_huella], "archivos_sin_huella"),
                                 ([sin_huella, danado], "archivos_danados"), ([bien, {}], None)):
            with self.subTest(esperado=esperado), \
                    mock.patch.object(self.ap, "integridad", lambda i, _r, p=piezas: p[int(i)]):
                self.assertEqual(self.rp.veredicto({"0": __file__, "1": __file__}, desde=time.time() - 60), esperado)
        with mock.patch.object(self.ap, "integridad", lambda i, _r: [bien, {}][int(i)]), \
                mock.patch.object(self.ap, "comprobaciones_fallidas", lambda: {"1": self.ap._ahora()}):
            self.assertEqual(self.rp.veredicto({"0": __file__, "1": __file__}, desde=time.time() - 60), "archivos_sin_comprobar")
            self.ap.pedir_comprobacion("Demo", {"0": __file__, "1": __file__})
            self.assertIsNone(self.rp.veredicto({"0": __file__, "1": __file__}, desde=time.time() - 60), "aún espera su turno")
            self.ap.descartar_sospecha("1")
            with mock.patch.object(self.ap, "trabajo_de_pesos", lambda *_a: {"creado": time.time() + 1}):
                self.rp._contar_lo_encontrado(self.est, self.vg.avisar)
        self.assertIn("no ha podido comprobar", self.est["avisos"][self.rp.AVISO_RESULTADO + "0"]["texto"], "una pieza se reparó; la otra no se sabe")


class TestPesoDeComfyUICorrupto(TestArchivoDelEstudioCorrupto):
    """Lo mismo con un archivo suelto: ComfyUI lo lee por un enlace de la carpeta de imagen."""

    def enlace(self) -> dict:
        self.ident = "diffusion_models/demo.safetensors"
        ruta = os.path.join(self.casa, "imagen", self.ident)
        os.makedirs(os.path.dirname(ruta))
        os.symlink(os.path.join(self.hub.instantanea, self.malo), ruta)
        return {"id": self.ident, "repo": "org/demo", "motor": "comfyui", "ruta_real": ruta}


class TestGestorParado(Base):
    """Sin el gestor ningún modelo responde: se vuelve a abrir solo o se dice qué programa ocupa su puerto."""

    def setUp(self):
        super().setUp()
        self.ocupado = None
        self.vivo, self.codigo, self.ocupante = False, 137, "servidor-ajeno"
        self.ordenes: list = []
        entorno = type(self.entorno)
        self.parchear(
            mock.patch.object(self.ar, "Entorno", lambda: self.entorno),
            mock.patch.object(entorno, "plist_existe", lambda _s, _e: True),
            mock.patch.object(entorno, "agente", lambda _s, _e: {"cargado": True, "pid": os.getpid() if self.vivo else None,
                                                                "ultimo_codigo": self.codigo,
                                                                "estado": "running" if self.vivo else "waiting"}),
            mock.patch.object(entorno, "ocupante", lambda _s, puerto, pid=None: 4321 if puerto == self.ocupado else None),
            mock.patch.object(entorno, "programa", lambda _s, _pid: self.ocupante),
            mock.patch.object(self.ar.averias_motor, "puertos_del_gestor", lambda: (8790, 8791)),
            mock.patch.object(self.ar.averias_motor, "gestor_por_su_cuenta", lambda: False),
            mock.patch.object(self.vg.subprocess, "run", self.launchctl))
        self.est: dict = {"avisos": {}}

    def launchctl(self, orden, **_k):
        self.ordenes.append(orden[1])
        self.vivo = self.arranca
        return types.SimpleNamespace(returncode=0, stdout="", stderr="")

    def pasada(self) -> dict:
        self.vg.vigilar_gestor_parado(self.est)
        return self.est["avisos"]

    def test_parado_se_vuelve_a_abrir_solo(self):
        self.arranca = True
        self.assertEqual([self.pasada(), self.pasada()], [{}, {}])
        self.assertEqual(self.ordenes, ["kickstart"])

    def test_el_que_alguien_paro_se_queda_parado(self):
        self.codigo = 0   # solo termina así si se le pide con `--parar`
        self.assertEqual([self.pasada(), self.pasada(), self.ordenes], [{}, {}, []])

    def test_su_motor_suelto_no_es_otro_programa_y_lo_recoge_al_abrirse(self):
        self.ocupado, self.ocupante, self.arranca = 8791, "llama-server", True
        self.assertEqual([self.pasada(), self.pasada(), self.ordenes], [{}, {}, ["kickstart"]])

    def test_si_no_arranca_avisa_con_su_boton(self):
        self.arranca = False
        self.pasada()
        aviso = self.pasada()["gestor:mcode"]
        self.assertEqual(aviso["accion"], "arreglar:mcode_parado:servidor")
        self.assertIn("ningún modelo puede responder", aviso["texto"])
        self.assertEqual(self.ordenes, ["kickstart"], "no se insiste cada minuto")

    def test_un_modelo_sin_su_servicio_lo_recupera_y_no_se_insiste_cada_minuto(self):
        catalogo = {"m1": {"propio": True, "servicio": "ai.prueba.modelo.m1", "motor": "motor-x"}}
        self.arranca = False
        agentes = os.path.join(self.casa, "LaunchAgents")
        os.makedirs(agentes)
        self.parchear(mock.patch.object(self.rutas, "AGENTES", agentes), mock.patch.object(self.rutas, "aislado", lambda: False))
        ordenes = []
        with mock.patch.object(self.vg.subprocess, "run", lambda orden, **_k: ordenes.append(os.path.basename(orden[0]))):
            self.vg.reponer_servicios(self.est, catalogo)
            self.vg.reponer_servicios(self.est, catalogo)
            self.assertEqual(ordenes, ["modelos-servicios"])
            self.est.clear()
            open(os.path.join(agentes, "ai.prueba.modelo.m1.plist"), "w").close()
            self.vg.reponer_servicios(self.est, catalogo)
            self.assertEqual(ordenes, ["modelos-servicios"], "con su servicio puesto no hay nada que crear")
            os.unlink(os.path.join(agentes, "ai.prueba.modelo.m1.plist"))
            self.parchear(mock.patch.object(self.rutas, "hay_parada_deliberada", lambda s: s == "ai.prueba.modelo.m1"))
            self.vg.reponer_servicios(self.est, catalogo)
        self.assertEqual(ordenes, ["modelos-servicios"], "el que paró la persona no se echa en falta")

    def test_con_el_puerto_ocupado_se_vuelve_a_abrir_para_que_se_mude(self):
        self.ocupado, self.arranca = 8790, True
        self.assertEqual([self.pasada(), self.pasada(), self.ordenes], [{}, {}, ["kickstart"]])

    def test_el_que_alguien_paro_se_queda_parado_aunque_otro_use_su_puerto(self):
        self.ocupado, self.codigo = 8790, 0
        self.assertEqual([self.pasada(), self.pasada(), self.ordenes], [{}, {}, []])

    def test_si_no_hay_puerto_libre_dice_quien_ocupa_el_suyo_y_al_soltarlo_sigue_solo(self):
        for puerto in (8790, 8791):
            with self.subTest(puerto=puerto):
                self.ocupado, self.vivo, self.arranca = puerto, False, False
                self.assertEqual(self.pasada(), {}, "primero se prueba a abrirlo en otro")
                aviso = self.pasada()["gestor:mcode"]
                self.assertIn(f"el {puerto} lo usa «servidor-ajeno» (proceso 4321)", aviso["texto"])
                self.assertEqual((aviso["accion"], self.ordenes), ("arreglar:mcode_parado:servidor", ["kickstart"]))
                self.ocupado, self.arranca = None, True
                self.pasada()
                self.assertEqual((self.pasada(), self.ordenes), ({}, ["kickstart", "kickstart"]))
                self.ordenes.clear()


class TestDiscoDesmontado(Base):
    def setUp(self):
        super().setUp()
        from gestor_modelos import descargas
        from gestor_modelos.pruebas.test_volumen_caido import VolumenDeMentira
        self.d = descargas
        self.volumen = VolumenDeMentira(self)
        self.raiz = os.path.dirname(descargas.COLA)
        self.modelos = os.path.join(self.casa, "modelos")
        os.makedirs(self.modelos)
        if os.path.exists(descargas.COLA):
            os.unlink(descargas.COLA)
        self.romper = None
        self.parchear(mock.patch.object(descargas, "lanzar_trabajador"), mock.patch.object(descargas, "_procesar", self.bajar),
                      mock.patch.object(self.rutas, "NVME", self.modelos))

    def bajar(self, t: dict) -> None:
        """Una descarga por partes: sigue desde lo que ya hay en el disco de los modelos."""
        destino = os.path.join(self.modelos, t["entrada"]["repo"].replace("/", "--"))
        self.d._actualizar(t["id"], estado="descargando", **self.d._yo())
        hechos = os.path.getsize(destino) if os.path.exists(destino) else 0
        for parte in range(hechos // 10, 4):
            if parte == 2 and self.romper:
                romper, self.romper = self.romper, None
                romper()
                raise OSError(6, "Device not configured")
            with open(destino, "ab") as f:
                f.write(bytes([parte]) * 10)
            self.partes.append((t["entrada"]["repo"], parte))
            self.d._actualizar(t["id"], bytes_hechos=(parte + 1) * 10)
        self.d._actualizar(t["id"], estado="hecho")

    def _con_plazo(self, operacion):
        inicio = time.monotonic()
        try:
            return operacion()
        finally:
            self.assertLess(time.monotonic() - inicio, PLAZO_S, "la operación se quedó esperando al disco")

    def test_se_avisa_con_la_causa_no_se_cuelga_y_al_volver_todo_termina(self):
        from gestor_modelos import app_api
        casos = [(disco, forma) for disco in ("estado", "modelos") for forma in ("desmontar", "colgar")]
        for disco, forma in casos:
            with self.subTest(disco=disco, forma=forma):
                raiz = self.raiz if disco == "estado" else self.modelos
                causa = "Datos no está conectado" if forma == "desmontar" else "no responde"
                self.partes: list = []
                repos = [f"{disco}/{forma}-1", f"{disco}/{forma}-2"]
                ids = [self.d.encolar({"origen": "hf", "repo": r}, {"que": r})["id"] for r in repos]
                self.romper = lambda: getattr(self.volumen, forma)(raiz)
                with redirect_stderr(io.StringIO()):
                    self.assertEqual(self._con_plazo(self.d.trabajar), 0)
                if disco == "estado":
                    aviso = self._con_plazo(self.vg.vigilar)["avisos"]["volumen:estado"]
                    self.assertIn(causa, aviso["texto"])
                    pausa = self._con_plazo(lambda: app_api.despachar(["trabajo", "pausar", ids[1], "--json"]))
                    self.assertIn(causa, pausa["error"]["mensaje"])
                else:
                    filas = {t["id"]: t for t in self._con_plazo(self.d.cola)}
                    self.assertEqual([filas[i]["estado"] for i in ids], ["en cola", "en cola"])
                    self.assertIn(causa, filas[ids[0]]["mensaje"])
                    self.assertFalse(self._con_plazo(self.d.revisar), "no se relanza lo que no puede trabajar")
                self.volumen.volver()
                self.assertTrue(self.d.revisar(), "al volver el disco se relanza la cola")
                self.assertEqual(self.d.trabajar(), 0)
                filas = {t["id"]: t for t in self.d.cola()}
                self.assertEqual([filas[i]["estado"] for i in ids], ["hecho", "hecho"])
                self.assertEqual(self.partes, [(r, p) for r in repos for p in range(4)], "ni se repite ni se pierde nada")
                if disco == "estado":
                    self.assertIsNone(self.vg.estado_sin_volumen())


if __name__ == "__main__":
    unittest.main()
