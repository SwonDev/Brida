"""Reinstalación idempotente de un motor de registro ausente.

Filas y propuesta de `motor instalar` inyectadas: nada descarga, instala ni escribe estado real. Los negativos
propios —sin consentimiento, offline, destino inaccesible y motor ocupado— se comprueban aquí; los de `motor
instalar` (checksum, humo fallido, versión anterior y `.incoming`) son de `test_motores.py`, que ya los cubre.
"""
from __future__ import annotations

import os
import shutil
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2]))
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos import motores as _motores  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

# La guarda real de destino, capturada antes de que las pruebas la doblen: el rechazo de red se
# prueba con la función viva, no con un doble que siempre dice «ok».
_DESTINO_REAL = _motores.destino_runtime_disponible

REG = {
    "sd-cpp": {"nombre": "sd.cpp", "gestion": "registro", "binario": "sd-server"},
    "comfyui": {"nombre": "ComfyUI", "gestion": "registro", "binario": ".venv/bin/python"},
    "omlx": {"nombre": "oMLX", "gestion": "actualizador", "binario": "omlx"},
}
PROPUESTA = {"version_contrato": 1, "motor": "sd-cpp", "estado": "preparado", "version": "1.2.3",
             "sha256_esperado": "a" * 64,
             "destino": {"ruta": "/x/sd-cpp"}, "confirmacion": {"requerida": True, "huella": "b" * 64,
                                                                "confirmado": False}, "error": None, "vetada": False}


def fila(ident, estado="ausente", deseado=True):
    """Fila mínima (id, deseado, estado, motivo): la que acepta la validación básica de `plan(filas=…)`."""
    return {"id": ident, "deseado": deseado, "estado": estado, "motivo": None}


def fila_completa(ident, estado="ausente", deseado=True, **extra):
    """Fila completa del contrato del reconciliador (`motores_reconciliar.py:10-15`): los diez campos
    con su tipo."""
    accion = "instalar" if estado in ("ausente", "incompleto") else "ninguna"
    fila = {"id": ident, "deseado": deseado, "estado": estado, "instalada": None,
            "disponible": None, "reparable": estado in ("ausente", "incompleto"), "accion": accion,
            "motivo": None if estado == "presente" else "sin versión activa", "raiz": f"/x/runtimes/{ident}",
            "confianza": "local"}
    fila.update(extra)
    return fila


def respuesta_ok(filas, **extra):
    """Respuesta «ok» completa del contrato; `extra` sobrescribe campos para los casos inválidos."""
    res = {"version_contrato": 1, "consultado": "2026-12-11 00:00:00", "estado": "ok", "error": None,
           "motores": filas,
           "resumen": {"deseados": sum(1 for f in filas if isinstance(f, dict) and f.get("deseado")),
                       "presentes": 0, "ausentes": 0, "colgados": 0}}
    res.update(extra)
    return res


def respuesta_error(codigo, mensaje, **extra):
    """Respuesta «error» completa del contrato; `extra` sobrescribe campos para los casos inválidos."""
    res = {"version_contrato": 1, "consultado": "2026-12-11 00:00:00", "estado": "error",
           "error": {"codigo": codigo, "mensaje": mensaje}, "motores": [],
           "resumen": {"deseados": 0, "presentes": 0, "ausentes": 0, "colgados": 0}}
    res.update(extra)
    return res


