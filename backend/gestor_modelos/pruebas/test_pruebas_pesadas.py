"""Pruebas pesadas automáticas: decisiones y ventana.

Todo con datos simulados: ni se paran chats, ni se lanza nada, ni se escribe fuera del directorio temporal. Comprueba
la ventana ociosa (montaje, workers, agentes, generación, uso reciente de los chats, memoria por caso), la elección
de casos pendientes con sus reintentos, el margen del 15 % para arrancar, la cerradura entre dos procesos, la
cancelación a mitad de un caso, las guardias de un caso en marcha (tiempo, memoria, presión), el
seguimiento de un trabajo con cancelación, la parada y la recarga SIEMPRE de los dos chats a 262.144 tokens, y el
cierre de la sesión (recarga incluso si un caso falla o la ventana se cierra).
"""

from __future__ import annotations

import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import avisos, comparativa_motores, rutas  # noqa: E402
from gestor_modelos import pruebas_pesadas as pp  # noqa: E402

MADRUGADA = time.mktime((2026, 11, 27, 3, 0, 0, 0, 0, -1))
TARDE = time.mktime((2026, 11, 27, 14, 0, 0, 0, 0, -1))
MEM = {"total_gib": 128, "wired_gib": 4.0, "disponible_gib": 120.0, "margen_gib": 8.0, "presion": 1,
       "libre_gib": 100.0, "inactiva_gib": 10.0}


def caso(clave="wan14b"):
    return pp.PLAN[clave]


