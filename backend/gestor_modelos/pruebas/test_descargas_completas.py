"""Pruebas de comportamiento de descargas completas.

Seams observados (sin tocar internos):
  * `rangos.descargar_archivo`: pausa real por tramos y límite de caudal con `hf.abrir` inyectado.
  * `descargas`: pausa/reanudación de un trabajo de la cola sin perder lo descargado.
  * `hf` / `rutas`: espejo HF_ENDPOINT y proxy configurables, sin credenciales en mensajes.
  * `app_api`: órdenes nuevas de la app para pausar, reanudar y leer/guardar ajustes.
Se ejecutan en un subproceso con `GESTOR_PRUEBA` (cola y ajustes aislados).
"""

from __future__ import annotations

import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas.entorno import nombres_publicos  # noqa: E402
BASE_SANDBOX = rutas.NVME_PRUEBAS


def setUpModule():
    # Incidente: pruebas sin GESTOR_PRUEBA escribieron filas falsas en el estado real de descargas. Este módulo no
    # arranca sin aislamiento: falla antes de tocar nada, sin omitirse en silencio.
    from gestor_modelos import rutas
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA apuntando a una carpeta de pruebas; "
                           "el estado real de descargas no se toca desde las pruebas")


class TestDescargasCompletasAislado(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        # HOME propio: con GESTOR_PRUEBA, `rutas` se niega a arrancar con el HOME real de la cuenta.
        home = tempfile.mkdtemp(prefix="g4-home-", dir=BASE_SANDBOX)
        self.addCleanup(shutil.rmtree, home, ignore_errors=True)
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_descargas_completas",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                **entorno.entorno_aislado("g4-completas-", BASE_SANDBOX),
                "GESTOR_TEST_INTERNO": "1",
                "HOME": home,
                "BRIDA_TMP": rutas.BRIDA_TMP,
                "PYTHONDONTWRITEBYTECODE": "1",
                # Los mensajes de cola viajan traducidos; las aserciones en ES de este módulo exigen el
                # orden es explícito, no el idioma del entorno del equipo.
                "BRIDA_IDIOMA_ORDEN": "es",
            },
        )
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])
        # Para que `suite_pruebas.analizar` cuente los tests internos REALES y no
        # una envoltura omitida.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, r.stderr[-2000:])
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCorreccionesCritica1(unittest.TestCase):
    """"""

    def setUp(self):
        from gestor_modelos import descargas, rutas

        self.d, self.rutas = descargas, rutas
        self.tid = self.d.encolar(
            {"origen": "hf", "repo": "org/modelo"}, {"que": "org/modelo"}
        )["id"]

    def test_espejo_rechaza_hosts_privados_y_normaliza_ipv6(self):
        for valor in (
            "https://127.0.0.1",
            "https://localhost",
            "https://169.254.169.254",
            "https://10.0.0.1",
            "https://192.168.1.1",
            "https://172.16.0.1",
            "https://[::1]",
            "https://[fe80::1]",
            "https://[fd00::1]",
            "https://0.0.0.0",
        ):
            with self.assertRaises(ValueError, msg=valor):
                self.rutas.guardar_ajuste("hf_endpoint", valor)
        resuelve_loopback = [(2, 1, 6, "", ("127.0.0.1", 443))]
        with mock.patch("socket.getaddrinfo", return_value=resuelve_loopback):
            with self.assertRaises(ValueError):
                self.rutas.guardar_ajuste("hf_endpoint", "https://hf.interna.ejemplo")
        publica = [(2, 1, 6, "", ("2606:4700::1111", 443))]
        with mock.patch("socket.getaddrinfo", return_value=publica):
            self.rutas.guardar_ajuste("hf_endpoint", "https://[2606:4700::1111]")
        self.assertEqual("https://[2606:4700::1111]", self.rutas.ajuste("hf_endpoint"))

    def test_espejo_rechaza_cgnat_y_literal_privado_sin_resolver_dns(self):
        with self.assertRaises(ValueError, msg="https://100.64.0.1"):
            self.rutas.guardar_ajuste("hf_endpoint", "https://100.64.0.1")
        with mock.patch("socket.getaddrinfo", side_effect=AssertionError("no debió resolver DNS")):
            with self.assertRaises(ValueError):
                self.rutas.guardar_ajuste("hf_endpoint", "https://127.0.0.1")

    def test_token_no_se_envia_al_espejo_sin_confirmacion(self):
        from gestor_modelos import hf

        token = "hf_" + "a" * 34
        nombres_publicos(self, "hf-mirror.example")
        self.addCleanup(rutas.guardar_ajuste, "hf_endpoint", "https://huggingface.co")
        self.rutas.guardar_ajuste("hf_endpoint", "https://hf-mirror.example")

        def abrir_con():
            vistos = []

            class Opener:
                def open(self, peticion, timeout=None):
                    vistos.append(dict(peticion.header_items()))
                    return mock.Mock()

            with (
                mock.patch.object(hf, "_opener", return_value=Opener()),
                mock.patch.object(hf, "_dormir", lambda _: None),
            ):
                hf.abrir(hf.url("/api/models/org/modelo"), token=token)
            return vistos[0]

        self.rutas.guardar_ajuste("espejo_confiable", False)
        self.assertNotIn("Authorization", abrir_con())
        self.rutas.guardar_ajuste("espejo_confiable", True)
        self.assertIn("Authorization", abrir_con())
        self.rutas.guardar_ajuste("hf_endpoint", self.rutas.ajuste("hf_endpoint"))
        self.assertIn("Authorization", abrir_con(), "guardar el mismo servidor no retira la confianza")
        nombres_publicos(self, "otro-espejo.example")
        self.rutas.guardar_ajuste("hf_endpoint", "https://otro-espejo.example")
        self.assertNotIn("Authorization", abrir_con(), "la confianza dada a un servidor no pasa al siguiente")
        vistos = []

        class Opener:
            def open(self, peticion, timeout=None):
                vistos.append(peticion.headers)
                return mock.Mock()

        with (
            mock.patch.object(hf, "_opener", return_value=Opener()),
            mock.patch.object(hf, "_dormir", lambda _: None),
        ):
            hf.abrir("https://huggingface.co/api/x", token=token)
        self.assertEqual(f"Bearer {token}", vistos[0].get("Authorization"))

    def test_credencial_del_proxy_nunca_va_al_json_de_ajustes(self):
        from gestor_modelos import hf

        self.rutas.guardar_ajuste(
            "proxy_https", "http://usuario:clave-proxy@proxy.example:8080"
        )
        with open(self.rutas.AJUSTES, encoding="utf-8") as f:
            texto = f.read()
        self.assertNotIn("clave-proxy", texto)
        self.assertNotIn("usuario", texto)
        self.assertEqual("http://proxy.example:8080", self.rutas.ajuste("proxy_https"))
        self.assertIn("clave-proxy", hf.opciones_proxy()["https"])
        self.assertNotIn(
            "clave-proxy",
            hf.limpiar_secreto(hf.opciones_proxy()["https"], "clave-proxy"),
        )

    def test_pausa_se_rechaza_si_no_esta_descargando(self):
        for estado in ("preparando", "verificando", "en cola"):
            self.d._actualizar(self.tid, estado=estado)
            self.assertEqual("", self.d.pausar(self.tid))
            t = next(x for x in self.d.cola() if x["id"] == self.tid)
            self.assertEqual(estado, t["estado"])
        from gestor_modelos import app_api

        self.d._actualizar(self.tid, estado="verificando")
        sal = app_api.despachar(["trabajo", "pausar", self.tid, "--json"])
        self.assertEqual("error", sal["estado"])
        self.assertIn("descargando", sal["error"]["mensaje"])

    def test_civitai_no_admite_pausa(self):
        self.d._actualizar(
            self.tid, estado="descargando", entrada={"origen": "civitai"}
        )
        fila = next(x for x in self.d.cola_contrato() if x["id"] == self.tid)
        self.assertFalse(fila["pausable"])
        self.assertEqual("", self.d.pausar(self.tid))

    def test_ajuste_tolera_un_json_que_no_es_objeto(self):
        with open(self.rutas.AJUSTES, "w", encoding="utf-8") as f:
            f.write("[1, 2, 3]")
        with self.assertLogs("gestor_modelos.rutas", level="WARNING") as avisos:
            self.assertEqual(0, self.rutas.ajuste("descarga_limite_mib_s"))
        self.assertTrue(avisos.output)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRangosPausables(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import hf, rangos

        self.hf, self.rangos = hf, rangos
        self.tmp = tempfile.mkdtemp(prefix="g4-rangos-", dir=BASE_SANDBOX)
        self.repo, self.sha = "org/modelo", "a" * 40
        self.parche_trozo = mock.patch.object(rangos, "TROZO", 4096)
        self.parche_trozo.start()
        self.addCleanup(self.parche_trozo.stop)
        self.tam = rangos.TROZO * 2
        self.contenido = bytes(range(256)) * (self.tam // 256)
        self.sha256 = __import__("hashlib").sha256(self.contenido).hexdigest()
        self.peticiones: list[tuple[int, int]] = []

    def _respuesta(self, url, *, token=None, cabeceras=None, **kwargs):
        rango = (cabeceras or {}).get("Range") or ""
        respuesta = mock.Mock()
        if rango.startswith("bytes="):
            ini, fin = (int(x) for x in rango.removeprefix("bytes=").split("-"))
            self.peticiones.append((ini, fin))
            respuesta.status = 206
            respuesta.headers = {"Content-Range": f"bytes {ini}-{fin}/{self.tam}"}

            def leer(n, ini=ini, fin=fin):
                # El primer tramo acaba pronto; el segundo tarda lo suficiente
                # para que el observador pueda pausar entre los dos.
                time.sleep(0.01 if ini == 0 else 0.5)
                return io.BytesIO(self.contenido[ini : fin + 1]).read(n)

            respuesta.read = leer
        else:
            respuesta.status = 200
            respuesta.headers = {}
            respuesta.read = lambda n: b""
        respuesta.close = lambda: None
        return respuesta

    def test_pausa_guarda_tramos_y_reanuda_sin_repedirlos(self):
        """Pausar para la red, conserva el tramo hecho y reanuda solo lo que falta."""
        pausa = threading.Event()
        estados = []

        def progreso():
            blobs = os.path.join(self.tmp, "models--org--modelo", "blobs")
            if self.rangos.bytes_hechos(blobs) > 0 and not pausa.is_set():
                pausa.set()
                estados.append("pausado")

        with (
            mock.patch.object(self.hf, "abrir", self._respuesta),
            mock.patch.object(self.hf, "INTERVALO_PROGRESO", 0.01),
        ):
            self.rangos.descargar_archivo(
                self.repo,
                self.sha,
                "modelo.gguf",
                self.sha256,
                self.tam,
                self.tmp,
                "token-secreto",
                progreso,
                pausa=pausa,
            )
            carpeta = os.path.join(self.tmp, "models--org--modelo", "blobs")
            estado = __import__("json").load(
                open(self.rangos.estado(os.path.join(carpeta, self.sha256)))
            )
            self.assertEqual("pausado", estados[0] if estados else "")
            self.assertTrue(
                0 < len(estado["hechos"]) < 2,
                "la pausa debe conservar parte de los tramos",
            )
            self.assertFalse(
                os.path.exists(os.path.join(carpeta, self.sha256)),
                "no se activa un archivo a medias",
            )
            self.assertEqual(
                os.path.getsize(
                    self.rangos.parcial(os.path.join(carpeta, self.sha256))
                ),
                self.tam,
            )
            hechos_antes = sorted(estado["hechos"])
            peticiones_antes = len(self.peticiones)
            pausa.clear()
            enlace = self.rangos.descargar_archivo(
                self.repo,
                self.sha,
                "modelo.gguf",
                self.sha256,
                self.tam,
                self.tmp,
                "token-secreto",
                None,
                pausa=pausa,
            )
            self.assertTrue(os.path.isfile(enlace))
            self.assertEqual(
                self.sha256,
                __import__("hashlib").sha256(open(enlace, "rb").read()).hexdigest(),
            )
            estado_final = (
                __import__("json").load(
                    open(self.rangos.estado(os.path.join(carpeta, self.sha256)))
                )
                if os.path.exists(
                    self.rangos.estado(os.path.join(carpeta, self.sha256))
                )
                else {"hechos": [0, 1]}
            )
            self.assertEqual([0, 1], sorted(set(estado_final["hechos"] + hechos_antes)))
            for ini, _fin in self.peticiones[peticiones_antes:]:
                self.assertNotIn(
                    ini // self.rangos.TROZO,
                    hechos_antes,
                    "no se repite un tramo ya verificado",
                )

    def test_limite_de_caudal_respeta_el_numero_de_bytes(self):
        """El limitador reparte un presupuesto entre conexiones y duerme solo lo debido."""
        dormidos = []
        limite = self.rangos.Limitador(1024, dormir=dormidos.append)
        limite.tomar(1024)
        self.assertEqual([], dormidos)
        limite.tomar(1024)
        self.assertTrue(dormidos and dormidos[0] >= 0.9, dormidos)

    def test_sin_limite_no_duerme(self):
        limite = self.rangos.Limitador(
            0, dormir=lambda _: self.fail("no debe dormir sin límite")
        )
        limite.tomar(10 * 1024 * 1024)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestColaPausable(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import descargas

        self.d = descargas
        self.tid = self.d.encolar(
            {"origen": "hf", "repo": "org/modelo"}, {"que": "org/modelo"}
        )["id"]

    def test_pausar_y_reanudar_conservan_el_plan_y_el_progreso(self):
        self.d._actualizar(
            self.tid,
            estado="descargando",
            bytes_hechos=1234,
            bytes_total=5000,
            plan={"origen": "hf", "repo": "org/modelo", "sha": "b" * 40},
        )
        self.assertIn("pausada", self.d.pausar(self.tid))
        t = next(x for x in self.d.cola() if x["id"] == self.tid)
        self.assertEqual("pausada", t["estado"])
        self.assertEqual(1234, t["bytes_hechos"])
        self.assertEqual("b" * 40, t["plan"]["sha"])
        # El trabajador real sigue vivo durante una pausa; se simula para
        # comprobar que la reanudación ocurre en el MISMO trabajo.
        with mock.patch.object(self.d, "_es_mi_trabajador", return_value=True):
            self.assertIn("reanudada", self.d.reanudar(self.tid))
        t = next(x for x in self.d.cola() if x["id"] == self.tid)
        self.assertEqual("descargando", t["estado"])
        self.assertEqual(1234, t["bytes_hechos"])

    def test_revisar_no_marca_como_fallo_una_descarga_pausada(self):
        self.d._actualizar(self.tid, estado="pausada", pid=999999, inicio=123)
        self.d.revisar()
        t = next(x for x in self.d.cola() if x["id"] == self.tid)
        self.assertEqual("pausada", t["estado"])

    def test_la_cola_expone_que_se_puede_pausar(self):
        self.d._actualizar(self.tid, estado="descargando")
        t = next(x for x in self.d.cola_contrato() if x["id"] == self.tid)
        self.assertTrue(t["pausable"])
        self.d.pausar(self.tid)
        t = next(x for x in self.d.cola_contrato() if x["id"] == self.tid)
        self.assertTrue(t["pausable"])
        t = next(x for x in self.d.cola() if x["id"] == self.tid)
        self.assertNotIn("token", str(t))

    def test_pausar_no_toca_un_trabajo_ajeno(self):
        self.assertEqual("", self.d.pausar("id-que-no-existe"))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestConfiguracionTransferencia(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import hf, rutas

        self.hf, self.rutas = hf, rutas

    def test_espejo_hf_se_usa_en_las_url_y_en_el_hijo(self):
        nombres_publicos(self, "hf-mirror.example")
        self.addCleanup(rutas.guardar_ajuste, "hf_endpoint", "https://huggingface.co")
        self.rutas.guardar_ajuste("hf_endpoint", "https://hf-mirror.example")
        self.assertEqual("https://hf-mirror.example", self.hf.endpoint())
        self.assertTrue(
            self.hf.url("org/modelo/resolve/main/x.gguf").startswith(
                "https://hf-mirror.example/org/modelo/"
            )
        )
        entorno = self.hf._entorno_hijo(os.path.join(self.rutas.NVME_PRUEBAS, "hub"))
        self.assertEqual("https://hf-mirror.example", entorno["HF_ENDPOINT"])

    def test_espejo_rechaza_un_host_inalcanzable_o_con_credenciales(self):
        for valor in (
            "ftp://hf.example",
            "https://usuario:clave@hf.example",
            "https://hf.example/ruta",
        ):
            with self.assertRaises(ValueError):
                self.rutas.guardar_ajuste("hf_endpoint", valor)

    def test_proxy_configurable_y_nunca_se_registra_su_clave(self):
        from gestor_modelos import credenciales

        self.rutas.guardar_ajuste("proxy_http", "http://proxy-http.example:8080")
        self.rutas.guardar_ajuste(
            "proxy_https", "http://usuario:clave-proxy@proxy.example:8080"
        )
        manejadores = self.hf.opciones_proxy()
        self.assertEqual("http://proxy-http.example:8080", manejadores["http"])
        self.assertEqual("http://proxy.example:8080", self.rutas.ajuste("proxy_https"))
        # La credencial vive en credenciales.py, nunca en el JSON de ajustes.
        self.assertIn("clave-proxy", credenciales.leer_proxy("https"))
        self.assertIn("clave-proxy", manejadores["https"])
        self.assertNotIn(
            "clave-proxy", self.hf.limpiar_secreto(manejadores["https"], "clave-proxy")
        )
        entorno = self.hf._entorno_hijo(os.path.join(self.rutas.NVME_PRUEBAS, "hub"))
        self.assertNotIn(
            "clave-proxy",
            self.hf.limpiar_secreto(entorno["HTTPS_PROXY"], "clave-proxy"),
        )

    def test_credenciales_del_proxy_son_por_esquema_y_no_se_pisan(self):
        from gestor_modelos import credenciales, hf

        self.rutas.guardar_ajuste("proxy_http", "")
        self.rutas.guardar_ajuste("proxy_https", "")
        self.rutas.guardar_ajuste("proxy_http", "http://usuario-http:clave-http@proxy-http.example:8080")
        self.rutas.guardar_ajuste("proxy_https", "https://usuario-https:clave-https@proxy-https.example:8443")
        self.assertIn("clave-http", credenciales.leer_proxy("http"))
        self.assertIn("clave-https", credenciales.leer_proxy("https"))
        # Vaciar uno no borra la credencial del otro esquema.
        self.rutas.guardar_ajuste("proxy_https", "https://proxy-https.example:8443")
        self.assertIsNone(credenciales.leer_proxy("https"))
        self.assertIn("clave-http", credenciales.leer_proxy("http"))
        # Guardar uno no borra la credencial del otro esquema.
        self.rutas.guardar_ajuste("proxy_https", "https://usuario-https:clave-https@proxy-https.example:8443")
        self.assertIn("clave-http", credenciales.leer_proxy("http"))
        self.assertIn("clave-https", credenciales.leer_proxy("https"))
        self.assertIn("clave-http", hf.opciones_proxy()["http"])
        self.assertIn("clave-https", hf.opciones_proxy()["https"])
        # Y vaciar el https tampoco toca el http.
        self.rutas.guardar_ajuste("proxy_http", "")
        self.assertIsNone(credenciales.leer_proxy("http"))
        self.assertIn("clave-https", credenciales.leer_proxy("https"))

    def test_limite_de_caudal_por_defecto_es_sin_limite(self):
        self.assertEqual(0, self.rutas.ajuste("descarga_limite_mib_s"))
        self.rutas.guardar_ajuste("descarga_limite_mib_s", 20)
        self.assertEqual(20, self.rutas.ajuste("descarga_limite_mib_s"))
        with self.assertRaises(ValueError):
            self.rutas.guardar_ajuste("descarga_limite_mib_s", -1)

    def test_sin_la_biblioteca_no_se_descarga_ni_se_llama_a_la_red(self):
        with (
            mock.patch.object(self.rutas, "NVME", "/Volumes/NO-MONTADO-NVME"),
            mock.patch.object(
                self.hf,
                "abrir",
                side_effect=AssertionError("no debió hablar con la red"),
            ),
        ):
            with self.assertRaises(self.rutas.SinNvme):
                self.hf.descargar(
                    "org/modelo",
                    "a" * 40,
                    ["*.gguf"],
                    None,
                    os.path.join(self.rutas.NVME_PRUEBAS, "hub"),
                )


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestOrdenesApp(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import app_api, rutas

        self.api = app_api
        for clave, valor in (
            ("descarga_limite_mib_s", 0),
            ("hf_endpoint", "https://huggingface.co"),
            ("proxy_http", ""),
            ("proxy_https", ""),
        ):
            rutas.guardar_ajuste(clave, valor)

    def test_pausar_y_reanudar_por_cli(self):
        with (
            mock.patch(
                "gestor_modelos.descargas.pausar", return_value="Descarga pausada"
            ) as p,
            mock.patch(
                "gestor_modelos.descargas.reanudar", return_value="Descarga reanudada"
            ) as r,
        ):
            sal = self.api.despachar(["trabajo", "pausar", "abc123", "--json"])
            self.assertEqual("ok", sal["estado"])
            self.assertEqual("abc123", p.call_args.args[0])
            sal = self.api.despachar(["trabajo", "reanudar", "abc123", "--json"])
            self.assertEqual("ok", sal["estado"])
            self.assertEqual("abc123", r.call_args.args[0])

    def test_ajustes_de_transferencia_por_cli(self):
        nombres_publicos(self, "hf-mirror.example")
        self.addCleanup(rutas.guardar_ajuste, "hf_endpoint", "https://huggingface.co")
        sal = self.api.despachar(["descargas-ajustes", "--json"])
        self.assertEqual("ok", sal["estado"])
        self.assertEqual(0, sal["ajustes"]["descarga_limite_mib_s"])
        sal = self.api.despachar(
            ["descargas-ajustes", "--json-stdin"],
            io.StringIO(
                '{"descarga_limite_mib_s": 12, "hf_endpoint": "https://hf-mirror.example"}'
            ),
        )
        self.assertEqual("ok", sal["estado"])
        self.assertEqual(12, sal["ajustes"]["descarga_limite_mib_s"])
        self.assertEqual("https://hf-mirror.example", sal["ajustes"]["hf_endpoint"])

    def test_ajuste_invalido_no_se_guarda_y_no_revela_secreto(self):
        sal = self.api.despachar(
            ["descargas-ajustes", "--json-stdin"],
            io.StringIO(
                '{"proxy_http": "http://usuario:clave@proxy.example:8080", "inventado": 1}'
            ),
        )
        self.assertEqual("error", sal["estado"])
        self.assertNotIn("clave", str(sal))

    def test_el_registro_no_guarda_la_clave_del_proxy(self):
        from gestor_modelos import descargas

        with mock.patch.object(
            descargas, "REGISTRO", descargas.rutas.estado("descargas.log")
        ):
            descargas._log("fallo vía http://usuario:clave-proxy@proxy.example:8080")
        with open(descargas.REGISTRO, encoding="utf-8") as f:
            texto = f.read()
        self.assertNotIn("clave-proxy", texto)
        self.assertNotIn("usuario", texto)
        self.assertIn("***@", texto)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestDespachoCliG4(unittest.TestCase):
    """El CLI del borrador despacha las órdenes contra un sandbox propio."""

    def setUp(self):
        self.sandbox = tempfile.mkdtemp(prefix="g4-cli-", dir=BASE_SANDBOX)
        self.addCleanup(shutil.rmtree, self.sandbox, ignore_errors=True)
        # HOME de sandbox: los secretos del CLI (credenciales de proxy) caen aquí y nunca en el HOME real.
        self.home = tempfile.mkdtemp(prefix="g4-home-", dir=BASE_SANDBOX)
        self.addCleanup(shutil.rmtree, self.home, ignore_errors=True)
        os.makedirs(os.path.join(self.sandbox, "estado"))
        self.cli = entorno.binario_repositorio("modelos-control")
        self.entorno = entorno.entorno_aislado(sandbox=self.sandbox, GESTOR_LIB=LIB, HOME=self.home,
                                               BRIDA_TMP=rutas.BRIDA_TMP, PYTHONDONTWRITEBYTECODE="1")

    def _cli(self, *argv, entrada=None):
        proc = subprocess.run(
            [sys.executable, self.cli, *argv],
            cwd=LIB,
            env=self.entorno,
            input=entrada,
            capture_output=True,
            text=True,
            timeout=60,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr[-2000:])
        return json.loads(proc.stdout)

    def test_trabajo_pausar_por_cli(self):
        with open(
            os.path.join(self.sandbox, "estado", "descargas.json"),
            "w",
            encoding="utf-8",
        ) as f:
            json.dump([{"id": "abc123", "estado": "descargando", "entrada": {}}], f)
        sal = self._cli("trabajo", "pausar", "abc123", "--json")
        self.assertEqual("ok", sal["estado"])
        self.assertEqual("abc123", sal["id"])
        with open(
            os.path.join(self.sandbox, "estado", "descargas.json"), encoding="utf-8"
        ) as f:
            self.assertEqual("pausada", json.load(f)[0]["estado"])

    def test_descargas_ajustes_por_cli_sin_credenciales_en_la_salida(self):
        antes = self._foto_estado_referencia()
        sal = self._cli(
            "descargas-ajustes",
            "--json-stdin",
            entrada='{"proxy_https": "http://usuario:clave-proxy@proxy.example:8080"}',
        )
        self.assertEqual("ok", sal["estado"])
        sal = self._cli("descargas-ajustes", "--json")
        self.assertEqual("ok", sal["estado"])
        self.assertNotIn("clave-proxy", json.dumps(sal))
        self.assertEqual("http://proxy.example:8080", sal["ajustes"]["proxy_https"])
        # En modo prueba la credencial vive dentro del sandbox (`firmas-privadas`, 0700), nunca en el HOME de la
        # ejecución, sea cual sea ese HOME, ni en el estado compartido; el HOME de esta prueba tampoco recibe nada.
        ruta_credencial = Path(os.path.realpath(self.sandbox), "firmas-privadas", "proxy-https-credencial.txt")
        self.assertEqual(sorted(Path(self.home).rglob("proxy-*credencial*")), [])
        self.assertEqual(0o700, ruta_credencial.parent.stat().st_mode & 0o777)
        self.assertFalse(os.path.exists(os.path.join(self.sandbox, "firmas", "proxy-https-credencial.txt")))
        with ruta_credencial.open(encoding="utf-8") as f:
            self.assertIn("clave-proxy", f.read())
        self.assertEqual(0o600, ruta_credencial.stat().st_mode & 0o777)
        self.assertEqual(
            antes, self._foto_estado_referencia(), "el HOME de referencia recibió escrituras del CLI"
        )

    @staticmethod
    def _foto_estado_referencia():
        raiz = Path.home() / ".local" / "state"
        return sorted(str(p.relative_to(raiz)) for p in raiz.rglob("*")) if raiz.is_dir() else []


if __name__ == "__main__":
    unittest.main()