class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import motores
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA: no se toca el estado real")
        self.m = motores
        self.auto = __import__("gestor_modelos.motores_autoinstalar", fromlist=["x"])
        for nombre, valor in (("instalable", lambda _i, _r=None: True),
                              ("motivo_no_instalable", lambda _i, _r=None: None),
                              ("sin_respuesta", lambda _i: False),
                              ("destino_runtime_disponible", lambda _i: True),
                              # Registro de vetos limpio por defecto (ningún veto, ningún CVE); cada prueba de
                              # veto lo pisa para simular el cambio entre fases. El catálogo (`registro`) se lee
                              # real, porque se usa sobre el `REGISTRO` que mockean.
                              ("versiones_malas", lambda _i: set()), ("_veto_cve", lambda _i, _v: None)):
            p = parches_motores.parchear(motores, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        self.proponer = lambda ident, catalogo=None: dict(PROPUESTA, motor=ident)

    def plan(self, filas, **kw):
        return self.auto.plan(filas, catalogo=REG, propuesta=self.proponer, **kw)


class TestPlan(Base):
    def test_ausente_deseado_produce_propuesta_ligada(self):
        sal = self.plan([fila("sd-cpp")])
        p = sal["propuestas"][0]
        self.assertEqual((sal["estado"], sal["elegido"], sal["origen_filas"], p["estado"],
                          len(p["confirmacion"]["huella"]), sal["resumen"]["propuestos"]),
                         ("ok", "sd-cpp", "reconciliador", "preparado", 64, 1))

    def test_version_activa_sin_ejecutable_se_reinstala(self):
        """El binario borrado de una versión viva es «ausente» aquí, no una reparación ajena."""
        self.assertEqual(self.plan([fila("sd-cpp", "incompleto")])["elegido"], "sd-cpp")

    def test_idempotente_presente_no_vuelve_a_descargar(self):
        sal = self.plan([fila("sd-cpp", "presente"), fila("comfyui", "presente")])
        self.assertEqual((sal["elegido"], sal["propuestas"]), (None, []))
        self.assertEqual({o["motivo"] for o in sal["omitidos"]}, {"ya está instalado y verificado"})

    def test_dos_ausentes_solo_instala_uno(self):
        sal = self.plan([fila("sd-cpp"), fila("comfyui")])
        self.assertEqual([p["motor"] for p in sal["propuestas"]], ["sd-cpp"])
        self.assertIn("ya hay una instalación en esta pasada", [o["motivo"] for o in sal["omitidos"]])

    def test_negativos_no_se_proponen(self):
        """Los estados no instalables y los no deseados se omiten; «inventado» ya no llega aquí (es error de
        contrato, lo cubre `test_parametro_filas_se_valida_igual_que_la_respuesta`)."""
        sal = self.plan([fila("sd-cpp", deseado=False), fila("sd-cpp", "externo"), fila("sd-cpp", "bloqueado"),
                         fila("sd-cpp", "colgado"), fila("omlx", "ausente")])
        self.assertEqual(sal["propuestas"], [])
        motivos = [o["motivo"] for o in sal["omitidos"]]
        self.assertIn("no es un motor de gestión «registro»", motivos)

    def test_sin_consentimiento_ni_origen_no_hay_propuesta(self):
        with parches_motores.parchear(self.m, "instalable", lambda _i, _r=None: False), \
                parches_motores.parchear(self.m, "motivo_no_instalable",
                                  lambda _i, _r=None: "su origen no permite una instalación verificable"):
            sal = self.plan([fila("sd-cpp")])
        self.assertEqual((sal["propuestas"], sal["resumen"]["con_error"]), ([], 0))
        self.assertIn("no instalable", sal["omitidos"][0]["motivo"])

    def test_offline_es_error_de_propuesta_sin_efectos(self):
        """Una fila que acaba en error hace que el estado global sea `parcial` (aviso), no `ok` (H-b)."""
        self.proponer = lambda ident, catalogo=None: {"estado": "error", "error": {"codigo": "red_temporal",
                                                                                   "mensaje": "sin conexión"}}
        sal = self.plan([fila("sd-cpp")])
        self.assertEqual((sal["estado"], sal["propuestas"], sal["resumen"]["con_error"]), ("parcial", [], 1))
        self.assertEqual(sal["omitidos"][0]["error"]["codigo"], "red_temporal")

    def test_volumen_inaccesible_no_se_propone(self):
        with parches_motores.parchear(self.m, "sin_respuesta", lambda _i: True):
            sal = self.plan([fila("sd-cpp")])
        self.assertEqual(sal["propuestas"], [])
        self.assertIn("colgado", sal["omitidos"][0]["motivo"])

    def test_filas_invalidas_fallan_cerrado(self):
        self.assertEqual(self.auto.plan({"no": "lista"}, catalogo=REG)["error"]["codigo"], "respuesta_invalida")
        self.assertEqual(self.plan([{"id": ""}])["error"]["codigo"], "respuesta_invalida")

    def test_destino_no_disponible_bloquea_la_propuesta(self):
        """Un destino no disponible (volumen de red o sin montar) queda bloqueado: cero propuestas."""
        llamadas = []
        self.proponer = lambda ident, catalogo=None: llamadas.append(ident) or dict(PROPUESTA, motor=ident)
        with parches_motores.parchear(self.m, "destino_runtime_disponible", lambda _i: False):
            sal = self.plan([fila("sd-cpp")])
        self.assertEqual((sal["estado"], sal["elegido"], sal["propuestas"], llamadas), ("ok", None, [], []))
        self.assertEqual(sal["omitidos"][0]["motivo"], self.auto.MOTIVO_DESTINO)

    def test_destino_de_red_de_la_propuesta_no_se_propone(self):
        """La ruta que llevaría la propuesta pasa la guarda viva de destino (la misma que usa `aplicar`): una
        propuesta cuyo destino cuelga de un volumen de red no se propone aunque el destino del motor sea local."""
        self.proponer = lambda ident, catalogo=None: dict(
            PROPUESTA, motor=ident, destino={"ruta": "/Volumes/DatosPrueba/AI/runtimes/sd-cpp"})
        sal = self.plan([fila("sd-cpp")])
        self.assertEqual(sal["propuestas"], [])
        self.assertEqual([o["motivo"] for o in sal["omitidos"]], [self.auto.MOTIVO_DESTINO])

    def test_preparacion_que_lanza_no_escapa_con_su_causa(self):
        """Una excepción de la preparación no escapa de `plan()`: responde error con la causa y cero propuestas."""
        def preparar_roto(ident, catalogo=None):
            raise ZeroDivisionError("división por cero en la preparación")
        self.proponer = preparar_roto
        sal = self.plan([fila("sd-cpp")])
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], sal["elegido"],
                          sal["origen_filas"]), ("error", "propuesta", [], None, "reconciliador"))
        self.assertIn("división por cero", sal["error"]["mensaje"])

    def test_preparacion_que_no_es_objeto_es_error_con_causa(self):
        """Una preparación que devuelve None o algo que no es dict no revienta con `AttributeError`: error con
        causa y cero propuestas."""
        for prep in (None, "texto", 5, []):
            self.proponer = lambda ident, catalogo=None, _p=prep: _p
            sal = self.plan([fila("sd-cpp")])
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], sal["elegido"]),
                             ("error", "propuesta", [], None))
        self.assertIn("no es un objeto", sal["error"]["mensaje"])

    def test_preparado_y_estado_malformados_responden_con_causa(self):
        """La respuesta de `proponer` se valida entera. Cada forma malformada responde error con causa y cero
        propuestas; los casos se comprueban uno por uno (`subTest`) y el mensaje nombra cuál falló. Un estado
        «error» con causa nula va dentro del mismo `subTest` que los demás."""
        casos = [
            ("P1 preparado sin los campos obligatorios", {"estado": "preparado", "motor": "sd-cpp"}),
            ("P2 preparado con destino de texto suelto",
             {"estado": "preparado", "motor": "sd-cpp", "version_contrato": 1, "destino": "/x"}),
            ("P3 preparado con un error no nulo",
             {"estado": "preparado", "motor": "sd-cpp", "version_contrato": 1,
              "error": {"codigo": "a", "mensaje": "b"}}),
            ("P4 preparado con un estado fuera de la enumeración", {"estado": "quizas", "error": None}),
            ("P5 preparado sin estado", {}),
            ("P6 con estado «error» y causa nula", {"estado": "error", "error": None}),
        ]
        for nombre, prep in casos:
            with self.subTest(nombre):
                self.proponer = lambda ident, catalogo=None, _p=prep: dict(_p)
                sal = self.plan([fila("sd-cpp")])
                self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], sal["elegido"]),
                                 ("error", "propuesta", [], None))
                self.assertTrue(sal["error"]["mensaje"].strip())

    def test_registro_corrupto_no_escapa_con_su_causa(self):
        """Un registro de motores corrupto no hace fugar un `JSONDecodeError` de `plan()`: responde error con
        causa (`codigo:"registro"`) y cero propuestas."""
        base = tempfile.mkdtemp(prefix="registro-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, base, True)
        corrupto = os.path.join(base, "motores-corrupto.json")
        with open(corrupto, "w", encoding="utf-8") as f:
            f.write("{no-es-json")
        with parches_motores.parchear(self.m, "REGISTRO", corrupto):
            sal = self.auto.plan([fila("sd-cpp")], catalogo=None)
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], sal["elegido"]),
                         ("error", "registro", [], None))
        self.assertTrue(sal["error"]["mensaje"].strip())

    def test_entrada_no_objeto_del_registro_no_escapa_con_su_causa(self):
        """Una entrada del registro que no es un objeto (p. ej. `"sd-cpp": "texto"`) no hace fugar un
        `AttributeError` de `plan()` al leerla en `_no_elegible`: responde error con causa (`codigo:"registro"`)
        y cero propuestas."""
        base = tempfile.mkdtemp(prefix="registro-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, base, True)
        no_objeto = os.path.join(base, "motores-no-objeto.json")
        with open(no_objeto, "w", encoding="utf-8") as f:
            f.write('{"sd-cpp": "texto"}')
        with parches_motores.parchear(self.m, "REGISTRO", no_objeto):
            sal = self.auto.plan([fila("sd-cpp")], catalogo=None)
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], sal["elegido"]),
                         ("error", "registro", [], None))
        self.assertTrue(sal["error"]["mensaje"].strip())

    def test_sondeo_del_motor_que_lanza_no_escapa_con_su_causa(self):
        """Si el sondeo del motor (almacenamiento o montaje) lanza, `plan()` responde error con causa
        (`codigo:"registro"`) en vez de fugar la excepción."""
        with parches_motores.parchear(self.m, "sin_respuesta", side_effect=OSError("el montaje no responde")):
            sal = self.plan([fila("sd-cpp")])
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], sal["elegido"]),
                         ("error", "registro", [], None))
        self.assertIn("montaje", sal["error"]["mensaje"])

    def test_error_de_la_propuesta_que_no_es_objeto_no_fuga(self):
        """Una preparación sin propuesta cuyo `error` no es un objeto (texto, entero, lista o sin código y mensaje
        de texto) no hace fugar un `AttributeError` de `plan()`: responde error estructurado con su causa y cero
        propuestas."""
        for error in ("causa suelta", 5, ["no", "objeto"], {"codigo": "", "mensaje": "x"},
                      {"codigo": "c", "mensaje": 3}, {"mensaje": "sin código"}):
            self.proponer = lambda ident, catalogo=None, _e=error: {"estado": "error", "error": _e}
            sal = self.plan([fila("sd-cpp")])
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], sal["elegido"]),
                             ("error", "propuesta", [], None))
        self.assertTrue(sal["error"]["mensaje"].strip())

    def test_preparado_sin_motor_valido_no_fuga(self):
        """Una preparación «preparado» sin un «motor» textual igual a `ident` no hace fugar un `KeyError` de
        `plan()` al leer `propuestas[0]["motor"]`: responde error estructurado con su causa y cero propuestas. El
        último caso lleva el resto de la forma completa, para que la comprobación de `motor` se aísla."""
        for prep in ({"estado": "preparado"}, {"estado": "preparado", "motor": ""},
                     {"estado": "preparado", "motor": "otro-motor"}, {"estado": "preparado", "motor": 5},
                     {"version_contrato": 1, "estado": "preparado", "motor": "otro-motor", "error": None,
                      "destino": {"ruta": "/x/sd-cpp"}, "confirmacion": {"requerida": True},
                      "sha256_esperado": "a" * 64}):
            self.proponer = lambda ident, catalogo=None, _p=prep: dict(_p)
            sal = self.plan([fila("sd-cpp")])
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], sal["elegido"]),
                             ("error", "propuesta", [], None))
        self.assertTrue(sal["error"]["mensaje"].strip())

    def test_preparacion_vetada_no_se_propone(self):
        """Una preparación «preparado» con vetada=True (la versión está en el registro de vetos, como la que
        devuelve el canal congelado con su versión fijada, `motores_versiones.py`) no se propone: se descarta con
        causa visible y cero propuestas."""
        self.proponer = lambda ident, catalogo=None: dict(PROPUESTA, motor=ident, vetada=True)
        sal = self.plan([fila("sd-cpp")])
        self.assertEqual((sal["estado"], sal["elegido"], sal["propuestas"], sal["resumen"]["propuestos"]),
                         ("ok", None, [], 0))
        self.assertEqual(sal["omitidos"][0]["motivo"], self.auto.MOTIVO_VETADA)

    def test_canal_congelado_o_fijado_no_se_propone(self):
        """Un motor cuyo canal fija la versión (congelado o fijado) no se propone desde el plan: su versión
        está fijada, así que reinstalarla rompería el canal. Se omite con la causa del canal."""
        for canal_m, motivo in (("congelada", self.auto.MOTIVO_CONGELADA), ("fijada", self.auto.MOTIVO_FIJADA)):
            with self.subTest(canal_m):
                reg = {"sd-cpp": {"nombre": "sd.cpp", "gestion": "registro", "binario": "sd-server",
                                  "origen": {"canal": canal_m}}}
                sal = self.auto.plan([fila("sd-cpp")], catalogo=reg, propuesta=self.proponer)
                self.assertEqual((sal["estado"], sal["elegido"], sal["propuestas"]), ("ok", None, []))
                self.assertEqual([o["motivo"] for o in sal["omitidos"]], [motivo])

    def test_motivo_no_instalable_en_no_lleva_prefijo_espanol(self):
        """El prefijo «no instalable» viaja traducido con el idioma de la orden; la App lo pinta en el motivo
        `motores`, así que en EN la cadena no puede llevar el prefijo en español."""
        with parches_motores.parchear(_motores, "instalable", lambda _i, _r=None: False), \
                parches_motores.parchear(_motores, "motivo_no_instalable", lambda _i, _r=None: "falta el binario"), \
                mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "en"}):
            motivo = self.auto._no_elegible(fila("sd-cpp"), REG)
        self.assertNotIn("no instalable:", motivo)
        self.assertIn("not installable:", motivo)
        self.assertIn("falta el binario", motivo)