class Base(unittest.TestCase):
    """Directorio temporal y rutas del módulo desviadas: nada de estado real ni notificaciones."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="pruebas-pesadas-", dir=rutas.NVME_PRUEBAS)
        rutas_fake = {"ESTADO": f"{self.tmp}/estado.json", "RESULTADOS": f"{self.tmp}/resultados.jsonl",
                 "INFORME": f"{self.tmp}/informe.md", "AVISOS": f"{self.tmp}/avisos.json",
                 "MUESTRAS": f"{self.tmp}/muestras.json", "LOG": f"{self.tmp}/log.txt",
                 "INTENTOS": f"{self.tmp}/intentos.json",
                 "CERRADURA": f"{self.tmp}/lock", "SALIDA_RUNNER": f"{self.tmp}/runner.log",
                 "DIR": self.tmp}
        self.parches = [mock.patch.object(pp, k, v) for k, v in rutas_fake.items()]
        # La ventana exige «volumen montado»; el directorio temporal de la prueba hace de raíz de datos.
        self.parches.append(mock.patch.object(pp, "NVME", self.tmp))
        # Las comparativas de motores leen su propia cola real: en las pruebas el plan es el fijo.
        self.parches.append(mock.patch.object(pp, "plan_vivo", side_effect=lambda: dict(pp.PLAN)))
        for p in self.parches:
            p.start()
        self.addCleanup(self._despachar)
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.avisos = []
        self.registros = []
        self.informes = []

    def _despachar(self):
        for p in reversed(self.parches):
            p.stop()

    def sesion(self, **kw):
        base = dict(registrar_fn=lambda c, r: self.registros.append((c, r)),
                    avisar_fn=lambda c, t: self.avisos.append((c, t)),
                    informe_fn=self.informes.append)
        base.update(kw)
        return pp.ejecutar_plan(**base)


class TestHorario(unittest.TestCase):
    def test_madrugada_y_espera_ociosa(self):
        self.assertTrue(pp.en_madrugada(MADRUGADA))
        self.assertFalse(pp.en_madrugada(TARDE))
        self.assertEqual(pp.ocioso_minimo(MADRUGADA), 15)
        self.assertEqual(pp.ocioso_minimo(TARDE), 60)

    def test_memoria_requerida_por_caso(self):
        self.assertEqual(pp.memoria_requerida(caso("magnitude")), 88.9)   # 80,9 de subida + 8
        self.assertEqual(pp.memoria_requerida(caso("wan14b")), 102.4)     # 94,4 de subida + 8
        self.assertEqual(pp.memoria_requerida(caso("wan5b")), 63.5)       # 55,5 de subida + 8
        self.assertEqual(pp.memoria_requerida(caso("h3video")), 92.0)     # 84,0 de subida + 8
        self.assertEqual(pp.memoria_requerida(caso("idol3d")), 40.0)      # 32,0 de subida + 8 (medida)


class TestMemoria(unittest.TestCase):
    def test_suficiente_por_las_dos_vias(self):
        self.assertTrue(pp.memoria_suficiente(caso("magnitude"), MEM)[0])
        poco = {**MEM, "disponible_gib": 90.0}
        ok, motivo = pp.memoria_suficiente(caso("magnitude"), poco)
        self.assertFalse(ok)
        self.assertIn("88,9", motivo)
        cableado = {**MEM, "wired_gib": 40.0}       # 128-40-8 = 80 < 93,1 aunque haya 120 disponibles
        ok, motivo = pp.memoria_suficiente(caso("magnitude"), cableado)
        self.assertFalse(ok)
        self.assertIn("bajo el techo", motivo)

    def test_sin_lecturas_no_se_inventa_el_no(self):
        self.assertTrue(pp.memoria_suficiente(caso("magnitude"), {"disponible_gib": 200})[0])

    def test_lo_que_liberan_los_chats_cuenta(self):
        poco = {**MEM, "disponible_gib": 80.0, "liberable_gib": 30.1}
        self.assertTrue(pp.memoria_suficiente(caso("magnitude"), poco)[0])       # 80 + 30,1 ≥ 93,1
        self.assertFalse(pp.memoria_suficiente(caso("magnitude"), {**poco, "liberable_gib": 10.0})[0])


class TestVentana(Base):
    def v(self, **kw):
        datos = {"ahora": MADRUGADA, "montado": True, "agentes": 0, "ultima_peticion": None,
                 "chats_trabajando": (), "generando": 0, "casos": ["magnitude"], "memoria": MEM}
        datos.update(kw)
        return pp.ventana(datos.pop("memoria"), **datos)

    def test_ociosa(self):
        r = self.v(ultima_peticion=MADRUGADA - 20 * 60)
        self.assertTrue(r["ok"], r["motivo"])
        self.assertEqual(r["minutos_sin_uso"], 20.0)

    def test_motivos_de_no(self):
        self.assertIn("No encuentro la carpeta de modelos en este Mac", self.v(montado=False)["motivo"])
        self.assertIn("agente", self.v(agentes=1)["motivo"])
        self.assertIn("generación", self.v(generando=1)["motivo"])
        self.assertIn("inkling", self.v(chats_trabajando=("inkling-2-mini",))["motivo"])

    def test_uso_reciente_de_los_chats(self):
        r = self.v(ultima_peticion=MADRUGADA - 10 * 60)
        self.assertFalse(r["ok"])
        self.assertIn("hace 10 min", r["motivo"])
        # Fuera de la madrugada se exige una hora: 30 min no basta, 61 sí.
        self.assertFalse(self.v(ahora=TARDE, ultima_peticion=TARDE - 30 * 60)["ok"])
        self.assertTrue(self.v(ahora=TARDE, ultima_peticion=TARDE - 61 * 60)["ok"])

    def test_la_memoria_es_la_del_caso_que_toca(self):
        self.assertFalse(self.v(memoria={**MEM, "disponible_gib": 100.0}, casos=["wan14b"])["ok"])
        self.assertTrue(self.v(memoria={**MEM, "disponible_gib": 100.0}, casos=["magnitude"])["ok"])


class TestEleccion(Base):
    def test_pendientes_en_orden(self):
        self.assertEqual(pp.elegir({}), ["magnitude", "wan14b", "wan5b", "h3video", "idol3d"])
        self.assertEqual(pp.elegir({"hechos": {"magnitude": {"estado": "medido"}}}),
                         ["wan14b", "wan5b", "h3video", "idol3d"])
        self.assertEqual(pp.elegir({"hechos": {c: {"estado": "completado"} for c in pp.ORDEN}}), [])

    def test_reintentos_con_espera_y_tope(self):
        fallido = {"hechos": {"magnitude": {"estado": "fallido", "intentos": 1, "ultimo": 1000.0},
                              **{c: {"estado": "medido"} for c in pp.ORDEN[1:]}}}
        self.assertEqual(pp.elegir(fallido, ahora=1000.0 + 3600), [])                 # hace 1 h: aún no
        self.assertEqual(pp.elegir(fallido, ahora=1000.0 + 7 * 3600), ["magnitude"])    # hace 7 h: sí
        agotado = {"hechos": {"magnitude": {"estado": "fallido", "intentos": pp.MAX_INTENTOS,
                                            "ultimo": 1000.0}}}
        self.assertNotIn("magnitude", pp.elegir(agotado, ahora=1000.0 + 48 * 3600))
        self.assertEqual(pp.agotados(agotado), ["magnitude"])
        self.assertEqual(pp.agotados({"hechos": {"magnitude": {"estado": "medido", "intentos": 2}}}), [])


class TestGuardiaDeUnCasoEnMarcha(unittest.TestCase):
    def test_tiempo(self):
        self.assertTrue(pp.debe_cancelar(caso("wan14b"), {"segundos": 7201})[0])
        self.assertFalse(pp.debe_cancelar(caso("wan14b"), {"segundos": 100, "base_gib": 4, "wired_gib": 10})[0])

    def test_memoria_por_encima_del_plan(self):
        muestra = {"segundos": 10, "base_gib": 4.0, "wired_gib": 4.0 + 102.4}
        self.assertFalse(pp.debe_cancelar(caso("wan14b"), muestra)[0])
        muestra["wired_gib"] = 4.0 + 103.0
        ok, motivo = pp.debe_cancelar(caso("wan14b"), muestra)
        self.assertTrue(ok)
        self.assertIn("103 GB", motivo)

    def test_presion(self):
        self.assertTrue(pp.debe_cancelar(caso("magnitude"), {"segundos": 1, "presion": 2})[0])


class TestSeguimiento(unittest.TestCase):
    class Reloj:
        def __init__(self):
            self.t = 1000.0

        def __call__(self):
            return self.t

    def setUp(self):
        tmp = tempfile.mkdtemp(prefix="pesadas-log-", dir=rutas.NVME_PRUEBAS)
        parche = mock.patch.object(pp, "LOG", f"{tmp}/log.txt")
        parche.start()
        self.addCleanup(parche.stop)
        # La presión de memoria real de la máquina no debe cancelar antes que el motivo que prueba cada caso.
        from gestor_modelos import procesos
        presion = mock.patch.object(procesos, "presion_memoria", lambda: 1)
        presion.start()
        self.addCleanup(presion.stop)
        self.addCleanup(shutil.rmtree, tmp, True)

    def test_cancela_al_pasarse_de_memoria(self):
        reloj = self.Reloj()
        estados = [{"estado": "en_curso"}, {"estado": "en_curso"}]
        cancelados = []

        def mc_fn(*args, **_kw):
            if args[:2] == ("trabajo", "cancelar"):
                cancelados.append(args[2])
                return {"estado": "cancelando"}
            return estados.pop(0) if estados else {"estado": "cancelado"}

        r = pp._seguir("j1", caso("wan14b"), 4.0, mc_fn=mc_fn, wired_fn=lambda: 120.0,
                       dormir=lambda s: None, reloj=reloj, intervalo=0)
        self.assertEqual(cancelados, ["j1"])
        self.assertEqual(r["estado"], "cancelado")
        self.assertIn("memoria cableada", r["motivo"])
        self.assertEqual(r["wired_pico_gib"], 120.0)
        self.assertEqual(r["wired_subida_gib"], 116.0)

    def test_cancela_por_tiempo(self):
        reloj = self.Reloj()

        def dormir(_s):
            reloj.t += 600.0

        def mc_fn(*args, **_kw):
            return {"estado": "cancelando"} if args[:2] == ("trabajo", "cancelar") else {"estado": "en_curso"}

        r = pp._seguir("j2", caso("magnitude"), 4.0, mc_fn=mc_fn, wired_fn=lambda: 20.0,
                       dormir=dormir, reloj=reloj, intervalo=600)
        self.assertEqual(r["estado"], "en_curso")     # el trabajo no llegó a cerrarse en la espera
        self.assertIn("límite de tiempo", r["motivo"])

    def test_cancela_si_aparece_trabajo_ajeno(self):
        def mc_fn(*args, **_kw):
            return {"estado": "cancelando"} if args[:2] == ("trabajo", "cancelar") else {"estado": "en_curso"}

        r = pp._seguir("j3", caso("magnitude"), 4.0, mc_fn=mc_fn, wired_fn=lambda: 10.0, dormir=lambda s: None,
                       reloj=self.Reloj(), intervalo=0, agente_fn=lambda: True)
        self.assertIn("trabajo ajeno", r["motivo"])


class TestCorrerCaso(Base):
    def test_generacion_completada(self):
        def mc_fn(*args, entrada=None, **_kw):
            if args[:2] == ("generar", "componentes"):
                return {"estado": "completo"}
            if args == ("generar-recursos", "--json"):
                return {"recursos": [{"id": caso()["modelo"], "sha256": "a" * 64}]}
            if args[:1] == ("generar",):
                return {"job_id": "abc123"}
            return {"estado": "completado", "salidas": [{"ruta": "/x/salida.mp4"}], "metricas": {"pasos": 10}}

        r = pp.correr_caso("wan14b", caso(), mc_fn=mc_fn, wired_fn=lambda: 10.0, dormir=lambda s: None,
                           reloj=TestSeguimiento.Reloj())
        self.assertEqual((r["job_id"], r["resultado"]), ("abc123", "completado"))

    def test_sin_componentes_no_lanza(self):
        lanzado = []

        def mc_fn(*args, **_kw):
            lanzado.append(args)
            return {"estado": "faltan", "faltan": [{"nombre": "vae"}]}

        r = pp.correr_caso("wan14b", caso(), mc_fn=mc_fn, wired_fn=lambda: 0.0)
        self.assertEqual(r["resultado"], "sin componentes")
        self.assertEqual(r["motivo"], "faltan: vae")
        self.assertEqual(len(lanzado), 1)

    def test_lo_que_falta_se_dice_sin_estructuras(self):
        self.assertEqual(pp._lo_que_falta({"faltan": [{"nombre": None, "rol": "vae"}, {"nombre": "clip.safetensors"}]}),
                         "faltan: vae, clip.safetensors")
        self.assertEqual(pp._lo_que_falta({"error": {"codigo": "x", "mensaje": "Sin conexión"}}), "Sin conexión")
        self.assertEqual(pp._lo_que_falta({}), "no se pudieron comprobar los componentes")

    def test_generacion_3d_sin_modelo_y_con_entrada(self):
        vistos = []

        def mc_fn(*args, entrada=None, **_kw):
            vistos.append(args)
            if args[:1] == ("generar",) and args != ("generar", "componentes", "--json-stdin"):
                self.assertEqual(entrada["motor_id"], "idol-sdk")
                self.assertEqual(entrada["plantilla"], {"id": "idol-splat", "version": 1})
                self.assertEqual(entrada["entradas"], pp.resolver_entradas(caso("idol3d")["entradas"]))
                self.assertNotIn("modelo", entrada)
                self.assertNotIn("prompt", entrada)
                return {"job_id": "3d123"}
            return {"estado": "completado", "salidas": [{"ruta": "/x/salida.ply"}]}

        r = pp.correr_caso("idol3d", caso("idol3d"), mc_fn=mc_fn, wired_fn=lambda: 4.0,
                           dormir=lambda s: None, reloj=TestSeguimiento.Reloj())
        self.assertEqual((r["job_id"], r["resultado"]), ("3d123", "completado"))
        self.assertFalse(any(args[:2] == ("generar", "componentes") for args in vistos))
        self.assertNotIn(("generar-recursos", "--json"), vistos)

    def test_benchmark_se_firma_y_se_sigue(self):
        def mc_fn(*args, entrada=None, **_kw):
            if args[:1] == ("benchmark-ejecutar",):
                return ({"confirmacion": {"huella": "h" * 64}} if entrada and "confirmacion" not in entrada
                        else {"job_id": "b1"})
            return {"estado": "completado", "resultado": {"memoria_gib": 84.0}}

        r = pp.correr_caso("magnitude", caso("magnitude"), mc_fn=mc_fn, wired_fn=lambda: 5.0, dormir=lambda s: None,
                           reloj=TestSeguimiento.Reloj(), firmar=lambda h: {"confirmado": True, "huella": h},
                           agente_fn=None)
        self.assertEqual((r["resultado"], r["job_id"]), ("medido", "b1"))
        self.assertEqual(r["benchmark"], {"memoria_gib": 84.0})


class TestProcesos(unittest.TestCase):
    FILAS = [
        (100, 1, 12.0, "/home/x/.local/bin/claude"),
        (101, 100, 5.0, "node /home/x/claude-code/cli.js"),
        (200, 1, 50.0, "/Applications/Claude.app/Contents/MacOS/Claude"),
        (300, 1, 80.0, "/opt/homebrew/bin/python3.12 -m gestor_modelos.pruebas_pesadas --ejecutar"),
        (400, 1, 9.0, "/opt/homebrew/bin/python3.12 /home/x/.local/bin/modelos-vigilante"),
        (500, 1, 3.0, "/opt/homebrew/bin/python3.12 /home/x/.local/lib/gestor_modelos/comfyui_cliente.py"),
    ]

    def test_agentes_solo_cli_y_con_sus_hijos(self):
        self.assertEqual(pp.agentes_muestrear(self.FILAS), {100: 17.0})

    def test_trabajando_por_delta_y_por_aparicion(self):
        r = pp.agentes_trabajando({"100": 10.0}, {100: 14.0, 200: 0.5})
        self.assertEqual(r, {100: 4.0, 200: None})
        self.assertEqual(pp.agentes_trabajando({"100": 10.0}, {100: 11.0}), {})

    def test_procesos_ocupados(self):
        self.assertEqual(pp.procesos_ocupados(self.FILAS), 1)     # solo comfyui_cliente

    def test_guardia_de_actividad(self):
        muestras = iter([{100: 10.0}, {100: 10.5}, {100: 20.0}])
        guardia = pp.guardia_actividad(muestrear=lambda: next(muestras), trabajando=pp.agentes_trabajando)
        self.assertFalse(guardia())     # medio segundo desde la referencia: sigue ocioso
        self.assertTrue(guardia())      # 9,5 s de CPU entre muestras


class TestPararYRecargar(Base):
    CATALOGO = {"inkling-2-mini": {"compartido": {"servicio": "s.inkling", "puerto": 8811}},
                "ternary-bonsai-2.5-27b": {"compartido": {"servicio": "s.orca", "puerto": 8818}}}

    class Maquina:
        """`get` que responde /slots y /health mientras el servicio esté vivo, también por separado."""

        def __init__(self, ocupado=False, vivo=True):
            self.ocupado = ocupado
            self.vivos = {8811: vivo, 8818: vivo}
            self.ordenes = []

        def _puerto(self, url):
            return int(re.search(r":(\d+)/", url).group(1))

        def ejecutar(self, orden, **_kw):
            self.ordenes.append(orden)
            if orden[1] in ("kill", "kickstart"):
                puerto = 8811 if orden[-1].endswith("inkling") else 8818
                self.vivos[puerto] = orden[1] == "kickstart"
            return mock.Mock(returncode=0, stdout="", stderr="")

        def get(self, url, timeout=3):
            if not self.vivos[self._puerto(url)]:
                raise OSError("sin servicio")
            if url.endswith("/slots"):
                return [{"is_processing": self.ocupado}]
            return {"active_requests": 0}

    def test_no_corta_si_estan_trabajando(self):
        m = self.Maquina(ocupado=True)
        r = pp.parar_chats(espera_s=0, get=m.get, ejecutar=m.ejecutar, dormir=lambda s: None,
                           catalogo=self.CATALOGO)
        self.assertFalse(r["ok"])
        self.assertEqual(r["parados"], [])
        self.assertEqual(m.ordenes, [])

    def test_para_los_dos_y_dice_cuales(self):
        m = self.Maquina()
        r = pp.parar_chats(get=m.get, ejecutar=m.ejecutar, dormir=lambda s: None, catalogo=self.CATALOGO)
        self.assertTrue(r["ok"])
        self.assertEqual([s["id"] for s in r["parados"]], ["inkling-2-mini", "ternary-bonsai-2.5-27b"])
        self.assertEqual([o[3].rsplit("/", 1)[-1] for o in m.ordenes if o[1] == "kill"], ["s.inkling", "s.orca"])

    def test_recarga_los_dos_a_262144_y_comprueba_que_responden(self):
        m = self.Maquina(vivo=False)

        def mc_fn(*args, **_kw):
            return {"modelos": [{"id": s, "contexto_configurado": pp.CONTEXTO, "cargado": True}
                                for s in pp.CHATS]}

        r = pp.recargar_chats(parados=pp.servicios_chat(self.CATALOGO), get=m.get, ejecutar=m.ejecutar,
                              mc_fn=mc_fn, dormir=lambda s: None,
                              responder=lambda puerto, ident: {"responde": True, "contexto": pp.CONTEXTO})
        self.assertTrue(r["ok"], r)
        self.assertEqual([c["estado"] for c in r["chats"]], ["recargado", "recargado"])
        self.assertEqual([c["contexto"] for c in r["chats"]], [pp.CONTEXTO, pp.CONTEXTO])
        self.assertTrue(all(c["responde"] for c in r["chats"]))
        self.assertEqual([o[1] for o in m.ordenes if o[0] == "launchctl"], ["kickstart", "kickstart"])

    def test_fija_el_contexto_si_no_era_el_de_la_ventana(self):
        m = self.Maquina(vivo=False)
        llamadas = []
        estado = {s: 131072 for s in pp.CHATS}

        def mc_fn(*args, **_kw):
            llamadas.append(args)
            if args[:1] == ("contexto",):
                estado[args[1]] = int(args[2])
            return {"modelos": [{"id": s, "contexto_configurado": estado[s], "cargado": True} for s in pp.CHATS]}

        pp.recargar_chats(parados=pp.servicios_chat(self.CATALOGO), get=m.get, ejecutar=m.ejecutar, mc_fn=mc_fn,
                          dormir=lambda s: None, responder=lambda p, i: {"responde": True})
        fijados = [(a[0], a[1], a[2]) for a in llamadas if a[:1] == ("contexto",)]
        self.assertEqual(fijados, [("contexto", "inkling-2-mini", "262144"),
                                   ("contexto", "ternary-bonsai-2.5-27b", "262144")])

    def test_avisa_si_un_chat_no_vuelve(self):
        m = self.Maquina(vivo=False)

        def get(url, timeout=3):
            raise OSError("nunca")

        r = pp.recargar_chats(parados=pp.servicios_chat(self.CATALOGO), get=get, ejecutar=m.ejecutar,
                              mc_fn=lambda *a, **k: {"modelos": []}, dormir=lambda s: None,
                              responder=lambda p, i: {"responde": True})
        self.assertFalse(r["ok"])
        self.assertIn("no volvió", r["motivo"])
        self.assertEqual([c["estado"] for c in r["chats"]], ["no respondió tras 3 comprobaciones (≈64 s)"] * 2)


class TestSesion(Base):
    def parada_ok(self):
        return {"ok": True, "parados": pp.servicios_chat(TestPararYRecargar.CATALOGO), "motivo": ""}

    def test_corre_los_dos_y_recarga_al_final(self):
        recargas = []

        def correr(clave, c):
            return {"caso": clave, "resultado": "medido" if clave == "magnitude" else "completado",
                    "duracion_s": 10, "wired_pico_gib": 90.0}

        salida = self.sesion(claves=["magnitude", "wan14b"], parar=self.parada_ok, correr=correr,
                             recargar=lambda parados=None: recargas.append(parados) or {"ok": True, "chats": []},
                             ventana_fn=lambda _clave: {"ok": True, "motivo": "ociosa"})
        self.assertEqual([r["caso"] for r in salida["casos"]], ["magnitude", "wan14b"])
        self.assertEqual([c for c, _r in self.registros], ["magnitude", "wan14b"])
        self.assertEqual(len(recargas), 1)
        self.assertTrue(self.avisos)
        self.assertIn("magnitude: medido", self.avisos[-1][1])

    def test_recarga_tambien_si_un_caso_falla(self):
        recargas = []
        salida = self.sesion(claves=["magnitude"], parar=self.parada_ok,
                             correr=lambda clave, c: {"caso": clave, "resultado": "cancelado",
                                                      "motivo": "presión de memoria 2"},
                             recargar=lambda parados=None: recargas.append(parados) or {"ok": True, "chats": []},
                             ventana_fn=lambda _clave: {"ok": True, "motivo": "ociosa"})
        self.assertEqual(salida["casos"][0]["resultado"], "cancelado")
        self.assertEqual(len(recargas), 1)
        self.assertIn("cancelado", self.avisos[-1][1])

    def test_si_la_ventana_se_cierra_no_corre_el_segundo(self):
        corridos = []
        decisiones = iter([{"ok": True, "motivo": "ociosa"}, {"ok": False, "motivo": "apareció un worker"}])

        salida = self.sesion(claves=["magnitude", "wan14b"], parar=self.parada_ok,
                             correr=lambda clave, c: corridos.append(clave) or {"caso": clave, "resultado": "medido"},
                             recargar=lambda parados=None: {"ok": True, "chats": []},
                             ventana_fn=lambda _clave: next(decisiones))
        self.assertEqual(corridos, ["magnitude"])
        self.assertIn("worker", salida["abortado"])
        self.assertEqual(salida["recarga"], {"ok": True, "chats": []})

    def test_si_los_chats_no_estan_ociosos_no_se_toca_nada(self):
        recargas = []
        salida = self.sesion(claves=["magnitude"],
                             parar=lambda: {"ok": False, "parados": [], "motivo": "sigue trabajando"},
                             correr=lambda clave, c: self.fail("no se debía correr"),
                             recargar=lambda parados=None: recargas.append(parados) or {"ok": True, "chats": []},
                             ventana_fn=lambda _clave: {"ok": True, "motivo": "ociosa"})
        self.assertIn("sigue trabajando", salida["abortado"])
        self.assertEqual(recargas, [])              # no se paró nada: no hay nada que recargar

    def test_sin_pendientes_no_hace_nada(self):
        salida = self.sesion(claves=[], parar=lambda: self.fail("no"))
        self.assertEqual(salida["abortado"], "nada pendiente")


class TestQuizas(Base):
    def setUp(self):
        super().setUp()
        pp.guardar(pp.ESTADO, {})
        pp.guardar(pp.MUESTRAS, {})

    def test_no_hay_nada_pendiente(self):
        pp.guardar(pp.ESTADO, {"hechos": {c: {"estado": "medido"} for c in pp.ORDEN}})
        self.assertEqual(pp.quizas(lanzar=lambda **kw: 1), "")

    def test_lanza_con_la_maquina_ociosa(self):
        lanzado = []
        with (mock.patch.object(pp, "memoria_actual", return_value=MEM),
              mock.patch.object(pp, "agentes_muestrear", return_value={}),
              mock.patch.object(pp, "chats_trabajando", return_value=[]),
              mock.patch.object(pp, "procesos_ocupados", return_value=0),
              mock.patch.object(pp, "ultima_peticion", return_value=(time.time() - 3600, None))):
            texto = pp.quizas(lanzar=lambda **kw: lanzado.append(1) or 4242)
        self.assertEqual(lanzado, [1])
        self.assertIn("lanzo la ventana", texto)
        self.assertIn("4242", texto)

    def test_no_lanza_con_agentes_ni_sin_memoria(self):
        def no_lanzar(**kw):
            self.fail("no se debía lanzar")

        with (mock.patch.object(pp, "memoria_actual", return_value=MEM),
              mock.patch.object(pp, "agentes_muestrear", return_value={100: 20.0}),
              mock.patch.object(pp, "chats_trabajando", return_value=[]),
              mock.patch.object(pp, "procesos_ocupados", return_value=0),
              mock.patch.object(pp, "ultima_peticion", return_value=(time.time() - 3600, None))):
            self.assertIn("agente", pp.quizas(lanzar=no_lanzar))
        with (mock.patch.object(pp, "memoria_actual", return_value={**MEM, "disponible_gib": 10.0}),
              mock.patch.object(pp, "agentes_muestrear", return_value={}),
              mock.patch.object(pp, "chats_trabajando", return_value=[]),
              mock.patch.object(pp, "procesos_ocupados", return_value=0),
              mock.patch.object(pp, "ultima_peticion", return_value=(time.time() - 3600, None))):
            self.assertIn("espero ventana ociosa", pp.quizas(lanzar=no_lanzar))

    def test_no_repite_el_mismo_motivo_cada_minuto(self):
        def no_lanzar(**kw):
            self.fail("no se debía lanzar")

        with (mock.patch.object(pp, "memoria_actual", return_value=MEM),
              mock.patch.object(pp, "agentes_muestrear", side_effect=[{100: 5.0}, {100: 20.0}]),
              mock.patch.object(pp, "chats_trabajando", return_value=[]),
              mock.patch.object(pp, "procesos_ocupados", return_value=0),
              mock.patch.object(pp, "ultima_peticion", return_value=(time.time() - 3600, None))):
            self.assertIn("agente", pp.quizas(lanzar=no_lanzar))
            self.assertEqual(pp.quizas(lanzar=no_lanzar), "")     # el mismo motivo: no se anota otra vez

    def test_no_lanza_si_ya_hay_una_ventana_viva(self):
        from gestor_modelos import procesos
        pp.guardar(pp.ESTADO, {"en_curso": {"pid": os.getpid(), "casos": ["magnitude"]}})
        with mock.patch.object(procesos, "vivo", return_value=True):
            self.assertEqual(pp.quizas(lanzar=lambda **kw: self.fail("no")), "")


class TestRescate(Base):
    CHATS_SERVICIOS = [{"id": "inkling-2-mini", "servicio": "s.inkling", "puerto": 8811},
                       {"id": "ternary-bonsai-2.5-27b", "servicio": "s.orca", "puerto": 8818}]

    def test_detecta_la_ventana_muerta_con_chats_parados(self):
        pp.guardar(pp.ESTADO, {"en_curso": {"pid": 999999, "parados": ["inkling-2-mini"]}})
        with mock.patch.object(pp, "servicios_chat", return_value=self.CHATS_SERVICIOS):
            self.assertEqual([s["id"] for s in pp.pendiente_de_rescate()], ["inkling-2-mini"])
            self.assertFalse(pp.en_curso())

    def test_rescatar_recarga_y_limpia_la_marca(self):
        pp.guardar(pp.ESTADO, {"en_curso": {"pid": 999999, "parados": ["ternary-bonsai-2.5-27b"]},
                               "hechos": {"magnitude": {"estado": "medido"}}})
        recargas, avisos = [], []
        with mock.patch.object(pp, "servicios_chat", return_value=self.CHATS_SERVICIOS):
            r = pp.rescatar(recargar=lambda parados=None: recargas.append(parados) or {"ok": True, "chats": []},
                            avisar_fn=lambda c, t: avisos.append(t))
        self.assertTrue(r["ok"])
        self.assertEqual([[s["id"] for s in p] for p in recargas], [["ternary-bonsai-2.5-27b"]])
        self.assertIsNone(pp.leer(pp.ESTADO, {}).get("en_curso"))
        self.assertEqual(pp.leer(pp.ESTADO, {})["hechos"]["magnitude"]["estado"], "medido")
        self.assertIn("devueltos", avisos[0])

    def test_sin_chats_parados_solo_limpia(self):
        pp.guardar(pp.ESTADO, {"en_curso": {"pid": 999999}})
        r = pp.rescatar(recargar=lambda parados=None: self.fail("no había nada que recargar"))
        self.assertTrue(r["ok"])
        self.assertIsNone(pp.leer(pp.ESTADO, {}).get("en_curso"))

    def test_quizas_prioriza_el_rescate(self):
        pp.guardar(pp.ESTADO, {"en_curso": {"pid": 999999, "parados": ["inkling-2-mini"]}})
        capturado = []

        def lanzar(**kw):
            capturado.append(kw)
            return 777

        with mock.patch.object(pp, "servicios_chat", return_value=self.CHATS_SERVICIOS):
            texto = pp.quizas(lanzar=lanzar)
        self.assertEqual(capturado[0].get("modo"), "--rescatar")
        self.assertIn("rescate", texto)
        self.assertIn("777", texto)


class TestFirmaOperador(Base):
    """La firma de operador nunca abre el diálogo del llavero con HOME aislado."""

    def test_home_aislado_no_invoca_el_operador(self):
        with mock.patch.object(pp, "H", f"{self.tmp}/home"), \
             mock.patch.object(pp, "H_CANONICO", "/home/titular"):
            with mock.patch.object(pp.subprocess, "run", side_effect=AssertionError("no debe ejecutarse")):
                r = pp._firmar_operador("sha256:" + "a" * 32)
        self.assertEqual(r["error"]["codigo"], "firma")
        self.assertIn("HOME aislado", r["error"]["mensaje"])

    def test_home_canonico_usa_el_operador_instalado(self):
        operador = os.path.join(self.tmp, "operador")
        with open(operador, "w", encoding="utf-8") as f:
            f.write('#!/bin/sh\nprintf \'{"confirmado": true, "huella": "h"}\'\n')
        os.chmod(operador, 0o755)
        with mock.patch.object(pp, "H", self.tmp), mock.patch.object(pp, "H_CANONICO", self.tmp), \
             mock.patch.object(pp, "OPERADOR", operador):
            r = pp._firmar_operador("sha256:" + "b" * 32)
        self.assertEqual(r, {"confirmado": True, "huella": "h"})

    def test_sin_operador_canonico_avisa_sin_ejecutar(self):
        with mock.patch.object(pp, "H", self.tmp), mock.patch.object(pp, "H_CANONICO", self.tmp), \
             mock.patch.object(pp, "OPERADOR", os.path.join(self.tmp, "no-existe")):
            with mock.patch.object(pp.subprocess, "run", side_effect=AssertionError("no debe ejecutarse")):
                r = pp._firmar_operador("sha256:" + "c" * 32)
        self.assertIn("canónico", r["error"]["mensaje"])


class TestPlanPortabilidadYDocstring(Base):
    """Sin rutas absolutas en PLAN y docstring alineado con PLAN (5 fijos) y plan_vivo()."""

    @staticmethod
    def _cadenas(objeto):
        if isinstance(objeto, str):
            yield objeto
        elif isinstance(objeto, dict):
            for v in objeto.values():
                yield from TestPlanPortabilidadYDocstring._cadenas(v)
        elif isinstance(objeto, (list, tuple)):
            for v in objeto:
                yield from TestPlanPortabilidadYDocstring._cadenas(v)

    def test_plan_no_contiene_rutas_absolutas(self):
        for clave, definicion in pp.PLAN.items():
            for texto in self._cadenas(definicion):
                self.assertFalse(
                    os.path.isabs(texto) or texto.startswith("/"),
                    f"PLAN[{clave!r}] contiene una ruta absoluta: {texto!r}",
                )
                self.assertNotIn("/Volumes/", texto, f"PLAN[{clave!r}] fija un volumen: {texto!r}")
                self.assertNotIn("/home/", texto, f"PLAN[{clave!r}] fija una cuenta: {texto!r}")
                self.assertNotIn("/Users/", texto, f"PLAN[{clave!r}] fija una cuenta: {texto!r}")

    def test_resolver_entradas_resuelve_bajo_generaciones_y_bloquea_escape(self):
        raiz = os.path.join(self.tmp, "generaciones")
        os.makedirs(raiz, exist_ok=True)
        resueltas = pp.resolver_entradas(pp.PLAN["idol3d"]["entradas"], raiz=raiz)
        self.assertEqual(len(resueltas), 1)
        self.assertEqual(resueltas[0]["rol"], "imagen")
        self.assertTrue(os.path.isabs(resueltas[0]["ruta"]))
        self.assertTrue(resueltas[0]["ruta"].startswith(os.path.realpath(raiz) + os.sep))
        self.assertTrue(resueltas[0]["ruta"].endswith("imagen/2026-11-26/ca1194aa/salida_00001_.png"))
        with self.assertRaises(ValueError):
            pp.resolver_entradas([{"rol": "imagen", "ruta": "../../etc/passwd"}], raiz=raiz)

    def test_docstring_describe_plan_fijo_y_plan_vivo_por_separado(self):
        doc = pp.__doc__ or ""
        normalizado = " ".join(doc.split())
        self.assertNotIn("Los dos casos", normalizado)
        self.assertIn("PLAN", doc)
        self.assertIn("5 casos fijos", normalizado)
        for clave in ("magnitude", "wan14b", "wan5b", "h3video", "idol3d"):
            self.assertIn(clave, doc, f"Falta el caso fijo {clave!r} en el docstring")
        self.assertIn("plan_vivo()", doc)
        self.assertIn("comparativas", normalizado.lower())

    def test_resumen_estado_incluye_caso_estado_hora_y_resultado(self):
        estado = {
            "hechos": {
                "idol3d": {
                    "estado": "completado",
                    "ultimo": 1795759798.5,
                    "intentos": 2,
                    "duracion_s": 92.8,
                    "wired_pico_gib": 47.6,
                    "motivo": "",
                }
            }
        }
        filas = pp.resumen_estado(estado, plan=pp.PLAN)
        idol = next(f for f in filas if f["caso"] == "idol3d")
        self.assertEqual(idol["estado"], "completado")
        self.assertTrue(idol["hora"])
        self.assertIn("92.8", idol["resultado"])
        self.assertIn("47,6", idol["resultado"])


# Caso de cifras redondas: pide 100 GiB (92 de subida + 8), así que arranca con 115,0 y no con 114,9.
REDONDO = {"nombre": "Caso redondo", "subida_gib": 92.0, "margen_gib": 8.0, "pico_gib": 92.0, "limite_s": 60}


class TestMargenDeArranque(unittest.TestCase):
    """Un caso arranca solo con un 15 % de margen: sobre la subida medida si hay medición registrada y sobre lo que
    pide el plan si no la hay; nunca con menos de lo que pide."""

    def test_la_constante_y_el_umbral_de_cada_caso_del_plan(self):
        self.assertEqual(pp.FACTOR_ARRANQUE, 1.15)
        self.assertEqual({c: pp.memoria_de_arranque(pp.PLAN[c]) for c in pp.ORDEN},
                         {"magnitude": 93.1, "wan14b": 108.6, "wan5b": 63.9, "h3video": 105.8, "idol3d": 40.0})
        self.assertEqual(pp.memoria_de_arranque(REDONDO), 115.0)

    def test_con_medicion_el_margen_va_sobre_la_subida_medida(self):
        medido = {**REDONDO, "subida_medida": True}                          # 1,15 × 92 = 105,8
        self.assertEqual(pp.memoria_de_arranque(medido), 105.8)
        self.assertEqual(pp.memoria_suficiente(medido, {"disponible_gib": 105.8}), (True, ""))
        ok, motivo = pp.memoria_suficiente(medido, {"disponible_gib": 105.7})
        self.assertFalse(ok)
        self.assertIn("105,8 GB de memoria libre (100 del plan; 15 % sobre 92 de subida medida)", motivo)
        self.assertTrue(pp.memoria_suficiente(caso("wan14b"), {"disponible_gib": 108.6})[0])
        self.assertFalse(pp.memoria_suficiente(caso("wan14b"), {"disponible_gib": 108.5})[0])

    def test_sin_medicion_el_margen_va_sobre_lo_que_pide_el_plan(self):
        self.assertEqual({c for c in pp.ORDEN if pp.PLAN[c].get("subida_medida")},
                         {"magnitude", "wan14b", "wan5b", "idol3d"})          # MiniMax H3 en vídeo es una estimación
        self.assertFalse(pp.memoria_suficiente(caso("h3video"), {"disponible_gib": 105.7})[0])
        comparativa = comparativa_motores.memoria_caso({"pesos_gib": 40, "contexto": 32768})   # estimada
        self.assertNotIn("subida_medida", comparativa)
        self.assertGreaterEqual(pp.memoria_de_arranque(comparativa),
                                pp.memoria_requerida(comparativa) * pp.FACTOR_ARRANQUE - 1e-9)

    def test_con_medicion_nunca_se_arranca_con_menos_de_lo_que_pide(self):
        # IDOL: 1,15 × 32 = 36,8, por debajo de los 40 que pide y que la guardia le deja subir.
        self.assertEqual(pp.memoria_de_arranque(caso("idol3d")), 40.0)
        self.assertFalse(pp.memoria_suficiente(caso("idol3d"), {"disponible_gib": 39.9})[0])

    def test_limite_exacto_por_lo_que_puede_entregar_el_sistema(self):
        self.assertEqual(pp.memoria_suficiente(REDONDO, {"disponible_gib": 115.0}), (True, ""))
        for libre in (114.9, 100.0, 99.9):   # una décima por debajo, justo lo del plan y menos
            ok, motivo = pp.memoria_suficiente(REDONDO, {"disponible_gib": libre})
            self.assertFalse(ok, libre)
            self.assertIn("115 GB de memoria libre (100 del plan + 15 %)", motivo)
            self.assertTrue(avisos.es_causa_de_entorno(motivo), "un aplazamiento no es un fallo del caso")

    def test_limite_exacto_bajo_el_techo_del_cableado(self):
        base = {"total_gib": 135, "margen_gib": 8.0, "disponible_gib": 200.0}
        self.assertTrue(pp.memoria_suficiente(REDONDO, {**base, "wired_gib": 12.0})[0])     # 135-12-8 = 115,0
        ok, motivo = pp.memoria_suficiente(REDONDO, {**base, "wired_gib": 12.1})
        self.assertFalse(ok)
        self.assertIn("quedan 114,9 GB bajo el techo", motivo)

    def test_limite_exacto_sumando_lo_que_liberan_los_chats(self):
        self.assertTrue(pp.memoria_suficiente(REDONDO, {"disponible_gib": 84.9, "liberable_gib": 30.1})[0])
        self.assertFalse(pp.memoria_suficiente(REDONDO, {"disponible_gib": 84.8, "liberable_gib": 30.1})[0])

    def test_cada_caso_del_plan_en_su_limite(self):
        for clave in pp.ORDEN:
            umbral = pp.memoria_de_arranque(pp.PLAN[clave])
            self.assertTrue(pp.memoria_suficiente(pp.PLAN[clave], {"disponible_gib": umbral})[0], clave)
            self.assertFalse(pp.memoria_suficiente(pp.PLAN[clave], {"disponible_gib": round(umbral - 0.1, 1)})[0],
                             clave)

    def test_sin_medida_de_memoria_libre_se_aplaza(self):
        for memoria in ({}, {"total_gib": 128, "wired_gib": 4.0}, {"disponible_gib": None}):
            ok, motivo = pp.memoria_suficiente(REDONDO, memoria)
            self.assertFalse(ok, memoria)
            self.assertIn("no se pudo medir la memoria libre", motivo)


class MaquinaOciosa(Base):
    """La ventana de verdad (`_ventana_ahora`) con memoria y procesos inyectados."""

    def setUp(self):
        super().setUp()
        self.memoria = {"disponible_gib": 100.0}
        self.procesos = 0
        for nombre, falso in (("memoria_actual", lambda: dict(self.memoria)),
                              ("chats_trabajando", lambda: []),
                              ("procesos_ocupados", lambda: self.procesos), ("ultima_peticion", lambda: (None, None)),
                              ("_nvme_montado", lambda: True)):
            parche = mock.patch.object(pp, nombre, falso)
            parche.start()
            self.addCleanup(parche.stop)
        self.corridos = []

    def correr(self, clave, _caso):
        self.corridos.append(clave)
        return {"caso": clave, "nombre": clave, "resultado": "completado"}

    def parada(self):
        return {"ok": True, "parados": [], "motivo": ""}


class TestAplazamientoPorCaso(MaquinaOciosa):
    def test_se_mide_el_caso_que_va_a_arrancar_y_no_el_primero_pendiente(self):
        # 100 GiB valen para `magnitude` (primero pendiente) pero no para `wan14b`, que es el que se va a lanzar.
        salida = self.sesion(claves=["wan14b"], parar=self.parada, correr=self.correr)
        self.assertEqual(self.corridos, [])
        self.assertEqual([(c, r["resultado"]) for c, r in self.registros], [("wan14b", "aplazado")])
        self.assertIn("108,6 GB de memoria libre", self.registros[0][1]["motivo"])
        self.assertIn("108,6", pp.resumen_sesion(salida))

    def test_un_caso_que_no_cabe_no_bloquea_a_los_siguientes(self):
        salida = self.sesion(claves=["wan14b", "wan5b"], parar=self.parada, correr=self.correr)
        self.assertEqual(self.corridos, ["wan5b"])
        self.assertEqual([r["resultado"] for r in salida["casos"]], ["aplazado", "completado"])
        self.assertIsNone(salida["abortado"])

    def test_la_ventana_abre_si_cabe_alguno_y_dice_si_solo_falta_memoria(self):
        libre = {"disponible_gib": 100.0}
        self.assertTrue(pp.ventana(libre, casos=["wan14b", "wan5b"])["ok"])
        sin_sitio = pp.ventana(libre, casos=["wan14b"])
        self.assertEqual((sin_sitio["ok"], sin_sitio.get("solo_memoria")), (False, True))
        self.assertNotIn("solo_memoria", pp.ventana(libre, casos=["wan14b"], agentes=1))

    def test_aplazado_no_gasta_intentos_y_vuelve_a_la_cola(self):
        self.sesion(claves=["wan14b"], parar=self.parada, correr=self.correr, registrar_fn=pp.registrar)
        hecho = pp.leer(pp.ESTADO, {})["hechos"]["wan14b"]
        self.assertEqual((hecho["estado"], hecho["intentos"]), ("aplazado", 0))
        self.assertIn("memoria libre", hecho["motivo"])
        self.assertIn("wan14b", pp.elegir(pp.leer(pp.ESTADO, {})))


class TestRegistroDeLaEspera(MaquinaOciosa):
    def test_la_falta_de_memoria_no_se_anota_cada_minuto_aunque_cambien_las_cifras(self):
        def no_lanzar(**_kw):
            self.fail("no se debía lanzar")

        with mock.patch.object(pp, "agentes_muestrear", return_value={}):
            self.memoria = {"disponible_gib": 10.0}
            self.assertIn("puede entregar 10 GB", pp.quizas(lanzar=no_lanzar, ahora=MADRUGADA))
            self.memoria = {"disponible_gib": 10.4}
            self.assertEqual(pp.quizas(lanzar=no_lanzar, ahora=MADRUGADA + 60), "")
            self.assertIn("10,4", pp.quizas(lanzar=no_lanzar, ahora=MADRUGADA + 60 + pp.ESPERA_ANOTAR_S))


class TestConTrabajoNoArranca(MaquinaOciosa):
    def test_ejecutar_no_abre_la_ventana(self):
        self.procesos = 1
        with mock.patch.object(pp, "parar_chats", side_effect=AssertionError("no se tocan los chats")), \
             mock.patch.object(pp, "correr_caso", side_effect=AssertionError("no se corre nada")):
            self.assertEqual(pp.main(["--ejecutar"]), 4)
        self.assertNotIn("en_curso", pp.leer(pp.ESTADO, {}))
        self.assertFalse(pp.ocupado(), "la cerradura quedó libre")

    def test_un_proceso_que_aparece_entre_casos_cierra_la_ventana(self):
        def correr(clave, _caso):
            self.procesos = 3
            return self.correr(clave, _caso)

        salida = self.sesion(claves=["wan5b", "idol3d"], parar=self.parada, correr=correr)
        self.assertEqual(self.corridos, ["wan5b"])
        self.assertIn("3 proceso(s)", salida["abortado"])


# Lanzador real en otro proceso: `main`, `ejecutar_plan`, `correr_caso`, `_seguir` y `mc` son los de verdad; solo se
# sustituyen la máquina (memoria, chats, notificaciones) y `modelos-control`.
LANZADOR = """
import sys, time
sys.path.insert(0, sys.argv[1])
from gestor_modelos import pruebas_pesadas as pp, procesos
tmp = sys.argv[2]

