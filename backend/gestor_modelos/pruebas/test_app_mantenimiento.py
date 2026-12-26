"""Verificar, refrescar recomendaciones y probar pendientes como trabajos observables.

Seams bajo prueba (contrato JSON): `app_api.despachar` para las tres órdenes nuevas y
`mantenimiento_app.iniciar/estado/cancelar`. Doble inyectado para catálogo, información publicada,
lectura de archivos, refreshedor y reintento de altas: ni se carga un modelo ni hay red. GESTOR_PRUEBA
aisla el registro común. Nunca se llaman sincronizar, modelo-sincronizar, contexto, motor,
razonamiento, imponer ni activar.
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from types import SimpleNamespace
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos import firmas, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
CLAVES = {
    "version_contrato",
    "job_id",
    "tipo",
    "estado",
    "progreso",
    "red",
    "lee_llavero",
    "propagacion",
    "cancelable",
    "error",
}
CLAVES_PROG = {"hechos", "total", "unidad"}
CLAVES_RED = {"usa", "proveedores", "peticiones_estimadas", "coste_conocido"}
CLAVES_PROP = {"automatizacion", "estado", "destinos", "iniciada_por_app"}
TIPOS = ("verificar_modelo", "refrescar_recomendaciones", "probar_pendientes")
SHA = hashlib.sha256(b"pesos de prueba").hexdigest()
CATALOGO = {
    "modelo-prueba": {
        "origen_descarga": {
            "fuente": "huggingface",
            "repo": "org/modelo-prueba",
            "commit": "a" * 40,
            "archivos": ["model.safetensors"],
        }
    }
}
INFO = {
    "archivos": [
        {"ruta": "model.safetensors", "sha256": SHA, "tam": len(b"pesos de prueba")}
    ]
}


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_app_mantenimiento",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                **entorno.entorno_aislado("gestor-b10-"),
                "GESTOR_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
        )
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class ArchivoDoble(io.BytesIO):
    """Un archivo pequeño en memoria: `read` con tamaño y context manager; nunca toca pesos reales."""

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()
        return False


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class Aislado(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import mantenimiento_app, rutas

        if not rutas.aislado():
            raise AssertionError(
                "prueba sin GESTOR_PRUEBA: no se escribe el estado real"
            )
        self.ma = mantenimiento_app
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        from gestor_modelos.pruebas import _nvme_simulado
        # `_firma_clave.registrar` resuelve la raíz de ranuras y sondearía el volumen real.
        _nvme_simulado.sustituir_deteccion(self, _nvme_simulado.volumen_simulado(self))
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        for objetivo in (
            "urllib.request.urlopen",
            "socket.socket.connect",
            "os.system",
            "webbrowser.open",
        ):
            parche = mock.patch(
                objetivo,
                side_effect=AssertionError(f"sin red ni UI externa: {objetivo}"),
            )
            parche.start()
            self.addCleanup(parche.stop)
        # subprocess: se permite openssl (la crypto local de las firmas, un proceso del usuario) y se corta el
        # resto. Se captura el subprocess real antes de parchear, para que la verificación de firmas funcione.
        _run_real, _popen_real = subprocess.run, subprocess.Popen

        def _es_openssl(argv):
            return isinstance(argv, (list, tuple)) and bool(argv) and Path(str(argv[0])).name == "openssl"

        def _run_parche(argv, *a, **k):
            if _es_openssl(argv):
                return _run_real(argv, *a, **k)
            raise AssertionError("sin red ni UI externa: subprocess.run")

        def _popen_parche(argv, *a, **k):
            if _es_openssl(argv):
                return _popen_real(argv, *a, **k)
            raise AssertionError("sin red ni UI externa: subprocess.Popen")

        p_run = mock.patch("subprocess.run", new=_run_parche)
        p_run.start()
        self.addCleanup(p_run.stop)
        p_popen = mock.patch("subprocess.Popen", new=_popen_parche)
        p_popen.start()
        self.addCleanup(p_popen.stop)
        grupo = mock.patch(
            "gestor_modelos.trabajos.os.getpgid", return_value=os.getpid()
        )
        grupo.start()
        self.addCleanup(grupo.stop)
        senales = mock.patch("gestor_modelos.trabajos.os.killpg")
        self.killpg = senales.start()
        self.addCleanup(senales.stop)
        marca = mock.patch.object(
            mantenimiento_app,
            "MARCA_PRUEBA",
            os.path.join(os.environ["GESTOR_PRUEBA"], "prueba-en-curso.json"),
        )
        marca.start()
        self.addCleanup(marca.stop)
        self.avances = []

        directorio = rutas.estado("trabajos")
        if os.path.isdir(directorio):
            for nombre in os.listdir(directorio):
                if nombre.endswith(".json"):
                    os.remove(os.path.join(directorio, nombre))

    def deps(self, **cambios):
        base = {
            "catalogo": lambda: CATALOGO,
            "info": lambda repo, commit, token: INFO,
            "credencial": lambda proveedor: "token-de-prueba",
            "abrir": lambda ruta: ArchivoDoble(b"pesos de prueba"),
            "refrescar": lambda al_progreso=None: {
                "candidatos": [],
                "fecha": "2026-11-24",
            },
            "pendientes": lambda: {
                "modelo-a": {"repo": "org/a"},
                "modelo-b": {"repo": "org/b"},
            },
            "reintentar": lambda pendientes, al_progreso=None: [
                {"estado": "ok", "ident": "modelo-a"}
            ],
            "lanzador": lambda argv: SimpleNamespace(pid=os.getpid()),
            "marca_prueba": os.path.join(
                os.environ["GESTOR_PRUEBA"], "prueba-en-curso.json"
            ),
            "killpg": lambda pid, sig: self.killpg(pid, sig),
            "es_grupo": lambda pid: True,
            "esperar": lambda segundos: None,
            "modulo_prueba": SimpleNamespace(
                probar_spec=lambda spec, ident: ("ok", "prueba", 1.0)
            ),
            "modulo_hf": SimpleNamespace(
                listar=lambda *a, **k: [],
                info_modelo=lambda *a, **k: {"archivos": []},
                leer_archivo=lambda *a, **k: b"{}",
            ),
        }
        base.update(cambios)
        return self.ma.Deps(**base)

    def orden(self, tipo, **cambios):
        return {"version_contrato": 1, "tipo": tipo, "modelo_id": None, **cambios}

    def firmar(self, accion, huella):
        return _firma_clave.confirmacion(firmas, self.clave, accion, huella)

    def correr(self, datos, deps=None):
        """Aceptación inmediata + ejecución del cuerpo en el mismo proceso de prueba (sin hijo real)."""
        d = deps or self.deps()
        sal = self.ma.iniciar(datos, deps=d)
        if not sal.get("job_id"):
            return sal
        self.assertEqual(sal["estado"], "aceptado")
        return self.ma._ejecutar_job(sal["job_id"], deps=d)

    def test_contrato_y_entrada_rechazada(self):
        sal = self.ma.iniciar({"version_contrato": 1, "tipo": "desconocido"})
        self.assertEqual(sal["estado"], "fallido")
        self.assertEqual(sal["error"]["codigo"], "entrada")
        self.assertIsNone(sal["job_id"])
        self.assertTrue(CLAVES <= set(sal), CLAVES - set(sal))
        forTipo = self.ma.iniciar(
            self.orden("refrescar_recomendaciones"), deps=self.deps()
        )
        self.assertTrue(CLAVES <= set(forTipo), CLAVES - set(forTipo))
        self.assertTrue(CLAVES_PROG <= set(forTipo["progreso"]))
        self.assertTrue(CLAVES_RED <= set(forTipo["red"]))
        self.assertTrue(CLAVES_PROP <= set(forTipo["propagacion"]))
        self.assertIn(
            forTipo["estado"], ("aceptado", "ejecutando", "completado", "fallido")
        )

    def test_verificar_progreso_bytes_y_registro_comun(self):
        from gestor_modelos import trabajos

        ma, avances = self.ma, self.avances

        class Lento(ArchivoDoble):
            def read(self, n=-1):
                datos = super().read(min(n, 5))
                if datos:
                    vivos = [
                        t for t in trabajos.listar() if t["tipo"] == "verificar_modelo"
                    ]
                    if vivos:
                        est = ma.estado(vivos[-1]["id"])
                        avances.append(est["progreso"]["hechos"])
                return datos

        sal = self.correr(
            self.orden("verificar_modelo", modelo_id="modelo-prueba"),
            deps=self.deps(abrir=lambda ruta: Lento(b"pesos de prueba")),
        )
        self.assertEqual(sal["estado"], "completado", sal["error"])
        self.assertEqual(
            sal["progreso"], {"hechos": 15, "total": 15, "unidad": "bytes"}
        )
        self.assertEqual(self.avances, [0, 5, 10])
        self.assertEqual(sal["verificacion"]["verificados"], 1)
        self.assertTrue(sal["lee_llavero"])
        self.assertEqual(sal["red"]["peticiones_estimadas"], 1)
        self.assertEqual(sal["propagacion"]["estado"], "no_aplica")
        t = trabajos.leer(sal["job_id"])
        self.assertTrue(t["pid"] > 0)
        self.assertIsNotNone(t["inicio"])
        self.assertEqual(t["estado"], "completado")
        est = self.ma.estado(sal["job_id"])
        self.assertEqual(est["job_id"], sal["job_id"])
        self.assertEqual(est["progreso"], sal["progreso"])
        self.assertFalse(est["cancelable"])

    def test_verificar_cancelacion_cooperativa_entre_trozos(self):
        from gestor_modelos import trabajos

        ma = self.ma

        class Cancelable(ArchivoDoble):
            lecturas = 0

            def read(self, n=-1):
                type(self).lecturas += 1
                if type(self).lecturas == 2:
                    vivos = [
                        t for t in trabajos.listar() if t["tipo"] == "verificar_modelo"
                    ]
                    ma.cancelar(vivos[-1]["id"])
                return super().read(min(n, 5))

        sal = self.correr(
            self.orden("verificar_modelo", modelo_id="modelo-prueba"),
            deps=self.deps(abrir=lambda ruta: Cancelable(b"pesos de prueba")),
        )
        self.assertEqual(sal["estado"], "cancelado")
        self.assertEqual(sal["error"]["codigo"], "cancelado")
        self.assertEqual(
            Cancelable.lecturas, 2
        )  # no lee más bytes tras pedir cancelación
        self.assertEqual(self.killpg.call_count, 1)
        self.assertEqual(
            self.killpg.call_args.args[0], os.getpid()
        )  # grupo propio, con marca verificada

    def test_verificar_no_sale_de_la_cache(self):
        info = {"archivos": [{"ruta": "../secreto", "sha256": SHA, "tam": 5}]}
        sal = self.correr(
            self.orden("verificar_modelo", modelo_id="modelo-prueba"),
            deps=self.deps(
                info=lambda repo, commit, token: info,
                abrir=lambda ruta: self.fail("leyó fuera de la caché"),
            ),
        )
        self.assertEqual(sal["estado"], "fallido")
        self.assertIn("no válido", sal["error"]["mensaje"])  # rechazado antes de abrir

    def test_refresco_sin_ui_y_sin_progreso_inventado(self):
        def refrescar(al_progreso=None):
            al_progreso(7, 55)
            return {"candidatos": [{"repo": "org/nuevo"}], "fecha": "2026-11-24"}

        sal = self.correr(
            self.orden("refrescar_recomendaciones"), deps=self.deps(refrescar=refrescar)
        )
        self.assertEqual(sal["estado"], "completado")
        self.assertEqual(
            sal["progreso"], {"hechos": 7, "total": 55, "unidad": "llamadas"}
        )
        self.assertEqual(sal["refresco"]["candidatos"], 1)
        self.assertEqual(sal["red"]["peticiones_estimadas"], 55)
        self.assertIn("cupo", sal["red"]["coste_conocido"])
        self.assertTrue(sal["lee_llavero"])

        sin_senal = self.correr(
            self.orden("refrescar_recomendaciones"), deps=self.deps()
        )
        self.assertIsNone(sin_senal["progreso"]["hechos"])
        self.assertEqual(sin_senal["red"]["proveedores"], ["huggingface"])

    def test_probar_pendientes_exige_confirmacion(self):
        from gestor_modelos import trabajos

        hv = self.ma.huella_pendientes(self.deps().pendientes())
        sin = self.ma.iniciar(self.orden("probar_pendientes"), deps=self.deps())
        self.assertEqual(sin["error"]["codigo"], "confirmacion")
        self.assertIsNone(sin["job_id"])
        self.assertEqual(sin["confirmacion"]["huella"], hv)
        self.assertEqual(sin["propagacion"]["estado"], "desconocido")
        self.assertTrue(sin["red"]["usa"])
        self.assertTrue(any("override" in e for e in sin["efectos"]))
        mal = self.ma.iniciar(
            self.orden(
                "probar_pendientes",
                confirmacion={"confirmado": True, "huella": "0" * 64},
            ),
            deps=self.deps(),
        )
        self.assertEqual(mal["error"]["codigo"], "confirmacion")
        self.assertIsNone(mal["job_id"])
        self.assertEqual(trabajos.listar(), [])  # sin altas ni trabajos sin confirmar

    def _deps_fieles(self, **cambios):
        """Doble fiel de `alta`: avisa «probando», prueba con motor y escribe sin avisar."""
        from gestor_modelos import trabajos

        modulo = SimpleNamespace(probar_spec=lambda spec, ident: ("ok", "prueba", 1.0))
        fases = []

        def reintentar(pendientes, al_progreso=None):
            al_progreso("probando modelo-a")
            modulo.probar_spec({}, "modelo-a")
            vivos = [t for t in trabajos.listar() if t["tipo"] == "probar_pendientes"]
            fases.append((vivos[-1]["meta"]["fase"], vivos[-1]["id"]))
            return [{"estado": "ok", "ident": "modelo-a"}]

        base = {"modulo_prueba": modulo, "reintentar": reintentar}
        base.update(cambios)
        return self.deps(**base), fases

    def test_probar_pendientes_confirmado_y_propagacion_desconocida(self):
        d, fases = self._deps_fieles()
        hv = self.ma.huella_pendientes(d.pendientes())
        sal = self.correr(
            self.orden(
                "probar_pendientes", confirmacion=self.firmar("pendientes.probar", hv)
            ),
            deps=d,
        )
        self.assertEqual(sal["estado"], "completado", sal["error"])
        self.assertEqual(sal["altas"], {"ok": 1})
        self.assertEqual([f for f, _ in fases], ["escribiendo_override"])
        self.assertFalse(sal["cancelable"])
        prop = sal["propagacion"]
        self.assertEqual(prop["estado"], "desconocido")
        self.assertIn("modelos-sincronizar", prop["automatizacion"])
        self.assertEqual(prop["destinos"], ["harnesses locales"])
        self.assertFalse(prop["iniciada_por_app"])
        self.assertTrue(sal["red"]["usa"])
        self.assertFalse(sal["lee_llavero"])
        self.assertEqual(self.ma.estado(sal["job_id"])["propagacion"], prop)

    def test_cancelacion_diferida_durante_escritura_de_override(self):
        ma = self.ma
        respuestas = []

        def reintentar(pendientes, al_progreso=None):
            al_progreso("probando modelo-a")
            d.modulo_prueba.probar_spec({}, "modelo-a")
            from gestor_modelos import trabajos

            vivos = [t for t in trabajos.listar() if t["tipo"] == "probar_pendientes"]
            fases.append((vivos[-1]["meta"]["fase"], vivos[-1]["id"]))
            respuestas.append(ma.cancelar(vivos[-1]["id"]))
            return [{"estado": "ok", "ident": "modelo-a"}]

        d, fases = self._deps_fieles(reintentar=reintentar)
        hv = self.ma.huella_pendientes(d.pendientes())
        sal = self.correr(
            self.orden(
                "probar_pendientes", confirmacion=self.firmar("pendientes.probar", hv)
            ),
            deps=d,
        )
        self.assertEqual(respuestas[0]["error"]["codigo"], "cancelacion_diferida")
        self.assertEqual(respuestas[0]["cancelable"], False)
        self.assertEqual([f for f, _ in fases], ["escribiendo_override"], sal["error"])
        self.assertEqual(sal["estado"], "cancelado")
        self.assertEqual(
            self.killpg.call_count, 0
        )  # ni al job ni al motor durante la escritura

    def test_despacho_app_api_sin_ordenes_detached(self):
        from gestor_modelos import app_api, app_api_frontera

        orden = self.orden("verificar_modelo", modelo_id="modelo-prueba")
        esperado = {"version_contrato": 1, "job_id": "abc123", "estado": "completado"}
        with (
            mock.patch.object(self.ma, "iniciar", return_value=esperado) as ini,
            mock.patch.object(app_api_frontera, "_despachar_instalar", return_value=None),
            mock.patch.object(self.ma, "estado", return_value=esperado) as est,
            mock.patch.object(self.ma, "cancelar", return_value=esperado) as can,
        ):
            sal = app_api.despachar(
                ["trabajo", "iniciar", "--json-stdin"],
                stdin=io.StringIO(json.dumps(orden)),
            )
            self.assertEqual(sal, esperado)
            self.assertEqual(ini.call_args.args[0], orden)
            self.assertEqual(
                app_api.despachar(["trabajo", "estado", "abc123", "--json"]), esperado
            )
            self.assertEqual(est.call_args.args[0], "abc123")
            self.assertEqual(
                app_api.despachar(["trabajo", "cancelar", "abc123", "--json"]), esperado
            )
            self.assertEqual(can.call_args.args[0], "abc123")
        for vieja in (
            ["verificar", "modelo-prueba"],
            ["recomendaciones", "--refrescar"],
            ["probar-pendientes"],
        ):
            self.assertEqual(app_api.despachar(vieja)["error"]["codigo"], "orden")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestC14(Aislado):
    """Correcciones exigidas: cinco hallazgos, sin red ni modelos reales."""

    def test_iniciar_devuelve_job_id_antes_de_ejecutar(self):
        from types import SimpleNamespace

        lanzados = []

        def lanzador(argv):
            lanzados.append(argv)
            return SimpleNamespace(pid=os.getpid())

        d = self.deps(
            lanzador=lanzador,
            refrescar=lambda al_progreso=None: self.fail("ejecutó en línea"),
        )
        sal = self.ma.iniciar(self.orden("refrescar_recomendaciones"), deps=d)
        self.assertEqual(sal["estado"], "aceptado")
        self.assertRegex(sal["job_id"], r"^[A-Za-z0-9_-]{1,64}$")
        self.assertEqual(len(lanzados), 1)
        self.assertEqual(
            lanzados[0],
            rutas.orden_python("gestor_modelos.mantenimiento_app", "--job", sal["job_id"]),
        )
        from gestor_modelos import trabajos

        t = trabajos.leer(sal["job_id"])
        self.assertEqual(t["pid"], os.getpid())
        self.assertIsNotNone(t["inicio"])
        self.assertEqual(t["estado"], "en_curso")
        self.assertIsNone(self.ma.estado(sal["job_id"])["progreso"]["hechos"])

    def test_huella_ata_la_instantanea_completa_y_no_trunca_el_conjunto(self):
        pendientes = {
            f"modelo-{i}": {
                "repo": f"org/m{i}",
                "sha": "a" * 40,
                "tipo": "chat",
                "snapshot": f"sha-{i}",
                "formato": "mlx",
                "archivos": {"a.bin": i},
                "vision": False,
                "origen": {"fuente": "huggingface"},
            }
            for i in range(25)
        }
        hv = self.ma.huella_pendientes(pendientes)
        cambiado = json.loads(json.dumps(pendientes))
        cambiado["modelo-0"]["archivos"] = {
            "a.bin": 999
        }  # campo que la huella vieja ignoraba
        self.assertNotEqual(hv, self.ma.huella_pendientes(cambiado))
        d = self.deps(pendientes=lambda: dict(pendientes))
        sal = self.ma.iniciar(
            self.orden(
                "probar_pendientes", confirmacion=self.firmar("pendientes.probar", hv)
            ),
            deps=d,
        )
        self.assertEqual(sal["total_pendientes"], 25)
        self.assertEqual(len(sal["pendientes"]), 25)  # visible, sin truncamiento
        recibido = []

        def reintentar(instantanea, al_progreso=None):
            recibido.append(instantanea)
            return [{"estado": "ok", "ident": "modelo-0"}]

        d = self.deps(pendientes=lambda: dict(pendientes), reintentar=reintentar)
        self.correr(
            self.orden(
                "probar_pendientes", confirmacion=self.firmar("pendientes.probar", hv)
            ),
            deps=d,
        )
        self.assertEqual(recibido, [pendientes])  # se procesa exactamente lo confirmado

        otra = iter([dict(pendientes), cambiado])

        def cambio_concurrente():
            return next(otra)

        d = self.deps(
            pendientes=cambio_concurrente,
            reintentar=lambda p, al_progreso=None: self.fail(
                "procesó otra instantánea"
            ),
        )
        final = self.correr(
            self.orden(
                "probar_pendientes", confirmacion=self.firmar("pendientes.probar", hv)
            ),
            deps=d,
        )
        self.assertEqual(final["error"]["codigo"], "pendientes")

    def test_refresco_publica_progreso_real_de_llamadas_hf(self):
        hf = SimpleNamespace(
            listar=lambda *a, **k: [],
            info_modelo=lambda *a, **k: {"archivos": []},
            leer_archivo=lambda *a, **k: b'{"hidden_size": 64}',
        )

        def refrescar(al_progreso=None):
            hf.listar("mlx", "text-generation", "trendingScore", 8)
            hf.info_modelo("org/nuevo", None, None)  # ruta de los candidatos MLX
            hf.leer_archivo("org/nuevo", "abc", "config.json", None)  # completar_config
            return {"candidatos": [], "fecha": "2026-11-24"}

        sal = self.correr(
            self.orden("refrescar_recomendaciones"),
            deps=self.deps(refrescar=refrescar, modulo_hf=hf),
        )
        self.assertEqual(sal["refresco"]["llamadas_hf"], 3)
        self.assertEqual(
            sal["progreso"], {"hechos": 3, "total": 55, "unidad": "llamadas"}
        )
        self.assertEqual(self.ma.estado(sal["job_id"])["progreso"], sal["progreso"])

    def test_cancelar_detiene_la_prueba_de_motor_y_valida_pid_inicio_y_lider(self):
        from gestor_modelos import trabajos

        marca = os.path.join(os.environ["GESTOR_PRUEBA"], "prueba-en-curso.json")
        liberar = threading.Event()
        marca_desaparecida = threading.Event()

        def probar(spec, ident):
            with open(marca, "w", encoding="utf-8") as f:
                json.dump({"grupo": os.getpid(), "motor": "mlx", "modelo": ident}, f)
            liberar.wait(5)
            try:
                os.unlink(marca)
            except OSError:
                pass
            marca_desaparecida.set()
            return "ok", "prueba", 1.0

        modulo = SimpleNamespace(probar_spec=probar)

        def reintentar(instantanea, al_progreso=None):
            al_progreso("probando modelo-a")
            modulo.probar_spec({}, "modelo-a")
            return [{"estado": "ok", "ident": "modelo-a"}]

        def senal(pid, sig):
            self.killpg(pid, sig)
            liberar.set()

        def esperar(segundos):
            # Espera con evento, no por tiempo: el hilo publica `marca_desaparecida`
            # tras borrar la marca; la espera sale cuando la marca ya no existe.
            marca_desaparecida.wait(segundos)

        d = self.deps(
            modulo_prueba=modulo,
            reintentar=reintentar,
            marca_prueba=marca,
            killpg=senal,
            esperar=esperar,
        )
        hv = self.ma.huella_pendientes(d.pendientes())
        aceptado = self.ma.iniciar(
            self.orden(
                "probar_pendientes", confirmacion=self.firmar("pendientes.probar", hv)
            ),
            deps=d,
        )
        jid = aceptado["job_id"]
        hilo = threading.Thread(
            target=self.ma._ejecutar_job, args=(jid,), kwargs={"deps": d}
        )
        hilo.start()
        for _ in range(200):
            t = trabajos.leer(jid) or {}
            if (t.get("meta") or {}).get("prueba_motor"):
                break
            time.sleep(0.01)
        marcado = (trabajos.leer(jid) or {})["meta"]["prueba_motor"]
        self.assertEqual(marcado["pid"], os.getpid())
        self.assertEqual(marcado["inicio"], self.ma._inicio_de(d, os.getpid()))
        respuesta = self.ma.cancelar(jid, deps=d)
        self.assertEqual(respuesta["estado"], "cancelando")
        self.assertEqual(self.killpg.call_args.args[0], os.getpid())
        cerrado = (trabajos.leer(jid) or {})["meta"]["prueba_motor"]["cierre"]
        self.assertEqual(cerrado, "confirmado")
        liberar.set()
        hilo.join(timeout=5)
        self.assertFalse(hilo.is_alive())
        self.assertEqual((trabajos.leer(jid) or {}).get("estado"), "cancelado")
        self.assertFalse(os.path.exists(marca))

    def test_sin_lider_no_se_senaliza_el_grupo_de_prueba(self):
        from gestor_modelos import trabajos

        jid = trabajos.registrar(
            "probar_pendientes",
            {
                "prueba_motor": {
                    "pid": os.getpid(),
                    "inicio": self.ma._inicio_de(self.deps(), os.getpid()),
                }
            },
        )["id"]
        d = self.deps(es_grupo=lambda pid: False)
        self.assertFalse(self.ma._detener_prueba_motor(trabajos, jid, d))
        self.assertEqual(self.killpg.call_count, 0)

    def test_registro_con_pid_inicio_antes_de_desbloquear_al_hijo(self):
        import fcntl

        from gestor_modelos import rutas, trabajos

        cerrojo = rutas.estado("trabajos.lock")
        bloqueado, lanzados, vistos = [], [], []

        def lanzador(argv):
            lanzados.append(argv)
            fd = os.open(cerrojo, os.O_CREAT | os.O_RDWR, 0o600)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                bloqueado.append(False)
            except BlockingIOError:
                bloqueado.append(True)  # el hijo no puede actuar mientras se registra
            finally:
                os.close(fd)
            return SimpleNamespace(pid=os.getpid())

        def barrera():
            t = trabajos.leer(lanzados[0][-1]) or {}
            vistos.append((t.get("pid"), t.get("inicio")))
            return self.ma._cerrojo_trabajos()

        d = self.deps(lanzador=lanzador, barrera=barrera)
        sal = self.ma.iniciar(self.orden("refrescar_recomendaciones"), deps=d)
        self.assertEqual(bloqueado, [True])
        t = trabajos.leer(sal["job_id"])
        self.assertEqual(t["pid"], os.getpid())
        self.assertIsNotNone(t["inicio"])
        self.assertEqual(t["meta"]["orden"], lanzados[0])
        self.assertEqual(t["estado"], "en_curso")
        self.ma._ejecutar_job(sal["job_id"], deps=d)
        self.assertEqual(vistos[0], (t["pid"], t["inicio"]))

    def test_sin_inicio_del_hijo_no_se_ejecuta_nada(self):
        from gestor_modelos import trabajos

        reloj = SimpleNamespace(inicio=lambda pid: None)
        sal = self.ma.iniciar(
            self.orden("refrescar_recomendaciones"), deps=self.deps(procesos=reloj)
        )
        self.assertEqual(sal["error"]["codigo"], "control")
        self.assertIsNone(sal["job_id"])
        self.assertEqual(self.killpg.call_count, 1)
        self.assertEqual(trabajos.listar(), [])

    def test_el_hijo_rechaza_un_trabajo_sin_pid_inicio(self):
        from gestor_modelos import trabajos

        jid = trabajos.registrar("refrescar_recomendaciones", {"datos": {}})["id"]
        d = self.deps(
            refrescar=lambda al_progreso=None: self.fail("ejecutó sin control")
        )
        sal = self.ma._ejecutar_job(jid, deps=d)
        self.assertEqual(sal["error"]["codigo"], "control")
        self.assertEqual(sal["job_id"], jid)

    def test_adaptador_refresco_real_cuenta_tambien_config_json(self):
        from gestor_modelos import (
            ajuste,
            credenciales,
            hardware,
            hf,
            motores,
            recomendaciones,
        )

        modelo = {"repo": "org/nuevo", "gated": False, "descargas": 10}
        info = {
            "repo": "org/nuevo",
            "sha": "a" * 40,
            "config": {},
            "archivos": [
                {"ruta": "config.json", "tam": 40},
                {"ruta": "model.safetensors", "tam": 1024},
            ],
            "safetensors_total": 10**9,
            "descargas": 10,
        }
        evalua = {
            "cabe": True,
            "motivo": "cabe",
            "contexto": 2048,
            "memoria_gib": 4.0,
            "tok_s": 50.0,
            "kv_kib": 32.0,
            "kv_fuente": "perfil",
            "activos": 10**9,
        }
        with (
            mock.patch.object(hf, "listar", side_effect=lambda *a, **k: [modelo]),
            mock.patch.object(
                hf, "info_modelo", side_effect=lambda *a, **k: dict(info)
            ),
            mock.patch.object(
                hf, "leer_archivo", side_effect=lambda *a, **k: b'{"hidden_size":64}'
            ),
            mock.patch.object(
                hf,
                "clasificar",
                side_effect=lambda *a, **k: {
                    "tipo": "chat",
                    "formato": "mlx",
                    "vision": False,
                    "motivo": "ok",
                },
            ),
            mock.patch.object(
                hf,
                "elegir_archivos",
                side_effect=lambda *a, **k: {"bytes": 1024, "cuantizacion": None},
            ),
            parches_motores.parchear(
                motores, "candidatos", side_effect=lambda *a, **k: [("mlx", {}, True)]
            ),
            mock.patch.object(
                ajuste, "contexto_del_config", side_effect=lambda *a, **k: 2048
            ),
            mock.patch.object(
                ajuste, "contexto_que_cabe", side_effect=lambda *a, **k: 2048
            ),
            mock.patch.object(
                ajuste, "evaluar", side_effect=lambda *a, **k: dict(evalua)
            ),
            mock.patch.object(ajuste, "calibracion", side_effect=lambda *a, **k: {}),
            mock.patch.object(
                hardware,
                "perfil",
                side_effect=lambda *a, **k: {
                    "chip": "M",
                    "ram_gib": 64,
                    "techo_wired_gib": 50,
                },
            ),
            mock.patch.object(credenciales, "leer", side_effect=lambda *a, **k: None),
            mock.patch.object(
                recomendaciones, "instalados", side_effect=lambda *a, **k: set()
            ),
            mock.patch.object(
                recomendaciones.origen_modelo,
                "lo_que_tengo",
                side_effect=lambda *a, **k: {},
            ),
        ):
            sal = self.correr(
                self.orden("refrescar_recomendaciones"),
                deps=self.deps(refrescar=None, modulo_hf=None),
            )
        # 8 listados + 1 info_modelo + 1 config.json por completar_config
        self.assertEqual(sal["refresco"]["llamadas_hf"], 10)
        self.assertEqual(sal["progreso"]["hechos"], 10)
        self.assertEqual(sal["estado"], "completado")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestT66(unittest.TestCase):
    """probar_pendientes con la prueba aplazada, con el módulo de prueba real y con un fallo inesperado.
    Reutiliza el aislamiento de `Aislado` sin heredar (y repetir) sus pruebas."""

    setUp, deps, orden, correr, firmar = (Aislado.setUp, Aislado.deps, Aislado.orden, Aislado.correr,
                                          Aislado.firmar)

    APLAZADA = "descargado y pendiente de prueba: se probará cuando la memoria esté libre"

    def _correr_pendientes(self, d):
        hv = self.ma.huella_pendientes(d.pendientes())
        return self.correr(
            self.orden("probar_pendientes", confirmacion=self.firmar("pendientes.probar", hv)), deps=d
        )

    def test_prueba_aplazada_no_es_un_fallo(self):
        d = self.deps(reintentar=lambda pendientes, al_progreso=None: [
            {"estado": "pendiente", "ident": "modelo-a", "detalle": self.APLAZADA}
        ])
        sal = self._correr_pendientes(d)
        self.assertEqual(sal["estado"], "completado", sal["error"])
        self.assertIsNone(sal["error"])
        self.assertEqual((sal["altas"], sal["aplazadas"]), ({"pendiente": 1}, 1))
        self.assertEqual(sal["aplazadas_detalle"], [{"ident": "modelo-a", "motivo": self.APLAZADA}])
        self.assertEqual((sal["reintento"]["automatico"], sal["reintento"]["quien"]), (True, "modelos-vigilante"))
        leido = self.ma.estado(sal["job_id"])
        self.assertEqual((leido["estado"], leido["aplazadas"]), ("completado", 1))
        self.assertEqual(leido["reintento"], sal["reintento"])

    def test_parar_el_motor_a_mitad_de_la_prueba_es_cancelar_y_no_un_fallo_del_modelo(self):
        """Al cancelar se para el servidor de prueba, y el probador lo cuenta como que no arrancó."""
        from gestor_modelos import trabajos
        for nombre in ("probar_spec", "probar_imagen_spec"):
            seguidas = []

            def probar(spec, ident):
                vivo = next(t for t in trabajos.listar() if t["tipo"] == "probar_pendientes" and t["estado"] == "en_curso")
                self.ma.cancelar(vivo["id"])
                return "fallo", "el servidor de prueba se cerró", None

            def reintentar(pendientes, al_progreso=None):
                seguidas.append(getattr(modulo, nombre)({}, "modelo-a"))
                return [{"estado": "fallo", "ident": "modelo-a", "detalle": "no debería llegar"}]
            modulo = SimpleNamespace(**{nombre: probar})
            sal = self._correr_pendientes(self.deps(modulo_prueba=modulo, reintentar=reintentar))
            self.assertEqual((sal["estado"], seguidas), ("cancelado", []), nombre)
            self.assertIs(getattr(modulo, nombre), probar)

    def test_sin_aplazadas_no_hay_reintento(self):
        sal = self._correr_pendientes(self.deps())
        self.assertEqual((sal["estado"], sal["aplazadas"], sal["reintento"]), ("completado", 0, None))

    def test_un_pendiente_sin_motor_no_descarga_y_dice_cual_instalar(self):
        """Aprobar una prueba no es aprobar una descarga: el motor se instala con su propia aprobación."""
        from gestor_modelos import motores
        pendiente = {"faro": {"tipo": "imagen", "archivo": "/datos/faro.safetensors", "origen": {}, "trabajo": None}}
        candidato = [("sd-cpp", {"nombre": "stable-diffusion.cpp"}, False)]
        with mock.patch.dict(sys.modules, {"motores_prueba": SimpleNamespace(nadie_trabajando=lambda: (True, ""))}), \
                mock.patch("gestor_modelos.rutas.exigir_nvme"), \
                parches_motores.parchear(motores, "candidatos", return_value=candidato), \
                parches_motores.parchear(motores, "binario", return_value=None), \
                parches_motores.parchear(motores, "instalar", side_effect=AssertionError("no se puede instalar")) as instalar:
            res = self.ma._reintentar_real(pendiente)
        instalar.assert_not_called()
        self.assertEqual([(r["estado"], r["ident"]) for r in res], [("pendiente", "faro")])
        self.assertIn("falta el motor stable-diffusion.cpp", res[0]["detalle"])
        self.assertIn("«sd-cpp»", res[0]["detalle"])

    def test_sin_doble_usa_el_motores_prueba_que_importa_alta(self):
        """Sin `modulo_prueba` inyectado se envuelve el módulo de nivel superior `motores_prueba` (el que usa
        alta.dar_de_alta con `import motores_prueba`); antes era `from . import` y fallaba con ImportError."""
        from gestor_modelos import trabajos
        fases = []
        falso = SimpleNamespace(probar_spec=lambda spec, ident: ("pendiente", "aplazada", None))

        def reintentar(pendientes, al_progreso=None):
            import motores_prueba   # como alta.py
            motores_prueba.probar_spec({}, "modelo-a")
            vivos = [t for t in trabajos.listar() if t["tipo"] == "probar_pendientes"]
            fases.append(vivos[-1]["meta"]["fase"])
            return [{"estado": "pendiente", "ident": "modelo-a", "detalle": self.APLAZADA}]

        with mock.patch.dict(sys.modules, {"motores_prueba": falso}):
            sal = self._correr_pendientes(self.deps(modulo_prueba=None, reintentar=reintentar))
            self.assertEqual(falso.probar_spec.__name__, "<lambda>")   # el envoltorio se retiró al terminar
        self.assertEqual(sal["estado"], "completado", sal["error"])
        self.assertEqual(fases, ["probando"])   # el envoltorio publicó la fase de la prueba

    def test_un_fallo_inesperado_dice_su_tipo(self):
        def reintentar(pendientes, al_progreso=None):
            raise KeyError("ruta/privada")

        sal = self._correr_pendientes(self.deps(reintentar=reintentar))
        self.assertEqual(sal["estado"], "fallido")
        self.assertEqual(sal["error"]["mensaje"], "el trabajo no se pudo completar (KeyError)")
        self.assertNotIn("ruta/privada", json.dumps(self.ma.estado(sal["job_id"]), ensure_ascii=False))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestB16Benchmark(unittest.TestCase):
    """Benchmark-ejecutar como trabajo. `medir` y `cargados` son dobles: nunca se carga un modelo."""

    setUp, orden = Aislado.setUp, Aislado.orden
    CAT = {"qwen-05b": {"motor": "mlx-serve", "motores": {"mlx-serve": {}, "llamacpp": {}}},
           "inkling": {"motor": "ollama", "motores": {"ollama": {}}}}
    E1 = {"tipo": "benchmark", "carga_s": 4.2, "tok_s_mediana": 251.3, "ttft_visible_mediana_s": 0.31}
    PRE = {"tipo": "prefill", "carga_s": 4.2, "resumen": {"512": {"prefill_frio_tok_s": 3100.0},
                                                         "8192": {"prefill_frio_tok_s": 5200.5}}}
    MEM = {"tipo": "memoria", "carga_s": 4.2, "memoria_gib": 2.31}

    def deps(self, **cambios):
        self.llamadas = []

        def medir(ident, motor, **kw):
            self.llamadas.append((ident, motor, kw))
            return [e for e, pedida in ((self.E1, kw["saltar"] == frozenset()), (self.PRE, kw["prefill"]),
                                        (self.MEM, kw["memoria"])) if pedida]
        base = {"catalogo": lambda: self.CAT, "medir": medir, "cargados": lambda: None,
                "lanzador": lambda argv: SimpleNamespace(pid=os.getpid()),
                "marca_prueba": os.path.join(os.environ["GESTOR_PRUEBA"], "prueba-en-curso.json"),
                "killpg": lambda pid, sig: None, "es_grupo": lambda pid: True, "esperar": lambda s: None}
        base.update(cambios)
        return self.ma.Deps(**base)

    def _orden(self, medidas=None, confirmar=True, modelo="qwen-05b", motor="mlx-serve", d=None):
        datos = {"version_contrato": 1, "tipo": "benchmark", "modelo_id": modelo, "motor": motor}
        if medidas is not None:
            datos["medidas"] = medidas
        if confirmar:
            hv = self.ma.huella_benchmark(modelo, motor, [m for m in self.ma.MEDIDAS_BENCHMARK
                                                          if m in (medidas or self.ma.MEDIDAS_BENCHMARK)])
            datos["confirmacion"] = _firma_clave.confirmacion(firmas, self.clave, "benchmark.ejecutar", hv)
        return datos

    def correr(self, datos, d):
        sal = self.ma.iniciar(datos, deps=d)
        self.assertEqual(sal["estado"], "aceptado", sal["error"])
        return self.ma._ejecutar_job(sal["job_id"], deps=d)

    def test_sin_confirmacion_da_huella_y_efectos_y_no_lanza_nada(self):
        lanzados = []
        d = self.deps(lanzador=lambda argv: lanzados.append(argv))
        sal = self.ma.iniciar(self._orden(["memoria", "ttft"], confirmar=False), deps=d)
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["job_id"]), ("fallido", "confirmacion", None))
        self.assertEqual(sal["confirmacion"]["huella"], self.ma.huella_benchmark("qwen-05b", "mlx-serve", ["ttft", "memoria"]))
        self.assertEqual(sal["benchmark"], {"modelo": "qwen-05b", "motor": "mlx-serve", "medidas": ["ttft", "memoria"]})
        self.assertEqual(len(sal["efectos"]), 3)
        self.assertNotEqual(sal["confirmacion"]["huella"], self.ma.huella_benchmark("qwen-05b", "llamacpp", ["ttft", "memoria"]))
        falsa = {**self._orden(["ttft"]), "confirmacion": {"confirmado": True, "huella": "0" * 64}}
        self.assertEqual(self.ma.iniciar(falsa, deps=d)["error"]["codigo"], "confirmacion")
        self.assertEqual(lanzados, [])

    def test_entradas_invalidas(self):
        d = self.deps()
        casos = {"entrada": [self._orden(modelo="../x"), self._orden(motor="Mal Motor"), self._orden(["velocidad"]),
                             {**self._orden(), "medidas": []}, {**self._orden(), "medidas": "ttft"}],
                 "modelo": [self._orden(modelo="no-existe")], "motor": [self._orden(motor="omlx")]}
        for codigo, ordenes in casos.items():
            for o in ordenes:
                self.assertEqual(self.ma.iniciar(o, deps=d)["error"]["codigo"], codigo, o)

    def test_completo_traduce_las_medidas(self):
        d = self.deps()
        sal = self.correr(self._orden(), d)
        self.assertEqual((sal["estado"], sal["error"], sal["aplazado"]), ("completado", None, None))
        self.assertEqual(sal["resultado"], {"ttft_s": 0.31, "prefill_tok_s": 5200.5,
                                            "prefill_por_longitud": {"512": 3100.0, "8192": 5200.5},
                                            "decode_tok_s": 251.3, "memoria_gib": 2.31, "carga_s": 4.2})
        self.assertEqual(sal["medidas_registradas"], ["benchmark", "prefill", "memoria"])
        ident, motor, kw = self.llamadas[0]
        self.assertEqual((ident, motor, kw["largo"], kw["prefill"], kw["memoria"], kw["saltar"]),
                         ("qwen-05b", "mlx-serve", False, True, True, frozenset()))
        leido = self.ma.estado(sal["job_id"])
        self.assertEqual((leido["estado"], leido["resultado"], leido["benchmark"]["motor"]),
                         ("completado", sal["resultado"], "mlx-serve"))

    def test_solo_prefill_no_pasa_por_el_benchmark_largo(self):
        sal = self.correr(self._orden(["prefill"]), self.deps())
        self.assertEqual(self.llamadas[0][2]["saltar"], frozenset({"benchmark"}))
        self.assertEqual((sal["resultado"]["ttft_s"], sal["resultado"]["decode_tok_s"], sal["resultado"]["prefill_tok_s"]),
                         (None, None, 5200.5))

    def test_aplazado_termina_completado_sin_estado_nuevo(self):
        from gestor_modelos import medidas

        def medir(*a, **k):
            raise medidas.Aplazada("hay modelos respondiendo: Inkling 2 Mini")
        sal = self.correr(self._orden(), self.deps(medir=medir))
        self.assertEqual((sal["estado"], sal["error"]), ("completado", None))
        self.assertEqual(sal["aplazado"], {"motivo": "hay modelos respondiendo: Inkling 2 Mini"})
        self.assertEqual((sal["resultado"], sal["medidas_registradas"]), (self.ma.RESULTADO_VACIO, []))
        self.assertEqual(self.ma.estado(sal["job_id"])["aplazado"], sal["aplazado"])

    # ── Parámetros, previsión e historial ──
    def test_opciones_validadas_y_atadas_a_la_huella(self):
        d = self.deps()
        base = self._orden(confirmar=False)
        for malo in ({"perfil": "turbo"}, {"longitudes_prompt": [999]}, {"longitudes_prompt": []},
                     {"profundidades_generacion": [True]}, {"longitudes_prompt": "1024"}):
            self.assertEqual(self.ma.iniciar({**base, **malo}, deps=d)["error"]["codigo"], "entrada", malo)
        sal = self.ma.iniciar({**base, "perfil": "rapido", "longitudes_prompt": [8192, 1024]}, deps=d)
        self.assertEqual(sal["benchmark"]["longitudes_prompt"], [1024, 8192])
        medidas = list(self.ma.MEDIDAS_BENCHMARK)
        self.assertEqual(sal["confirmacion"]["huella"], self.ma.huella_benchmark(
            "qwen-05b", "mlx-serve", medidas, {"perfil": "rapido", "longitudes_prompt": [1024, 8192]}))
        self.assertNotEqual(sal["confirmacion"]["huella"], self.ma.huella_benchmark("qwen-05b", "mlx-serve", medidas))
        self.assertEqual(self.ma.huella_benchmark("qwen-05b", "mlx-serve", medidas, {}),   # sin opciones, la de siempre
                         self.ma.huella_benchmark("qwen-05b", "mlx-serve", medidas))
        self.assertEqual(self.ma.LONGITUDES_PERMITIDAS, __import__("gestor_modelos.medidas", fromlist=["x"]).LONGITUDES_PREFILL)

    def test_prevision_antes_de_confirmar(self):
        filas = [{"tipo": "ejecucion", "estado": "completado", "modelo": "qwen-05b", "motor": "mlx-serve",
                  "perfil": "completo", "medidas_pedidas": list(self.ma.MEDIDAS_BENCHMARK), "longitudes_prompt": None,
                  "profundidades_generacion": None, "duracion_s": s, "fecha": "2026-11-24 22:00:00"} for s in (80, 100, 90)]
        filas.append({"tipo": "memoria", "modelo": "qwen-05b", "motor": "mlx-serve", "memoria_gib": 1.234,
                      "fecha": "2026-11-24 22:01:00"})
        p = self.ma.prevision_benchmark("qwen-05b", "mlx-serve", list(self.ma.MEDIDAS_BENCHMARK), {}, {},
                                        leer=lambda: filas)
        self.assertEqual((p["duracion_estimada_s"], p["memoria_estimada_gib"], p["necesita_carga"]), (90, 1.23, True))
        self.assertIn("3 ejecuciones", p["procedencia"]["duracion"])
        vacia = self.ma.prevision_benchmark("qwen-05b", "mlx-serve", ["ttft"], {"perfil": "rapido"}, {},
                                            leer=lambda: filas, prever=lambda e: {"evaluaciones": [
                                                {"configurado": True, "pedira_gib": 1.9, "origen": "estimado"}]})
        self.assertEqual((vacia["duracion_estimada_s"], vacia["memoria_estimada_gib"]), (None, 1.23))
        sin_nada = self.ma.prevision_benchmark("otro", "mlx-serve", ["ttft"], {}, {}, leer=lambda: [],
                                               prever=lambda e: {"evaluaciones": [{"configurado": True, "pedira_gib": 1.9}]})
        self.assertEqual(sin_nada["memoria_estimada_gib"], 1.9)
        sal = self.ma.iniciar(self._orden(confirmar=False), deps=self.deps(prevision=lambda *a: {"x": 1}))
        self.assertEqual(sal["prevision"], {"x": 1})                                 # va en la respuesta sin confirmar

    def test_ejecucion_al_historial_con_contexto_y_perfil(self):
        filas = []
        self.CAT = {**self.CAT, "qwen-05b": {**self.CAT["qwen-05b"], "contexto": 32768,
                                             "ruta": "/x/models--o--r/snapshots/" + "a" * 40}}
        d = self.deps(registrar=filas.append)
        datos = {**self._orden(confirmar=False), "perfil": "rapido"}
        hv = self.ma.iniciar(datos, deps=d)["confirmacion"]["huella"]
        confirmacion = _firma_clave.confirmacion(firmas, self.clave, "benchmark.ejecutar", hv)
        sal = self.correr({**datos, "confirmacion": confirmacion}, d)
        kw = self.llamadas[0][2]
        self.assertEqual((kw["contexto"], kw["repeticiones"], kw["longitudes"], kw["extra"]["job_id"], kw["extra"]["revision"]),
                         (32768, 1, (1024, 8192), sal["job_id"], "a" * 40))
        fila = filas[-1]
        self.assertEqual((fila["tipo"], fila["estado"], fila["job_id"], fila["perfil"]),
                         ("ejecucion", "completado", sal["job_id"], "rapido"))
        h = self.ma.historial_benchmark(leer=lambda: [{"fecha": "f", **fila}])
        e = h["ejecuciones"][0]
        self.assertEqual((e["job_id"], e["perfil"], e["revision"], e["cache"], e["resultado"]["memoria_gib"]),
                         (sal["job_id"], "rapido", "a" * 40, "mixta", 2.31))
        with self.assertRaises(ValueError):
            self.ma.historial_benchmark(limite=0, leer=lambda: [])

    def test_cuantizacion_de_los_datos_existentes(self):
        self.assertEqual(self.ma.cuantizacion_de({"ruta": "/m/Qwen3-8B-Q4_K_M.gguf"}), "Q4_K_M")
        self.assertEqual(self.ma.cuantizacion_de({"origen_descarga": {"repo": "mlx-community/Qwen2.5-0.5B-Instruct-4bit"}}),
                         "4bit")
        self.assertIsNone(self.ma.cuantizacion_de({"ruta": "/m/sin-pista"}))

    def test_motor_exclusivo_con_algo_cargado_no_mide(self):
        d = self.deps(cargados=lambda: "cargado: qwen-05b")
        sal = self.correr(self._orden(["decode"], modelo="inkling", motor="ollama"), d)
        self.assertEqual(sal["estado"], "completado")
        self.assertIn("ollama solo se mide sin nada cargado", sal["aplazado"]["motivo"])
        self.assertEqual(self.llamadas, [])

    def test_cola_de_uno(self):
        from gestor_modelos import trabajos
        d = self.deps()
        primero = self.ma.iniciar(self._orden(), deps=d)
        self.assertEqual(primero["estado"], "aceptado")
        with mock.patch.object(trabajos, "vivo", return_value=True):
            segundo = self.ma.iniciar(self._orden(["ttft"]), deps=d)
        self.assertEqual(segundo["error"]["codigo"], "ocupado")

    def test_la_cola_de_uno_se_decide_dentro_del_cerrojo(self):
        """Dos peticiones a la vez: las dos ven libre fuera del cerrojo, pero dentro ya hay uno registrado."""
        lanzados = []
        d = self.deps(lanzador=lambda argv: lanzados.append(argv) or SimpleNamespace(pid=os.getpid()))
        with mock.patch.object(self.ma, "_benchmark_vivo", side_effect=[False, True]) as vivo:
            sal = self.ma.iniciar(self._orden(), deps=d)
        self.assertEqual((sal["error"]["codigo"], sal["job_id"], lanzados), ("ocupado", None, []))
        self.assertEqual(vivo.call_count, 2)

    def test_verbo_benchmark_ejecutar(self):
        from gestor_modelos import app_api
        d = self.deps()   # antes de sustituir Deps: deps() construye el Deps real con los dobles
        with mock.patch.object(self.ma, "Deps", lambda: d):
            sal = app_api.despachar(["benchmark-ejecutar", "--json-stdin"],
                                    stdin=io.StringIO(json.dumps({"version_contrato": 1, "modelo": "qwen-05b",
                                                                  "motor": "llamacpp", "medidas": ["ttft"]})))
        self.assertEqual((sal["tipo"], sal["error"]["codigo"], sal["job_id"]), ("benchmark", "confirmacion", None))
        self.assertEqual(sal["benchmark"]["motor"], "llamacpp")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestHijoImportaElProbador(unittest.TestCase):
    def test_el_hijo_real_encuentra_motores_prueba(self):
        """Con el entorno y el cwd de `_lanzar_trabajador` (los del hijo real, que arranca con `-m
        gestor_modelos.mantenimiento_app`), `motores_prueba` se importa por su nombre de nivel superior."""
        from gestor_modelos import mantenimiento_app
        with mock.patch("subprocess.Popen") as popen:
            mantenimiento_app._lanzar_trabajador(["x"])
        kw = popen.call_args.kwargs
        r = subprocess.run(
            [sys.executable, "-c", "import gestor_modelos.mantenimiento_app, motores_prueba; "
             "print(callable(motores_prueba.probar_spec))"],
            cwd=kw["cwd"], env=kw["env"], capture_output=True, text=True, timeout=60,
        )
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "True"), r.stderr[-1500:])


if __name__ == "__main__":
    unittest.main()
