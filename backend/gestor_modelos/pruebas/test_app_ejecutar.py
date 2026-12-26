"""`plan ejecutar`/S...: ejecutar un plan confirmado y cableado de las órdenes nuevas de las órdenes de
la app.

Seams bajo prueba (contrato JSON): `ejecutar_plan.preparar/ejecutar/estado/cancelar/accion_ajuste`,
`app_api.despachar` y `main()` de `modelos-control` analizado con dobles. Planes y trabajos reales,
pero bajo `GESTOR_PRUEBA` (aislados); cola, worker, revalidación y órdenes de ajuste son dobles.
Nunca se llaman sincronizar, modelo-sincronizar, contexto, motor, razonamiento, imponer ni activar.

La ruta del CLI se resuelve desde el checkout de esta biblioteca: la puerta del CLI y la tabla
`OrdenBackend.swift` son dos artefactos que ya se desincronizaron una vez, así que la prueba de
contrato recorre la tabla de la app y comprueba cada verbo contra las dos puertas reales del CLI.
"""

from __future__ import annotations

import contextlib
import hashlib
import importlib.abc
import importlib.machinery
import io
import itertools
import json
import os
import re
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import borrado_temporales, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno   # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
CONTROL = entorno.binario_repositorio("modelos-control")
FORMAS_CONVERSION_MCODE = frozenset({
    ("--conversion", "formatos"),
    ("--conversion", "planificar"),
    ("--conversion", "ejecutar"),
    ("--conversion", "estado", "<v>"),
    ("--conversion", "cancelar", "<v>"),
})
CLAVES = {
    "version_contrato",
    "plan_id",
    "job_id",
    "estado",
    "paso",
    "archivos",
    "efectos",
    "propagacion",
    "cancelable",
    "rollback",
    "error",
}
CLAVES_PROP = {"automatizacion", "estado", "destinos", "iniciada_por_app"}
PLAN = {
    "version_contrato": 1,
    "estado": "listo",
    "red": {
        "usa": True,
        "proveedores": ["hf"],
        "peticiones_estimadas": 4,
        "coste_conocido": None,
    },
    "lee_llavero": True,
    "entrada": {"origen": "hf", "valor": "org/modelo-prueba"},
    "referencia": {
        "hf": {"repo": "org/modelo-prueba", "revision": "a" * 40},
        "civitai": None,
    },
    "archivos": [
        {
            "id": "f1",
            "nombre": "modelo.gguf",
            "ruta": "modelo.gguf",
            "bytes": 128,
            "sha256": "b" * 64,
        }
    ],
    "destino": {
        "ruta": f"{rutas.NVME}/huggingface/hub",
        "volumen_montado": True,
        "bytes_necesarios": 128,
        "bytes_disponibles": 1000,
    },
    "motor": {"id": "llamacpp", "version": None, "instalado": True},
    "pasos": [
        {"id": "descargar"},
        {"id": "verificar"},
        {"id": "probar"},
        {"id": "alta"},
    ],
    "requiere_confirmacion": True,
}


