"""Pruebas del gateway de modalidades: _proxy, _liberar_para y servir_modelo.

Se extraen con AST de `mcode-servidor` y se ejecutan con dobles de lo que tocan: sin cargar
modelos, sin red y sin tocar el estado real. Se comprueba:
  · el chat (sin modalidad) va por `asegurar_backend`: reenvía al puerto del gestor;
  · una modalidad NO pasa por `asegurar_backend` ni toca backend_*: solo comprueba la salud
    de su puerto compartido (403 para rutas fuera de la lista blanca, 503 si no responde);
  · el reenvío conservar el chat propio vivo y un solo servidor tras la petición de modalidad;
  · la música bloquea parámetros de archivo en GET /v1/audio (y pasa otros parámetros);
  · una clonación sin consentimiento confirmado se rechaza antes de reenviar;
  · un exclusivo con un servidor protegido activo (Inkling :8811) no se carga
    (`_liberar_para` → False, y `servir_modelo` sale con 75);
  · un modelo sin protegido activo atraviesa el gateway.
"""
from __future__ import annotations

import ast
import io
import json
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from types import SimpleNamespace

LIB = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(LIB))

from gestor_modelos import cuerpo_peticion, idioma, modalidades
from gestor_modelos.pruebas import entorno

def _extraer(nombre: str):
    for fuente in entorno.fuentes_servidor():
        for nodo in ast.walk(ast.parse(Path(fuente).read_text(encoding="utf-8"))):
            if isinstance(nodo, ast.FunctionDef | ast.ClassDef) and nodo.name == nombre:
                return nodo
    raise KeyError(f"{nombre} no existe en mcode-servidor")


def _exec(nombre: str, ns: dict):
    exec(compile(ast.Module([_extraer(nombre)], []), "mcode-servidor", "exec"), ns)
    return ns[nombre]


class _RespuestaFalsa:
    def __init__(self, codigo=200, cabecera="application/json", cuerpo=b"ok"):
        self.status = codigo
        self.headers = {"Content-Type": cabecera}
        self._cuerpo = cuerpo

    def read(self):
        return self._cuerpo

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


class _RequestFalsa:
    def __init__(self, url, data=None, method=None, headers=None):
        self.url = url
        self.data = data
        self.method = method
        self.headers = headers


class _Self:
    """El self de Handler: cuerpo, cabeza y respuestas JSON/HTTP del proxy."""

    def __init__(self, path, tipo=""):
        self.client_address = ("127.0.0.1", 50000)
        self.path = path
        self.headers = {}
        if tipo:
            self.headers["Content-Type"] = tipo
        self.wfile = io.BytesIO()
        self._json_respuesta = None
        self._codigo = None

    def _sin_encender(self, _ident, motivo):
        return {"error": {"message": motivo}}

    def _esperar_turno(self, _turno, _abandonado):
        return True

    def _anotar_espera(self, *_a):
        pass

    def _json(self, datos, codigo=200):
        self._json_respuesta = (codigo, datos)
        self.send_response(codigo)
        self.wfile.write(json.dumps(datos).encode())

    def send_response(self, codigo):
        self._codigo = codigo

    def send_header(self, *args):
        pass

    def end_headers(self):
        pass