class TestAplicar(Base):
    def setUp(self):
        super().setUp()
        # El catálogo se lee vacío en estas pruebas; el sd-cpp real del registro del paquete está congelado y
        # el chequeo de canal lo rechazaría. La prueba de canal congelado pisa «registro» con un motor
        # congelado propio.
        p = parches_motores.parchear(self.m, "registro", lambda: {})
        p.start()
        self.addCleanup(p.stop)

    def test_motor_ocupado_se_aplaza_sin_escribir(self):
        llamadas = []
        sal = self.auto.aplicar(dict(PROPUESTA), ocupado=lambda _i: True, iniciar=lambda *a, **k: llamadas.append(a))
        self.assertEqual((sal["estado"], sal["error"]["codigo"], llamadas), ("aplazada", "aplazada", []))

    def test_destino_inaccesible_no_instala(self):
        with parches_motores.parchear(self.m, "sin_respuesta", lambda _i: True):
            sal = self.auto.aplicar(dict(PROPUESTA), ocupado=lambda _i: False, iniciar=lambda *a, **k: 1 / 0)
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("error", "destino"))

    def test_sondeo_de_aplicar_que_lanza_no_escapa_con_su_causa(self):
        """Si un sondeo de `aplicar` (almacenamiento, montaje o destino) lanza, no escapa la excepción:
        responde error con causa (`codigo:"registro"`) y no llega a `motor instalar`."""
        for nombre, causa in (("sin_respuesta", OSError("el montaje no responde")),
                              ("destino_runtime_disponible", OSError("el montaje no responde")),
                              ("destino_instalable", OSError("el destino no se puede verificar"))):
            with self.subTest(nombre):
                llamadas = []
                with parches_motores.parchear(self.m, nombre, side_effect=causa):
                    sal = self.auto.aplicar(dict(PROPUESTA), ocupado=lambda _i: False,
                                            iniciar=lambda d, **kw: llamadas.append(d))
                self.assertEqual((sal["estado"], sal["error"]["codigo"], llamadas), ("error", "registro", []))
                self.assertTrue(sal["error"]["mensaje"].strip())

    def test_la_via_externa_no_firma(self):
        # La vía externa (`motor-instalar aplicar --json-stdin`, que llama `aplicar` sin `firmar`)
        # no firma: delega en `motor instalar` la propuesta tal cual, sin sellar la confirmación
        # de quien llama.
        propuestas = []
        with mock.patch("gestor_modelos.firmas_auto.firmar") as firmar:
            sal = self.auto.aplicar(dict(PROPUESTA), ocupado=lambda _i: False,
                                    iniciar=lambda datos, **kw: (propuestas.append(datos), {"estado": "completado"})[1])
        self.assertEqual(sal["estado"], "completado")
        firmar.assert_not_called()
        self.assertNotIn("firma", propuestas[0]["confirmacion"])

    def test_firma_de_brida_valida_en_los_dias(self):
        """Con la clave de Brida registrada como principal, la firma sobre «motor.instalar» y su huella es
        válida el 26 (compatibilidad) y el 27 (obligatoria); una confirmación de otra huella se rechaza.
        La firma del OPERADOR la prueban los `test_b3_*` de cada camino automático."""
        import datetime
        from gestor_modelos import firmas, firmas_nucleo
        from gestor_modelos.pruebas import _firma_clave
        firma_dir = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"] or None)
        self.addCleanup(shutil.rmtree, firma_dir, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        clave = _firma_clave.Clave(firma_dir)
        _firma_clave.registrar(firmas, clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        huella = PROPUESTA["confirmacion"]["huella"]
        for dia in (26, 27):
            with mock.patch.object(firmas_nucleo, "_ahora",
                                   lambda d=dia: datetime.datetime(2026, 12, d, tzinfo=datetime.timezone.utc)):
                conf = _firma_clave.confirmacion(firmas, clave, "motor.instalar", huella)
                self.assertIsNone(firmas.verificar(conf, accion="motor.instalar", huella=huella))
                otra = _firma_clave.confirmacion(firmas, clave, "motor.instalar", "c" * 64)
                self.assertIsNotNone(firmas.verificar(otra, accion="motor.instalar", huella=huella))

    def test_veto_o_congelado_entre_fases_no_instala(self):
        """`aplicar()` re-deriva el veto y el canal del registro vigente justo antes de `iniciar` (no se fía del
        `vetada` guardado en la propuesta). Un veto de versión, un CVE, un canal congelado o un canal fijado que
        aparecen entre `plan()` y `aplicar()` se rechazan con su causa y no llegan a `motor instalar`."""
        # La propuesta lleva «version» (la que resuelve `motor instalar`) para que `aplicar()` pueda
        # re-derivar el veto.
        self.proponer = lambda ident, catalogo=None: dict(PROPUESTA, motor=ident, version="1.2.3")
        propuesta = self.plan([fila("sd-cpp")])["propuestas"][0]
        self.assertEqual(propuesta["motor"], "sd-cpp")
        casos = (("veto de versión", {"versiones_malas": lambda _i: {propuesta["version"]}}, "vetada", self.auto.MOTIVO_VETADA),
                 ("veto CVE", {"_veto_cve": lambda _i, _v: {"version": propuesta["version"], "causa": "cve"}}, "vetada", self.auto.MOTIVO_VETADA),
                 ("canal congelado", {"registro": lambda: {"sd-cpp": {"origen": {"canal": "congelada"}}}}, "congelada", self.auto.MOTIVO_CONGELADA),
                 ("canal fijado", {"registro": lambda: {"sd-cpp": {"origen": {"canal": "fijada"}}}}, "fijada", self.auto.MOTIVO_FIJADA))
        for nombre, parche, codigo, mensaje in casos:
            with self.subTest(nombre), parches_motores.multiple(self.m, **parche):
                llamadas = []
                sal = self.auto.aplicar(propuesta, ocupado=lambda _i: False,
                                        iniciar=lambda d, **kw: llamadas.append(d))
                self.assertEqual((sal["estado"], sal["error"]["codigo"], llamadas), ("error", codigo, []))
                self.assertEqual(sal["error"]["mensaje"], mensaje)

    def test_propuesta_ajena_o_sin_forma_no_se_aplica(self):
        for datos in (None, {}, {"version_contrato": 1, "estado": "borrador"}, dict(PROPUESTA, version_contrato=9)):
            sal = self.auto.aplicar(datos, ocupado=lambda _i: False, iniciar=lambda *a, **k: 1 / 0)
            self.assertEqual(sal["error"]["codigo"], "entrada")

    def test_aplicar_sin_version_falla_cerrado(self):
        """Una propuesta sin una «version» de texto no permite revalidar el veto ni el canal: falla cerrado
        con causa y no llega a `motor instalar`. Antes la re-derivación se omitía en silencio si faltaba
        la versión."""
        sin_version = {k: v for k, v in dict(PROPUESTA).items() if k != "version"}
        for propuesta in (sin_version, dict(PROPUESTA, version=""), dict(PROPUESTA, version=None),
                          dict(PROPUESTA, version="  "), dict(PROPUESTA, version=3)):
            with self.subTest(propuesta.get("version", "<sin la clave>")):
                llamadas = []
                sal = self.auto.aplicar(propuesta, ocupado=lambda _i: False,
                                        iniciar=lambda d, **kw: llamadas.append(d))
                self.assertEqual((sal["estado"], sal["error"]["codigo"], llamadas), ("error", "entrada", []))
                self.assertTrue(sal["error"]["mensaje"].strip())

    def test_huella_que_no_casa_rechaza(self):
        # La vía externa no firma, así que aquí no hay firmador que parchear; `motor instalar` exige una
        # confirmación firmada válida y una huella que case. Una confirmación cuya huella no es la de la
        # propuesta se rechaza en `motor instalar` con código «confirmacion», antes de cualquier sello.
        sal = self.auto.aplicar({**PROPUESTA, "destino": {"ruta": "/x"},
                                 "confirmacion": {"confirmado": True, "huella": "otra"}},
                                ocupado=lambda _i: False, catalogo=REG)
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("error", "confirmacion"))

    def test_destino_no_disponible_no_instala(self):
        """Con destino no disponible (volumen de red o sin montar), `aplicar` no llega a
        `motor instalar`."""
        llamadas = []
        with parches_motores.parchear(self.m, "destino_runtime_disponible", lambda _i: False):
            sal = self.auto.aplicar(dict(PROPUESTA), ocupado=lambda _i: False,
                                    iniciar=lambda datos, **kw: llamadas.append(datos))
        self.assertEqual((sal["estado"], sal["error"]["codigo"], llamadas), ("error", "destino", []))

    def test_destino_que_no_es_objeto_con_ruta_no_instala(self):
        """`aplicar` exige que el destino sea un objeto con «ruta» de texto, porque `motor instalar` la lee como
        `(datos["destino"] or {}).get("ruta")`; un destino de texto suelto, nulo o sin ruta de texto se rechaza
        con causa y no llega a `iniciar`."""
        llamadas = []
        for destino in ("/x/sd-cpp", 5, None, {}, {"ruta": ""}, {"ruta": 3}):
            sal = self.auto.aplicar(dict(PROPUESTA, destino=destino), ocupado=lambda _i: False,
                                    iniciar=lambda d, **kw: llamadas.append(d))
            self.assertEqual((sal["estado"], sal["error"]["codigo"], llamadas), ("error", "entrada", []))
        self.assertTrue(sal["error"]["mensaje"].strip())


class _ReconciliadorFalso:
    """Doble del contrato: devuelve la respuesta fijada, lanza la excepción fijada o duerme (H-a)."""

    def __init__(self, respuesta=None, excepcion=None, dormir=0.0):
        self.respuesta = respuesta
        self.excepcion = excepcion
        self.dormir = dormir
        self.llamadas = 0

    def estado(self, **kw):
        self.llamadas += 1
        if self.excepcion is not None:
            raise self.excepcion
        if self.dormir:
            time.sleep(self.dormir)
        return self.respuesta


class TestReconciliadorErrores(Base):
    """Un reconciliador en error, una respuesta sin la forma esperada o un fallo al cargarlo nunca producen un
    «ok» vacío: `plan()` responde `estado: "error"` y no se propone ni instala nada."""

    def setUp(self):
        super().setUp()
        self.instalaras = []
        self.proponer = lambda ident, catalogo=None: (self.instalaras.append(ident), dict(PROPUESTA, motor=ident))[1]

    def plan_fake(self, fake, **kw):
        return self.auto.plan(None, catalogo=REG, propuesta=self.proponer, reconciliador=fake, **kw)

    def test_reconciliador_en_error_propaga_su_codigo_y_mensaje(self):
        """Registro instalado corrupto: el reconciliador responde error y `plan()` lo propaga; nada propuesto."""
        fake = _ReconciliadorFalso(respuesta_error("estado", "el registro de instalados está corrupto"))
        sal = self.plan_fake(fake)
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], sal["elegido"],
                          self.instalaras, fake.llamadas),
                         ("error", "estado", [], None, [], 1))
        self.assertIn("corrupto", sal["error"]["mensaje"])
        self.assertEqual(sal["origen_filas"], "reconciliador")

    def test_respuesta_sin_motores_falla_cerrado(self):
        sin_motores = respuesta_ok([])
        del sin_motores["motores"]
        for respuesta in (sin_motores, None, [], "motores"):
            sal = self.plan_fake(_ReconciliadorFalso(respuesta))
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                             ("error", "respuesta_invalida", [], []))

    def test_motores_con_forma_invalida_falla_cerrado(self):
        for motores in ({"sd-cpp": {}}, ["sd-cpp"], [None], [{"id": "sd-cpp", "deseado": True}],
                        [{"deseado": True, "estado": "ausente"}],
                        [{"id": "", "deseado": True, "estado": "ausente"}]):
            sal = self.plan_fake(_ReconciliadorFalso({**respuesta_ok([]), "motores": motores}))
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                             ("error", "respuesta_invalida", [], []))

    def test_excepcion_del_reconciliador_falla_cerrado(self):
        """Una excepción del reconciliador que no es el plazo es `error_reconciliador` con su causa (H-a)."""
        fake = _ReconciliadorFalso(excepcion=OSError("el montaje no responde a la lectura"))
        sal = self.plan_fake(fake)
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                         ("error", "error_reconciliador", [], []))
        self.assertIn("montaje", sal["error"]["mensaje"])

    def test_reconciliador_valido_se_usa_y_propone(self):
        """La forma real del contrato del reconciliador pasa la validación: propone con origen
        «reconciliador»."""
        fake = _ReconciliadorFalso(respuesta_ok([fila_completa("sd-cpp"), fila_completa("comfyui", deseado=False)]))
        sal = self.plan_fake(fake)
        self.assertEqual((sal["estado"], sal["origen_filas"], sal["elegido"], self.instalaras),
                         ("ok", "reconciliador", "sd-cpp", ["sd-cpp"]))

    def test_estado_ausente_no_textual_o_desconocido_falla_cerrado(self):
        """Una respuesta con `estado` ausente, no textual o fuera de la enumeración es error de contrato."""
        ausente = respuesta_ok([])
        del ausente["estado"]
        for respuesta in (ausente, {**respuesta_ok([]), "estado": 7},
                          {**respuesta_ok([]), "estado": "desconocido"}):
            sal = self.plan_fake(_ReconciliadorFalso(respuesta))
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                             ("error", "respuesta_invalida", [], []))

    def test_error_no_objeto_es_contrato_y_conserva_la_causa(self):
        """Con `estado: "error"`, un `error` que no es código+mensaje de texto es contrato."""
        for error in ("causa", 5, None, {"codigo": "", "mensaje": "x"}, {"codigo": "c", "mensaje": 3}):
            sal = self.plan_fake(_ReconciliadorFalso(respuesta_error("c", "m", error=error)))
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                             ("error", "respuesta_invalida", [], []))
        sal = self.plan_fake(_ReconciliadorFalso(respuesta_error("c", "m", error="causa-original")))
        self.assertIn("causa-original", sal["error"]["mensaje"])

    def test_deseado_no_booleano_falla_cerrado(self):
        """`deseado` que no es bool estricto (p. ej. la cadena "false") no autoriza instalar."""
        for deseado in ("false", "true", 0, 1, None):
            sal = self.plan_fake(_ReconciliadorFalso(
                respuesta_ok([fila_completa("sd-cpp", deseado=deseado)])))
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                             ("error", "respuesta_invalida", [], []))

    def test_fila_con_tipos_invalidos_falla_cerrado(self):
        """`id` no textual, `estado` fuera de la enumeración o fila no-objeto fallan cerrado."""
        for fila_mala in ({"id": 5, "estado": "ausente", "deseado": True},
                          {"id": "sd-cpp", "estado": 7, "deseado": True},
                          {"id": "sd-cpp", "estado": "inventado", "deseado": True},
                          None, "sd-cpp"):
            sal = self.plan_fake(_ReconciliadorFalso({**respuesta_ok([]), "motores": [fila_mala]}))
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                             ("error", "respuesta_invalida", [], []))

    def test_timeout_del_reconciliador_falla_cerrado(self):
        """Un reconciliador que duerme más que el plazo vence el plazo y responde `timeout` con causa (H-a)."""
        fake = _ReconciliadorFalso(dormir=0.5)
        sal = self.plan_fake(fake, plazo=0.05)
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                         ("error", "timeout", [], []))
        self.assertIn("no respondió", sal["error"]["mensaje"])

    def test_cinco_timeouts_no_acumulan_hilos(self):
        """H-b: un reconciliador que duerme más que el plazo deja su hilo vivo al vencer; la pasada siguiente con
        el mismo reconciliador no lanza otro mientras ese siga vivo. Cinco timeouts seguidos no acumulan hilos y el
        reconciliador solo se consulta una vez."""
        fake = _ReconciliadorFalso(dormir=2)
        base = threading.active_count()
        for _ in range(5):
            self.plan_fake(fake, plazo=0.05)
        self.assertLessEqual(threading.active_count() - base, 1)
        self.assertEqual(fake.llamadas, 1)

    def _reconciliador_sin_cargar(self, entrada_sys_modules="__quitar__"):
        """Deja `gestor_modelos.motores_reconciliar` sin cargar para que `_cargar_reconciliador` reintente el
        import real aunque otra prueba lo haya cargado antes en el mismo proceso. Quita el atributo del paquete
        y gestiona la entrada de `sys.modules` (ambos con vuelta atrás): `"__quitar__"` la elimina, para que el
        import se resuelva por `sys.meta_path`; un valor la fija (p. ej. None: el import se detiene con
        ImportError)."""
        paquete = sys.modules["gestor_modelos"]
        if hasattr(paquete, "motores_reconciliar"):
            original = getattr(paquete, "motores_reconciliar")
            delattr(paquete, "motores_reconciliar")
            self.addCleanup(setattr, paquete, "motores_reconciliar", original)
        nombre = "gestor_modelos.motores_reconciliar"
        if entrada_sys_modules == "__quitar__":
            if nombre in sys.modules:
                original = sys.modules[nombre]
                del sys.modules[nombre]
                self.addCleanup(sys.modules.__setitem__, nombre, original)
        else:
            parche = mock.patch.dict(sys.modules, {nombre: entrada_sys_modules})
            parche.start()
            self.addCleanup(parche.stop)

    def test_fallo_de_import_interno_del_reconciliador_es_error(self):
        """El módulo existe pero falla al importarse es un error de contrato (`import_reconciliador`), no un
        «ok» vacío ni una excepción que escapa."""
        self._reconciliador_sin_cargar(entrada_sys_modules=None)
        sal = self.auto.plan(catalogo=REG, propuesta=self.proponer)
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                         ("error", "import_reconciliador", [], []))

    def test_fallo_de_inicializacion_del_reconciliador_es_error(self):
        """Un fallo que no es ImportError al cargar el módulo (una dependencia que revienta) también es error de
        contrato: nunca escapa como excepción de `plan()`."""
        class _DependenciaRota:
            def find_spec(self, nombre, path=None, target=None):
                if nombre == "gestor_modelos.motores_reconciliar":
                    raise RuntimeError("la dependencia del reconciliador no carga")
                return None

        self._reconciliador_sin_cargar()
        finder = _DependenciaRota()
        sys.meta_path.insert(0, finder)
        self.addCleanup(sys.meta_path.remove, finder)
        sal = self.auto.plan(catalogo=REG, propuesta=self.proponer)
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                         ("error", "import_reconciliador", [], []))

    def test_estado_ok_con_error_no_nulo_es_contrato(self):
        """Un «ok» con `error` no nulo es una respuesta contradictoria: error de contrato, cero propuestas y la
        propuesta no se llama."""
        for error in ({"codigo": "x", "mensaje": "contradictorio"}, "causa", 5, ["no", "objeto"]):
            sal = self.plan_fake(_ReconciliadorFalso(
                respuesta_ok([fila_completa("sd-cpp")], error=error)))
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                             ("error", "respuesta_invalida", [], []))
        self.assertIn("error no nulo", sal["error"]["mensaje"])

    def test_parametro_filas_se_valida_igual_que_la_respuesta(self):
        """El parámetro público `filas` pasa por la misma validación del contrato: `deseado` no bool, fila no
        objeto o filas que no son lista son error; ninguna excepción (AttributeError incluido) escapa."""
        for filas in ([{"id": "sd-cpp", "deseado": "false", "estado": "ausente"}], ["sd-cpp"], [None], [5],
                      [{"id": "sd-cpp", "deseado": True, "estado": "inventado"}], "sd-cpp", {"id": "sd-cpp"}, 7):
            sal = self.plan(filas)
            self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                             ("error", "respuesta_invalida", [], []))

    def test_contrato_respuesta_campo_ausente_o_de_tipo_erroneo(self):
        """Cada campo de la respuesta del reconciliador con tipo erróneo o ausente falla cerrado con causa
        (subTest por campo); `plan()` responde `respuesta_invalida` y cero propuestas."""
        OMITIR = object()
        casos = (("version_contrato", OMITIR, 999), ("consultado", OMITIR, None), ("estado", OMITIR, 7),
                 ("error", OMITIR, "causa-suelta"), ("motores", OMITIR, "no-lista"), ("resumen", OMITIR, "roto"))
        for campo, ausente, erroneo in casos:
            for valor, etiqueta in ((ausente, "ausente"), (erroneo, "de tipo erróneo")):
                with self.subTest(f"{campo} {etiqueta}"):
                    respuesta = respuesta_ok([fila_completa("sd-cpp")])
                    if valor is OMITIR:
                        del respuesta[campo]
                    else:
                        respuesta[campo] = valor
                    sal = self.plan_fake(_ReconciliadorFalso(respuesta))
                    self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                                     ("error", "respuesta_invalida", [], []))
                    self.assertTrue(sal["error"]["mensaje"].strip())

    def test_version_contrato_bool_no_se_cuela(self):
        """`True == 1` en Python, así que un `version_contrato` booleano no puede pasar como la versión
        entera del contrato: se exige `int` y se excluye `bool` antes de comparar. `True` y `False` fallan
        cerrado con causa y cero propuestas."""
        for valor in (True, False):
            with self.subTest(f"version_contrato={valor!r}"):
                respuesta = respuesta_ok([fila_completa("sd-cpp")])
                respuesta["version_contrato"] = valor
                sal = self.plan_fake(_ReconciliadorFalso(respuesta))
                self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                                 ("error", "respuesta_invalida", [], []))
                self.assertTrue(sal["error"]["mensaje"].strip())

    def test_contrato_fila_campo_ausente_o_de_tipo_erroneo(self):
        """Cada campo de la fila del reconciliador con tipo erróneo o ausente falla cerrado con causa
        (subTest por campo); el resto del contrato es válido y `plan()` produce cero propuestas."""
        OMITIR = object()
        casos = (("instalada", OMITIR, 5), ("disponible", OMITIR, "x"), ("reparable", OMITIR, "x"),
                 ("accion", OMITIR, 5), ("motivo", OMITIR, 5), ("raiz", OMITIR, 5), ("confianza", OMITIR, 5))
        for campo, ausente, erroneo in casos:
            for valor, etiqueta in ((ausente, "ausente"), (erroneo, "de tipo erróneo")):
                with self.subTest(f"fila {campo} {etiqueta}"):
                    fila = fila_completa("sd-cpp")
                    if valor is OMITIR:
                        del fila[campo]
                    else:
                        fila[campo] = valor
                    sal = self.plan_fake(_ReconciliadorFalso(respuesta_ok([fila])))
                    self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                                     ("error", "respuesta_invalida", [], []))
                    self.assertTrue(sal["error"]["mensaje"].strip())

    def test_casos_contrato_incompleto_fallan_cerrado(self):
        """Los dos casos de contrato inválido que debe rechazar la validación: un contrato incompleto (versión,
        consultado y resumen inválidos con fila reducida) y una fila reducida a id/estado/deseado."""
        caso_incompleto = {"version_contrato": 999, "consultado": None, "estado": "ok", "error": None,
                          "motores": [{"id": "sd-cpp", "estado": "ausente", "deseado": True}], "resumen": "roto"}
        sal = self.plan_fake(_ReconciliadorFalso(caso_incompleto))
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                         ("error", "respuesta_invalida", [], []))
        caso_fila_reducida = {"version_contrato": 1, "consultado": "2026-12-11 00:00:00", "estado": "ok",
                              "error": None, "motores": [{"id": "sd-cpp", "estado": "ausente", "deseado": True}],
                              "resumen": {"deseados": 1, "presentes": 0, "ausentes": 1, "colgados": 0}}
        sal = self.plan_fake(_ReconciliadorFalso(caso_fila_reducida))
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["propuestas"], self.instalaras),
                         ("error", "respuesta_invalida", [], []))


