"""Almacén de confirmaciones: decisiones firmadas por la app, privacidad, ids y caducidad."""

import json
import os
import stat
import unittest
from pathlib import Path

from brida_mcp.confirmaciones import Confirmaciones, EstadoConfirmacion, FirmaInvalida, LimiteSeguridad

from .ayudas import directorio_temporal
from .firma_prueba import firmar_decision, firmar_pendiente, nuevo_par

HUELLA = "h" * 64


class AlmacenConfirmaciones(unittest.TestCase):
    def setUp(self):
        self._tmp = directorio_temporal()
        self.dir = Path(self._tmp.name) / "confirmaciones"
        self.reloj = [1_000.0]
        self.secreto, self.publica = nuevo_par()
        self.almacen = Confirmaciones(self.dir, self.publica, ahora=lambda: self.reloj[0],
                                      caducidad_s=300)

    def tearDown(self):
        self._tmp.cleanup()

    def pedir(self, almacen=None):
        almacen = almacen or self.almacen
        return almacen.pedir("ui_navegar", HUELLA, "Abre motores", None, "accion")[0]

    def almacen_dos_pendientes(self):
        return Confirmaciones(self.dir, self.publica, ahora=lambda: self.reloj[0],
                              caducidad_s=300, max_pendientes=2)

    def de_sesion(self, sesion):
        return Confirmaciones(self.dir, self.publica, ahora=lambda: self.reloj[0], caducidad_s=300, sesion=sesion)

    def aprobar(self, cid):
        self.almacen.aprobar(cid, firmar_pendiente(self.secreto, self.almacen, cid, "aprobada"))

    def estado_de(self, cid):
        return self.almacen.consumir(cid, "ui_navegar", HUELLA).estado

    def ficheros_json(self):
        return sorted(p.name for subdir in ("pendientes", "decisiones")
                      for p in (self.dir / subdir).glob("*.json"))

    def test_directorio_y_ficheros_son_privados_y_no_hay_secreto_en_disco(self):
        cid = self.pedir()
        self.aprobar(cid)

        self.assertEqual(stat.S_IMODE(os.stat(self.dir).st_mode), 0o700)
        for ruta in self.dir.rglob("*.json"):
            self.assertEqual(stat.S_IMODE(os.stat(ruta).st_mode), 0o600, ruta.name)
        no_json = [p for p in self.dir.rglob("*") if p.is_file() and p.suffix != ".json"]
        self.assertEqual([p.name for p in no_json], ["estado.lock"])
        self.assertEqual(stat.S_IMODE(os.stat(no_json[0]).st_mode), 0o600)

    def test_argumentos_se_guardan_redactados_en_la_confirmacion(self):
        cid, _ = self.almacen.pedir("ui_navegar", HUELLA, "Abre motores", None, "accion",
                                    argumentos={"seccion": "motores", "api_key": "ultra-secreto-123"})
        pendiente = self.almacen.pendiente(cid)
        self.assertEqual(pendiente["argumentos"], {"seccion": "motores", "api_key": "[REDACTADO]"})
        self.assertNotIn("ultra-secreto-123", next(self.dir.rglob(f"{cid}.json")).read_text(encoding="utf-8"))

    def test_ids_con_rutas_se_tratan_como_desconocidos(self):
        for cid in ("../../etc/passwd", "a/b", "", "x" * 200):
            with self.subTest(cid=cid):
                self.assertEqual(self.estado_de(cid), EstadoConfirmacion.DESCONOCIDA)

    def test_cancelar_con_firma_deja_el_almacen_sin_confirmaciones(self):
        cid = self.pedir()

        self.assertTrue(self.almacen.cancelar(cid, firmar_pendiente(self.secreto, self.almacen, cid, "cancelada")))

        self.assertEqual(self.ficheros_json(), [])
        self.assertEqual(self.estado_de(cid), EstadoConfirmacion.DESCONOCIDA)

    def test_cancelar_sin_firma_valida_no_borra_nada(self):
        cid = self.pedir()

        with self.assertRaises(FirmaInvalida):
            self.almacen.cancelar(cid, b"\x00" * 64)

        self.assertEqual(self.estado_de(cid), EstadoConfirmacion.PENDIENTE)

    def test_confirmacion_pendiente_no_se_consume(self):
        cid = self.pedir()

        self.assertEqual(self.estado_de(cid), EstadoConfirmacion.PENDIENTE)
        self.assertEqual(self.estado_de(cid), EstadoConfirmacion.PENDIENTE)

    def test_lo_que_espera_en_una_sesion_no_impide_pedir_en_otra_ni_sirve_alli(self):
        una, otra = self.de_sesion("una"), self.de_sesion("otra")
        automatica = self.almacen.pedir("ui_abrir", HUELLA, "Abre", None, "accion", automatica=True)[0]
        en_una = self.pedir(una)
        self.assertIsNotNone(self.almacen.pendiente(automatica), "lo que la app está firmando para el Asistente no se borra")
        self.assertIsNone(otra.id_en_espera("ui_navegar", HUELLA), "la misma llamada en otra sesión es otro permiso")
        self.assertIsNone(otra.herramienta_en_espera())
        en_otra, del_asistente = self.pedir(otra), self.pedir()
        self.assertEqual((una.id_en_espera("ui_navegar", HUELLA), otra.id_en_espera("ui_navegar", HUELLA),
                          self.almacen.id_en_espera("ui_navegar", HUELLA)), (en_una, en_otra, del_asistente))
        for almacen in (una, otra, self.almacen):
            with self.assertRaises(LimiteSeguridad):
                self.pedir(almacen)

    def test_confirmaciones_caducadas_se_purgan_al_pedir_otra(self):
        viejo = self.pedir()
        self.reloj[0] += 301

        self.pedir()

        self.assertNotIn(f"{viejo}.json", self.ficheros_json())
        self.assertEqual(self.estado_de(viejo), EstadoConfirmacion.DESCONOCIDA)

    def test_una_pedida_con_el_reloj_adelantado_no_vale_ni_ocupa_el_hueco(self):
        self.reloj[0] += 86_400
        cid = self.pedir()
        firma = firmar_pendiente(self.secreto, self.almacen, cid, "aprobada")
        self.almacen.aprobar(cid, firma)
        otra = json.loads((self.dir / "pendientes" / f"{cid}.json").read_text(encoding="utf-8"))
        self.reloj[0] -= 86_400

        self.assertIsNone(self.almacen.herramienta_en_espera())
        self.assertEqual(self.estado_de(cid), EstadoConfirmacion.CADUCADA)
        (self.dir / "pendientes" / f"{cid}.json").write_text(json.dumps(otra), encoding="utf-8")
        with self.assertRaises(KeyError):
            self.almacen.aprobar(cid, firma)
        (self.dir / "pendientes" / f"{cid}.json").write_text(json.dumps(otra), encoding="utf-8")
        self.assertEqual(self.estado_de(self.pedir()), EstadoConfirmacion.PENDIENTE)

    def test_un_reloj_que_se_corrige_unos_segundos_no_caduca_lo_pedido(self):
        cid = self.pedir()
        self.reloj[0] -= 5
        self.assertEqual(self.estado_de(cid), EstadoConfirmacion.PENDIENTE)
        self.reloj[0] -= 1
        self.assertEqual(self.estado_de(cid), EstadoConfirmacion.CADUCADA)

    def test_una_accion_con_fecha_futura_no_cuenta_en_el_limite_por_minuto(self):
        self.pedir()
        for adelanto, cabe in ((86_400, True), (1, False)):
            (self.dir / "acciones.json").write_text(json.dumps({"marcas": [self.reloj[0] + adelanto] * 30}), encoding="utf-8")
            with self.subTest(adelanto=adelanto):
                if cabe:
                    self.almacen.registrar_accion()
                else:
                    self.assertRaises(LimiteSeguridad, self.almacen.registrar_accion)

    def test_aprobar_una_confirmacion_inexistente_falla(self):
        with self.assertRaises(KeyError):
            self.almacen.aprobar("c" * 20, b"\x00" * 64)

    def test_firma_de_otra_clave_no_aprueba(self):
        cid = self.pedir()
        ajeno, _ = nuevo_par()

        with self.assertRaises(FirmaInvalida):
            self.almacen.aprobar(cid, firmar_pendiente(ajeno, self.almacen, cid, "aprobada"))

        self.assertEqual(self.estado_de(cid), EstadoConfirmacion.PENDIENTE)

    def test_firma_de_otra_confirmacion_no_sirve(self):
        dos_pendientes = self.almacen_dos_pendientes()
        primera = self.pedir()
        segunda = self.pedir(dos_pendientes)

        with self.assertRaises(FirmaInvalida):
            self.almacen.aprobar(segunda, firmar_decision(
                self.secreto, primera, "aprobada", "ui_navegar", HUELLA,
                self.almacen.pendiente(primera)["expira_ms"]))

        self.assertEqual(self.estado_de(segunda), EstadoConfirmacion.PENDIENTE)

    def test_firma_de_una_decision_no_sirve_para_la_contraria(self):
        cid = self.pedir()

        with self.assertRaises(FirmaInvalida):
            self.almacen.aprobar(cid, firmar_pendiente(self.secreto, self.almacen, cid, "cancelada"))

    def test_sin_clave_publica_de_la_app_nada_se_aprueba(self):
        sin_clave = Confirmaciones(self.dir, None, ahora=lambda: self.reloj[0])
        cid = self.pedir()

        with self.assertRaises(FirmaInvalida):
            sin_clave.aprobar(cid, firmar_pendiente(self.secreto, self.almacen, cid, "aprobada"))

    def test_decision_escrita_a_mano_en_disco_se_invalida_y_se_limpia(self):
        cid = self.pedir()
        falsa = self.dir / "decisiones" / f"{cid}.json"
        falsa.parent.mkdir(parents=True, exist_ok=True)
        falsa.write_text(json.dumps({"id": cid, "decision": "aprobada",
                                     "firma": "00" * 64}), encoding="utf-8")

        self.assertEqual(self.estado_de(cid), EstadoConfirmacion.INVALIDA)
        self.assertEqual(self.ficheros_json(), [])

    def test_firma_copiada_de_otra_decision_en_disco_se_invalida(self):
        dos_pendientes = self.almacen_dos_pendientes()
        cid = self.pedir()
        otra = self.pedir(dos_pendientes)
        firma_otra = firmar_pendiente(self.secreto, self.almacen, otra, "aprobada")
        falsa = self.dir / "decisiones" / f"{cid}.json"
        falsa.parent.mkdir(parents=True, exist_ok=True)
        falsa.write_text(json.dumps({"id": cid, "decision": "aprobada",
                                     "firma": firma_otra.hex()}), encoding="utf-8")

        self.assertEqual(self.estado_de(cid), EstadoConfirmacion.INVALIDA)

    def test_registro_de_consumidos_corrupto_falla_cerrado(self):
        """Sin poder leer lo ya consumido no se puede demostrar el uso único; se rechaza."""
        cid = self.pedir()
        self.aprobar(cid)
        (self.dir / "consumidos.json").write_text("{no es json", encoding="utf-8")

        with self.assertRaises(LimiteSeguridad):
            self.almacen.consumir(cid, "ui_navegar", HUELLA)

    def test_registro_de_consumidos_con_otra_forma_falla_cerrado(self):
        cid = self.pedir()
        self.aprobar(cid)
        (self.dir / "consumidos.json").write_text(json.dumps([cid]), encoding="utf-8")

        with self.assertRaises(LimiteSeguridad):
            self.almacen.consumir(cid, "ui_navegar", HUELLA)

# portabilidad: fixture sintético — valores de mentira para las pruebas de redacción.