class TestProxyModalidades(unittest.TestCase):
    CATALOGO = {
        "asr1": {"modalidad": "asr", "compartido": {"puerto": 8822}},
        "tts1": {"modalidad": "tts", "compartido": {"puerto": 8823}},
        "musica1": {"modalidad": "musica", "compartido": {"puerto": 8824}},
        "chat1": {"motor": "mtplx", "puerto": 8100},
    }

    def setUp(self):
        self.fake_urlopen_llamadas = []
        self.llamadas = []
        self.cuentas = []   # las respuestas que empiezan (1) y acaban (-1), por modelo

    def _proxy(self, path, crudo=b"", tipo="application/json", ok=True, motivo="ok",
               salud=True, metodo="POST", capturar=None, suyo=True):
        if not hasattr(self, "gestor"):
            self.gestor = SimpleNamespace(
                catalogo=self.CATALOGO,
                refrescar_catalogo=lambda: None,
                capacidad_kv=lambda _i: None, kv=None, contar_respuesta=lambda *a: self.cuentas.append(a),
                asegurar_backend=lambda ident, turno: (turno.responde(self.gestor), self.llamadas.append(ident), (ok, motivo) if ok else (False, motivo))[2],
                backend_modelo="chat1", backend_externo=False, puerto_activo=8100, backend_pid=None,
                es_su_servidor=lambda *_a, **_k: suyo,
            )

        def fake_urlopen(peticion, timeout=None):
            self.fake_urlopen_llamadas.append(peticion)
            return _RespuestaFalsa(200, "application/json", b"respuesta-de-prueba")

        ns = {
            "gestor": self.gestor,
            "modalidades": modalidades,
            "cuerpo_peticion": cuerpo_peticion,
            "anotar_ajenos": lambda *_a: None,
            "puerto_de_modelo": lambda ident: self.CATALOGO[ident].get("puerto") or 8100,
            "_comprobar_modalidad": _exec("_comprobar_modalidad", {
                "gestor": self.gestor, "time": time, "idioma": idioma, "PLAZO_COMPROBAR_S": 0,
                "_contacto": lambda puerto, ruta: salud}),
            "idioma": idioma,
            "urllib": SimpleNamespace(request=SimpleNamespace(Request=_RequestFalsa,
                                                                urlopen=fake_urlopen)),
        }
        turnos = {"threading": threading, "time": time, "OCIOSO_PARA_CAMBIAR_S": 1, "MARGEN_GENERACION_KV": 0}
        ns |= {"Turno": _exec("Turno", turnos), "threading": threading, "tokens_estimados": len,
               "marcar_uso": lambda *_a: True, "registrar_uso": lambda *_a: None}
        proxy = _exec("_proxy", ns)
        self.self = _Self(path, tipo)
        self.self._reenviar = _exec("_reenviar", ns).__get__(self.self)
        proxy(self.self, metodo, crudo)
        return self.self

    def test_chat_va_por_asegurar_como_el_vivo(self):
        crudo = json.dumps({"model": "chat1", "input": "hola"}).encode()
        self._proxy("/v1/rerank", crudo)
        self.assertEqual(self.llamadas, ["chat1"])
        self.assertIsNone(self.self._json_respuesta)
        self.assertEqual(self.self._codigo, 200)
        self.assertEqual(self.cuentas, [("chat1", 1), ("chat1", -1)])
        self.assertEqual(self.fake_urlopen_llamadas[0].url, "http://127.0.0.1:8100/v1/rerank")

    def test_ident_desconocido_se_rechaza(self):
        crudo = json.dumps({"model": "fantasma", "input": "hola"}).encode()
        self._proxy("/v1/rerank", crudo)
        codigo, datos = self.self._json_respuesta
        self.assertEqual(codigo, 400)

    def test_ruta_fuera_de_la_lista_blanca_se_rechaza(self):
        crudo = json.dumps({"model": "asr1", "input": "hola"}).encode()
        self._proxy("/v1/audio/speech", crudo)
        codigo, datos = self.self._json_respuesta
        self.assertEqual(codigo, 403)
        self.assertIn("ruta no permitida", datos["error"]["message"])
        self.assertEqual(self.fake_urlopen_llamadas, [])

    def test_modelo_del_hub_de_mlx_audio_se_rechaza(self):
        # mlx-audio expone POST/DELETE /v1/models (carga un modelo del Hub): no está en la lista blanca.
        crudo = json.dumps({"model": "asr1", "input": "hola"}).encode()
        self._proxy("/v1/models", crudo)
        codigo, datos = self.self._json_respuesta
        self.assertEqual(codigo, 403)
        self.assertEqual(self.fake_urlopen_llamadas, [])

    def test_ruta_permitida_reenvia_al_servidor_dedicado(self):
        crudo = json.dumps({"model": "asr1", "input": "hola"}).encode()
        self._proxy("/v1/audio/transcriptions", crudo)
        self.assertIsNone(self.self._json_respuesta)
        self.assertEqual(self.self._codigo, 200)
        self.assertEqual(self.self.wfile.getvalue(), b"respuesta-de-prueba")
        pet = self.fake_urlopen_llamadas[0]
        self.assertEqual(pet.method, "POST")
        self.assertEqual(pet.url, "http://127.0.0.1:8822/v1/audio/transcriptions")

    def test_a_un_programa_ajeno_en_el_puerto_de_la_modalidad_no_le_llega_nada(self):
        self._proxy("/v1/audio/transcriptions", json.dumps({"model": "asr1", "input": "hola"}).encode(), suyo=False)
        self.assertIn("contesta otro programa", json.dumps(self.self._json_respuesta, ensure_ascii=False))
        self.assertEqual(self.fake_urlopen_llamadas, [])

    def test_ruta_permitida_con_consulta_conserva_la_consulta(self):
        crudo = json.dumps({"model": "asr1", "input": "hola"}).encode()
        self._proxy("/v1/audio/transcriptions?x=1", crudo)
        self.assertEqual(self.fake_urlopen_llamadas[0].url,
                         "http://127.0.0.1:8822/v1/audio/transcriptions?x=1")

    def test_modalidad_no_llama_a_asegurar_ni_toca_estado_del_chat(self):
        crudo = json.dumps({"model": "asr1", "input": "hola"}).encode()
        self._proxy("/v1/audio/transcriptions", crudo)
        self.assertEqual(self.llamadas, [])
        self.assertEqual(self.gestor.backend_modelo, "chat1")
        self.assertEqual(self.gestor.backend_externo, False)
        self.assertEqual(self.gestor.puerto_activo, 8100)

    def test_chat_vivo_sigue_intacto_tras_peticion_de_modalidad(self):
        # El chat está vivo (asegurar_backend responde «ya estaba»); una petición de modalidad
        # no debe desalojarlo ni mover puerto_activo, y el chat vuelve a responder igual.
        crudo_chat = json.dumps({"model": "chat1"}).encode()
        self._proxy("/v1/rerank", crudo_chat)
        self.assertEqual(self.llamadas, ["chat1"])
        crudo_mod = json.dumps({"model": "asr1", "input": "hola"}).encode()
        self._proxy("/v1/audio/transcriptions", crudo_mod)
        self.assertEqual(self.llamadas, ["chat1"])
        self.assertEqual(self.gestor.backend_modelo, "chat1")
        self.assertEqual(self.gestor.puerto_activo, 8100)
        self.assertEqual(len(self.fake_urlopen_llamadas), 2)
        self.assertEqual(self.fake_urlopen_llamadas[1].url,
                         "http://127.0.0.1:8822/v1/audio/transcriptions")
        crudo_chat2 = json.dumps({"model": "chat1"}).encode()
        self._proxy("/v1/rerank", crudo_chat2)
        self.assertEqual(self.llamadas, ["chat1", "chat1"])

    def test_health_falla_devuelve_503(self):
        crudo = json.dumps({"model": "asr1", "input": "hola"}).encode()
        self._proxy("/v1/audio/transcriptions", crudo, salud=False)
        codigo, datos = self.self._json_respuesta
        self.assertEqual(codigo, 503)
        self.assertIn("no responde", datos["error"]["message"])
        self.assertEqual(self.fake_urlopen_llamadas, [])

    def test_modalidad_sin_puerto_devuelve_503(self):
        crudo = json.dumps({"model": "chat1"}).encode()  # catalogo no tiene musica1 sin puerto
        self.CATALOGO["sinpuerto1"] = {"modalidad": "asr"}
        try:
            crudo = json.dumps({"model": "sinpuerto1"}).encode()
            self._proxy("/v1/audio/transcriptions", crudo)
            codigo, datos = self.self._json_respuesta
            self.assertEqual(codigo, 503)
            self.assertIn("no declara su puerto", datos["error"]["message"])
        finally:
            del self.CATALOGO["sinpuerto1"]

    def test_clonacion_sin_consentimiento_se_rechaza_antes_de_reenviar(self):
        ref = Path(tempfile.mkdtemp(prefix="proxy-ref-")) / "ref.wav"
        ref.write_text("")
        crudo = json.dumps({"model": "tts1", "ref_audio": str(ref), "input": "hola"}).encode()
        self._proxy("/v1/audio/speech", crudo)
        codigo, datos = self.self._json_respuesta
        self.assertEqual(codigo, 403)
        self.assertEqual(self.fake_urlopen_llamadas, [])

    def test_clonacion_con_consentimiento_y_ref_en_carpeta_reenvia(self):
        carpeta = tempfile.mkdtemp(prefix="proxy-carpeta-")
        ref = Path(carpeta) / "ref.wav"
        ref.write_text("")
        crudo = json.dumps({"model": "tts1", "ref_audio": str(ref), "input": "hola",
                            "consentimiento_confirmado": True}).encode()
        # La carpeta permitida llega de la config real (~/.config/...); en este test se fija a
        # la carpeta temporal para no tocar el estado real.
        real = modalidades.ref_audio_carpeta
        modalidades.ref_audio_carpeta = lambda ruta=None: carpeta
        try:
            self._proxy("/v1/audio/speech", crudo)
        finally:
            modalidades.ref_audio_carpeta = real
        self.assertEqual(self.self._codigo, 200)
        self.assertEqual(self.fake_urlopen_llamadas[0].url,
                         "http://127.0.0.1:8823/v1/audio/speech")

    def test_musica_get_con_parametro_de_archivo_se_rechaza(self):
        self._proxy("/v1/audio?model=musica1&path=/tmp/x", metodo="GET")
        codigo, datos = self.self._json_respuesta
        self.assertEqual(codigo, 403)
        self.assertIn("path", datos["error"]["message"])
        self.assertEqual(self.fake_urlopen_llamadas, [])

    def test_musica_get_con_ruta_en_consulta_se_rechaza(self):
        self._proxy("/v1/audio?model=musica1&ruta_salida=/tmp/x", metodo="GET")
        codigo, datos = self.self._json_respuesta
        self.assertEqual(codigo, 403)
        self.assertEqual(self.fake_urlopen_llamadas, [])

    def test_musica_get_sin_parametro_de_archivo_reenvia(self):
        self._proxy("/v1/audio?model=musica1&seed=5", metodo="GET")
        self.assertIsNone(self.self._json_respuesta)
        self.assertEqual(self.self._codigo, 200)
        self.assertEqual(self.fake_urlopen_llamadas[0].url,
                         "http://127.0.0.1:8824/v1/audio?model=musica1&seed=5")

    def test_musica_get_sin_params_reenvia(self):
        self._proxy("/v1/audio?model=musica1", metodo="GET")
        self.assertIsNone(self.self._json_respuesta)
        self.assertEqual(self.fake_urlopen_llamadas[0].url,
                         "http://127.0.0.1:8824/v1/audio?model=musica1")


