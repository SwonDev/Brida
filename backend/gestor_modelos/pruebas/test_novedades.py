"""Motores-descubrir y novedades-x. En un subproceso con GESTOR_PRUEBA; GitHub y agent-reach son dobles: ni red ni
navegador, y la recogida nunca se lanza de verdad."""
from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from types import SimpleNamespace

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
import shutil
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno   # noqa: E402
from gestor_modelos.pruebas._brida_lectora import BridaLectora, publicacion   # noqa: E402


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_novedades", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-b17-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


def respuesta(items=None, codigo=None):
    datos = {"ok": codigo is None, "items": items or []}
    if codigo:
        datos["error"] = {"code": codigo, "message": "x"}
    return SimpleNamespace(stdout=json.dumps(datos), returncode=0)


DOCTOR = SimpleNamespace(stdout="Agent Reach 1.6.1\n\nunverified   twitter      experimental  agent-reach check twitter\n",
                         returncode=0)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestNovedadesX(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import novedades, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.n = novedades
        for ruta in (novedades.CACHE_X, novedades.CONSULTAS_X, novedades.CACHE_MOTORES):
            if os.path.exists(ruta):
                os.remove(ruta)

        self._instalar_lector(True)

    def _instalar_lector(self, esta: bool):
        self.n.AGENT_REACH = sys.executable if esta else "/no-existe/agent-reach"

    def test_sin_el_lector_de_x_se_explica_y_no_se_lanza_nada(self):
        self._instalar_lector(False)
        no_lanzar = lambda *a, **k: self.fail("no hay nada que lanzar")   # noqa: E731
        for refrescar in (False, True):
            salida = self.n.novedades_x(refrescar, lanzar=no_lanzar)
            self.assertEqual((salida["estado"], salida["error"]["codigo"], salida["canal"]["estado"], salida["recogiendo"]),
                             ("no_disponible", "no_disponible", "no_instalado", False))
            self.assertIn("abre Brida y entra en X", salida["error"]["mensaje"])
            self.assertIn("menú Compartir", salida["error"]["mensaje"])
        self.assertFalse(self.n.quizas_recoger_x(True, lanzar=no_lanzar))

    def _consultas(self, consultas):
        from gestor_modelos import util
        util.guardar_json(self.n.CONSULTAS_X, {"version": 1, "limite_por_consulta": 5, "consultas": consultas})

    def test_crea_el_archivo_editable_con_las_consultas_iniciales(self):
        cfg = self.n.consultas_x()
        self.assertTrue(os.path.isfile(self.n.CONSULTAS_X))
        temas = {c["tema"] for c in cfg["consultas"]}
        self.assertTrue({"mlx-community", "lmstudio-community", "unsloth", "Qwen", "Gemma", "Llama", "Mistral",
                         "DeepSeek", "Inkling", "Hy4", "MLX", "mlx-lm", "llama.cpp", "Ollama", "MTPLX", "oMLX",
                         "Atomic", "Splash", "megakernel"} <= temas)
        self._consultas([{"tipo": "modelo", "tema": "Qwen", "consulta": "qwen"}, {"tipo": "otro", "tema": "x",
                         "consulta": "y"}, {"tipo": "motor", "tema": "x", "consulta": "z" * 101}, "basura"])
        self.assertEqual([c["consulta"] for c in self.n.consultas_x()["consultas"]], ["qwen"])

    def test_recoge_solo_campos_publicos_redactados(self):
        self._consultas([{"tipo": "modelo", "tema": "Qwen", "consulta": "qwen release"},
                         {"tipo": "motor", "tema": "oMLX", "consulta": "omlx"}])
        ordenes = []

        def ejecutar(orden, timeout):
            ordenes.append(orden)
            if orden[1:3] == ["doctor", "--text"]:
                return DOCTOR
            if orden[-1] == "qwen release":
                return respuesta([
                    {"url": "https://x.com/i/status/1", "author": "alibaba_qwen", "published_at":
                     "Sun Nov 22 18:26:21 +0000 2026", "text": "Qwen 4 sale hoy https://t.co/x token: hf_abcdefghijk",
                     "raw": {"cookie": "secreta"}},
                    {"url": "http://x.com/i/status/2", "author": "x", "text": "sin https"},
                    {"url": "https://evil.com/3", "author": "x", "text": "otro host"},
                    {"url": "https://x.com/i/status/4", "author": "no válido!", "text": "a" * 500}])
            return respuesta([{"url": "https://twitter.com/jundotkim/status/5", "author": "jundotkim",
                               "published_at": "2026-11-23T00:00:00Z", "text": "oMLX 0.8.3"}])
        datos = self.n.recoger_x(ejecutar=ejecutar, ahora=1_800_000_000)
        self.assertEqual(datos["estado"], "ok")
        self.assertEqual([o[-1] for o in ordenes if o[1] == "twitter"], ["qwen release", "omlx"])
        # Las opciones van antes y la consulta tras «--»: nunca se lee como opción.
        self.assertTrue(all(o[2:6] == ["search", "--limit", "5", "--"] for o in ordenes if o[1] == "twitter"))
        por = {i["enlace"]: i for i in datos["items"]}
        self.assertEqual(set(por), {"https://x.com/i/status/1", "https://x.com/i/status/4",
                                    "https://twitter.com/jundotkim/status/5"})
        q = por["https://x.com/i/status/1"]
        self.assertEqual((q["tipo"], q["nombre"], q["autor"], q["fecha"]), ("modelo", "Qwen", "alibaba_qwen",
                                                                             "2026-11-22T18:26:21+00:00"))
        self.assertNotIn("hf_abcdefghijk", q["resumen"])
        self.assertNotIn("https://t.co", q["resumen"])
        self.assertEqual(q["procedencia"], "agent-reach twitter search «qwen release»")
        self.assertIsNone(por["https://x.com/i/status/4"]["autor"])
        self.assertLessEqual(len(por["https://x.com/i/status/4"]["resumen"]), 280)
        self.assertNotIn("secreta", json.dumps(datos))     # nunca se guarda `raw` (cookies, sesión)
        self.assertEqual(datos["canal"], {"estado": "unverified", "verificado": False})
        self.assertEqual(json.load(open(self.n.CACHE_X))["items"], datos["items"])

    def test_consultas_que_parecen_opciones_no_se_usan(self):
        self._consultas([{"tipo": "modelo", "tema": "a", "consulta": "--backend=otro"},
                         {"tipo": "modelo", "tema": "b", "consulta": " -t 1"},
                         {"tipo": "modelo", "tema": "c", "consulta": "qwen\u202e"},
                         {"tipo": "modelo", "tema": "d", "consulta": "qwen\nrelease"},
                         {"tipo": "modelo", "tema": "e", "consulta": "Qwen release"}])
        self.assertEqual([c["consulta"] for c in self.n.consultas_x()["consultas"]], ["Qwen release"])

    def test_procedencia_y_resumen_redactados_y_sin_controles(self):
        self._consultas([{"tipo": "modelo", "tema": "Qwen", "consulta": "qwen hf_abcdefghijklmn"}])
        texto = "Qwen\u202e 4\u200b sale hoy"
        d = self.n.recoger_x(ejecutar=lambda o, t: DOCTOR if o[1] == "doctor" else respuesta(
            [{"url": "https://x.com/i/status/9", "author": "a", "text": texto}]))
        it = d["items"][0]
        self.assertNotIn("hf_abcdefghijklmn", it["procedencia"])
        self.assertNotIn("\u202e", it["resumen"])
        self.assertNotIn("\u200b", it["resumen"])

    def test_entorno_minimo_sin_credenciales(self):
        from unittest import mock
        with mock.patch.dict(os.environ, {"HF_TOKEN": "hf_secreto", "CIVITAI_API_KEY": "x", "HOME": "/home/x"}):
            env = self.n.entorno_minimo(PYTHONPATH="/p")
        self.assertNotIn("HF_TOKEN", env)
        self.assertNotIn("CIVITAI_API_KEY", env)
        self.assertEqual((env["HOME"], env["PYTHONPATH"]), ("/home/x", "/p"))
        self.assertTrue(set(env) <= set(self.n.ENTORNO_PERMITIDO) | {"PATH", "PYTHONPATH"})

    def test_entorno_minimo_pasa_el_guarda_de_bytecode(self):
        # El guarda vía con la lista cerrada: los procesos aparte no dejan .pyc junto a las fuentes cuando
        # quien los lanza ya lleva la variable (la suite la fija en todos sus subprocesos).
        from unittest import mock
        with mock.patch.dict(os.environ, {"PYTHONDONTWRITEBYTECODE": "1"}):
            env = self.n.entorno_minimo()
        self.assertEqual(env.get("PYTHONDONTWRITEBYTECODE"), "1")

    def test_el_cerrojo_pasa_al_hijo_y_no_hay_dos_recogidas(self):
        hijos = []

        def lanzar(orden, **kw):
            hijos.append((orden, os.dup(kw["pass_fds"][0])))   # el «hijo» conserva el descriptor heredado
        self.n.consultas_x()
        self.assertTrue(self.n._lanzar_recogida(lanzar))
        self.assertEqual(hijos[0][0][-2:], ["--cerrojo-fd", str(hijos[0][0][-1])])
        self.assertTrue(self.n._en_marcha())
        self.assertFalse(self.n._lanzar_recogida(lanzar))               # mientras el hijo lo tiene, no
        os.close(hijos[0][1])                                            # el hijo termina
        self.assertFalse(self.n._en_marcha())
        self.assertTrue(self.n._lanzar_recogida(lambda o, **k: None))

    def test_para_en_seco_ante_sesion_y_no_reintenta(self):
        self._consultas([{"tipo": "modelo", "tema": t, "consulta": t} for t in ("a", "b", "c")])
        llamadas = []

        def ejecutar(orden, timeout):
            llamadas.append(orden)
            return DOCTOR if orden[1] == "doctor" else respuesta(codigo="NEED_LOGIN")
        datos = self.n.recoger_x(ejecutar=ejecutar)
        self.assertEqual(datos["estado"], "requiere_sesion")
        self.assertEqual(len([o for o in llamadas if o[1] == "twitter"]), 1)
        self.assertFalse(any("login" in o or "setup" in o or "update" in o for o in llamadas))
        sal = self.n.novedades_x()
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("requiere_sesion", "requiere_sesion"))
        for codigo, estado in (("RATE_LIMITED", "limite"), ("BUSY", "limite"), ("PLATFORM_BLOCKED", "bloqueado"),
                               ("NEED_SETUP", "sin_configurar")):
            d = self.n.recoger_x(ejecutar=lambda o, t, c=codigo: DOCTOR if o[1] == "doctor" else respuesta(codigo=c))
            self.assertEqual(d["estado"], estado, codigo)

    def test_actualizar_bajo_demanda_una_vez_por_hora(self):
        from gestor_modelos import util
        lanzados = []
        lanzar = lambda *a, **k: lanzados.append(a[0])
        util.guardar_json(self.n.CACHE_X, {"estado": "ok", "ultimo_intento": 1000.0, "items": []})
        sal = self.n.novedades_x(refrescar=True, ahora=1000.0 + 1800, lanzar=lanzar)
        self.assertEqual((sal["aviso"], lanzados), ("solo se puede actualizar una vez por hora", []))
        self.assertEqual(sal["proximo_permitido"], self.n._iso(1000.0 + 3600))
        sal = self.n.novedades_x(refrescar=True, ahora=1000.0 + 3601, lanzar=lanzar)
        self.assertTrue(sal["recogiendo"])
        self.assertEqual(lanzados[0][-4:-2], ["gestor_modelos.novedades", "--recoger-x"])
        self.assertEqual(lanzados[0][-2], "--cerrojo-fd")                # El hijo hereda el cerrojo
        self.assertNotIn("cookie", json.dumps(sal).lower())

    def test_vigilante_cada_6_h_y_solo_ocioso(self):
        from gestor_modelos import util
        lanzados = []
        lanzar = lambda *a, **k: lanzados.append(a)
        self.n.consultas_x()
        util.guardar_json(self.n.CACHE_X, {"ultimo_intento": 10_000.0})
        self.assertFalse(self.n.quizas_recoger_x(False, ahora=10_000.0 + 7 * 3600, lanzar=lanzar))
        self.assertFalse(self.n.quizas_recoger_x(True, ahora=10_000.0 + 5 * 3600, lanzar=lanzar))
        self.assertTrue(self.n.quizas_recoger_x(True, ahora=10_000.0 + 6 * 3600 + 1, lanzar=lanzar))
        self.assertEqual(len(lanzados), 1)

    def test_recogida_muerta_no_queda_recogiendo(self):
        from gestor_modelos import util
        util.guardar_json(self.n.CACHE_X, {"estado": "ok", "recogiendo": True, "ultimo_intento": time.time() - 600})
        self.assertFalse(self.n.novedades_x()["recogiendo"])

    def test_reloj_atrasado_no_bloquea_la_actualizacion_de_x(self):
        from gestor_modelos import util
        lanzados = []
        lanzar = lambda *a, **k: lanzados.append(a[0])
        util.guardar_json(self.n.CACHE_X, {"estado": "ok", "recogiendo": True,
                                          "ultimo_intento": time.time() + 7200, "items": []})
        self.assertFalse(self.n.novedades_x()["recogiendo"])
        sal = self.n.novedades_x(refrescar=True, lanzar=lanzar)
        self.assertNotIn("aviso", sal)
        self.assertTrue(sal["recogiendo"])
        self.assertEqual(len(lanzados), 1)

    def test_reloj_atrasado_no_bloquea_el_vigilante_de_x(self):
        from gestor_modelos import util
        lanzados = []
        lanzar = lambda *a, **k: lanzados.append(a)
        self.n.consultas_x()
        util.guardar_json(self.n.CACHE_X, {"ultimo_intento": time.time() + 7200})
        self.assertTrue(self.n.quizas_recoger_x(True, ahora=time.time(), lanzar=lanzar))
        self.assertEqual(len(lanzados), 1)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestNovedadesXPorBrida(unittest.TestCase):
    """Con el buzón de Brida: `agent-reach` solo se usa si está cerrada."""

    def setUp(self):
        from unittest import mock

        from gestor_modelos import lectura_x, novedades, rutas, util
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.n, self.util, self.buzon = novedades, util, Path(lectura_x.carpeta())
        self.addCleanup(shutil.rmtree, self.buzon, True)
        self.buzon.mkdir(mode=0o700, parents=True, exist_ok=True)
        if os.path.exists(novedades.CACHE_X):
            os.remove(novedades.CACHE_X)
        self.n.AGENT_REACH = "/no-existe/agent-reach"
        for objeto, nombre, valor in ((novedades, "PAUSA_LECTURA_S", 0.0), (lectura_x, "RECOGIDA_S", 0.2), (lectura_x, "SONDEO_S", 0.002)):
            parche = mock.patch.object(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        self._consultas("qwen", "omlx", "splash")

    def _consultas(self, *consultas):
        self.util.guardar_json(self.n.CONSULTAS_X, {"version": 1, "limite_por_consulta": 5, "consultas": [
            {"tipo": "motor", "tema": c, "consulta": c} for c in consultas]})

    def _recoger(self, contestar, **mas):
        with BridaLectora(self.buzon, contestar) as brida:
            return self.n.recoger_x(ahora=1_800_000_000, **mas), [p["valor"] for p in brida.pedidos]

    def test_se_leen_con_brida_y_se_dice(self):
        no_usar = lambda *_: self.fail("con Brida abierta no hace falta agent-reach")   # noqa: E731
        datos, pedidas = self._recoger(lambda p: {"publicaciones": [publicacion(
            len(p["valor"]), f"{p['valor']} 2 sale hoy", enlaces=["https://github.com/a/motor"])]}, ejecutar=no_usar)
        self.assertEqual((datos["estado"], pedidas, datos["siguiente"]), ("ok", ["qwen", "omlx", "splash"], 0))
        item = datos["items"][0]
        self.assertEqual((item["autor"], item["fecha"], item["destino"]["identificador"]), ("ejemplo", "2026-12-26T10:00:00+00:00", "a/motor"))
        self.assertRegex(item["procedencia"], "^Brida, búsqueda en X «(qwen|omlx|splash)»$")
        salida = self.n.novedades_x()
        self.assertEqual((salida["estado"], salida["red"]["proveedores"], salida["canal"]), ("ok", ["X (Brida)"], {"estado": "ok", "verificado": True}))

    def test_con_brida_cerrada_se_usa_agent_reach_si_esta(self):
        datos = self.n.recoger_x(ejecutar=lambda o, t: DOCTOR if o[1] == "doctor" else respuesta(
            [{"url": "https://x.com/i/status/9", "author": "a", "text": "hola"}]), ahora=1_800_000_000)
        self.assertEqual((datos["estado"], datos["lector"], len(datos["items"])), ("ok", "agent-reach", 1))
        self.assertEqual(self.n.novedades_x()["red"]["proveedores"], ["X (agent-reach)"])

    def test_con_brida_cerrada_y_sin_agent_reach_se_pide_abrirla_y_no_hay_que_esperar_despues(self):
        previa = {"estado": "ok", "ts": 1.0, "items": [{"enlace": "https://x.com/a/status/1", "nombre": "a"}]}
        self.util.guardar_json(self.n.CACHE_X, previa)
        ahora = 1_800_000_000
        self.assertEqual(self.n.recoger_x(ahora=ahora)["estado"], "no_disponible")
        lanzados = []
        lanzar = lambda *a, **k: lanzados.append(a)   # noqa: E731
        salida = self.n.novedades_x(ahora=ahora)
        self.assertIn("abre Brida", salida["error"]["mensaje"])
        self.assertEqual(len(salida["items"]), 1)
        self.assertFalse(self.n.quizas_recoger_x(True, ahora=ahora + 1800, lanzar=lanzar))
        self.assertTrue(self.n.quizas_recoger_x(True, ahora=ahora + 3601, lanzar=lanzar))
        self.util.guardar_json(self.n.CACHE_X, {**previa, "estado": "no_disponible", "ultimo_intento": ahora})
        self.assertNotIn("aviso", self.n.novedades_x(refrescar=True, ahora=ahora + 60, lanzar=lanzar))
        self.assertEqual(len(lanzados), 2)

    def test_sin_entrar_en_x_en_uso_o_en_descanso_no_se_insiste(self):
        for estado, esperado in (("sin_sesion", "requiere_sesion"), ("ocupado", "limite"), ("descanso", "limite"), ("estructura", "bloqueado")):
            datos, pedidas = self._recoger(lambda _p, e=estado: {"estado": e, "mensaje": f"Pasa esto: {e}"})
            self.assertEqual((datos["estado"], pedidas), (esperado, ["qwen"]))
            salida = self.n.novedades_x()
            self.assertEqual(salida["error"], {"codigo": esperado, "mensaje": f"Pasa esto: {estado}"})

    def test_lo_leido_antes_de_parar_vale_y_la_siguiente_pasada_sigue_por_ahi(self):
        datos, pedidas = self._recoger(lambda p: {"publicaciones": [publicacion(1, "hola")]} if p["valor"] == "qwen"
                                       else {"estado": "ocupado", "mensaje": "El navegador de X está en uso."})
        self.assertEqual((datos["estado"], pedidas, len(datos["items"])), ("ok", ["qwen", "omlx"], 1))
        self.assertEqual(datos["errores"], ["«omlx»: El navegador de X está en uso."])
        self.assertEqual(self._recoger(lambda _p: {"estado": "vacia"})[1], ["omlx", "splash", "qwen"])

    def test_una_pasada_deja_lecturas_para_la_persona(self):
        self._consultas(*(f"c{n}" for n in range(30)))
        primera, segunda = (self._recoger(lambda _p: {"estado": "vacia"})[1] for _ in range(2))
        self.assertEqual((primera, segunda), ([f"c{n}" for n in range(20)], [f"c{n % 30}" for n in range(20, 40)]))

    def test_dos_sin_respuesta_seguidas_paran_la_pasada(self):
        datos, pedidas = self._recoger(lambda _p: {"estado": "sin_respuesta", "mensaje": "X no ha respondido a tiempo."})
        self.assertEqual((datos["estado"], pedidas), ("error", ["qwen", "omlx"]))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMotoresDescubrir(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import novedades
        self.n = novedades
        for ruta in (novedades.CACHE_X, novedades.CACHE_MOTORES):
            if os.path.exists(ruta):
                os.remove(ruta)

    def _get(self, urls):
        def get(url):
            urls.append(url)
            if "topic%3Amlx+topic%3Allm" in url:
                raise TimeoutError("lento")
            return {"items": [
                {"full_name": "ggml-org/llama.cpp", "created_at": "2023-03-10T00:00:00Z",
                 "pushed_at": "2026-11-24T00:00:00Z", "description": "LLM inference in C/C++", "stargazers_count": 9},
                {"full_name": "nuevo/motor-mlx", "created_at": "2026-11-20T00:00:00Z",
                 "pushed_at": "2026-11-23T00:00:00Z", "description": "Motor nuevo token: sk-abcdefghijklm",
                 "stargazers_count": 120},
                {"full_name": "../malo", "description": "x"}]}
        return get

    def test_busca_marca_lo_gestionado_y_no_instala(self):
        from gestor_modelos import util
        util.guardar_json(self.n.CACHE_X, {"items": [{"tipo": "motor", "nombre": "oMLX", "enlace": "https://x.com/i/status/5",
                                                      "procedencia": "agent-reach twitter search «omlx»",
                                                      "fecha": "2026-11-23T00:00:00+00:00", "resumen": "oMLX 0.8.3"},
                                                     {"tipo": "modelo", "nombre": "Qwen", "enlace": "https://x.com/i/status/6"}]})
        urls = []
        sal = self.n.motores_descubrir(get=self._get(urls), ahora=1_800_000_000)
        self.assertEqual((sal["estado"], sal["instala"], sal["desde_cache"]), ("ok", False, False))
        self.assertEqual(len(urls), len(self.n.CONSULTAS_GITHUB))
        self.assertTrue(all("pushed%3A%3E%3D" in u and "stars%3A%3E%3D50" in u for u in urls))
        por = {n["enlace"]: n for n in sal["novedades"]}
        self.assertTrue(por["https://github.com/ggml-org/llama.cpp"]["ya_gestionado"])
        nuevo = por["https://github.com/nuevo/motor-mlx"]
        self.assertEqual((nuevo["ya_gestionado"], nuevo["estrellas"], nuevo["fecha"]),
                         (False, 120, "2026-11-20T00:00:00+00:00"))
        self.assertNotIn("sk-abcdefghijklm", nuevo["resumen"])
        self.assertIn("https://x.com/i/status/5", por)                      # novedad de X marcada como motor
        self.assertNotIn("https://x.com/i/status/6", por)
        self.assertEqual(len(sal["errores"]), 1)                              # una consulta caída no tumba las demás
        self.assertEqual(sal["red"]["proveedores"], ["GitHub"])

    def test_categoria_con_regla_explicable(self):
        casos = [
            ((["apple-silicon", "inference-server", "llm", "mlx", "openai-api"], "LLM inference server for Apple Silicon"),
             "motor_texto"),
            (([], "Private AI meeting notes that stay on your computer. No meeting bot."), "cliente"),
            ((["ai", "agent", "macos"], "A private AI agent for Mac, iPad and iPhone"), "cliente"),
            ((["mlx", "flux"], "MLX native FLUX image generation, with a CLI"), "motor_imagen"),
            ((["mlx", "whisper"], "Speech recognition on Apple Silicon: CLI and server"), "motor_audio"),
            ((["mlx"], "Text-to-video inference engine (Wan2, LTX)"), "motor_video"),
            ((["macos", "inference"], "Desktop app with a built-in OpenAI-compatible server"), "motor_texto"),
            ((["desktop", "inference"], "Chat UI app for local inference"), "cliente"),
            ((["gguf", "llm"], "One command to find what runs on your hardware"), "otro"),
            ((["diffusers", "inference", "llama-cpp", "llm", "qwen", "vllm", "whisper"], "Inference platform"),
             "motor_texto"),
        ]
        for (topics, descripcion), esperada in casos:
            cat, motivo, _ = self.n.categoria(topics, descripcion)
            self.assertEqual(cat, esperada, (descripcion, motivo))
            self.assertTrue(motivo)
        self.assertIn("sin señal: se supone texto", self.n.categoria(["inference"], "fast engine")[1])
        # Bibliotecas de imagen, audio o vídeo sobre MLX/Metal cuentan como motor; de texto, no.
        self.assertEqual(self.n.categoria(["mlx", "tts"], "Pure-MLX speech synthesis")[:2],
                         ("motor_audio", "biblioteca de audio sobre MLX/Metal/Core ML"))
        self.assertEqual(self.n.categoria(["mlx"], "MLX port of a text-to-video model")[1],
                         "biblioteca de vídeo sobre MLX/Metal/Core ML")
        self.assertEqual(self.n.categoria(["gguf", "llm", "mlx"], "One command to find what runs")[0], "otro")

    def test_cada_novedad_lleva_categoria_y_los_motores_van_primero(self):
        def get(url):
            return {"items": [
                {"full_name": "a/cliente", "created_at": "2026-11-23T00:00:00Z", "description": "Desktop chat app",
                 "topics": ["macos"]},
                {"full_name": "b/motor", "created_at": "2026-11-01T00:00:00Z", "topics": ["inference-server", "mlx"],
                 "description": "MLX inference server"}]}
        sal = self.n.motores_descubrir(get=get, ahora=2_000_000_000)
        self.assertEqual([n["repo"] for n in sal["novedades"]], ["b/motor", "a/cliente"])
        self.assertEqual([n["categoria"] for n in sal["novedades"]], ["motor_texto", "cliente"])
        self.assertTrue(all({"categoria", "categoria_motivo", "modalidades", "topics"} <= set(n) for n in sal["novedades"]))
        self.assertEqual(sal["por_categoria"], {"motor_texto": 1, "motor_imagen": 0, "motor_audio": 0, "motor_video": 0,
                                                "cliente": 1, "otro": 0})

    def test_github_para_ante_limite_y_tiene_plazo_total(self):
        import urllib.error
        urls = []

        def limitado(url):
            urls.append(url)
            raise urllib.error.HTTPError(url, 429, "limite", {}, None)
        sal = self.n.motores_descubrir(get=limitado, ahora=3_000_000_000)
        self.assertEqual(len(urls), 1)                                   # no insiste
        self.assertIn("limita", sal["errores"][0])
        tiempos = iter([0, 0, 50, 50, 50, 50, 50, 50, 50, 50])
        novedades, errores = self.n._buscar_github(lambda u: {"items": []}, "2026-01-01", reloj=lambda: next(tiempos))
        self.assertIn("plazo total", errores[-1])

    def test_cache_de_24_h_y_actualizar_una_vez_por_hora(self):
        urls = []
        self.n.motores_descubrir(get=self._get(urls), ahora=1_000_000.0)
        antes = len(urls)
        sal = self.n.motores_descubrir(get=self._get(urls), ahora=1_000_000.0 + 3600 * 23)
        self.assertEqual((len(urls), sal["desde_cache"]), (antes, True))
        sal = self.n.motores_descubrir(refrescar=True, get=self._get(urls), ahora=1_000_000.0 + 1800)
        self.assertEqual((len(urls), sal["aviso"]), (antes, "solo se puede actualizar una vez por hora"))
        self.n.motores_descubrir(refrescar=True, get=self._get(urls), ahora=1_000_000.0 + 3601)
        self.assertEqual(len(urls), antes * 2)

    def test_la_busqueda_de_motores_usa_el_proxy_configurado(self):
        import socket
        import threading
        import urllib.request
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from unittest import mock
        from gestor_modelos import hf

        vistas = []

        class Manejador(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *a):
                pass

            def do_GET(self):
                vistas.append(self.path)
                cuerpo = json.dumps({"items": []}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

        srv = ThreadingHTTPServer(("127.0.0.1", 0), Manejador)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        proxy = f"http://127.0.0.1:{srv.server_address[1]}"
        real_getaddrinfo = socket.getaddrinfo

        def resolver(host, *a, **k):
            if host == "publico.prueba":
                raise socket.gaierror("sin DNS directo en la prueba")
            return real_getaddrinfo(host, *a, **k)

        with mock.patch.object(hf, "opciones_proxy", lambda: {"http": proxy}), \
                mock.patch.object(urllib.request, "proxy_bypass", lambda host: False), \
                mock.patch.object(socket, "getaddrinfo", resolver):
            datos = self.n._get_github("http://publico.prueba/ruta")
        self.assertEqual(datos["items"], [])
        self.assertEqual(vistas, ["http://publico.prueba/ruta"])

    def test_reloj_atrasado_no_bloquea_la_actualizacion_de_motores(self):
        from gestor_modelos import util
        urls = []
        util.guardar_json(self.n.CACHE_MOTORES, {"ts": time.time() + 7200, "fuentes": [],
                                               "novedades": [], "errores": []})
        sal = self.n.motores_descubrir(refrescar=True, get=self._get(urls), ahora=time.time())
        self.assertFalse(sal["desde_cache"])
        self.assertNotIn("aviso", sal)
        self.assertEqual(len(urls), len(self.n.CONSULTAS_GITHUB))

    def test_despacho_de_los_dos_verbos(self):
        from unittest import mock
        from gestor_modelos import app_api
        with mock.patch.object(self.n, "motores_descubrir", lambda refrescar=False: {"verbo": "m", "r": refrescar}), \
                mock.patch.object(self.n, "novedades_x", lambda refrescar=False: {"verbo": "x", "r": refrescar}):
            self.assertEqual(app_api.despachar(["motores-descubrir", "--json"], stdin=io.StringIO("")),
                             {"verbo": "m", "r": False})
            self.assertEqual(app_api.despachar(["novedades-x", "--json", "--refrescar"], stdin=io.StringIO("")),
                             {"verbo": "x", "r": True})
            self.assertNotEqual(app_api.despachar(["novedades-x", "--json", "--login"], stdin=io.StringIO("")),
                                {"verbo": "x", "r": False})
        src = open(entorno.binario_repositorio("modelos-control"), encoding="utf-8").read()
        self.assertIn('"benchmark-ejecutar", "motores-descubrir", "novedades-x",', src)


if __name__ == "__main__":
    unittest.main()