def anotar(texto):
    with open(tmp + "/ordenes", "a") as f:
        f.write(texto + "\\n")

for nombre, archivo in (("ESTADO", "estado.json"), ("RESULTADOS", "resultados.jsonl"), ("INFORME", "informe.md"),
                        ("AVISOS", "avisos.json"), ("CERRADURA", "lock"), ("LOG", "log.txt"), ("MC", "mc")):
    setattr(pp, nombre, tmp + "/" + archivo)
pp.DIR, pp.MUESTRA_S = tmp, 0.05
caso = {"nombre": "Caso de prueba", "clase": "generacion", "tipo": "imagen", "modo": "txt2img", "plantilla": "p",
        "parametros": {}, "subida_gib": 1.0, "margen_gib": 1.0, "pico_gib": 1.0, "limite_s": 600}
pp.plan_vivo = lambda: {"prueba": caso}
pp._ventana_ahora = lambda casos=None, plan=None: {"ok": True, "motivo": "ociosa"}
pp.guardia_actividad = lambda: None
pp.avisar = lambda clave, texto: None
procesos.wired_gib = lambda: 5.0
procesos.presion_memoria = lambda: 1

def parar():
    anotar("parar")
    return {"ok": True, "motivo": "", "parados": [{"id": "chat-falso", "servicio": "s", "puerto": 1}]}

