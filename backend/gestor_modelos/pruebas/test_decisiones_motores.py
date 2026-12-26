"""El usuario manda sobre los vetos: lo que decide se instala, se guarda por versión, se deshace y el piloto automático
no lo revierte. Todo en el sandbox de la suite, sin red ni motores reales."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

from gestor_modelos import (
    actualizaciones_elemento, app_api, autopiloto, avisos, comparativa_motores, decisiones_motores, firmas,
    instalar_motor, motores, motores_autoinstalar, rutas, util,
)
from gestor_modelos.pruebas import _firma_clave
from gestor_modelos.pruebas import _parches_motores as parches_motores

LIB = Path(__file__).resolve().parents[2]
COMMIT = "a277b5bf213e8a44fa34817b7770b54f86ef4cea"
VIEJA, NUEVA = "v0.47.2", "v0.47.3"
FICHA = {"nombre": "ComfyUI", "tipo": "imagen", "gestion": "registro", "binario": ".venv/bin/python",
         "humo": "comfyui", "origen": {"tipo": "github-tag", "repo": "Comfy-Org/ComfyUI"}}
CVE = {"causa": "cve", "motivo": "ejecuta código al cargar pesos", "cve": ["CVE-2026-0001"]}
FALLO = {"causa": "version", "motivo": "el humo falló"}


def cargar(orden: str):
    cargador = importlib.machinery.SourceFileLoader(orden.replace("-", "_") + "_decisiones", str(LIB / "bin" / orden))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
    cargador.exec_module(modulo)
    return modulo


class Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.registro = {"comfyui": dict(FICHA)}
        self.parchear(motores, "registro", lambda: self.registro)
        self.parchear(motores, "_versiones_en_uso", lambda base: set())
        self.parchear(motores, "_ayuda", lambda *a, **k: None)
        self.parchear(motores, "_instalar_entorno", self.entorno)
        import motores_prueba
        for archivo in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS, decisiones_motores.ARCHIVO,
                        motores_prueba.ESTADO):
            if os.path.exists(archivo):
                os.unlink(archivo)
        shutil.rmtree(motores.carpeta("comfyui"), ignore_errors=True)

    def parchear(self, objeto, nombre, valor):
        p = parches_motores.parchear(objeto, nombre, valor)
        p.start()
        self.addCleanup(p.stop)

    @staticmethod
    def entorno(m, info, etapa, al_progreso=None):
        destino = os.path.join(etapa, m["binario"])
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        with open(destino, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(destino, 0o755)
        return {}

    def sembrar(self, *versiones, activa=None):
        base = motores.carpeta("comfyui")
        for version in versiones:
            self.entorno(FICHA, {}, os.path.join(base, version))
        os.symlink(activa or versiones[-1], os.path.join(base, "actual"))
        util.guardar_json(motores.INSTALADOS,
                          {"comfyui": {"version": activa or versiones[-1], "versiones": list(versiones)}})

    def vetar(self, version, veto):
        util.guardar_json(motores.MALOS, {"comfyui": [
            {"version": version, "fecha": "2026-12-08T00:00:00Z", "backend": "x", **veto}]})

    @staticmethod
    def info(version=NUEVA):
        return {"version": version, "asset": f"ComfyUI-{version}", "commit": COMMIT, "sha256": None, "tam": 0,
                "url": f"https://github.com/Comfy-Org/ComfyUI/releases/tag/{version}"}

    def instalar(self, version=NUEVA, humo=("ok", "arranca"), **opciones):
        return motores.instalar("comfyui", lambda _b: humo, self.info(version), **opciones)


class TestPrimeraInstalacion(Base):
    AVISOS = (False, "hay avisos sin corregir", ["paquete==1.0: OSV-1"])

    def con_osv(self):
        """OSV simulado: bloquea las actualizaciones y deja pasar, con el aviso, lo demás."""
        self.parchear(motores.avisos_seguridad, "comprobar_lock", lambda lock, actualizar=False, instalado="": (
            self.AVISOS if actualizar else (True, None, self.AVISOS[2])))

    def test_sin_version_activa_el_aviso_no_bloquea_y_queda_en_la_ficha(self):
        self.con_osv()
        self.instalar(marcar_mala=True)
        self.assertEqual(motores.version_instalada("comfyui"), NUEVA)
        self.assertEqual(util.leer_json(motores.INSTALADOS, {})["comfyui"]["avisos"], self.AVISOS[2])

    def test_un_enlace_activo_roto_tampoco_es_una_version_sana(self):
        self.con_osv()
        self.sembrar(VIEJA)
        shutil.rmtree(os.path.join(motores.carpeta("comfyui"), VIEJA))
        self.instalar(marcar_mala=True)
        self.assertEqual(motores.version_instalada("comfyui"), NUEVA)

    def test_con_una_version_sana_la_actualizacion_con_avisos_sigue_bloqueada(self):
        self.con_osv()
        self.sembrar(VIEJA)
        with self.assertRaises(motores.SinMotor):
            self.instalar(marcar_mala=True)
        self.assertEqual(motores.version_instalada("comfyui"), VIEJA)


class TestDecision(Base):
    def test_lo_aceptado_se_instala_se_guarda_y_conserva_el_veto(self):
        self.sembrar(VIEJA)
        self.vetar(NUEVA, CVE)
        with self.assertRaises(motores.SinMotor):
            self.instalar()
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertTrue(motores.activa_autorizada("comfyui"))
        self.assertTrue(motores.binario("comfyui"))
        self.assertTrue(motores.binario_activo("comfyui"))
        self.assertEqual(motores.veto_vigente("comfyui", NUEVA)["cves"], ["CVE-2026-0001"])   # el veto no se borra
        self.assertEqual(decisiones_motores.vigente("comfyui", "0.47.3")["causa"], "cve")     # con o sin «v»

    def test_un_aviso_posterior_a_la_decision_se_ve_en_la_ficha_y_no_la_revierte(self):
        self.sembrar(VIEJA)
        self.vetar(NUEVA, {"causa": "version", "motivo": "se cierra"})
        self.instalar(humo=("fallo", "se cierra"), veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.vetar(NUEVA, CVE)
        fila = next(f for f in motores.frenos("comfyui") if f["decidida"])
        self.assertEqual((fila["causa"], fila["cves"]), ("cve", ["CVE-2026-0001"]))
        self.assertTrue(motores.binario("comfyui"))
        util.guardar_json(motores.MALOS, "roto")
        self.assertEqual(motores.frenos("comfyui")[0]["causa"], "version")   # ilegible: queda lo que se aceptó

    def test_la_decision_vale_solo_para_esa_version(self):
        self.sembrar(VIEJA)
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.vetar("v0.47.4", CVE)
        with self.assertRaises(motores.SinMotor):
            self.instalar("v0.47.4")

    def test_deshacer_vuelve_a_la_version_buena(self):
        self.sembrar(VIEJA)
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        salida = app_api.despachar(["motor-instalar", "deshacer", "comfyui", NUEVA, "--json"])
        self.assertEqual((salida["estado"], salida["activa"], salida["usable"]), ("ok", VIEJA, True), salida)
        self.assertEqual(decisiones_motores.de("comfyui"), {})
        self.assertEqual(app_api.despachar(["motor-instalar", "deshacer", "comfyui", NUEVA, "--json"])["estado"], "error")

    def test_al_deshacer_la_ficha_no_atribuye_los_avisos_a_la_version_buena(self):
        self.sembrar(VIEJA)
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        inst = util.leer_json(motores.INSTALADOS, {})
        inst["comfyui"]["avisos"] = ["OSV-1"]
        util.guardar_json(motores.INSTALADOS, inst)
        motores.deshacer_decision("comfyui", NUEVA)
        fila = util.leer_json(motores.INSTALADOS, {})["comfyui"]
        self.assertEqual((fila["version"], fila.get("avisos"), fila["versiones"]), (VIEJA, None, [VIEJA, NUEVA]))

    def test_si_no_se_puede_enlazar_la_decision_no_queda_anotada(self):
        self.vetar(NUEVA, CVE)
        with parches_motores.parchear(motores, "_enlazar", side_effect=OSError("disco lleno")), self.assertRaises(OSError):
            self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertEqual(decisiones_motores.de("comfyui"), {})

    def test_una_decision_sin_veto_que_la_sostenga_se_guarda_y_no_fija_el_motor(self):
        self.sembrar(VIEJA)
        motores._marcar_vetos()   # vetos perdidos: se acepta lo que haya
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertTrue(motores.activa_autorizada("comfyui"))
        util.guardar_json(motores.MALOS, {})
        self.assertFalse(motores.activa_autorizada("comfyui"))
        self.assertIsNone(motores.motivo_sin_automatico("comfyui"))
        self.assertEqual(motores.frenos("comfyui"), [])
        self.assertIsNone(motores.version_decidida("comfyui"))
        self.assertIn("0.47.3", decisiones_motores.de("comfyui"))

    def test_un_motor_bloqueado_se_rechaza_sin_consultar_la_red(self):
        self.registro["comfyui"]["bloqueo"] = {"motivo": "CVE", "issue": "CVE-2026-0002"}
        with parches_motores.parchear(motores, "ultima_version", side_effect=AssertionError("sin red")):
            with self.assertRaisesRegex(motores.SinMotor, "bloqueado"):
                motores.instalar("comfyui", lambda _b: ("ok", ""))

    def test_deshacer_sin_otra_version_deja_el_motor_parado(self):
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertFalse(motores.deshacer_decision("comfyui", NUEVA)["usable"])
        self.assertIsNone(motores.binario("comfyui"))

    def test_un_fallo_de_version_que_ahora_pasa_la_prueba_retira_el_veto_y_guarda_la_decision(self):
        self.vetar(NUEVA, FALLO)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertIsNone(motores.veto_vigente("comfyui", NUEVA))
        self.assertIn("0.47.3", decisiones_motores.de("comfyui"))
        self.assertFalse(motores.activa_autorizada("comfyui"))
        self.assertTrue(motores.binario("comfyui"))

    def test_si_la_prueba_vuelve_a_fallar_se_usa_igual_y_el_veto_sigue(self):
        self.vetar(NUEVA, FALLO)
        r = self.instalar(humo=("error", "no carga"), veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertIn("no carga", r["detalle"])
        self.assertTrue(motores.binario("comfyui"))
        self.assertEqual(motores.veto_vigente("comfyui", NUEVA)["causa"], "version")

    def test_un_motor_bloqueado_entero_se_puede_usar_y_la_eleccion_automatica_lo_evita(self):
        self.registro["comfyui"]["bloqueo"] = {"motivo": "CVE en su dependencia", "issue": "CVE-2026-0002"}
        self.assertEqual(motores.frenos("comfyui")[0]["causa"], "bloqueo")
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertTrue(motores.binario("comfyui"))
        spec = {"motores": {"comfyui": {"ruta": "/pesos"}, "otro": {"ruta": "/pesos"}}}
        self.assertEqual(comparativa_motores.motores_candidatos(spec), ["otro"])

    def test_entre_dos_motores_equivalentes_se_prefiere_el_que_no_tiene_veto(self):
        self.registro["otro"] = dict(FICHA)
        self.parchear(motores, "PREFERENCIA", {"imagen": ["comfyui", "otro"]})
        self.parchear(motores, "instalado", lambda _ident: True)
        self.assertEqual(motores.para_modalidad("imagen")["id"], "comfyui")
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertEqual(motores.para_modalidad("imagen")["id"], "otro")

    def test_si_la_causa_cambia_mientras_se_instala_no_se_activa(self):
        self.vetar(NUEVA, FALLO)
        aceptado = motores.veto_vigente("comfyui", NUEVA)
        with self.assertRaises(motores.SinMotor):
            motores.instalar("comfyui", lambda _b: self.vetar(NUEVA, CVE) or ("ok", ""), self.info(),
                             veto_aceptado=aceptado)
        self.assertIsNone(motores.binario("comfyui"))
        self.assertEqual(decisiones_motores.de("comfyui"), {})

    def test_un_aviso_que_aparece_mientras_se_instala_no_se_da_por_aceptado(self):
        otro = {**CVE, "cve": [*CVE["cve"], "CVE-2026-0002"]}
        self.vetar(NUEVA, CVE)
        with self.assertRaises(motores.SinMotor):
            motores.instalar("comfyui", lambda _b: self.vetar(NUEVA, otro) or ("ok", ""), self.info(),
                             veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertEqual(decisiones_motores.de("comfyui"), {})

    def test_reinstalar_lo_decidido_sigue_tras_un_aviso_nuevo_y_no_lo_da_por_visto(self):
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.vetar(NUEVA, {**CVE, "cve": [*CVE["cve"], "CVE-2026-0002"]})
        self.instalar()
        self.assertTrue(motores.binario("comfyui"))
        self.assertEqual(decisiones_motores.vigente("comfyui", NUEVA)["cves"], CVE["cve"])

    def test_vetos_perdidos_solo_frenan_lo_automatico(self):
        self.sembrar(VIEJA)
        motores._marcar_vetos()
        self.assertTrue(motores.binario("comfyui"))
        with self.assertRaises(motores.VetosIlegibles):
            self.instalar()
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertEqual(motores.version_instalada("comfyui"), NUEVA)
        self.assertFalse(os.path.exists(motores.MALOS))   # un archivo vacío levantaría todos los vetos

    def test_un_archivo_de_decisiones_ilegible_equivale_a_no_haber_decidido(self):
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        Path(decisiones_motores.ARCHIVO).write_text("{", encoding="utf-8")
        self.assertIsNone(motores.binario("comfyui"))


class TestPropuestaYConfirmacion(Base):
    def setUp(self):
        super().setUp()
        carpeta = tempfile.mkdtemp(prefix="firma-decisiones-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, carpeta, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(carpeta)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        self.vetar(NUEVA, CVE)

    def fuente(self, _ident, version=NUEVA):
        return self.info(version)

    def proponer(self, **opciones):
        return instalar_motor.propuesta("comfyui", NUEVA, fuente=self.fuente, **opciones)

    def confirmar(self, propuesta, **cambios):
        datos = {**propuesta, **cambios}
        datos["confirmacion"] = _firma_clave.confirmacion(firmas, self.clave, "motor.instalar",
                                                          instalar_motor.huella(datos))
        instalados = []
        salida = instalar_motor.iniciar(datos, instalador=lambda *a, **k: instalados.append(a), fuente=self.fuente,
                                        turno=lambda *a: ("ok", ""), version_actual=lambda *_: None)
        return salida, instalados

    def test_la_propuesta_de_la_persona_explica_el_veto(self):
        propuesta = self.proponer(explicita=True)
        self.assertEqual(propuesta["estado"], "preparado", propuesta)
        self.assertEqual(propuesta["veto"], {"causa": "cve", "motivo": CVE["motivo"], "cves": CVE["cve"]})
        self.assertIn(CVE["motivo"], propuesta["aviso"])
        self.assertIn("aunque no pase la prueba", propuesta["aviso"])

    def test_el_asistente_confirma_el_mismo_veto_que_leyo_la_persona(self):
        from gestor_modelos.catalogo_operaciones import CATALOGO

        entrada = next(op for op in CATALOGO if op.id == "motor_instalar").ejecucion.entrada
        propuesta = self.proponer(explicita=True)
        enviado = {campo: propuesta.get(campo) for campo, valor in entrada.items() if valor == f"{{preparado.{campo}}}"}
        salida, instalados = self.confirmar({**enviado, "usar_igualmente": entrada["usar_igualmente"]})
        self.assertEqual(len(instalados), 1, salida["error"])

    def test_sin_usar_igualmente_no_se_instala(self):
        salida, instalados = self.confirmar(self.proponer(explicita=True))
        self.assertEqual((salida["error"]["codigo"], instalados), ("vetada", []))

    def test_con_usar_igualmente_se_instala(self):
        _, instalados = self.confirmar(self.proponer(explicita=True), usar_igualmente=True)
        self.assertEqual(len(instalados), 1)

    def test_si_la_causa_cambio_hay_que_volver_a_explicarla(self):
        propuesta = self.proponer(explicita=True)
        self.vetar(NUEVA, FALLO)
        salida, instalados = self.confirmar(propuesta, usar_igualmente=True)
        self.assertEqual((salida["error"]["codigo"], instalados), ("vetada", []))

    def test_si_hay_un_aviso_nuevo_desde_la_propuesta_hay_que_volver_a_explicarlo(self):
        propuesta = self.proponer(explicita=True)
        self.vetar(NUEVA, {**CVE, "cve": [*CVE["cve"], "CVE-2026-0002"]})
        salida, instalados = self.confirmar(propuesta, usar_igualmente=True)
        self.assertEqual((salida["error"]["codigo"], instalados), ("vetada", []))

    def test_un_fallo_solo_condena_la_version_si_ya_habia_un_motor_sano(self):
        for activa, vetada in ((None, False), (VIEJA, True)):
            with self.subTest(activa=activa):
                Path(motores.MALOS).unlink(missing_ok=True)
                if activa:
                    self.sembrar(activa)
                datos = self.proponer(explicita=True)
                datos["confirmacion"] = _firma_clave.confirmacion(firmas, self.clave, "motor.instalar",
                                                                  datos["confirmacion"]["huella"])
                salida = instalar_motor.iniciar(datos, fuente=self.fuente, turno=lambda *a: ("fallo", "no arranca"),
                                                version_actual=lambda *_: activa)
                self.assertEqual(salida["estado"], "fallido", salida)
                self.assertEqual(motores.veto_vigente("comfyui", NUEVA) is not None, vetada)

    def test_el_resultado_dice_que_se_usa_aunque_la_prueba_fallo(self):
        datos = {**self.proponer(explicita=True), "usar_igualmente": True}
        datos["confirmacion"] = _firma_clave.confirmacion(firmas, self.clave, "motor.instalar",
                                                          instalar_motor.huella(datos))
        salida = instalar_motor.iniciar(datos, fuente=self.fuente, turno=lambda *a: ("fallo", "no arranca"))
        self.assertEqual(salida["estado"], "completado", salida)
        self.assertIn("no arranca", salida["paso"])
        self.assertTrue(motores.activa_autorizada("comfyui"))

    def test_la_reinstalacion_automatica_no_decide_por_la_persona(self):
        respuesta = mock.Mock(returncode=0, stderr="", stdout=json.dumps(self.proponer(explicita=True)))
        with mock.patch.object(motores_autoinstalar.subprocess, "run", return_value=respuesta) as orden, \
                mock.patch("gestor_modelos.motores_reconciliar.puede_anadirse", lambda _ident: (True, None)):
            with self.assertRaises(RuntimeError):
                motores_autoinstalar.lanzar("comfyui")
        self.assertEqual(orden.call_count, 1)   # pidió la propuesta y no llegó a confirmar

    def reparar(self, rehacer=True):
        """`lanzar` con la orden de verdad en este proceso. Devuelve cómo terminó la instalación."""
        salidas = []

        def orden(_argv, **_k):
            escrito = []
            return mock.Mock(stdin=mock.Mock(write=escrito.append, close=lambda: salidas.append(instalar_motor.iniciar(
                json.loads("".join(escrito)), fuente=canal, turno=lambda *_a: ("ok", "arranca"),
                _firma_verificada=True))))

        def proponer(argv, **_k):
            version = argv[3] if argv[3] != "--json" else None
            datos = instalar_motor.propuesta("comfyui", fuente=canal, version=version, explicita=True)
            return mock.Mock(returncode=0, stdout=json.dumps(datos))

        def canal(_ident, version=VIEJA):   # lo que se ofrece solo es la versión sin veto
            return self.info(version)

        with (mock.patch("gestor_modelos.firmas_auto.firmar", return_value={}),
              mock.patch.object(motores_autoinstalar.subprocess, "run", proponer),
              mock.patch.object(motores_autoinstalar.subprocess, "Popen", orden)):
            motores_autoinstalar.lanzar("comfyui", rehacer=rehacer, automatico=False)
        return salidas[0]

    def test_reponer_una_version_no_vale_sin_una_decision_guardada(self):
        salida, instalados = self.confirmar(self.proponer(explicita=True), repone_decision=True)
        self.assertEqual((salida["error"]["codigo"], instalados), ("vetada", []))

    def test_reparar_conserva_la_version_que_decidio_la_persona(self):
        self.sembrar(VIEJA)
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.vetar(NUEVA, {**CVE, "cve": ["CVE-2026-0001", "CVE-2026-0002"]})
        carpeta = motores.carpeta("comfyui")
        for borrar, rehacer in ((os.path.join(carpeta, NUEVA, FICHA["binario"]), True), (carpeta, True), (carpeta, False)):
            with self.subTest(borrar=os.path.basename(borrar), rehacer=rehacer):
                shutil.rmtree(borrar) if os.path.isdir(borrar) else os.unlink(borrar)
                salida = self.reparar(rehacer)
                self.assertEqual((salida["estado"], salida["version"]), ("completado", NUEVA), salida)
                self.assertEqual(motores.version_instalada("comfyui"), NUEVA)
                self.assertTrue(motores.binario("comfyui"))
                # El aviso que apareció después sigue sin darse por visto.
                self.assertEqual(decisiones_motores.vigente("comfyui", NUEVA)["cves"], ["CVE-2026-0001"])


class TestPilotoAutomatico(Base):
    def test_la_pasada_conserva_lo_decidido_y_avisa_una_sola_vez_de_la_segura(self):
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        actualizador = cargar("motores-registro-actualizar")
        avisados = []
        with (parches_motores.parchear(motores, "adoptar_legados", return_value=[]),
              parches_motores.parchear(motores, "ultima_version", lambda *_a, **_k: self.info("v0.47.9")),
              parches_motores.parchear(motores, "instalar", side_effect=AssertionError("no se toca")),
              mock.patch("gestor_modelos.avisos.registrar_aviso_vigilante", lambda *a, **k: avisados.append(a)),
              redirect_stdout(io.StringIO())):
            for _ in range(2):
                actualizador._pasada()
        self.assertEqual(motores.version_instalada("comfyui"), NUEVA)
        self.assertEqual([a[0] for a in avisados], ["motor-seguro:comfyui:0.47.9"])

    def test_un_aviso_de_seguridad_posterior_se_dice_una_vez_y_no_para_el_motor(self):
        self.vetar(NUEVA, {"causa": "version", "motivo": "se cierra"})
        self.instalar(humo=("fallo", "se cierra"), veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        actualizador = cargar("motores-registro-actualizar")
        avisados = []
        with (parches_motores.parchear(motores, "adoptar_legados", return_value=[]),
              parches_motores.parchear(motores, "ultima_version", side_effect=motores.SinMotor("sin red")),
              mock.patch("gestor_modelos.avisos.registrar_aviso_vigilante", lambda *a, **k: avisados.append(a)),
              redirect_stdout(io.StringIO())):
            actualizador._pasada()
            self.assertEqual(avisados, [])
            self.vetar(NUEVA, CVE)
            for _ in range(2):
                actualizador._pasada()
            self.assertEqual([a[0] for a in avisados], ["motor-cve:comfyui:0.47.3"])
            self.assertIn("CVE-2026-0001", avisados[0][1])
            self.vetar(NUEVA, {**CVE, "cve": ["CVE-2026-0001", "CVE-2026-0002"]})
            actualizador._pasada()
        self.assertEqual(len(avisados), 2)   # otro aviso distinto sí se dice
        self.assertNotIn("CVE-2026-0001", avisados[1][1])
        self.assertTrue(motores.binario("comfyui"))

    def test_un_cve_posterior_a_una_prueba_superada_avisa_una_vez_y_no_para_el_motor(self):
        self.sembrar(VIEJA)
        self.vetar(NUEVA, {"causa": "version", "motivo": "se cierra"})
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertIsNone(motores.veto_vigente("comfyui", NUEVA))   # la prueba pasó: ya nada la frena
        self.vetar(NUEVA, CVE)
        avisados = []
        with (parches_motores.parchear(motores, "adoptar_legados", return_value=[]),
              parches_motores.parchear(motores, "ultima_version", lambda *_a, **_k: self.info()),
              mock.patch.object(avisos, "registrar_aviso_vigilante", lambda *a: avisados.append(a[0])),
              redirect_stdout(io.StringIO())):
            for _ in range(2):
                cargar("motores-registro-actualizar")._pasada()
        self.assertEqual(avisados, ["motor-cve:comfyui:0.47.3"])
        self.assertTrue(motores.binario("comfyui"))

    def test_sin_veto_que_la_sostenga_la_decision_no_frena_la_pasada(self):
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        util.guardar_json(motores.MALOS, {})
        consultadas = []
        with (parches_motores.parchear(motores, "adoptar_legados", return_value=[]),
              parches_motores.parchear(motores, "ultima_version", lambda i, **_k: consultadas.append(i) or self.info()),
              redirect_stdout(io.StringIO()) as salida):
            cargar("motores-registro-actualizar")._pasada()
        self.assertEqual(consultadas, ["comfyui"])
        self.assertIn("al día", salida.getvalue())   # recorre el camino normal de actualización

    def test_ni_la_pasada_por_elementos_ni_un_plan_cambian_lo_decidido(self):
        self.sembrar(NUEVA)
        nueva = {"estado": "preparado", "version": "v0.47.9"}
        elemento = {"id": "motor:comfyui", "categoria": "motor"}
        self.assertIsNone(motores.motivo_sin_automatico("comfyui"))
        with mock.patch.object(autopiloto, "_anotar_propuesta"):
            self.assertTrue(autopiloto._planifica_actualizacion(
                "comfyui", {"version": NUEVA}, FICHA, {}, b9=lambda _i: nueva))
        self.vetar(NUEVA, CVE)
        self.instalar(veto_aceptado=motores.veto_vigente("comfyui", NUEVA))
        self.assertFalse(autopiloto._planifica_actualizacion(
            "comfyui", {"version": NUEVA}, FICHA, {}, b9=lambda _i: nueva))
        colaboradores = {"motores": motores, "propuesta_motor": mock.Mock(side_effect=AssertionError("no se propone"))}
        salida = actualizaciones_elemento._aplicar_auto(
            elemento, actualizaciones_elemento._leer(), colaboradores, 0)
        self.assertEqual(salida["estado"], "fallido")
        self.assertIn(motores.motivo_sin_automatico("comfyui"), salida["motivo"])


class TestMcodeConfig(unittest.TestCase):
    def test_los_proveedores_locales_del_usuario_siguen_como_estaban(self):
        config = cargar("mcode-config")
        carpeta = Path(tempfile.mkdtemp(prefix="mcode-config-", dir=os.environ["GESTOR_PRUEBA"]))
        self.addCleanup(shutil.rmtree, carpeta, True)
        archivo = carpeta / "config.yaml"
        catalogo = carpeta / "catalogo.json"
        catalogo.write_text(json.dumps({"demo": {"nombre": "Demo", "contexto": 8192, "salida": 4096}}), encoding="utf-8")
        bloque = ("  lmstudio:\n    name: LM Studio\n    enabled: true\n    options:\n"
                  "      baseURL: http://127.0.0.1:1234/v1\n")
        archivo.write_text(f"custom_provider:\n{bloque}", encoding="utf-8")
        with (parches_motores.parchear(config, "CONFIG", str(archivo)), parches_motores.parchear(config, "CATALOGO", str(catalogo)),
              mock.patch.object(config.sys, "argv", ["mcode-config"]), redirect_stdout(io.StringIO())):
            self.assertEqual(config.main(), 0)
        escrito = archivo.read_text(encoding="utf-8")
        self.assertIn("  local:\n", escrito)   # la pasada sí ha escrito
        self.assertIn(bloque, escrito)


if __name__ == "__main__":
    unittest.main()
