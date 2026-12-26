"""Autopiloto: grafo de dependencias desde el registro y `planificar`, diagnóstico local idempotente (sin red, sin
escrituras, sin arrancar nada), plan con huella estable, una sola confirmación, trabajo padre que reutiliza `motor
instalar` y `plan ejecutar`, un intento por huella y rechazos sin efectos. En un subproceso con GESTOR_PRUEBA;
`planificar`, `motor instalar` y `plan ejecutar` son dobles."""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos import firmas_auto, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
COMMIT = "51383efd921027683c89e5348211d93ff12ac2a8"


def _firma(accion, huella):
    return {"firmante": "operador", "accion": accion, "huella": huella}


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_autopiloto", "-v"], cwd=LIB,
                           capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-b25-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


def propuesta_seedvc(ident):
    return {"estado": "preparado", "motor": ident, "version": "c-51383ef", "commit_esperado": COMMIT,
            "sha256_esperado": None, "artefacto": "seed-vc-c-51383ef", "bytes_artefacto": 0,
            "destino": {"ruta": f"{rutas.NVME_PRUEBAS}/runtimes/{ident}"},
            "dependencias": {"politica": "uv …", "corte": "2026-11-25T00:00:00Z", "python": "3.12",
                             "requisitos": ["torch==2.8.0"], "sdist_permitidos": [{"paquete": "argbind"}]},
            "confirmacion": {"requerida": True, "huella": "h9", "confirmado": False}}


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestAutopiloto(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import autopiloto, motores, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.ap, self.m = autopiloto, motores
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        from gestor_modelos import firmas
        from gestor_modelos.pruebas import _nvme_simulado
        # `_firma_clave.registrar` resuelve la raíz de ranuras y sondearía el volumen real.
        _nvme_simulado.sustituir_deteccion(self, _nvme_simulado.volumen_simulado(self))
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        from gestor_modelos.pruebas import _nvme_simulado
        # `_firma_clave.registrar` resuelve la raíz de ranuras y sondearía el volumen real.
        _nvme_simulado.sustituir_deteccion(self, _nvme_simulado.volumen_simulado(self))
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        # Los intentos de huella son estado del sandbox compartido entre pruebas del módulo.
        autopiloto.util.guardar_json(autopiloto._dir("intentos.json"), {}, 0o600)
        for objetivo in ("urllib.request.urlopen",):
            p = mock.patch(objetivo, side_effect=AssertionError("sin red real"))
            p.start()
            self.addCleanup(p.stop)
        p = parches_motores.parchear(motores, "instalado", lambda i: i in ("comfyui", "mlx-audio"))
        p.start()
        self.addCleanup(p.stop)
        # El registro vivo veta Seed-VC (`bloqueo`), así que el Autopiloto la daría por `incompatible` antes de
        # mirar el espacio y estas pruebas —que ejercitan la mecánica del plan, no el veto— dejarían de ver lo que
        # miden. Se captura el registro real y se le quita el `bloqueo`; el veto tiene su propia prueba aquí
        # (`test_el_veto_de_seed_vc_bloquea_el_plan_con_el_registro_real`) y en `test_seedvc`.
        self.registro_real = motores.registro()
        sin_veto = {k: ({**v, "bloqueo": None} if isinstance(v, dict) else v) for k, v in self.registro_real.items()}
        p = parches_motores.parchear(motores, "registro", lambda: sin_veto)
        p.start()
        self.addCleanup(p.stop)

    def _conf(self, huella):
        """Confirmación firmada para `autopiloto.ejecutar` (patrón Clave/firma)."""
        from gestor_modelos import firmas
        return _firma_clave.confirmacion(firmas, self.clave, "autopiloto.ejecutar", huella)

    def obj(self, tipo, ident):
        return {"version_contrato": 1, "objetivo": {"tipo": tipo, "id": ident}}

    # ── objetivo ─────────────────────────────────────────────────────────────────────────────────────────────────
    def test_solo_ids_de_los_registros(self):
        for malo in ({"tipo": "motor", "id": "/bin/rm"}, {"tipo": "motor", "id": "rm -rf ~"},
                     {"tipo": "motor", "id": "https://x.example/a"}, {"tipo": "motor", "id": "no-existe"},
                     {"tipo": "archivo", "id": "x"}, {"tipo": "modelo", "id": "hf:../../etc"},
                     {"tipo": "motor", "id": "comfyui", "orden": "chmod -R 777 /"}):
            d = self.ap.diagnosticar({"version_contrato": 1, "objetivo": malo})
            self.assertIsNotNone(d["error"], malo)
            self.assertIn(self.ap.plan({"version_contrato": 1, "objetivo": malo})["estado"], ("error",), malo)
        self.assertEqual(self.ap.objetivo_de(self.obj("motor", "embeddinggemma"))["id"], "egemma")   # alias `motores`
        self.assertEqual(self.ap.objetivo_de(self.obj("motor", "seed-vc"))["tipo"], "runtime_dedicado")

    # ── grafo ────────────────────────────────────────────────────────────────────────────────────────────────────
    def test_grafo_de_un_runtime_dedicado(self):
        g = self.ap.grafo({"tipo": "runtime_dedicado", "id": "seed-vc"}, b9=propuesta_seedvc)
        tipos = sorted(e["tipo"] for e in g["elementos"])
        self.assertEqual(tipos, ["componente"] * 4 + ["entorno", "motor", "prueba"])
        motor = next(e for e in g["elementos"] if e["tipo"] == "motor")
        self.assertEqual((motor["version"], motor["origen"]["revision"]), ("c-51383ef", COMMIT))
        ent = next(e for e in g["elementos"] if e["tipo"] == "entorno")
        self.assertTrue(ent["estimado"])
        self.assertEqual(ent["sdist_permitidos"], [{"paquete": "argbind"}])
        self.assertIn({"de": "motor:seed-vc", "a": "entorno:seed-vc", "relacion": "requiere"}, g["dependencias"])
        self.assertEqual(g["bloqueos"], [])

    def test_bloqueos_sin_inventar_versiones(self):
        casos = {"yue": "sin_origen_verificado", "whisper-cpp": "sin_origen_verificado",
                 "egemma": "servicio_externo", "laya-mlx": "servicio_externo",
                 "rvc": "incompatible"}
        with parches_motores.parchear(self.m, "instalado", lambda i: False):
            for ident, causa in casos.items():
                g = self.ap.grafo({"tipo": "motor", "id": ident}, b9=lambda i: self.fail("no se pide propuesta de instalación"))
                self.assertEqual([b["codigo"] for b in g["bloqueos"]], [causa], ident)

    def test_acestep_instalable_entra_por_b9(self):
        """ACE-Step deja de ser «sin versión» y el Autopiloto pide su propuesta real a `motor
        instalar`."""
        self.assertEqual(self.ap.estado_origen("acestep")[0], "fijable")
        prop = {"estado": "preparado", "motor": "acestep", "version": "v0.1.8", "commit_esperado": "a" * 40,
                "sha256_esperado": None, "artefacto": "ACE-Step-1.5-v0.1.8", "bytes_artefacto": 0,
                "destino": {"ruta": self.m.carpeta("acestep")},
                "dependencias": {"politica": "uv export --frozen", "corte": "2026-11-26T00:00:00Z",
                                 "python": "3.12", "lock": "uv.lock"}}
        g = self.ap.grafo({"tipo": "motor", "id": "acestep"}, b9=lambda i: dict(prop))
        self.assertEqual(g["bloqueos"], [])
        ids = [e["id"] for e in g["elementos"]]
        self.assertIn("motor:acestep", ids)
        self.assertIn("entorno:acestep", ids)
        self.assertIn("prueba:acestep", ids)
        entorno = next(e for e in g["elementos"] if e["id"] == "entorno:acestep")
        self.assertIn("uv export", entorno["verificacion"])

    def test_ciclos(self):
        self.assertTrue(self.ap.ciclos([{"de": "a", "a": "b"}, {"de": "b", "a": "a"}]))
        self.assertEqual(self.ap.ciclos([{"de": "a", "a": "b"}, {"de": "b", "a": "c"}]), [])

    def test_modelo_nuevo_por_b2_con_su_motor(self):
        def b2(entrada):
            return {"estado": "listo", "referencia": {"hf": {"repo": entrada["repo"], "revision": "a" * 40}},
                    "archivos": [{"ruta": "model.safetensors", "sha256": "b" * 64, "bytes": 10, "principal": True}],
                    "destino": {"ruta": f"{rutas.NVME}/huggingface/hub", "bytes_necesarios": 10},
                    "motor": {"id": "mlx-audio"}, "plan_id": "p", "huella": "h"}
        g = self.ap.grafo({"tipo": "modelo", "id": "hf:mlx-community/Kokoro-82M-bf16"}, b2=b2)
        modelo = g["elementos"][0]
        self.assertEqual((modelo["tipo"], modelo["origen"]["sha256"], modelo["reutilizado"]), ("modelo", "b" * 64, False))
        self.assertIn({"de": modelo["id"], "a": "motor:mlx-audio", "relacion": "requiere"}, g["dependencias"])
        sin = self.ap.grafo({"tipo": "modelo", "id": "hf:org/x"}, b2=lambda e: {**b2(e), "estado": "no_disponible",
                                                                              "error": {"codigo": "sin_motor", "mensaje": "x"},
                                                                              "motor": {"id": None}})
        self.assertIn("sin_motor", [b["codigo"] for b in sin["bloqueos"]])

    # ── plan y huella ────────────────────────────────────────────────────────────────────────────────────────────
    def test_plan_con_huella_estable_y_pasos_en_orden(self):
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            a = self.ap.plan(self.obj("runtime_dedicado", "seed-vc"), b9=propuesta_seedvc)
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 700 * 1024 ** 3})()):
            b = self.ap.plan(self.obj("runtime_dedicado", "seed-vc"), b9=propuesta_seedvc)
        self.assertEqual((a["estado"], a["huella"]), ("listo", b["huella"]))          # los bytes libres no cambian la huella
        self.assertNotEqual(a["plan_id"], b["plan_id"])
        self.assertEqual([p["accion"] for p in a["pasos"]], ["instalar_motor"] + ["descargar"] * 4 + ["comprobar"])
        self.assertTrue(a["requiere_confirmacion"] and a["reversible"])
        claves = {"version_contrato", "estado", "plan_id", "huella", "capturado", "objetivo", "accion", "elementos",
                  "dependencias", "pasos", "pendientes", "sin_cambios", "bytes", "efectos", "precondiciones", "bloqueos",
                  "reversible", "requiere_confirmacion", "error"}
        self.assertEqual(set(a), claves)
        self.assertTrue(a["bytes"]["estimados"])
        self.assertEqual([p["id"].split(":")[0] for p in a["pendientes"]], ["motor", "entorno"] + ["componente"] * 4)
        self.assertEqual(sum(p["bytes"] for p in a["pendientes"]), a["bytes"]["descarga"])
        self.assertIsNone(a["sin_cambios"])

    def test_un_plan_sin_nada_que_instalar_lo_dice(self):
        completo = {"elementos": [{"id": "motor:x", "tipo": "motor", "reutilizado": True, "bytes_descarga": 0,
                                   "bytes_instalados": 0, "estimado": False, "destino": None}],
                    "dependencias": [], "bloqueos": []}
        with mock.patch.object(self.ap, "grafo", lambda *a, **k: completo), \
                parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            plan = self.ap.plan(self.obj("motor", "comfyui"))
        self.assertEqual((plan["pendientes"], plan["requiere_confirmacion"]), ([], False))
        self.assertIn("comfyui", plan["sin_cambios"])

    def test_sin_volumen_o_sin_espacio_bloquea(self):
        # El volumen se exige por el DESTINO real. Solo bloquea si lo que se instala vive dentro de él; el caso de
        # un motor en el disco del Mac con el volumen caído está en `test_destino_del_motor`.
        destino_en_volumen = f"{rutas.NVME}/runtimes/seed-vc"

        def propuesta_en_el_volumen(ident):
            return {**propuesta_seedvc(ident), "destino": {"ruta": destino_en_volumen}}

        with parches_motores.parchear(self.m, "nvme_montado", lambda: False):
            self.assertEqual(self.ap.plan(self.obj("runtime_dedicado", "seed-vc"),
                                          b9=propuesta_en_el_volumen)["error"]["codigo"], "volumen_no_montado")
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 1024 ** 3})()):
            p = self.ap.plan(self.obj("runtime_dedicado", "seed-vc"), b9=propuesta_seedvc)
        self.assertEqual((p["estado"], p["error"]["codigo"]), ("bloqueado", "sin_espacio"))

    def test_prueba_sin_bytes_ni_destino_no_aporta_grupo_de_disco(self):
        """El elemento prueba (humo) no descarga ni escribe pesos: sin bytes ni destino no pide espacio a ningún
        disco. Si los tuviera, seguiría contando como cualquier escritura."""
        humo = {"tipo": "prueba", "id": "prueba:x", "reutilizado": False, "destino": None,
                "bytes_descarga": 0, "bytes_instalados": 0}
        with parches_motores.parchear(self.m, "nvme_montado", lambda: False):
            self.assertEqual(self.ap._discos_de_medida({"elementos": [dict(humo)]}), [])
            con_bytes = {**humo, "destino": None, "bytes_descarga": 1}
            grupos = self.ap._discos_de_medida({"elementos": [con_bytes]})
        self.assertEqual([(gr["disco"], gr["elementos"]) for gr in grupos], [(None, ["prueba:x"])])

    def test_pesos_sin_volumen_siguen_bloqueando(self):
        """Quitar el grupo del humo no exime a los pesos: sin volumen de datos el plan sigue bloqueado."""
        peso = {"tipo": "componente", "id": "componente:org/repo@aaaaaaaa", "reutilizado": False,
                "destino": f"{rutas.NVME}/huggingface/hub/models--org--repo/snapshots/aaaa", "bytes_descarga": 1024,
                "bytes_instalados": 0}
        with parches_motores.parchear(self.m, "nvme_montado", lambda: False):
            grupos = self.ap._discos_de_medida({"elementos": [peso]})
            plan = self.ap.plan(self.obj("runtime_dedicado", "seed-vc"), b9=propuesta_seedvc)
        self.assertEqual([(gr["disco"], gr["elementos"]) for gr in grupos], [(None, [peso["id"]])])
        self.assertEqual((plan["estado"], plan["error"]["codigo"]), ("bloqueado", "volumen_no_montado"))
        self.assertIn("No encuentro la carpeta de modelos en este Mac", plan["precondiciones"][0]["detalle"])
        self.assertTrue(plan["precondiciones"][0]["detalle"].startswith("componente:"))

    def test_sin_espacio_es_lo_que_bloquea_con_el_registro_sin_veto(self):
        """Con el registro real (Seed-VC vetada) el plan cae por la incompatibilidad; el caso de «sin espacio» solo se
        mide con la entrada sin `bloqueo`, que es lo que hace `test_sin_volumen_o_sin_espacio`."""
        with parches_motores.parchear(self.m, "registro", lambda: self.registro_real), \
                parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 1024 ** 3})()):
            p = self.ap.plan(self.obj("runtime_dedicado", "seed-vc"), b9=propuesta_seedvc)
        self.assertEqual((p["estado"], p["error"]["codigo"]), ("bloqueado", "incompatible"))
        self.assertIn("motor:seed-vc", [b["elemento"] for b in p["bloqueos"]])

    # ── diagnóstico ──────────────────────────────────────────────────────────────────────────────────────────────
    def test_diagnostico_idempotente_sin_red_ni_procesos(self):
        with mock.patch("subprocess.run", side_effect=AssertionError("sin procesos")), \
                mock.patch("subprocess.Popen", side_effect=AssertionError("sin procesos")):
            a = self.ap.diagnosticar(self.obj("runtime_dedicado", "seed-vc"))
            b = self.ap.diagnosticar(self.obj("runtime_dedicado", "seed-vc"))
        self.assertEqual({k: v for k, v in a.items() if k != "capturado"}, {k: v for k, v in b.items() if k != "capturado"})
        self.assertEqual((a["estado"], a["causa"]["codigo"], a["reparable"]), ("faltante", "faltante", True))
        servicio = self.ap.diagnosticar(self.obj("motor", "egemma"), salud=lambda u: {"status": "ok"})
        self.assertEqual(servicio["reparable"], False)
        ace = self.ap.diagnosticar(self.obj("motor", "acestep"))
        self.assertEqual((ace["estado"], ace["causa"]["codigo"], ace["reparable"]), ("faltante", "faltante", True))
        self.assertEqual(self.ap.diagnosticar(self.obj("motor", "yue"))["causa"]["codigo"], "sin_origen_verificado")

    def test_reparar_solo_lo_registrado(self):
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            r = self.ap.reparar({**self.obj("runtime_dedicado", "seed-vc"), "causa_id": "faltante"}, b9=propuesta_seedvc)
            self.assertEqual(r["estado"], "listo")
            self.assertEqual(self.ap.reparar({**self.obj("runtime_dedicado", "seed-vc"), "causa_id": "otra"})["estado"],
                             "obsoleto")
            e = self.ap.reparar({**self.obj("motor", "yue"), "causa_id": "sin_origen_verificado"})
        self.assertEqual(e["estado"], "bloqueado")
        self.assertIn("No hay una reparación automática", e["error"]["mensaje"])
        self.assertEqual(self.ap.reparar({**self.obj("motor", "comfyui"), "causa_id": "x", "borrar": True})["error"]["codigo"],
                         "entrada")

    # ── ejecutar ─────────────────────────────────────────────────────────────────────────────────────────────────
    def preparar_plan(self):
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            return self.ap.plan(self.obj("runtime_dedicado", "seed-vc"), b9=propuesta_seedvc)

    def test_ejecutar_exige_confirmacion_y_detecta_obsoleto(self):
        p = self.preparar_plan()
        lanzados = []
        base = {"plan_id": p["plan_id"], "huella": p["huella"]}
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            self.assertEqual(self.ap.ejecutar({**base, "confirmacion": {"confirmado": False, "huella": p["huella"]}},
                                              b9=propuesta_seedvc, lanzar=lanzados.append)["error"]["codigo"], "confirmacion")
            self.assertEqual(self.ap.ejecutar({**base, "confirmacion": {"confirmado": True, "huella": "otra"}},
                                              b9=propuesta_seedvc, lanzar=lanzados.append)["error"]["codigo"], "confirmacion")
            cambiada = lambda i: {**propuesta_seedvc(i), "commit_esperado": "c" * 40}
            self.assertEqual(self.ap.ejecutar({**base, "confirmacion": self._conf(p["huella"])},
                                              b9=cambiada, lanzar=lanzados.append)["estado"], "obsoleto")
            otro = self.ap.ejecutar({**base, "tipo": "migracion", "confirmacion": self._conf(p["huella"])},
                                    b9=propuesta_seedvc, lanzar=lanzados.append)
            self.assertEqual(otro["error"]["codigo"], "plan")       # quien pide mover los motores no instala otra cosa
            self.assertEqual(lanzados, [])                                          # nada se lanzó ni se escribió
            sal = self.ap.ejecutar({**base, "confirmacion": self._conf(p["huella"])},
                                   b9=propuesta_seedvc, lanzar=lanzados.append)
        self.assertEqual((sal["estado"], sal["tipo"], lanzados), ("aceptado", "autopiloto", [sal["job_id"]]))

    def test_trabajo_padre_usa_b9_y_b8_y_un_solo_intento(self):
        p = self.preparar_plan()
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            sal = self.ap.ejecutar({"plan_id": p["plan_id"], "huella": p["huella"],
                                    "confirmacion": self._conf(p["huella"])},
                                   b9=propuesta_seedvc, lanzar=lambda j: None)
        confirmadas, firmas_b9, descargas = [], [], []
        with mock.patch("gestor_modelos.firmas_auto.firmar", _firma), \
                parches_motores.multiple(self.m, versiones_malas=lambda _i: set(), _vetada=lambda *a, **k: False,
                                    _veto_cve=lambda _i, _v: None, canal=lambda _o: None):

            def b9_iniciar(datos):
                confirmadas.append(datos["confirmacion"]["confirmado"])
                firmas_b9.append(datos["confirmacion"]["firma"])
                return {"estado": "completado", "job_id": "b9job"}

            def b2(entrada):
                snap_rev = next(b["commit"] for b in self.m.registro()["seed-vc"]["pesos"] if b["repo"] == entrada["repo"])
                return {"estado": "listo", "referencia": {"hf": {"repo": entrada["repo"], "revision": snap_rev}},
                        "plan_id": "pb2", "huella": "hb2", "archivos": []}

            def b8(plan_id, datos):
                descargas.append(datos["confirmacion"])
                return {"job_id": f"b8{len(descargas)}"}
            with mock.patch.object(self.ap, "diagnosticar", lambda d: {"estado": "correcto", "causa": None}):
                fin = self.ap.ejecutar_trabajo(sal["job_id"], b2=b2, b9=propuesta_seedvc, b9_iniciar=b9_iniciar,
                                               b8_ejecutar=b8, estado_b8=lambda j: {"estado": "completado"})
        est = self.ap.estado_trabajo(sal["job_id"])
        self.assertEqual((fin["estado"], est["estado"], confirmadas, len(descargas)), ("completado", "completado", [True], 4))
        self.assertEqual([h["via"] for h in est["hijos"]], ["B9", "B8", "B8", "B8", "B8"])
        # La confirmación de `motor instalar` y de cada descarga lleva la firma del operador sobre su
        # acción y huella.
        self.assertEqual(firmas_b9, [_firma("motor.instalar", "h9")])
        self.assertEqual([d["firma"] for d in descargas], [_firma("plan.ejecutar", "hb2")] * 4)
        # Un fallo: la huella queda intentada y no se vuelve a ejecutar sola.
        p2 = self.preparar_plan()
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            s2 = self.ap.ejecutar({"plan_id": p2["plan_id"], "huella": p2["huella"],
                                   "confirmacion": self._conf(p2["huella"])},
                                  b9=propuesta_seedvc, lanzar=lambda j: None)
        with mock.patch("gestor_modelos.firmas_auto.firmar", _firma), \
                parches_motores.multiple(self.m, versiones_malas=lambda _i: set(), _vetada=lambda *a, **k: False,
                                    _veto_cve=lambda _i, _v: None, canal=lambda _o: None):
            fin2 = self.ap.ejecutar_trabajo(s2["job_id"], b9=propuesta_seedvc,
                                            b9_iniciar=lambda d: {"estado": "fallido", "error": {"mensaje": "humo"}})
        self.assertEqual(fin2["estado"], "fallido")
        self.assertEqual(self.ap.estado_trabajo(s2["job_id"])["rollback"]["disponible"], True)
        p3 = self.preparar_plan()
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            s3 = self.ap.ejecutar({"plan_id": p3["plan_id"], "huella": p3["huella"],
                                   "confirmacion": self._conf(p3["huella"])},
                                  b9=propuesta_seedvc, lanzar=lambda j: None)
        self.assertEqual(s3["error"]["codigo"], "ya_intentado")

    def test_firmador_ausente_termina_con_motivo_y_sin_efectos(self):
        """Sin firmador de operador el trabajo termina con su motivo; el motor no se instala y la
        descarga tampoco se lanza."""
        p = self.preparar_plan()
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            sal = self.ap.ejecutar({"plan_id": p["plan_id"], "huella": p["huella"],
                                    "confirmacion": self._conf(p["huella"])},
                                   b9=propuesta_seedvc, lanzar=lambda j: None)
        lanzados = []
        # Las guardas las cubre test_d2; seed-vc es «fijado» en el registro real y las bloquearía antes de
        # la firma. Aquí se neutralizan para medir el motivo del firmador ausente.
        with parches_motores.multiple(self.m, versiones_malas=lambda _i: set(), _vetada=lambda *a, **k: False,
                                 _veto_cve=lambda _i, _v: None, canal=lambda _o: None), \
                mock.patch.object(self.ap, "diagnosticar", lambda d: {"estado": "correcto", "causa": None}):
            fin = self.ap.ejecutar_trabajo(sal["job_id"], b9=propuesta_seedvc,
                                           b8_ejecutar=lambda plan_id, datos: lanzados.append(plan_id),
                                           estado_b8=lambda j: {"estado": "completado"})
        self.assertEqual(fin["estado"], "fallido")
        self.assertEqual(self.ap.estado_trabajo(sal["job_id"])["error"]["mensaje"],
                         "el firmador de operador no está disponible en este Mac")
        self.assertEqual(lanzados, [])

    def test_firma_de_brida_valida_en_los_dias(self):
        """Con la clave de Brida registrada, la confirmación que sella «autopiloto.ejecutar» es válida
        el 26 (compatibilidad) y el 27 (obligatoria); una confirmación de otra huella se rechaza sin
        efectos."""
        import datetime
        from gestor_modelos import firmas_nucleo
        p = self.preparar_plan()
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            for dia in (26, 27):
                self.ap.util.guardar_json(self.ap._dir("intentos.json"), {}, 0o600)
                with mock.patch.object(firmas_nucleo, "_ahora",
                                       lambda d=dia: datetime.datetime(2026, 12, d, tzinfo=datetime.timezone.utc)):
                    conf = self._conf(p["huella"])
                    sal = self.ap.ejecutar({"plan_id": p["plan_id"], "huella": p["huella"],
                                            "confirmacion": conf},
                                           b9=propuesta_seedvc, lanzar=lambda j: None)
                    self.assertEqual(sal["estado"], "aceptado", (dia, sal))
                    otra = self._conf("c" * 64)
                    self.assertEqual(self.ap.ejecutar({"plan_id": p["plan_id"], "huella": p["huella"],
                                                      "confirmacion": otra},
                                                     b9=propuesta_seedvc, lanzar=lambda j: None)["error"]["codigo"],
                                     "confirmacion")

    def test_propuesta_b9_sin_confirmacion_termina_con_motivo_no_keyerror(self):
        # Si la propuesta de `motor instalar` no trae «confirmacion», la huella sale vacía y `firmar` la
        # rechaza con motivo claro; el trabajo termina «fallido» con ese motivo, no con un KeyError sin causa.
        from gestor_modelos import motores
        p = self.preparar_plan()
        with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
            sal = self.ap.ejecutar({"plan_id": p["plan_id"], "huella": p["huella"],
                                    "confirmacion": self._conf(p["huella"])},
                                   b9=propuesta_seedvc, lanzar=lambda j: None)
        sin_conf = lambda i: {k: v for k, v in propuesta_seedvc(i).items() if k != "confirmacion"}
        with parches_motores.multiple(motores, versiones_malas=lambda _i: set(), _vetada=lambda *a, **k: False,
                                 _veto_cve=lambda _i, _v: None, canal=lambda _o: None), \
                mock.patch.object(self.ap, "diagnosticar", lambda d: {"estado": "correcto", "causa": None}):
            fin = self.ap.ejecutar_trabajo(sal["job_id"], b9=sin_conf)
        self.assertEqual(fin["estado"], "fallido")
        self.assertIn("la huella está vacía", self.ap.estado_trabajo(sal["job_id"])["error"]["mensaje"])

    def test_propuesta_vetada_o_congelada_o_fijada_no_se_reinstala(self):
        # La propuesta fresca del autopiloto se re-deriva antes de firmar: versión vetada o con
        # CVE, canal fijado o congelado terminan el trabajo «fallido» con su motivo; no se firma ni se instala.
        from gestor_modelos import motores
        p = self.preparar_plan()
        casos = {
            "vetada": ("vetada o con CVE", lambda *a, **k: True, lambda _i, _v: None, lambda _o: None),
            "cve": ("vetada o con CVE", lambda *a, **k: False, lambda _i, _v: "cve-2026-0001", lambda _o: None),
            "fijado": ("está fijado", lambda *a, **k: False, lambda _i, _v: None,
                       lambda _o: motores.CANAL_FIJADA),
            "congelado": ("está congelado", lambda *a, **k: False, lambda _i, _v: None,
                          lambda _o: motores.CANAL_CONGELADA),
        }
        for nombre, (fragmento, vetada, cve, canal) in casos.items():
            with self.subTest(nombre):
                self.ap.util.guardar_json(self.ap._dir("intentos.json"), {}, 0o600)
                with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                        mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
                    p = self.ap.plan(self.obj("runtime_dedicado", "seed-vc"), b9=propuesta_seedvc)
                    sal = self.ap.ejecutar({"plan_id": p["plan_id"], "huella": p["huella"],
                                            "confirmacion": self._conf(p["huella"])},
                                           b9=propuesta_seedvc, lanzar=lambda j: None)
                with parches_motores.multiple(motores, versiones_malas=lambda _i: set(), _vetada=vetada,
                                         _veto_cve=cve, canal=canal), \
                        mock.patch("gestor_modelos.firmas_auto.firmar") as firmar, \
                        mock.patch.object(self.ap, "diagnosticar", lambda d: {"estado": "correcto", "causa": None}):
                    fin = self.ap.ejecutar_trabajo(sal["job_id"], b9=propuesta_seedvc)
                self.assertEqual(fin["estado"], "fallido")
                self.assertIn(fragmento, self.ap.estado_trabajo(sal["job_id"])["error"]["mensaje"])
                firmar.assert_not_called()

    def test_autopiloto_firma_b9_y_b8_que_firmas_verificar_acepta(self):
        # Los pasos automáticos del autopiloto (`motor instalar` «motor.instalar» y `plan ejecutar`
        # «plan.ejecutar») sellan con el firmador falso de operador (formato real) y sus firmas las acepta
        # `firmas.verificar` real el 26 y el 27. Los ejecutores inyectados hacen la verificación REAL (no la
        # sustituyen). La clave de operador se registra sin borrar la de Brida del setUp (la confirmación de
        # `ejecutar` la sigue usando).
        import datetime
        from gestor_modelos import firmas, firmas_nucleo
        firma_dir = tempfile.mkdtemp(prefix="firma-b3-ap-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, firma_dir, True)
        carpeta_op = os.path.join(firma_dir, "operador")
        os.makedirs(carpeta_op, exist_ok=True)
        clave_op = _firma_clave.Clave(carpeta_op)
        _firma_clave.registrar_operador(firmas, clave_op)
        firmador = _firma_clave.firmador_operador(firma_dir, clave_op)
        veredas = {"b9": [], "b8": []}

        def b9_iniciar(datos):
            conf = datos.get("confirmacion") or {}
            error = firmas.verificar(conf, accion="motor.instalar", huella=conf.get("huella"))
            veredas["b9"].append(error)
            return ({"estado": "fallido", "error": {"codigo": "firma", "mensaje": error["mensaje"]}}
                    if error else {"estado": "completado", "job_id": "b9job"})

        def b2(entrada):
            snap_rev = next(b["commit"] for b in self.m.registro()["seed-vc"]["pesos"]
                            if b["repo"] == entrada["repo"])
            return {"estado": "listo", "referencia": {"hf": {"repo": entrada["repo"], "revision": snap_rev}},
                    "plan_id": "pb2", "huella": "hb2", "archivos": []}

        def b8_ejecutar(plan_id, datos):
            conf = datos.get("confirmacion") or {}
            error = firmas.verificar(conf, accion="plan.ejecutar", huella=conf.get("huella"))
            veredas["b8"].append(error)
            return {"job_id": f"b8{len(veredas['b8'])}"}

        for dia in (26, 27):
            with self.subTest(dia):
                self.ap.util.guardar_json(self.ap._dir("intentos.json"), {}, 0o600)
                with parches_motores.parchear(self.m, "nvme_montado", lambda: True), \
                        mock.patch("shutil.disk_usage", lambda r: type("U", (), {"free": 900 * 1024 ** 3})()):
                    p = self.ap.plan(self.obj("runtime_dedicado", "seed-vc"), b9=propuesta_seedvc)
                    sal = self.ap.ejecutar({"plan_id": p["plan_id"], "huella": p["huella"],
                                            "confirmacion": self._conf(p["huella"])},
                                           b9=propuesta_seedvc, lanzar=lambda j: None)
                veredas["b9"].clear()
                veredas["b8"].clear()
                with parches_motores.multiple(self.m, versiones_malas=lambda _i: set(), _vetada=lambda *a, **k: False,
                                         _veto_cve=lambda _i, _v: None, canal=lambda _o: None), \
                        mock.patch.object(firmas_nucleo, "_ahora",
                                          lambda d=dia: datetime.datetime(2026, 12, d, tzinfo=datetime.timezone.utc)), \
                        mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", firmador), \
                        mock.patch.dict(os.environ, _firma_clave.entorno_firmador(clave_op, firmas.PREFIJO_OPERADOR, dia)), \
                        mock.patch.object(self.ap, "diagnosticar", lambda d: {"estado": "correcto", "causa": None}):
                    fin = self.ap.ejecutar_trabajo(sal["job_id"], b2=b2, b9=propuesta_seedvc,
                                                   b9_iniciar=b9_iniciar, b8_ejecutar=b8_ejecutar,
                                                   estado_b8=lambda j: {"estado": "completado"})
                self.assertEqual(fin["estado"], "completado", (dia, fin))
                self.assertEqual(veredas["b9"], [None], (dia, veredas["b9"]))
                self.assertTrue(veredas["b8"] and all(e is None for e in veredas["b8"]),
                                (dia, veredas["b8"]))

        # La firma queda atada a la acción y la huella con que se sella. Una firma de otra acción u
        # otra huella la rechaza `firmas.verificar` y el efecto no llega a instalarse.
        with self.subTest("h8_firma_de_otra_accion_u_otra_huella"), \
                mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", firmador), \
                mock.patch.object(firmas_nucleo, "_ahora",
                                  lambda: datetime.datetime(2026, 12, 27, tzinfo=datetime.timezone.utc)), \
                mock.patch.dict(os.environ, _firma_clave.entorno_firmador(clave_op, firmas.PREFIJO_OPERADOR, 27)):
            huella_h8 = "h9"
            # Otra acción: sellada «plan.ejecutar», la pedida «motor.instalar» la rechaza.
            conf_otra_accion = {"confirmado": True, "huella": huella_h8,
                                "firma": firmas_auto.firmar("plan.ejecutar", huella_h8)}
            self.assertIsNotNone(firmas.verificar(conf_otra_accion, accion="motor.instalar", huella=huella_h8))
            # Otra huella: sellada para «h9», otra huella la rechaza.
            conf_otra_huella = {"confirmado": True, "huella": huella_h8,
                                "firma": firmas_auto.firmar("motor.instalar", huella_h8)}
            self.assertIsNotNone(firmas.verificar(conf_otra_huella, accion="motor.instalar", huella="h9x"))
            # El efecto `motor instalar` con firma inválida rechaza: la
            # instalación no arranca.
            veredas["b9"].clear()
            self.assertEqual(b9_iniciar({"confirmacion": conf_otra_accion})["estado"], "fallido")

    def test_logs_acotados_y_despacho(self):
        from gestor_modelos import app_api
        self.assertEqual(self.ap.leer_logs_acotados({**self.obj("motor", "comfyui"), "max_registros": 500})["error"]["codigo"],
                         "entrada")
        self.assertEqual(self.ap.leer_logs_acotados({**self.obj("motor", "comfyui"), "ruta": "/etc/passwd"})["error"]["codigo"],
                         "entrada")
        self.assertIsNone(self.ap.leer_logs_acotados(self.obj("motor", "comfyui"))["error"])
        # Revisión de seguridad: un job_id de otro objetivo no devuelve nada (antes devolvía cualquier trabajo).
        from gestor_modelos import trabajos
        ajeno = trabajos.registrar("generar", {"receta": {"motor_id": "mflux"}, "error": {"mensaje": "ajeno"}})
        suyo = trabajos.registrar("generar", {"receta": {"motor_id": "comfyui"}})
        self.assertEqual(self.ap.leer_logs_acotados({**self.obj("motor", "comfyui"), "job_id": ajeno["id"]})["registros"], [])
        self.assertEqual([x["job_id"] for x in self.ap.leer_logs_acotados({**self.obj("motor", "comfyui"),
                                                                         "job_id": suyo["id"]})["registros"]], [suyo["id"]])
        r = app_api.despachar(["autopiloto", "estado", "--json"])
        self.assertEqual((r["version_contrato"], r["error"]), (1, None))
        self.assertTrue(any(m["motor"] == "comfyui" for m in r["migraciones_pendientes"]))


if __name__ == "__main__":
    unittest.main()