def exigir_aislado():
    """Fail-closed: una prueba sin GESTOR_PRUEBA no puede escribir planes ni trabajos reales."""
    from gestor_modelos import rutas

    if not rutas.aislado():
        raise AssertionError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        sandbox = borrado_temporales.sandbox_fresca(self, "gestor-b8-", rutas.NVME_PRUEBAS)
        biblioteca = os.path.join(sandbox, "nvme")   # la biblioteca existe con o sin el volumen del usuario
        os.makedirs(biblioteca)
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_app_ejecutar",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env=entorno.entorno_aislado(sandbox=sandbox, GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"),
        )
        self.assertEqual(r.returncode, 0, r.stdout[-2500:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class ColaDoble:
    """Cola de descargas existente, con un id fijo para probar que se reutiliza."""

    def __init__(self, estado="en cola", jid="cola1234"):
        self.t = {
            "id": jid,
            "entrada": {},
            "resumen": {},
            "estado": estado,
            "mensaje": estado,
            "bytes_total": 128,
            "bytes_hechos": 0,
            "creado": 1.0,
            "actualizado": 1.0,
        }
        self.encolados, self.lanzados, self.cancelados = [], [], []

    def encolar(self, entrada, resumen=None):
        self.encolados.append((entrada, resumen))
        return dict(self.t)

    def cola(self):
        return [dict(self.t)]

    def lanzar_trabajador(self):
        self.lanzados.append(True)

    def cancelar(self, tid):
        self.cancelados.append(tid)
        self.t["estado"] = "cancelado"
        return "Descarga cancelada"


class RelojDoble:
    @staticmethod
    def inicio(pid):
        return 1700000000


def confirmado(contenido=None):
    """La confirmación explícita ligada a la huella del plan, que `plan ejecutar` exige
    siempre."""
    from gestor_modelos import planes

    return {"confirmacion": {"confirmado": True, "huella": planes.huella(contenido or PLAN)}}


def guardar_plan(id_opaco="plan-prueba", ahora=None, contenido=None):
    from gestor_modelos import planes

    return planes.guardar(contenido or PLAN, ahora=ahora, id_opaco=id_opaco)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestB8Ejecutar(unittest.TestCase):
    def setUp(self):
        _firma_clave.sin_firma(self)
        from gestor_modelos import ejecutar_plan, rutas

        exigir_aislado()
        self._estado = rutas.ESTADO
        rutas.ESTADO = borrado_temporales.sandbox_fresca(self, "gestor-b8-caso-", rutas.NVME_PRUEBAS)
        self.addCleanup(setattr, rutas, "ESTADO", self._estado)
        self.mod = ejecutar_plan
        self.rec = guardar_plan()
        self.pid = os.getpid()

    def test_preparar_revalida_sin_consumir_ni_encolar(self):
        cola, vistas = ColaDoble(), []

        def revalidar(plan):
            vistas.append(plan)
            return True, None

        sal = self.mod.preparar("plan-prueba", revalidar=revalidar)
        self.assertEqual(sal["estado"], "preparado")
        self.assertTrue(sal["requiere_confirmacion"])
        self.assertEqual(sal["propagacion"]["estado"], "desconocido")
        self.assertEqual(len(vistas), 1)
        self.assertFalse(self.mod.planes.cargar("plan-prueba")["consumido"])
        self.assertEqual(len(cola.encolados), 0)

    def test_ejecutar_consume_y_reutiliza_el_id_de_la_cola(self):
        from gestor_modelos import planes, trabajos

        cola, revalidadas = ColaDoble(), []

        def revalidar(plan):
            revalidadas.append(plan)
            return True, None

        sal = self.mod.ejecutar(
            "plan-prueba",
            datos=confirmado(),
            descargas_mod=cola,
            revalidar=revalidar,
            pid=self.pid,
            procesos=RelojDoble(),
        )
        self.assertEqual(sal["job_id"], "cola1234")
        self.assertEqual(sal["estado"], "aceptado")
        self.assertEqual(sal["propagacion"]["estado"], "desconocido")
        self.assertEqual(len(revalidadas), 1)  # `plan ejecutar` revalida antes de
                                               # consumir y encolar
        self.assertEqual(cola.lanzados, [True])
        self.assertEqual(len(cola.encolados), 1)
        self.assertTrue(planes.cargar("plan-prueba")["consumido"])
        t = trabajos.leer("cola1234")
        self.assertEqual(t["tipo"], "ejecutar_plan")
        self.assertEqual(t["pid"], self.pid)
        self.assertEqual(t["inicio"], 1700000000)
        self.assertIn("creado", t)
        self.assertEqual(sal["error"], None)
        self.assertTrue(set(CLAVES) <= set(sal))

    def test_plan_invalido_no_encola_ni_lanza(self):
        cola = ColaDoble()
        sal = self.mod.ejecutar(
            "plan-inexistente", descargas_mod=cola, pid=self.pid, procesos=RelojDoble()
        )
        self.assertEqual(sal["error"]["codigo"], "plan")
        self.assertEqual(cola.encolados, [])
        self.assertEqual(cola.lanzados, [])
        sal = self.mod.ejecutar(
            "plan-prueba",
            datos=confirmado(),
            descargas_mod=cola,
            pid=self.pid,
            revalidar=lambda p: (False, "el motor cambió"),
            procesos=RelojDoble(),
        )
        self.assertEqual(sal["error"]["codigo"], "revalidacion")
        self.assertEqual(cola.encolados, [])
        self.assertFalse(self.mod.planes.cargar("plan-prueba")["consumido"])

    def test_sin_confirmacion_nunca_se_ejecuta(self):
        """Sin datos (o sin «confirmacion») ya no se da por confirmado."""
        cola = ColaDoble()
        for datos in (None, {}, {"confirmacion": None}, {"confirmacion": {"confirmado": True}}):
            sal = self.mod.ejecutar("plan-prueba", datos=datos, descargas_mod=cola, pid=self.pid,
                                    procesos=RelojDoble())
            self.assertEqual(sal["error"]["codigo"], "confirmacion", datos)
        self.assertEqual((cola.encolados, cola.lanzados), ([], []))
        self.assertFalse(self.mod.planes.cargar("plan-prueba")["consumido"])

    def test_revalidacion_de_civitai_no_exige_revision_de_hf(self):
        """`planificar` emite hf {repo: null, revision: null} en los planes de
        Civitai."""
        civitai = {"referencia": {"hf": {"repo": None, "revision": None},
                                  "civitai": {"modelo_id": "58390", "version_id": "62833"}}}
        self.assertEqual(self.mod._revalidar_real(civitai), (True, None))
        hf_mala = {"referencia": {"hf": {"repo": "a/b", "revision": "main"}}}
        self.assertFalse(self.mod._revalidar_real(hf_mala)[0])

    def test_formas_del_cli(self):
        """`plan ejecutar <id>` prepara; con --json ejecuta con la confirmación que llega por stdin."""
        import io
        from unittest import mock
        from gestor_modelos import app_api

        with mock.patch.object(self.mod, "preparar", return_value={"p": 1}) as prep, \
                mock.patch.object(self.mod, "ejecutar", return_value={"e": 1}) as ejec:
            self.assertEqual(app_api._despachar_b8(["plan", "ejecutar", "plan-prueba"]), {"p": 1})
            self.assertEqual(app_api._despachar_b8(["ejecutar-plan", "plan-prueba"]), {"p": 1})
            conf = {"confirmacion": {"confirmado": True, "huella": "a" * 64}}
            app_api._despachar_b8(["plan", "ejecutar", "plan-prueba", "--json"], io.StringIO(json.dumps(conf)))
            app_api._despachar_b8(["ejecutar-plan", "plan-prueba", "--json"], io.StringIO(""))
        self.assertEqual([c.args for c in prep.call_args_list], [("plan-prueba",), ("plan-prueba",)])
        self.assertEqual([c.kwargs["datos"] for c in ejec.call_args_list], [conf, None])

    def test_confirmacion_debe_ser_explicita_y_ligada_a_la_huella(self):
        from gestor_modelos import planes

        cola = ColaDoble()
        hv = planes.huella(PLAN)
        sal = self.mod.ejecutar(
            "plan-prueba",
            datos={"confirmacion": {"confirmado": False, "huella": hv}},
            descargas_mod=cola,
            pid=self.pid,
            procesos=RelojDoble(),
        )
        self.assertEqual(sal["error"]["codigo"], "confirmacion")
        self.assertEqual(cola.encolados, [])
        sal = self.mod.ejecutar(
            "plan-prueba",
            datos={"confirmacion": {"confirmado": True, "huella": "0" * 64}},
            descargas_mod=cola,
            pid=self.pid,
            procesos=RelojDoble(),
        )
        self.assertEqual(sal["error"]["codigo"], "confirmacion")
        sal = self.mod.ejecutar(
            "plan-prueba",
            datos={"confirmacion": {"confirmado": True, "huella": hv}},
            descargas_mod=cola,
            pid=self.pid,
            procesos=RelojDoble(),
        )
        self.assertEqual(sal["job_id"], "cola1234")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestB8EstadoCancelacion(unittest.TestCase):
    def setUp(self):
        _firma_clave.sin_firma(self)
        from gestor_modelos import ejecutar_plan, rutas

        exigir_aislado()
        self._estado = rutas.ESTADO
        rutas.ESTADO = borrado_temporales.sandbox_fresca(self, "gestor-b8-est-", rutas.NVME_PRUEBAS)
        self.addCleanup(setattr, rutas, "ESTADO", self._estado)
        self.mod = ejecutar_plan
        self.pid = os.getpid()
        guardar_plan()

    def _lanzar(self, cola=None):
        cola = cola or ColaDoble()
        sal = self.mod.ejecutar(
            "plan-prueba",
            datos=confirmado(),
            descargas_mod=cola,
            pid=self.pid,
            procesos=RelojDoble(),
            revalidar=lambda p: (True, None),
        )
        self.assertEqual(sal["job_id"], "cola1234")
        return cola

    def test_estado_sigue_la_cola_y_no_promete_propagacion_sin_senal(self):
        from gestor_modelos import planes

        cola = self._lanzar()
        sal = self.mod.estado("cola1234", descargas_mod=cola, planes_mod=planes)
        self.assertEqual(sal["estado"], "aceptado")
        cola.t.update(estado="descargando", mensaje="descargando", bytes_hechos=32)
        sal = self.mod.estado("cola1234", descargas_mod=cola, planes_mod=planes)
        self.assertEqual(sal["estado"], "descargando")
        self.assertEqual(sal["paso"], "descargando")
        self.assertEqual(sal["propagacion"]["estado"], "desconocido")
        self.assertEqual(sal["propagacion"]["destinos"], ["harnesses locales"])
        self.assertIn(
            "ai.gestor-modelos-app.modelos-autodetectar", sal["propagacion"]["automatizacion"]
        )
        cola.t.update(estado="hecho", mensaje="hecho")
        sal = self.mod.estado("cola1234", descargas_mod=cola, planes_mod=planes)
        self.assertEqual(sal["estado"], "completado")
        self.assertEqual(sal["propagacion"]["estado"], "desconocido")
        self.assertIsNone(self.mod.estado("no-existe", descargas_mod=cola))

    def test_cancelacion_segura_solo_antes_de_alta_y_propagacion(self):
        cola = self._lanzar()
        cola.t.update(estado="descargando", mensaje="descargando")
        sal = self.mod.cancelar("cola1234", descargas_mod=cola)
        self.assertEqual(sal["estado"], "cancelado")
        self.assertEqual(cola.cancelados, ["cola1234"])
        self.assertFalse(sal["cancelable"])
        self.assertIsNone(self.mod.cancelar("no-existe", descargas_mod=cola))
        # nuevo trabajo con id distinto para la fase irreversible
        cola = ColaDoble(jid="cola5678")
        guardar_plan("plan-prueba")
        sal = self.mod.ejecutar(
            "plan-prueba",
            datos=confirmado(),
            descargas_mod=cola,
            pid=self.pid,
            procesos=RelojDoble(),
            revalidar=lambda p: (True, None),
        )
        cola.t.update(estado="alta", mensaje="escribiendo override")
        sal = self.mod.cancelar("cola5678", descargas_mod=cola)
        self.assertEqual(sal["estado"], "alta")
        self.assertEqual(sal["error"]["codigo"], "cancelacion_no_segura")
        self.assertEqual(cola.cancelados, [])
        cola.t.update(estado="propagando", mensaje="propagando")
        sal = self.mod.cancelar("cola5678", descargas_mod=cola)
        self.assertEqual(sal["error"]["codigo"], "cancelacion_no_segura")
        self.assertEqual(sal["propagacion"]["estado"], "desconocido")

    def test_ajustes_son_accion_explicita_sin_plan_local(self):
        from gestor_modelos import planes, rutas

        antes = sorted(os.listdir(planes.directorio()))
        sal = self.mod.accion_ajuste(
            "contexto", {"ident": "hy4-flash", "tokens": "262144"}
        )
        self.assertEqual(sal["estado"], "preparado")
        self.assertEqual(sal["propagacion"]["estado"], "desconocido")
        self.assertTrue(sal["requiere_confirmacion"])
        self.assertEqual(sorted(os.listdir(planes.directorio())), antes)
        hv = sal["confirmacion"]["huella"]
        llamadas = []

        def spy(argv):
            llamadas.append(argv)
            return {"aplicado": True, "salida": ["ok"]}

        sal = self.mod.accion_ajuste(
            "contexto",
            {"ident": "hy4-flash", "tokens": "262144"},
            confirmacion={"confirmado": False, "huella": hv},
            ejecutar=spy,
        )
        self.assertEqual(llamadas, [])
        sal = self.mod.accion_ajuste(
            "contexto",
            {"ident": "hy4-flash", "tokens": "262144"},
            confirmacion={"confirmado": True, "huella": hv},
            ejecutar=spy,
        )
        self.assertEqual(sal["estado"], "aplicado")
        self.assertEqual(llamadas, [["contexto", "hy4-flash", "262144"]])
        self.assertEqual(sorted(os.listdir(planes.directorio())), antes)
        for nombre in ("motor", "razonamiento", "imponer", "activar"):
            self.assertEqual(
                self.mod.accion_ajuste(nombre, {})["error"]["codigo"], "parametros"
            )
        self.assertEqual(
            self.mod.accion_ajuste("sincronizar", {})["error"]["codigo"], "entrada"
        )
        self.assertTrue(rutas.aislado())


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestT66RegistroB8(unittest.TestCase):
    """El registro común de `plan ejecutar` queda al día con la cola y sobrevive a que la cola borre el trabajo
    (24 h)."""

    setUp = TestB8EstadoCancelacion.setUp
    _lanzar = TestB8EstadoCancelacion._lanzar

    def test_el_final_queda_en_el_registro_y_sobrevive_a_la_cola(self):
        from gestor_modelos import planes, trabajos

        cola = self._lanzar()
        cola.t.update(estado="hecho", mensaje="guardado y verificado")
        sal = self.mod.estado("cola1234", descargas_mod=cola, planes_mod=planes)
        self.assertEqual(sal["estado"], "completado")
        t = trabajos.leer("cola1234")
        self.assertEqual((t["estado"], t["meta"]["fase"]), ("completado", "completado"))
        self.assertEqual(t["meta"]["archivos"], sal["archivos"])
        vacia = ColaDoble(jid="otro-trabajo")   # la cola ya no tiene este trabajo
        despues = self.mod.estado("cola1234", descargas_mod=vacia, planes_mod=planes)
        self.assertEqual(despues["estado"], "completado")
        self.assertEqual(despues["archivos"], sal["archivos"])
        self.assertFalse(despues["cancelable"])

    def test_prueba_aplazada_es_probando_con_reintento(self):
        from gestor_modelos import planes, trabajos

        cola = self._lanzar()
        cola.t.update(estado="pendiente", mensaje="descargado y pendiente de prueba")
        sal = self.mod.estado("cola1234", descargas_mod=cola, planes_mod=planes)
        self.assertEqual(sal["estado"], "probando")
        self.assertEqual(sal["aplazado"]["motivo"], "descargado y pendiente de prueba")
        self.assertTrue(sal["aplazado"]["reintento"]["automatico"])
        t = trabajos.leer("cola1234")
        self.assertEqual((t["estado"], t["meta"]["fase"]), ("en_curso", "probando"))
        cola.t.update(estado="hecho", mensaje="dado de alta")
        sal = self.mod.estado("cola1234", descargas_mod=cola, planes_mod=planes)
        self.assertEqual((sal["estado"], sal["aplazado"]), ("completado", None))
        self.assertNotIn("aplazado", trabajos.leer("cola1234")["meta"])

    def test_un_fallido_de_la_cola_trae_error(self):
        from gestor_modelos import planes, trabajos

        cola = self._lanzar()
        cola.t.update(estado="fallo", mensaje="el trabajador se detuvo a mitad")
        sal = self.mod.estado("cola1234", descargas_mod=cola, planes_mod=planes)
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("fallido", "descarga"))
        self.assertEqual(trabajos.leer("cola1234")["estado"], "fallido")

    def test_la_cola_avisa_al_registro_solo_al_final(self):
        from gestor_modelos import descargas, ejecutar_plan, rutas

        d = borrado_temporales.sandbox_fresca(self, "cola-t66-", rutas.NVME_PRUEBAS)
        with mock.patch.object(descargas, "COLA", f"{d}/descargas.json"), \
                mock.patch.object(descargas, "ESCRITURA", f"{d}/escritura.lock"), \
                mock.patch.object(ejecutar_plan, "sincronizar") as sinc:
            t = descargas.encolar({"origen": "hf", "repo": "org/x"})
            descargas._actualizar(t["id"], estado="descargando", bytes_hechos=5)
            sinc.assert_not_called()
            descargas._actualizar(t["id"], estado="pendiente", mensaje="aplazada")
            descargas._actualizar(t["id"], estado="hecho", mensaje="hecho")
            self.assertEqual([c.args for c in sinc.call_args_list], [(t["id"],), (t["id"],)])
            sinc.side_effect = RuntimeError("registro roto")
            self.assertEqual(descargas._actualizar(t["id"], estado="fallo")["estado"], "fallo")
            self.assertEqual([x["estado"] for x in descargas.cola_contrato()], ["fallido"])
            self.assertEqual([x["estado"] for x in descargas.cola()], ["fallo"])   # por dentro no cambia
        self.assertTrue(rutas.aislado())


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestDespachoNuevasOrdenes(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import app_api

        exigir_aislado()
        self.api = app_api

    def test_despacha_b8_y_alias_de_todas_las_ordenes_nuevas(self):
        from gestor_modelos import (
            app_api_frontera,
            app_api_operaciones,
            carga,
            ejecutar_plan,
            trabajos,
        )

        marcador = {"version_contrato": 1, "estado": "ok", "error": None}
        # La fachada atiende las formas directas y `plan ejecutar`, en su módulo, las traducidas: la misma
        # sustitución en los dos.
        ins = mock.Mock(side_effect=lambda a, s=None: (
            marcador if a[:2] == ["motor", "instalar"] else None
        ))
        sis = mock.Mock(side_effect=lambda a, s=None: (
            marcador
            if a[:1]
            in (
                ["motores"],
                ["harnesses"],
                ["actividad"],
                ["cuentas"],
                ["cuenta"],
            )
            else None
        ))
        man = mock.Mock(side_effect=lambda a, s=None: (
            marcador if a[:2] == ["trabajo", "iniciar"] else None
        ))
        with (
            mock.patch.object(ejecutar_plan, "ejecutar", return_value=marcador) as ej,
            mock.patch.object(
                ejecutar_plan, "accion_ajuste", return_value=marcador
            ) as aj,
            mock.patch.object(
                trabajos, "accion_preparada", return_value=marcador
            ) as ac,
            mock.patch.object(
                carga, "preparar", return_value=marcador
            ) as cp,
            mock.patch.object(app_api_frontera, "_despachar_instalar", new=ins),
            mock.patch.object(app_api_operaciones, "_despachar_instalar", new=ins),
            mock.patch.object(app_api_frontera, "_despachar_sistema", new=sis),
            mock.patch.object(app_api_operaciones, "_despachar_sistema", new=sis),
            mock.patch.object(app_api_frontera, "_despachar_mantenimiento", new=man),
            mock.patch.object(app_api_operaciones, "_despachar_mantenimiento", new=man),
        ):
            self.assertIs(
                self.api.despachar(["ejecutar-plan", "p1", "--json"], io.StringIO("")), marcador
            )
            ej.assert_called_once()
            datos = ej.call_args.kwargs["datos"]
            self.assertNotIn("operacion_id", datos or {})
            self.assertIs(
                self.api.despachar(["plan", "ejecutar", "p1", "--json"], io.StringIO("")), marcador
            )
            self.assertEqual(ej.call_count, 2)
            datos = ej.call_args.kwargs["datos"]
            self.assertNotIn("operacion_id", datos or {})
            self.assertRegex(marcador["operacion_id"], r"^[0-9a-f]{16}$")
            # `modelo` con ejecución: cargar, liberar y reiniciar van a `carga` (preparar/confirmar por
            # modelo).
            self.assertIs(
                self.api.despachar(["modelo", "cargar", "m1", "--json"]), marcador
            )
            cp.assert_called_with("cargar", "m1", None, confirmacion=None)
            self.assertIs(
                self.api.despachar(["modelo", "liberar", "m1", "--json-stdin"], io.StringIO("{}")),
                marcador,
            )
            cp.assert_called_with("liberar", "m1", None, confirmacion=None)
            self.assertIs(
                self.api.despachar(["modelo", "reiniciar", "m1", "--json"]), marcador
            )
            cp.assert_called_with("reiniciar", "m1", None, confirmacion=None)
            # Las formas antiguas que no cambian siguen preparando por `modelo`.
            self.assertIs(
                self.api.despachar(["modelo", "descargar", "m1", "--json"]), marcador
            )
            ac.assert_called_with("descargar", {"ident": "m1"})
            self.assertIs(
                self.api.despachar(["motor-instalar", "sd-cpp", "--json"]), marcador
            )
            ins.assert_called_with(["motor", "instalar", "sd-cpp", "--json"], None)
            self.assertIs(
                self.api.despachar(["sistema", "motores", "--json"]), marcador
            )
            sis.assert_called_with(["motores", "--json"], None)
            self.assertIs(
                self.api.despachar(["mantenimiento", "iniciar", "--json-stdin"]),
                marcador,
            )
            man.assert_called_with(["trabajo", "iniciar", "--json-stdin"], None)
            self.assertIs(
                self.api.despachar(
                    ["sistema", "cuenta", "vincular", "--json-stdin"],
                    stdin=io.StringIO("{}"),
                ),
                marcador,
            )
            sis.assert_called_with(["cuenta", "vincular", "--json-stdin"], mock.ANY)
            self.assertIs(
                self.api.despachar(
                    ["sistema", "cuenta", "desvincular", "hf", "--json"]
                ),
                marcador,
            )
            sis.assert_called_with(["cuenta", "desvincular", "hf", "--json"], None)
            self.assertIs(
                self.api.despachar(
                    ["ajuste", "contexto", "hy4-flash", "262144", "--json"]
                ),
                marcador,
            )
            aj.assert_called_with(
                "contexto",
                {"ident": "hy4-flash", "tokens": "262144"},
                confirmacion=None,
            )
        for vieja in (
            ["contexto", "hy4-flash", "262144"],
            ["motor", "hy4-flash", "omlx"],
        ):
            self.assertEqual(self.api.despachar(vieja)["error"]["codigo"], "orden")

    def test_trabajo_estado_cae_en_b8_cuando_no_es_b9_ni_b10(self):
        from gestor_modelos import ejecutar_plan, instalar_motor, mantenimiento_app

        marcador = {
            "version_contrato": 1,
            "job_id": "cola1234",
            "estado": "descargando",
        }
        with (
            mock.patch.object(instalar_motor, "estado", return_value=None),
            mock.patch.object(mantenimiento_app, "estado", return_value=None),
            mock.patch.object(ejecutar_plan, "estado", return_value=marcador) as est,
        ):
            self.assertIs(
                self.api.despachar(["trabajo", "estado", "cola1234", "--json"]),
                marcador,
            )
            est.assert_called_with("cola1234")

    def test_un_trabajo_que_no_existe_se_dice(self):
        for orden in ("estado", "cancelar"):
            respuesta = self.api.despachar(["trabajo", orden, "nadie123", "--json"])
            self.assertEqual(respuesta["error"], {"codigo": "no_encontrado", "mensaje": "trabajo no encontrado"})


NUEVOS = [
    ["estado-app", "--json"],
    ["magnitude-preflight", "qwen3.8-flash-next", "--json"],
    ["explorar", "--json-stdin"],
    ["planificar", '{"origen":"otro"}', "--json"],
    ["asistir", "--json-stdin"],
    ["plan", "ejecutar", "plan-prueba", "--json"],
    ["ejecutar-plan", "plan-prueba", "--json"],
    ["modelo", "cargar", "m1", "--json"],
    ["modelo", "descargar", "m1", "--json"],
    ["modelo", "cancelar-descarga", "d1", "--json"],
    ["modelo", "liberar", "--json"],
    ["motor-instalar", "sd-cpp", "--json"],
    ["trabajo", "estado", "j1", "--json"],
    ["trabajo", "cancelar", "j1", "--json"],
    ["trabajo", "iniciar", "--json-stdin"],
    ["sistema", "motores", "--json"],
    ["sistema", "harnesses", "--json"],
    ["sistema", "actividad", "--json"],
    ["sistema", "cuentas", "--json"],
    ["motores", "--json"],
    ["harnesses", "--json"],
    ["actividad", "--json"],
    ["mantenimiento", "iniciar", "--json-stdin"],
    ["ajuste", "contexto", "m1", "4096", "--json"],
]
RAMAS_DUEÑO = (
    "estado",
    "cargar",
    "descargar",
    "soltar",
    "cerrar",
    "liberar",
    "reposo",
    "razonamiento",
    "imponer",
    "contexto",
    "motor",
    "activar",
    "ignorar",
    "sincronizar",
    "reparar",
    "actualizar-motores",
    "inkling",
    "cuenta",
    "cuentas",
    "descargar-modelo",
    "descargas",
    "cancelar-descarga",
    "probar-pendientes",
    "recomendaciones",
    "imagen",
    "verificar",
)


def _cargar_cli(ruta: str | Path | None = None):
    import importlib.util

    cargador = importlib.machinery.SourceFileLoader("modelos_control_prueba", str(ruta or CONTROL))
    spec = importlib.util.spec_from_loader(cargador.name, cargador)
    modulo = importlib.util.module_from_spec(spec)
    cargador.exec_module(modulo)
    return modulo


RELATIVA_ORDENES = "Sources/GestorModelosCore/Runner/OrdenBackend.swift"
_PODA_HOGAR = frozenset({"Applications", "DerivedData", "Library", "Pods", "build", "node_modules", "tmp"})
_MAX_DIRECTORIOS_HOGAR = 20_000
_MAX_PROFUNDIDAD_HOGAR = 4
_FALTA = object()
_REALES_EN_SIMULACION = frozenset({"app_api", "argumentos", "idioma", "idioma_frases", "rutas", "util", "pruebas"})
_EXENTOS_CLI = frozenset({"main", "ordenes_v2", "orden_retencion", "orden_prometheus", "revisar", "_json", "_seguro"})


def _real_en_simulacion(corto: str) -> bool:
    """La fachada y sus módulos se cargan de verdad; el resto de gestor_modelos son dobles."""
    return corto == "app_api" or corto.startswith("app_api_") or corto in _REALES_EN_SIMULACION


def _leer_ordenes(ruta: Path) -> str:
    """Lee la tabla productora; un archivo ilegible es un fallo, nunca una omisión."""
    try:
        return ruta.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as e:
        raise AssertionError(f"no se pudo leer {ruta}: {e}") from e


def _rutas_candidatas(ancla: Path, tope: Path | None = None):
    """Junto al repo del ancla, subiendo por sus padres; con `tope`, sin salir de esa carpeta."""
    for padre in (ancla, *ancla.parents):
        yield padre / "App" / RELATIVA_ORDENES
        yield padre / RELATIVA_ORDENES
        if tope is not None and padre == tope:
            return


def _rutas_en_hogar(hogar: Path) -> list[Path]:
    """Busca checkouts bajo el HOME temporal que la prueba haya inyectado."""
    if not hogar.is_dir():
        return []
    encontradas = []
    pendientes = [(hogar, 0)]
    vistos = 0
    while pendientes and vistos < _MAX_DIRECTORIOS_HOGAR:
        directorio, nivel = pendientes.pop()
        vistos += 1
        candidata = directorio / "App" / RELATIVA_ORDENES
        if candidata.is_file():
            encontradas.append(candidata.resolve())
            continue
        if nivel >= _MAX_PROFUNDIDAD_HOGAR:
            continue
        try:
            with os.scandir(directorio) as entradas:
                for entrada in entradas:
                    if not entrada.is_dir(follow_symlinks=False):
                        continue
                    if entrada.name.startswith(".") or entrada.name in _PODA_HOGAR:
                        continue
                    pendientes.append((Path(entrada.path), nivel + 1))
        except OSError:
            continue
    return encontradas


def _resolver_orden_backend(ancla: Path, hogar: Path | None, entorno: dict[str, str],
                            canonico: Path | None | object = _FALTA, tope: Path | None = None) -> Path:
    """Localiza `OrdenBackend.swift` o falla: la guarda no se omite en silencio.

    Una variable explícita manda y, si está rota, falla en vez de caer a otra
    fuente. Sin variables se busca junto al repo del archivo de pruebas. Un HOME
    solo se explora si la prueba lo inyecta expresamente; la ruta normal nunca
    inspecciona el HOME real. Dos tablas distintas bajo ese fixture son una
    ambigüedad real y también fallan. `tope` acota la subida por los padres del ancla.
    """
    if declarada := entorno.get("GESTOR_ORDENES_SWIFT"):
        ruta = Path(declarada).expanduser()
        if not ruta.is_file():
            raise AssertionError(f"GESTOR_ORDENES_SWIFT no es un archivo: {ruta}")
        _leer_ordenes(ruta)
        return ruta.resolve()
    explicitas = []
    if raiz := entorno.get("BRIDA_APP_ROOT"):
        explicitas.append(("BRIDA_APP_ROOT", Path(raiz).expanduser() / RELATIVA_ORDENES))
    if raiz := entorno.get("BRIDA_PROJECT_ROOT"):
        explicitas.append(("BRIDA_PROJECT_ROOT", Path(raiz).expanduser() / "App" / RELATIVA_ORDENES))
    for _, ruta in explicitas:
        if ruta.is_file():
            _leer_ordenes(ruta)
            return ruta.resolve()
    if explicitas:
        detalle = ", ".join(f"{variable}={ruta}" for variable, ruta in explicitas)
        raise AssertionError(f"{detalle}: no contiene {RELATIVA_ORDENES}")
    for candidata in _rutas_candidatas(ancla, tope):
        if candidata.is_file():
            _leer_ordenes(candidata)
            return candidata.resolve()
    hogares = []
    for base in (hogar, None if canonico is _FALTA else canonico):
        if base is not None and all(base.resolve() != visto for visto in hogares):
            hogares.append(base.resolve())
    encontradas = []
    for base in hogares:
        encontradas.extend(_rutas_en_hogar(base))
    unicas = sorted(set(encontradas))
    if len(unicas) > 1:
        contenidos = {hashlib.sha256(_leer_ordenes(ruta).encode()).hexdigest() for ruta in unicas}
        if len(contenidos) > 1:
            raise AssertionError("varios OrdenBackend.swift distintos bajo el HOME: "
                                 + ", ".join(map(str, unicas)) + "; define GESTOR_ORDENES_SWIFT")
    if unicas:
        _leer_ordenes(unicas[0])
        return unicas[0]
    raise AssertionError(
        "no se localiza OrdenBackend.swift: la guarda productor/consumidor no se omite; "
        "define GESTOR_ORDENES_SWIFT=<archivo> o ejecuta desde un checkout con App/"
    )


def _ruta_orden_backend() -> Path:
    return _resolver_orden_backend(Path(__file__).resolve(), None, dict(os.environ), canonico=None)


def _separar_elementos(array: str) -> list[str]:
    elementos = []
    actual = []
    comillas = False
    escape = False
    profundidad = 0
    for caracter in array:
        if escape:
            actual.append(caracter)
            escape = False
            continue
        if comillas:
            actual.append(caracter)
            if caracter == "\\":
                escape = True
            elif caracter == '"':
                comillas = False
            continue
        if caracter == '"':
            comillas = True
            actual.append(caracter)
            continue
        if caracter in "[(":
            profundidad += 1
        elif caracter in "])":
            profundidad -= 1
        if caracter == "," and profundidad == 0:
            elementos.append("".join(actual).strip())
            actual = []
        else:
            actual.append(caracter)
    if "".join(actual).strip():
        elementos.append("".join(actual).strip())
    return elementos


def _leer_array_swift(texto: str, inicio: int) -> str:
    profundidad = 0
    comillas = False
    escape = False
    for posicion in range(inicio, len(texto)):
        caracter = texto[posicion]
        if escape:
            escape = False
            continue
        if comillas:
            if caracter == "\\":
                escape = True
            elif caracter == '"':
                comillas = False
            continue
        if caracter == '"':
            comillas = True
        elif caracter == "[":
            profundidad += 1
        elif caracter == "]":
            profundidad -= 1
            if profundidad == 0:
                return texto[inicio:posicion + 1]
    raise AssertionError("la tabla de la app tiene un array sin cierre")


def _descomillar(texto: str) -> str:
    return texto[1:-1].replace('\\"', '"').replace("\\\\", "\\")


def _tokens_swift(array: str, variables: dict[str, list[str]]):
    tokens = []
    for elemento in _separar_elementos(array[1:-1]):
        if re.fullmatch(r'"(?:[^"\\]|\\.)*"', elemento):
            tokens.append(("lit", _descomillar(elemento)))
        elif elemento in variables:
            tokens.append(("alt", tuple(variables[elemento])))
        elif coincidencia := re.fullmatch(r'\w+\s*\?\s*"([^"]*)"\s*:\s*"([^"]*)"', elemento):
            tokens.append(("alt", (coincidencia.group(1), coincidencia.group(2))))
        else:
            tokens.append(("var", elemento))
    return tokens


def _expandir_alternativas(tokens):
    variantes = [[]]
    for token in tokens:
        if token[0] == "alt":
            variantes = [variante + [("lit", alternativa)] for variante in variantes
                         for alternativa in token[1]]
        else:
            variantes = [variante + [token] for variante in variantes]
    return variantes


def _variantes_de_caso(base, extras):
    variantes = []
    for cantidad in range(len(extras) + 1):
        for combinacion in itertools.combinations(extras, cantidad):
            tokens = list(base)
            for extra in combinacion:
                tokens.extend(extra)
            variantes.extend(_expandir_alternativas(tokens))
    if len(variantes) > 64:
        raise AssertionError(f"demasiadas variantes de argv ({len(variantes)}); revisa el parser")
    return variantes


def _casos_swift(cuerpo: str):
    marcas = list(re.finditer(r"^\s*case\s+(?:let\s+)?(.+?):", cuerpo, re.MULTILINE))
    for indice, marca in enumerate(marcas):
        fin = marcas[indice + 1].start() if indice + 1 < len(marcas) else len(cuerpo)
        yield marca.group(1).strip(), cuerpo[marca.end():fin]


def _arrays_de_un_caso(texto_caso: str, variables: dict[str, list[str]]):
    base = None
    extras = []
    for coincidencia in re.finditer(r"(return|var argv\s*=|argv\s*\+=)\s*\[", texto_caso):
        inicio = texto_caso.index("[", coincidencia.start())
        tokens = _tokens_swift(_leer_array_swift(texto_caso, inicio), variables)
        if coincidencia.group(1).startswith("argv"):
            extras.append(tokens)
        elif base is None:
            base = tokens
    return base, extras


def _plantillas_de_ordenes(ruta: Path):
    """Todas las variantes de argv de la tabla Swift, incluidas las colas opcionales."""
    texto = _leer_ordenes(ruta)
    try:
        cuerpo = texto.split("public var argumentos: [String] {", 1)[1].split("public var usaStdinJSON", 1)[0]
        ajuste = texto.split("private static func argumentosAjuste", 1)[1]
    except IndexError as e:
        raise AssertionError(f"no se encontró la tabla de argumentos en {ruta}") from e
    variables = {}
    if coincidencia := re.search(r'let cola = confirmar \? "([^"]+)" : "([^"]+)"', ajuste):
        variables["cola"] = [coincidencia.group(1), coincidencia.group(2)]
    plantillas = []
    for nombre, texto_caso in _casos_swift(cuerpo):
        base, extras = _arrays_de_un_caso(texto_caso, variables)
        if base is not None:
            plantillas.append((nombre, _variantes_de_caso(base, extras)))
    for nombre, texto_caso in _casos_swift(ajuste):
        base, extras = _arrays_de_un_caso(texto_caso, variables)
        if base is not None:
            plantillas.append(("argumentosAjuste " + nombre, _variantes_de_caso(base, extras)))
    if len(plantillas) < 50:
        raise AssertionError(f"solo se leyeron {len(plantillas)} casos de la tabla; parser roto")
    for nombre, variantes in plantillas:
        for variante in variantes:
            if not variante or variante[0][0] != "lit":
                raise AssertionError(f"el caso {nombre} no empieza por un verbo literal")
    return plantillas


class _Aceptada(BaseException):
    """La orden llegó a un efecto: la puerta aceptó su argv completo."""


class _Cualquiera:
    """Valor de relleno para constantes de módulos sustituidos (topes, conjuntos)."""

    __hash__ = object.__hash__

    def __contains__(self, _valor):
        return True

    def __eq__(self, _otro):
        return True

    def __lt__(self, _otro):
        return True

    def __le__(self, _otro):
        return True

    def __gt__(self, _otro):
        return True

    def __ge__(self, _otro):
        return True

    def __index__(self):
        return 42

    def __int__(self):
        return 42

    def __bool__(self):
        return True

    def __iter__(self):
        return iter(())

    def __len__(self):
        return 0

    def __getitem__(self, _indice):
        return self

    def __setitem__(self, _indice, _valor):
        return None


def _levantar(nombre: str):
    def aceptada(*_args, **_kwargs):
        raise _Aceptada(nombre)
    return aceptada


class _ModuloDoble(types.ModuleType):
    def __getattr__(self, nombre):
        if nombre.startswith("__"):
            raise AttributeError(nombre)
        if nombre.isupper():
            return _Cualquiera()
        return _levantar(nombre)


class _CargadorDoble(importlib.abc.Loader):
    def create_module(self, spec):
        return _ModuloDoble(spec.name)

    def exec_module(self, _module):
        return None


class _FinderDoble(importlib.abc.MetaPathFinder):
    def find_spec(self, fullname, path=None, target=None):
        if not fullname.startswith("gestor_modelos.") or fullname.startswith("gestor_modelos.pruebas"):
            return None
        if _real_en_simulacion(fullname.split(".", 1)[1].split(".")[0]):
            return None
        return importlib.machinery.ModuleSpec(fullname, _CargadorDoble())


def _json_de_salida(salida: str):
    for linea in reversed(salida.splitlines()):
        try:
            return json.loads(linea)
        except ValueError:
            continue
    return None


class _SesionDoble:
    def __init__(self, cli):
        self.cli = cli

    def probar(self, argv, ruta_cli):
        original = self.cli.ordenes_v2
        if argv and argv[0] == "cuenta":
            # La rama heredada de `cuenta` acepta formas laxas; solo la puerta exacta cuenta.
            self.cli.ordenes_v2 = lambda _argv: None
        previos = sys.argv, sys.stdin, sys.stdout, sys.stderr
        sys.argv = [str(ruta_cli), *argv]
        sys.stdin = io.StringIO("{}")
        sys.stdout = io.StringIO()
        sys.stderr = io.StringIO()
        try:
            try:
                codigo = self.cli.main()
            except _Aceptada:
                return None
            except SystemExit as e:
                codigo = e.code if isinstance(e.code, int) else (0 if e.code is None else 1)
            salida = sys.stdout.getvalue()
        finally:
            sys.argv, sys.stdin, sys.stdout, sys.stderr = previos
            self.cli.ordenes_v2 = original
        if codigo == 2:
            return "la puerta responde con la ayuda (salida 2)"
        if codigo not in (0, 1):
            return f"salida inesperada: {codigo}"
        datos = _json_de_salida(salida)
        if isinstance(datos, dict):
            error = datos.get("error") or {}
            if error.get("codigo") in ("orden", "entrada", "valor"):
                return f"error {error.get('codigo')}"
        return None


@contextlib.contextmanager
def _despacho_simulado(cli):
    """Ejecuta `main()` con los efectos sustituidos: mide aceptación, no opera."""
    import gestor_modelos
    from gestor_modelos import app_api

    atributos_previos = dict(vars(gestor_modelos))
    modulos_previos = {}
    finder = _FinderDoble()
    parches_api, parches_cli = {}, {}
    try:
        for nombre in list(sys.modules):
            if not nombre.startswith("gestor_modelos."):
                continue
            if _real_en_simulacion(nombre.split(".", 1)[1].split(".")[0]):
                continue
            modulos_previos[nombre] = sys.modules[nombre]
            sys.modules[nombre] = _ModuloDoble(nombre)
        for nombre in modulos_previos:
            corto = nombre.split(".", 1)[1]
            if "." not in corto:
                setattr(gestor_modelos, corto, sys.modules[nombre])
        sys.meta_path.insert(0, finder)
        modulos_api = [modulo for nombre, modulo in sorted(sys.modules.items())
                       if nombre == "gestor_modelos.app_api" or nombre.startswith("gestor_modelos.app_api_")]
        for nombre in ("_leer_json_limitado", "_leer_json_opcional_stdin", "_datos_opcionales",
                       "estado_app", "explorar", "planificar", "asistir", "cuenta_json"):
            for modulo in modulos_api:
                if hasattr(modulo, nombre):
                    parches_api[(modulo, nombre)] = getattr(modulo, nombre)
                    setattr(modulo, nombre, _levantar(nombre))
        for nombre, valor in vars(cli).items():
            if nombre in _EXENTOS_CLI or not callable(valor) or isinstance(valor, type):
                continue
            parches_cli[nombre] = valor
            setattr(cli, nombre, _levantar(nombre))
        # La redacción de credenciales solo decora la salida; identidad para poder leer el JSON.
        parches_cli["_seguro"] = cli._seguro
        cli._seguro = lambda texto: texto
        # Sin puerta: la simulación mide lo que acepta el Python y nunca sustituye el proceso de la prueba.
        parches_cli["_puerta"] = cli._puerta
        cli._puerta = lambda: None
        # `puerto` valida el valor y llega a `fijar`, que escribe el registro: hasta ahí es aceptación.
        fijar = cli.registro_puertos.fijar
        cli.registro_puertos.fijar = _levantar("fijar")
        try:
            yield _SesionDoble(cli)
        finally:
            cli.registro_puertos.fijar = fijar
    finally:
        for (modulo, nombre), valor in parches_api.items():
            setattr(modulo, nombre, valor)
        for nombre, valor in parches_cli.items():
            setattr(cli, nombre, valor)
        if finder in sys.meta_path:
            sys.meta_path.remove(finder)
        for nombre, modulo in modulos_previos.items():
            sys.modules[nombre] = modulo
        for nombre in list(sys.modules):
            if nombre.startswith("gestor_modelos.") and isinstance(sys.modules[nombre], _ModuloDoble):
                del sys.modules[nombre]
        for clave in list(vars(gestor_modelos)):
            if clave not in atributos_previos and isinstance(vars(gestor_modelos)[clave], _ModuloDoble):
                delattr(gestor_modelos, clave)
        for clave, valor in atributos_previos.items():
            if vars(gestor_modelos).get(clave) is not valor:
                setattr(gestor_modelos, clave, valor)


def _argv_simulado(tokens) -> list[str]:
    argv = []
    for tipo, valor in tokens:
        if tipo == "lit":
            argv.append(str(valor))
            continue
        if tipo != "var":
            raise AssertionError(f"token sin expandir: {tipo} {valor}")
        anterior = argv[-1] if argv else ""
        if "entrada" in valor:
            argv.append("{}")
        elif "forzar" in valor or "activo" in valor:
            argv.append("on")
        elif "rawValue" in valor and valor.strip() == "p.rawValue":
            argv.append("hf")
        elif "rawValue" in valor and "operacion" in valor:
            argv.append("respaldar")
        elif valor.strip() == "c.valor":
            argv.append("auto")   # un puerto: un número del rango o «auto»
        elif any(pista in valor for pista in ("dias", "lineas", "tokens", "limite")) \
                or anterior in ("--dias", "--lineas", "--contexto", "--limite"):
            argv.append("42")
        else:
            argv.append("prueba")
    return argv


def _verificar_contrato(ruta_swift: Path, ruta_cli: Path) -> list[str]:
    plantillas = _plantillas_de_ordenes(ruta_swift)
    cli = _cargar_cli(ruta_cli)
    violaciones = []
    with _despacho_simulado(cli) as sesion:
        for nombre, variantes in plantillas:
            for tokens in variantes:
                forma = tuple("<v>" if tipo == "var" else str(valor)
                              for tipo, valor in tokens)
                if forma in FORMAS_CONVERSION_MCODE:
                    continue
                argv = _argv_simulado(tokens)
                try:
                    rechazo = sesion.probar(argv, ruta_cli)
                except Exception as e:  # noqa: BLE001
                    rechazo = f"la simulación falló: {type(e).__name__}: {e}"
                if rechazo:
                    violaciones.append(f"{nombre} {' '.join(argv)} → {rechazo}")
    return violaciones


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCableadoCli(unittest.TestCase):
    def setUp(self):
        exigir_aislado()

    def test_todas_las_ordenes_nuevas_llegan_a_app_api_sin_ramas_reales(self):
        cli = _cargar_cli()
        from gestor_modelos import app_api

        marcador = {"version_contrato": 1, "estado": "ok", "error": None}
        nombres = [n for n in RAMAS_DUEÑO if hasattr(cli, n)] + [
            "ordenes_v2",
            "_sincronizar",
        ]
        for argv in NUEVOS:
            with self.subTest(orden=" ".join(argv)):
                with contextlib.ExitStack() as pila:
                    desp = pila.enter_context(
                        mock.patch.object(app_api, "despachar", return_value=marcador)
                    )
                    pila.enter_context(mock.patch.object(sys, "argv", [CONTROL, *argv]))
                    pila.enter_context(
                        mock.patch.object(sys, "stdin", io.StringIO("{}"))
                    )
                    for nombre in nombres:
                        pila.enter_context(
                            mock.patch.object(
                                cli,
                                nombre,
                                side_effect=AssertionError(f"rama real: {nombre}"),
                            )
                        )
                    salida = io.StringIO()
                    pila.enter_context(mock.patch.object(sys, "stdout", salida))
                    codigo = cli.main()
                self.assertEqual(codigo, 0, salida.getvalue())
                self.assertEqual(json.loads(salida.getvalue()), marcador)
                desp.assert_called_once()
                self.assertEqual(desp.call_args.args[0], argv)

    def test_verbos_nuevos_no_aparecen_en_otras_ramas_de_main(self):
        import ast

        with open(CONTROL, encoding="utf-8") as f:
            arbol = ast.parse(f.read())
        main = next(
            n for n in arbol.body if isinstance(n, ast.FunctionDef) and n.name == "main"
        )
        globales, otros = set(), set()
        for nodo in ast.walk(main):
            if not isinstance(nodo, ast.If):
                continue
            constantes = {
                e.value
                for e in ast.walk(nodo.test)
                if isinstance(e, ast.Constant) and isinstance(e.value, str)
            }
            if "estado-app" in constantes:
                globales |= constantes
            else:
                otros |= constantes
        nuevos = {a[0] for a in NUEVOS}
        self.assertTrue(
            nuevos <= globales | {"estado-app", "explorar", "planificar", "asistir"}
        )
        self.assertFalse(nuevos & otros)
        self.assertIn("cuenta", globales)
        self.assertFalse(
            {
                "motor",
                "contexto",
                "razonamiento",
                "imponer",
                "activar",
                "cuentas",
                "recomendaciones",
            }
            & globales
        )


class TestCliProcedeDelCheckout(unittest.TestCase):
    def test_control_apunta_al_binario_de_este_checkout(self):
        esperado = Path(entorno.binario_repositorio("modelos-control"))
        self.assertTrue(esperado.is_file(), f"no existe el CLI del checkout: {esperado}")
        self.assertEqual(Path(CONTROL), esperado)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestFuenteDeLaTablaDeOrdenes(unittest.TestCase):
    """Fail-closed: la guarda localiza la tabla o falla; nunca se omite en silencio."""

    def test_la_fuente_real_se_localiza_sin_variables(self):
        self.assertTrue(_ruta_orden_backend().is_file())

    def test_fuente_del_checkout_no_consulta_home(self):
        with mock.patch.object(Path, "home", side_effect=AssertionError("no se consulta HOME")):
            self.assertTrue(_ruta_orden_backend().is_file())

    def test_sin_fuente_falla_en_vez_de_omitirse(self):
        with tempfile.TemporaryDirectory() as tmp:
            raiz = Path(tmp)
            ancla = raiz / "copia" / "gestor_modelos" / "pruebas" / "test_app_ejecutar.py"
            ancla.parent.mkdir(parents=True)
            ancla.write_text("", encoding="utf-8")
            hogar = raiz / "hogar"
            hogar.mkdir()
            with self.assertRaisesRegex(AssertionError, "no se localiza OrdenBackend.swift"):
                _resolver_orden_backend(ancla, hogar, {}, canonico=hogar, tope=raiz)

    def test_detecta_el_checkout_bajo_el_home_sin_variables(self):
        with tempfile.TemporaryDirectory() as tmp:
            raiz = Path(tmp)
            objetivo = raiz / "hogar" / "AI" / "proyecto" / "App" / RELATIVA_ORDENES
            objetivo.parent.mkdir(parents=True)
            objetivo.write_text("// tabla\n", encoding="utf-8")
            ancla = raiz / "copia" / "gestor_modelos" / "pruebas" / "test_app_ejecutar.py"
            ancla.parent.mkdir(parents=True)
            ancla.write_text("", encoding="utf-8")
            self.assertEqual(
                _resolver_orden_backend(ancla, raiz / "hogar", {}, canonico=raiz / "hogar", tope=raiz),
                objetivo.resolve()
            )

    def test_una_variable_explicita_rota_falla(self):
        with tempfile.TemporaryDirectory() as tmp:
            raiz = Path(tmp)
            ancla = raiz / "test_app_ejecutar.py"
            ancla.write_text("", encoding="utf-8")
            with self.assertRaisesRegex(AssertionError, "GESTOR_ORDENES_SWIFT no es un archivo"):
                _resolver_orden_backend(
                    ancla, raiz, {"GESTOR_ORDENES_SWIFT": str(raiz / "falta.swift")}
                )


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestPuertaDeLasOrdenesDeLaApp(unittest.TestCase):
    """Contrato productor/consumidor entre `OrdenBackend` y la puerta real del CLI.

    El fallo nació de dos tablas editadas por separado: la app emitía
    `magnitude-preflight` y `main()` caía en la ayuda con salida 2. La prueba
    recorre todas las variantes de argv de la tabla Swift y ejecuta `main()` con
    los efectos sustituidos: cualquier deriva en un verbo, suborden o flag falla.
    """

    ANCLAS = {"estado-app", "magnitude-preflight", "artefactos", "documentos", "generar"}

    def setUp(self):
        exigir_aislado()

    def test_toda_orden_de_la_app_esta_aceptada_por_el_cli(self):
        ruta = _ruta_orden_backend()
        plantillas = _plantillas_de_ordenes(ruta)
        variantes = [variante for _, lista in plantillas for variante in lista]
        # Un parser roto no puede validar una tabla vacía o recortada.
        self.assertGreaterEqual(len(plantillas), 50, f"casos leídos en {ruta}: {len(plantillas)}")
        self.assertGreaterEqual(len(variantes), 120, f"variantes leídas en {ruta}: {len(variantes)}")
        primeros = {variante[0][1] for variante in variantes}
        self.assertTrue(self.ANCLAS <= primeros, f"faltan anclas: {sorted(self.ANCLAS - primeros)}")
        violaciones = _verificar_contrato(ruta, Path(CONTROL))
        self.assertEqual(violaciones, [],
                         "la app emite órdenes que el CLI rechaza:\n" + "\n".join(violaciones))

    def test_una_deriva_en_un_token_posterior_no_pasa(self):
        texto = _leer_ordenes(_ruta_orden_backend())
        mutaciones = (
            ('["modelo", "cargar", id, "--json"]', '["modelo", "recargar", id, "--json"]'),
            ('["estado-app", "--json"]', '["estado-app", "--yaml"]'),
        )
        for viejo, nuevo in mutaciones:
            with self.subTest(nuevo=nuevo):
                self.assertIn(viejo, texto)
                with tempfile.TemporaryDirectory() as tmp:
                    ruta = Path(tmp) / "OrdenBackend.swift"
                    ruta.write_text(texto.replace(viejo, nuevo, 1), encoding="utf-8")
                    violaciones = _verificar_contrato(ruta, Path(CONTROL))
                esperado = "recargar" if "recargar" in nuevo else "--yaml"
                self.assertTrue(any(esperado in violacion for violacion in violaciones),
                                f"la deriva {nuevo} pasó desapercibida: {violaciones}")

    def test_magnitude_preflight_sale_0_con_json(self):
        cli = _cargar_cli()
        from gestor_modelos import catalogo_magnitude

        fixture = {"version_contrato": 1, "estado": "pendiente", "modelo_id": "qwen3.8-flash-next",
                   "repositorio": "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF",
                   "cuantizaciones": [], "variante_elegida": None, "detalle": "servicio no disponible"}
        with mock.patch.object(catalogo_magnitude, "preflight", return_value=fixture) as preflight, \
                mock.patch.object(sys, "argv",
                                  [CONTROL, "magnitude-preflight", "qwen3.8-flash-next", "--json"]):
            salida = io.StringIO()
            with mock.patch.object(sys, "stdout", salida):
                codigo = cli.main()
        self.assertEqual(codigo, 0, salida.getvalue())
        preflight.assert_called_once_with("qwen3.8-flash-next")
        self.assertEqual(json.loads(salida.getvalue()), fixture)

    def test_magnitude_preflight_con_id_invalido_sale_1_con_error(self):
        cli = _cargar_cli()
        with mock.patch.object(sys, "argv", [CONTROL, "magnitude-preflight", "no-existe", "--json"]):
            salida = io.StringIO()
            with mock.patch.object(sys, "stdout", salida):
                codigo = cli.main()
        self.assertEqual(codigo, 1, salida.getvalue())
        datos = json.loads(salida.getvalue())
        self.assertEqual(datos["version_contrato"], 1)
        self.assertEqual(datos["error"]["codigo"], "orden")


class CredencialesDoble:
    """Credenciales en memoria: nunca toca el Llavero ni los diálogos."""

    def __init__(self, fallo=None):
        self.fallo = fallo
        self.visto = {}

    def validar_formato(self, cual, valor):
        if not valor.startswith("hf_") or len(valor) < 12:
            raise ValueError("formato")
        return valor

    def vincular(self, cual, comprobar, valor=None):
        self.visto = {"cual": cual, "valor": valor, "comprobar": comprobar}
        usuario = comprobar(valor)
        if self.fallo is not None:
            raise self.fallo
        return f"vinculada ({usuario})"

    def desvincular(self, cual, preguntar=True):
        self.visto = {"cual": cual, "preguntar": preguntar}
        if self.fallo is not None:
            raise self.fallo
        return "desvinculada"

    @staticmethod
    def estado():
        return {"hf": {"vinculada": True, "usuario": "u", "fecha": "2026-11-24"}}


class ProveedorDoble:
    def __init__(self, fallo=None):
        self.fallo = fallo
        self.visto = None

    def whoami(self, token):
        self.visto = token
        if self.fallo is not None:
            raise self.fallo
        return {"usuario": "u"}

    def me(self, token):
        return self.whoami(token)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCuentasJsonDueno(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import app_api

        exigir_aislado()
        self.api = app_api
        self.datos = {
            "version_contrato": 1,
            "proveedor": "hf",
            "token": "hf_TOKEN_SUPER_SECRETO_NO_SALIR",
        }

    def _stdin(self, texto):
        return io.StringIO(texto)

    def test_vincular_valida_formato_y_no_devuelve_token(self):
        cred, proveedor = CredencialesDoble(), ProveedorDoble()
        sal = self.api.cuenta_json(
            ["cuenta", "vincular", "--json-stdin"],
            self._stdin(json.dumps(self.datos)),
            credenciales=cred,
            hf=proveedor,
        )
        self.assertIsNone(sal["error"])
        self.assertTrue(sal["vinculada"])
        self.assertEqual(sal["red"]["proveedores"], ["hf"])
        self.assertTrue(sal["red"]["usa"])
        self.assertEqual(cred.visto["valor"], self.datos["token"])
        self.assertEqual(cred.visto["comprobar"](self.datos["token"]), "u")
        self.assertEqual(proveedor.visto, self.datos["token"])
        self.assertNotIn("SECRETO", json.dumps(sal))

    def test_codigos_fijos_y_mensaje_fijo_sin_str_e(self):
        for fallo, codigo in (
            (ValueError("el token hf_TOKEN_SUPER_SECRETO fue rechazado"), "rechazada"),
            (RuntimeError("OTROS_TOKEN_SECRETO: timeout"), "red"),
        ):
            with self.subTest(codigo=codigo):
                cred, proveedor = (
                    CredencialesDoble(fallo=fallo),
                    ProveedorDoble(fallo=fallo),
                )
                sal = self.api.cuenta_json(
                    ["cuenta", "vincular", "--json-stdin"],
                    self._stdin(json.dumps(self.datos)),
                    credenciales=cred,
                    hf=proveedor,
                )
                self.assertEqual(sal["error"]["codigo"], codigo)
                self.assertNotIn("SECRETO", json.dumps(sal))
                self.assertEqual(
                    sal["error"]["mensaje"], self.api._MENSAJES_CUENTA[codigo]
                )
        sal = self.api.cuenta_json(
            ["cuenta", "vincular", "--json-stdin"],
            self._stdin(json.dumps({**self.datos, "token": "corta"})),
            credenciales=CredencialesDoble(),
            hf=ProveedorDoble(),
        )
        self.assertEqual(sal["error"]["codigo"], "formato")
        sal = self.api.cuenta_json(
            ["cuenta", "vincular", "--json-stdin"],
            self._stdin("x" * (self.api.MAX_STDIN_CUENTA + 1)),
            credenciales=CredencialesDoble(),
            hf=ProveedorDoble(),
        )
        self.assertEqual(sal["error"]["codigo"], "formato")

    def test_desvincular_forma_exacta_sin_dialogo(self):
        cred = CredencialesDoble()
        sal = self.api.cuenta_json(
            ["cuenta", "desvincular", "civitai", "--json"], credenciales=cred
        )
        self.assertIsNone(sal["error"])
        self.assertEqual(cred.visto, {"cual": "civitai", "preguntar": False})
        self.assertFalse(sal["red"]["usa"])

    def test_cli_formas_exactas_van_al_bloque_y_otras_siguen_con_el_dueno(self):
        cli = _cargar_cli()
        exactas = (
            ["cuenta", "vincular", "--json-stdin"],
            ["cuenta", "desvincular", "hf", "--json"],
        )
        marcador = {"version_contrato": 1, "estado": "ok", "error": None}
        for argv in exactas:
            with contextlib.ExitStack() as pila:
                fn = pila.enter_context(
                    mock.patch.object(self.api, "cuenta_json", return_value=marcador)
                )
                pila.enter_context(mock.patch.object(sys, "argv", [CONTROL, *argv]))
                pila.enter_context(mock.patch.object(sys, "stdin", io.StringIO("{}")))
                salida = io.StringIO()
                pila.enter_context(mock.patch.object(sys, "stdout", salida))
                codigo = cli.main()
            self.assertEqual(codigo, 0, salida.getvalue())
            fn.assert_called_once()
            self.assertEqual(fn.call_args.args[0], argv)
        with contextlib.ExitStack() as pila:
            dueño = pila.enter_context(
                mock.patch.object(cli, "ordenes_v2", return_value=0)
            )
            desp = pila.enter_context(
                mock.patch.object(self.api, "despachar", return_value=marcador)
            )
            pila.enter_context(
                mock.patch.object(sys, "argv", [CONTROL, "cuenta", "vincular", "hf"])
            )
            salida = io.StringIO()
            pila.enter_context(mock.patch.object(sys, "stdout", salida))
            self.assertEqual(cli.main(), 0)
            dueño.assert_called_once()
            desp.assert_not_called()


if __name__ == "__main__":
    unittest.main()