class TestLiberarParaGateway(unittest.TestCase):
    """El gateway de liberación: exclusivo + Inkling activo → no carga."""

    def _liberar(self, ident, spec, hay_exclusivo=True, imagen=None):
        """`imagen` es un servicio de imagen encendido que está creando una; quien estorba, si no, no se puede apagar."""
        apagables = [SimpleNamespace(ident=imagen, de="servicio", gib=1, imagen=True, ocioso=lambda _plazo: False, apagar=self.fail)] if imagen else []
        ns = {
            "gestor": SimpleNamespace(refrescar_catalogo=lambda: None, catalogo={ident: spec}, kv=None),
            "wired_gib": lambda: 40.0,
            "memoria_estimada_gib": lambda i, s: (30.0, "estimado"),
            "motivo_no_cabe": lambda *a: None,
            "motivo_de_espera": lambda *a: None,
            "techos_de": lambda _spec: (85.3, 104.0),
            "_hay_exclusivo": lambda i, s, sin: hay_exclusivo and not sin,
            "_cancelar_prueba_de_motor": lambda: None,
            "_admitir_modalidad": lambda i, s: (False, "no cabe"),
            "_apagables": lambda *a: (apagables, ["inkling-2-mini"]),
            "INSTANCIA": "mcode",
            "Turno": lambda *_a, **_k: SimpleNamespace(queda=1, gastar=lambda _i: None),
            "MOTIVO_SIN_MEDIDA": "sin medida",
            "OCIOSO_PARA_CAMBIAR_S": 1,
            "Ocupado": str,
            "Collection": list,
            "Apagable": SimpleNamespace,
            "idioma": idioma,
            "time": time,
            "log": lambda *a: None,
        }
        return _exec("_liberar_para", ns)(ident, spec)

    def test_exclusivo_con_inkling_activo_no_carga(self):
        ident, spec = "hy4-flash", {"exclusivo": True, "compartido": {"puerto": 8810}}
        ok, motivo = self._liberar(ident, spec, hay_exclusivo=True)
        self.assertFalse(ok, motivo)
        self.assertIn("exclusivo", motivo)

    def test_exclusivo_sin_protegido_activo_pasa(self):
        ident, spec = "hy4-flash", {"exclusivo": True, "compartido": {"puerto": 8810}}
        ok, motivo = self._liberar(ident, spec, hay_exclusivo=False)
        self.assertTrue(ok, motivo)

    def test_modalidad_se_delega_en_admitir_modalidad(self):
        ident, spec = "asr1", {"modalidad": "asr", "compartido": {"puerto": 8822},
                               "pesos_gib": 1.0}
        ok, motivo = self._liberar(ident, spec)
        self.assertFalse(ok)
        self.assertIn("no cabe", motivo)

    def test_imagen_encendida_no_ociosa_no_carga(self):
        ident, spec = "hy4-flash", {"exclusivo": True, "compartido": {"puerto": 8810}}
        ok, motivo = self._liberar(ident, spec, hay_exclusivo=True, imagen="img1")
        self.assertFalse(ok, motivo)
        self.assertIn("«img1» está creando una imagen", motivo)