class TestDestinoRed(Base):
    """La guarda viva de destino rechaza un volumen de red: la propuesta queda bloqueada sin doble «ok».

    Con `motores.destino_runtime_disponible` real y la tabla de montajes inyectada (el mecanismo), una raíz de
    runtimes en volumen de red no es destino; el control positivo con raíz local sí propone.
    """

    def setUp(self):
        super().setUp()
        from gestor_modelos import almacenamiento_config as ac
        self.ac = ac
        self.base = tempfile.mkdtemp(prefix="destino-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, self.base, True)
        ac._vaciar_cache()
        # Cachés frescas: ninguna identidad o sonda previa puede pegarse a la tabla inyectada.
        for nombre in ("_CACHE_SONDEO", "_CACHE_IDENTIDAD", "_CACHE_IDENTIFICADOR"):
            parche = mock.patch.object(ac, nombre, {})
            parche.start()
            self.addCleanup(parche.stop)
        # La guarda real, en vez del doble «disponible» de Base.setUp.
        parche = parches_motores.parchear(self.m, "destino_runtime_disponible", _DESTINO_REAL)
        parche.start()
        self.addCleanup(parche.stop)

    def test_una_raiz_en_volumen_de_red_no_es_destino(self):
        """Un destino en volumen de red se rechaza: cero propuestas, la propuesta no se llama y `motor
        instalar` no arranca."""
        red = os.path.join(self.base, "red")
        os.makedirs(os.path.join(red, "runtimes", "sd-cpp"))
        tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                 {"punto": red, "tipo": "smbfs", "origen": "//192.0.2.10/datos"}]
        with mock.patch.object(self.ac, "montajes", return_value=tabla), \
                mock.patch.object(self.ac, "_GETFSSTAT", object()), \
                mock.patch.object(self.ac, "_responde", lambda *a, **k: True), \
                mock.patch.object(rutas, "RUNTIMES", os.path.join(red, "runtimes")), \
                mock.patch.object(rutas, "RUNTIMES_DEDICADOS", os.path.join(red, "runtimes")):
            self.assertFalse(self.m.destino_runtime_disponible("sd-cpp"))
            llamadas = []
            self.proponer = lambda ident, catalogo=None: (llamadas.append(("propuesta", ident)),
                                                          dict(PROPUESTA, motor=ident))[1]
            sal = self.plan([fila("sd-cpp")])
            aplicacion = self.auto.aplicar(dict(PROPUESTA), ocupado=lambda _i: False,
                                           iniciar=lambda datos, **kw: llamadas.append(("iniciar", datos)))
        self.assertEqual((sal["estado"], sal["elegido"], sal["propuestas"]), ("ok", None, []))
        self.assertEqual(sal["omitidos"][0]["motivo"], self.auto.MOTIVO_DESTINO)
        self.assertEqual((aplicacion["estado"], aplicacion["error"]["codigo"], llamadas), ("error", "destino", []))

    def test_una_raiz_local_sigue_siendo_destino(self):
        """Control positivo: la misma guarda con una raíz local la da disponible y la propuesta se hace."""
        local = os.path.join(self.base, "local")
        os.makedirs(os.path.join(local, "runtimes", "sd-cpp"))
        with mock.patch.object(rutas, "RUNTIMES", os.path.join(local, "runtimes")), \
                mock.patch.object(rutas, "RUNTIMES_DEDICADOS", os.path.join(local, "runtimes")):
            self.assertTrue(self.m.destino_runtime_disponible("sd-cpp"))
            sal = self.plan([fila("sd-cpp")])
        self.assertEqual((sal["estado"], sal["elegido"]), ("ok", "sd-cpp"))

    def test_ruta_de_red_de_la_propuesta_firmada_no_instala(self):
        """La ruta que la propuesta lleva es la que escribirá la instalación: pasa por la guarda viva de destino
        antes de `motor instalar`. Una propuesta firmada cuyo destino cuelga de un volumen de red no instala
        y dice por qué."""
        from gestor_modelos import instalar_motor
        local = os.path.join(self.base, "local")
        red = os.path.join(self.base, "red")
        os.makedirs(os.path.join(local, "runtimes", "sd-cpp"))
        os.makedirs(os.path.join(red, "sd-cpp"))
        tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                 {"punto": red, "tipo": "smbfs", "origen": "//192.0.2.10/datos"}]
        datos = dict(PROPUESTA, destino={"ruta": os.path.join(red, "sd-cpp")})
        datos["confirmacion"] = {"requerida": True, "confirmado": True, "huella": instalar_motor.huella(datos)}
        llamadas = []
        with mock.patch.object(self.ac, "montajes", return_value=tabla), \
                mock.patch.object(self.ac, "_GETFSSTAT", object()), \
                mock.patch.object(self.ac, "_responde", lambda *a, **k: True), \
                mock.patch.object(rutas, "RUNTIMES", os.path.join(local, "runtimes")), \
                mock.patch.object(rutas, "RUNTIMES_DEDICADOS", os.path.join(local, "runtimes")):
            sal = self.auto.aplicar(datos, ocupado=lambda _i: False,
                                    iniciar=lambda d, **kw: llamadas.append(d))
        self.assertEqual((sal["estado"], sal["error"]["codigo"], llamadas), ("error", "destino", []))
        self.assertEqual(sal["error"]["mensaje"], self.auto.MOTIVO_DESTINO)


class TestEntradaMalformada(Base):
    """El JSON malformado de `motor-instalar aplicar --json-stdin` responde con causa y motivo visibles; la causa de
    `json.loads` no se pierde tras el envoltorio general del despachador."""

    def test_json_malformado_da_causa_y_motivo(self):
        from io import StringIO
        from gestor_modelos import app_api
        for entrada in ("no-es-json", "", "{", "{ ]"):
            sal = app_api.despachar(["motor-instalar", "aplicar", "--json-stdin"], StringIO(entrada))
            self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("error", "entrada"))
            self.assertIn("JSON", sal["error"]["mensaje"])
            self.assertTrue(sal["error"]["mensaje"].strip())
