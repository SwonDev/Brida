"""Actualización por elemento (motores, runtimes, nodos y modelos) con canal y snapshot.

Todo corre en el sandbox de `GESTOR_PRUEBA`; los repositorios de nodos son git locales (sin red) y lo que
saldría a la red se inyecta. La prueba central es la del criterio: un fallo de humo revierte solo y deja el
estado anterior, y el snapshot existe antes del cambio.
"""
from __future__ import annotations

import base64
import datetime
import io
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from types import SimpleNamespace

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave, _origen  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores


def _accion_firma(prep: dict) -> str:
    """La acción de firma que `aplicar`/`canal` verificarán para esta preparación (misma regla que el producto)."""
    categoria, accion = prep.get("categoria"), prep.get("accion")
    if accion == "canal":
        return "actualizaciones.politica"
    if accion == "revertir":
        if categoria == "motor":
            return "motor.revertir"
        if categoria == "modelo":
            return "actualizar_modelo.revertir"
        return "actualizaciones.revertir"
    if categoria == "motor":
        return "motor.instalar"
    if categoria == "modelo":
        return "actualizar_modelo.ejecutar"
    if categoria == "nodo":
        return "actualizaciones.nodo"
    return "actualizaciones.runtime"


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        base = rutas.NVME_PRUEBAS
        sandbox = tempfile.mkdtemp(prefix="gestor-r406a-", dir=base)
        self.addCleanup(shutil.rmtree, sandbox, True)
        # El volumen sintético va por la vía oficial (`GESTOR_PRUEBA_RAIZ`), que `rutas` valida como subcarpeta
        # del sandbox antes de asignarlo: el registro de firmas exige `exigir_nvme()`.
        volumen = os.path.join(sandbox, "volumen")
        os.makedirs(volumen, exist_ok=True)
        entorno = {**os.environ, "GESTOR_PRUEBA": sandbox, "GESTOR_PRUEBA_RAIZ": volumen,
                   "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"}
        # El subproceso recibe siempre un HOME propio dentro del sandbox, también cuando el
        # proceso padre ya se ejecuta con un HOME temporal.
        entorno["HOME"] = os.path.join(sandbox, "home")
        os.makedirs(entorno["HOME"], exist_ok=True)
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_elementos", "-v"],
                           cwd=LIB, capture_output=True, text=True, env=entorno)
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-4000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


def git(*args, cwd=None):
    r = subprocess.run(["git", "-c", "user.name=Prueba", "-c", "user.email=prueba@example.invalid",
                        "-c", "init.defaultBranch=main", "-c", "core.hooksPath=/dev/null", *args],
                       cwd=cwd, capture_output=True, text=True)
    if r.returncode != 0:
        raise AssertionError(f"git {args} falló: {r.stderr[-500:]}")
    return r.stdout.strip()


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import actualizaciones_elemento as ae, firmas, rutas
        self.ae = ae
        self.rutas = rutas
        self.assertTrue(rutas.aislado(), "prueba sin GESTOR_PRUEBA")
        casa = os.path.realpath(rutas.H)
        canonica = os.path.abspath(rutas.H_CANONICO)
        sandbox = os.path.realpath(os.environ["GESTOR_PRUEBA"])
        self.assertNotEqual(casa, canonica, "la prueba debe mantener aislado el HOME canónico")
        self.assertEqual(os.path.commonpath((casa, sandbox)), sandbox,
                         "el HOME de prueba debe quedar dentro de GESTOR_PRUEBA")
        self.tmp = tempfile.mkdtemp(prefix="r406a-", dir=rutas.NVME_PRUEBAS)
        shutil.rmtree(rutas.COMFYUI, ignore_errors=True)
        shutil.rmtree(rutas.RUNTIMES, ignore_errors=True)
        for ruta in (ae._ruta_registro(), rutas.estado(firmas.ESTADO), rutas.estado(firmas.NONCES),
                     rutas.estado(firmas.SELLO), rutas.estado(firmas.ESTADO_OPERADOR)):
            if os.path.exists(ruta):
                os.remove(ruta)
        shutil.rmtree(ae._dir_snapshots(), ignore_errors=True)
        # Clave de prueba registrada y firma en cada confirmación, para que la
        # actualización por elemento use la firma real.
        self._firmas = firmas
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def confirmado(self, prep: dict) -> dict:
        """Confirmación firmada (patrón Clave/firma) para la acción de firma de esta preparación."""
        return _firma_clave.confirmacion(self._firmas, self.clave, _accion_firma(prep),
                                         prep["confirmacion"]["huella"])

    def colaboradores_vacios(self, **extra):
        base = {"descubrir_mlx": lambda: [], "pypi_mlx": lambda: {}, "procesos_mlx": lambda sp: [],
                "comprobar_modelos": lambda: None, "modelos_instalados": lambda: [],
                "cache_modelos": lambda: {}, "estado_mlx": lambda: {"entornos": []}}
        base.update(extra)
        return base

    def _sellar_sin_firma(self, elemento: str) -> None:
        """Deja la autorización de `elemento` como la guardaba Brida antes de exigir siempre la firma."""
        reg = self.ae._leer()
        datos = {k: v for k, v in reg["canales"][elemento]["autorizacion"].items() if k != "sello"} | {"modo": "compatibilidad"}
        reg["canales"][elemento]["autorizacion"] = {**datos, "sello": self._firmas.sellar(datos)}
        self.ae._guardar(reg)


class TestCanal(Base):
    def test_canal_fijado_bloquea_y_se_libera(self):
        r = self.ae.canal({"elemento": "motor:comfyui", "canal": "fijado", "fijada": "v0.46.0"})
        self.assertEqual(r["estado"], "completado", r)
        self.assertEqual(r["politica"]["canal"], "fijado")
        prep = self.ae.preparar({"elemento": "motor:comfyui"})
        self.assertEqual(prep["estado"], "fijado")
        self.assertEqual(prep["error"]["codigo"], "fijado")
        r = self.ae.canal({"elemento": "motor:comfyui", "canal": "estable"})
        self.assertEqual(r["estado"], "completado")
        self.assertIsNone(r["politica"]["fijada"])

    def test_automatico_exige_confirmacion_ligada(self):
        preparado = self.ae.canal({"elemento": "nodo:demo", "canal": "estable", "automatico": True})
        self.assertEqual(preparado["estado"], "preparado")
        self.assertEqual(preparado["confirmacion"]["requerida"], True)
        malo = self.ae.canal({"elemento": "nodo:demo", "canal": "estable", "automatico": True,
                              "confirmacion": {"confirmado": True, "huella": "no"}})
        self.assertEqual(malo["estado"], "error")
        self.assertEqual(malo["error"]["codigo"], "confirmacion")
        bueno = self.ae.canal({"elemento": "nodo:demo", "canal": "estable", "automatico": True,
                               "confirmacion": self.confirmado(preparado)})
        self.assertEqual(bueno["estado"], "completado", bueno)
        self.assertTrue(bueno["automatico"])

    def test_desactivar_automatico_no_pide_firma(self):
        self.ae.canal({"elemento": "nodo:demo", "canal": "estable", "automatico": True,
                       **{"confirmacion": self.confirmado(
                           self.ae.canal({"elemento": "nodo:demo", "canal": "estable", "automatico": True}))}})
        r = self.ae.canal({"elemento": "nodo:demo", "canal": "estable", "automatico": False})
        self.assertEqual(r["estado"], "completado")
        self.assertFalse(r["automatico"])

    def test_entradas_invalidas(self):
        for datos in ({"elemento": "x:y", "canal": "estable"}, {"elemento": "motor:a", "canal": "raro"},
                      {"elemento": "motor:../../etc", "canal": "estable"}):
            r = self.ae.canal(datos)
            self.assertEqual(r["estado"], "error", datos)