class TestServingModelo(unittest.TestCase):
    """El gateway de salida: motivo → 75 (la carga de exclusivos)."""

    def _servir(self, spec, catalogo=None, ok=False, motivo="exclusivo y protegido activo"):
        catalogo = catalogo if catalogo is not None else {"m": spec}
        gestor = SimpleNamespace(
            refrescar_catalogo=lambda: None,
            catalogo=catalogo,
            comando_backend=lambda ident, s, puerto: [],
        )

        def liberar(ident, s):
            return ok, motivo

        ns = {
            "gestor": gestor,
            "spec_con_motor": lambda s, m: s,
            "wired_gib": lambda: 40.0,
            "memoria_estimada_gib": lambda i, s: (30.0, "estimado"),
            "motivo_no_cabe": lambda *a: None,
            "_hay_exclusivo": lambda i, s: False,
            "preparar_orden_backend": lambda i, s, p: [],
            "_liberar_para": liberar,
            "anotar_rechazo": lambda *a: None,
            "MOTIVO_SIN_MEDIDA": "sin medida",
            "exec_backend": lambda *a: None,
            "time": time,
            "sys": sys,
        }
        return _exec("servir_modelo", ns)("m", 8822)

    def test_exclusivo_con_inkling_activo_sale_con_75(self):
        codigo = self._servir({"exclusivo": True, "motor": "mtplx", "contexto": 4096}, ok=False)
        self.assertEqual(codigo, 75)

    def test_modelo_desconocido_sale_con_2_no_con_75(self):
        codigo = self._servir({"motor": "mtplx"}, catalogo={"otro": {"motor": "mtplx"}})
        self.assertEqual(codigo, 2)


