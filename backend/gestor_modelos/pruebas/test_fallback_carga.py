"""Pruebas del fallback de hardware de carga y vigilante, con estado aislado.

Cubren alternativas, verificación de la degradación, presupuesto de reinicios, concurrencia del pin,
avisos y códigos del contrato. Los dobles son los de `test_fallback_hardware` y `test_carga_modelos`:
ninguna prueba toca un motor real, el registro real, el llavero ni SecurityAgent.
"""

from __future__ import annotations

import contextlib
import copy
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import almacenamiento_config, rutas  # noqa: E402
from gestor_modelos import fallback_hardware as fh  # noqa: E402
from gestor_modelos.pruebas.test_carga_modelos import diagnostico_falso, limpiar_trabajos_creados  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

IDENT = "modelo-de-prueba"


def setUpModule():
    """la suite exige un HOME y un estado bajo el temporal; si no, falla sin escribir nada."""
    if not rutas.aislado():
        raise AssertionError("prueba sin GESTOR_PRUEBA: se escribiría el estado real")
    home = os.path.realpath(os.path.expanduser("~"))
    for base in (os.path.realpath(rutas.NVME_PRUEBAS), os.path.realpath(rutas.BRIDA_TMP)):
        if os.path.commonpath((home, base)) == base:
            break
    else:
        raise AssertionError(f"HOME sin aislar ({home} fuera del sandbox de pruebas)")
    estado = os.path.realpath(rutas.ESTADO)
    if os.path.commonpath((estado, base)) != base:
        raise AssertionError(f"rutas.ESTADO fuera del sandbox ({estado})")


def perfil_falso(**cambios) -> dict:
    perfil = {
        "ram_gib": 64.0,
        "chip": "Apple M3 Max",
        "ancho_banda_gbs": 400.0,
        "techo_wired_gib": 64.0,
        "techo_wired_actual_gib": 60.0,
        "wired_reposo_gib": 6.0,
    }
    perfil.update(cambios)
    return perfil


def aplicado(**extra) -> dict:
    return {"estado": "aplicado", "motor": "llamacpp", "contexto": 32768, "ok": True, **extra}