class TestNodos(Base):
    def setUp(self):
        super().setUp()
        from gestor_modelos import nodos
        self.nodos = nodos
        self.origen = os.path.join(self.tmp, "origen.git")
        self.trabajo = os.path.join(self.tmp, "trabajo")
        git("init", "--bare", self.origen)
        git("clone", self.origen, self.trabajo)
        self._commit("nodo.py", "VALOR = 1\n", "v1.0.0")
        self.raiz = os.path.join(self.rutas.COMFYUI, "custom_nodes")
        os.makedirs(self.raiz, exist_ok=True)
        git("clone", self.origen, os.path.join(self.raiz, "nodo-x"))
        self.a = git("rev-parse", "HEAD", cwd=os.path.join(self.raiz, "nodo-x"))
        self._commit("nodo.py", "VALOR = 2\n", "v1.1.0")
        self.b = git("rev-parse", "HEAD", cwd=self.trabajo)
        self._commit("roto.py", "def roto(:\n", "v1.2.0")

    def _commit(self, archivo, texto, etiqueta):
        with open(os.path.join(self.trabajo, archivo), "w", encoding="utf-8") as f:
            f.write(texto)
        git("add", "-A", cwd=self.trabajo)
        git("commit", "-m", etiqueta, cwd=self.trabajo)
        git("tag", etiqueta, cwd=self.trabajo)
        git("push", "origin", "main", "--tags", cwd=self.trabajo)

    def test_comprobar_canales(self):
        r = self.nodos.comprobar("nodo-x", canal="estable")
        self.assertEqual(r["estado"], "actualizacion", r)
        self.assertEqual(r["disponible"], "v1.2.0")
        r = self.nodos.comprobar("nodo-x", canal="beta")
        self.assertEqual(r["estado"], "actualizacion")
        self.assertEqual(r["disponible"], "v1.2.0")

    def test_canal_estable_ignora_prerelease_y_beta_la_ve(self):
        self._commit("nodo.py", "VALOR = 4\n", "v1.4.0-rc1")
        self.assertEqual(self.nodos.comprobar("nodo-x", canal="estable")["disponible"], "v1.2.0")
        self.assertEqual(self.nodos.comprobar("nodo-x", canal="beta")["disponible"], "v1.4.0-rc1")

    def test_etiqueta_anotada_usa_el_commit(self):
        git("tag", "-a", "v1.3.0", "-m", "anotada", self.b, cwd=self.trabajo)
        git("push", "origin", "v1.3.0", cwd=self.trabajo)
        r = self.nodos.comprobar("nodo-x", canal="estable")
        self.assertEqual(r["disponible"], "v1.3.0", r)
        self.assertEqual(r["commit"], self.b, r)

    def test_actualizar_ok_snapshot_y_restaurar(self):
        r = self.nodos.actualizar("nodo-x", destino="v1.1.0")
        self.assertEqual(r["estado"], "completado", r)
        snap = r["snapshot"]
        self.assertTrue(os.path.isfile(os.path.join(self.nodos._dir_estado(), snap["archivo"])))
        self.assertEqual(git("rev-parse", "HEAD", cwd=os.path.join(self.raiz, "nodo-x")), self.b)
        rest = self.nodos.restaurar(snap["id"])
        self.assertEqual(rest["estado"], "completado", rest)
        self.assertEqual(git("rev-parse", "HEAD", cwd=os.path.join(self.raiz, "nodo-x")), self.a)

    def test_humo_fallido_revierte_solo(self):
        r = self.nodos.actualizar("nodo-x", destino="v1.2.0")
        self.assertEqual(r["estado"], "fallido", r)
        self.assertTrue(r["revertido"])
        self.assertEqual(git("rev-parse", "HEAD", cwd=os.path.join(self.raiz, "nodo-x")), self.a)
        self.assertTrue(self.nodos.historial(elemento="nodo-x"))

    def test_sucio_no_se_toca(self):
        ruta = os.path.join(self.raiz, "nodo-x", "nodo.py")
        with open(ruta, "a", encoding="utf-8") as f:
            f.write("# cambio local\n")
        r = self.nodos.actualizar("nodo-x", destino="v1.1.0")
        self.assertEqual(r["estado"], "error")
        self.assertIn("cambios locales", r["error"]["mensaje"])

    def test_apagar_y_encender_conserva_la_carpeta(self):
        r = self.nodos.apagar("nodo-x")
        self.assertEqual(r["estado"], "completado", r)
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "nodo-x.disabled")))
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "nodo-x")))
        r = self.nodos.encender("nodo-x")
        self.assertEqual(r["estado"], "completado")
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "nodo-x")))

    def test_snapshot_alterado_no_se_usa(self):
        snap = self.nodos.snapshot(motivo="prueba")
        ruta = os.path.join(self.nodos._dir_estado(), snap["archivo"])
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
        datos["motivo"] = "alterado"
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump(datos, f)
        with self.assertRaises(self.nodos.ErrorNodo):
            self.nodos.leer_snapshot(snap["id"])


class TestCanalMotor(Base):
    def test_camino_directo_motor_exige_firma(self):
        from unittest import mock
        from gestor_modelos import instalar_motor

        col = self.ae._colaboradores()
        self.assertIs(col["iniciar_motor"], instalar_motor.iniciar)
        datos = {"version_contrato": instalar_motor.VERSION_CONTRATO, "estado": "preparado",
                 "motor": "comfyui", "commit_esperado": "a" * 40}
        datos["confirmacion"] = {"confirmado": True, "huella": instalar_motor.huella(datos)}
        with mock.patch.object(instalar_motor, "_revalidar") as revalidar:
            res = col["iniciar_motor"](datos)

        self.assertEqual(res["estado"], "error", res)
        self.assertEqual((res.get("error") or {}).get("codigo"), "firma", res)
        revalidar.assert_not_called()

    def test_aceptable_y_orden_de_versiones(self):
        from gestor_modelos import motores
        self.assertTrue(motores._version_del_canal("1.1.0rc1", True))
        self.assertFalse(motores._version_del_canal("1.1.0rc1", False))
        self.assertTrue(motores._version_del_canal("1.0.0", False))
        self.assertLess(motores._clave_version("1.1.0rc1"), motores._clave_version("1.1.0"))

    def test_pypi_beta_elige_la_prerelease(self):
        from unittest import mock
        from gestor_modelos import motores

        def rueda(version):
            return {"filename": f"demo-{version}-py3-none-any.whl", "digests": {"sha256": "a" * 64},
                    "packagetype": "bdist_wheel", "yanked": False, "size": 1,
                    "url": f"https://files.pythonhosted.org/packages/{version}/demo.whl",
                    "upload_time_iso_8601": "2026-11-01T00:00:00Z"}

        datos = {"info": {"version": "1.0.0"},
                 "releases": {"1.0.0": [rueda("1.0.0")], "1.1.0rc1": [rueda("1.1.0rc1")]}}
        with parches_motores.parchear(motores, "_get_json", return_value=datos):
            estable = motores._ultima_pypi({"nombre": "Demo"}, {"paquete": "demo"}, set(), incluir_beta=False)
            beta = motores._ultima_pypi({"nombre": "Demo"}, {"paquete": "demo"}, set(), incluir_beta=True)
        self.assertEqual(estable["version"], "1.0.0")
        self.assertEqual(beta["version"], "1.1.0rc1")


