"""Los lectores de `/health` cuentan los chats en curso por servidor dedicado.

El gestor en Rust atiende un modelo con servidor dedicado sin cambiar el modelo de la instancia y lo
declara como `"dedicados_en_vuelo": {"<id>": n}`. Quien decide si un modelo está en uso (la espera de
`_liberar_para`, `carga._uso`, el `trabajando` del menú y de `modelos-control estado`, su reposo y
`soltar`) tiene que sumarlo; sin el campo, como con el gestor original, cuenta 0.

Todo con dobles: sin HTTP, sin `launchctl` y con HOME y GESTOR_PRUEBA aislados en el subproceso.
"""

from __future__ import annotations

import ast
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unittest
from types import SimpleNamespace
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402

from gestor_modelos import rutas  # noqa: E402

DEDICADO = {"modelo": "otro", "en_vuelo": 1, "dedicados_en_vuelo": {"ded": 2}}
SIN_CAMPO = {"modelo": "otro", "en_vuelo": 1}


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        aislado = tempfile.mkdtemp(prefix="gestor-dedicados-", dir=rutas.NVME_PRUEBAS)
        casa = os.path.join(aislado, "casa")
        os.makedirs(casa)
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_dedicados_en_vuelo", "-v"],
            cwd=LIB, capture_output=True, text=True,
            env=entorno.entorno_aislado(sandbox=aislado, GESTOR_TEST_INTERNO="1", GESTOR_LIB=LIB, HOME=casa, PYTHONDONTWRITEBYTECODE="1"),
        )
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        self.assertGreater(int(m_ran.group(1)) if m_ran else 0, 0, r.stderr[-2000:])


def _cargar_control():
    ruta = os.path.join(LIB, "bin", "modelos-control")
    cargador = importlib.machinery.SourceFileLoader("modelos_control_dedicados", ruta)
    spec = importlib.util.spec_from_loader(cargador.name, cargador)
    modulo = importlib.util.module_from_spec(spec)
    cargador.exec_module(modulo)
    return modulo