class Base(unittest.TestCase):
    """Entorno aislado: dos motores (omlx actual de 70 GiB, llamacpp alternativo de 0.5 GiB), registro
    y perfil falsos, y estado de degradación en una carpeta temporal que se borra incluso si la prueba
    falla (`addCleanup`). El catálogo y los overrides se escriben en el estado aislado para que
    `_spec_vigente` los lea de verdad."""

    def setUp(self):
        _firma_clave.sin_firma(self)
        self.tmp = tempfile.mkdtemp(prefix="fallback-carga-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.tmp, True)
        # El estado se limpia para que ningún resto de otra prueba (p. ej. «motores-vetos.creado»)
        # falle cerrado; el sandbox es por archivo, no por prueba.
        if os.path.isdir(rutas.ESTADO):
            for nombre in os.listdir(rutas.ESTADO):
                ruta = os.path.join(rutas.ESTADO, nombre)
                if not os.path.isdir(ruta):
                    os.remove(ruta)
        self.estado = os.path.join(self.tmp, "fallback-hardware.json")
        self.eventos = []
        self.parchear(fh, "_ruta_estado", lambda: self.estado)
        self.parchear(fh.comparativa_motores, "auditar",
                      lambda evento, **campos: self.eventos.append((evento, campos)))
        self.parchear(fh.motores, "registro",
                      lambda: {"omlx": {"nombre": "oMLX"}, "llamacpp": {"nombre": "llama.cpp"}})
        self.parchear(fh.motores, "resolver", lambda ident: ident)
        self.parchear(fh.motores, "version_instalada", lambda ident: "1.0")
        self.parchear(fh.hardware, "perfil", lambda: perfil_falso())
        self.parchear(fh, "memoria_actual", lambda: 10.0)
        self.spec = self.spec_dos_motores()
        self.escribir_catalogo()

    def parchear(self, objetivo, atributo, nuevo):
        parche = parches_motores.parchear(objetivo, atributo, nuevo)
        parche.start()
        self.addCleanup(parche.stop)
        return parche

    def escribir_catalogo(self, spec=None, overrides=None):
        with open(rutas.CATALOGO, "w", encoding="utf-8") as archivo:
            json.dump({"modelos": {IDENT: spec if spec is not None else self.spec}}, archivo, ensure_ascii=False)
        # El pin por omisión se marca «auto» (el motor lo elige Brida), para que el fallback pueda
        # degradarlo. Un pin heredado sin origen se trata como «usuario», así
        # que las pruebas de la marca de origen siembran su propio origen. Sin overrides no queda
        # residuo de otra prueba: el sandbox es por archivo, no por prueba.
        datos = dict(overrides) if overrides is not None else {}
        datos.setdefault("origen_motor", "auto")
        with open(rutas.OVERRIDES, "w", encoding="utf-8") as archivo:
            json.dump({IDENT: datos}, archivo, ensure_ascii=False)

    def binario(self, nombre="motor") -> str:
        ruta = os.path.join(self.tmp, nombre)
        with open(ruta, "w", encoding="utf-8") as archivo:
            archivo.write("#!/bin/sh\nexit 0\n")
        os.chmod(ruta, 0o755)
        return ruta

    def pesos(self, nombre="pesos.gguf") -> str:
        ruta = os.path.join(self.tmp, nombre)
        with open(ruta, "w", encoding="utf-8") as archivo:
            archivo.write("GGUF")
        return ruta

    def motor(self, nombre, *, pesos_gib, kv=32, contexto_max=262144) -> dict:
        return {
            "motor": nombre,
            "binario": self.binario(f"bin-{nombre}"),
            "ruta": self.pesos(f"{nombre}.gguf"),
            "pesos_gib": pesos_gib,
            "kv_kib_por_token": kv,
            "contexto_max": contexto_max,
        }

    def spec_dos_motores(self, *, actual_pesos=70.0, alt=None) -> dict:
        omlx = self.motor("omlx", pesos_gib=actual_pesos)
        llamacpp = alt or self.motor("llamacpp", pesos_gib=0.5)
        return {
            "motor": "omlx",
            "motor_elegido": "omlx",
            "contexto": 32768,
            "contexto_max": 262144,
            "pesos_gib": actual_pesos,
            "kv_kib_por_token": 64,
            "binario": omlx["binario"],
            "ruta": omlx["ruta"],
            "motores": {"omlx": omlx, "llamacpp": llamacpp},
        }


class TestRegistroVigilante(Base):
    def test_primera_pareja_no_borra_contadores_compartidos(self):
        estado = fh._vacio()
        estado["errores"][IDENT] = [10.0]
        estado["degradaciones_log"][IDENT] = [20.0]
        fh._guardar_estado(estado)
        resultado = fh.registrar_par_vigilante(IDENT, "omlx", "auto")
        guardado = fh._leer_estado()
        self.assertTrue(resultado["primero"])
        self.assertEqual(guardado["errores"][IDENT], [10.0])
        self.assertEqual(guardado["degradaciones_log"][IDENT], [20.0])

    def test_cambio_usuario_limpia_contadores_compartidos_bajo_el_cerrojo(self):
        estado = fh._vacio()
        estado["vigilante"][IDENT] = {"par": {"motor": "omlx", "origen": "auto"}, "cupo": 1}
        estado["errores"][IDENT] = [10.0]
        estado["degradaciones_log"][IDENT] = [20.0]
        fh._guardar_estado(estado)
        resultado = fh.registrar_par_vigilante(IDENT, "llamacpp", "usuario")
        guardado = fh._leer_estado()
        self.assertTrue(resultado["cambio_usuario"])
        self.assertEqual(guardado["vigilante"][IDENT]["par"],
                         {"motor": "llamacpp", "origen": "usuario"})
        self.assertEqual(guardado["errores"][IDENT], [])
        self.assertEqual(guardado["degradaciones_log"][IDENT], [])
        self.assertIsInstance(guardado["errores"][IDENT], list)
        self.assertIsInstance(guardado["degradaciones_log"][IDENT], list)

    def test_tope_de_errores_persiste_aviso_fallback(self):
        from gestor_modelos import avisos, carga

        estado = fh._vacio()
        estado["errores"][IDENT] = [time.time() - 3, time.time() - 2, time.time() - 1]
        fh._guardar_estado(estado)
        with mock.patch.object(carga, "_pin_cambiado", return_value=False):
            resultado = carga._degradar_trabajo(
                IDENT, {"motor": "omlx", "contexto": 32768}, {}, causa="no-cabe")
        self.assertEqual(resultado["aviso"], f"fallback:{IDENT}")
        self.assertTrue(resultado["aviso_guardado"])
        guardado = json.loads(Path(rutas.estado("vigilante.json")).read_text(encoding="utf-8"))
        self.assertEqual(guardado["avisos"][f"fallback:{IDENT}"]["texto"], resultado["mensaje"])

    def test_guardar_pasada_del_vigilante_conserva_aviso_concurrente(self):
        from gestor_modelos import avisos

        ruta = rutas.estado("vigilante.json")
        avisos_iniciales = {"otro": {"texto": "previo", "desde": 1}}
        estado_vigilante = {"avisos": copy.deepcopy(avisos_iniciales), "ultima": 2}
        Path(ruta).parent.mkdir(parents=True, exist_ok=True)
        Path(ruta).write_text(json.dumps({"avisos": avisos_iniciales}), encoding="utf-8")
        avisos.registrar_aviso_vigilante(f"fallback:{IDENT}", "se agotó el tope", ahora=3)
        avisos.guardar_estado_vigilante(estado_vigilante, avisos_iniciales, ruta)
        guardado = json.loads(Path(ruta).read_text(encoding="utf-8"))
        self.assertIn(f"fallback:{IDENT}", guardado["avisos"])
        self.assertEqual(guardado["ultima"], 2)

    def test_degradacion_verificada_registra_pareja_auto_y_presupuesto(self):
        from gestor_modelos import carga

        aplicado = {"estado": "degradado", "motor": "llamacpp", "contexto": 32768,
                    "idempotente": False, "veredicto": "Usé llama.cpp"}
        with mock.patch.object(carga, "_pin_cambiado", return_value=False), \
             mock.patch.object(fh, "degradar", return_value=aplicado):
            resultado = carga._degradar_trabajo(
                IDENT, {"motor": "omlx", "contexto": 32768}, {}, causa="no-cabe")
        estado = fh._leer_estado()
        par = estado["vigilante"][IDENT]
        self.assertTrue(resultado["verificado"])
        self.assertEqual(par["par"], {"motor": "llamacpp", "origen": "auto"})
        self.assertEqual(par["cupo"], fh.CUPO_DEGRADADO)
        self.assertEqual(par["reinicios"], [])

    def test_revertir_sin_cambio_no_envia_aviso(self):
        from gestor_modelos import comparativa_motores

        notificaciones = []
        with mock.patch.object(comparativa_motores, "leer", return_value={
                IDENT: {"motor": "omlx", "contexto": 32768}}), \
             mock.patch.object(comparativa_motores, "sprint") as sprint, \
             mock.patch.object(comparativa_motores, "avisar",
                               side_effect=lambda *a, **k: notificaciones.append(a)):
            resultado = comparativa_motores.revertir(
                IDENT, {"motor": "omlx", "contexto": 32768}, "la carga no respondió")
        self.assertTrue(resultado["sin_cambio"])
        self.assertEqual(notificaciones, [])
        sprint.assert_not_called()

    def test_revertir_no_confunde_el_registro_caducado_con_el_override_actual(self):
        from gestor_modelos import comparativa_motores

        self.escribir_catalogo(overrides={
            "motor_elegido": "llamacpp", "origen_motor": "auto", "contexto": 8192})
        with mock.patch.object(comparativa_motores, "leer", return_value={
                IDENT: {"motor": "omlx", "contexto": 32768}}), \
             mock.patch.object(comparativa_motores, "sprint", return_value=(False, "el CAS lo rechazó")) as sprint, \
             mock.patch.object(comparativa_motores, "avisar") as avisar:
            resultado = comparativa_motores.revertir(
                IDENT, {"motor": "omlx", "contexto": 32768}, "la carga no respondió")
        self.assertFalse(resultado["ok"])
        sprint.assert_called_once()
        avisar.assert_not_called()

    def test_revertir_registra_la_pareja_automatica_restaurada(self):
        from gestor_modelos import comparativa_motores

        self.escribir_catalogo(overrides={
            "motor_elegido": "llamacpp", "origen_motor": "auto", "contexto": 8192})
        with mock.patch.object(comparativa_motores, "leer", return_value={
                IDENT: {"motor": "llamacpp", "contexto": 8192}}), \
             mock.patch.object(comparativa_motores, "sprint", return_value=(True, "ok")), \
             mock.patch.object(comparativa_motores, "guardar"), \
             mock.patch.object(comparativa_motores, "avisar"):
            resultado = comparativa_motores.revertir(
                IDENT, {"motor": "omlx", "contexto": 32768}, "la carga no respondió")
        self.assertTrue(resultado["ok"])
        par = fh._leer_estado()["vigilante"][IDENT]
        self.assertEqual(par["par"], {"motor": "omlx", "origen": "auto"})
        self.assertEqual(par["cupo"], fh.CUPO_DEGRADADO)
        self.assertEqual(par["reinicios"], [])


class TestAlternativas(Base):
    """Las alternativas solo se publican cuando el modelo no cabe, con motivo calculado y veredicto de
    propuesta («Podría usar…», nunca «Usé…»). Ningún motor vetado, bloqueado o experimental se
    propone. `diagnostico` corre de verdad; solo se doblan la capacidad, la guardia y el registro."""

    def setUp(self):
        super().setUp()
        from gestor_modelos import carga, sondas

        self.carga = carga
        self.cabe = True
        self.motivo = "necesita 70 GB y quedan 20 GB libres"
        self.parchear(carga, "_catalogo", lambda: {IDENT: self.spec})
        self.parchear(carga, "_fila", lambda _i: {
            "contexto_configurado": 32768, "contexto_maximo_modelo": 262144,
            "contexto_max_ahora": 32768, "contexto_max_absoluto": 32768, "necesita_gib": 70.0,
            "memoria": {"total_gib": 64, "wired_gib": 10.0, "libre_gib": 54.0,
                        "techo_gib": 64.0, "wired_reposo_gib": 6.0}})
        self.parchear(carga, "_activo",
                      lambda _i: {"activo": False, "en_vuelo": 0, "sesiones": 0, "usuarios": []})
        self.parchear(carga, "_cargados", lambda: [])
        self.parchear(carga, "_voz_ociosa", lambda: None)
        self.parchear(carga, "_wired", lambda: 10.0)
        self.parchear(sondas, "prevision_para_carga", self.prevision)

    def prevision(self, ident, motor, contexto, **kwargs):
        return {"evaluaciones": [{"contexto": contexto, "cabe_ahora": self.cabe,
                                 "puede_cargar": True, "motivo": self.motivo}],
                "arranque_bloqueado": {}}

    def diagnostica(self, *, cabe, motivo=None):
        self.cabe = cabe
        if motivo is not None:
            self.motivo = motivo
        return self.carga.diagnostico(IDENT)

    def test_el_sobre_no_publica_alternativas_cuando_el_modelo_cabe(self):
        d = self.diagnostica(cabe=True)
        self.assertTrue(d["cabe_ahora"])
        # El sobre de un modelo que cabe no cambia — ni se calcula la lista.
        self.assertNotIn("alternativas", d)

    def test_un_motor_que_no_cabe_conserva_la_salida_completa_de_main(self):
        # La salida completa de HEAD 0d6ca752 para este fixture no llevaba «alternativas».
        motor = self.spec["motores"]["omlx"]
        self.spec["motores"] = {"omlx": motor}
        self.escribir_catalogo()
        d = self.diagnostica(cabe=False)
        esperado = {
            "modelo": IDENT, "en_catalogo": True, "nombre": IDENT,
            "motor": "omlx", "servicio": None, "puerto": None,
            "cargado": False, "usuarios": [], "en_vuelo": 0, "sesiones": 0, "contestando": False,
            "interrumpir": [], "contexto_configurado": 32768, "contexto_maximo_modelo": 262144,
            "contexto_max_ahora": 32768, "contexto_max_absoluto": 32768,
            "contexto": 32768, "contexto_origen": "elegido", "necesita_gib": 70.0,
            "cabe_ahora": False, "puede_cargar": True, "motivo": self.motivo,
            "prevision": {"contexto": 32768, "cabe_ahora": False, "puede_cargar": True,
                          "motivo": self.motivo},
            "memoria": {"total_gib": 64, "wired_gib": 10.0, "libre_gib": 54.0,
                        "techo_gib": 64.0, "wired_reposo_gib": 6.0},
            "liberables": [], "apagar": [],
            "bloqueos": [{"codigo": "memoria", "mensaje": (
                f"No cabe: {self.motivo}. Ni apagando el resto de modelos cabría en este Mac.")}],
            "avisos": [], "error": None,
        }
        self.assertEqual(d, esperado)

    def test_el_sobre_publica_alternativas_con_veredicto_de_propuesta_cuando_no_cabe(self):
        d = self.diagnostica(cabe=False)
        self.assertFalse(d["cabe_ahora"])
        alternativas = d.get("alternativas")
        self.assertIsInstance(alternativas, list)
        self.assertTrue(alternativas, "debe proponer al menos el motor alternativo")
        propuesta = next(a for a in alternativas if a["motor"] == "llamacpp")
        # Propuesta, no uso pasado; el motivo se calcula del diagnóstico.
        self.assertTrue(propuesta["veredicto"].startswith("Podría usar "), propuesta["veredicto"])
        self.assertNotIn("Usé", propuesta["veredicto"])
        self.assertIn(self.motivo, propuesta["veredicto"])
        self.assertEqual(propuesta["nombre"], "llama.cpp")
        self.assertGreater(propuesta["memoria_gib"], 0)

    def test_el_motivo_se_calcula_del_diagnostico_y_no_es_un_literal(self):
        motivo = "la guardia pidió 90 GB y el Mac solo tiene 12 GB libres"
        d = self.diagnostica(cabe=False, motivo=motivo)
        propuesta = next(a for a in d["alternativas"] if a["motor"] == "llamacpp")
        self.assertIn(motivo, propuesta["veredicto"])

    def test_el_motor_no_instalado_queda_fuera_con_su_motivo(self):
        # filtro 1: un motor no instalado no se propone; su motivo es el de `_disponible`.
        self.parchear(fh, "_disponible", lambda _m, _s: "llama.cpp no está instalado")
        d = self.diagnostica(cabe=False)
        motores = [a["motor"] for a in d.get("alternativas") or []]
        self.assertNotIn("llamacpp", motores, "el motor no instalado no se propone")
        motivo = next(f["motivo_descarte"] for f in fh.candidatos(
            IDENT, self.spec, perfil_falso(), wired_actual=10.0) if f["motor"] == "llamacpp")
        self.assertEqual(motivo, "llama.cpp no está instalado")

    def test_el_veto_por_version_queda_fuera_con_su_motivo(self):
        # filtro 2: un motor con versión vetada no se propone; su motivo sale de
        # `_motivo_bloqueo_o_veto`.
        self.parchear(fh, "_motivo_bloqueo_o_veto", lambda _m: "la versión 2.15 está vetada")
        d = self.diagnostica(cabe=False)
        motores = [a["motor"] for a in d.get("alternativas") or []]
        self.assertNotIn("llamacpp", motores, "el motor vetado no se propone")
        motivo = next(f["motivo_descarte"] for f in fh.candidatos(
            IDENT, self.spec, perfil_falso(), wired_actual=10.0) if f["motor"] == "llamacpp")
        self.assertEqual(motivo, "la versión 2.15 está vetada")

    def test_el_motor_que_no_cabe_queda_fuera_con_su_motivo(self):
        # filtro 3: el motivo sale del cálculo real de memoria en `candidatos`.
        self.spec["motores"]["llamacpp"]["pesos_gib"] = 100.0
        self.parchear(fh, "memoria_actual", lambda: 60.0)
        self.parchear(fh, "_disponible", lambda _m, _s: None)
        self.parchear(fh.hardware, "perfil", lambda: perfil_falso(techo_wired_actual_gib=64.0))
        self.escribir_catalogo(spec=self.spec)
        candidatos = fh.candidatos(IDENT, self.spec, perfil_falso(), wired_actual=60.0)
        descarte = next(f for f in candidatos if f["motor"] == "llamacpp")
        self.assertFalse(descarte["cabe"])
        self.assertIn("por encima del límite seguro", descarte["motivo_descarte"])
        d = self.diagnostica(cabe=False)
        self.assertEqual(d.get("alternativas") or [], [], "el motor que no cabe no se propone")

    def test_el_motivo_de_propuesta_forma_frase_correcta(self):
        # el motivo forma parte de una frase correcta en cualquier caso («Motivo: …»), nunca
        # «porque <sintagma>» que queda roto.
        d = self.diagnostica(cabe=False, motivo="memoria insuficiente")
        propuesta = next(a for a in d["alternativas"] if a["motor"] == "llamacpp")
        self.assertIn("Motivo: memoria insuficiente", propuesta["veredicto"])
        self.assertNotIn("porque memoria insuficiente", propuesta["veredicto"])

    def test_alternativas_no_incluye_motores_bloqueados_ni_experimentales(self):
        base = self.spec_dos_motores()
        # (a) bloqueo en el registro de Brida.
        spec = dict(base, motores=dict(base["motores"]))
        self.escribir_catalogo(spec=spec)
        self.parchear(fh.motores, "registro",
                      lambda: {"omlx": {"nombre": "oMLX"},
                               "llamacpp": {"nombre": "llama.cpp", "bloqueo": "mantenimiento"}})
        d = self.diagnostica(cabe=False)
        self.assertNotIn("llamacpp", [a["motor"] for a in d.get("alternativas") or []])

        # (b) motor marcado experimental en el catálogo.
        spec = dict(base, motores=dict(base["motores"]))
        spec["motores"]["llamacpp"] = dict(spec["motores"]["llamacpp"], experimental=True)
        self.escribir_catalogo(spec=spec)
        self.parchear(fh.motores, "registro",
                      lambda: {"omlx": {"nombre": "oMLX"}, "llamacpp": {"nombre": "llama.cpp"}})
        d = self.diagnostica(cabe=False)
        self.assertNotIn("llamacpp", [a["motor"] for a in d.get("alternativas") or []])

        # (c) motor marcado experimental en el registro: no se propone aunque tenga pesos; el válido sí.
        spec = dict(base, motores=dict(base["motores"], splash=self.motor("splash", pesos_gib=0.5)))
        self.escribir_catalogo(spec=spec)
        self.parchear(fh.motores, "registro",
                      lambda: {"omlx": {"nombre": "oMLX"}, "llamacpp": {"nombre": "llama.cpp"},
                               "splash": {"nombre": "Splash", "experimental": True}})
        d = self.diagnostica(cabe=False)
        motores = [a["motor"] for a in d.get("alternativas") or []]
        self.assertNotIn("splash", motores)
        self.assertIn("llamacpp", motores)


class TestDegradacionEnCarga(Base):
    """El gancho de `carga.py`. El trabajo se ejecuta de verdad (`ejecutar_trabajo`) con el motor, la
    memoria, la capacidad y el llavero doblados; nada toca un servicio ni el registro real."""

    def setUp(self):
        super().setUp()
        from gestor_modelos import carga

        self.carga = carga
        limpiar_trabajos_creados(self)
        self.aplicar = mock.Mock(side_effect=lambda *a, **k: aplicado())
        self.parchear(fh.comparativa_motores, "aplicar", self.aplicar)

    def trabajo(self, *, accion="cargar", codigo_error="memoria", diag_cabe=True, cargar=None,
                activo=None, responder=None, degradar=None):
        from gestor_modelos import carga

        self.parchear(carga, "diagnostico",
                      lambda *a, **k: diagnostico_falso(ident=IDENT, cabe=diag_cabe))
        self.parchear(carga, "_cargar", cargar or (
            lambda *a, **k: {"error": {"codigo": codigo_error, "mensaje": "fallo de prueba"}}))
        self.parchear(carga, "_activo", activo or (
            lambda _i: {"activo": False, "puerto": None, "en_vuelo": 0, "sesiones": 0, "usuarios": []}))
        self.parchear(carga, "_responder", responder or (lambda *a, **k: {"responde": False}))
        self.parchear(carga, "_wired", lambda: 10.0)
        self.parchear(carga, "_cargados", lambda: [])
        if degradar is not None:
            self.parchear(fh, "degradar", degradar)
        preparada = self.carga.preparar(accion, IDENT)
        self.assertIsNone(preparada["error"], preparada.get("error"))
        aceptada = self.carga.preparar(
            accion, IDENT,
            confirmacion={"confirmado": True, "huella": preparada["confirmacion"]["huella"]},
            lanzar=lambda _jid: SimpleNamespace(pid=os.getpid()))
        self.assertEqual(aceptada["estado"], "aceptado", aceptada.get("error"))
        final = self.carga.ejecutar_trabajo(aceptada["job_id"])
        return self.carga.estado(aceptada["job_id"]), final

    def test_el_pin_cambiado_during_carga_se_avisa(self):
        # un pin que cambió durante la carga se avisa igual que «pin-usuario» (el usuario ve
        # que su pin se respetó).
        estado, _ = self.trabajo(degradar=lambda *a, **k: {
            "estado": "pin-cambiado", "codigo_motivo": "motor_no_cabe", "codigo_error": None,
            "veredicto": None, "motor": None, "contexto": None, "idempotente": False,
            "verificado": False, "mensaje": "el motor cambió durante la carga; no se pisa el cambio"})
        efectos = estado.get("efectos") or []
        self.assertIn("el motor cambió durante la carga; no se pisa el cambio", efectos)

    def test_cada_fallo_de_hardware_pide_su_codigo_r3(self):
        # El contrato exige códigos, no frases; cada fallo de hardware mapea al suyo. Esta prueba
        # reproduce la tabla de carga.py; si la tabla cambia, cambia con ella. La decisión real la
        # prueba `test_los_codigos_r3_del_contrato_se_aceptan`. el código público de `_cargar` es el de
        # HEAD; «memoria» (salida 75 de la guardia) es el encaje real que degrada con motor_no_cabe. La
        # tabla reproduce la causa→código de carga.py.
        casos = {"memoria": "motor_no_cabe", "timeout": "motor_no_arranca",
                 "sin-respuesta": "motor_no_responde"}
        for codigo_error, esperado in casos.items():
            with self.subTest(codigo_error=codigo_error):
                espia = mock.Mock(return_value={"estado": "sin_alternativa", "codigo_motivo": esperado})
                job, final = self.trabajo(codigo_error=codigo_error, degradar=espia)
                self.assertEqual(final["estado"], "fallido")
                self.assertEqual(espia.call_args.args[1], esperado)
                self.assertEqual(job["resultado"]["fallback"]["codigo_motivo"], esperado)

    def test_un_fallo_que_no_es_de_hardware_no_degrada(self):
        for codigo in ("fijado", "ocupado", "sigue-cargado", "en-uso"):
            with self.subTest(codigo=codigo):
                self.assertIsNone(self.carga._degradar_trabajo(
                    IDENT, {"motor": "omlx", "contexto": 32768}, {"codigo": codigo}))

    def test_el_no_cabe_con_medicion_valida_degrada(self):
        # La salida 75 de la guardia («memoria») es un encaje real con medición válida; SÍ degrada
        # (motor_no_cabe). El código público es «memoria»; la causa interna es «no-cabe».
        espia = mock.Mock(return_value={"estado": "sin_alternativa", "codigo_motivo": "motor_no_cabe"})
        job, final = self.trabajo(codigo_error="memoria", degradar=espia)
        self.assertEqual(final["estado"], "fallido")
        self.assertEqual(espia.call_args.args[1], "motor_no_cabe")
        self.assertEqual(job["resultado"]["fallback"]["codigo_motivo"], "motor_no_cabe")

    def test_el_fallo_de_medicion_no_degrada(self):
        # Por el flujo real: sin medición (cabe_ahora None) `_liberar_para_caber` lanza la causa
        # «medicion» y el fallback NO degrada a ciegas. El trabajo se ejecuta de verdad y `degradar`
        # queda espiado: no debe llamarse nunca. El código público sigue siendo «memoria».
        espia = mock.Mock()
        job, final = self.trabajo(diag_cabe=None, degradar=espia)
        self.assertEqual(final["estado"], "fallido")
        self.assertEqual(job["resultado"]["error"]["codigo"], "memoria")
        espia.assert_not_called()

    def test_el_fallo_al_parar_no_degrada(self):
        # Por el flujo real: «no-paro» es que no se pudo PARAR el modelo anterior. `_orden` lanza
        # `TimeoutExpired` dentro de `_liberar`; el código propio no degrada.
        self.parchear(self.carga, "_activo", lambda _i: {"activo": True, "puerto": 8817, "en_vuelo": 0,
                                                         "sesiones": 0, "usuarios": []})
        self.parchear(self.carga, "_wired", lambda: 10.0)
        self.parchear(self.carga, "_orden",
                      lambda *a, **k: (_ for _ in ()).throw(subprocess.TimeoutExpired("descargar", 180)))
        espia = mock.Mock()
        self.parchear(fh, "degradar", espia)
        r = self.carga._liberar(IDENT, {"motor": "omlx", "contexto": 32768}, lambda **k: None)
        # el código público del fallo al parar es el de HEAD («timeout»); la causa interna
        # («no-paro») es la que impide degradar.
        self.assertEqual(r["error"]["codigo"], "timeout")
        self.assertIsNone(self.carga._degradar_trabajo(
            IDENT, {"motor": "omlx", "contexto": 32768}, {"codigo": "timeout"}, causa="no-paro"))
        espia.assert_not_called()

    def test_un_modelo_que_no_cabe_se_degrada_con_motor_no_cabe(self):
        # El modelo no cabe al diagnóstico; se prueba otro motor con su código.
        espia = mock.Mock(return_value={"estado": "sin_alternativa", "codigo_motivo": "motor_no_cabe"})
        job, final = self.trabajo(diag_cabe=False, degradar=espia)
        self.assertEqual(final["estado"], "fallido")
        self.assertEqual(espia.call_args.args[1], "motor_no_cabe")
        self.assertEqual(job["resultado"]["fallback"]["codigo_motivo"], "motor_no_cabe")

    def test_degradado_fresco_se_da_por_aplicado_con_veredicto(self):
        veredicto = ("Usé llama.cpp a 32K porque no cabía en memoria; "
                     "este motor necesita unos 1,9 GB y el límite de memoria es 64 GB.")
        espia = mock.Mock(return_value={"estado": "degradado", "idempotente": False,
                                        "codigo_motivo": "motor_no_cabe", "veredicto": veredicto,
                                        "motor": "llamacpp", "contexto": 32768})
        job, final = self.trabajo(
            codigo_error="memoria", degradar=espia,
            activo=lambda _i: {"activo": True, "puerto": 8817, "en_vuelo": 0, "sesiones": 0, "usuarios": []})
        self.assertEqual(final["estado"], "completado")
        self.assertEqual(job["estado"], "completado")
        resultado = job["resultado"]
        self.assertEqual(resultado["estado"], "aplicado")
        self.assertEqual(resultado["veredicto"], veredicto)
        self.assertTrue(resultado["fallback"]["verificado"])
        self.assertFalse(resultado["fallback"]["idempotente"])
        # Lo leen la app (el trabajo que sigue y el resumen de las tarjetas) y la carga interna del Estudio.
        self.assertEqual(job["veredicto"], veredicto)
        self.assertEqual({m["id"]: m.get("veredicto") for m in self.carga.resumen()["modelos"]}[IDENT], veredicto)

    def test_degradado_idempotente_sin_respuesta_conserva_el_error_original(self):
        # Un «degradado» idempotente no cambió nada ahora; sin respuesta no se da por aplicado.
        espia = mock.Mock(return_value={"estado": "degradado", "idempotente": True,
                                        "codigo_motivo": "motor_no_cabe",
                                        "veredicto": "Usé llama.cpp a 32K porque no cabía en memoria.",
                                        "motor": "llamacpp", "contexto": 32768})
        job, final = self.trabajo(codigo_error="memoria", degradar=espia,
                                  activo=lambda _i: {"activo": False, "puerto": None,
                                                    "en_vuelo": 0, "sesiones": 0, "usuarios": []})
        self.assertEqual(final["estado"], "fallido")
        self.assertEqual(job["estado"], "fallido")
        resultado = job["resultado"]
        self.assertEqual(resultado["estado"], "fallo")
        self.assertEqual(resultado["error"]["codigo"], "memoria")  # el error original se conserva
        self.assertTrue(resultado["fallback"]["idempotente"])
        self.assertFalse(resultado["fallback"]["verificado"])

    def test_degradado_idempotente_con_respuesta_se_da_por_aplicado(self):
        espia = mock.Mock(return_value={"estado": "degradado", "idempotente": True,
                                        "codigo_motivo": "motor_no_cabe",
                                        "veredicto": "Usé llama.cpp a 32K porque no cabía en memoria.",
                                        "motor": "llamacpp", "contexto": 32768})
        job, final = self.trabajo(
            codigo_error="memoria", degradar=espia,
            activo=lambda _i: {"activo": True, "puerto": 8817, "en_vuelo": 0, "sesiones": 0, "usuarios": []},
            responder=lambda *a, **k: {"responde": True})
        self.assertEqual(final["estado"], "completado")
        self.assertTrue(job["resultado"]["fallback"]["verificado"])
        self.assertEqual(job["resultado"]["estado"], "aplicado")

    def test_degradacion_no_verificada_se_revirt_con_veredicto(self):
        # Degradación no verificada se revierte; el trabajo termina en fallo con el veredicto y
        # la alternativa.
        veredicto = "Usé llama.cpp a 32K porque no cabía en memoria."
        espia = mock.Mock(return_value={"estado": "degradado", "idempotente": True,
                                        "codigo_motivo": "motor_no_cabe", "veredicto": veredicto,
                                        "motor": "llamacpp", "contexto": 32768})
        job, final = self.trabajo(codigo_error="memoria", degradar=espia,
                                  activo=lambda _i: {"activo": False, "puerto": None,
                                                    "en_vuelo": 0, "sesiones": 0, "usuarios": []})
        self.assertEqual(final["estado"], "fallido")
        resultado = job["resultado"]
        self.assertEqual(resultado["error"]["codigo"], "memoria")
        self.assertEqual(resultado["fallback"]["mensaje"],
                         "la degradación no quedó verificada; se revirtió")
        self.assertTrue(resultado["fallback"]["veredicto"])

    def test_reversion_incompleta_conserva_el_error_original(self):
        # Los estados tipados se tratan como estados propios, no se confunden con «degradado».
        espia = mock.Mock(return_value={"estado": "reversion_incompleta", "codigo_motivo": "motor_no_cabe",
                                        "codigo_error": "reversion", "motor": None, "contexto": None,
                                        "veredicto": "Se probó llama.cpp pero no respondió y no se pudo confirmar "
                                                    "la vuelta a oMLX."})
        job, final = self.trabajo(codigo_error="memoria", degradar=espia)
        self.assertEqual(final["estado"], "fallido")
        resultado = job["resultado"]
        self.assertEqual(resultado["estado"], "fallo")
        self.assertEqual(resultado["error"]["codigo"], "memoria")
        self.assertEqual(resultado["fallback"]["estado"], "reversion_incompleta")
        self.assertTrue(resultado["fallback"]["veredicto"])
        self.assertFalse(resultado["fallback"]["verificado"])

    def test_un_pin_fijado_antes_de_degradar_aborta(self):
        # El usuario fijó otro motor mientras se cargaba; el fallback no lo pisa. `fijar_motor` escribe
        # «motor_elegido» en los overrides (la clave que manda en `_spec_vigente`).
        self.escribir_catalogo(overrides={"motor_elegido": "llamacpp"})
        espia = mock.Mock(return_value={"estado": "degradado", "idempotente": False,
                                        "codigo_motivo": "motor_no_cabe", "veredicto": "Usé…",
                                        "motor": "llamacpp", "contexto": 32768})
        job, final = self.trabajo(codigo_error="memoria", degradar=espia)
        self.assertEqual(final["estado"], "fallido")
        espia.assert_not_called()
        resultado = job["resultado"]
        self.assertEqual(resultado["fallback"]["estado"], "pin-cambiado")
        self.assertFalse(resultado["fallback"]["intentado"])
        self.assertEqual(resultado["error"]["codigo"], "memoria")

    def test_el_pin_cambiado_durante_cargar_no_se_pisa(self):
        # El usuario fijó otro motor MIENTRAS se cargaba; el fallback lo detecta al degradar y aborta. A
        # diferencia de la prueba anterior (pin cambiado antes del diagnóstico), aquí el cambio ocurre
        # dentro de `_cargar`, y `_pin_cambiado` lo ve vía `_spec_vigente` (overrides que mandan).
        def cargar_con_cambio_de_pin(*a, **k):
            self.escribir_catalogo(overrides={"motor_elegido": "llamacpp"})
            return {"error": {"codigo": "memoria", "mensaje": "fallo de prueba"}}

        espia = mock.Mock(return_value={"estado": "degradado", "codigo_motivo": "motor_no_cabe"})
        job, final = self.trabajo(codigo_error="memoria", cargar=cargar_con_cambio_de_pin, degradar=espia)
        self.assertEqual(final["estado"], "fallido")
        espia.assert_not_called()  # el fallback no degrada: el pin cambió
        resultado = job["resultado"]
        self.assertEqual(resultado["fallback"]["estado"], "pin-cambiado")
        self.assertFalse(resultado["fallback"]["intentado"])
        self.assertEqual(resultado["error"]["codigo"], "memoria")

    def test_los_codigos_r3_del_contrato_se_aceptan(self):
        # `degradar` real acepta los códigos que envía `planificar`; un texto libre no es un
        # código.
        for codigo in ("motor_no_cabe", "motor_no_arranca", "motor_no_responde"):
            with self.subTest(codigo=codigo):
                resultado = fh.degradar(IDENT, codigo, anterior={"motor": "omlx", "contexto": 32768},
                                        perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0,
                                        ahora=time.time())
                self.assertEqual(resultado.get("estado"), "degradado", resultado)
                self.assertEqual(resultado.get("codigo_motivo"), codigo)
        libre = fh.degradar(IDENT, "el motor se colgó", anterior={"motor": "omlx", "contexto": 32768},
                            perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=time.time())
        self.assertEqual(libre.get("codigo_error"), "motivo_desconocido")

    def test_el_resumen_expone_el_veredicto_solo_en_cargas_degradadas(self):
        # El veredicto de la degradación llega al resumen; un trabajo normal no lleva la clave.
        from gestor_modelos import carga

        veredicto = "Usé llama.cpp a 32K porque no cabía en memoria."
        espia = mock.Mock(return_value={"estado": "degradado", "idempotente": False,
                                        "codigo_motivo": "motor_no_cabe", "veredicto": veredicto,
                                        "motor": "llamacpp", "contexto": 32768})
        self.trabajo(codigo_error="memoria", degradar=espia,
                     activo=lambda _i: {"activo": True, "puerto": 8817, "en_vuelo": 0,
                                        "sesiones": 0, "usuarios": []})
        entrada = next(m for m in self.carga.resumen()["modelos"] if m["id"] == IDENT)
        self.assertEqual(entrada.get("veredicto"), veredicto)

        self.trabajo(cargar=lambda *a, **k: {"estado": "aplicado", "accion": "cargar", "modelo": IDENT,
                                             "cargado": True, "contexto": 32768,
                                             "efectos": ["«modelo» cargado y respondiendo"]})
        entrada = next(m for m in self.carga.resumen()["modelos"] if m["id"] == IDENT)
        self.assertNotIn("veredicto", entrada)


class McFalso:
    def __init__(self, salud=None):
        self.salud = salud   # None: el /health no responde; {}: responde
        self.parados = []

    def get(self, url, timeout=3):
        return self.salud

    def servidores(self):
        return []

    def nombre_dicho(self, ident):
        return ident

    def parar_servicio(self, servicio, puerto, motor=None):
        self.parados.append((servicio, puerto))

    def log_de(self, servicio):
        return None

    def cerrar(self, pid):
        pass


class SubprocesoFalso:
    def __init__(self):
        self.orders = []

    def run(self, argv, **kwargs):
        self.orders.append([str(x) for x in argv])
        return SimpleNamespace(stdout="", stderr="", returncode=0)


_VIGILANTE = None




def _vigilante():
    """Carga `bin/modelos-vigilante` como módulo (una vez por corrida): sus funciones se prueban en vivo."""
    global _VIGILANTE
    if _VIGILANTE is None:
        raiz = Path(__file__).resolve().parents[2]
        cargador = SourceFileLoader("modelos_vigilante_prueba", str(raiz / "bin" / "modelos-vigilante"))
        modulo = importlib.util.module_from_spec(
            importlib.util.spec_from_loader("modelos_vigilante_prueba", cargador))
        cargador.exec_module(modulo)
        _VIGILANTE = modulo
    return _VIGILANTE


class TestVigilanteDegradacion(Base):
    """En el vigilante: tras 3 reinicios se prueba otro motor con aviso visible y presupuesto limpio; el
    aviso se retira cuando el modelo sana; un pin manual no se pisa. El vigilante corre en vivo
    (`reiniciar`, `vigilar_servicios`) con launchd, salud y subprocess doblados."""

    def setUp(self):
        super().setUp()
        self.vig = _vigilante()
        self.aplicar = mock.Mock(side_effect=lambda *a, **k: aplicado())
        self.parchear(fh.comparativa_motores, "aplicar", self.aplicar)

        # El plazo de `degradar` (120 s) hace un hijo con `multiprocessing`; aquí el cambio se aplica en
        # proceso. El plazo y la vuelta atrás ya tienen sus pruebas.
        def aplicar_directo(ident, motor, contexto, anterior, *, control=None, responder=None,
                           avisar_fn=None, restante=None):
            return self.aplicar(ident, motor, contexto, anterior,
                                control=control, responder=responder, avisar_fn=avisar_fn)

        self.parchear(fh, "_aplicar_con_plazo", aplicar_directo)
        self.subproceso = SubprocesoFalso()
        self.parchear(self.vig, "subprocess", self.subproceso)

    def spec_vigilante(self, motor="omlx"):
        return {"motor": motor, "motor_elegido": motor, "contexto": 32768, "contexto_max": 262144,
                "servicio": "org.ejemplo.modelo.prueba", "puerto": 8817, "propio": True,
                "binario": self.binario(f"bin-{motor}-vig")}

    @contextlib.contextmanager
    def entorno(self, salud=None):
        mc = McFalso(salud)
        with mock.patch.multiple(self.vig, mc=mc, launchd=lambda _s: (4242, None),
                                 quieto_s=lambda _s: 1e9, cpu_s=lambda _p: 0.0,
                                 segundos_vivo=lambda _p: 100000.0, conexiones=lambda _p: 0,
                                 notificar=lambda *a, **k: None, log=lambda *a, **k: None):
            with mock.patch.object(almacenamiento_config, "inaccesible", lambda _ruta: False):
                yield mc

    def est_tres_reinicios(self):
        return {"servicios": {IDENT: {"cpu": 0.0,
                                      "reinicios": [time.time() - 60, time.time() - 30, time.time() - 5]}}}

    def estado_compartido_previo(self):
        ahora = time.time()
        estado = fh._vacio()
        estado["vigilante"][IDENT] = {
            "par": {"motor": "omlx", "origen": "auto"},
            "cupo": 3,
            "reinicios": [ahora - 60, ahora - 30, ahora - 5],
        }
        estado["errores"][IDENT] = [ahora - 30, ahora - 5]
        estado["degradaciones_log"][IDENT] = [ahora - 60]
        fh._guardar_estado(estado)
        return copy.deepcopy(fh._leer_estado())

    def test_tras_tres_reinicios_se_degrada_con_aviso(self):
        est = self.est_tres_reinicios()
        with self.entorno() as mc, mock.patch.object(fh, "seleccionar_alternativa", return_value="llamacpp"):
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde y no está trabajando", est)
        self.assertEqual(mc.parados, [])  # no se apagó: la degradación salió bien
        aviso = (est.get("avisos") or {}).get("fallback:" + IDENT)
        self.assertIsNotNone(aviso, "debe quedar aviso visible de la degradación")
        self.assertTrue(aviso["texto"].startswith("Usé "), aviso["texto"])
        st = est["servicios"][IDENT]
        # tras degradar, el presupuesto del motor nuevo es 1 y no hay periodo de gracia.
        self.assertEqual(st.get("reinicios"), [])
        self.assertEqual(st.get("cupo"), 1)
        self.assertNotIn("degradado_en", st)
        self.aplicar.assert_called_once()

    def test_pin_cambiado_antes_del_registro_no_toca_par_contadores_ni_servicio(self):
        self.escribir_catalogo(overrides={"motor_elegido": "llamacpp", "origen_motor": "usuario"})
        est = self.est_tres_reinicios()
        est["servicios"][IDENT].update(
            motor="omlx", origen="auto", cupo=3, par={"motor": "omlx", "origen": "auto"})
        estado_antes = self.estado_compartido_previo()
        est_antes = copy.deepcopy(est)
        with self.entorno() as mc:
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde", est, pid=4242)
        self.assertEqual(mc.parados, [])
        self.assertEqual(self.subproceso.orders, [])
        self.assertEqual(fh._leer_estado(), estado_antes, "el par y sus contadores quedan intactos")
        self.assertEqual(est, est_antes, "el estado local espera a la siguiente pasada")

    def test_pin_cambiado_antes_de_degradar_aborta_sin_parar_ni_contar(self):
        self.escribir_catalogo(overrides={"motor_elegido": "omlx", "origen_motor": "auto"})
        est = self.est_tres_reinicios()
        est["servicios"][IDENT].update(
            motor="omlx", origen="auto", cupo=3, par={"motor": "omlx", "origen": "auto"})
        estado_antes = self.estado_compartido_previo()
        est_antes = copy.deepcopy(est)

        def seleccionar_con_pin_nuevo(*_args, **_kwargs):
            self.escribir_catalogo(overrides={"motor_elegido": "llamacpp", "origen_motor": "usuario"})
            return "llamacpp"

        with self.entorno() as mc, mock.patch.object(
                fh, "seleccionar_alternativa", side_effect=seleccionar_con_pin_nuevo):
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde", est, pid=4242)
        self.assertEqual(mc.parados, [])
        self.assertEqual(self.subproceso.orders, [])
        self.assertEqual(self.aplicar.call_count, 0)
        self.assertEqual(fh._leer_estado(), estado_antes, "el par y sus contadores quedan intactos")
        self.assertEqual(est, est_antes, "el estado local espera a la siguiente pasada")

    def test_pin_cambiado_justo_antes_de_parar_deja_el_estado_para_la_siguiente_pasada(self):
        self.escribir_catalogo(overrides={"motor_elegido": "omlx", "origen_motor": "auto"})
        est = self.est_tres_reinicios()
        est["servicios"][IDENT].update(
            motor="omlx", origen="auto", cupo=3, par={"motor": "omlx", "origen": "auto"})
        estado_antes = self.estado_compartido_previo()
        est_antes = copy.deepcopy(est)

        def degradacion_fallida_con_pin_nuevo(*_args, **_kwargs):
            self.escribir_catalogo(overrides={"motor_elegido": "llamacpp", "origen_motor": "usuario"})
            return None

        with self.entorno() as mc, \
             mock.patch.object(fh, "seleccionar_alternativa", return_value="llamacpp"), \
             mock.patch.object(self.vig, "_degradar_vigilante", side_effect=degradacion_fallida_con_pin_nuevo):
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde", est, pid=4242)
        self.assertEqual(mc.parados, [])
        self.assertEqual(self.subproceso.orders, [])
        self.assertEqual(fh._leer_estado(), estado_antes, "el par y sus contadores quedan intactos")
        self.assertEqual(est, est_antes, "el estado local espera a la siguiente pasada")

    def test_degradacion_idempotente_si_el_fallo_sigue_se_para_y_avisa(self):
        # La degradación ya se aplicó en esta hora: no se repite y el fallo persistente detiene el servicio.
        est = self.est_tres_reinicios()
        resultado_idempotente = {"estado": "degradado", "idempotente": True,
                                 "motor": "llamacpp", "veredicto": "Usé llama.cpp"}
        with self.entorno() as mc, \
             mock.patch.object(fh, "seleccionar_alternativa", return_value="llamacpp"), \
             mock.patch.object(self.vig, "_degradar_vigilante", return_value=resultado_idempotente):
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde", est, pid=4242)
        self.assertEqual(mc.parados, [(self.spec_vigilante()["servicio"], self.spec_vigilante()["puerto"])])
        aviso = est["avisos"][f"colgado:{IDENT}"]["texto"]
        self.assertIn("lo he apagado", aviso)
        self.assertIn("Podría usar llama.cpp", aviso)

    def test_no_arranca_libera_el_motor_vivo_antes_de_arrancar_el_siguiente(self):
        secuencia = []

        def aplicar(*_args, **_kwargs):
            secuencia.append("arrancar-siguiente")
            return aplicado()

        self.aplicar.side_effect = aplicar
        with mock.patch.object(fh.comparativa_motores, "_salud",
                               return_value={"ok": True, "en_vuelo": 0}):
            resultado = fh.degradar(
                IDENT, "motor_no_arranca", anterior={"motor": "omlx", "contexto": 32768},
                perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=time.time(),
                parar_fn=lambda _ident: secuencia.append("parar-motor-fallido"))
        self.assertEqual(resultado["estado"], "degradado", resultado)
        self.assertEqual(secuencia, ["parar-motor-fallido", "arrancar-siguiente"])

    def test_reiniciar_conecta_la_fila_en_vuelo_a_la_guardia_del_vigilante(self):
        est = {"servicios": {IDENT: {"motor": "omlx", "origen": "auto", "cupo": 3,
                                      "par": {"motor": "omlx", "origen": "auto"},
                                      "reinicios": []}}}
        with self.entorno(), mock.patch.object(self.vig, "trabajando", return_value=True):
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde", est)
        self.assertTrue(est["servicios"][IDENT]["en_vuelo"])
        self.assertEqual(self.subproceso.orders, [])
        self.assertEqual(est.get("avisos", {}), {})

    def test_aviso_de_parada_explica_motivo_real_y_alternativa(self):
        est = {"servicios": {IDENT: {"motor": "omlx", "origen": "usuario", "cupo": 3, "cpu": 0.0,
                                      "par": {"motor": "omlx", "origen": "usuario"},
                                      "reinicios": [time.time() - 1800, time.time() - 600,
                                                    time.time() - 10]}}}
        with self.entorno(), mock.patch.object(fh, "_origen_pin", return_value="usuario"), \
             mock.patch.object(fh, "seleccionar_alternativa", return_value="llamacpp"):
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "mensaje de diagnóstico", est)
        aviso = est["avisos"][f"colgado:{IDENT}"]["texto"]
        self.assertIn("motor que fijaste sigue fallando", aviso)
        self.assertIn("Podría usar llama.cpp; cámbialo en Ajustes del modelo.", aviso)
        self.assertNotIn("mensaje de diagnóstico", aviso)

    def test_avisos_por_topes_dicen_la_causa_y_no_mencionan_reinicios(self):
        for campo, motivo, fragmento in (
                ("degradaciones_log", "tope-cambios", "límite de cambios de motor"),
                ("errores", "tope-errores", "límite de errores de degradación")):
            with self.subTest(motivo=motivo):
                ahora = time.time()
                compartido = fh._vacio()
                compartido[campo][IDENT] = [ahora - 3, ahora - 2, ahora - 1]
                fh._guardar_estado(compartido)
                est = {"servicios": {IDENT: {"motor": "omlx", "origen": "auto", "cupo": 3,
                                              "par": {"motor": "omlx", "origen": "auto"}, "cpu": 0.0,
                                              "reinicios": [ahora - 1800, ahora - 600, ahora - 10]}}}
                with self.entorno(), mock.patch.object(fh, "_origen_pin", return_value="auto"), \
                     mock.patch.object(fh, "seleccionar_alternativa", return_value="llamacpp"):
                    self.vig.reiniciar(IDENT, self.spec_vigilante(), "motivo antiguo", est)
                aviso = est["avisos"][f"colgado:{IDENT}"]["texto"]
                self.assertIn(fragmento, aviso)
                self.assertIn("Podría usar llama.cpp; cámbialo en Ajustes del modelo.", aviso)
                self.assertNotIn("reinicios", aviso)

    def test_aviso_sin_alternativa_indica_la_causa_real(self):
        ahora = time.time()
        est = {"servicios": {IDENT: {"motor": "omlx", "origen": "auto", "cupo": 3, "cpu": 0.0,
                                      "par": {"motor": "omlx", "origen": "auto"},
                                      "reinicios": [ahora - 1800, ahora - 600, ahora - 10]}}}
        with self.entorno(), mock.patch.object(fh, "_origen_pin", return_value="auto"), \
             mock.patch.object(fh, "seleccionar_alternativa", return_value=None):
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "motivo antiguo", est)
        aviso = est["avisos"][f"colgado:{IDENT}"]["texto"]
        self.assertIn("no hay otro motor instalado, compatible y que quepa en memoria", aviso)
        self.assertNotIn("reinicios", aviso)

    def test_la_segunda_pasada_no_apaga_un_servicio_degradado(self):
        # Tras degradar, una pasada siguiente no apaga el servicio; la fila 5 prueba el siguiente
        # motor, sin periodo de gracia ni silencio.
        est = self.est_tres_reinicios()
        with self.entorno() as mc, mock.patch.object(fh, "seleccionar_alternativa", return_value="llamacpp"):
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde", est)  # pasada 1: degrada
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde", est)  # pasada 2
        self.assertEqual(mc.parados, [])  # nunca se apaga
        self.assertNotIn("colgado:" + IDENT, est.get("avisos") or {})
        self.aplicar.assert_called_once()  # la pasada 2 no redegrada: reinicia el motor nuevo

    def test_el_aviso_fallback_sobrevive_al_sanar(self):
        # El aviso «fallback:» NO se retira al sanar; sobrevive hasta que se reconoce, se revierte o
        # caduca (24 h). El aviso «colgado:» sí se retira al sanar (su causa ya no se cumple).
        est = {"servicios": {IDENT: {"cpu": 0.0}},
               "avisos": {"fallback:" + IDENT: {"texto": "Usé llama.cpp a 32K"},
                          "colgado:" + IDENT: {"texto": "apagado"}}}
        with self.entorno(salud={}):  # el /health responde
            self.vig.vigilar_servicios(est, {IDENT: self.spec_vigilante()})
        self.assertIn("fallback:" + IDENT, est.get("avisos") or {})  # Sobrevive al sanar
        self.assertNotIn("colgado:" + IDENT, est.get("avisos") or {})

    def test_el_aviso_fallback_caduca_a_las_24h(self):
        # El aviso «fallback:» caduca a las 24 h; `revisar_avisos` lo retira al vencer.
        est = {"servicios": {IDENT: {"cpu": 0.0}},
               "avisos": {"fallback:" + IDENT: {"texto": "Usé llama.cpp a 32K",
                                               "caduca": time.time() - 1}}}
        self.vig.revisar_avisos(est, {IDENT: self.spec_vigilante()})
        self.assertNotIn("fallback:" + IDENT, est.get("avisos") or {})

    def test_un_pin_de_usuario_sin_cambio_para_y_avisa(self):
        # tabla fila 4: un pin de usuario que sigue fallando para el servicio y avisa; nunca se
        # cambia su motor. El ciclo tiene límite: para en vez de reiniciar sin fin.
        self.escribir_catalogo(overrides={"motor_elegido": "llamacpp", "origen_motor": "usuario"})
        self.parchear(fh, "candidatos", lambda *a, **k: [
            {"motor": "llamacpp", "cabe": True, "contexto": 32768, "memoria_gib": 0.5, "techo_gib": 60}])
        est = self.est_tres_reinicios()
        with self.entorno() as mc:
            self.vig.reiniciar(IDENT, self.spec_vigilante("llamacpp"), "no responde", est)
        self.aplicar.assert_not_called()  # no se degrada un pin de usuario
        self.assertEqual(len(mc.parados), 1)  # para el servicio
        self.assertNotIn("fallback:" + IDENT, est.get("avisos") or {})  # sin degradación: sin aviso fallback
        aviso = (est.get("avisos") or {}).get("colgado:" + IDENT)
        self.assertIsNotNone(aviso)
        self.assertIn("lo he apagado", aviso["texto"])
        st = est["servicios"][IDENT]
        self.assertEqual(len(st.get("reinicios") or []), 3)  # el presupuesto no se reinicia
        self.assertEqual(st.get("fallos"), 0)

    def test_un_pin_de_usuario_cambiado_se_registra_y_para(self):
        # La instantánea ya incluye el nuevo pin de usuario; se registra frente al par automático previo
        # y se pone a cero el presupuesto; la fila 3 da reiniciar (0 < cupo).
        self.escribir_catalogo(overrides={"motor_elegido": "llamacpp", "origen_motor": "usuario"})
        est = {"servicios": {IDENT: {"cpu": 0.0,
                                     "motor": "llamacpp", "origen": "usuario",
                                     "par": {"motor": "omlx", "origen": "auto"},
                                     "reinicios": [time.time() - 10]},
                              "avisos": {}}}
        with self.entorno() as mc:
            self.vig.reiniciar(IDENT, self.spec_vigilante("llamacpp"), "no responde", est)
        st = est["servicios"][IDENT]
        self.assertEqual(st.get("par"), {"motor": "llamacpp", "origen": "usuario"})
        self.assertEqual(len(st.get("reinicios") or []), 1)  # presupuesto a cero y un reinicio
        self.assertEqual(len(mc.parados), 0)  # Reinicia, no para

    def test_un_pin_de_usuario_nuevo_no_se_reinicia_sin_fin(self):
        # tabla fila 4 + fila 3: un pin de usuario nuevo se registra y, tras su cupo, para y avisa.
        # Nunca queda un ciclo sin límite.
        self.escribir_catalogo(overrides={"motor_elegido": "llamacpp", "origen_motor": "usuario"})
        est = self.est_tres_reinicios()
        with self.entorno() as mc:
            self.vig.reiniciar(IDENT, self.spec_vigilante("llamacpp"), "no responde", est)
        self.assertEqual(len(mc.parados), 1)
        self.assertIn("colgado:" + IDENT, est.get("avisos") or {})

    def test_un_cambio_automatico_de_brida_no_reinicia_el_presupuesto(self):
        # «Cambió el usuario» se decide por el origen, no por el nombre. Un cambio automático
        # (origen «auto») no reinicia el presupuesto: el ciclo tiene límite.
        self.escribir_catalogo(overrides={"motor_elegido": "llamacpp", "origen_motor": "auto"})
        est = self.est_tres_reinicios()
        with self.entorno() as mc, mock.patch.object(fh, "seleccionar_alternativa", return_value="tercero"):
            self.vig.reiniciar(IDENT, self.spec_vigilante("llamacpp"), "no responde", est)
        self.assertEqual(len(mc.parados), 1, "el cambio automático no trata el presupuesto como del usuario")
        self.assertIn("colgado:" + IDENT, est.get("avisos") or {})

    def test_el_tope_de_errores_para_el_servicio_y_avisa(self):
        # agotado el tope de errores, la tabla decide parar y el servicio se para con aviso.
        # Con tres errores sembrados, la fila 5 no degradaría: para.
        self.aplicar.side_effect = lambda *a, **k: {
            "estado": "error", "codigo_error": "aplicar", "ok": False}
        ahora = time.time()
        estado = {"version_contrato": fh.VERSION_CONTRATO, "degradaciones": {}, "fallidos": {},
                  "degradaciones_log": {}, "errores": {IDENT: [ahora - 1, ahora - 2, ahora - 3]}}
        with open(self.estado, "w", encoding="utf-8") as archivo:
            json.dump(estado, archivo, ensure_ascii=False)
        est = self.est_tres_reinicios()
        with self.entorno() as mc:
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde", est)
        self.assertEqual(len(mc.parados), 1, "el servicio se para al agotar el tope")
        self.assertIn("colgado:" + IDENT, est.get("avisos") or {})
        self.assertIn("lo he apagado", est["avisos"]["colgado:" + IDENT]["texto"])

    def test_el_servidor_colgado_no_se_para_si_no_hay_alternativa(self):
        # la parada del servidor colgado va DESPUÉS de decidir; si no hay alternativa, no se para.
        import socket
        import threading
        spec = dict(self.spec_dos_motores(), compartido={"puerto": 0})
        self.escribir_catalogo(spec=spec)
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)
        puerto = srv.getsockname()[1]
        spec["compartido"]["puerto"] = puerto
        self.escribir_catalogo(spec=spec)
        parar = []

        def parar_fn(ident):
            parar.append(ident)

        aceptado = threading.Thread(target=lambda: srv.accept(), daemon=True)
        aceptado.start()
        self.parchear(fh, "candidatos", lambda *a, **k: [])
        try:
            r = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "omlx", "contexto": 32768},
                            perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0,
                            ahora=time.time(), parar_fn=parar_fn)
        finally:
            srv.close()
        self.assertEqual(r["estado"], "sin_alternativa", r)
        self.assertEqual(parar, [], "sin alternativa no se para el servicio")

    def test_el_servidor_colgado_se_libera_cuando_si_hay_alternativa(self):
        # con alternativa disponible, el servidor colgado sí se libera antes de arrancar el nuevo.
        import socket
        import threading
        spec = dict(self.spec_dos_motores(), compartido={"puerto": 0})
        self.escribir_catalogo(spec=spec)
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)
        puerto = srv.getsockname()[1]
        spec["compartido"]["puerto"] = puerto
        self.escribir_catalogo(spec=spec)
        parar = []

        def parar_fn(ident):
            parar.append(ident)

        aceptado = threading.Thread(target=lambda: srv.accept(), daemon=True)
        aceptado.start()
        try:
            r = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "omlx", "contexto": 32768},
                            perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0,
                            ahora=time.time(), parar_fn=parar_fn)
        finally:
            srv.close()
        self.assertEqual(r["estado"], "degradado", r)
        self.assertEqual(parar, [IDENT], "con alternativa se libera el servidor colgado")

    def test_el_servidor_colgado_se_libera_antes_de_arrancar_el_nuevo(self):
        # servidor falso que acepta y no responde; se libera antes de arrancar el nuevo.
        import socket
        import threading
        spec = dict(self.spec_dos_motores(), compartido={"puerto": 0})
        self.escribir_catalogo(spec=spec)
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)
        puerto = srv.getsockname()[1]
        spec["compartido"]["puerto"] = puerto
        self.escribir_catalogo(spec=spec)
        parar = []

        def parar_fn(ident):
            parar.append(ident)

        aceptado = threading.Thread(target=lambda: srv.accept(), daemon=True)
        aceptado.start()
        try:
            r = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "omlx", "contexto": 32768},
                            perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0,
                            ahora=time.time(), parar_fn=parar_fn)
        finally:
            srv.close()
        self.assertEqual(r["estado"], "degradado", r)
        self.assertEqual(parar, [IDENT], "el servidor colgado se libera antes de arrancar el nuevo")

    def test_un_pin_fijado_durante_degradar_gana_el_usuario(self):
        # el usuario fija un pin entre medias; el CAS rechazado deja ganar al usuario.
        def aplicar_doblado(*a, **k):
            with open(rutas.OVERRIDES, "w", encoding="utf-8") as archivo:
                json.dump({IDENT: {"motor_elegido": "llamacpp", "origen_motor": "usuario"}},
                          archivo, ensure_ascii=False)
            return {"estado": "sin_cambio", "motivo": "el pin cambió", "ok": False}

        self.aplicar.side_effect = aplicar_doblado
        r = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "omlx", "contexto": 32768},
                        perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=time.time())
        self.assertEqual(r["estado"], "sin_alternativa", r)
        with open(rutas.OVERRIDES, encoding="utf-8") as archivo:
            entrada = json.load(archivo)[IDENT]
        self.assertEqual(entrada.get("origen_motor"), "usuario", "gana el usuario")

    def test_el_motor_nuevo_que_cae_se_reinicia_y_luego_se_prueba_el_siguiente(self):
        # sin gracia: un motor nuevo que cae se reinicia una vez y, si vuelve a caer, la fila 5
        # prueba el siguiente. Nunca hay silencio ni bucle.
        self.escribir_catalogo()
        est = self.est_tres_reinicios()
        with self.entorno() as mc, mock.patch.object(fh, "seleccionar_alternativa", return_value="llamacpp"):
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde", est)  # pasada 1: degrada
            self.vig.reiniciar(IDENT, self.spec_vigilante(), "no responde", est)  # pasada 2: reinicia
        self.assertEqual(len(mc.parados), 0)  # nunca se apaga: se prueba el siguiente
        self.aplicar.assert_called_once()  # la pasada 2 reinicia el motor nuevo, no redegrada
        st = est["servicios"][IDENT]
        self.assertEqual(len(st.get("reinicios") or []), 1)  # cupo=1 del motor degradado