class TestRuntime(Base):
    def _entorno(self):
        raiz = os.path.join(self.tmp, "venv")
        sp = os.path.join(raiz, "lib", "python3.12", "site-packages")
        os.makedirs(sp, exist_ok=True)
        open(os.path.join(sp, "mlx-0.1.0.dist-info"), "w").close()
        return SimpleNamespace(id="~/.prueba/venv", raiz=raiz, sp=sp, python=sys.executable, py="3.12", mlx="0.1.0")

    def test_mlx_preparar_y_fallo_no_promociona(self):
        e = self._entorno()
        col = self.colaboradores_vacios(
            descubrir_mlx=lambda: [e],
            decidir_mlx=lambda entorno_, pypi, ahora: SimpleNamespace(estado="candidata", version="0.2.0",
                                                                     bloqueo=None, mas_nueva="0.2.0"),
            estado_mlx=lambda: {"entornos": [{"id": e.id, "mlx": e.mlx, "estado": "candidata", "version": "0.2.0"}]},
            actualizar_mlx=lambda entorno_, ahora, pypi: {"estado": "no_apta", "detalle": "la sombra no arranca"})
        ident = next(e["id"] for e in self.ae.elementos(categoria="runtime", colaboradores=col)["elementos"])
        prep = self.ae.preparar({"elemento": ident}, colaboradores=col)
        self.assertEqual(prep["estado"], "preparado", prep)
        self.assertEqual(prep["impacto"]["mlx"], {"de": "0.1.0", "a": "0.2.0"})
        r = self.ae.aplicar({"elemento": ident, "plan": prep["plan"],
                             "confirmacion": self.confirmado(prep)}, colaboradores=col)
        self.assertEqual(r["estado"], "fallido", r)
        self.assertTrue(os.path.isdir(self.ae._dir_snapshots()))
        hist = self.ae.historial({"elemento": ident})
        self.assertGreaterEqual(len(hist["snapshots"]), 1)
        self.assertEqual(hist["snapshots"][0]["clase"], "mlx")

    def test_mlx_aplicar_ok(self):
        e = self._entorno()
        col = self.colaboradores_vacios(
            descubrir_mlx=lambda: [e],
            decidir_mlx=lambda entorno_, pypi, ahora: SimpleNamespace(estado="candidata", version="0.2.0",
                                                                     bloqueo=None, mas_nueva="0.2.0"),
            actualizar_mlx=lambda entorno_, ahora, pypi: {"estado": "actualizada", "version": "0.2.0"})
        ident = "runtime:mlx/" + __import__("hashlib").sha256(str(e.id).encode()).hexdigest()[:12]
        prep = self.ae.preparar({"elemento": ident}, colaboradores=col)
        r = self.ae.aplicar({"elemento": ident, "plan": prep["plan"], "confirmacion": self.confirmado(prep)},
                            colaboradores=col)
        self.assertEqual(r["estado"], "completado", r)

    def _binario(self):
        base = os.path.join(self.rutas.RUNTIMES, "demo")
        for version in ("v1", "v2"):
            bin_dir = os.path.join(base, version, "bin")
            os.makedirs(bin_dir)
            ruta = os.path.join(bin_dir, "demo")
            with open(ruta, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\necho demo-1\n")
            os.chmod(ruta, 0o755)
        _origen.escribir(os.path.join(base, "v1"))
        os.symlink("v1", os.path.join(base, "actual"))
        os.symlink("v1", os.path.join(base, "anterior"))
        return base

    def test_binario_fallo_de_humo_restaura_enlaces(self):
        base = self._binario()

        def ejecutar(nombre, *, pedido):
            self.assertTrue(pedido, "lo confirma la persona")
            temporal = os.path.join(base, ".actual.tmp")
            os.symlink("v2", temporal)
            os.replace(temporal, os.path.join(base, "actual"))
            return 0, "ok"

        col = self.colaboradores_vacios(ejecutar_runtimes=ejecutar, humo_binario=lambda nombre, v: (False, "no arranca"))
        ident = "runtime:bin/demo"
        prep = self.ae.preparar({"elemento": ident}, colaboradores=col)
        self.assertEqual(prep["estado"], "preparado", prep)
        r = self.ae.aplicar({"elemento": ident, "plan": prep["plan"], "confirmacion": self.confirmado(prep)},
                            colaboradores=col)
        self.assertEqual(r["estado"], "fallido", r)
        self.assertTrue(r["revertido"])
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "v1")

    def test_binario_ok_y_vuelta(self):
        base = self._binario()

        def ejecutar(nombre, *, pedido):
            self.assertTrue(pedido, "lo confirma la persona")
            temporal = os.path.join(base, ".actual.tmp")
            os.symlink("v2", temporal)
            os.replace(temporal, os.path.join(base, "actual"))
            return 0, "ok"

        col = self.colaboradores_vacios(ejecutar_runtimes=ejecutar, humo_binario=lambda nombre, v: (True, "demo-2"))
        ident = "runtime:bin/demo"
        prep = self.ae.preparar({"elemento": ident}, colaboradores=col)
        r = self.ae.aplicar({"elemento": ident, "plan": prep["plan"], "confirmacion": self.confirmado(prep)},
                            colaboradores=col)
        self.assertEqual(r["estado"], "completado", r)
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "v2")
        prep = self.ae.preparar({"elemento": ident, "accion": "revertir"}, colaboradores=col)
        self.assertEqual(prep["estado"], "preparado", prep)
        r = self.ae.aplicar({"elemento": ident, "accion": "revertir", "plan": prep["plan"],
                             "confirmacion": self.confirmado(prep)},
                            colaboradores=col)
        self.assertEqual(r["estado"], "completado", r)
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "v1")