def recargar(parados=None):
    anotar("recargar-inicio")
    time.sleep(1.0)
    anotar("recargar-fin")
    return {"ok": True, "chats": []}

pp.parar_chats, pp.recargar_chats = parar, recargar
raise SystemExit(pp.main(["--ejecutar"]))
"""

CONTROL_FALSO = """
import json, os, sys
tmp = os.path.dirname(os.path.abspath(__file__))
orden = sys.argv[1:3]
with open(tmp + "/ordenes", "a") as f:
    f.write(" ".join(orden) + "\\n")
if orden[0] == "generar":
    print(json.dumps({"job_id": "j1"}))
elif orden == ["trabajo", "cancelar"]:
    open(tmp + "/cancelado", "w").close()
    print("{}")
else:
    print(json.dumps({"estado": "cancelado" if os.path.exists(tmp + "/cancelado") else "en_curso"}))
"""


class TestDosProcesosYCancelacion(Base):
    def setUp(self):
        super().setUp()
        for nombre, texto in (("lanzador.py", LANZADOR), ("mc", f"#!{sys.executable}\n{CONTROL_FALSO}")):
            with open(f"{self.tmp}/{nombre}", "w", encoding="utf-8") as f:
                f.write(texto)
        os.chmod(f"{self.tmp}/mc", 0o700)

    def lanzar(self):
        p = subprocess.Popen([sys.executable, f"{self.tmp}/lanzador.py", LIB, self.tmp],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

        def cerrar():
            if p.poll() is None:
                p.kill()
            p.wait(timeout=30)

        self.addCleanup(cerrar)
        return p

    def ordenes(self):
        try:
            with open(f"{self.tmp}/ordenes", encoding="utf-8") as f:
                return f.read().splitlines()
        except OSError:
            return []

    def esperar(self, orden):
        limite = time.monotonic() + 60
        while orden not in self.ordenes():
            self.assertLess(time.monotonic(), limite, f"no llegó «{orden}»: {self.ordenes()}")
            time.sleep(0.05)

    def test_dos_lanzadores_uno_corre_y_term_libera_trabajo_chats_y_cerradura(self):
        primero = self.lanzar()
        self.esperar("trabajo estado")
        self.assertTrue(pp.ocupado())
        self.assertEqual(self.lanzar().wait(timeout=60), 3, "el segundo lanzador debía retirarse")
        self.assertEqual(self.ordenes().count("parar"), 1)
        self.assertEqual(sum(o.startswith("generar") for o in self.ordenes()), 1)

        primero.send_signal(signal.SIGTERM)
        self.esperar("recargar-inicio")
        primero.send_signal(signal.SIGTERM)      # un segundo TERM no puede dejar la recarga a medias
        self.assertEqual(primero.wait(timeout=60), 143)
        ordenes = self.ordenes()
        self.assertIn("recargar-fin", ordenes)
        self.assertLess(ordenes.index("trabajo cancelar"), ordenes.index("recargar-inicio"),
                        "el trabajo se cancela antes de devolver los chats")
        self.assertFalse(pp.ocupado())
        self.assertNotIn("en_curso", pp.leer(pp.ESTADO, {}))


class TestInterrupciones(Base):
    def test_ctrl_c_durante_el_seguimiento_cancela_el_trabajo(self):
        ordenes = []

        def mc_fn(*args, **_kw):
            ordenes.append(args[:2])
            if args[:1] == ("generar",):
                return {"job_id": "j9"}
            return {"estado": "cancelado" if ("trabajo", "cancelar") in ordenes else "en_curso"}

        def dormir(_s):
            raise KeyboardInterrupt

        peticion = {**caso("idol3d"), "entradas": []}
        with self.assertRaises(KeyboardInterrupt):
            pp.correr_caso("idol3d", peticion, mc_fn=mc_fn, wired_fn=lambda: 4.0, dormir=dormir,
                           reloj=TestSeguimiento.Reloj())
        self.assertIn(("trabajo", "cancelar"), ordenes)

    def test_term_mientras_se_paran_los_chats_devuelve_el_ya_parado(self):
        m = TestPararYRecargar.Maquina()

        def ejecutar(orden, **kw):
            if orden[1] == "kill" and orden[-1].endswith("orca"):
                raise SystemExit(143)
            return m.ejecutar(orden, **kw)

        with self.assertRaises(SystemExit):
            pp.parar_chats(get=m.get, ejecutar=ejecutar, dormir=lambda s: None,
                           catalogo=TestPararYRecargar.CATALOGO)
        self.assertTrue(m.vivos[8811], "el primer chat se volvió a arrancar")

    def test_rescatar_llega_a_ejecutarse(self):
        with mock.patch.object(pp, "rescatar", return_value={"ok": True, "motivo": ""}) as rescate:
            self.assertEqual(pp.main(["--rescatar"]), 0)
        rescate.assert_called_once_with()
        self.assertFalse(pp.ocupado())


if __name__ == "__main__":
    unittest.main()