class TestMemoriaFallidos(Base):
    """Un motor que ya falló no se vuelve a elegir dentro de la ventana, y hay tope de
    degradaciones por modelo. Tres pasadas A→B→C y nunca de vuelta a A."""

    def setUp(self):
        super().setUp()
        self.aplicar = mock.Mock(side_effect=lambda *a, **k: aplicado())
        self.parchear(fh.comparativa_motores, "aplicar", self.aplicar)

        def aplicar_directo(ident, motor, contexto, anterior, *, control=None, responder=None,
                           avisar_fn=None, restante=None):
            return self.aplicar(ident, motor, contexto, anterior,
                                control=control, responder=responder, avisar_fn=avisar_fn)

        self.parchear(fh, "_aplicar_con_plazo", aplicar_directo)
        self.parchear(fh.motores, "registro",
                      lambda: {"omlx": {"nombre": "oMLX"}, "llamacpp": {"nombre": "llama.cpp"},
                               "tercero": {"nombre": "Tercero"}})

    def spec_tres_motores(self):
        omlx = self.motor("omlx", pesos_gib=70.0)
        llamacpp = self.motor("llamacpp", pesos_gib=0.5)
        tercero = self.motor("tercero", pesos_gib=0.5)
        return {
            "motor": "omlx", "motor_elegido": "omlx", "contexto": 32768, "contexto_max": 262144,
            "pesos_gib": 70.0, "kv_kib_por_token": 64,
            "binario": omlx["binario"], "ruta": omlx["ruta"],
            "motores": {"omlx": omlx, "llamacpp": llamacpp, "tercero": tercero},
        }

    def test_tres_pasadas_no_vuelven_al_motor_fallido(self):
        self.escribir_catalogo(spec=self.spec_tres_motores())
        ahora = time.time()
        r1 = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "omlx", "contexto": 32768},
                         perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=ahora)
        self.assertEqual(r1["estado"], "degradado", r1)
        self.assertNotEqual(r1.get("motor"), "omlx", "nunca se vuelve al motor que falló")
        r2 = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "llamacpp", "contexto": 32768},
                         perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=ahora + 1)
        self.assertEqual(r2["estado"], "degradado", r2)
        self.assertNotEqual(r2.get("motor"), "omlx", "omlx ya falló: no se elige")
        self.assertNotEqual(r2.get("motor"), "llamacpp", "el motor actual tampoco se elige")
        r3 = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "tercero", "contexto": 32768},
                         perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=ahora + 2)
        self.assertEqual(r3["estado"], "sin_alternativa", r3)
        self.assertNotEqual(r3.get("motor"), "omlx", "tercera pasada: no se vuelve a omlx")
        # La memoria de fallidos registró los dos motores que sí se degradaron.
        with open(self.estado, encoding="utf-8") as archivo:
            estado = json.load(archivo)
        self.assertIn("omlx", estado["fallidos"][IDENT])
        self.assertIn("llamacpp", estado["fallidos"][IDENT])

    def test_el_tope_de_degradaciones_no_aplica(self):
        # Al superar el tope de degradaciones por modelo y ventana se devuelve estado tipado sin aplicar.
        self.escribir_catalogo(spec=self.spec_tres_motores())
        ahora = time.time()
        estado = {"version_contrato": fh.VERSION_CONTRATO, "degradaciones": {}, "fallidos": {},
                  "degradaciones_log": {IDENT: [ahora - 10, ahora - 20, ahora - 30]}}
        with open(self.estado, "w", encoding="utf-8") as archivo:
            json.dump(estado, archivo, ensure_ascii=False)
        r = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "omlx", "contexto": 32768},
                        perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=ahora)
        self.assertEqual(r["estado"], "sin_alternativa", r)
        self.aplicar.assert_not_called()

    def test_el_tope_tiene_efecto_con_dos_motores(self):
        # El tope cuenta degradaciones del modelo, no motores fallidos; con dos motores también frena.
        self.escribir_catalogo()  # spec por omisión: dos motores (omlx y llamacpp)
        ahora = time.time()
        estado = {"version_contrato": fh.VERSION_CONTRATO, "degradaciones": {}, "fallidos": {},
                  "degradaciones_log": {IDENT: [ahora - 10, ahora - 20, ahora - 30]}}
        with open(self.estado, "w", encoding="utf-8") as archivo:
            json.dump(estado, archivo, ensure_ascii=False)
        r = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "omlx", "contexto": 32768},
                        perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=ahora)
        self.assertEqual(r["estado"], "sin_alternativa", r)
        self.aplicar.assert_not_called()

    def test_el_tope_caduca_a_las_24h(self):
        # Las marcas del tope caducan a las 24 h; marcas viejas no cuentan y se puede degradar.
        self.escribir_catalogo()
        ahora = time.time()
        viejo = ahora - (24 * 3600 + 60)  # 24 h y un minuto
        estado = {"version_contrato": fh.VERSION_CONTRATO, "degradaciones": {}, "fallidos": {},
                  "degradaciones_log": {IDENT: [viejo, viejo, viejo]}}
        with open(self.estado, "w", encoding="utf-8") as archivo:
            json.dump(estado, archivo, ensure_ascii=False)
        r = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "omlx", "contexto": 32768},
                        perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=ahora)
        self.assertEqual(r["estado"], "degradado", r)
        self.aplicar.assert_called()

    def test_el_pin_de_usuario_no_se_pisa_y_la_carga_avisa(self):
        # Un pin de usuario NO se pisa; la carga avisa de la alternativa y no aplica nada.
        self.escribir_catalogo(spec=self.spec_tres_motores(),
                               overrides={"motor_elegido": "omlx", "origen_motor": "usuario"})
        avisos = []
        r = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "omlx", "contexto": 32768},
                        perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=time.time(),
                        avisar_fn=lambda canal, texto: avisos.append((canal, texto)))
        self.assertEqual(r["estado"], "pin-usuario", r)
        self.assertIn("Se podría usar", r["veredicto"])
        self.assertIn("Ajustes del modelo", r["veredicto"])
        self.aplicar.assert_not_called()
        with open(self.estado, encoding="utf-8") as archivo:
            estado = json.load(archivo)
        self.assertNotIn(IDENT, estado.get("cambios", {}))
        self.assertIn(f"fallback:{IDENT}", [canal for canal, _ in avisos])

    def test_el_pin_de_auto_se_degrada_y_se_registra_en_el_estado(self):
        # Un pin de Brida («auto») SÍ se degrada y el cambio se persiste.
        self.escribir_catalogo(spec=self.spec_tres_motores(),
                               overrides={"motor_elegido": "omlx", "origen_motor": "auto"})
        r = fh.degradar(IDENT, "motor_no_cabe", anterior={"motor": "omlx", "contexto": 32768},
                        perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0, ahora=time.time())
        self.assertEqual(r["estado"], "degradado", r)
        self.assertNotEqual(r.get("motor"), "omlx")
        self.aplicar.assert_called()
        # la degradación queda registrada en el estado (reserva de idempotencia)
        with open(self.estado, encoding="utf-8") as archivo:
            estado = json.load(archivo)
        self.assertTrue(estado.get("degradaciones"), "la degradación se registra en el estado")

    def test_error_tras_escribir_el_override_lo_restaura_y_agota_el_tope(self):
        # Sonda como prueba: un error tras escribir el override lo restaura, y los intentos
        # con error cuentan para un tope propio por modelo y hora. Dos pasadas seguidas no
        # reinician el presupuesto.
        def aplicar_falso(ident, motor, contexto, anterior, **k):
            with open(rutas.OVERRIDES, "w", encoding="utf-8") as archivo:
                json.dump({ident: {"motor_elegido": motor, "origen_motor": "auto"}},
                          archivo, ensure_ascii=False)
            return {"estado": "error", "codigo_error": "aplicar", "ok": False}

        def sprint_falso(cmd, timeout=900):
            if len(cmd) >= 5 and cmd[1] == "motor":
                with open(rutas.OVERRIDES, "w", encoding="utf-8") as archivo:
                    json.dump({cmd[2]: {"motor_elegido": cmd[4], "origen_motor": cmd[5]}},
                              archivo, ensure_ascii=False)
            return True, ""

        self.aplicar.side_effect = aplicar_falso
        self.parchear(fh.comparativa_motores, "sprint", sprint_falso)
        ahora = time.time()
        kwargs = dict(perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0,
                      anterior={"motor": "omlx", "contexto": 32768})
        r1 = fh.degradar(IDENT, "motor_no_cabe", ahora=ahora, **kwargs)
        self.assertEqual(r1["estado"], "error", r1)
        with open(rutas.OVERRIDES, encoding="utf-8") as archivo:
            self.assertNotEqual(json.load(archivo).get(IDENT, {}).get("motor_elegido"), "llamacpp",
                                "el override se restaura al anterior, no al que falló")
        self.assertFalse(r1.get("override_cambio"), "el resultado dice si el override cambió")
        r2 = fh.degradar(IDENT, "motor_no_cabe", ahora=ahora + 1, **kwargs)
        self.assertEqual(r2["estado"], "error", r2)
        self.assertFalse(r2.get("tope_errores"), "dos pasadas no reinician ni agotan el tope")
        r3 = fh.degradar(IDENT, "motor_no_cabe", ahora=ahora + 2, **kwargs)
        self.assertTrue(r3.get("tope_errores"), "al tercer error el tope se agota")
        with open(self.estado, encoding="utf-8") as archivo:
            estado = json.load(archivo)
        self.assertEqual(len(estado["errores"][IDENT]), 3)
        # El efecto del tope: la tabla del vigilante decide parar, no degradar.
        decision = fh.decidir_reparacion(
            {"motor": "omlx", "origen": "auto", "reinicios": [ahora - 30, ahora - 20, ahora - 10],
             "errores": {"omlx": [ahora - 1, ahora - 2, ahora - 3]}}, ahora + 3,
            alternativa="llamacpp")
        self.assertEqual(decision["accion"], "parar")
        self.assertEqual(decision["motivo"], "tope-errores")

    def test_el_pin_de_usuario_es_idempotente_y_no_cuarentena(self):
        # «Pin-usuario» está en ESTADOS, así que una segunda llamada NO cuarentena el estado ni
        # devuelve «estado_invalido»: se mantiene idempotente y el fichero queda intacto.
        self.escribir_catalogo(spec=self.spec_tres_motores(),
                               overrides={"motor_elegido": "omlx", "origen_motor": "usuario"})
        ahora = time.time()
        kwargs = dict(perfil=perfil_falso(), wired_actual=10.0, plazo_s=0.0,
                      anterior={"motor": "omlx", "contexto": 32768})
        r1 = fh.degradar(IDENT, "motor_no_cabe", ahora=ahora, **kwargs)
        self.assertEqual(r1["estado"], "pin-usuario", r1)
        r2 = fh.degradar(IDENT, "motor_no_cabe", ahora=ahora, **kwargs)
        self.assertNotEqual(r2.get("codigo_error"), "estado_invalido", r2)
        self.assertEqual(r2["estado"], "pin-usuario", r2)  # idempotente: no se pierde el aviso
        with open(self.estado, encoding="utf-8") as archivo:
            estado = json.load(archivo)
        self.assertIn("degradaciones", estado)
        carpeta = os.path.dirname(self.estado)
        self.assertEqual([n for n in os.listdir(carpeta) if "corrupto" in n], [],
                         "el estado de «pin-usuario» no debe cuarentenarse")


