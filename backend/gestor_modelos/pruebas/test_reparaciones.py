"""Catálogo de diagnósticos y reparaciones reversibles del Asistente.

Batería de fallos simulados, uno por diagnóstico: cada uno se detecta, se planifica, se aplica con confirmación, se comprueba y se deshace. Nunca se
arranca un motor, un servicio ni se sondea un puerto real: el entorno es un doble y las operaciones
se inyectan con `ejecutor=`. Los planes y el estado viven bajo `GESTOR_PRUEBA`.

También se fija el contrato de las tres órdenes en `ORDENES_APP` (la app ya tiene su emisor; la prueba de deriva exige las dos puntas) y el rechazo
de rutas, etiquetas y operaciones que no salen del catálogo cerrado.
"""

from __future__ import annotations

import ast
import datetime
import io
import json
import os
import secrets
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"

# Acciones cuyo fallo real puede dejar efecto parcial; el doble lo declara igual que la acción real.
ACCIONES_CON_EFECTO_PARCIAL = {"descargas.reintentar", "descargas.destrabar", "servicio.reiniciar",
                               "mcode.reiniciar", "motor.cambiar"}
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import entorno as entorno_pruebas  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
SANDBOX = rutas.NVME_PRUEBAS
CONTROL = entorno_pruebas.binario_repositorio("modelos-control")


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        import re

        os.makedirs(SANDBOX, exist_ok=True)
        sandbox = tempfile.mkdtemp(prefix="gestor-asis01a-", dir=SANDBOX)
        self.addCleanup(shutil.rmtree, sandbox, True)
        env = entorno_pruebas.entorno_aislado(sandbox=sandbox, GESTOR_TEST_INTERNO="1",
                                      PYTHONDONTWRITEBYTECODE="1", GESTOR_LIB=LIB, GESTOR_CONTROL=CONTROL)
        r = subprocess.run([sys.executable, "-m", "unittest",
                            "gestor_modelos.pruebas.test_reparaciones", "-v"],
                           cwd=LIB, capture_output=True, text=True, env=env)
        self.assertEqual(r.returncode, 0, r.stdout[-4000:] + r.stderr[-5000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"no se ejecutó ningún test: {r.stderr[-3000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


# ── Entorno falso: solo estado en memoria y archivos bajo GESTOR_PRUEBA ──────────────────────────────────
class EntornoFalso:
    """Doble del Entorno: cada prueba fija solo lo que su diagnóstico mira."""

    espera_servicio_s = 0
    espera_carga_s = 0
    dormir = staticmethod(lambda _s: None)

    def __init__(self, modulo, **campos):
        self.modulo = modulo
        self.ahora_valor = campos.pop("ahora", 1_800_000_000.0)
        self.descargas_lista = campos.pop("descargas", [])
        self.trabajos_lista = campos.pop("trabajos", [])
        self.catalogo_datos = campos.pop("catalogo", {})
        self.registro_motores_datos = campos.pop("registro_motores", {})
        self.instalados = set(campos.pop("instalados", ()))
        self.overrides_datos = campos.pop("overrides", {})
        self.menu_datos = campos.pop("menu", {"modelos": []})
        self.carga_datos = campos.pop("carga", {})
        self.registros = campos.pop("registros", {})
        self.vivos = set(campos.pop("vivos", ()))
        self.inicios = campos.pop("inicios", {})
        self.escuchas = set(campos.pop("escuchas", ()))
        self.salud_datos = campos.pop("salud", {})
        self.agentes = campos.pop("agentes", {})
        self.plists = set(campos.pop("plists", ()))
        self.montado = campos.pop("montado", True)
        self.volumen_datos = campos.pop("volumen", {"uuid": None, "punto": os.path.dirname(
            __import__("gestor_modelos.rutas", fromlist=["rutas"]).NVME)})
        # Identidad que devuelve `identidad_volumen`; por defecto, la que corresponde a `montado`.
        self.identidad_datos = campos.pop("identidad", {
            "confianza": "local" if self.montado else "desconectado",
            "punto": (self.volumen_datos or {}).get("punto"), "volumen": None,
            "tipo": "local", "declarado": False,
            "motivo": None if self.montado else "su volumen no está montado"})
        self.es_montaje_valor = campos.pop("es_montaje", False)
        self.planes_lista = campos.pop("planes", [])
        self.trabajos_json_lista = campos.pop("trabajos_json", [])
        self.hf_datos = campos.pop("hf", [])
        self.danados = campos.pop("danados", {})
        self.tamanos = campos.pop("tamanos", {})
        self.reinstalables = set(campos.pop("reinstalables", ()))
        self.registros_motor = campos.pop("registros_motor", {})
        self.instalaciones = campos.pop("instalaciones", {})
        self.ocupantes = campos.pop("ocupantes", {})
        self.puertos_reales = campos.pop("puertos_reales", {})
        self.pesos = campos.pop("pesos", {})
        self.acceso_abierto = campos.pop("acceso_abierto", None)
        self.efecto = campos.pop("efecto", None)
        self.real = campos.pop("real", False)
        self.fallos = set(campos.pop("fallos", ()))
        self.parciales = set(campos.pop("parciales", ()))
        self.ejecutadas = []
        if campos:
            raise AssertionError(f"campos no usados: {sorted(campos)}")

    # Lecturas
    def ahora(self):
        return self.ahora_valor

    def descargas(self):
        return self.descargas_lista

    def motores_borrados(self):
        return []

    def acceso_por_renovar(self):
        return self.acceso_abierto

    def trabajos(self):
        return self.trabajos_lista

    def catalogo(self):
        return self.catalogo_datos

    def bytes_danados(self, ident):
        return self.tamanos.get(ident, 0)

    def bytes_motor(self, motor):
        return self.tamanos.get(motor, 0)

    def modelos_danados(self):
        return self.danados

    def reparacion_pesos(self, ident):
        return self.pesos

    def relevos(self, ident, spec, candidatos):
        return candidatos

    def motor_reinstalable(self, ident):
        return ident in self.reinstalables

    def registro_motor(self, motor, etiqueta):
        return self.registros_motor.get(motor, "")

    def instalacion(self, motor):
        return self.instalaciones

    def ocupante(self, puerto, pid=None):
        otro = self.ocupantes.get(puerto)
        return None if otro == pid else otro

    def programa(self, pid):
        return "otra-app"

    def puerto_real(self, pid, esperado):
        return self.puertos_reales.get(pid)

    def registro_motores(self):
        return self.registro_motores_datos

    def motor_instalado(self, ident):
        return ident in self.instalados

    def overrides(self):
        return self.overrides_datos

    def menu(self):
        return self.menu_datos

    def carga_diagnostico(self, ident):
        return self.carga_datos.get(ident, {"cargado": False})

    def registro(self, nombre):
        return self.registros.get(nombre)

    def ruta_estado(self, nombre):
        from gestor_modelos import rutas
        return rutas.estado(nombre)

    def raiz_estado(self):
        from gestor_modelos import rutas
        return rutas.ESTADO

    def raiz_hf(self):
        from gestor_modelos import rutas
        return rutas.HF_HUB

    def raiz_generaciones(self):
        from gestor_modelos import rutas
        return rutas.GENERACIONES

    def planes_json(self):
        return self.planes_lista

    def trabajos_json(self):
        return self.trabajos_json_lista

    def json_crudo(self, ruta):
        return self.modulo.Entorno.json_crudo(self, ruta)

    def modo(self, ruta):
        return self.modulo.Entorno.modo(self, ruta)

    def es_enlace(self, ruta):
        return self.modulo.Entorno.es_enlace(self, ruta)

    def es_montaje(self, punto):
        return self.es_montaje_valor

    def identidad_volumen(self):
        return self.identidad_datos

    def identificador_volumen(self):
        uuid_ = (self.volumen_datos or {}).get("uuid")
        return uuid_ if isinstance(uuid_, str) and uuid_ else None

    def volumen(self):
        return self.volumen_datos

    def nvme_montado(self):
        return self.montado

    def hf_rotos(self):
        return self.hf_datos

    def vivo(self, pid):
        return isinstance(pid, int) and pid in self.vivos

    def inicio(self, pid):
        return self.inicios.get(pid)

    def escucha(self, puerto):
        return puerto in self.escuchas

    def salud(self, puerto):
        return self.salud_datos.get(puerto)

    def agente(self, etiqueta):
        return self.agentes.get(etiqueta, {"cargado": False, "estado": "no_cargado", "pid": None,
                                           "ultimo_codigo": None, "runs": 0})

    def plist_existe(self, etiqueta):
        return etiqueta in self.plists

    # Única operación de efecto: se inyecta `ejecutor=entorno.ejecutar` en el módulo.
    def ejecutar(self, accion, datos):
        self.ejecutadas.append({"accion": accion, "datos": datos})
        parcial = accion in self.parciales
        if accion in self.fallos and not parcial:
            return {"ok": False, "detalle": "fallo inyectado"}
        if self.real:
            try:
                resultado = self.modulo.ACCIONES[accion](datos)
            except Exception:   # noqa: BLE001 — la acción real falló; el doble devuelve el fallo, no lo propaga
                resultado = {"ok": False, "detalle": "fallo inyectado"}
        elif self.efecto is not None:
            resultado = self.efecto(accion, datos)
            if resultado is None:
                resultado = {"ok": True}
        else:
            resultado = {"ok": True}
        if accion in self.fallos:
            datos_fallo = dict(resultado.get("datos") or {}) if isinstance(resultado, dict) else {}
            if parcial:
                datos_fallo["efecto_parcial"] = True
            return {"ok": False, "detalle": "fallo inyectado", "datos": datos_fallo}
        return resultado if isinstance(resultado, dict) else {"ok": True}


def _acciones(entorno):
    return [x["accion"] for x in entorno.ejecutadas]


def _instancia(ar, entorno, codigo):
    return next(i for i in ar.diagnosticar(entorno=entorno)["diagnosticos"] if i["codigo"] == codigo)


def _plan_y_confirmacion(ar, entorno, codigo):
    inst = _instancia(ar, entorno, codigo)
    plan = ar.plan_reparacion(inst["id"], entorno=entorno)
    assert plan["estado"] == "preparado", plan
    return inst, plan


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestAsistenteReparacion(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import asistente_reparacion as ar, rutas

        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.ar, self.rutas = ar, rutas
        os.makedirs(rutas.ESTADO, mode=0o700, exist_ok=True)
        self.entorno_base = ar.Entorno()
        self._modo_estado = ar.Entorno.modo(self.entorno_base, rutas.ESTADO)
        self.addCleanup(self._restaurar_estado)
        # Clave de prueba registrada y firma en cada confirmación, para que la
        # reparación use la firma real.
        from gestor_modelos import firmas
        self._firmas = firmas
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)

    def _confirmacion(self, plan):
        """Confirmación firmada y fresca (patrón Clave/firma) para el plan."""
        return {"version_contrato": 1,
                "confirmacion": _firma_clave.confirmacion(self._firmas, self.clave,
                                                          self.ar.ACCION_FIRMA, plan["huella"])}

    def _confirmacion_huella(self, huella, *, nonce=None, fecha=None):
        """Como `_confirmacion`, ligada a una huella suelta; `nonce`/`fecha` permiten probar rechazos."""
        from gestor_modelos import firmas
        fecha = fecha or self._firmas._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = nonce or secrets.token_urlsafe(18)
        valor = self.clave.firmar(firmas.mensaje((self.ar.ACCION_FIRMA, huella), fecha, nonce))
        return {"version_contrato": 1,
                "confirmacion": {"confirmado": True, "huella": huella,
                                 "firma": {"algoritmo": "ecdsa-p256-sha256", "fecha": fecha,
                                           "nonce": nonce, "valor": valor}}}

    def _restaurar_estado(self):
        try:
            if isinstance(self._modo_estado, int):
                os.chmod(self.rutas.ESTADO, self._modo_estado)
        except OSError:
            pass
        for nombre in ("descargas.json",):
            try:
                os.unlink(self.rutas.estado(nombre))
            except OSError:
                pass
        shutil.rmtree(os.path.join(self.rutas.ESTADO, "asistente"), ignore_errors=True)

    # ── Catálogo cerrado ─────────────────────────────────────────────────────────────────────────────────
    def test_catalogo_completo_y_sin_shell_libre(self):
        ar = self.ar
        self.assertEqual(set(ar.DIAGNOSTICOS), set(ar.CATALOGO))
        self.assertEqual(set(ar.DIAGNOSTICOS), set(ar.REPARACIONES))
        self.assertEqual(set(ar.DIAGNOSTICOS), set(ar.VERIFICACIONES))
        for codigo in ar.DIAGNOSTICOS:
            rep = ar.REPARACIONES[codigo]
            self.assertIn(rep["accion"], ar.ACCIONES, codigo)
            self.assertTrue(rep["pasos"] and rep["deshace"], codigo)
            self.assertTrue(ar._texto_reparacion(codigo, "resumen", "arreglo"), codigo)
            self.assertTrue(ar._texto_reparacion(codigo, "verificacion", "comprueba"), codigo)
            self.assertTrue(ar.ficha(codigo)["titulo"] and ar.ficha(codigo)["causa"], codigo)
            self.assertTrue(rep["deshace"].__name__.startswith("_deshace_"), codigo)
        fuente = Path(ar.__file__).read_text(encoding="utf-8")
        arbol = ast.parse(fuente)
        for nodo in ast.walk(arbol):
            if isinstance(nodo, ast.Call) and isinstance(nodo.func, ast.Attribute):
                if nodo.func.attr in ("system", "popen"):
                    self.fail("shell libre en el módulo")
        self.assertNotIn("shell=True", fuente)
        self.assertNotIn("os.system", fuente)

    # ── La batería: un fallo por diagnóstico, cada uno detectado, reparado y verificado ────────────────────────────────
    def test_bateria_de_fallos(self):
        self._bateria()

    def test_bateria(self):
        """La batería entera: cada plan y cada vuelta atrás van firmados."""
        self._bateria()

    def _bateria(self):
        for codigo, fabrica, limpiar in self._escenarios():
            with self.subTest(fallo=codigo):
                entorno = fabrica()
                try:
                    inst, plan = _plan_y_confirmacion(self.ar, entorno, codigo)
                    self.assertTrue(inst["datos"], codigo)
                    self.assertTrue(inst["causa_probable"], codigo)
                    self.assertTrue(inst["reparable"], codigo)
                    self.assertEqual(plan["diagnostico"]["codigo"], codigo)
                    self.assertTrue(plan["pasos"] and plan["deshace"], codigo)
                    # Sin confirmación no se ejecuta nada.
                    sin = self.ar.aplicar_reparacion(plan["plan_id"], {"version_contrato": 1},
                                                     entorno=entorno, ejecutor=entorno.ejecutar)
                    self.assertEqual(sin["error"]["codigo"], "confirmacion", codigo)
                    self.assertEqual(entorno.ejecutadas, [], codigo)
                    # Con la huella (y la firma, si toca): pasos, comprobación y deshacer.
                    r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion_huella(plan["huella"]),
                                                   entorno=entorno, ejecutor=entorno.ejecutar)
                    self.assertEqual(r["estado"], "aplicado", f"{codigo}: {r}")
                    self.assertTrue(r["verificacion"]["ok"], f"{codigo}: {r['verificacion']}")
                    self.assertEqual(_acciones(entorno), [p["accion"] for p in plan["pasos"]], codigo)
                    self.assertIsNotNone(r["aplicacion_id"])
                    self.assertTrue(r["deshacer"]["disponible"])
                    antes = len(entorno.ejecutadas)
                    undo = {"version_contrato": 1, "deshacer": True,
                            "confirmacion": self._confirmacion_huella(r["deshacer"]["huella"])["confirmacion"]}
                    u = self.ar.deshacer_reparacion(r["aplicacion_id"], undo, entorno=entorno,
                                                    ejecutor=entorno.ejecutar)
                    self.assertEqual(u["estado"], "deshecho", f"{codigo}: {u}")
                    self.assertTrue(u["verificacion"]["ok"], f"{codigo}: {u['verificacion']}")
                    self.assertEqual(_acciones(entorno)[antes:],
                                     [p["accion"] for p in r["deshacer"]["pasos"]], codigo)
                finally:
                    limpiar()

    def _escenarios(self):
        ar = self.ar
        ahora = 1_800_000_000.0
        uuid_ = "11111111-2222-3333-4444-555555555555"
        escenarios = []

        # 1. Descarga fallida
        fila = {"id": "abc12345", "estado": "fallo", "actualizado": ahora - 60, "mensaje": "fallo de red",
                "bytes_hechos": 10, "bytes_total": 100, "entrada": {"origen": "hf"},
                "resumen": {"nombre": "Modelo X", "repo": "org/x"}}

        def e1():
            def efecto(accion, datos):
                if accion == "descargas.reintentar":
                    fila.update(estado="en cola", actualizado=ahora)
                elif accion == "descargas.deshacer_reintento":
                    fila.update(estado="fallo", actualizado=ahora, mensaje="fallo de red")
                return {"ok": True, "detalle": "simulado"}
            return EntornoFalso(ar, ahora=ahora, descargas=[fila], efecto=efecto)
        escenarios.append(("descarga_fallida", e1, lambda: None))

        # 2. Descarga atascada
        fila2 = {"id": "stu67890", "estado": "descargando", "actualizado": ahora - 1000,
                 "mensaje": "descargando", "bytes_hechos": 5, "bytes_total": 100,
                 "entrada": {"origen": "hf"}, "resumen": {"nombre": "Modelo Y"}}

        def e2():
            def efecto(accion, datos):
                if accion == "descargas.destrabar":
                    fila2.update(estado="descargando", actualizado=ahora)
                elif accion == "descargas.pausar":
                    fila2.update(estado="pausada", actualizado=ahora)
                return {"ok": True, "detalle": "simulado"}
            return EntornoFalso(ar, ahora=ahora, descargas=[fila2], efecto=efecto)
        escenarios.append(("descarga_atascada", e2, lambda: None))

        # 3. Motor caído
        etiqueta_m1 = "org.ejemplo.modelo.m1"
        catalogo = {"m1": {"nombre": "Modelo 1", "motor": "omlx", "servicio": etiqueta_m1, "puerto": 8811}}

        def e3():
            agentes = {etiqueta_m1: {"cargado": True, "estado": "not running", "pid": None,
                                     "ultimo_codigo": 1, "runs": 1}}

            def efecto(accion, datos):
                if accion == "servicio.reiniciar":
                    agentes[etiqueta_m1] = {"cargado": True, "estado": "running", "pid": 1234,
                                            "ultimo_codigo": 0, "runs": 2}
                    entorno.vivos.add(1234)
                    entorno.inicios[1234] = 7
                    entorno.salud_datos[8811] = {"modelo": "m1"}
                elif accion == "servicio.parar":
                    agentes[etiqueta_m1] = {"cargado": True, "estado": "not running", "pid": None,
                                            "ultimo_codigo": 143, "runs": 3}
                    entorno.vivos.discard(1234)
                    entorno.salud_datos.pop(8811, None)
                return {"ok": True, "detalle": "simulado"}
            entorno = EntornoFalso(ar, ahora=ahora, catalogo=catalogo, agentes=agentes,
                                   plists={etiqueta_m1}, efecto=efecto)
            return entorno
        escenarios.append(("motor_caido", e3, lambda: None))

        # 4. Motor colgado
        def e4():
            agentes = {etiqueta_m1: {"cargado": True, "estado": "running", "pid": 1234,
                                     "ultimo_codigo": None, "runs": 1}}

            def efecto(accion, datos):
                if accion == "servicio.reiniciar":
                    agentes[etiqueta_m1] = {"cargado": True, "estado": "running", "pid": 1235,
                                            "ultimo_codigo": 0, "runs": 2}
                    entorno.vivos.add(1235)
                    entorno.inicios[1235] = 8
                    entorno.salud_datos[8811] = {"modelo": "m1"}
                elif accion == "servicio.parar":
                    agentes[etiqueta_m1] = {"cargado": True, "estado": "not running", "pid": None,
                                            "ultimo_codigo": 143, "runs": 3}
                    entorno.vivos.discard(1235)
                    entorno.salud_datos.pop(8811, None)
                return {"ok": True, "detalle": "simulado"}
            entorno = EntornoFalso(ar, ahora=ahora, catalogo=catalogo, agentes=agentes,
                                   vivos={1234}, inicios={1234: 7}, plists={etiqueta_m1},
                                   salud={8811: None}, efecto=efecto)
            return entorno
        escenarios.append(("motor_colgado", e4, lambda: None))

        # 5. mcode-servidor parado
        def e5():
            agentes = {ar._mcode(): {"cargado": True, "estado": "not running", "pid": None,
                                  "ultimo_codigo": 0, "runs": 1}}

            def efecto(accion, datos):
                if accion == "mcode.reiniciar":
                    agentes[ar._mcode()] = {"cargado": True, "estado": "running", "pid": 4321,
                                         "ultimo_codigo": None, "runs": 2}
                    entorno.vivos.add(4321)
                    entorno.inicios[4321] = 9
                elif accion == "mcode.parar":
                    # `--parar` deja el LaunchAgent cargado y sin ejecutar (no lo descarga).
                    agentes[ar._mcode()] = {"cargado": True, "estado": "not running", "pid": None,
                                         "ultimo_codigo": 0, "runs": 2}
                    entorno.vivos.discard(4321)
                return {"ok": True, "detalle": "simulado"}
            entorno = EntornoFalso(ar, ahora=ahora, agentes=agentes, plists={ar._mcode()}, efecto=efecto)
            return entorno
        escenarios.append(("mcode_parado", e5, lambda: None))

        # 6. Generación fallida por memoria
        def e6():
            carga = {"m1": {"cargado": True, "en_vuelo": 0, "usuarios": []}}
            menu = {"modelos": [{"id": "m1", "activo": True, "trabajando": False, "usuarios": [],
                                 "ram_gib": 10.0, "contexto": 8192}]}
            trabajos = [{"id": "job1", "tipo": "generar", "estado": "fallido", "actualizado": ahora - 100,
                         "mensaje": "sin memoria",
                         "meta": {"receta": {"modelo": {"id": "m1"}},
                                  "error": {"codigo": "memoria", "mensaje": "no se desplazó a nadie"}}}]

            def efecto(accion, datos):
                if accion == "carga.liberar":
                    carga["m1"] = {"cargado": False, "en_vuelo": 0, "usuarios": []}
                elif accion == "carga.cargar":
                    carga["m1"] = {"cargado": True, "en_vuelo": 0, "usuarios": []}
                return {"ok": True, "detalle": "simulado"}
            entorno = EntornoFalso(ar, ahora=ahora, trabajos=trabajos, menu=menu, carga=carga,
                                   efecto=efecto)
            return entorno
        escenarios.append(("generacion_memoria", e6, lambda: None))

        # 7. Servicio de voz caído
        def e7():
            registros = {"voz-servicio.json": {"pid": 999, "inicio": 1, "puerto": 8740,
                                               "modelo": "hf:mlx-community/dictado",
                                               "dictado": {"alias": "qwen3-asr"}}}

            def efecto(accion, datos):
                if accion == "voz.iniciar":
                    registros["voz-servicio.json"] = {"pid": 1000, "inicio": 2, "puerto": 8740,
                                                      "modelo": "hf:mlx-community/dictado",
                                                      "dictado": {"alias": "qwen3-asr"}}
                    entorno.vivos.add(1000)
                    entorno.inicios[1000] = 2
                    entorno.escuchas.add(8740)
                elif accion == "voz.parar":
                    registros.pop("voz-servicio.json", None)
                    entorno.vivos.discard(1000)
                    entorno.escuchas.discard(8740)
                return {"ok": True, "detalle": "simulado"}
            entorno = EntornoFalso(ar, ahora=ahora, registros=registros, instalados={"mlx-audio"},
                                   efecto=efecto)
            return entorno
        escenarios.append(("voz_caida", e7, lambda: None))

        # 8. Haru caído
        def e8():
            carpeta = os.path.join(self.rutas.GENERACIONES, ".haru")
            os.makedirs(carpeta, mode=0o700, exist_ok=True)
            with open(os.path.join(carpeta, "referencia.wav"), "wb") as f:
                f.write(b"RIFF")
            registros = {"haru-servicio.json": {"pid": 999, "inicio": 1, "puerto": 8741,
                                                "modelo": "higurashi-ai/Haru-4B",
                                                "consentimiento": "propia"}}

            def efecto(accion, datos):
                if accion == "haru.iniciar":
                    registros["haru-servicio.json"] = {"pid": 1001, "inicio": 2, "puerto": 8741,
                                                      "modelo": "higurashi-ai/Haru-4B"}
                    entorno.vivos.add(1001)
                    entorno.inicios[1001] = 2
                    entorno.escuchas.add(8741)
                elif accion == "haru.parar":
                    registros.pop("haru-servicio.json", None)
                    entorno.vivos.discard(1001)
                    entorno.escuchas.discard(8741)
                return {"ok": True, "detalle": "simulado"}
            entorno = EntornoFalso(ar, ahora=ahora, registros=registros, instalados={"haru-mlx"},
                                   efecto=efecto)
            return entorno
        escenarios.append(("haru_caido", e8, lambda: shutil.rmtree(
            os.path.join(self.rutas.GENERACIONES, ".haru"), ignore_errors=True)))

        # 9. Volumen de datos no montado
        def e9():
            def efecto(accion, datos):
                if accion == "volumen.montar":
                    entorno.montado = True
                elif accion == "volumen.desmontar":
                    entorno.montado = False
                return {"ok": True, "detalle": "simulado"}
            entorno = EntornoFalso(ar, ahora=ahora, montado=False, es_montaje=False,
                                   volumen={"uuid": uuid_, "punto": os.path.dirname(self.rutas.NVME)},
                                   efecto=efecto)
            return entorno
        escenarios.append(("nvme_no_montado", e9, lambda: None))

        # 10. Caché corrupta: un JSON de estado real bajo GESTOR_PRUEBA
        def e10():
            ruta = self.rutas.estado("descargas.json")
            with open(ruta, "w", encoding="utf-8") as f:
                f.write("{")
            return EntornoFalso(ar, ahora=ahora, real=True)
        escenarios.append(("cache_corrupta", e10, lambda: None))

        # 11. Permisos: la carpeta de estado con bits de grupo/otros
        def e11():
            os.chmod(self.rutas.ESTADO, 0o755)
            return EntornoFalso(ar, ahora=ahora, real=True)
        escenarios.append(("permisos", e11, lambda: os.chmod(self.rutas.ESTADO, self._modo_estado)))

        # 12. Modelo incompatible con su motor
        def e12():
            overrides = {"m2": {"motor": "omlx", "motor_elegido": "omlx",
                                "motores": {"omlx": {"motor": "omlx"},
                                            "llamacpp": {"motor": "llamacpp"}}}}
            catalogo2 = {"m2": {"nombre": "Modelo 2", "motor": "omlx", "motor_elegido": "omlx",
                                "motores": {"omlx": {}, "llamacpp": {}}}}

            def efecto(accion, datos):
                if accion == "motor.cambiar":
                    overrides["m2"]["motor_elegido"] = "llamacpp"
                elif accion == "motor.restaurar":
                    overrides["m2"]["motor_elegido"] = "omlx"
                return {"ok": True, "detalle": "simulado"}
            entorno = EntornoFalso(ar, ahora=ahora, catalogo=catalogo2,
                                   registro_motores={"omlx": {}, "llamacpp": {}},
                                   instalados={"llamacpp"}, overrides=overrides, efecto=efecto)
            return entorno
        escenarios.append(("modelo_incompatible", e12, lambda: None))

        # 13. Un archivo del modelo no coincide con su huella
        def e13():
            huella, commit = "e" * 64, "a" * 40
            repo = os.path.join(os.environ["GESTOR_PRUEBA"], "hub", "models--org--m3")
            instantanea = os.path.join(repo, "snapshots", commit)
            os.makedirs(os.path.join(repo, "blobs"), exist_ok=True)
            os.makedirs(instantanea, exist_ok=True)
            enlace = os.path.join(instantanea, "model.safetensors")
            if not os.path.islink(enlace):
                os.symlink(os.path.join(repo, "blobs", huella), enlace)

            def efecto(accion, datos):
                entorno.pesos.update(activo=accion == "pesos.reparar", hechos=1)
                return {"ok": True, "detalle": "simulado"}
            entorno = EntornoFalso(ar, ahora=ahora, danados={"m3": [enlace]}, pesos={}, efecto=efecto)
            return entorno
        escenarios.append(("modelo_corrupto", e13, lambda: None))

        # 14. Al motor le falta una dependencia
        def e14():
            instalacion = {}

            def efecto(accion, datos):
                instalacion.update({"id": "nueva", "activo": accion == "runtime.reinstalar", "error": None})
                return {"ok": True, "detalle": "simulado"}
            return EntornoFalso(ar, ahora=ahora, catalogo={"m5": {"nombre": "Modelo 5", "motor": "mlx"}},
                                registro_motores={"mlx": {"nombre": "MLX"}}, instalados={"mlx"}, reinstalables={"mlx"},
                                registros_motor={"mlx": "ModuleNotFoundError: No module named 'mlx_lm'\n"},
                                instalaciones=instalacion, efecto=efecto)
        escenarios.append(("dependencia_faltante", e14, lambda: None))

        # 15 y 16. El puerto del modelo lo tiene otro programa, o el modelo responde en otro
        def con_puerto(**campos):
            modelo = {"nombre": "Modelo 6", "motor": "mlx", "servicio": "org.ejemplo.modelo.m6", "puerto": 8811}

            def efecto(accion, datos):
                modelo["puerto"] = {"puerto.mover": 8812, "puerto.corregir": datos.get("puerto")}.get(accion, 8811)
                return {"ok": True, "detalle": "simulado", "datos": {"anterior": {"puerto": 8811},
                                                                     "vigente": {"puerto": modelo["puerto"]}}}
            return EntornoFalso(ar, ahora=ahora, catalogo={"m6": modelo}, registro_motores={"mlx": {}},
                                instalados={"mlx"}, efecto=efecto, **campos)
        agente = {"cargado": True, "ultimo_codigo": None, "runs": 1}
        escenarios.append(("puerto_ocupado", lambda: con_puerto(
            agentes={"org.ejemplo.modelo.m6": {**agente, "estado": "waiting", "pid": None}}, ocupantes={8811: 77}),
            lambda: None))
        escenarios.append(("endpoint_equivocado", lambda: con_puerto(
            agentes={"org.ejemplo.modelo.m6": {**agente, "estado": "running", "pid": 50}}, vivos={50},
            puertos_reales={50: 9000}, salud={9000: {"status": "ok"}}), lambda: None))

        # 17. El auxiliar de los discos es de los que abrían cualquier programa
        def e17():
            def efecto(accion, datos):
                entorno.acceso_abierto = "sin_restringir" if accion == "acceso.restaurar" else None
                return {"ok": True, "detalle": "simulado"}
            entorno = EntornoFalso(ar, ahora=ahora, acceso_abierto="sin_restringir", efecto=efecto)
            return entorno
        escenarios.append(("acceso_por_renovar", e17, lambda: None))

        return escenarios

    def test_al_reparar_se_va_su_aviso_y_el_resultado_es_una_frase_entera(self):
        """Los diecisiete diagnósticos, en los tres idiomas: ni se espera al vigilante ni se enseña un trozo de frase."""
        from gestor_modelos import util
        ruta = self.rutas.estado("vigilante.json")
        for codigo, preparar, limpiar in self._escenarios():
            entorno = preparar()
            try:
                with self.subTest(codigo):
                    inst, plan = _plan_y_confirmacion(self.ar, entorno, codigo)
                    ajeno = {"texto": "otra cosa", "severidad": "aviso", "accion": "arreglar:motor_caido:otro"}
                    avisos = {"la-suya": {"texto": "x", "severidad": "aviso", "accion": f"arreglar:{inst['id']}"}, "ajeno": ajeno}
                    if modelo := inst["objetivo"].get("modelo"):
                        avisos |= {f"{p}:{modelo}": {"texto": "x"} for p in self.ar.avisos._AVISOS_DE.get(codigo, ())}
                    util.guardar_json(ruta, {"ultima": 1, "avisos": avisos})
                    r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                                   ejecutor=entorno.ejecutar)
                    self.assertEqual(r["estado"], "aplicado", r)
                    self.assertEqual(util.leer_json(ruta, None), {"ultima": 1, "avisos": {"ajeno": ajeno}})
                    for frase in (plan["verificacion"], r["verificacion"]["detalle"]):
                        self.assertRegex(frase, r"^[«“{A-ZÁÉÍÓÚÑ0-9].*\.$")
            finally:
                limpiar()
                if os.path.exists(ruta):
                    os.unlink(ruta)

    def test_lo_que_se_comprueba_y_lo_que_se_ve_son_frases_en_los_tres_idiomas(self):
        from gestor_modelos import idioma
        from gestor_modelos.idioma_comprobaciones import TEXTOS
        claves = {c for c in TEXTOS if c != "visto_sin_motor"} | {f"averia_{c}_comprueba" for c in self.ar.REPARACIONES}
        for clave in claves:
            for codigo in idioma.IDIOMAS:
                texto = idioma._TEXTOS[clave][codigo].replace("{detalle}", "").strip()
                self.assertTrue(texto[-1] in ".。" and not texto[0].islower(), (clave, codigo, texto))

    def test_firmar_no_vuelve_obsoleta_la_reparacion_de_permisos(self):
        """Donde el estado y los secretos comparten carpeta, comprobar la firma la cierra a 0700: la reparación sigue."""
        os.chmod(self.rutas.ESTADO, 0o755)
        entorno, comprobar = EntornoFalso(self.ar, ahora=1_800_000_000.0, real=True), self.ar._confirmacion
        _, plan = _plan_y_confirmacion(self.ar, entorno, "permisos")

        def comprobar_y_cerrar(*argumentos):
            problema = comprobar(*argumentos)
            os.chmod(self.rutas.ESTADO, 0o700)
            return problema
        with mock.patch.object(self.ar, "_confirmacion", comprobar_y_cerrar):
            r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                           ejecutor=entorno.ejecutar)
        self.assertEqual((r["estado"], r["verificacion"]["ok"]), ("aplicado", True), r)

    def test_escribir_un_registro_compartido_no_cambia_los_permisos_del_estado(self):
        os.chmod(self.rutas.ESTADO, 0o755)
        compartido = "firma-nonces.json"
        self.assertEqual(self.rutas.estado_firmas(compartido), os.path.join(self.rutas.ESTADO, compartido))
        # El estado dentro del HOME, como en un Mac con todo en su disco.
        with mock.patch.object(self.rutas, "H", os.path.dirname(os.path.abspath(self.rutas.PRUEBA))):
            self.rutas.asegurar_firmas(nombre=compartido)
            self.assertEqual(os.stat(self.rutas.ESTADO).st_mode & 0o777, 0o755)
            self.rutas.asegurar_firmas()
        self.assertEqual(os.stat(self.rutas.ESTADO_FIRMAS).st_mode & 0o777, 0o700)

    # ── Contrato de confirmación, obsolescencia y vuelta atrás ────────────────────────────────────────────
    def _entorno_descarga(self):
        ar = self.ar
        ahora = 1_800_000_000.0
        fila = {"id": "abc12345", "estado": "fallo", "actualizado": ahora - 60, "mensaje": "fallo",
                "bytes_hechos": 1, "bytes_total": 10, "resumen": {"nombre": "X"}}

        def efecto(accion, datos):
            if accion == "descargas.reintentar":
                fila.update(estado="en cola", actualizado=ahora)
            elif accion == "descargas.deshacer_reintento":
                fila.update(estado="fallo", actualizado=ahora, mensaje="fallo de red")
            return {"ok": True, "detalle": "simulado"}
        return EntornoFalso(ar, ahora=ahora, descargas=[fila], efecto=efecto), fila

    def test_una_averia_de_motor_se_ensena_una_vez_y_no_se_toca_si_esta_en_uso(self):
        """Un modelo parado por una dependencia ausente no sale además como «caído», y un motor que atiende a otro
        modelo no se reinstala."""
        ar = self.ar
        parado = {"cargado": True, "estado": "waiting", "pid": None, "ultimo_codigo": 1, "runs": 3}
        modelo = {"motor": "mlx", "puerto": 8811}
        for vecino, en_uso in ({}, False), ({"m2": {**modelo, "servicio": "org.ejemplo.modelo.m2", "puerto": 8812}}, True):
            with self.subTest(en_uso=en_uso):
                e = EntornoFalso(ar, catalogo={"m1": {**modelo, "servicio": "org.ejemplo.modelo.m1"}, **vecino},
                                 registro_motores={"mlx": {"nombre": "MLX"}}, instalados={"mlx"}, reinstalables={"mlx"},
                                 registros_motor={"mlx": "ModuleNotFoundError: No module named 'mlx_lm'"},
                                 agentes={"org.ejemplo.modelo.m1": parado, "org.ejemplo.modelo.m2":
                                          {**parado, "estado": "running", "pid": 9}}, vivos={9}, salud={8812: {"status": "ok"}})
                vistos = ar.diagnosticar(entorno=e)["diagnosticos"]
                self.assertEqual([i["codigo"] for i in vistos], ["dependencia_faltante"])
                self.assertEqual(vistos[0]["reparable"], not en_uso)
                self.assertEqual("usando" in str(vistos[0]["motivo_no_reparable"]), en_uso)

    def test_lo_que_descarga_se_prepara_solo_si_se_ha_consentido_y_dice_cuanto(self):
        """El Asistente repara sin preguntar solo lo que no sale del Mac: cada reparación declara lo que baja."""
        from gestor_modelos.catalogo_operaciones import CATALOGO
        bajan = {"descargas.reintentar", "descargas.destrabar", "pesos.reparar", "runtime.reinstalar"}
        tamanos = {"m3": 4_200_000_000, "mlx": 650_000_000}
        vistos = set()
        for codigo, preparar, limpiar in self._escenarios():
            entorno = preparar()
            entorno.tamanos = tamanos
            try:
                inst = _instancia(self.ar, entorno, codigo)
                accion = self.ar.REPARACIONES[codigo]["accion"]
                with self.subTest(codigo):
                    vistos.add(codigo)
                    self.assertEqual(inst["reparacion"]["descarga"], accion in bajan)
                    if codigo == "acceso_por_renovar":   # cambia un permiso que dio la persona
                        plan = self.ar.plan_reparacion(inst["id"], entorno=entorno, descarga=False)
                        self.assertEqual(plan["error"]["codigo"], "solo_la_persona")
                        self.assertIsNone(self.ar.plan_reparacion(inst["id"], entorno=entorno)["error"])
                        continue
                    plan = self.ar.plan_reparacion(inst["id"], entorno=entorno, descarga=accion in bajan)
                    self.assertIsNone(plan["error"])
                    self.assertEqual(bool(plan["descarga"]), accion in bajan)
                    contrario = self.ar.plan_reparacion(inst["id"], entorno=entorno, descarga=accion not in bajan)
                    self.assertEqual(contrario["error"]["codigo"], "descarga")
                    if codigo in ("modelo_corrupto", "dependencia_faltante"):
                        self.assertEqual(plan["descarga"]["tamano"],
                                         {"modelo_corrupto": "4,2 GB", "dependencia_faltante": "≈ 650 MB"}[codigo])
            finally:
                limpiar()
        self.assertEqual(vistos, set(self.ar.REPARACIONES))
        reparar = {o.ejecucion.preparar.entrada["descarga"]: o for o in CATALOGO
                   if o.id in ("problema_reparar", "problema_descargar")}
        self.assertIsNone(reparar[False].aprobacion)
        self.assertEqual(reparar[True].aprobacion.motivo, "sale_del_mac")
        self.assertIn("{previa.tamano}", reparar[True].aprobacion.efecto["es"])

    def test_un_motor_ausente_que_brida_no_instala_es_incompatible(self):
        ar = self.ar
        for reinstalables, codigo in (set(), "modelo_incompatible"), ({"mlx"}, "dependencia_faltante"):
            with self.subTest(codigo):
                e = EntornoFalso(ar, catalogo={"m1": {"motor": "mlx"}}, registro_motores={"mlx": {}},
                                 reinstalables=reinstalables)
                self.assertEqual([i["codigo"] for i in ar.diagnosticar(entorno=e)["diagnosticos"]], [codigo])

    def test_sin_confirmacion_no_ejecuta_y_huella_equivocada_tampoco(self):
        entorno, _ = self._entorno_descarga()
        _, plan = _plan_y_confirmacion(self.ar, entorno, "descarga_fallida")
        mala = {"version_contrato": 1, "confirmacion": {"confirmado": True, "huella": "sha256:0000"}}
        r = self.ar.aplicar_reparacion(plan["plan_id"], mala, entorno=entorno, ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "confirmacion")
        self.assertEqual(entorno.ejecutadas, [])

    def test_plan_obsoleto_si_cambia_el_estado(self):
        entorno, fila = self._entorno_descarga()
        _, plan = _plan_y_confirmacion(self.ar, entorno, "descarga_fallida")
        fila.update(estado="en cola", actualizado=1_800_000_000.0)
        r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                       ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "obsoleto")
        self.assertEqual(entorno.ejecutadas, [])

    def test_verificacion_fallida_revierte(self):
        entorno, _ = self._entorno_descarga()
        _, plan = _plan_y_confirmacion(self.ar, entorno, "descarga_fallida")
        # El efecto no cambia la fila: la comprobación posterior falla y debe deshacerse lo hecho.
        entorno.efecto = lambda accion, datos: {"ok": True, "detalle": "sin efecto"}
        r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                       ejecutor=entorno.ejecutar)
        self.assertEqual(r["estado"], "error")
        self.assertEqual(r["error"]["codigo"], "verificacion")
        self.assertTrue(r["revertido"])
        self.assertEqual(_acciones(entorno), ["descargas.reintentar", "descargas.deshacer_reintento"])

    def test_plan_de_un_solo_uso(self):
        entorno, _ = self._entorno_descarga()
        _, plan = _plan_y_confirmacion(self.ar, entorno, "descarga_fallida")
        rec = self.ar.planes.cargar(plan["plan_id"])
        self.assertTrue(self.ar.planes.consumir(plan["plan_id"], rec["huella"]))
        r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                       ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "obsoleto")
        self.assertEqual(entorno.ejecutadas, [])

    # ── Entradas y operaciones que no salen del catálogo ─────────────────────────────────────────────────
    def test_entradas_fuera_del_catalogo(self):
        ar = self.ar
        for malo in ("../../etc/passwd", "diagnostico:../x", "no_existe", ""):
            with self.subTest(ident=malo):
                with self.assertRaises(ar.ErrorEntrada):
                    ar.plan_reparacion(malo)
        self.assertEqual(ar.aplicar_reparacion("../../x", {"version_contrato": 1})["error"]["codigo"], "plan")
        self.assertEqual(ar.aplicar_reparacion("abc", {"version_contrato": 1})["error"]["codigo"], "plan")
        self.assertEqual(ar.deshacer_reparacion("../../x", {"version_contrato": 1})["error"]["codigo"],
                         "aplicacion")

    def test_acciones_rechazan_rutas_etiquetas_y_valores_ajenos(self):
        ar, rutas = self.ar, self.rutas
        self.assertFalse(ar._accion_cache_cuarentena({"ruta": "/etc/passwd", "raiz": rutas.ESTADO})["ok"])
        self.assertFalse(ar._accion_cache_cuarentena({"ruta": os.path.join(rutas.ESTADO, "x"),
                                                      "raiz": "/tmp"})["ok"])
        self.assertFalse(ar._accion_permisos_corregir({"ruta": "/etc/passwd", "modo_esperado": 0o600})["ok"])
        self.assertFalse(ar._accion_permisos_restaurar({"ruta": "/etc/passwd", "modo_actual": 0o644})["ok"])
        self.assertFalse(ar._accion_servicio_reiniciar({"etiqueta": "com.evil.servicio"})["ok"])
        self.assertFalse(ar._accion_servicio_parar({"etiqueta": "com.evil.servicio"})["ok"])
        self.assertFalse(ar._accion_mcode_reiniciar({"etiqueta": "com.evil"})["ok"])
        self.assertFalse(ar._accion_volumen_montar({"uuid": "../../x", "punto": "/tmp"})["ok"])
        self.assertFalse(ar._accion_volumen_desmontar({"punto": "/tmp"})["ok"])
        self.assertFalse(ar._accion_motor_cambiar({"modelo": "m", "anterior": {}, "motor_nuevo": "x"})["ok"])
        self.assertFalse(ar._accion_motor_restaurar({"modelo": "m", "anterior": {}})["ok"])
        self.assertFalse(ar._real("rm -rf /", {})["ok"])

    # ── CLI y app_api: las tres formas en ORDENES_APP ────────────────────────────────────
    def _cli(self):
        from gestor_modelos.pruebas import test_app_ejecutar as guarda
        os.environ.setdefault("GESTOR_LIB", LIB)
        return guarda._cargar_cli(CONTROL)

    def test_control_apunta_al_binario_de_este_checkout(self):
        self.assertEqual(Path(CONTROL), Path(entorno_pruebas.binario_repositorio("modelos-control")))

    def test_clave_de_instancia_coincide_con_la_app(self):
        """La app replica `_clave` (IdentificadorInstanciaAsistente); esta tabla es la misma allí."""
        casos = {
            "": "x",
            "  dos  espacios ": "dos-espacios",
            "--borde--": "borde",
            "a_b.c:d@e-f": "a_b.c:d@e-f",
            "ñandú 3": "and-3",
        }
        for entrada, esperado in casos.items():
            with self.subTest(entrada=entrada):
                self.assertEqual(self.ar._clave(entrada), esperado)
        self.assertEqual(self.ar._clave("a" * 130), "a" * 120)
        self.assertEqual(f"motor_caido:{self.ar._clave('qwen 3+')}", "motor_caido:qwen-3")
        self.assertEqual(f"descarga_fallida:{self.ar._clave('descarga-' + 'a b')}",
                         "descarga_fallida:descarga-a-b")
        self.assertEqual(f"descarga_fallida:{self.ar._clave('descarga-' + 'prueba_atascada')}",
                         "descarga_fallida:descarga-prueba_atascada")

    def test_tabla_en_ordenes_app(self):
        cli = self._cli()
        formas = [(" ".join(f), c) for f, c in cli.ORDENES_APP]
        for esperada in [
            ("diagnosticar --json", "json"),
            ("diagnosticar <id> --json", "json"),
            ("plan-reparacion <id> --json-stdin", "json-stdin"),
            ("aplicar-reparacion <id> --json-stdin", "json-stdin"),
        ]:
            self.assertIn(esperada, formas, "la app debe declarar la forma en ORDENES_APP")
        for forma, _ in formas:
            if forma.startswith(("diagnosticar ", "plan-reparacion ", "aplicar-reparacion ")):
                self.assertIn(forma, cli.AYUDA_ORDENES_APP,
                              "la ayuda se genera de la tabla única")
        self.assertIn("allowlist única", cli.AYUDA_ORDENES_APP)
        self.assertFalse(hasattr(cli, "ORDENES_ASISTENTE_TEXTO"),
                         "no queda una segunda tabla de formas")

    def test_la_puerta_acepta_las_tres_formas(self):
        from gestor_modelos import app_api

        cli = self._cli()
        casos = [["diagnosticar", "--json"],
                 ["diagnosticar", "cache_corrupta", "--json"],
                 ["plan-reparacion", "cache_corrupta:abc", "--json-stdin"],
                 ["aplicar-reparacion", "abc123", "--json-stdin"]]
        for argv in casos:
            with self.subTest(argv=argv):
                salida = io.StringIO()
                with mock.patch.object(sys, "argv", [str(cli.__file__), *argv]), \
                        mock.patch.object(sys, "stdout", salida), \
                        mock.patch.object(sys, "stdin", io.StringIO("{}")), \
                        mock.patch.object(app_api, "despachar",
                                          return_value={"version_contrato": 1, "estado": "ok",
                                                        "error": None}) as despacho:
                    codigo = cli.main()
                self.assertEqual(codigo, 0)
                self.assertEqual(despacho.call_args.args[0], argv)
                self.assertIn('"estado": "ok"', salida.getvalue())

    def test_app_api_despacha_las_tres_y_valida_la_entrada(self):
        from gestor_modelos import app_api, asistente_reparacion as ar

        with mock.patch.object(ar, "diagnosticar", return_value={"version_contrato": 1, "estado": "ok",
                                                                 "error": None}) as llamada:
            self.assertEqual(app_api.despachar(["diagnosticar", "--json"])["estado"], "ok")
            llamada.assert_called_once_with()
            app_api.despachar(["diagnosticar", "permisos", "--json"])
            llamada.assert_called_with(codigo="permisos")
        with mock.patch.object(ar, "plan_reparacion",
                               return_value={"version_contrato": 1, "estado": "preparado",
                                             "error": None}) as llamada:
            for pedido, descarga in (("{}", None), ('{"version_contrato": 1, "descarga": true}', True)):
                self.assertEqual(app_api.despachar(["plan-reparacion", "abc", "--json-stdin"],
                                                   io.StringIO(pedido))["estado"], "preparado")
                llamada.assert_called_with("abc", descarga=descarga)
        cuerpo = json.dumps({"version_contrato": 1, "confirmacion": {"confirmado": True,
                                                                     "huella": "sha256:" + "a" * 64}})
        with mock.patch.object(ar, "aplicar_reparacion",
                               return_value={"version_contrato": 1, "estado": "aplicado",
                                             "error": None}) as llamada:
            app_api.despachar(["aplicar-reparacion", "abc", "--json-stdin"], io.StringIO(cuerpo))
            self.assertEqual(llamada.call_args.args[0], "abc")
        with mock.patch.object(ar, "deshacer_reparacion",
                               return_value={"version_contrato": 1, "estado": "deshecho",
                                             "error": None}) as llamada:
            app_api.despachar(["aplicar-reparacion", "abc", "--json-stdin"],
                              io.StringIO(json.dumps({"version_contrato": 1, "deshacer": True,
                                                      "confirmacion": {}})))
            llamada.assert_called_once()
        self.assertEqual(app_api.despachar(["diagnosticar", "--yaml"])["error"]["codigo"], "entrada")
        self.assertEqual(app_api.despachar(["aplicar-reparacion", "abc", "--json-stdin"],
                                           io.StringIO("no-json"))["error"]["codigo"], "entrada")

    def test_el_aviso_cumple_el_contrato_a1(self):
        from gestor_modelos import avisos
        entorno, _ = self._entorno_descarga()
        inst = next(i for i in self.ar.diagnosticar(entorno=entorno)["diagnosticos"]
                    if i["codigo"] == "descarga_fallida")
        clasificado = avisos.clasificar(inst["aviso"]["accion"], inst["aviso"])
        self.assertEqual(clasificado["severidad"], "error")
        self.assertEqual(clasificado["origen"], "asistente")
        self.assertEqual(clasificado["accion"], inst["aviso"]["accion"])

    def test_guard02_no_libera_un_modelo_en_uso(self):
        ahora = 1_800_000_000.0
        trabajos = [{"id": "job1", "tipo": "generar", "estado": "fallido", "actualizado": ahora - 100,
                     "mensaje": "sin memoria",
                     "meta": {"receta": {"modelo": {"id": "m1"}},
                              "error": {"codigo": "memoria", "mensaje": "no se desplazó a nadie"}}}]
        menu = {"modelos": [{"id": "m1", "activo": True, "trabajando": True, "usuarios": ["omp"],
                             "ram_gib": 10.0, "contexto": 8192}]}
        entorno = EntornoFalso(self.ar, ahora=ahora, trabajos=trabajos, menu=menu)
        inst = next(i for i in self.ar.diagnosticar(entorno=entorno)["diagnosticos"]
                    if i["codigo"] == "generacion_memoria")
        self.assertFalse(inst["reparable"])
        self.assertIn("ocioso", inst["motivo_no_reparable"])
        plan = self.ar.plan_reparacion(inst["id"], entorno=entorno)
        self.assertEqual(plan["error"]["codigo"], "no_reparable")

    def test_descargas_reintentar_solo_fallos(self):
        from gestor_modelos import descargas
        marca_legada = "reintentada por el Asistente; conserva el plan y los tramos verificados"
        with mock.patch.object(descargas, "cola", return_value=[{"id": "abc12345", "estado": "fallo"}]), \
                mock.patch.object(descargas, "_actualizar") as actualizar, \
                mock.patch.object(descargas, "lanzar_trabajador") as lanzar, \
                mock.patch.object(descargas, "_log"):
            self.assertTrue(descargas.reintentar("abc12345"))
            actualizar.assert_called_once()
            lanzar.assert_called_once()
            self.assertEqual(descargas.reintentar("otro"), "")
        with mock.patch.object(descargas, "cola", return_value=[
                {"id": "abc12345", "estado": "en cola", "mensaje": marca_legada}]), \
                mock.patch.object(descargas, "_actualizar") as actualizar, \
                mock.patch.object(descargas, "_log"):
            self.assertTrue(descargas.deshacer_reintento("abc12345", "fallo de red"))
            self.assertEqual(actualizar.call_args.kwargs.get("estado"), "fallo")
            self.assertIn("fallo de red", actualizar.call_args.kwargs.get("mensaje", ""))
        # Si el trabajador ya la tomó o el usuario la cambió, no se toca.
        for fila in ({"id": "abc12345", "estado": "descargando", "mensaje": marca_legada},
                     {"id": "abc12345", "estado": "en cola", "mensaje": "otra cosa"},
                     {"id": "abc12345", "estado": "hecho", "mensaje": marca_legada}):
            with mock.patch.object(descargas, "cola", return_value=[fila]), \
                    mock.patch.object(descargas, "_actualizar") as actualizar, \
                    mock.patch.object(descargas, "_log"):
                self.assertEqual(descargas.deshacer_reintento("abc12345"), "", fila)
                actualizar.assert_not_called()

    def test_cambio_de_motor_y_historial(self):
        from gestor_modelos import alta, operaciones, util
        anterior = {"motor": "omlx", "motor_elegido": "omlx",
                    "motores": {"omlx": {"motor": "omlx"}, "llamacpp": {"motor": "llamacpp"}}}
        util.guardar_json(self.rutas.OVERRIDES, {"m3": anterior})
        datos = {"modelo": "m3", "motor_actual": "omlx", "motor_nuevo": "llamacpp", "anterior": anterior}
        with parches_motores.parchear(self.ar.motores, "registro", return_value={"llamacpp": {}}), \
                parches_motores.parchear(self.ar.motores, "instalado", return_value=True), \
                mock.patch.object(alta, "reemplazar_override") as guardar, \
                mock.patch.object(self.ar, "_sincronizar_modelos", return_value=True), \
                mock.patch.object(operaciones, "registrar_ajuste") as historial:
            r = self.ar._accion_motor_cambiar(datos)
        self.assertTrue(r["ok"], r)
        self.assertEqual(guardar.call_args.args[0], "m3")
        self.assertEqual(guardar.call_args.args[1]["motor_elegido"], "llamacpp")
        historial.assert_called_once_with("motor", {"ident": "m3", "motor": "llamacpp"}, "omlx",
                                          actor="asistente")
        # El cambio real dejó el override en llamacpp: la vuelta atrás solo procede sobre ese estado.
        util.guardar_json(self.rutas.OVERRIDES,
                          {"m3": {**anterior, "motor_elegido": "llamacpp", "origen_motor": "auto"}})
        with mock.patch.object(alta, "reemplazar_override") as guardar, \
                mock.patch.object(self.ar, "_sincronizar_modelos", return_value=True), \
                mock.patch.object(operaciones, "registrar_ajuste"):
            r2 = self.ar._accion_motor_restaurar({"modelo": "m3", "anterior": anterior,
                                                  "motor_anterior": "omlx", "motor_nuevo": "llamacpp"})
        self.assertTrue(r2["ok"], r2)
        self.assertEqual(guardar.call_args.args[1], anterior)

    def test_fallo_parcial_real_de_motor_deshace_el_override(self):
        """El efecto parcial declarado de `motor.cambiar` (override escrito, sincronización fallida) se deshace."""
        from gestor_modelos import util
        anterior = {"motor": "omlx", "motor_elegido": "omlx",
                    "motores": {"omlx": {"motor": "omlx"}, "llamacpp": {"motor": "llamacpp"}}}
        util.guardar_json(self.rutas.OVERRIDES, {"m5": anterior})
        catalogo = {"m5": {"nombre": "Modelo 5", "motor": "omlx", "motor_elegido": "omlx",
                           "motores": {"omlx": {}, "llamacpp": {}}}}
        entorno = EntornoFalso(self.ar, real=True, catalogo=catalogo,
                               registro_motores={"omlx": {}, "llamacpp": {}},
                               instalados={"llamacpp"}, overrides={"m5": anterior})
        _, plan = _plan_y_confirmacion(self.ar, entorno, "modelo_incompatible")
        with parches_motores.parchear(self.ar.motores, "registro", return_value={"omlx": {}, "llamacpp": {}}), \
                parches_motores.parchear(self.ar.motores, "instalado", return_value=True), \
                mock.patch.object(self.ar, "_sincronizar_modelos", side_effect=[False, True]):
            r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                           ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "paso", r)
        self.assertTrue(r["revertido"], r)
        self.assertEqual(_acciones(entorno), ["motor.cambiar", "motor.restaurar"])
        self.assertEqual(util.leer_json(self.rutas.OVERRIDES)["m5"]["motor_elegido"], "omlx")

    def test_descargas_reintentar_sin_efecto_es_revertido_true(self):
        """Un reintento que no llegó a tocar la fila no deja inversa: revertido=true, sin efectos."""
        from gestor_modelos import descargas
        ahora = 1_800_000_000.0
        fila = {"id": "abc77777", "estado": "fallo", "actualizado": ahora - 60, "mensaje": "fallo de red",
                "bytes_hechos": 1, "bytes_total": 10, "resumen": {"nombre": "X"}}
        entorno = EntornoFalso(self.ar, ahora=ahora, descargas=[fila], real=True)
        _, plan = _plan_y_confirmacion(self.ar, entorno, "descarga_fallida")
        with mock.patch.object(descargas, "cola", return_value=[]), \
                mock.patch.object(descargas, "_log"):
            r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                           ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "paso", r)
        self.assertTrue(r["revertido"], r)
        self.assertTrue(r["reversion"]["aplicada"], r)
        self.assertEqual(_acciones(entorno), ["descargas.reintentar"])
        self.assertEqual(fila["estado"], "fallo")

    def test_descargas_reintentar_parcial_real_se_deshace(self):
        """El fallo real después de marcar la fila (lanzar_trabajador) se deshace con la inversa real."""
        from gestor_modelos import descargas
        ahora = 1_800_000_000.0
        fila = {"id": "abc99999", "estado": "fallo", "actualizado": ahora - 60, "mensaje": "fallo de red",
                "bytes_hechos": 1, "bytes_total": 10, "resumen": {"nombre": "X"}}
        entorno = EntornoFalso(self.ar, ahora=ahora, descargas=[fila], real=True)
        _, plan = _plan_y_confirmacion(self.ar, entorno, "descarga_fallida")
        self.assertEqual(plan["deshace"][0]["accion"], "descargas.deshacer_reintento")

        def actualizar(tid, **campos):
            fila.update(campos)
            return fila

        with mock.patch.object(descargas, "cola", return_value=[fila]), \
                mock.patch.object(descargas, "_actualizar", side_effect=actualizar), \
                mock.patch.object(descargas, "lanzar_trabajador", side_effect=OSError("sin lanzador")), \
                mock.patch.object(descargas, "_log"):
            r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                           ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "paso", r)
        self.assertTrue(r["revertido"], r)
        self.assertEqual(_acciones(entorno), ["descargas.reintentar", "descargas.deshacer_reintento"])
        self.assertEqual(fila["estado"], "fallo")

    def test_mcode_bootstrap_parcial_se_deshace(self):
        """Si kickstart falla, bootstrap carga el agente y el segundo kickstart falla, la inversa lo descarga."""
        etiqueta = self.ar._mcode()
        plist = os.path.join(os.environ["GESTOR_PRUEBA"], "mcode-bootstrap.plist")
        with open(plist, "w", encoding="utf-8") as f:
            f.write("plist de prueba")
        entorno = EntornoFalso(self.ar, real=True, plists={etiqueta},
                               agentes={etiqueta: {"cargado": False, "estado": "no_cargado", "pid": None,
                                                   "ultimo_codigo": None, "runs": 0}})
        _, plan = _plan_y_confirmacion(self.ar, entorno, "mcode_parado")
        self.assertEqual(plan["deshace"][0]["accion"], "mcode.descargar")
        llamadas = []
        cargado = False

        def launchctl(*args):
            nonlocal cargado
            llamadas.append(args)
            if args[0] == "print":
                return mock.Mock(returncode=0 if cargado else 1,
                                 stdout="state = running\npid = 1\n" if cargado else "",
                                 stderr="")
            if args[0] == "bootstrap":
                cargado = True
                return mock.Mock(returncode=0, stderr="")
            if args[0] == "bootout":
                cargado = False
                return mock.Mock(returncode=0, stderr="")
            return mock.Mock(returncode=1, stderr="")

        with mock.patch.object(self.ar, "_launchctl", side_effect=launchctl), \
                mock.patch.object(self.ar, "_plist_agente", return_value=plist), \
                mock.patch.object(self.ar, "_mcode_en_uso", return_value=False):
            r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                           ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "paso", r)
        self.assertTrue(r["revertido"], r)
        self.assertTrue(r["reversion"]["aplicada"], r)
        self.assertEqual(_acciones(entorno), ["mcode.reiniciar", "mcode.descargar"])
        self.assertIn(("bootstrap", f"gui/{os.getuid()}", plist), llamadas)
        self.assertIn(("bootout", f"gui/{os.getuid()}/{etiqueta}"), llamadas)
        self.assertFalse(cargado)

    def test_mcode_cargado_antes_no_se_descarga_ni_se_para_si_esta_en_uso(self):
        """El caso crítico: mcode ya cargado y usado por workers; la inversa no hace bootout ni lo para."""
        llamadas = []

        def launchctl(*args):
            llamadas.append(args)
            if args[0] == "print":
                return mock.Mock(returncode=0, stdout="state = running\npid = 1\n", stderr="")
            return mock.Mock(returncode=0, stderr="")

        with mock.patch.object(self.ar, "_launchctl", side_effect=launchctl), \
                mock.patch.object(self.ar, "_mcode_en_uso", return_value=True), \
                mock.patch.object(self.ar, "_parar_mcode_servidor") as parar:
            r = self.ar._accion_mcode_parar({"etiqueta": self.ar._mcode(), "cargado_antes": True,
                                             "corriendo_antes": False})
        self.assertFalse(r["ok"], r)
        self.assertIn("en uso", r["detalle"])
        parar.assert_not_called()
        self.assertEqual([x[0] for x in llamadas], ["print"])
        # Y `descargar` ni siquiera consulta: un mcode cargado antes NUNCA se descarga.
        llamadas.clear()
        with mock.patch.object(self.ar, "_launchctl", side_effect=launchctl):
            r2 = self.ar._accion_mcode_descargar({"etiqueta": self.ar._mcode(), "cargado_antes": True})
        self.assertFalse(r2["ok"], r2)
        self.assertIn("NUNCA", r2["detalle"])
        self.assertEqual(llamadas, [])

    def test_servicio_bootstrap_inverso_descarga_el_agente(self):
        """El agente se descargó entre diagnóstico y ejecución: el bootstrap se deshace con bootout."""
        etiqueta = "org.ejemplo.modelo.m2"
        plist = os.path.join(os.environ["GESTOR_PRUEBA"], "servicio-bootstrap.plist")
        with open(plist, "w", encoding="utf-8") as f:
            f.write("plist de prueba")
        catalogo = {"m2": {"nombre": "Modelo 2", "motor": "omlx", "servicio": etiqueta, "puerto": 8812}}
        entorno = EntornoFalso(self.ar, real=True, catalogo=catalogo, plists={etiqueta},
                               agentes={etiqueta: {"cargado": True, "estado": "not running", "pid": None,
                                                   "ultimo_codigo": 1, "runs": 1}})
        _, plan = _plan_y_confirmacion(self.ar, entorno, "motor_caido")
        self.assertEqual(plan["deshace"][0]["accion"], "servicio.parar")
        llamadas = []
        cargado = False

        def launchctl(*args):
            nonlocal cargado
            llamadas.append(args)
            if args[0] == "print":
                return mock.Mock(returncode=0 if cargado else 1,
                                 stdout="state = running\npid = 1\n" if cargado else "",
                                 stderr="")
            if args[0] == "bootstrap":
                cargado = True
                return mock.Mock(returncode=0, stderr="")
            if args[0] == "bootout":
                cargado = False
                return mock.Mock(returncode=0, stderr="")
            return mock.Mock(returncode=1, stderr="")

        with mock.patch.object(self.ar, "_launchctl", side_effect=launchctl), \
                mock.patch.object(self.ar, "_plist_agente", return_value=plist), \
                mock.patch.object(self.ar, "_servicio_en_uso", return_value=False):
            r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                           ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "paso", r)
        self.assertTrue(r["revertido"], r)
        self.assertEqual(_acciones(entorno), ["servicio.reiniciar", "servicio.parar"])
        self.assertIn(("bootstrap", f"gui/{os.getuid()}", plist), llamadas)
        self.assertIn(("bootout", f"gui/{os.getuid()}/{etiqueta}"), llamadas)
        self.assertNotIn("kill", [x[0] for x in llamadas])
        self.assertFalse(cargado)

    def test_servicio_fallido_sin_efecto_no_ejecuta_la_inversa(self):
        """Sin bootstrap y con el estado intacto, el reinicio fallido no ejecuta `servicio.parar`."""
        etiqueta = "org.ejemplo.modelo.m3"
        catalogo = {"m3": {"nombre": "Modelo 3", "motor": "omlx", "servicio": etiqueta, "puerto": 8813}}
        entorno = EntornoFalso(self.ar, real=True, catalogo=catalogo, plists={etiqueta},
                               agentes={etiqueta: {"cargado": True, "estado": "not running", "pid": None,
                                                   "ultimo_codigo": 1, "runs": 1}})
        _, plan = _plan_y_confirmacion(self.ar, entorno, "motor_caido")
        llamadas = []

        def launchctl(*args):
            llamadas.append(args)
            if args[0] == "print":
                return mock.Mock(returncode=0, stdout="state = not running\n", stderr="")
            return mock.Mock(returncode=1, stderr="No such process")

        with mock.patch.object(self.ar, "_launchctl", side_effect=launchctl), \
                mock.patch.object(self.ar, "_plist_agente", return_value="/nonexistent/plist"), \
                mock.patch.object(self.ar, "_servicio_en_uso", return_value=False):
            r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                           ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "paso", r)
        self.assertTrue(r["revertido"], r)
        self.assertEqual(_acciones(entorno), ["servicio.reiniciar"], r)
        self.assertNotIn("kill", [x[0] for x in llamadas])
        self.assertNotIn("bootout", [x[0] for x in llamadas])

    def test_restaurar_motor_no_pisa_un_contexto_posterior(self):
        from gestor_modelos import alta, util
        anterior = {"motor": "omlx", "motor_elegido": "omlx",
                    "motores": {"omlx": {"motor": "omlx"}, "llamacpp": {"motor": "llamacpp"}}}
        util.guardar_json(self.rutas.OVERRIDES,
                          {"m6": {**anterior, "motor_elegido": "llamacpp", "contexto": 8192}})
        with mock.patch.object(alta, "reemplazar_override") as guardar, \
                mock.patch.object(self.ar, "_sincronizar_modelos") as sincronizar:
            r = self.ar._accion_motor_restaurar({"modelo": "m6", "anterior": anterior,
                                                 "motor_anterior": "omlx", "motor_nuevo": "llamacpp"})
        self.assertFalse(r["ok"], r)
        self.assertIn("cambió después", r["detalle"])
        guardar.assert_not_called()
        sincronizar.assert_not_called()
        vigente = util.leer_json(self.rutas.OVERRIDES)["m6"]
        self.assertEqual(vigente["contexto"], 8192)
        self.assertEqual(vigente["motor_elegido"], "llamacpp")

    def test_restaurar_motor_no_pisa_un_cambio_posterior(self):
        from gestor_modelos import alta, util
        anterior = {"motor": "omlx", "motor_elegido": "omlx",
                    "motores": {"omlx": {"motor": "omlx"}, "llamacpp": {"motor": "llamacpp"}}}
        util.guardar_json(self.rutas.OVERRIDES, {"m4": {**anterior, "motor_elegido": "omlx"}})
        with mock.patch.object(alta, "reemplazar_override") as guardar, \
                mock.patch.object(self.ar, "_sincronizar_modelos") as sincronizar:
            r = self.ar._accion_motor_restaurar({"modelo": "m4", "anterior": anterior,
                                                 "motor_anterior": "omlx", "motor_nuevo": "llamacpp"})
        self.assertFalse(r["ok"], r)
        self.assertIn("cambio posterior", r["detalle"])
        guardar.assert_not_called()
        sincronizar.assert_not_called()

    def test_fallo_en_cada_paso_solo_invierte_lo_ejecutado(self):
        """Fallo inyectado en el paso de cada reparación: solo se invierte lo completado o parcial."""
        for codigo, fabrica, limpiar in self._escenarios():
            with self.subTest(fallo=codigo):
                entorno = fabrica()
                try:
                    inst, plan = _plan_y_confirmacion(self.ar, entorno, codigo)
                    accion = plan["pasos"][0]["accion"]
                    entorno.fallos = {accion}
                    if accion in ACCIONES_CON_EFECTO_PARCIAL:
                        entorno.parciales = {accion}
                    r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan),
                                                   entorno=entorno, ejecutor=entorno.ejecutar)
                    self.assertEqual(r["estado"], "error", f"{codigo}: {r}")
                    self.assertEqual(r["error"]["codigo"], "paso", f"{codigo}: {r}")
                    self.assertTrue(r["revertido"], f"{codigo}: {r}")
                    esperado = [accion]
                    if accion in ACCIONES_CON_EFECTO_PARCIAL:
                        esperado.append(plan["deshace"][0]["accion"])
                    self.assertEqual(_acciones(entorno), esperado, f"{codigo}: {r}")
                    if accion == "motor.cambiar":
                        self.assertEqual(entorno.overrides()["m2"]["motor_elegido"], "omlx")
                    elif accion == "descargas.destrabar":
                        self.assertEqual(entorno.descargas_lista[0]["estado"], "pausada")
                    elif accion == "descargas.reintentar":
                        self.assertEqual(entorno.descargas_lista[0]["estado"], "fallo")
                    elif accion == "servicio.reiniciar":
                        etiqueta = plan["pasos"][0]["datos"]["etiqueta"]
                        self.assertEqual(entorno.agentes[etiqueta]["estado"], "not running")
                    elif accion == "mcode.reiniciar":
                        self.assertEqual(entorno.agentes[self.ar._mcode()]["estado"], "not running")
                    else:
                        detectados = {i["codigo"] for i in self.ar.diagnosticar(entorno=entorno)["diagnosticos"]}
                        self.assertIn(codigo, detectados, f"{codigo}: el fallo atómico cambió el estado")
                finally:
                    limpiar()

    def test_reversion_multi_paso_en_orden_inverso(self):
        ejecutadas = []

        def ejecutor(accion, datos):
            ejecutadas.append(accion)
            return {"ok": True}

        pasos = [{"accion": "a1", "datos": {}}, {"accion": "a2", "datos": {}},
                 {"accion": "a3", "datos": {}}]
        deshace = [{"accion": "cache.restaurar", "datos": {}, "resumen": ""},
                   {"accion": "permisos.restaurar", "datos": {}, "resumen": ""},
                   {"accion": "haru.parar", "datos": {}, "resumen": ""}]
        # Fallo atómico en el segundo: solo la inversa del primero.
        ok, hechos = self.ar._revertir(
            pasos, deshace,
            [{"accion": "a1", "ok": True, "datos": {}},
             {"accion": "a2", "ok": False, "datos": {}, "efecto_parcial": False}],
            ejecutor)
        self.assertTrue(ok)
        self.assertEqual(ejecutadas, ["cache.restaurar"])
        self.assertEqual([h["accion"] for h in hechos], ["cache.restaurar"])
        # Fallo parcial en el tercero: las tres inversas, de la última a la primera.
        ejecutadas.clear()
        ok, hechos = self.ar._revertir(
            pasos, deshace,
            [{"accion": "a1", "ok": True, "datos": {}},
             {"accion": "a2", "ok": True, "datos": {}},
             {"accion": "a3", "ok": False, "datos": {}, "efecto_parcial": True}],
            ejecutor)
        self.assertTrue(ok)
        self.assertEqual(ejecutadas, ["haru.parar", "permisos.restaurar", "cache.restaurar"])
        # Fallo atómico en el primero: ninguna inversa.
        ejecutadas.clear()
        ok, hechos = self.ar._revertir(
            pasos, deshace,
            [{"accion": "a1", "ok": False, "datos": {}, "efecto_parcial": False}],
            ejecutor)
        self.assertTrue(ok)
        self.assertEqual(ejecutadas, [])
        self.assertEqual(hechos, [])
        # El registro de deshacer completo también va en orden inverso.
        undo = self.ar._undo_completo(
            pasos, deshace,
            [{"accion": "a1", "ok": True, "datos": {}},
             {"accion": "a2", "ok": True, "datos": {}},
             {"accion": "a3", "ok": True, "datos": {}}])
        self.assertEqual([p["accion"] for p in undo], ["haru.parar", "permisos.restaurar", "cache.restaurar"])

    def test_paso_fallido_sin_declarar_efecto_no_ejecuta_su_inversa(self):
        """Un `mcode.reiniciar` fallido sin efecto no ejecuta `mcode.parar`."""
        ejecutadas = []

        def ejecutor(accion, datos):
            ejecutadas.append(accion)
            if accion == "mcode.reiniciar":
                return {"ok": False, "detalle": "launchd rechazó el reinicio"}
            return {"ok": True}

        pasos = [{"accion": "mcode.reiniciar", "datos": {"etiqueta": self.ar._mcode()}}]
        deshace = [{"accion": "mcode.parar", "datos": {"etiqueta": self.ar._mcode()}, "resumen": ""}]
        with self.assertRaises(self.ar._Fallo) as capturado:
            self.ar._ejecutar(pasos, ejecutor)
        hechos = capturado.exception.hechos
        self.assertFalse(hechos[-1]["efecto_parcial"])
        revertido, deshechos = self.ar._revertir(pasos, deshace, hechos, ejecutor)
        self.assertTrue(revertido)
        self.assertEqual(deshechos, [])
        self.assertEqual(ejecutadas, ["mcode.reiniciar"])

    def test_paso_fallido_que_declara_efecto_ejecuta_su_inversa(self):
        """La declaración explícita sí revierte: el paso fallido dejó su efecto."""
        ejecutadas = []

        def ejecutor(accion, datos):
            ejecutadas.append(accion)
            if accion == "mcode.reiniciar":
                return {"ok": False, "detalle": "launchd rechazó el reinicio",
                        "datos": {"efecto_parcial": True}}
            return {"ok": True}

        pasos = [{"accion": "mcode.reiniciar", "datos": {"etiqueta": self.ar._mcode()}}]
        deshace = [{"accion": "mcode.parar", "datos": {"etiqueta": self.ar._mcode()}, "resumen": ""}]
        with self.assertRaises(self.ar._Fallo) as capturado:
            self.ar._ejecutar(pasos, ejecutor)
        hechos = capturado.exception.hechos
        self.assertTrue(hechos[-1]["efecto_parcial"])
        revertido, deshechos = self.ar._revertir(pasos, deshace, hechos, ejecutor)
        self.assertTrue(revertido)
        self.assertEqual([h["accion"] for h in deshechos], ["mcode.parar"])
        self.assertEqual(ejecutadas, ["mcode.reiniciar", "mcode.parar"])

    def test_reinicio_real_sin_cambio_no_declara_efecto_parcial(self):
        """La acción real solo declara efecto si el intento cambió el estado del agente."""
        llamadas = []

        def launchctl(*args):
            llamadas.append(args)
            if args[0] == "print":
                return mock.Mock(returncode=0, stdout="state = not running\n", stderr="")
            return mock.Mock(returncode=1, stderr="launchd rechazó el reinicio")

        with mock.patch.object(self.ar, "_launchctl", side_effect=launchctl), \
                mock.patch.object(self.ar, "_plist_agente", return_value="/nonexistent/plist"):
            r = self.ar._accion_mcode_reiniciar({"etiqueta": self.ar._mcode()})
        self.assertFalse(r["ok"], r)
        self.assertFalse(r["datos"]["efecto_parcial"], r)
        self.assertEqual([x[0] for x in llamadas], ["print", "kickstart", "print"])

    def test_plan_alterado_se_rechaza(self):
        from gestor_modelos import planes
        entorno, _ = self._entorno_descarga()
        _, plan = _plan_y_confirmacion(self.ar, entorno, "descarga_fallida")
        rec = planes.cargar(plan["plan_id"])
        ruta = os.path.join(planes.directorio(), f"{plan['plan_id']}.json")
        alterado = json.loads(json.dumps(rec, ensure_ascii=False))
        alterado["plan"]["pasos"][0]["datos"]["id"] = "otro12345"
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump(alterado, f, ensure_ascii=False)
        r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                       ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "obsoleto", r)
        self.assertEqual(entorno.ejecutadas, [])
        # Con la huella recalculada, la confirmación del plan original ya no coincide.
        alterado["huella"] = planes.huella(alterado["plan"])
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump(alterado, f, ensure_ascii=False)
        r2 = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                        ejecutor=entorno.ejecutar)
        self.assertEqual(r2["error"]["codigo"], "confirmacion", r2)
        self.assertEqual(entorno.ejecutadas, [])

    def test_firma_obligatoria_rechaza_sin_firma_invalida_caducada_y_reuso(self):
        entorno, fila = self._entorno_descarga()
        _, plan = _plan_y_confirmacion(self.ar, entorno, "descarga_fallida")
        # Sin firma, con clave registrada.
        sin_firma = {"version_contrato": 1, "confirmacion": {"confirmado": True, "huella": plan["huella"]}}
        r = self.ar.aplicar_reparacion(plan["plan_id"], sin_firma, entorno=entorno,
                                       ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "firma", r)
        self.assertEqual(entorno.ejecutadas, [])
        # Firma inválida.
        conf = self._confirmacion_huella(plan["huella"])
        conf["confirmacion"]["firma"]["valor"] = "AAAA"
        r = self.ar.aplicar_reparacion(plan["plan_id"], conf, entorno=entorno, ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "firma", r)
        self.assertEqual(entorno.ejecutadas, [])
        # Firma caducada (hace 30 min; el margen es de 10).
        vieja = (self._firmas._ahora() - datetime.timedelta(minutes=30)).strftime("%Y-%m-%dT%H:%M:%SZ")
        r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion_huella(plan["huella"], fecha=vieja),
                                       entorno=entorno, ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "firma", r)
        self.assertEqual(entorno.ejecutadas, [])
        # Firma válida: se aplica y el nonce queda consumido.
        conf = self._confirmacion_huella(plan["huella"])
        nonce = conf["confirmacion"]["firma"]["nonce"]
        r = self.ar.aplicar_reparacion(plan["plan_id"], conf, entorno=entorno, ejecutor=entorno.ejecutar)
        self.assertEqual(r["estado"], "aplicado", r)
        # Un plan nuevo con el MISMO nonce se rechaza.
        fila.update(estado="fallo", actualizado=1_800_000_000.0 - 60)
        _, plan2 = _plan_y_confirmacion(self.ar, entorno, "descarga_fallida")
        r2 = self.ar.aplicar_reparacion(plan2["plan_id"], self._confirmacion_huella(plan2["huella"], nonce=nonce),
                                        entorno=entorno, ejecutor=entorno.ejecutar)
        self.assertEqual(r2["error"]["codigo"], "firma", r2)
        self.assertIn("ya se usó", r2["error"]["mensaje"])

    def test_haru_no_arranca_deja_la_referencia_intacta(self):
        from gestor_modelos import haru_servicio
        carpeta = os.path.join(self.rutas.GENERACIONES, ".haru")
        os.makedirs(carpeta, mode=0o700, exist_ok=True)
        self.addCleanup(shutil.rmtree, carpeta, True)
        referencia = os.path.join(carpeta, "referencia.wav")
        original = b"RIFF-voz-original"
        with open(referencia, "wb") as f:
            f.write(original)

        def iniciar_que_borra(datos):
            os.unlink(referencia)          # lo que hace `haru_servicio.parar` en sus fallos de arranque
            return {"estado": "parado", "error": {"codigo": "arranque"}}

        with mock.patch.object(haru_servicio, "iniciar", side_effect=iniciar_que_borra):
            r = self.ar._accion_haru_iniciar({"referencia": referencia, "consentimiento": "propia"})
        self.assertFalse(r["ok"], r)
        self.assertTrue(os.path.isfile(referencia), "la referencia se perdió")
        with open(referencia, "rb") as f:
            self.assertEqual(f.read(), original)
        papelera = self.ar._haru_papelera()
        copias = [os.path.join(papelera, n) for n in os.listdir(papelera)]
        self.assertEqual(len(copias), 1)
        archivos = os.listdir(copias[0])
        self.assertIn("referencia.wav", archivos)
        respaldo = os.path.join(copias[0], "referencia.wav")
        self.assertEqual(os.stat(respaldo).st_mode & 0o777, 0o600)
        self.assertFalse([n for n in os.listdir(carpeta) if n.startswith("reparacion-") and os.path.isfile(
            os.path.join(carpeta, n))])

    def test_haru_reversion_restaura_la_referencia_y_conserva_la_copia(self):
        from gestor_modelos import haru_servicio
        carpeta = os.path.join(self.rutas.GENERACIONES, ".haru")
        os.makedirs(carpeta, mode=0o700, exist_ok=True)
        self.addCleanup(shutil.rmtree, carpeta, True)
        referencia = os.path.join(carpeta, "referencia.wav")
        original = b"RIFF-voz-original"
        with open(referencia, "wb") as f:
            f.write(original)
        with mock.patch.object(haru_servicio, "iniciar", return_value={"estado": "activo"}) as iniciar:
            r = self.ar._accion_haru_iniciar({"referencia": referencia, "consentimiento": "propia"})
        self.assertTrue(r["ok"], r)
        pasada = iniciar.call_args.args[0]["referencia"]
        self.assertNotEqual(os.path.realpath(pasada), os.path.realpath(referencia))
        self.assertFalse(os.path.exists(pasada), "la copia temporal se queda como residuo")
        respaldo = r["datos"]["respaldo"]
        self.assertTrue(self.ar._dentro(respaldo, self.ar._haru_papelera()))
        self.assertTrue(os.path.isfile(respaldo))

        def parar_que_borra():
            for nombre in os.listdir(carpeta):
                if nombre.startswith("referencia"):
                    os.unlink(os.path.join(carpeta, nombre))

        with mock.patch.object(haru_servicio, "parar", side_effect=parar_que_borra):
            u = self.ar._accion_haru_parar({"respaldo": respaldo})
        self.assertTrue(u["ok"], u)
        self.assertTrue(os.path.isfile(referencia), "la reversión no restauró la referencia")
        with open(referencia, "rb") as f:
            self.assertEqual(f.read(), original)
        self.assertTrue(os.path.isfile(respaldo), "la copia fechada se borró")
        self.assertEqual(os.stat(respaldo).st_mode & 0o777, 0o600)

    def test_deshacer_no_se_repite_y_caduca(self):
        entorno, _ = self._entorno_descarga()
        _, plan = _plan_y_confirmacion(self.ar, entorno, "descarga_fallida")
        r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                       ejecutor=entorno.ejecutar)
        self.assertEqual(r["estado"], "aplicado", r)
        sin_firmar = self.ar.deshacer_reparacion(r["aplicacion_id"], {"version_contrato": 1, "deshacer": True},
                                                 entorno=entorno, ejecutor=entorno.ejecutar)
        self.assertEqual((sin_firmar["error"]["codigo"], sin_firmar["huella"], sin_firmar["pasos"]),
                         ("confirmacion", r["deshacer"]["huella"], r["deshacer"]["pasos"]),
                         "pedirlo sin confirmar enseña qué hay que confirmar")
        undo = self._confirmacion_huella(r["deshacer"]["huella"])
        u1 = self.ar.deshacer_reparacion(r["aplicacion_id"], {"version_contrato": 1, "deshacer": True,
                                                              "confirmacion": undo["confirmacion"]},
                                         entorno=entorno, ejecutor=entorno.ejecutar)
        self.assertEqual(u1["estado"], "deshecho", u1)
        antes = len(entorno.ejecutadas)
        u2 = self.ar.deshacer_reparacion(r["aplicacion_id"], {"version_contrato": 1, "deshacer": True,
                                                              "confirmacion": undo["confirmacion"]},
                                         entorno=entorno, ejecutor=entorno.ejecutar)
        self.assertEqual(u2["error"]["codigo"], "aplicacion", u2)
        self.assertEqual(len(entorno.ejecutadas), antes)
        # Caducidad del registro: uno con `expira_en` pasado no se ejecuta.
        entorno2, _ = self._entorno_descarga()
        _, plan2 = _plan_y_confirmacion(self.ar, entorno2, "descarga_fallida")
        r2 = self.ar.aplicar_reparacion(plan2["plan_id"], self._confirmacion(plan2), entorno=entorno2,
                                        ejecutor=entorno2.ejecutar)
        self.assertEqual(r2["estado"], "aplicado", r2)
        ruta = os.path.join(self.rutas.ESTADO, "asistente", "reparaciones", f"{r2['aplicacion_id']}.json")
        with open(ruta, encoding="utf-8") as f:
            registro = json.load(f)
        registro["expira_en"] = "2000-01-01T00:00:00Z"
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump(registro, f, ensure_ascii=False)
        antes2 = len(entorno2.ejecutadas)
        u3 = self.ar.deshacer_reparacion(
            r2["aplicacion_id"],
            {"version_contrato": 1, "deshacer": True,
            "confirmacion": self._confirmacion_huella(r2["deshacer"]["huella"])["confirmacion"]},
            entorno=entorno2, ejecutor=entorno2.ejecutar)
        self.assertEqual(u3["error"]["codigo"], "aplicacion", u3)
        self.assertIn("caducó", u3["error"]["mensaje"])
        self.assertEqual(len(entorno2.ejecutadas), antes2)

    def test_haru_iniciar_fallido_no_invoca_haru_parar(self):
        """El paso real falla y la reversión NO ejecuta `haru.parar`."""
        from gestor_modelos import haru_servicio
        carpeta = os.path.join(self.rutas.GENERACIONES, ".haru")
        os.makedirs(carpeta, mode=0o700, exist_ok=True)
        self.addCleanup(shutil.rmtree, carpeta, True)
        referencia = os.path.join(carpeta, "referencia.wav")
        original = b"RIFF-voz-original"
        with open(referencia, "wb") as f:
            f.write(original)
        entorno = EntornoFalso(self.ar, real=True, instalados={"haru-mlx"},
                               registros={"haru-servicio.json": {"pid": 999, "inicio": 1, "puerto": 8741,
                                                                 "modelo": "higurashi-ai/Haru-4B",
                                                                 "consentimiento": "propia"}})
        _, plan = _plan_y_confirmacion(self.ar, entorno, "haru_caido")

        def iniciar_falla(datos):
            os.unlink(referencia)          # lo que hace `haru_servicio.parar` en sus fallos de arranque
            return {"estado": "parado", "error": {"codigo": "arranque"}}

        with mock.patch.object(haru_servicio, "iniciar", side_effect=iniciar_falla), \
                mock.patch.object(haru_servicio, "parar") as parar:
            r = self.ar.aplicar_reparacion(plan["plan_id"], self._confirmacion(plan), entorno=entorno,
                                           ejecutor=entorno.ejecutar)
        self.assertEqual(r["error"]["codigo"], "paso", r)
        self.assertTrue(r["revertido"], r)
        self.assertEqual(_acciones(entorno), ["haru.iniciar"])
        parar.assert_not_called()
        self.assertTrue(os.path.isfile(referencia), "la reversión perdió la referencia")
        with open(referencia, "rb") as f:
            self.assertEqual(f.read(), original)
        copias = [os.path.join(self.ar._haru_papelera(), n) for n in os.listdir(self.ar._haru_papelera())]
        self.assertTrue(copias and os.path.isfile(os.path.join(copias[0], "referencia.wav")))

    def test_diagnosticos_de_permisos_tienen_ids_unicos_por_ruta(self):
        os.chmod(self.rutas.ESTADO, 0o755)
        ruta = self.rutas.estado("descargas.json")
        with open(ruta, "w", encoding="utf-8") as f:
            f.write("[]")
        os.chmod(ruta, 0o644)
        entorno = EntornoFalso(self.ar, real=True)
        instancias = [i for i in self.ar.diagnosticar(entorno=entorno)["diagnosticos"]
                      if i["codigo"] == "permisos"]
        self.assertGreaterEqual(len(instancias), 2)
        self.assertEqual(len(instancias), len({i["id"] for i in instancias}))
        rutas = {i["datos"]["ruta"] for i in instancias}
        self.assertIn(self.rutas.ESTADO, rutas)
        self.assertIn(ruta, rutas)

    def test_firma_declarada(self):
        from gestor_modelos import firmas
        self.assertIn(self.ar.ACCION_FIRMA, firmas.ACCIONES)


if __name__ == "__main__":
    unittest.main()