class TestModelo(Base):
    def _col(self, fecha):
        model = {"id": "modelo-1", "nombre": "Modelo", "origen": "huggingface",
                 "instalado": {"repo": "org/modelo", "revision": "a" * 40}}
        cache = {"modelos": [{"id": "modelo-1", "origen": "huggingface", "estado": "actualizacion",
                              "instalado": {"revision": "a" * 40},
                              "disponible": {"revision": "b" * 40, "fecha": fecha}}]}

        def preparar_modelo(datos):
            return {"version_contrato": 1, "estado": "preparado", "plan": {
                "modelo_id": "modelo-1", "origen": "huggingface", "de": {"revision": "a" * 40},
                "a": {"revision": "b" * 40}, "archivos": [], "bytes_a_descargar": 10},
                "conserva": "la revisión anterior", "confirmacion": {"requerida": True, "huella": "h" * 64,
                                                                     "confirmado": False}}

        return self.colaboradores_vacios(modelos_instalados=lambda: [model], cache_modelos=lambda: cache,
                                         preparar_modelo=preparar_modelo,
                                         ejecutar_modelo=lambda datos: {"estado": "aceptado", "job_id": "j1"})

    def test_revision_reciente_espera_en_estable(self):
        import datetime
        col = self._col("2026-11-30T08:00:00Z")
        ahora = datetime.datetime.fromisoformat("2026-11-30T08:00:00+00:00").timestamp() + 3600
        elem = self.ae.elementos(categoria="modelo", colaboradores=col, ahora=ahora)["elementos"][0]
        self.assertEqual(elem["estado"], "reciente", elem)
        prep = self.ae.preparar({"elemento": "modelo:modelo-1"}, colaboradores=col, ahora=ahora)
        self.assertEqual(prep["estado"], "reciente", prep)

    def test_actualizar_pesos_y_snapshot(self):
        col = self._col("2026-11-01T00:00:00Z")
        # `_comprobar_modelos` llena el registro con la caché inyectada.
        ahora = __import__("datetime").datetime.fromisoformat("2026-11-02T00:00:00+00:00").timestamp()
        self.ae.comprobar({"categoria": "modelo"}, colaboradores=col, ahora=ahora)
        elem = self.ae.elementos(categoria="modelo", colaboradores=col, ahora=ahora)["elementos"][0]
        self.assertEqual(elem["estado"], "actualizacion", elem)
        prep = self.ae.preparar({"elemento": "modelo:modelo-1"}, colaboradores=col, ahora=ahora)
        self.assertEqual(prep["estado"], "preparado", prep)
        self.assertTrue(prep["impacto"]["pesos"])
        r = self.ae.aplicar({"elemento": "modelo:modelo-1", "plan": prep["plan"],
                             "confirmacion": self.confirmado(prep)}, colaboradores=col, ahora=ahora)
        self.assertEqual(r["estado"], "aceptado", r)
        hist = self.ae.historial({"elemento": "modelo:modelo-1"})
        self.assertEqual(len(hist["snapshots"]), 1, hist)

    def test_fijado_no_actualiza(self):
        self.ae.canal({"elemento": "modelo:modelo-1", "canal": "fijado", "fijada": "a" * 12})
        col = self._col("2026-11-01T00:00:00Z")
        prep = self.ae.preparar({"elemento": "modelo:modelo-1"}, colaboradores=col)
        self.assertEqual(prep["estado"], "fijado")

    def _accion(self, elem: dict, nombre: str) -> dict:
        return next(a for a in elem["acciones"] if a["id"] == nombre)

    def test_ausente_y_desconocido_no_se_etiquetan_al_dia(self):
        # Los estados nuevos se propagan al canal de elementos. Un modelo ausente o desconocido nunca se
        # etiqueta «al_dia»: se ve como es, con su motivo, y no se le ofrece actualizar.
        model = {"id": "modelo-1", "nombre": "Modelo", "origen": "huggingface",
                 "instalado": {"repo": "org/modelo", "revision": "a" * 40}}
        otro = {"id": "modelo-2", "nombre": "Modelo 2", "origen": "huggingface",
                "instalado": {"repo": "org/modelo2", "revision": "b" * 40}}
        cache = {"modelos": [
            {"id": "modelo-1", "origen": "huggingface", "estado": "ausente", "disponible": None,
             "motivo": "faltan 1 archivos", "aplicable": False,
             "motivo_aplicacion": "El modelo no está en el disco: se restaura desde su origen "
                                  "(no se actualiza en el sitio).",
             "instalado": {"revision": "a" * 40}},
            {"id": "modelo-2", "origen": "huggingface", "estado": "desconocido", "disponible": None,
             "motivo": "el almacenamiento de datos no responde", "aplicable": False,
             "motivo_aplicacion": None, "instalado": {"revision": "b" * 40}},
        ]}
        col = self.colaboradores_vacios(modelos_instalados=lambda: [model, otro],
                                        cache_modelos=lambda: cache)
        elems = {e["id"]: e for e in self.ae.elementos(categoria="modelo", colaboradores=col)["elementos"]}
        ausente = elems["modelo:modelo-1"]
        self.assertEqual(ausente["estado"], "ausente", ausente)
        self.assertEqual(ausente["detalle"], "faltan 1 archivos", ausente)
        self.assertIsNone(ausente["disponible"], ausente)
        self.assertFalse(self._accion(ausente, "actualizar")["habilitada"], ausente)
        desconocido = elems["modelo:modelo-2"]
        self.assertEqual(desconocido["estado"], "desconocido", desconocido)
        self.assertEqual(desconocido["detalle"], "el almacenamiento de datos no responde", desconocido)
        self.assertIsNone(desconocido["disponible"], desconocido)
        self.assertFalse(self._accion(desconocido, "actualizar")["habilitada"], desconocido)

    def test_ausente_propaga_tras_comprobar(self):
        # Vía registro propio: `comprobar` escribe el estado de la caché `actualizaciones` y el
        # canal lo propaga.
        model = {"id": "modelo-1", "nombre": "Modelo", "origen": "huggingface",
                 "instalado": {"repo": "org/modelo", "revision": "a" * 40}}
        cache = {"modelos": [{"id": "modelo-1", "origen": "huggingface", "estado": "ausente",
                              "disponible": None, "motivo": "faltan 1 archivos", "aplicable": False,
                              "instalado": {"revision": "a" * 40}}]}
        col = self.colaboradores_vacios(modelos_instalados=lambda: [model], cache_modelos=lambda: cache)
        r = self.ae.comprobar({"categoria": "modelo"}, colaboradores=col)
        self.assertEqual(r["estado"], "ok", r)
        elem = next(e for e in r["elementos"] if e["id"] == "modelo:modelo-1")
        self.assertEqual(elem["estado"], "ausente", elem)
        self.assertEqual(elem["detalle"], "faltan 1 archivos", elem)
        self.assertFalse(self._accion(elem, "actualizar")["habilitada"], elem)

    def test_preparar_ausente_no_dice_al_dia(self):
        # `preparar` sobre un modelo ausente no puede responder «al_dia»: responde el estado real.
        model = {"id": "modelo-1", "nombre": "Modelo", "origen": "huggingface",
                 "instalado": {"repo": "org/modelo", "revision": "a" * 40}}
        cache = {"modelos": [{"id": "modelo-1", "origen": "huggingface", "estado": "ausente",
                              "disponible": None, "motivo": "faltan 1 archivos", "aplicable": False,
                              "instalado": {"revision": "a" * 40}}]}
        col = self.colaboradores_vacios(modelos_instalados=lambda: [model], cache_modelos=lambda: cache)
        prep = self.ae.preparar({"elemento": "modelo:modelo-1", "accion": "actualizar"}, colaboradores=col)
        self.assertEqual(prep["estado"], "ausente", prep)
        self.assertEqual(prep["detalle"], "faltan 1 archivos", prep)