class TestOrigenPin(Base):
    """Un pin es un override con `motor_elegido`. Un override de solo contexto (lo escribe
    `fijar_contexto`) NO es pin: origen «auto», así que no bloquea la degradación."""

    def _origen(self, overrides):
        with open(rutas.OVERRIDES, "w", encoding="utf-8") as archivo:
            json.dump({IDENT: overrides}, archivo, ensure_ascii=False)
        return fh._origen_pin(IDENT)

    def test_override_de_solo_contexto_no_es_pin(self):
        # El caso de la sonda: contexto sin `motor_elegido` no es pin de motor.
        self.assertEqual(
            self._origen({"contexto": 131072, "ventana_harness": 131072, "compactar_en": 98304}),
            "auto")

    def test_pin_con_motor_elegido_sin_origen_es_usuario(self):
        # Un pin con `motor_elegido` pero sin `origen_motor` (heredado) se trata como «usuario».
        self.assertEqual(self._origen({"motor_elegido": "llamacpp"}), "usuario")

    def test_pin_con_origen_auto_es_auto(self):
        self.assertEqual(self._origen({"motor_elegido": "llamacpp", "origen_motor": "auto"}), "auto")

    def test_el_cambio_automatico_deja_el_origen_auto(self):
        # el cambio real automático (el `fijar_motor` de verdad, con origen «auto»)
        # deja el origen «auto», así que la degradación futura no lo bloquea.
        import importlib.util as _iu
        from importlib.machinery import SourceFileLoader
        self.escribir_catalogo(overrides={"motor_elegido": "omlx", "origen_motor": "auto"})
        raiz = Path(__file__).resolve().parents[2]
        cargador = SourceFileLoader("modelos_control_prueba", str(raiz / "bin" / "modelos-control"))
        cli = _iu.module_from_spec(_iu.spec_from_loader("modelos_control_prueba", cargador))
        cargador.exec_module(cli)
        cli.OVERRIDES = rutas.OVERRIDES
        cli.CATALOGO = rutas.CATALOGO
        with mock.patch.object(cli.subprocess, "run",
                               lambda *a, **k: SimpleNamespace(returncode=0, stdout="")):
            cli.fijar_motor(IDENT, "llamacpp", esperado="omlx", origen="auto")
        self.assertEqual(fh._origen_pin(IDENT), "auto")
        with open(rutas.OVERRIDES, encoding="utf-8") as archivo:
            self.assertEqual(json.load(archivo)[IDENT].get("motor_elegido"), "llamacpp")