class _Respuesta(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestFormato(unittest.TestCase):
    def test_el_campo_cuenta_solo_cuando_viene_y_es_un_entero(self):
        from gestor_modelos import util

        self.assertEqual(util.en_vuelo_dedicado(DEDICADO, "ded"), 2)
        self.assertEqual(util.en_vuelo_dedicado(SIN_CAMPO, "ded"), 0)
        self.assertEqual(util.en_vuelo_dedicado(None, "ded"), 0)
        self.assertEqual(util.en_vuelo_dedicado({"dedicados_en_vuelo": {"ded": "2"}}, "ded"), 0)
        self.assertEqual(util.en_vuelo_dedicado({"dedicados_en_vuelo": {"ded": True}}, "ded"), 0)
        self.assertEqual(util.en_vuelo_dedicado({"dedicados_en_vuelo": [1]}, "ded"), 0)
        # Si es el modelo activo de la instancia, ya lo cuenta su `en_vuelo`.
        self.assertEqual(util.en_vuelo_dedicado({"modelo": "ded", "dedicados_en_vuelo": {"ded": 2}}, "ded"), 0)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEnVueloDe(unittest.TestCase):
    """`_en_vuelo_de` de mcode-servidor, extraída tal cual del binario."""

    def _en_vuelo_de(self, salud: dict):
        from gestor_modelos import util

        nodo = entorno.nodo_servidor("_en_vuelo_de")

        def abrir(url, timeout):
            puerto = int(url.split(":")[2].split("/")[0])
            return _Respuesta(json.dumps(salud[puerto]).encode())

        urllib = mock.Mock()
        urllib.request.urlopen = abrir
        espacio = {"instancias": lambda: {"a": {"puerto": 1}, "b": {"puerto": 2}}, "urllib": urllib, "json": json,
                   "util": util, "gestor": SimpleNamespace(respondiendo=lambda: {"local": 1})}
        exec(compile(ast.Module([nodo], []), "mcode-servidor", "exec"), espacio)
        return espacio["_en_vuelo_de"]

    def test_suma_los_chats_del_dedicado(self):
        en_vuelo_de = self._en_vuelo_de({1: DEDICADO, 2: {"modelo": "ded", "en_vuelo": 3}})
        self.assertEqual(en_vuelo_de("ded", 9), 5)
        self.assertEqual(en_vuelo_de("otro", 9), 1)
        self.assertEqual(en_vuelo_de("local", 9), 1)

    def test_una_peticion_que_espera_a_otro_modelo_no_es_una_respuesta_del_que_habia(self):
        espera = {"modelo": "ded", "en_vuelo": 1, "respuestas": {}}
        responde = {"modelo": "otro", "en_vuelo": 2, "respuestas": {"ded": 1}}
        self.assertEqual(self._en_vuelo_de({1: espera, 2: espera})("ded", 9), 0)
        self.assertEqual(self._en_vuelo_de({1: espera, 2: responde})("ded", 9), 1)

    def test_sin_el_campo_cuenta_cero(self):
        self.assertEqual(self._en_vuelo_de({1: SIN_CAMPO, 2: SIN_CAMPO})("ded", 9), 0)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestUsoDeCarga(unittest.TestCase):
    def _uso(self, salud: dict) -> dict:
        from gestor_modelos import carga

        with mock.patch.object(carga, "_instancias", lambda: {"omp": (1, 11), "hermes": (2, 12)}), \
                mock.patch.object(carga, "_get", lambda puerto, ruta, espera=3.0: salud[puerto]):
            return carga._uso("ded")

    def test_el_dedicado_en_vuelo_cuenta_como_uso(self):
        uso = self._uso({1: DEDICADO, 2: SIN_CAMPO})
        self.assertEqual((uso["usuarios"], uso["en_vuelo"]), (["omp"], 2))
        self.assertEqual(uso["programas"], [{"programa": "omp", "contesta": True}])

    def test_sin_el_campo_no_hay_uso(self):
        self.assertEqual(self._uso({1: SIN_CAMPO, 2: None}), {"usuarios": [], "programas": [], "en_vuelo": 0, "sesiones": 0, "instancia": None})


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestTrabajandoDelMenu(unittest.TestCase):
    def _modelo(self, salud: dict, motor: str | None = None, suyo: bool = True) -> dict:
        from types import SimpleNamespace

        from gestor_modelos import estado

        vig = os.path.join(tempfile.mkdtemp(prefix="vig-", dir=os.environ["GESTOR_PRUEBA"]), "vigilante.json")
        with open(vig, "w", encoding="utf-8") as f:
            json.dump({"sueltos": []}, f)
        falso = SimpleNamespace(escucha=lambda p: True, inicio=lambda pid: 1, huella_gib=lambda pid: None,
                                huella_motor_gib=lambda pid, motor=None: None, wired_gib=lambda: 1.0,
                                ram_total_gib=lambda: 128, memoria_usada_gib=lambda: 40.0, presion_memoria=lambda: 1)
        catalogo = {"ded": {"propio": True, "puerto": 30, "servicio": "s", "motor": motor}}

        def json_local(puerto, ruta):
            if motor == "uzu" and puerto == 30:
                return {"data": []} if ruta == "/v1/models" else None
            if ruta == "/health":
                return salud.get(puerto, {"status": "ok"})
            return [] if ruta == "/slots" else None

        with mock.patch.object(estado, "catalogo", lambda: catalogo), \
                mock.patch.object(estado, "instancias", lambda: {"omp": (1, 11)}), \
                mock.patch.object(estado, "_proc", falso), \
                mock.patch.object(estado, "_pids_de", lambda puertos: {}), \
                mock.patch.object(estado, "_json_local", json_local), \
                mock.patch.object(estado.registro_puertos, "es_su_servidor", lambda *a, **k: (suyo, None)), \
                mock.patch.object(estado, "VIGILANTE_JSON", vig):
            snap = estado.estado_menu()
        return next(m for m in snap["modelos"] if m["id"] == "ded")

    def test_el_dedicado_en_vuelo_esta_trabajando(self):
        self.assertTrue(self._modelo({1: DEDICADO})["trabajando"])

    def test_sin_el_campo_no_trabaja(self):
        self.assertFalse(self._modelo({1: SIN_CAMPO})["trabajando"])

    def test_un_motor_sin_health_encendido_sale_activo(self):
        self.assertTrue(self._modelo({1: SIN_CAMPO}, motor="uzu")["activo"])

    def test_si_en_su_puerto_contesta_otro_programa_no_esta_encendido(self):
        ficha = self._modelo({1: SIN_CAMPO}, suyo=False)
        self.assertEqual((ficha["activo"], ficha["trabajando"], ficha["ram_gib"]), (False, False, None))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestModelosControl(unittest.TestCase):
    """El reposo y `soltar` no apagan un servicio con un chat dedicado en curso."""

    def setUp(self):
        self.mc = _cargar_control()
        self.log = os.path.join(tempfile.mkdtemp(prefix="log-", dir=os.environ["GESTOR_PRUEBA"]), "s.log")
        open(self.log, "w").close()
        hace_una_hora = time.time() - 3600
        os.utime(self.log, (hace_una_hora, hace_una_hora))

    def test_un_motor_sin_health_se_pregunta_en_su_ruta(self):
        mc, pedidas = self.mc, []
        mc.get = lambda url, plazo=2: pedidas.append(url) or ({"data": []} if url.endswith("/v1/models") else None)
        self.assertTrue(mc.servicio_activo({"puerto": 30, "motor": "uzu"}))
        self.assertFalse(mc.servicio_activo({"puerto": 30, "motor": "llamacpp"}))
        self.assertEqual([u.rsplit(":30", 1)[1] for u in pedidas], ["/v1/models", "/health"])

    def _parados(self, salud: dict, orden) -> list:
        from gestor_modelos import retencion

        mc = self.mc
        parados = []
        catalogo = {"ded": {"propio": True, "servicio": "s", "puerto": 30}}
        with mock.patch.object(mc, "catalogo", lambda: catalogo), \
                mock.patch.object(mc, "instancias", lambda: {"omp": (1, 11)}), \
                mock.patch.object(mc, "get", lambda url, timeout=2.0, **_k: salud.get(int(url.split(":")[2].split("/")[0]))), \
                mock.patch.object(mc, "post", lambda url, timeout=60.0: None), \
                mock.patch.object(mc, "servicio_activo", lambda spec: True), \
                mock.patch.object(mc, "ocupado", lambda spec: False), \
                mock.patch.object(mc, "sesiones_abiertas", lambda ident: []), \
                mock.patch.object(mc, "log_de", lambda servicio: self.log), \
                mock.patch.object(mc, "parar_servicio", lambda servicio, puerto=None, motor=None: parados.append(servicio)), \
                mock.patch.object(retencion, "de", lambda ident: {}), \
                mock.patch("sys.stdout", io.StringIO()):
            orden()
        return parados

    def test_el_reposo_respeta_el_dedicado_en_vuelo(self):
        self.assertEqual(self._parados({1: DEDICADO}, lambda: self.mc.reposo(1)), [])
        self.assertEqual(self._parados({1: SIN_CAMPO}, lambda: self.mc.reposo(1)), ["s"])

    def test_soltar_respeta_el_dedicado_en_vuelo(self):
        self.assertEqual(self._parados({1: DEDICADO}, lambda: self.mc.soltar("omp")), [])
        self.assertEqual(self._parados({1: SIN_CAMPO}, lambda: self.mc.soltar("omp")), ["s"])

    def test_estado_lo_muestra_trabajando(self):
        mc = self.mc

        def trabajando(salud: dict) -> bool:
            catalogo = {"ded": {"propio": True, "servicio": "s", "puerto": 30}}
            with mock.patch.object(mc, "catalogo", lambda: catalogo), \
                    mock.patch.object(mc, "instancias", lambda: {"omp": (1, 11)}), \
                    mock.patch.object(mc, "servidores", lambda: []), \
                    mock.patch.object(mc, "get", lambda url, timeout=2.0, **_k: salud.get(1)), \
                    mock.patch.object(mc, "servicio_activo", lambda spec: True), \
                    mock.patch.object(mc, "ocupado", lambda spec: False), \
                    mock.patch.object(mc, "wired_gib", lambda: 1.0), \
                    mock.patch.object(mc, "ram_total_gib", lambda: 128):
                return mc.estado()["modelos"][0]["trabajando"]

        self.assertTrue(trabajando({1: DEDICADO}))
        self.assertFalse(trabajando({1: SIN_CAMPO}))

    def _cambiar(self, orden, *, salud: dict, conectado: bool = False, falla: bool = False) -> list[str]:
        """Lo que hace con el modelo encendido `orden(mc)`: apagarlo, sincronizar, encenderlo. `conectado`: alguien habla con su
        motor sin pasar por Brida."""
        from gestor_modelos import carga, procesos
        mc, hechos = self.mc, []
        catalogo = {"ded": {"propio": True, "servicio": "s", "puerto": 30, "motor": "llamacpp", "motor_elegido": "a",
                            "contexto_nativo": 65536, "motores": {"a": {}, "b": {}}}}

        def sincronizar(orden, **_k):
            if not str(orden[-1]).endswith("modelos-sincronizar"):
                return SimpleNamespace(returncode=0, stdout="", stderr="")
            hechos.append("sincronizar")
            if falla:
                raise subprocess.TimeoutExpired("modelos-sincronizar", 600)
        with mock.patch.object(mc, "catalogo", lambda: catalogo), mock.patch.object(carga, "_catalogo", lambda: catalogo), \
                mock.patch.object(carga, "salud_instancias", lambda: {"omp": (1, salud)}), \
                mock.patch.object(carga, "_get", lambda *a, **k: None), mock.patch.object(carga, "_su_salud", lambda i, s, **_k: {"status": "ok"}), \
                mock.patch.object(procesos, "con_clientes", lambda p: conectado), \
                mock.patch.object(mc, "servicio_activo", lambda spec: True), \
                mock.patch.object(mc, "opciones_contexto", lambda spec: [32768]), \
                mock.patch.object(mc, "_hermes_contexto", lambda *a: None), \
                mock.patch.object(mc, "_cambiar_ajustes_de_modelos", lambda: contextlib.nullcontext(self.ajustes)), \
                mock.patch.object(mc.subprocess, "run", sincronizar), \
                mock.patch.object(mc, "descargar", lambda i: hechos.append("apagar") or True), \
                mock.patch.object(mc, "cargar", lambda i: hechos.append("encender")), \
                mock.patch.object(mc.time, "sleep", lambda s: None):
            try:
                orden(mc)
            except (SystemExit, subprocess.TimeoutExpired) as fallo:
                hechos.append(str(fallo))
        return hechos

    AJUSTES = {"contexto": lambda mc: mc.fijar_contexto("ded", 32768), "capas": lambda mc: mc.fijar_carga("ded", "flash_attn", "on"),
               "motor": lambda mc: mc.fijar_motor("ded", "b", origen="auto")}

    def test_cambiar_un_ajuste_no_corta_una_respuesta(self):
        """El Asistente cambia ajustes sin preguntar: volver a cargar el modelo no puede cortar a quien está recibiendo una respuesta."""
        for nombre, orden in self.AJUSTES.items():
            for salud, conectado in ((DEDICADO, False), ({"modelo": "ded", "en_vuelo": 1}, False), (SIN_CAMPO, True)):
                with self.subTest(ajuste=nombre, salud=salud, conectado=conectado):
                    self.ajustes = {}
                    hechos = self._cambiar(orden, salud=salud, conectado=conectado)
                    self.assertEqual((len(hechos), self.ajustes), (1, {}), hechos)
                    self.assertIn("sigue respondiendo y no se ha cambiado nada", hechos[0])

    def test_sin_nadie_contestando_se_vuelve_a_cargar_con_el_ajuste(self):
        for nombre, orden in self.AJUSTES.items():
            with self.subTest(ajuste=nombre):
                self.ajustes = {}
                self.assertEqual(self._cambiar(orden, salud=SIN_CAMPO), ["apagar", "sincronizar", "encender"])
                self.assertTrue(self.ajustes["ded"])

    def test_si_el_cambio_falla_el_modelo_vuelve_a_quedar_encendido(self):
        self.ajustes = {}
        self.assertEqual(self._cambiar(self.AJUSTES["contexto"], salud=SIN_CAMPO, falla=True)[:3], ["apagar", "sincronizar", "encender"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestPruebasPesadas(unittest.TestCase):
    """Una prueba pesada no se lanza sobre un chat con un chat dedicado en curso."""

    def test_el_chat_no_esta_ocioso_con_un_dedicado_en_vuelo(self):
        from gestor_modelos import pruebas_pesadas

        carpeta = os.path.join(pruebas_pesadas.H, ".config", "modelos-locales")
        os.makedirs(carpeta, exist_ok=True)
        with open(os.path.join(carpeta, "instancias.json"), "w", encoding="utf-8") as f:
            json.dump({"omp": {"puerto": 1}}, f)
        servicio = {"id": "ded", "puerto": 30}

        def ocioso(salud: dict) -> bool:
            def get(url):
                puerto, ruta = url.split(":")[2].split("/", 1)
                if puerto == "30":
                    return [] if ruta == "slots" else {"status": "ok"}
                return salud.get(int(puerto))
            return pruebas_pesadas.chat_ocioso(servicio, get=get)

        self.assertFalse(ocioso({1: DEDICADO}))
        self.assertTrue(ocioso({1: SIN_CAMPO}))


if __name__ == "__main__":
    unittest.main()