class TestAutomatico(Base):
    def _nodo_actualizable(self):
        from gestor_modelos import nodos
        self.nodos = nodos
        self.origen = os.path.join(self.tmp, "origen.git")
        trabajo = os.path.join(self.tmp, "trabajo")
        git("init", "--bare", self.origen)
        git("clone", self.origen, trabajo)
        raiz = os.path.join(self.rutas.COMFYUI, "custom_nodes")
        os.makedirs(raiz, exist_ok=True)

        def commit(texto, etiqueta):
            with open(os.path.join(trabajo, "nodo.py"), "w", encoding="utf-8") as f:
                f.write(texto)
            git("add", "-A", cwd=trabajo)
            git("commit", "-m", etiqueta, cwd=trabajo)
            git("tag", etiqueta, cwd=trabajo)
            git("push", "origin", "main", "--tags", cwd=trabajo)

        commit("VALOR = 1\n", "v1.0.0")
        git("clone", self.origen, os.path.join(raiz, "nodo-auto"))
        self.a = git("rev-parse", "HEAD", cwd=os.path.join(raiz, "nodo-auto"))
        commit("VALOR = 2\n", "v1.1.0")
        self.b = git("rev-parse", "HEAD", cwd=trabajo)
        return raiz

    def _clave_nueva(self, nombre: str) -> tuple[str, str]:
        """Genera una clave P-256 y devuelve (ruta del PEM privado, SPKI DER en base64)."""
        priv = os.path.join(self.tmp, f"{nombre}.pem")
        subprocess.run(["/usr/bin/openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", priv],
                       check=True, capture_output=True)
        der = subprocess.run(["/usr/bin/openssl", "ec", "-in", priv, "-pubout", "-outform", "DER"],
                             check=True, capture_output=True).stdout
        return priv, base64.b64encode(der).decode()

    def _registrar_clave(self) -> tuple[str, str]:
        """Registra una clave P-256 propia y retira la compartida.

        Solo para las pruebas que necesitan una clave primaria distinta de la compartida (rotación y revocación):
        `limpiar_estado` quita la clave de `setUp` antes del alta.
        """
        from gestor_modelos import firmas
        _firma_clave.limpiar_estado(firmas, self.rutas)
        priv, der = self._clave_nueva("clave-brida")
        alta = firmas.registrar({"version_contrato": 1, "clave_publica": der})
        self.assertIsNone(alta["error"], alta)
        return priv, self.tmp

    def _firmar(self, priv: str, partes: tuple, prefijo: str = "brida-confirmacion:v1") -> dict:
        """Firma `partes` con la clave `priv`, como lo haría Brida desde su Secure Enclave."""
        from gestor_modelos import firmas
        fecha = self._firmas._ahora().strftime("%Y-%m-%dT%H:%M:%SZ")
        nonce = secrets.token_urlsafe(18)
        mensaje = os.path.join(self.tmp, f"mensaje-{nonce[:8]}")
        with open(mensaje, "wb") as f:
            f.write(firmas.mensaje(partes, fecha, nonce, prefijo))
        valor = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", priv, mensaje],
                               check=True, capture_output=True).stdout
        return {"algoritmo": "ecdsa-p256-sha256", "fecha": fecha, "nonce": nonce,
                "valor": base64.b64encode(valor).decode()}

    def _registrar_clave_priv(self) -> str:
        """Registra una clave P-256 y devuelve la ruta de su PEM privado (para firmar con ella)."""
        return self._registrar_clave()[0]

    def _alta(self, elemento: str, canal: str, priv: str | None = None) -> dict:
        """Alta firmada completa: prepara y confirma. Con `priv` firma con esa clave (rotación/revocación);
        sin ella usa la clave compartida registrada en `setUp`."""
        prep = self.ae.canal({"elemento": elemento, "canal": canal, "automatico": True})
        if priv is None:
            return self.ae.canal({"elemento": elemento, "canal": canal, "automatico": True,
                                  "confirmacion": self.confirmado(prep)})
        huella = prep["confirmacion"]["huella"]
        return self.ae.canal({"elemento": elemento, "canal": canal, "automatico": True,
                              "confirmacion": {"confirmado": True, "huella": huella,
                                               "firma": self._firmar(priv, ("actualizaciones.politica", huella))}})

    def test_ocioso_falso_no_toca_nada(self):
        self._nodo_actualizable()
        r = self.ae.automatico(ocioso=False, colaboradores=self.colaboradores_vacios())
        self.assertEqual(r["estado"], "aplazado")
        self.assertEqual(git("rev-parse", "HEAD", cwd=os.path.join(self.rutas.COMFYUI, "custom_nodes",
                                                                  "nodo-auto")), self.a)

    def test_politica_autorizada_en_obligatorio_autoriza_cada_pasada(self):
        """La firma de un solo uso autoriza el ALTA; cada pasada se autoriza por la política persistida."""
        from gestor_modelos import firmas, util
        self._nodo_actualizable()
        prep = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "estable", "automatico": True})
        conf = self.confirmado(prep)
        alta = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "estable", "automatico": True,
                              "confirmacion": conf})
        self.assertEqual(alta["estado"], "completado", alta)
        ruta_nonces = self.rutas.estado(firmas.NONCES)
        self.assertEqual(list(util.leer_json(ruta_nonces, {})), [conf["firma"]["nonce"]])
        for pasada in (1, 2):
            r = self.ae.automatico(ocioso=True, aplicar_cambios=False,
                                   colaboradores=self.colaboradores_vacios())
            self.assertEqual(r["estado"], "ok", r)
            self.assertFalse([p for p in r["pendientes"] if p["elemento"] == "nodo:nodo-auto"],
                             f"pasada {pasada}: {r['pendientes']}")
            self.assertTrue([a for a in r["aplazados"] if a["elemento"] == "nodo:nodo-auto"],
                            f"pasada {pasada}: {r}")
        self.assertNotIn("firma", alta["politica"], "la política no puede guardar la firma de un solo uso")
        self.assertEqual(alta["politica"]["autorizacion"]["modo"], "firma")
        cambio = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "beta"})
        self.assertEqual(cambio["estado"], "completado", cambio)
        self.assertIsNone(cambio["politica"]["autorizacion"], "cambiar de canal retira el sello del canal anterior")
        r = self.ae.automatico(ocioso=True, aplicar_cambios=False, colaboradores=self.colaboradores_vacios())
        self.assertTrue([p for p in r["pendientes"] if p["elemento"] == "nodo:nodo-auto"], r)
        vuelta = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "estable"})
        self.assertIsNone(vuelta["politica"]["autorizacion"], "volver al canal anterior no reactiva el sello")
        repeticion = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "estable", "automatico": True,
                                    "confirmacion": conf})
        self.assertEqual(repeticion["estado"], "error", repeticion)
        self.assertEqual(repeticion["error"]["codigo"], "firma")

    def test_autorizacion_manipulada_no_autoriza(self):
        self._nodo_actualizable()
        prep = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "estable", "automatico": True})
        self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "estable", "automatico": True,
                       "confirmacion": self.confirmado(prep)})
        reg = self.ae._leer()
        reg["canales"]["nodo:nodo-auto"]["autorizacion"]["fecha_alta"] = "2020-01-01T00:00:00Z"
        self.ae._guardar(reg)
        r = self.ae.automatico(ocioso=True, aplicar_cambios=False, colaboradores=self.colaboradores_vacios())
        pendientes = [p for p in r["pendientes"] if p["elemento"] == "nodo:nodo-auto"]
        self.assertTrue(pendientes, r)
        self.assertIn("no es válida", pendientes[0]["motivo"])

    def test_una_politica_sellada_sin_firma_ya_no_autoriza(self):
        """Las guardaban versiones anteriores, antes de que hubiera clave."""
        self._nodo_actualizable()
        self._alta("nodo:nodo-auto", "estable")
        self._sellar_sin_firma("nodo:nodo-auto")
        r = self.ae.automatico(ocioso=True, aplicar_cambios=False, colaboradores=self.colaboradores_vacios())
        pendientes = [p for p in r["pendientes"] if p["elemento"] == "nodo:nodo-auto"]
        self.assertTrue(pendientes, r)
        self.assertIn("antes de registrar la clave", pendientes[0]["motivo"])

    def test_firma_de_otro_canal_no_autoriza(self):
        """El sello va ligado al canal: una firma de «estable» no autoriza «beta»."""
        self._nodo_actualizable()
        prep = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "estable", "automatico": True})
        firma_estable = self.confirmado(prep)["firma"]   # firma de «estable» con la clave registrada
        mal = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "beta", "automatico": True,
                             "confirmacion": {**self.confirmado(prep), "firma": firma_estable}})
        self.assertEqual(mal["error"]["codigo"], "confirmacion", mal)           # huella de «estable» con «beta»
        prep_beta = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "beta", "automatico": True})
        mal = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "beta", "automatico": True,
                             "confirmacion": {"confirmado": True, "huella": prep_beta["confirmacion"]["huella"],
                                              "firma": firma_estable}})
        self.assertEqual(mal["error"]["codigo"], "firma", mal)                  # firma de «estable» sobre «beta»
        self.assertIsNone(self.ae._leer()["canales"].get("nodo:nodo-auto", {}).get("autorizacion"))
        bien = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "beta", "automatico": True,
                              "confirmacion": self.confirmado(prep_beta)})
        self.assertEqual(bien["estado"], "completado", bien)
        self.assertEqual(bien["politica"]["autorizacion"]["canal"], "beta")

    def test_canal_alterado_en_el_registro_no_autoriza(self):
        self._nodo_actualizable()
        self.assertEqual(self._alta("nodo:nodo-auto", "estable")["estado"], "completado")
        reg = self.ae._leer()
        reg["canales"]["nodo:nodo-auto"]["canal"] = "beta"
        self.ae._guardar(reg)
        r = self.ae.automatico(ocioso=True, aplicar_cambios=False, colaboradores=self.colaboradores_vacios())
        pendientes = [p for p in r["pendientes"] if p["elemento"] == "nodo:nodo-auto"]
        self.assertTrue(pendientes, r)
        self.assertIn("no es válida", pendientes[0]["motivo"])

    def test_rotacion_invalida_el_sello_y_exige_alta_nueva(self):
        """Revocar o rotar una clave de firma borra la clave del sello y las autorizaciones guardadas."""
        from gestor_modelos import firmas
        self._nodo_actualizable()
        priv_a = self._registrar_clave_priv()
        self.assertEqual(self._alta("nodo:nodo-auto", "estable", priv_a)["estado"], "completado")
        self.assertTrue(os.path.exists(self.rutas.estado(firmas.SELLO)))
        priv_b, der_b = self._clave_nueva("clave-b")
        rot = firmas.registrar({"version_contrato": 1, "clave_publica": der_b,
                                "rotacion": self._firmar(priv_a, (der_b,), "brida-rotacion:v1")})
        self.assertIsNone(rot["error"], rot)
        self.assertTrue(rot["sellos"]["clave_borrada"], rot)
        self.assertIsNone(rot["sellos"]["error"], rot)
        self.assertFalse(os.path.exists(self.rutas.estado(firmas.SELLO)))
        self.assertIsNone(self.ae._leer()["canales"]["nodo:nodo-auto"]["autorizacion"])
        r = self.ae.automatico(ocioso=True, aplicar_cambios=False, colaboradores=self.colaboradores_vacios())
        pendientes = [p for p in r["pendientes"] if p["elemento"] == "nodo:nodo-auto"]
        self.assertTrue(pendientes, r)
        self.assertIn("falta la política firmada", pendientes[0]["motivo"])
        self.assertEqual(self._alta("nodo:nodo-auto", "estable", priv_b)["estado"], "completado")
        r = self.ae.automatico(ocioso=True, aplicar_cambios=False, colaboradores=self.colaboradores_vacios())
        self.assertTrue([a for a in r["aplazados"] if a["elemento"] == "nodo:nodo-auto"], r)

    def test_revocar_operador_invalida_el_sello(self):
        from gestor_modelos import firmas
        self._nodo_actualizable()
        priv_a = self._registrar_clave_priv()
        self.assertEqual(self._alta("nodo:nodo-auto", "estable", priv_a)["estado"], "completado")
        _, der_o = self._clave_nueva("clave-operador")
        self.assertIsNone(firmas.registrar_operador({"version_contrato": 1, "clave_publica": der_o})["error"])
        huella_o = firmas._huella_clave(base64.b64decode(der_o))
        rev = firmas.revocar_operador({"version_contrato": 1, "confirmacion": {
            "firma": self._firmar(priv_a, ("operador.revocar", huella_o))}})
        self.assertIsNone(rev["error"], rev)
        self.assertTrue(rev["sellos"]["clave_borrada"], rev)
        self.assertFalse(os.path.exists(self.rutas.estado(firmas.SELLO)))
        r = self.ae.automatico(ocioso=True, aplicar_cambios=False, colaboradores=self.colaboradores_vacios())
        self.assertTrue([p for p in r["pendientes"] if p["elemento"] == "nodo:nodo-auto"], r)

    def test_el_alta_es_la_unica_via_de_sellado(self):
        """No hay sellado público: sin firma verificada, el alta no sella nada."""
        from gestor_modelos import firmas
        self._nodo_actualizable()
        self._registrar_clave()
        self.assertFalse(hasattr(firmas, "sellar_autorizacion"))
        sellada, motivo = firmas.alta_autorizacion({"confirmado": True, "huella": "sha256:x"}, elemento="nodo:nodo-auto",
                                                   canal="estable", huella="sha256:x",
                                                   fecha_alta="2026-11-30T00:00:00Z")
        self.assertIsNone(sellada)
        self.assertTrue(motivo)

    def test_sin_autorizacion_queda_pendiente(self):
        self._nodo_actualizable()
        r = self.ae.automatico(ocioso=True, colaboradores=self.colaboradores_vacios())
        self.assertEqual(r["estado"], "ok")
        pendientes = [p for p in r["pendientes"] if p["elemento"] == "nodo:nodo-auto"]
        self.assertTrue(pendientes, r)
        self.assertEqual(git("rev-parse", "HEAD", cwd=os.path.join(self.rutas.COMFYUI, "custom_nodes",
                                                                  "nodo-auto")), self.a)

    def test_autorizado_actualiza_con_snapshot(self):
        self._nodo_actualizable()
        prep = self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "estable", "automatico": True})
        self.ae.canal({"elemento": "nodo:nodo-auto", "canal": "estable", "automatico": True,
                       "confirmacion": self.confirmado(prep)})
        r = self.ae.automatico(ocioso=True, colaboradores=self.colaboradores_vacios())
        self.assertEqual(r["estado"], "ok")
        aplicados = [a for a in r["aplicados"] if a["elemento"] == "nodo:nodo-auto"]
        self.assertTrue(aplicados, r)
        self.assertEqual(git("rev-parse", "HEAD", cwd=os.path.join(self.rutas.COMFYUI, "custom_nodes",
                                                                  "nodo-auto")), self.b)
        self.assertTrue(self.nodos.historial(elemento="nodo-auto"))