class TestAislamientoHOME(unittest.TestCase):
    """un HOME señuelo fuera del temporal hace fallar la carga del módulo sin escribir."""

    def test_un_home_fuera_del_temporal_falla_sin_escribir(self):
        # El señuelo y el temporal son hermanos: el HOME queda fuera aunque el TMPDIR de la batería
        # cuelgue de BRIDA_TMP.
        base = tempfile.mkdtemp(prefix="home-ajeno-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, base, True)
        decoy, temporal = os.path.join(base, "decoy"), os.path.join(base, "temporal")
        prueba = os.path.join(temporal, "pruebas-gestor", "sandbox")
        os.makedirs(decoy)
        os.makedirs(prueba)
        env = dict(os.environ, HOME=decoy, GESTOR_PRUEBA=prueba, BRIDA_TMP=temporal,
                   PYTHONPATH=str(Path(__file__).resolve().parents[2]))
        env.pop("GESTOR_PRUEBA_RAIZ", None)   # la de la suite cuelga de otro sandbox
        r = subprocess.run(
            [sys.executable, "-B", "-c",
             "import gestor_modelos.pruebas.test_fallback_carga as m; m.setUpModule()"],
            env=env, capture_output=True, text=True,
            cwd=os.path.dirname(rutas.NVME_PRUEBAS))
        self.assertNotEqual(r.returncode, 0, "el módulo debe fallar sin escribir")
        # la guarda de HOME se ejercita de verdad; su mensaje, no un fallo de importación.
        self.assertIn("HOME sin aislar", r.stderr, "la guarda de HOME debe fallar con su mensaje")
        self.assertEqual(os.listdir(decoy), [], "el HOME señuelo queda intacto")


class TestTablaVigilante(Base):
    """la decisión es pura y la simulación ejercita `reiniciar` de producción."""

    def setUp(self):
        super().setUp()

    def test_fila_1_atendiendo_no_hace_nada(self):
        d = fh.decidir_reparacion({"motor": "omlx", "origen": "auto", "en_vuelo": 2}, 1000.0)
        self.assertEqual(set(d), {"accion", "motivo", "alternativa", "estado"})
        self.assertEqual(d["accion"], "nada")

    def test_fila_2_primer_par_se_registra_sin_resetear(self):
        estado = {"motor": "omlx", "origen": "auto", "reinicios": [990.0],
                  "errores": {"omlx": [995.0]}, "degradaciones": {"omlx": [995.0]}}
        copia = copy.deepcopy(estado)
        d = fh.decidir_reparacion(estado, 1000.0)
        self.assertEqual(estado, copia)
        self.assertEqual(d["estado"]["par"], {"motor": "omlx", "origen": "auto"})
        self.assertEqual(d["estado"]["reinicios"], [990.0])
        self.assertEqual(d["estado"]["errores"], {"omlx": [995.0]})
        self.assertEqual(d["estado"]["degradaciones"], {"omlx": [995.0]})

    def test_fila_2_par_difiere_y_usuario_se_registra_y_resetea(self):
        estado = {"motor": "llamacpp", "origen": "usuario",
                  "par": {"motor": "omlx", "origen": "auto"},
                  "reinicios": [990.0], "errores": {"llamacpp": [995.0]},
                  "degradaciones": {"llamacpp": [995.0]}, "cupo": 1}
        copia = copy.deepcopy(estado)
        d = fh.decidir_reparacion(estado, 1000.0)
        self.assertEqual(estado, copia)
        actualizado = d["estado"]
        self.assertEqual(actualizado["par"], {"motor": "llamacpp", "origen": "usuario"})
        self.assertEqual(actualizado["reinicios"], [])
        self.assertEqual(actualizado["errores"], {"llamacpp": []})
        self.assertEqual(actualizado["degradaciones"], {"llamacpp": []})
        self.assertEqual(actualizado["cupo"], 3)
        self.assertEqual(d["accion"], "reiniciar")

    def test_fila_3_reiniciar_con_espera(self):
        d = fh.decidir_reparacion({"motor": "omlx", "origen": "auto"}, 1000.0)
        self.assertEqual(d["accion"], "reiniciar")
        d = fh.decidir_reparacion(
            {"motor": "omlx", "origen": "auto", "reinicios": [990.0]}, 1000.0)
        self.assertEqual(d["accion"], "nada")  # dentro de la espera de 2 min
        d = fh.decidir_reparacion(
            {"motor": "omlx", "origen": "auto", "reinicios": [600.0, 950.0]}, 1000.0)
        self.assertEqual(d["accion"], "nada", "la espera de seis minutos parte del último reinicio")

    def test_fila_4_usuario_para(self):
        d = fh.decidir_reparacion({"motor": "omlx", "origen": "usuario",
                                   "reinicios": [970.0, 980.0, 990.0], "par": {"motor": "omlx", "origen": "usuario"}}, 1000.0,
                                   alternativa="llamacpp")
        self.assertEqual(d["accion"], "parar")
        self.assertEqual(d["motivo"], "motor-del-usuario")
        self.assertEqual(d["alternativa"], "llamacpp")

    def test_fila_5_degradar_con_topes(self):
        d = fh.decidir_reparacion(
            {"motor": "omlx", "origen": "auto", "reinicios": [970.0, 980.0, 990.0]},
            1000.0, alternativa="llamacpp")
        self.assertEqual(d["accion"], "degradar")

    def test_fila_5_tope_de_cambios_para_con_su_motivo(self):
        d = fh.decidir_reparacion(
            {"motor": "omlx", "origen": "auto", "reinicios": [970.0, 980.0, 990.0],
             "degradaciones": {"omlx": [100.0, 200.0, 300.0]}},
            1000.0, alternativa="llamacpp")
        self.assertEqual(d["accion"], "parar")
        self.assertEqual(d["motivo"], "tope-cambios")

    def test_fila_5_tope_de_errores_para(self):
        d = fh.decidir_reparacion(
            {"motor": "omlx", "origen": "auto", "reinicios": [970.0, 980.0, 990.0],
             "errores": {"omlx": [997.0, 998.0, 999.0]}},
            1000.0, alternativa="llamacpp")
        self.assertEqual(d["accion"], "parar")
        self.assertEqual(d["motivo"], "tope-errores")

    def test_fila_6_sin_candidato_para(self):
        d = fh.decidir_reparacion(
            {"motor": "omlx", "origen": "auto", "reinicios": [970.0, 980.0, 990.0]},
            1000.0, alternativa=None)
        self.assertEqual(d["accion"], "parar")
        self.assertEqual(d["motivo"], "sin-alternativa")

    def _simular_reinicio_real(self, origen):
        from gestor_modelos.pruebas.test_fallback_carga import _vigilante
        vig = _vigilante()
        ahora = [1000.0]
        est = {"servicios": {IDENT: {"motor": "omlx", "origen": origen, "cupo": 3,
                                      "fallos": 0, "reinicios": []}}}
        spec = {"motor": "omlx", "motor_elegido": "omlx", "contexto": 32768,
                "servicio": "org.ejemplo.modelo.prueba", "puerto": 8817, "espera_s": 0}
        procesos = SubprocesoFalso()
        notificaciones = []
        mc = McFalso()
        motor_siguiente = ["llamacpp", "splash", "mlx"]

        def degradar(_ident, _spec, estado):
            nuevo = motor_siguiente.pop(0)
            estado.setdefault("avisos", {})[f"fallback:{IDENT}"] = {"texto": f"Usé {nuevo}"}
            estado["servicios"][IDENT]["motor"] = nuevo
            estado["servicios"][IDENT]["origen"] = "auto"
            return {"estado": "degradado", "motor": nuevo, "idempotente": False}

        with parches_motores.multiple(vig, mc=mc, launchd=lambda _s: (4242, None),
                                 quieto_s=lambda _s: 1e9, cpu_s=lambda _p: 0.0,
                                 segundos_vivo=lambda _p: 100000.0, conexiones=lambda _p: 0,
                                 notificar=lambda _t, texto: notificaciones.append(texto),
                                 log=lambda *a, **k: None), \
             parches_motores.parchear(vig, "subprocess", procesos), \
             parches_motores.parchear(vig, "time", SimpleNamespace(time=lambda: ahora[0])), \
             parches_motores.parchear(vig, "trabajando", lambda *_a: False), \
             parches_motores.parchear(vig, "servicio_en_vuelo", lambda *_a: False), \
             parches_motores.parchear(vig, "_degradar_vigilante", degradar), \
             mock.patch.object(fh, "_origen_pin", lambda _i: origen if est["servicios"][IDENT]["motor"] == "omlx" else "auto"), \
             mock.patch.object(fh, "_spec_vigente", lambda _i: {
                 "motor": est["servicios"][IDENT]["motor"],
                 "motor_elegido": est["servicios"][IDENT]["motor"]}), \
             mock.patch.object(fh, "seleccionar_alternativa",
                               side_effect=lambda _i, s, **_k: "llamacpp"
                               if s.get("motor_elegido") != "mlx" else None):
            for _ in range(24 * 60):
                actual = est["servicios"][IDENT]["motor"]
                spec["motor"] = spec["motor_elegido"] = actual
                vig.reiniciar(IDENT, spec, "no responde", est)
                if mc.parados:
                    break
                ahora[0] += 60.0
        arranques = [orden for orden in procesos.orders if "kickstart" in orden]
        avisos_parada = [a for a in (est.get("avisos") or {}).values()
                         if "lo he apagado" in a.get("texto", "")]
        return est, len(arranques), len(avisos_parada), ahora[0], notificaciones

    def test_simulacion_24h_auto_llama_a_reiniciar_y_avisa_una_vez(self):
        estado, arranques, paradas, fin, notificaciones = self._simular_reinicio_real("auto")
        self.assertEqual(arranques, 6)
        self.assertEqual(paradas, 1)
        self.assertEqual(estado["servicios"][IDENT]["motor"], "mlx")
        self.assertEqual(sum("lo he apagado" in aviso for aviso in notificaciones), 1)
        self.assertLess(fin, 1000.0 + 24 * 3600)

    def test_simulacion_24h_usuario_no_cambia_motor_y_avisa_una_vez(self):
        estado, arranques, paradas, _, notificaciones = self._simular_reinicio_real("usuario")
        self.assertEqual(arranques, 3)
        self.assertEqual(paradas, 1)
        self.assertEqual(estado["servicios"][IDENT]["motor"], "omlx")
        self.assertEqual(sum("lo he apagado" in aviso for aviso in notificaciones), 1)


if __name__ == "__main__":
    unittest.main()