class TestHayExclusivo(unittest.TestCase):
    """El detector de exclusivos (la raíz del bloqueante 1)."""

    CATALOGO = {
        "hy4-flash": {"exclusivo": True, "compartido": {"puerto": 8810}},
        "qwen3.8-flash-next": {"exclusivo": True, "puerto": 8813, "servicio": "svc-q"},
        "chat-normal": {"motor": "mtplx", "puerto": 8816, "servicio": "svc-c"},
    }

    def _hay_exclusivo(self, catalogo, ident, estado_activo=True):
        def fake_urlopen(url, timeout=None):
            if estado_activo:
                return _RespuestaFalsa(200, "application/json", b"{}")
            raise OSError("caído")

        ns = {
            "gestor": SimpleNamespace(catalogo=catalogo),
            "urllib": SimpleNamespace(request=SimpleNamespace(urlopen=fake_urlopen)),
            "_servicios_imagen": lambda: [],
            "_imagen_encendida": lambda m: False,
            "_tarda": lambda error: isinstance(error, TimeoutError),
        }
        return _exec("_hay_exclusivo", ns)(ident, {"exclusivo": True})

    def test_exclusivo_con_servidor_activo_devuelve_true(self):
        self.assertTrue(self._hay_exclusivo(self.CATALOGO, "hy4-flash"))

    def test_exclusivo_con_servidor_inactivo_devuelve_false(self):
        self.assertFalse(self._hay_exclusivo(self.CATALOGO, "hy4-flash", estado_activo=False))

    def test_no_busca_en_si_mismo(self):
        # chat-normal y qwen3.8-flash-next activos (exclusivo): al pedir qwen3.8-flash-next no
        # cuenta con él mismo, pero sí con hy4-flash (activo, exclusivo).
        self.assertTrue(self._hay_exclusivo(self.CATALOGO, "qwen3.8-flash-next"))


if __name__ == "__main__":
    unittest.main()