class TestMotorComprobar(Base):
    def test_comprobar_motor_instalado_sin_red(self):
        from gestor_modelos import motores
        m = motores.registro()["comfyui"]
        binario = os.path.join(self.rutas.RUNTIMES, "comfyui", "actual", m["binario"])
        os.makedirs(os.path.dirname(binario), exist_ok=True)
        with open(binario, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(binario, 0o755)
        col = self.colaboradores_vacios(fuente_motor=lambda ident, canal: {
            "version": "v9.9.9", "tipo": "github-tag", "asset": "ComfyUI-v9.9.9", "sha256": None,
            "commit": "b" * 40, "tam": 0,
            "url": "https://github.com/Comfy-Org/ComfyUI/releases/tag/v9.9.9"})
        r = self.ae.comprobar({"categoria": "motor"}, colaboradores=col)
        elem = next(e for e in r["elementos"] if e["id"] == "motor:comfyui")
        self.assertEqual(elem["disponible"], "v9.9.9", elem)
        prep = self.ae.preparar({"elemento": "motor:comfyui"}, colaboradores=col)
        self.assertEqual(prep["estado"], "preparado", prep)
        self.assertTrue(prep["snapshot"]["se_creara"])
        self.assertIn("confirmacion", prep)

    def test_revertir_sin_anterior_es_no_disponible(self):
        r = self.ae.preparar({"elemento": "motor:comfyui", "accion": "revertir"},
                             colaboradores=self.colaboradores_vacios())
        self.assertIn(r["estado"], ("no_disponible", "error"), r)


class TestPoliticaGlobal(Base):
    def test_global_hereda_sin_autorizar(self):
        self.assertEqual(self.ae.politica()["global"]["modelo"], False)
        r = self.ae.politica({"categorias": {"modelo": True, "nodo": False}})
        self.assertEqual(r["estado"], "completado", r)
        self.assertTrue(r["global"]["modelo"])
        self.assertFalse(r["global"]["nodo"])
        reg = self.ae._leer()
        heredada = self.ae._politica_de(reg, "modelo:modelo-1", "modelo")
        self.assertTrue(heredada["automatico"], "un elemento sin política propia hereda el valor global")
        self.assertIsNone(heredada["autorizacion"], "el valor global no autoriza: la firma es por elemento")
        self.ae.canal({"elemento": "nodo:demo", "canal": "estable", "automatico": False})
        propia = self.ae._politica_de(self.ae._leer(), "nodo:demo", "nodo")
        self.assertFalse(propia["automatico"], "la política propia manda sobre el valor global")

    def test_global_rechaza_categorias_y_valores(self):
        for datos in ({"categorias": {"otro": True}}, {"categorias": {"motor": "sí"}}, {"categorias": {}}):
            r = self.ae.politica(datos)
            self.assertEqual(r["estado"], "error", datos)
            self.assertEqual(r["error"]["codigo"], "entrada")


class TestAutorizacionVisible(Base):
    def setUp(self):
        super().setUp()
        base = os.path.join(self.rutas.RUNTIMES, "demo")
        os.makedirs(os.path.join(base, "v1", "bin"), exist_ok=True)
        with open(os.path.join(base, "v1", "bin", "demo"), "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(os.path.join(base, "v1", "bin", "demo"), 0o755)
        _origen.escribir(os.path.join(base, "v1"))
        os.symlink("v1", os.path.join(base, "actual"))
        os.symlink("v1", os.path.join(base, "anterior"))

    def _estado_visible(self) -> str:
        elementos = self.ae.elementos(categoria="runtime", colaboradores=self.colaboradores_vacios())["elementos"]
        return next(e for e in elementos if e["id"] == "runtime:bin/demo")["autorizacion"]["estado"]

    def test_elementos_nombran_el_estado_de_la_autorizacion(self):
        self.assertEqual(self._estado_visible(), "sin_autorizacion")
        pedido = {"elemento": "runtime:bin/demo", "canal": "estable", "automatico": True}
        self.ae.canal({**pedido, "confirmacion": self.confirmado(self.ae.canal(pedido))})
        self.assertEqual(self._estado_visible(), "autorizada")
        self._sellar_sin_firma("runtime:bin/demo")
        self.assertEqual(self._estado_visible(), "caducada")
        self.ae.canal({**pedido, "automatico": False})
        self.assertEqual(self._estado_visible(), "desactivada")

    def test_fijado_se_publica_como_fijada(self):
        self.ae.canal({"elemento": "runtime:bin/demo", "canal": "fijado", "fijada": "v1"})
        demo = next(e for e in self.ae.elementos(categoria="runtime",
                                                 colaboradores=self.colaboradores_vacios())["elementos"]
                    if e["id"] == "runtime:bin/demo")
        self.assertEqual(demo["autorizacion"]["estado"], "fijada", demo)
        self.assertEqual(demo["canal"], "fijado")
        self.assertEqual(demo["fijada"], "v1")


class TestColaboradorPyPi(Base):
    def test_pypi_mlx_resuelve_el_paquete_por_defecto(self):
        from unittest import mock
        from gestor_modelos import mlx_entornos
        with mock.patch.object(mlx_entornos, "pypi_json", return_value={"releases": {}}) as pypi:
            col = self.ae._colaboradores()
            self.assertEqual(col["pypi_mlx"](), {"releases": {}})
            pypi.assert_called_once_with("mlx")


class TestProgresoYSimulacion(Base):
    def setUp(self):
        super().setUp()
        base = os.path.join(self.rutas.RUNTIMES, "demo")
        os.makedirs(os.path.join(base, "v1", "bin"), exist_ok=True)
        with open(os.path.join(base, "v1", "bin", "demo"), "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(os.path.join(base, "v1", "bin", "demo"), 0o755)
        _origen.escribir(os.path.join(base, "v1"))
        os.symlink("v1", os.path.join(base, "actual"))
        os.symlink("v1", os.path.join(base, "anterior"))

    def test_simulacion_solo_dentro_del_aislamiento(self):
        for datos in ({"elemento": "runtime:bin/demo"}, {"elemento": "runtime:bin/demo", "simulacion": False}):
            self.assertFalse(self.ae._simulacion_pedida(datos), datos)
        self.assertTrue(self.ae._simulacion_pedida({"elemento": "runtime:bin/demo", "simulacion": True}))
        original = self.ae.rutas.PRUEBA
        self.ae.rutas.PRUEBA = ""
        entorno_previo = os.environ.pop("BRIDA_ACTUALIZACIONES_SIMULADAS", None)
        try:
            self.assertFalse(self.ae._simulacion_pedida({"elemento": "runtime:bin/demo", "simulacion": True}))
            prep = self.ae.preparar({"elemento": "modelo:modelo-1", "simulacion": True},
                                    colaboradores=self.colaboradores_vacios())
            self.assertNotIn("simulado", prep)
            # La app de la ranura usa el modo simulado con la variable explícita y datos reales de lectura.
            with __import__("unittest").mock.patch.dict(
                    os.environ, {"BRIDA_ACTUALIZACIONES_SIMULADAS": "1"}):
                self.assertTrue(self.ae._simulacion_pedida({"elemento": "runtime:bin/demo", "simulacion": True}))
                self.assertFalse(self.ae._simulacion_pedida({"elemento": "runtime:bin/demo"}))
        finally:
            self.ae.rutas.PRUEBA = original
            if entorno_previo is not None:
                os.environ["BRIDA_ACTUALIZACIONES_SIMULADAS"] = entorno_previo

    def test_simulacion_falla_con_vuelta_atras_sin_tocar_el_equipo(self):
        self.ae.SIMULACION_FASE_S = 0
        prep = self.ae.preparar({"elemento": "motor:comfyui", "simulacion": True},
                                colaboradores=self.colaboradores_vacios())
        self.assertEqual(prep["estado"], "preparado", prep)
        self.assertTrue(prep["simulado"])
        self.assertGreater(prep["impacto"]["bytes"], 0)
        self.assertTrue(prep["snapshot"]["se_creara"])
        antes = self.ae._leer()
        r = self.ae.aplicar({"elemento": "motor:comfyui", "simulacion": True, "plan": prep["plan"],
                             "confirmacion": self.confirmado(prep)},
                            colaboradores=self.colaboradores_vacios())
        self.assertEqual(r["estado"], "fallido", r)
        self.assertTrue(r["revertido"])
        self.assertTrue(r["simulado"])
        self.assertIn("Se restauró", r["error"]["mensaje"])
        despues = self.ae._leer()
        self.assertEqual(despues["snapshots"], antes["snapshots"], "la simulación no escribe instantáneas")
        self.assertEqual(self.ae.progreso({"elemento": "motor:comfyui"})["fase"], "revertido")

    def test_simulacion_exige_confirmacion_ligada(self):
        self.ae.SIMULACION_FASE_S = 0
        r = self.ae.aplicar({"elemento": "motor:comfyui", "simulacion": True,
                             "confirmacion": {"confirmado": True, "huella": "otra"}})
        self.assertEqual(r["estado"], "error")
        self.assertEqual(r["error"]["codigo"], "confirmacion")

    def test_plan_de_otro_motor_se_rechaza_antes_de_verificar(self):
        """El plan es de otro motor: se rechaza antes de verificar la firma, con su causa."""
        prep = self.ae.preparar({"elemento": "motor:comfyui", "simulacion": True},
                                colaboradores=self.colaboradores_vacios())
        r = self.ae.aplicar({"elemento": "motor:llama", "plan": prep["plan"],
                             "confirmacion": self.confirmado(prep)})
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "entrada"))
        self.assertIn("llama", r["error"]["mensaje"])

    def test_progreso_y_cancelacion_en_punto_seguro(self):
        self.ae.SIMULACION_FASE_S = 0.3
        prep = self.ae.preparar({"elemento": "runtime:bin/demo", "simulacion": True},
                                colaboradores=self.colaboradores_vacios())
        resultado = {}

        def correr():
            resultado.update(self.ae.aplicar(
                {"elemento": "runtime:bin/demo", "simulacion": True, "plan": prep["plan"],
                 "confirmacion": self.confirmado(prep)},
                colaboradores=self.colaboradores_vacios()))

        hilo = threading.Thread(target=correr)
        hilo.start()
        fase = None
        for _ in range(60):
            p = self.ae.progreso({"elemento": "runtime:bin/demo"})
            if p["estado"] == "ok":
                fase = p["fase"]
                break
            time.sleep(0.02)
        self.assertIn(fase, ("instantanea", "ejecutando", "verificando"), fase)
        self.assertEqual(self.ae.cancelar({"elemento": "runtime:bin/demo"})["estado"], "solicitado")
        self.assertTrue(self.ae.progreso({"elemento": "runtime:bin/demo"})["cancelacion_solicitada"])
        hilo.join(6)
        self.assertFalse(hilo.is_alive(), "la simulación debía parar en el punto seguro")
        self.assertEqual(resultado["estado"], "cancelado", resultado)
        self.assertTrue(resultado["cancelado"])
        final = self.ae.progreso({"elemento": "runtime:bin/demo"})
        self.assertEqual(final["fase"], "cancelado")
        self.assertFalse(self.ae._cancelado("runtime:bin/demo"))

    def test_progreso_sin_operacion_es_sin_progreso(self):
        r = self.ae.progreso({"elemento": "runtime:bin/demo"})
        self.assertEqual(r["estado"], "sin_progreso")

class TestDespachoAppApi(Base):
    def test_lecturas_y_escrituras_por_stdin(self):
        from gestor_modelos import app_api
        # Fixture propio del sandbox: comprobar runtime no puede depender de una
        # instalación registrada en el HOME real ni de un runtime heredado.
        base = os.path.join(self.rutas.RUNTIMES, "demo")
        os.makedirs(os.path.join(base, "v1", "bin"), exist_ok=True)
        with open(os.path.join(base, "v1", "bin", "demo"), "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(os.path.join(base, "v1", "bin", "demo"), 0o755)
        _origen.escribir(os.path.join(base, "v1"))
        os.symlink("v1", os.path.join(base, "actual"))
        os.symlink("v1", os.path.join(base, "anterior"))
        r = app_api.despachar(["actualizaciones-elemento", "elementos", "--json"], io.StringIO(""))
        self.assertEqual(r["estado"], "ok", r)
        self.assertIn("elementos", r)
        r = app_api.despachar(["actualizaciones-elemento", "comprobar", "--json-stdin"],
                              io.StringIO('{"categoria": "runtime"}'))
        self.assertEqual(r["estado"], "ok", r)
        self.assertTrue(any(e["categoria"] == "runtime" for e in r["elementos"]))
        r = app_api.despachar(["actualizaciones-elemento", "politica", "--json"], io.StringIO(""))
        self.assertEqual(r["estado"], "ok", r)
        self.assertIn("global", r)
        r = app_api.despachar(["actualizaciones-elemento", "politica", "--json-stdin"],
                              io.StringIO('{"categorias": {"nodo": false}}'))
        self.assertEqual(r["estado"], "completado", r)
        self.assertFalse(r["global"]["nodo"])
        r = app_api.despachar(["actualizaciones-elemento", "preparar", "--json-stdin"],
                              io.StringIO('{"elemento": "runtime:bin/demo", "simulacion": true}'))
        self.assertEqual(r["estado"], "preparado", r)
        self.assertTrue(r["simulado"])
        r = app_api.despachar(["actualizaciones-elemento", "progreso", "--json-stdin"],
                              io.StringIO('{"elemento": "runtime:bin/demo"}'))
        self.assertIn(r["estado"], ("ok", "sin_progreso"), r)
        r = app_api.despachar(["actualizaciones-elemento", "historial", "--json-stdin"],
                              io.StringIO('{"elemento": "runtime:bin/demo"}'))
        self.assertEqual(r["estado"], "ok", r)

    def test_formas_invalidas_no_mutan(self):
        from gestor_modelos import app_api
        for argv in (["actualizaciones-elemento"], ["actualizaciones-elemento", "aplicar"],
                     ["actualizaciones-elemento", "aplicar", "--json"],
                     ["actualizaciones-elemento", "comprobar", "runtime", "--json"],
                     ["actualizaciones-elemento", "elementos", "otra", "--json"]):
            r = app_api.despachar(argv, io.StringIO(""))
            self.assertEqual(r["estado"], "error", argv)
            self.assertEqual(r["error"]["codigo"], "entrada", argv)


if __name__ == "__main__":
    unittest.main()
