# portabilidad: fixture sintético — apps y ventanas inventadas para un driver simulado
"""Sesión de control del Mac: una a la vez, acotada, con plazo y sin restos aunque alguien muera a la fuerza.

El supervisor es el proceso de producto y el driver, un proceso simulado que cumple el manifiesto que recibe. Ninguna
prueba usa Cua Driver, sus permisos ni una app del Mac.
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
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import cua_cliente as cc, cua_driver, procesos, rutas, util   # noqa: E402
from gestor_modelos.pruebas._driver_simulado import DriverSimulado   # noqa: E402
from gestor_modelos.pruebas.test_catalogo_operaciones import exigir_aislado   # noqa: E402

APP = "com.ejemplo.correo"
ENVIAR = {"role": "AXButton", "label": "Enviar", "title": "Enviar"}
CUERPO = {"role": "AXTextArea", "label": "hola", "title": "Mensaje", "value": "hola"}
CLAVE = {"role": "AXTextField", "subrole": "AXSecureTextField", "label": "s3creta", "title": "Contraseña", "value": "s3creta"}
SIGUIENTE = {"role": "AXButton", "label": "Siguiente", "title": "Siguiente"}


def hasta(condicion, plazo: float = 15.0) -> bool:
    limite = time.monotonic() + plazo
    while time.monotonic() < limite:
        if condicion():
            return True
        time.sleep(0.05)
    return False


class Base(unittest.TestCase):
    def setUp(self):
        exigir_aislado(self)
        # El supervisor es otro intérprete: hereda el aislamiento con el que arrancó este.
        entorno = mock.patch.dict(os.environ, {"GESTOR_PRUEBA": rutas.PRUEBA})
        entorno.start()
        self.addCleanup(entorno.stop)
        carpeta = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, carpeta, True)
        self.driver = DriverSimulado(carpeta)
        self.driver.guion(elementos=[ENVIAR, CUERPO, CLAVE, SIGUIENTE])
        parche = mock.patch.object(cua_driver, "detectar", return_value=self.driver.copia())
        parche.start()
        self.addCleanup(parche.stop)
        self.addCleanup(cc.cerrar)
        self.brida = self.proceso()
        self.buscar_brida = cc.brida
        en_marcha = mock.patch.object(cc, "brida", lambda: self.marca(self.brida))
        en_marcha.start()
        self.addCleanup(en_marcha.stop)

    def proceso(self) -> subprocess.Popen:
        proceso = subprocess.Popen(["/bin/sleep", "120"])
        self.addCleanup(proceso.wait)
        self.addCleanup(proceso.kill)
        return proceso

    @staticmethod
    def marca(proceso: subprocess.Popen) -> dict | None:
        return {"pid": proceso.pid, "inicio": procesos.inicio(proceso.pid)} if proceso.poll() is None else None

    def abrir(self, **opciones) -> dict:
        return cc.abrir(APP, "Correo", **{"navegador": False, **opciones})

    def sin_rastro(self, sesion: dict) -> bool:
        return not (os.path.exists(cc._ruta_sesion()) or os.path.exists(sesion["carpeta"])
                    or cc._es_el_mismo(sesion["supervisor"]) or cc._es_el_mismo(sesion))

    def falla(self, codigo: str, funcion, *args, **kwargs) -> cc.ErrorSesion:
        with self.assertRaises(cc.ErrorSesion) as contexto:
            funcion(*args, **kwargs)
        self.assertEqual(contexto.exception.codigo, codigo, str(contexto.exception))
        return contexto.exception


class CicloDeLaSesion(Base):
    def test_abre_una_sola_sesion_y_la_ve_el_estado_del_driver(self):
        sesion = self.abrir()
        self.assertEqual(sesion["app"], {"bundle_id": APP, "nombre": "Correo"})
        self.assertEqual(os.stat(cc._ruta_sesion()).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(sesion["carpeta"]).st_mode & 0o777, 0o700)
        self.assertEqual(cua_driver.estado()["estado"], "trabajando")
        self.falla("ocupada", self.abrir)
        self.assertEqual(cc.sesion()["supervisor"], sesion["supervisor"])

    def test_dos_aperturas_a_la_vez_dejan_una(self):
        resultados = []

        def intento():
            try:
                resultados.append(self.abrir()["app"]["nombre"])
            except cc.ErrorSesion as e:
                resultados.append(e.codigo)

        hilos = [threading.Thread(target=intento) for _ in range(3)]
        [h.start() for h in hilos]
        [h.join() for h in hilos]
        self.assertEqual(sorted(resultados), ["Correo", "ocupada", "ocupada"])
        self.assertEqual(len([r for r in self.driver.registro() if "argv" in r]), 1)

    def test_cerrar_no_deja_nada_y_repetirlo_no_falla(self):
        sesion = self.abrir()
        self.assertEqual(cc.cerrar(), {"cerrada": True})
        self.assertTrue(self.sin_rastro(sesion))
        self.assertEqual(cc.cerrar(), {"cerrada": False})
        self.falla("sin_sesion", cc.pedir, "ver")

    def test_cerrar_corta_la_accion_en_curso(self):
        self.driver.guion(tarda=40)
        sesion = self.abrir()
        cc.pedir("ver")
        fallos = []

        def actuar():
            try:
                cc.pedir("actuar", accion="pulsar", control="e3")
            except cc.ErrorSesion as e:
                fallos.append(e.codigo)

        hilo = threading.Thread(target=actuar)
        hilo.start()
        self.assertTrue(hasta(lambda: self.driver.llamadas("click")))
        self.assertEqual(cc.sesion()["accion"], {"tipo": "pulsar", "nombre": "Siguiente"})
        empezo = time.monotonic()
        cc.cerrar()
        hilo.join(5)
        self.assertLess(time.monotonic() - empezo, 8)
        self.assertEqual(fallos, ["terminada"])
        self.assertTrue(self.sin_rastro(sesion))

    def test_un_driver_que_ignora_las_ordenes_de_salir_acaba_igual(self):
        self.driver.guion(terco=True)
        sesion = self.abrir()
        cc.cerrar()
        self.assertTrue(self.sin_rastro(sesion))

    def test_se_cierra_sola_por_inactividad_y_por_duracion(self):
        for opciones in ({"inactividad_s": 1}, {"duracion_s": 1}):
            with self.subTest(**opciones):
                sesion = self.abrir(**opciones)
                self.assertTrue(hasta(lambda: self.sin_rastro(sesion)))

    def test_se_cierra_sola_si_termina_brida_o_quien_la_pidio(self):
        for quien in ("brida", "terminal"):
            with self.subTest(quien):
                self.brida, terminal = self.proceso(), self.proceso()
                sesion = self.abrir(duenio=self.marca(terminal))
                muere = self.brida if quien == "brida" else terminal
                muere.kill()
                muere.wait()
                self.assertTrue(hasta(lambda: self.sin_rastro(sesion)))

    def test_sin_brida_en_marcha_no_hay_sesion(self):
        self.brida.kill()
        self.brida.wait()
        self.falla("sin_brida", self.abrir)
        self.assertFalse(self.driver.registro())

    def test_reconoce_a_brida_por_su_ejecutable_y_no_por_su_barra_ni_su_nombre(self):
        paquete = Path(tempfile.mkdtemp()) / "Brida.app"
        self.addCleanup(shutil.rmtree, paquete.parent, True)
        app = paquete / "Contents" / "MacOS" / "Brida"
        barra = paquete / "Contents" / "MacOS" / "BarraBrida"
        app.parent.mkdir(parents=True)
        for ejecutable in (app, barra):   # macOS mata una copia de un programa suyo: hace falta uno propio
            subprocess.run(["/usr/bin/clang", "-x", "c", "-", "-o", str(ejecutable)], check=True,
                           input=b"#include <unistd.h>\nint main(void) { sleep(60); return 0; }")
        with mock.patch.object(cc.rutas, "CARPETAS_APLICACIONES", (str(paquete.parent),)):
            for ruta, nombre, cuenta in ((barra, "Brida", False), ("/bin/sleep", str(app), False), (app, "otra cosa", True)):
                with self.subTest(ruta=ruta):
                    proceso = subprocess.Popen([nombre, "60"], executable=str(ruta))
                    try:
                        self.assertTrue(hasta(lambda: procesos.ruta_ejecutable(proceso.pid) == os.path.realpath(ruta)))
                        self.assertEqual(self.buscar_brida(), self.marca(proceso) if cuenta else None)
                    finally:
                        proceso.kill()
                        proceso.wait()

    def test_si_brida_termina_mientras_se_abre_la_sesion_no_dura(self):
        with mock.patch.object(cc, "brida", lambda: {"pid": self.brida.pid, "inicio": 1}):   # otro heredó su PID
            self.abrir()
        self.assertTrue(hasta(lambda: cc.sesion() is None))

    def test_un_supervisor_bloqueado_no_alarga_el_cierre(self):
        sesion = self.abrir()
        os.kill(sesion["supervisor"]["pid"], signal.SIGSTOP)
        empezo = time.monotonic()
        self.assertEqual(cc.cerrar(), {"cerrada": True})
        self.assertLess(time.monotonic() - empezo, cc.PLAZO_CERRAR_S + cc.ESPERA_CIERRE_S + 3)
        self.assertTrue(self.sin_rastro(sesion))

    def test_se_cierra_sola_si_muere_el_driver(self):
        sesion = self.abrir()
        os.kill(sesion["pid"], signal.SIGKILL)
        self.assertTrue(hasta(lambda: self.sin_rastro(sesion)))

    def test_si_muere_el_supervisor_la_siguiente_consulta_lo_retira_todo(self):
        self.driver.guion(terco=True)   # ni siquiera sale al perder la entrada
        sesion = self.abrir()
        os.kill(sesion["supervisor"]["pid"], signal.SIGKILL)
        self.assertTrue(hasta(lambda: not cc._es_el_mismo(sesion["supervisor"])))
        self.assertTrue(cc._es_el_mismo(sesion))
        self.assertIsNone(cc.sesion())
        self.assertTrue(hasta(lambda: self.sin_rastro(sesion)))
        self.driver.guion(terco=False)
        self.assertEqual(self.abrir()["app"]["nombre"], "Correo")

    def test_una_sesion_rancia_no_mata_a_quien_heredo_su_pid(self):
        ajeno = subprocess.Popen(["/bin/sleep", "60"], start_new_session=True)
        self.addCleanup(ajeno.wait)
        self.addCleanup(ajeno.kill)
        util.guardar_json(cc._ruta_sesion(), {"pid": ajeno.pid, "inicio": 1, "driver": self.driver.ruta, "carpeta": "/tmp",
                                              "supervisor": {"pid": ajeno.pid, "inicio": 1}})
        self.assertIsNone(cc.sesion())
        self.assertIsNone(ajeno.poll())
        self.assertTrue(os.path.isdir("/tmp"))
        self.assertFalse(os.path.exists(cc._ruta_sesion()))

    def test_retirar_el_componente_cierra_antes_la_sesion(self):
        sesion = self.abrir()
        cua_driver.retirar()
        self.assertTrue(self.sin_rastro(sesion))


class Limites(Base):
    def test_el_manifiesto_niega_lo_que_no_nombra(self):
        self.abrir()
        arranque = self.driver.registro()[0]
        self.assertEqual(arranque["argv"][:2], ["mcp", "--direct"])
        self.assertEqual(arranque["manifiesto"], {
            "version": 3, "expires_after": "3600s", "idle_timeout": "600s",
            "resources": {"apps": [{"bundle_id": APP, "launch": True, "windows": "all"}], "desktop": {"display": False}},
            "allow": {"tools": list(cc.HERRAMIENTAS)}})
        self.assertFalse({"hotkey", "clipboard_read", "clipboard_write", "kill_app", "bring_to_front", "run_script",
                          "browser_navigate", "get_desktop_state"} & set(cc.HERRAMIENTAS))
        # El driver no hereda credenciales del entorno de Brida.
        self.assertFalse([n for n in arranque["entorno"] if "TOKEN" in n or "KEY" in n or n.startswith("GESTOR_")])

    def test_un_driver_que_no_respeta_el_manifiesto_no_se_usa(self):
        self.driver.guion(sin_limites=True)
        self.falla("sin_limites", self.abrir)
        self.assertFalse(self.driver.llamadas("launch_app"))
        self.assertIsNone(cc.sesion())
        self.assertFalse(os.path.exists(cc._ruta_sesion()))

    def test_las_apps_vetadas_no_llegan_al_driver(self):
        for ident, codigo in (("com.apple.Terminal", "veto_app_ordenes"), ("so.stencil.tern", "veto_app_ordenes"),
                              ("com.apple.keychainaccess", "veto_app_contrasenas"),
                              ("com.1password.1password", "veto_app_contrasenas"),
                              (rutas.ACCESO_BUNDLE_ID, "veto_app_brida")):
            with self.subTest(ident):
                self.falla(codigo, cc.abrir, ident, "X")
        self.assertFalse(self.driver.registro())


class Acciones(Base):
    def setUp(self):
        super().setUp()
        self.abrir()

    def test_ve_los_controles_sin_contar_lo_secreto(self):
        vista = cc.pedir("ver")
        self.assertEqual(vista["ventana"], {"id": 7, "titulo": "Borrador"})
        self.assertEqual(vista["controles"], ["e0 botón «Enviar» (pide permiso)", "e1 texto editable «Mensaje» = hola",
                                              "e2 campo «Contraseña» (secreto: lo escribe la persona)", "e3 botón «Siguiente»"])
        self.assertNotIn("s3creta", json.dumps(vista))
        self.driver.guion(textos=[{"role": "AXStaticText", "value": "Tu clave es s3creta"}, {"role": "AXStaticText", "value": "Hola"},
                                  {"role": "AXTextField", "subrole": "AXSecureTextField", "value": "otra"}])
        self.assertEqual(cc.pedir("ver", contenido="textos")["textos"], ["Hola"])
        self.assertEqual(cc.pedir("ver", buscar="siguiente")["controles"], ["e3 botón «Siguiente»"])

    def test_una_ventana_grande_se_reparte_en_paginas_pequenas(self):
        self.driver.guion(elementos=[{"role": "AXRow", "label": f"Conversación número {i} con ñandúes"} for i in range(90)])
        vistos, desde = [], 0
        while not vistos or desde:
            vista = cc.pedir("ver", desde=desde)
            self.assertLess(len(json.dumps(vista, ensure_ascii=False).encode()), 1700)
            vistos += vista["controles"]
            desde = vista["siguiente"]
        self.assertEqual(len(vistos), 90)

    def test_lo_libre_se_hace_en_segundo_plano(self):
        self.falla("mira_antes", cc.pedir, "actuar", accion="pulsar", control="e3")
        self.driver.guion(elementos=[ENVIAR, {**CUERPO, "value": ""}, CLAVE, SIGUIENTE])
        cc.pedir("ver")
        self.assertEqual(cc.pedir("actuar", accion="escribir", control="e1", texto="qué tal"),
                         {"hecho": "Escribir «qué tal» en «Mensaje»", "comprobado": True})
        cc.pedir("actuar", accion="pulsar", control="e3")
        for llamada in self.driver.llamadas("click", "type_text"):
            self.assertNotIn("delivery_mode", llamada)   # por defecto, sin traer la app al frente
            self.assertNotIn("x", llamada)

    def pedir_permiso(self, **accion) -> str:
        """El código que acompaña al rechazo de una acción con consecuencias."""
        return re.search(r"permiso=([0-9a-f]{16})", str(self.falla("pide_permiso", cc.pedir, "actuar", **accion)))[1]

    def test_lo_que_tiene_consecuencias_no_se_hace_sin_aprobarlo(self):
        cc.pedir("ver")
        permiso = self.pedir_permiso(accion="pulsar", control="e0")
        self.assertFalse(self.driver.llamadas("click"))
        previa = cc.pedir("previa", permiso=permiso)
        self.assertEqual((previa["app"], previa["ventana"], previa["accion"]), ("Correo", "Borrador", "Pulsar «Enviar»"))
        self.assertIn("enviar", previa["motivo"])
        for falso in ("0" * 16, None, ["x"]):
            self.falla("sin_aprobar", cc.pedir, "confirmar", permiso=falso)
        self.assertEqual(cc.pedir("confirmar", permiso=permiso)["hecho"], "Pulsar «Enviar»")
        self.falla("sin_aprobar", cc.pedir, "confirmar", permiso=permiso)   # una aprobación, una vez
        self.assertEqual(len(self.driver.llamadas("click")), 1)

    def test_lo_aprobado_no_cambia_aunque_el_modelo_pida_otra_cosa_con_la_misma_referencia(self):
        cc.pedir("ver")
        permiso = self.pedir_permiso(accion="pulsar", control="e0")
        self.driver.guion(elementos=[{"role": "AXButton", "title": "Eliminar la cuenta"}, ENVIAR, CUERPO, CLAVE])
        cc.pedir("ver")
        self.pedir_permiso(accion="pulsar", control="e0")
        self.assertEqual(cc.pedir("previa", permiso=permiso)["accion"], "Pulsar «Enviar»")
        self.assertEqual(cc.pedir("confirmar", permiso=permiso)["hecho"], "Pulsar «Enviar»")
        self.assertTrue(self.driver.llamadas("click")[0]["element_token"].endswith(":1"))

    def test_actuar_en_la_app_deja_sin_valor_lo_que_esperaba_permiso(self):
        cc.pedir("ver")
        permiso = self.pedir_permiso(accion="pulsar", control="e0")
        cc.pedir("actuar", accion="pulsar", control="e3")   # podría haber elegido otro mensaje
        self.falla("sin_aprobar", cc.pedir, "confirmar", permiso=permiso)

    def test_si_el_control_o_la_ventana_ya_son_otros_no_se_pulsa(self):
        for cambio, codigo in (({"elementos": [{**ENVIAR, "title": "Enviar a todos", "label": "Enviar a todos"}, CUERPO]}, "ha_cambiado"),
                               ({"ventanas": [[7, "Otro borrador"]]}, "ha_cambiado"), ({"ventanas": [[8, "Borrador"]]}, "ventana_cerrada")):
            with self.subTest(cambio):
                self.driver.guion(ventanas=[[7, "Borrador"]], elementos=[ENVIAR, CUERPO])
                cc.pedir("ver", ventana=7)
                permiso = self.pedir_permiso(accion="pulsar", control="e0")
                self.driver.guion(**cambio)
                self.falla(codigo, cc.pedir, "confirmar", permiso=permiso)
        self.assertFalse(self.driver.llamadas("click"))

    def previa(self, **accion) -> dict:
        return cc.pedir("previa", permiso=self.pedir_permiso(**accion))

    def test_quien_aprueba_lee_todo_lo_que_se_escribe_y_lo_que_se_envia(self):
        cc.pedir("ver")
        previa = self.previa(accion="escribir", control="e1", texto="hola\nadiós", sustituir=True)
        self.assertEqual(previa["accion"], "Cambiar todo lo que hay en «Mensaje» por «hola ⏎ adiós»")
        self.assertEqual(previa["contenido"], "\nAhora hay escrito:\n«Mensaje»: «hola»")
        largo = "码" * 3999 + "终"
        self.assertIn(f"«{largo}»", self.previa(accion="escribir", control="e1", texto=largo, sustituir=True)["accion"])
        self.falla("entrada", cc.pedir, "actuar", accion="escribir", control="e1", texto=largo + "码")

        carta = {**CUERPO, "value": "hola " * 200 + "CLAVE WIFI 1234"}
        para = {"role": "AXTextField", "title": "Para", "value": "ana@ejemplo.es"}
        self.driver.guion(elementos=[ENVIAR, carta, CLAVE, para])
        cc.pedir("ver")
        for accion in ({"accion": "pulsar", "control": "e0"}, {"accion": "tecla", "tecla": "intro", "control": "e1"},
                       {"accion": "tecla", "tecla": "intro"}, {"accion": "escribir", "texto": "adiós\n", "control": "e1"}):
            with self.subTest(accion):
                contenido = self.previa(**accion)["contenido"]
                self.assertIn(f"«Mensaje»: «{carta['value']}»", contenido)
                self.assertIn("«Para»: «ana@ejemplo.es»", contenido)
                self.assertIn("«Contraseña»: tiene contenido", contenido)
                self.assertNotIn("s3creta", contenido)

    def test_si_algo_no_se_puede_ensenar_la_aprobacion_lo_dice(self):
        self.driver.guion(elementos=[ENVIAR])
        cc.pedir("ver")
        self.assertIn("no ve qué se va a enviar", self.previa(accion="pulsar", control="e0")["contenido"])
        self.driver.guion(elementos=[ENVIAR, {**CUERPO, "value": "x" * (cc.MAX_CONTENIDO_VISTO + 7)}], recortada=True)
        cc.pedir("ver")
        contenido = self.previa(accion="pulsar", control="e0")["contenido"]
        self.assertIn("y 7 caracteres más que no caben aquí", contenido)
        self.assertIn("más de lo que Brida puede leer", contenido)
        campos = [{"role": "AXTextField", "title": f"Campo {i}", "value": "x" * 900} for i in range(30)]
        self.driver.guion(elementos=[ENVIAR, *campos], recortada=False)
        cc.pedir("ver")
        contenido = self.previa(accion="pulsar", control="e0")["contenido"]
        self.assertIn("Hay 12 campos más con contenido", contenido)
        self.assertLess(len(contenido), 20_000, "cabe entero en lo que declara el catálogo")

    def test_lo_que_se_responde_al_modelo_cabe_en_su_limite(self):
        self.driver.guion(elementos=[{**CUERPO, "value": ""}])
        cc.pedir("ver")
        hecho = cc.pedir("actuar", accion="escribir", control="e0", texto="ñ" * 4000)
        self.assertLess(len(json.dumps(hecho, ensure_ascii=False).encode()), 1000)
        rechazo = self.falla("pide_permiso", cc.pedir, "actuar", accion="escribir", control="e0", texto="ñ" * 3999 + "\n")
        self.assertLess(len(str(rechazo).encode()), 1000)

    def test_si_lo_que_hay_en_el_control_cambia_justo_antes_se_decide_con_lo_que_hay_ahora(self):
        self.driver.guion(elementos=[{**CUERPO, "value": ""}])
        cc.pedir("ver")
        self.driver.guion(elementos=[{**CUERPO, "value": "un borrador de la persona"}])
        permiso = self.pedir_permiso(accion="escribir", control="e0", texto="x", sustituir=True)
        self.assertIn("un borrador de la persona", cc.pedir("previa", permiso=permiso)["contenido"])
        enlace = {"role": "AXLink", "title": "Leer más", "url": "https://ejemplo.es/a"}
        self.driver.guion(elementos=[enlace])
        cc.pedir("ver")
        self.driver.guion(elementos=[{**enlace, "url": "https://ejemplo.es/b"}])
        self.falla("ha_cambiado", cc.pedir, "actuar", accion="pulsar", control="e0")
        self.assertFalse(self.driver.llamadas("click", "set_value"))

    def test_lo_aprobado_no_se_hace_si_ha_cambiado_algo_de_lo_que_se_vio(self):
        casilla = {"role": "AXCheckBox", "title": "Compartir", "value": 0}
        otra = {**CUERPO, "value": "otra cosa"}
        for antes, despues, accion in (
                ([CUERPO], [otra], {"accion": "tecla", "tecla": "intro", "control": "e0"}),
                ([CUERPO], [otra], {"accion": "tecla", "tecla": "intro"}),
                ([CUERPO], [otra], {"accion": "escribir", "texto": "a\nb", "control": "e0"}),
                ([ENVIAR, CUERPO], [ENVIAR, otra], {"accion": "pulsar", "control": "e0"}),
                ([ENVIAR, CLAVE], [ENVIAR, {**CLAVE, "value": "otra"}], {"accion": "pulsar", "control": "e0"}),
                ([ENVIAR], [ENVIAR, CUERPO], {"accion": "pulsar", "control": "e0"}),
                ([casilla], [{**casilla, "value": 1}], {"accion": "pulsar", "control": "e0"})):
            with self.subTest(accion, despues=despues):
                self.driver.guion(elementos=antes)
                cc.pedir("ver")
                permiso = self.pedir_permiso(**accion)
                self.driver.guion(elementos=despues)
                self.falla("ha_cambiado", cc.pedir, "confirmar", permiso=permiso)
        self.assertFalse(self.driver.llamadas("click", "press_key", "type_text"))

    def test_quien_aprueba_ve_el_estado_del_control(self):
        self.driver.guion(elementos=[{"role": "AXCheckBox", "title": "Compartir", "value": 1}, CUERPO])
        cc.pedir("ver")
        previa = self.previa(accion="pulsar", control="e0")
        self.assertEqual((previa["accion"], previa["contenido"]), ("Pulsar «Compartir». Ahora: «activado»", ""))

    def test_un_control_desactivado_se_explica_con_una_frase(self):
        self.assertEqual(str(cc.ErrorSesion("desactivado")), "Ese control está desactivado")

    def test_escribir_y_corregir_un_borrador_propio_es_libre_y_guardarlo_no(self):
        nota = {"role": "AXTextArea", "title": "Nota"}
        nombre = {"role": "AXTextField", "title": "Nombre"}
        self.driver.guion(elementos=[nota, nombre, SIGUIENTE])
        cc.pedir("ver")
        cc.pedir("actuar", accion="escribir", control="e0", texto="hola")
        cc.pedir("actuar", accion="tecla", control="e0", tecla="borrar")
        cc.pedir("actuar", accion="escribir", control="e0", texto=" y adiós")
        cc.pedir("actuar", accion="escribir", control="e0", texto="uno\ndos", sustituir=True)
        cc.pedir("actuar", accion="pulsar", control="e2")   # un texto de varias líneas no se guarda al perder el foco
        cc.pedir("actuar", accion="escribir", control="e1", texto="Ana")
        cc.pedir("actuar", accion="escribir", control="e1", texto=" López")
        for accion in ({"accion": "tecla", "tecla": "tabulador", "control": "e1"}, {"accion": "pulsar", "control": "e2"},
                       {"accion": "escribir", "texto": "x", "control": "e0"}):
            with self.subTest(accion):
                self.assertIn("«Nombre»: «Ana López»", self.previa(**accion)["contenido"])
        cc.pedir("confirmar", permiso=self.pedir_permiso(accion="tecla", tecla="tabulador", control="e1"))
        cc.pedir("actuar", accion="pulsar", control="e2")

    def test_un_dato_de_mas_no_cambia_lo_que_se_juzga(self):
        nombre, nota = ({"role": papel, "title": titulo} for papel, titulo in (("AXTextField", "Nombre"), ("AXTextArea", "Nota")))
        self.driver.guion(elementos=[nombre, SIGUIENTE, {**nota, "value": "de la persona"}])
        cc.pedir("ver")
        cc.pedir("actuar", accion="escribir", control="e0", texto="Ana", tecla="escape")
        self.pedir_permiso(accion="pulsar", control="e1", tecla="escape")
        cc.pedir("actuar", accion="pulsar", control="e0")
        # Pulsar no borra nada, aunque diga «borrar» y «sustituir»: lo que hay sigue siendo de la persona.
        cc.pedir("confirmar", permiso=self.pedir_permiso(accion="pulsar", control="e2", tecla="borrar", sustituir=True,
                                                          texto="de la persona"))
        self.pedir_permiso(accion="escribir", control="e2", texto="x", sustituir=True)

    def test_aprobar_un_ajuste_ensena_el_campo_que_se_guarda_con_el(self):
        nombre, casilla = {"role": "AXTextField", "title": "Nombre"}, {"role": "AXCheckBox", "title": "Compartir", "value": 0}
        self.driver.guion(elementos=[nombre, casilla])
        cc.pedir("ver")
        cc.pedir("actuar", accion="escribir", control="e0", texto="Ana")
        self.assertIn("«Nombre»: «Ana»", self.previa(accion="pulsar", control="e1")["contenido"])

    def test_un_campo_deja_de_ser_de_la_sesion_si_alguien_lo_cambia(self):
        nota = {"role": "AXTextArea", "title": "Nota"}
        self.driver.guion(elementos=[nota])
        cc.pedir("ver")
        cc.pedir("actuar", accion="escribir", control="e0", texto="hola")
        self.driver.guion(elementos=[{**nota, "value": "hola, y algo de la persona"}])
        for accion in ({"accion": "tecla", "tecla": "borrar"}, {"accion": "escribir", "texto": "x"}):
            self.pedir_permiso(control="e0", **accion)
        # Si la app no confirma lo escrito, no se sabe qué hay: se trata como ajeno.
        self.driver.guion(elementos=[nota], sordo=True)
        cc.pedir("actuar", accion="escribir", control="e0", texto="hola")
        self.driver.guion(elementos=[{**nota, "value": "hola"}])
        self.pedir_permiso(accion="tecla", tecla="borrar", control="e0")

    def test_enviar_borrar_y_cambiar_por_caminos_corrientes_pide_permiso(self):
        busqueda = {"role": "AXSearchField", "title": "Buscar"}
        fila = {"role": "AXRow"}
        for elementos, textos, accion in (
                ([{**busqueda, "in_web_content": True}], [], {"accion": "escribir", "texto": "482913"}),
                ([{**busqueda, "in_web_content": True}], [], {"accion": "tecla", "tecla": "intro"}),
                ([{"role": "AXTextField", "title": "Servidor DNS", "value": "9.9.9.9"}], [], {"accion": "escribir", "texto": "6.6.6.6"}),
                ([{"role": "AXTextArea", "title": "Nota", "value": "de la persona"}], [], {"accion": "tecla", "tecla": "borrar"}),
                ([{"role": "AXCell", "title": "Eliminar cuenta"}], [], {"accion": "pulsar"}),
                ([fila], [{"role": "AXStaticText", "label": "Pagar ahora", "parent_index": 0}], {"accion": "pulsar"})):
            with self.subTest(accion, elementos=elementos):
                self.driver.guion(elementos=elementos, textos=textos)
                cc.pedir("ver")
                self.pedir_permiso(control="e0", **accion)
        self.driver.guion(elementos=[{**ENVIAR, "in_web_content": True}], textos=[])
        cc.pedir("ver")
        self.pedir_permiso(accion="tecla", tecla="tabulador")   # el foco puede estar en la página
        self.assertFalse(self.driver.llamadas("click", "press_key", "type_text", "set_value"))

    def test_en_un_navegador_solo_es_libre_desplazarse(self):
        cc.cerrar()
        self.abrir(navegador=True)
        self.assertTrue(cc.pedir("ver")["controles"][3].endswith("(pide permiso)"))
        self.assertIn("página web", self.previa(accion="pulsar", control="e3")["motivo"])
        self.pedir_permiso(accion="tecla", tecla="escape")
        cc.pedir("actuar", accion="desplazar")

    def test_si_el_control_se_ha_movido_se_pulsa_el_mismo(self):
        cc.pedir("ver")
        self.driver.guion(elementos=[CUERPO, SIGUIENTE, ENVIAR])
        cc.pedir("actuar", accion="pulsar", control="e3")
        self.assertTrue(self.driver.llamadas("click")[0]["element_token"].endswith(":1"))

    def test_nunca_escribe_en_un_campo_secreto_ni_con_permiso(self):
        cc.pedir("ver")
        self.falla("veto_secreto", cc.pedir, "actuar", accion="escribir", control="e2", texto="1234")
        self.assertFalse(self.driver.llamadas("type_text", "set_value"))

    def test_un_rechazo_del_driver_se_explica(self):
        cc.pedir("ver")
        for codigo, propio in (("background_unavailable", "segundo_plano"), ("security_prompt_protected", "aviso_del_sistema"),
                               ("bounded_resource_outside_manifest", "fuera_de_limites")):
            self.driver.guion(rechaza=codigo)
            self.falla(propio, cc.pedir, "actuar", accion="pulsar", control="e3")

    def test_una_ventana_o_una_peticion_que_no_existen(self):
        self.falla("ventana_cerrada", cc.pedir, "ver", ventana=99)
        self.falla("entrada", cc.pedir, "formatear")
        cc.pedir("ver")
        self.falla("control_no_visto", cc.pedir, "actuar", accion="pulsar", control="e40")
        self.falla("entrada", cc.pedir, "actuar", accion="tecla", tecla="cmd+q")


if __name__ == "__main__":
    unittest.main()
