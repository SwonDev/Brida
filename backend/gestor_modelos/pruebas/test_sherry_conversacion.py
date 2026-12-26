"""SherryOmni en la conversación en vivo: arranque del servicio, registro y sesión. Sin MLX ni pesos: quien piensa y quien
habla son dobles. La parte de audio necesita numpy; sin él en este Python se usa el de un motor."""
# portabilidad: fixture sintético — rutas y contenidos de pesos inventados dentro del entorno aislado
from __future__ import annotations

import asyncio
import contextlib
import http.server
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from unittest import mock

from gestor_modelos import (bibliotecas, componentes, generar, haru_servicio, haru_servicio_ejecutor, humo_motores, lotes, motores,
                            procesos, rutas, sherry_conversacion, sherry_modelo, voz_eleccion, voz_servicio)
from gestor_modelos.pruebas import _parches_motores as parches_motores

try:
    import numpy as np
    from gestor_modelos import sherry_piezas as piezas, sherry_sesion as ss
except ImportError:
    np = ss = piezas = None


class ConServicio(unittest.TestCase):
    def setUp(self):
        self.assertTrue(rutas.aislado(), "esta prueba solo corre en el entorno aislado")
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="sherry-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.binario = os.path.join(self.raiz, "venv", "bin", "mlx_audio.tts.generate")
        os.makedirs(os.path.dirname(self.binario))
        for nombre in ("mlx_audio.tts.generate", "python"):
            open(os.path.join(os.path.dirname(self.binario), nombre), "w").close()
        self.oido = os.path.join(self.raiz, "asr")
        os.makedirs(self.oido)
        with open(os.path.join(self.oido, "model.safetensors"), "wb") as f:
            f.write(b"x" * 1000)
        self.dictado = {"modelo": "hf:org/asr@1"}
        self.papeles = []

        def pesos(ident, carpetas=(), papeles=None):
            self.papeles.append(papeles)
            return {p: self.oido if p == "dictado" else os.path.join(self.raiz, p) for p in papeles}
        for objetivo, nombre, valor in ((rutas, "GENERACIONES", os.path.join(self.raiz, "gen")),
                                        (motores, "binario", lambda ident: self.binario),
                                        (voz_eleccion, "elegir", lambda uso, **_: self.dictado),
                                        (voz_servicio, "_snapshot", lambda modelo: self.oido),
                                        (generar, "_pesos_motor", pesos)):
            parche = parches_motores.parchear(objetivo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def iniciar(self, memoria=lambda b: (True, ""), **cambios):
        vistos = {}

        def lanzar(python, conf, env):
            vistos.update(conf)
            return 999999
        with mock.patch("gestor_modelos.procesos.escucha", lambda p, espera=0.05: False):
            sal = haru_servicio.iniciar({"version_contrato": 1, "modelo": "sherry", **cambios}, lanzar=lanzar, memoria=memoria)
        self.addCleanup(haru_servicio.parar)
        return sal, vistos


class TestArranque(ConServicio):
    def test_arranca_sin_grabacion_con_el_dictado_de_la_persona(self):
        necesita = []
        sal, conf = self.iniciar(voz="clara", nombres=["ComfyUI"], memoria=lambda b: (necesita.append(b) or True, ""))
        self.assertEqual((sal["estado"], sal["modelo"]), ("activo", "valendra/sherryomni-1.0"), sal["error"])
        self.assertEqual((conf["conversador"], conf["voz"], conf["nombres"], conf["dictado"], conf["referencia"]),
                         ("sherry", "clara", ["ComfyUI"], self.oido, None))
        self.assertEqual(conf["cerrojo"], generar._cerrojo_motor("mlx-audio"))
        self.assertEqual(self.papeles, [("sherry-voz",)], "el dictado que ya tiene no se vuelve a pedir")
        self.assertGreater(necesita[0], sherry_conversacion.MEMORIA_VOZ_BYTES)

    def test_la_voz_no_es_de_nadie_y_aun_asi_hay_cosas_que_no_dice(self):
        _, conf = self.iniciar()
        self.assertEqual(conf["exclusiones"], generar.patrones_menores())

    def test_sin_dictado_usa_el_suyo_y_el_lote_lo_incluye(self):
        self.dictado = None
        _, conf = self.iniciar()
        self.assertEqual((self.papeles, conf["dictado"]), ([("sherry-voz", "dictado")], self.oido))
        self.assertEqual([p["repo"] for p in lotes.describir("sherry-voz")["necesarios"]],
                         ["valendra/sherryomni-1.0", "mlx-community/cohere-transcribe-2.0-8bit"])
        self.dictado = {"modelo": "hf:org/asr@1"}
        self.assertEqual([p["repo"] for p in lotes.describir("sherry-voz")["necesarios"]], ["valendra/sherryomni-1.0"])

    def test_rechaza_lo_que_no_es_suyo(self):
        for cambios in ({"voz": "otra"}, {"nombres": "ComfyUI"}, {"nombres": ["a\nb"]}, {"nombres": ["x"] * 61},
                        {"referencia": "/voz.wav"}, {"version_contrato": 2}):
            sal, conf = self.iniciar(**cambios)
            self.assertEqual((sal["estado"], (sal["error"] or {}).get("codigo"), conf), ("parado", "entrada", {}), cambios)

    def test_dos_chats_de_contexto_largo_no_impiden_hablar_y_si_falta_sitio_dice_cual_apagar(self):
        gib = 1024 ** 3
        estado = {"disponible_gib": 38.5, "bruto_gib": 38.5, "margen_gib": 8, "reserva_chats_gib": 20.7, "libre_gib": 9.8,
                  "prefill_largo": None, "chats": [{"id": "a", "nombre": "Glimmer", "ocupa_gib": 20.9, "crecimiento_gib": 19.5},
                                                   {"id": "b", "nombre": "Qwen4", "ocupa_gib": 36, "crecimiento_gib": 1.2}]}
        with mock.patch("gestor_modelos.memoria.disponible_para_generar", lambda: estado), \
                mock.patch("gestor_modelos.procesos.presion_memoria", return_value=1) as presion:
            self.assertFalse(generar.memoria_suficiente(int(10.1 * gib))[0], "una imagen sigue guardando toda la reserva")
            self.assertEqual(generar.memoria_para_hablar(int(10.1 * gib)), (True, ""))
            cabe, motivo = generar.memoria_para_hablar(25 * gib)
            self.assertEqual((cabe, "Apaga «Qwen4»" in motivo), (False, True), motivo)
            presion.return_value = 2
            self.assertFalse(generar.memoria_para_hablar(gib)[0], "con la memoria apurada no se arranca nada")

    def test_sin_memoria_o_sin_pesos_no_arranca(self):
        sal, conf = self.iniciar(memoria=lambda b: (False, "poca memoria"))
        self.assertEqual((sal["estado"], conf), ("aplazado", {}))
        with mock.patch.object(generar, "_pesos_motor", side_effect=RuntimeError("falta un peso")):
            sal, conf = self.iniciar()
        self.assertEqual((sal["estado"], sal["error"]["codigo"], conf), ("parado", "recurso", {}))


# Lo que `sherry_modelo.plantilla` cambia de la de Sherry, y nada más.
PLANTILLA = """            {%- elif audio and part.type in ['audio', 'audio_url', 'input_audio'] -%}
    {%- for tool in tools -%}
        {{- '\\n' -}}
    {%- endfor -%}
    {{- '</tools>' -}}
    {{- '<|im_start|>assistant\\n<think>' + ('</think>' if effort == 'off' else '') -}}
"""


class TestEntera(ConServicio):
    """SherryOmni oye y contesta ella: qué necesita, cuándo espera y qué pasa si algo falla."""

    def setUp(self):
        super().setUp()
        self.instalado, self.ram = True, 128
        self.hub, self.propias = os.path.join(self.raiz, "hub"), os.path.join(self.raiz, "motor")
        self.biblioteca = os.path.join(self.raiz, "herramientas")
        os.makedirs(self.biblioteca)
        open(os.path.join(self.biblioteca, "libmtmd.1.dylib"), "w").close()
        registro = {**motores.registro()}
        registro["llamacpp-sherry"] = {**registro["llamacpp-sherry"], "pesos": [
            {**b, "archivos": [{**a, "bytes": 5} for a in b["archivos"]]} for b in registro["llamacpp-sherry"]["pesos"]]}
        self.archivos = next(b for b in registro["llamacpp-sherry"]["pesos"] if b["papel"] == "sherry-qwen4")["archivos"]
        carpeta = motores.carpeta
        for objetivo, nombre, valor in (
                (motores, "registro", lambda: registro),
                (motores, "binario", lambda ident: self.binario if ident == "mlx-audio" or self.instalado else None),
                (motores, "carpeta", lambda ident: self.propias if ident == "llamacpp-sherry" else carpeta(ident)),
                (sherry_conversacion, "biblioteca", lambda: self.biblioteca),
                (bibliotecas, "hubs", lambda: [self.hub]), (procesos, "ram_total_gib", lambda: self.ram)):
            parche = parches_motores.parchear(objetivo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        os.makedirs(os.path.join(self.raiz, "sherry-oido"))
        with open(os.path.join(self.raiz, "sherry-oido", "chat_template.jinja"), "w", encoding="utf-8") as f:
            f.write(PLANTILLA)
        # Los dos archivos, cada uno en una revisión: así quedan en un Mac donde el repositorio se ha ido actualizando.
        for i, a in enumerate(self.archivos):
            ruta = os.path.join(self.hub, "models--ISTA-DASLab--Qwen4-35B-A3B-GSQ-RCO-GGUF", "snapshots", str(i), a["ruta"])
            os.makedirs(os.path.dirname(ruta))
            with open(ruta, "w") as f:
                f.write("x" * 5)

    def pide(self, **cambios):
        return self.iniciar(contesta="sherry", **cambios)

    def lanza(self, guion):
        """El ejecutor de las piezas, sustituido por un programa que escribe `guion` y espera a que lo dejen acabar."""
        falso = os.path.join(self.raiz, "piezas_falsas.sh")
        with open(falso, "w") as f:
            f.write("#!/bin/sh\ncat > pedido.json\n" + guion)
        os.chmod(falso, 0o755)
        with open(os.path.join(os.path.dirname(self.binario), "python"), "w") as f:
            f.write(f'#!/bin/sh\nexec /bin/sh "{falso}"\n')
        os.chmod(os.path.join(os.path.dirname(self.binario), "python"), 0o755)

    def espera(self, estado):
        for _ in range(200):
            sal, conf = self.pide()
            if estado(sal):
                return sal, conf
            time.sleep(0.05)
        self.fail(sal)

    def test_la_primera_vez_se_prepara_y_despues_arranca(self):
        carpeta = os.path.join(self.propias, "piezas")
        self.lanza("""echo '{"parte": 0.42}'
while [ ! -f sigue ]; do sleep 0.02; done
for n in ajuste.gguf oido.gguf Qwen4-00001-of-00002.gguf; do printf abc > $n; done
""")
        sal, conf = self.pide()
        self.assertEqual((sal["estado"], sal["aplazado"]["preparando"], conf), ("aplazado", 0, {}))
        sal, _ = self.espera(lambda s: s["aplazado"]["preparando"] == 0.42)
        self.assertIn("42", sal["aplazado"]["motivo"])
        with open(os.path.join(carpeta, "pedido.json"), encoding="utf-8") as f:
            pedido = json.load(f)
        self.assertEqual([a["sha256"] for a in pedido["qwen4"]], [a["sha256"] for a in self.archivos])
        with open(os.path.join(carpeta, "hecho.json"), "w", encoding="utf-8") as f:
            json.dump({"qwen4": [a["ruta"] for a in pedido["qwen4"]], "bytes": dict.fromkeys(
                ("ajuste.gguf", "oido.gguf", "Qwen4-00001-of-00002.gguf"), 3)}, f)
        open(os.path.join(carpeta, "sigue"), "w").close()
        necesita = []
        self.espera(lambda s: s["estado"] == "activo")
        haru_servicio.parar()
        sal, conf = self.pide(sistema="Habla de usted.", voz="alba", memoria=lambda b: (necesita.append(b) or True, ""))
        self.assertEqual((sal["estado"], conf["voz"], conf["sistema"], conf["biblioteca"]),
                         ("activo", "alba", "Habla de usted.", self.biblioteca))
        self.assertEqual(conf["ajuste"], os.path.join(carpeta, "ajuste.gguf"))
        self.assertNotIn("dictado", conf)
        self.assertEqual(necesita, [sherry_conversacion.MEMORIA_ENTERA_BYTES])

    def test_con_el_asistente_elige_sola_y_nunca_hace_esperar(self):
        dictado = self.iniciar()[1]
        self.assertNotIn("servidor", dictado)
        self.assertEqual(dictado["dictado"], self.oido, "mientras se crean sus piezas, se habla con el dictado")
        haru_servicio.parar()
        listo = {"python": self.binario, "modelo": sherry_conversacion.MODELO, "memoria_bytes": 34 << 30, "conf": {"servidor": "/s"}}
        with mock.patch.object(sherry_conversacion, "preparar_entera", lambda voz: {**listo, "conf": dict(listo["conf"])}):
            sal, conf = self.iniciar()
            suya = sal["modelo_asistente"]
            self.assertEqual((suya["id"], suya["contexto"], conf["servidor"]), ("sherryomni", sherry_modelo.CONTEXTO, "/s"))
            self.assertEqual(suya["url"], f"http://127.0.0.1:{conf['puerto_modelo']}/{conf['clave_modelo']}/v1")
            self.assertNotEqual(conf["puerto_modelo"], conf["puerto"])
            self.assertGreaterEqual(len(conf["clave_modelo"]), 40)
            self.assertEqual(conf["reposo_s"], haru_servicio.REPOSO_SHERRY_S)
            haru_servicio.parar()
            for cambios in ({"solo_voz": True}, {"memoria": lambda b: (b < 20 << 30, "")}):
                sal, conf = self.iniciar(**cambios)
                self.assertNotIn("modelo_asistente", sal)
                self.assertEqual((sal["estado"], conf["dictado"]), ("activo", self.oido), cambios)
                haru_servicio.parar()

    def test_si_se_esta_preparando_y_no_hay_dictado_no_dice_que_falta_algo(self):
        def preparandose(_voz):
            raise sherry_conversacion.EnPreparacion(0.42)
        with mock.patch.object(sherry_conversacion, "preparar_entera", preparandose), \
                parches_motores.parchear(generar, "_pesos_motor", mock.Mock(side_effect=RuntimeError("falta el dictado"))):
            sal, _ = self.iniciar()
            self.assertEqual((sal["estado"], sal["aplazado"]["preparando"], sal["error"]), ("aplazado", 0.42, None))
            self.assertEqual(self.iniciar(solo_voz=True)[0]["error"]["codigo"], "recurso")

    def test_si_falla_dice_por_que_y_se_puede_repetir(self):
        self.lanza("""echo '{"error": "red", "detalle": "URLError"}'\n""")
        self.pide()
        sal, _ = self.espera(lambda s: s["error"])
        self.assertEqual(sal["error"]["codigo"], "preparacion")
        self.assertIn("Hugging Face", sal["error"]["mensaje"])
        self.assertEqual(self.pide()[0]["estado"], "aplazado", "vuelve a intentarlo")

    def test_lo_que_falta_se_dice_y_no_arranca_nada(self):
        self.ram = 32
        self.assertEqual(self.pide()[0]["error"]["codigo"], "memoria")
        self.ram, self.instalado = 128, False
        self.assertEqual(self.pide()[0]["error"]["codigo"], "motor")
        self.instalado = True
        shutil.rmtree(self.hub)
        self.assertEqual(self.pide()[0]["error"]["codigo"], "recurso")

    def test_cada_forma_de_hablar_admite_lo_suyo(self):
        for cambios in ({"contesta": "sherry", "nombres": ["x"]}, {"sistema": "Sé breve."}, {"contesta": "otro"}, {"contesta": ["sherry"]},
                        {"contesta": "sherry", "sistema": "x" * 2001}):
            sal, conf = self.iniciar(**cambios)
            self.assertEqual(((sal["error"] or {}).get("codigo"), conf), ("entrada", {}), cambios)

    def test_el_lote_reutiliza_el_qwen4_y_pide_el_motor_que_falta(self):
        pedidos = []

        def planificar(entrada):
            pedidos.append(entrada)
            return {"estado": "listo", "plan_id": f"p{len(pedidos)}", "huella": "h", "destino": {"bytes_necesarios": 5}}
        with parches_motores.parchear(motores, "instalado", lambda ident: ident == "mlx-audio"):
            r = componentes.componentes({"version_contrato": 1, "lote": "sherry-entera"}, planificar=planificar)
        self.assertEqual((r["estado"], r["motor_falta"]), ("preparado", "llamacpp-sherry"), r["error"])
        # La voz es un modelo del catálogo; el oído sale del mismo repositorio y hay que decir de qué motor es.
        self.assertEqual(pedidos, [{"origen": "hf", "repo": sherry_conversacion.MODELO},
                                   {"origen": "hf", "repo": sherry_conversacion.MODELO, "para_motor": "llamacpp-sherry"}])
        shutil.rmtree(self.hub)
        with parches_motores.parchear(motores, "instalado", lambda ident: True):
            r = componentes.componentes({"version_contrato": 1, "lote": "sherry-entera"}, planificar=planificar)
        self.assertNotIn("motor_falta", r)
        self.assertIn("ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF", [p["repo"] for p in r["planes"]])


class TestMotorDelOido(unittest.TestCase):
    """La prueba con que se activa el motor: arranca con la biblioteca de Brida o no vale."""

    def prueba(self, dicho, codigo=0, biblioteca=True):
        carpeta = tempfile.mkdtemp(prefix="sherry-motor-")
        self.addCleanup(shutil.rmtree, carpeta, True)
        propia = os.path.join(carpeta, "libmtmd.1.dylib")
        if biblioteca:
            open(propia, "w").close()
        binario = os.path.join(carpeta, "llama-server")
        with open(binario, "w") as f:
            f.write(f"#!/bin/sh\necho '{dicho.format(propia=propia)}'\n"
                    f"echo '--mmproj --lora --override-kv --spec-type --chat-template-file --offline'\nexit {codigo}\n")
        os.chmod(binario, 0o755)
        with mock.patch.object(sherry_conversacion, "biblioteca", lambda: carpeta):
            return humo_motores.SIN_MODELO["llamacpp-sherry"](binario, carpeta)[0]

    def test_exige_la_version_exacta_y_la_biblioteca_cargada(self):
        self.assertEqual(self.prueba("version: 1.2.0-dev (build 13712, commit 0376b39f9) {propia}"), "ok")
        self.assertEqual(self.prueba("version: 1.2.0-dev (build 13713, commit 0376b39f9) {propia}"), "fallo")
        self.assertEqual(self.prueba("version: 1.2.0-dev (build 13712, commit 0376b39f9)"), "fallo", "cargó la suya")
        self.assertEqual(self.prueba("dyld: Symbol not found", codigo=134), "fallo")
        self.assertEqual(self.prueba("build 13712, {propia}", biblioteca=False), "fallo")

    def test_su_version_se_instala_aunque_se_publique_como_previa(self):
        huella = motores.registro()["llamacpp-sherry"]["origen"]["sha256"]

        def release(url):
            self.assertTrue(url.endswith("/releases/tags/b13712"), url)
            return {"tag_name": "b13712", "prerelease": True, "draft": False, "assets": [
                {"name": "llama-b13712-bin-macos-arm64.tar.gz", "size": 1, "digest": "sha256:" + huella, "browser_download_url": "u"}]}
        with parches_motores.parchear(motores, "_get_json", release):
            self.assertEqual(motores.ultima_version("llamacpp-sherry")["version"], "b13712")
            otro = {**motores.registro()}
            otro["llamacpp-sherry"] = {k: v for k, v in otro["llamacpp-sherry"].items() if k != "versionado"}
            with parches_motores.parchear(motores, "registro", lambda: otro), self.assertRaisesRegex(motores.SinMotor, "pre-release"):
                motores.ultima_version("llamacpp-sherry")
            huella = "b" * 64                              # la misma versión, publicada otra vez con otro contenido
            with self.assertRaisesRegex(motores.SinMotor, "no es la que fija el registro"):
                motores.ultima_version("llamacpp-sherry")

    def test_la_biblioteca_y_el_motor_salen_del_mismo_codigo(self):
        motor = motores.registro()["llamacpp-sherry"]
        version = motor["biblioteca"]["version"]
        self.assertEqual((motor["origen"]["version_fijada"], motor["origen"]["canal"]), (version, "congelada"))
        self.assertRegex(f"llama-{version}-bin-macos-arm64.tar.gz", motor["origen"]["asset"])
        self.assertTrue(motor["binario"].startswith(f"llama-{version}/"))
        self.assertNotIn("llamacpp-sherry", [i for i, _, _ in motores.candidatos("gguf", "chat")], "nunca sirve chat")
        for bloque in motor["pesos"]:
            self.assertIs(bloque["catalogo_modelo"], True, "instalar el motor no descarga 66 GB")


class TestModeloHablado(unittest.TestCase):
    """Lo que omp pide y lo que lee el modelo: el audio en su sitio, sin releer nada y sin que entre nadie más."""

    AUDIO = [{"type": "input_audio", "input_audio": {"data": "QUJD", "format": "wav"}}]
    NUCLEO = [{"type": "function", "function": {"name": "mcp__brida_estado"}}]
    AREA = [{"type": "function", "function": {"name": "mcp__brida_disco_ver"}}]

    def setUp(self):
        prueba = self

        class Motor(http.server.BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                cuerpo = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                prueba.pedidos.append((self.headers["Authorization"], cuerpo))
                self.send_response(200)
                self.end_headers()
                for d in prueba.contesta:
                    self.wfile.write(b"data: " + json.dumps({"choices": [{"delta": d}]}).encode() + b"\n\n")
                self.wfile.write(b"data: [DONE]\n\n")
        self.pedidos, self.contesta = [], [{"reasoning_content": "Transcripción"}, {"content": "Son las "}, {"content": "tres."}]
        motor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Motor)
        threading.Thread(target=motor.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (motor.shutdown(), motor.server_close()))
        self.modelo = sherry_modelo.ModeloHablado(f"http://127.0.0.1:{motor.server_address[1]}", "clave-del-motor", "camino-secreto")
        self.addCleanup(self.modelo.cerrar)

    def pide(self, mensajes, herramientas, ruta="/chat/completions", direccion=None, **cabeceras):
        r = urllib.request.Request((direccion or self.modelo.direccion) + ruta, json.dumps(
            {"messages": mensajes, "tools": herramientas, "reasoning_effort": "none"}).encode(), {"Content-Type": "application/json", **cabeceras})
        with urllib.request.urlopen(r, timeout=10) as respuesta:
            respuesta.read()
        return self.pedidos[-1][1]

    def test_pone_el_audio_y_la_cita_donde_estaba_la_transcripcion(self):
        self.modelo.recuerda("¿Qué hora es?", self.AUDIO)
        d = self.pide([{"role": "system", "content": "S"}, {"role": "user", "content": [
            {"type": "text", "text": "<system-reminder>hoy</system-reminder>"}, {"type": "text", "text": "¿Qué hora es?"}]}], self.NUCLEO)
        self.assertEqual(d["messages"][1]["content"], [{"type": "text", "text": "<system-reminder>hoy</system-reminder>\n"}, *self.AUDIO])
        self.assertEqual((d["chat_template_kwargs"], d["reasoning_effort"]), ({"aparte": [], "dicho": "¿Qué hora es?"}, "low"))
        self.assertEqual(self.pedidos[-1][0], "Bearer clave-del-motor")

    def test_cita_el_turno_siguiente_sobre_lo_ya_leido(self):
        self.modelo.recuerda("¿Qué hora es?", self.AUDIO)
        suelto = [{"role": "system", "content": "x"}]
        self.assertEqual(self.modelo.para_citar({"role": "user"}, suelto), {"messages": suelto, "id_slot": 1}, "aún no hay conversación")
        d = self.pide([{"role": "system", "content": "S"}, {"role": "user", "content": "¿Qué hora es?"}], self.NUCLEO)
        for _ in range(100):                               # omp ya tiene la respuesta; se apunta justo después
            cita = self.modelo.para_citar({"role": "user", "content": self.AUDIO}, suelto)
            if len(cita["messages"]) == 4:
                break
            time.sleep(0.02)
        self.assertEqual(cita["messages"], [*d["messages"], {"role": "assistant", "content": "Son las tres.",
                                                              "reasoning_content": "Transcripción"}, {"role": "user", "content": self.AUDIO}])
        self.assertEqual((cita["tools"], cita["id_slot"]), (self.NUCLEO, 0))

    def test_las_herramientas_de_un_area_no_cambian_lo_ya_leido(self):
        inicio = [{"role": "system", "content": "S"}, {"role": "user", "content": "¿Cuánto disco queda?"}]
        self.pide(inicio, self.NUCLEO)
        abre = [*inicio, {"role": "assistant", "content": "", "tool_calls": [{"id": "a1"}]}, {"role": "tool", "tool_call_id": "a1", "content": "abierta"}]
        d = self.pide(abre, self.AREA + self.NUCLEO)
        self.assertEqual(d["messages"][:3], abre[:3])
        self.assertIn('"mcp__brida_disco_ver"', d["messages"][3]["content"])
        self.assertEqual(d["chat_template_kwargs"], {"aparte": ["mcp__brida_disco_ver"], "directo": True})
        self.assertEqual(len(d["tools"]), 2, "las puede llamar")
        otra = self.pide([*abre, {"role": "assistant", "content": "Queda la mitad."}, {"role": "user", "content": "Gracias"}], self.AREA + self.NUCLEO)
        self.assertEqual(otra["messages"][:4], d["messages"], "la vez siguiente se lee igual")

    def test_una_charla_larga_no_se_relee_en_cada_turno(self):
        # Cada petición tiene que empezar por la anterior tal cual, aunque se repita una frase. Solo al olvidar audio se relee una vez.
        mensajes, antes, releidas = [{"role": "system", "content": "S"}], [], 0
        for n in range(sherry_modelo.TURNOS + 20):
            dicho = "Gracias." if n % 5 == 4 else f"Pregunta {n}"
            self.modelo.recuerda(dicho, [{"type": "input_audio", "input_audio": {"data": f"{n}", "format": "wav"}}])
            mensajes.append({"role": "user", "content": dicho})
            leido = self.pide(mensajes, self.NUCLEO)["messages"]
            releidas += leido[:len(antes)] != antes
            antes = leido
            mensajes.append({"role": "assistant", "content": f"Respuesta {n}"})
        self.assertLessEqual(releidas, 1)

    def test_tras_consultar_algo_no_pierde_de_vista_lo_pedido(self):
        self.modelo.recuerda("Borra Cuento", self.AUDIO)
        consulta = [{"role": "user", "content": "Borra Cuento"}, {"role": "assistant", "content": "", "tool_calls": [{"id": "a1"}]},
                    {"role": "tool", "tool_call_id": "a1", "content": "Cuento, creado ayer"}]
        self.pide(consulta[:1], self.NUCLEO)
        leido = self.pide(consulta, self.NUCLEO)["messages"][2]["content"]
        self.assertTrue(leido.startswith("Cuento, creado ayer\n") and "«Borra Cuento»" in leido, leido)
        escrito = self.pide([{"role": "user", "content": "Lista"}, *consulta[1:]], self.NUCLEO)["messages"][2]["content"]
        self.assertEqual(escrito, "Cuento, creado ayer", "lo escrito a mano se queda como está")

    def test_a_quien_interrumpe_se_le_dice_que_lo_anterior_queda_cancelado(self):
        self.modelo.recuerda("Es vera", self.AUDIO, interrumpe=True)
        d = self.pide([{"role": "user", "content": "Es vera"}], self.NUCLEO)
        self.assertEqual(d["messages"][0]["content"], [*self.AUDIO, {"type": "text", "text": sherry_modelo.INTERRUMPE}])

    def test_mientras_alguien_habla_no_empieza_a_hacer_nada(self):
        """«Apaga Haru… no, espera»: la llamada no sale hasta saber qué se ha dicho."""
        llama = {"tool_calls": [{"index": 0, "id": "a1", "function": {"name": "apagar", "arguments": "{}"}}]}
        self.contesta = [{"content": "Voy. "}, llama]
        sesion = mock.Mock(numero=1, hablan=True, cerrada=False)
        self.modelo.atiende(sesion)
        for caso, turno, cierra, llega in (("era un ruido", 1, False, True), ("ha pedido otra cosa", 2, False, False),
                                           ("ha pulsado Terminar", 1, True, False)):
            sesion.numero, sesion.hablan, leido = 1, True, []

            def omp(leido=leido):
                r = urllib.request.Request(self.modelo.direccion + "/chat/completions", json.dumps(
                    {"messages": [{"role": "user", "content": "Apaga Haru"}], "tools": self.NUCLEO}).encode())
                with contextlib.suppress(OSError), urllib.request.urlopen(r, timeout=10) as respuesta:
                    for linea in respuesta:
                        leido.append(linea)
            with self.subTest(caso=caso), mock.patch.object(sherry_modelo, "ESPERA_CORTE_S", 0.2):
                hilo = threading.Thread(target=omp)
                hilo.start()
                time.sleep(0.4)
                self.assertNotIn(b"tool_calls", b"".join(leido), "sale mientras alguien habla")
                sesion.cerrada, sesion.numero, sesion.hablan = cierra, turno, False
                hilo.join(5)
                self.assertEqual(b"tool_calls" in b"".join(leido), llega)

    def test_solo_entra_quien_trae_la_clave_y_por_su_puerta(self):
        base = self.modelo.direccion
        for direccion, ruta, cabeceras in ((base.replace("camino-secreto", "otro"), "/chat/completions", {}), (base, "/slots", {}),
                                           (base, "/chat/completions", {"Host": "sitio.example"})):
            with self.assertRaises(urllib.error.HTTPError) as e:
                self.pide([], [], ruta, direccion, **cabeceras)
            self.assertEqual(e.exception.code, 404)
            e.exception.close()
        self.assertEqual(self.pedidos, [])

    def test_otra_plantilla_no_se_retoca_a_ciegas(self):
        self.assertIn("aparte", sherry_modelo.plantilla(PLANTILLA))
        with self.assertRaises(RuntimeError):
            sherry_modelo.plantilla("{{ messages }}")


class TestServidorLigado(unittest.TestCase):
    """Un servidor de 27 GB no se queda encendido cuando muere quien lo pidió, muera como muera."""

    def setUp(self):
        self.carpeta = tempfile.mkdtemp(prefix="sherry-ligado-")
        self.addCleanup(shutil.rmtree, self.carpeta, True)
        self.cerrojo = os.path.join(self.carpeta, "servidor.lock")
        self.programa = [os.path.realpath(sys.executable), "-I", "-S", "-c", "import time; time.sleep(120)"]
        self.guion = os.path.join(os.path.dirname(os.path.abspath(sherry_conversacion.__file__)), "servidor_ligado.py")

    def padre(self, final: str) -> tuple[subprocess.Popen, int, int]:
        """Un proceso que pide el servidor como hace el servicio, y acaba con `final`. Devuelve también el vigilante y el servidor."""
        p = subprocess.Popen([sys.executable, "-c", f"""
import os, signal, subprocess, sys, time
v = subprocess.Popen([sys.executable, "-I", "-B", {self.guion!r}, {self.cerrojo!r}, *{self.programa!r}], stdin=subprocess.PIPE)
while not (os.path.exists({self.cerrojo!r}) and open({self.cerrojo!r}).read().strip()): time.sleep(0.02)
print(v.pid, open({self.cerrojo!r}).read().strip(), flush=True)
sys.stdin.readline()
{final}
"""], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        vigilante, servidor = map(int, p.stdout.readline().split())
        self.addCleanup(lambda: [self.mata(x) for x in (p.pid, vigilante, servidor)])
        self.addCleanup(lambda: (p.kill(), p.wait(), p.stdin.close(), p.stdout.close()))
        return p, vigilante, servidor

    @staticmethod
    def mata(pid):
        with contextlib.suppress(OSError):
            os.kill(pid, 9)

    def muere(self, pid, plazo=8):
        limite = time.monotonic() + plazo
        while time.monotonic() < limite:
            if not procesos.vivo(pid) or procesos.es_zombi(pid):
                return True
            time.sleep(0.05)
        return False

    def acaba(self, p):
        p.stdin.write("\n")
        p.stdin.flush()
        p.wait(20)

    def test_muere_con_quien_lo_pidio(self):
        for final in ("os._exit(0)", "os.kill(os.getpid(), signal.SIGKILL)", "raise SystemExit", "os.kill(os.getpid(), signal.SIGTERM)"):
            with contextlib.suppress(FileNotFoundError):    # dice el servidor anterior hasta que arranca el nuevo
                os.unlink(self.cerrojo)
            p, vigilante, servidor = self.padre(final)
            self.assertTrue(procesos.vivo(servidor))
            self.acaba(p)
            self.assertTrue(self.muere(servidor), f"queda un servidor tras {final}")
            self.assertTrue(self.muere(vigilante), final)

    def test_no_arranca_un_segundo(self):
        p, _, servidor = self.padre("os._exit(0)")
        r = subprocess.run([sys.executable, "-I", "-B", self.guion, self.cerrojo, *self.programa], stdin=subprocess.PIPE, timeout=20)
        self.assertEqual(r.returncode, 75)
        self.assertTrue(procesos.vivo(servidor), "el que se usa sigue")
        self.acaba(p)

    def test_recoge_al_que_dejo_un_vigilante_muerto(self):
        _, vigilante, servidor = self.padre("os._exit(0)")
        os.kill(vigilante, 9)
        self.assertTrue(self.muere(vigilante))
        self.assertTrue(procesos.vivo(servidor), "sin vigilante, sigue encendido")
        _, _, nuevo = self.padre_tras(servidor)
        self.assertTrue(self.muere(servidor), "el siguiente arranque lo para")
        self.assertTrue(procesos.vivo(nuevo))

    @unittest.skipIf(ss is None, "sin numpy en este Python")
    def test_si_matan_al_vigilante_el_servicio_para_el_servidor_y_acaba(self):
        """El servidor de mentira contesta como llama-server, y el servicio es otro proceso que conversa y no sabe nada."""
        servidor = os.path.join(self.carpeta, "llama-server")
        with open(servidor, "w", encoding="utf-8") as f:
            f.write(f"""#!{os.path.realpath(sys.executable)} -IS
import http.server, sys
class M(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self): self.send_response(200); self.end_headers()
http.server.HTTPServer(("127.0.0.1", int(sys.argv[sys.argv.index("--port") + 1])), M).serve_forever()
""")
        os.chmod(servidor, 0o755)
        # `ps` nombra un guion por su intérprete, y al huérfano se le reconoce por su programa.
        conf = {"cerrojo_servidor": self.cerrojo, "biblioteca": self.carpeta, "servidor": os.path.realpath(sys.executable),
                **{c: c for c in ("qwen4", "oido", "ajuste", "plantilla")}}
        puerto = voz_servicio._puerto()
        for matan in ("el vigilante", "el servidor"):
            p = subprocess.Popen([sys.executable, "-B", "-c", f"""
import os, sys, time
from gestor_modelos import sherry_sesion as ss
ss.orden_servidor = lambda conf, puerto: [{conf["servidor"]!r}, "-IS", {servidor!r}, "--port", str(puerto)]
with ss.servidor({conf!r}, "k", {puerto}):
    print(os.popen(f"pgrep -P {{os.getpid()}}").read().split()[0], open({self.cerrojo!r}).read(), flush=True)
    time.sleep(60)
"""], stdout=subprocess.PIPE, text=True, cwd=os.path.dirname(os.path.dirname(self.guion)))
            vigilante, hijo = map(int, p.stdout.readline().split())
            self.addCleanup(lambda p=p, v=vigilante, h=hijo: (self.mata(v), self.mata(h), p.kill(), p.wait(), p.stdout.close()))
            os.kill(vigilante if matan == "el vigilante" else hijo, 9)
            self.assertTrue(self.muere(hijo), f"queda el servidor: matan {matan}")
            self.assertEqual(p.wait(20), -signal.SIGTERM, matan)

    def padre_tras(self, anterior):
        """Espera a que el cerrojo apunte a otro servidor."""
        p = subprocess.Popen([sys.executable, "-I", "-B", self.guion, self.cerrojo, *self.programa], stdin=subprocess.PIPE)
        self.addCleanup(lambda: (p.stdin.close(), p.wait(20)))
        for _ in range(400):
            with open(self.cerrojo, encoding="ascii") as f:
                if (t := f.read().strip()) and int(t) != anterior:
                    return p, p.pid, int(t)
            time.sleep(0.05)
        self.fail("no ha arrancado otro")


@unittest.skipIf(np is None, "este Python no tiene numpy")
class TestPiezas(unittest.TestCase):
    def test_el_ajuste_reproduce_la_diferencia_y_detecta_lo_que_no_cabe(self):
        azar = np.random.default_rng(0)
        original = azar.standard_normal((96, 64)).astype(np.float32)
        suma = (azar.standard_normal((96, 32)) @ azar.standard_normal((32, 64))).astype(np.float32) * 0.01
        a, b, resto = piezas.par(original + suma, original)
        self.assertLess(np.abs(b @ a - suma).max(), 1e-4)
        self.assertLess(resto, piezas.RESTO_MAXIMO)
        entera = azar.standard_normal((96, 64)).astype(np.float32) * 0.01
        self.assertGreater(piezas.par(original + entera, original)[2], piezas.RESTO_MAXIMO)

    def test_lo_que_se_escribe_se_lee_igual(self):
        carpeta = tempfile.mkdtemp(prefix="sherry-gguf-")
        self.addCleanup(shutil.rmtree, carpeta, True)
        ruta, x = os.path.join(carpeta, "a.gguf"), np.random.default_rng(1).standard_normal((8, 64)).astype(np.float32)
        g = piezas.Gguf("qwen4exp")
        g.meta += [("general.name", "Oído"), ("n", 7), ("si", True)]
        g.pon("uno", np.ones((3, 5), np.float32))
        g.pon("dos", x, piezas.Q8)
        g.guarda(ruta)
        leido = piezas.LectorGguf(ruta)
        self.assertEqual((leido.meta["general.name"], leido.meta["n"], leido.meta["si"]), ("Oído", 7, True))
        self.assertEqual(leido.tensores["uno"][0], (5, 3))
        self.assertLess(np.abs(leido.filas("dos", 2, 3) - x[2:5]).max(), np.abs(x).max() / 127)


class TestRegistro(unittest.TestCase):
    def test_los_modelos_estan_fijados_con_licencia_y_descripcion(self):
        motor = motores.registro()["mlx-audio"]
        bloques = {b["papel"]: b for b in motor["pesos"] if b.get("papel") in ("sherry-voz", "dictado")}
        self.assertEqual(bloques["sherry-voz"]["repo"], sherry_conversacion.MODELO)
        for bloque in bloques.values():
            self.assertRegex(bloque["commit"], r"^[0-9a-f]{40}$")
            self.assertTrue(bloque["licencia"] and bloque["licencia_url"].startswith("https://huggingface.co/"))
            self.assertIs(bloque["catalogo_modelo"], True, "se eligen: instalar el motor no los descarga")
            for archivo in bloque["archivos"]:
                self.assertNotEqual(bool(archivo.get("sha256")), bool(archivo.get("git_oid")), archivo["ruta"])
        ficha = next(f for f in motor["modelos_conocidos"] if f["repo"] == sherry_conversacion.MODELO)
        self.assertEqual((ficha["revision"], set(ficha["descripcion"])), (bloques["sherry-voz"]["commit"], {"es", "en", "zh"}))


SEGUNDO = 24000


class VozFalsa:
    """Una voz que tarda poco: por cada palabra, 0,2 s de tono, y al principio un chasquido y silencio."""

    @staticmethod
    def ids(texto):
        return texto.split()

    def audio(self, palabras, voz="", semilla=None):
        yield np.concatenate([np.full(480, 0.9, np.float32), np.zeros(SEGUNDO // 2, np.float32)])
        for _ in palabras:
            yield np.full(SEGUNDO // 5, 0.3, np.float32)


class CerebroFalso:
    """Contesta lo que diga el guion, y guarda lo que se le preguntó."""

    def __init__(self, *guion):
        self.guion, self.preguntas = list(guion), []

    def escribe(self, mensajes, respuesta):
        self.preguntas.append(mensajes)
        dicho, texto = self.guion.pop(0)
        respuesta.dicho, respuesta.vacia = dicho, not dicho
        if dicho and not respuesta.cancelada:
            respuesta.texto = texto
            respuesta.palabras.suma(texto)
        respuesta.escrita = True
        respuesta.palabras.fin()


class ConAudio(unittest.TestCase):
    def pasa(self, sesion, segundos, voz=False):
        """Mete audio del micrófono a trozos de una trama y devuelve lo que sale."""
        tramas = []
        for _ in range(round(segundos * SEGUNDO / ss.MUESTRAS_TRAMA)):
            t = np.arange(ss.MUESTRAS_TRAMA) / SEGUNDO
            sesion.feed((0.2 * np.sin(2 * np.pi * 200 * t) if voz else np.zeros(ss.MUESTRAS_TRAMA)).astype(np.float32))
            time.sleep(0.02)                               # los hilos de pensar y hablar corren de verdad
            while sesion.frames_ready:
                tramas.append(sesion.step())
        return tramas

    @staticmethod
    def segundos_de_voz(tramas):
        return round(sum(float(np.count_nonzero(np.abs(t.audio) > 0.1)) for t in tramas) / SEGUNDO, 1)


@unittest.skipIf(np is None, "este Python no tiene numpy")
class TestSesion(ConAudio):
    def sesion(self, cerebro):
        sesion = ss.SesionHablada(cerebro, ss.Altavoz(VozFalsa), sistema="Sé breve.")
        self.addCleanup(sesion.close)
        return sesion

    def test_contesta_cuando_la_persona_calla_y_recuerda_la_charla(self):
        cerebro = CerebroFalso(("¿Qué hora es?", "Son las tres. "), ("¿Y mañana?", "Igual. "))
        s = self.sesion(cerebro)
        self.assertEqual(self.segundos_de_voz(self.pasa(s, 1.0, voz=True)), 0, "no pisa a quien habla")
        tramas = self.pasa(s, 2.0)
        self.assertEqual([t.oido for t in tramas if t.oido], ["¿Qué hora es?"])
        self.assertEqual("".join(t.text for t in tramas), "Son las tres. ")
        self.assertEqual(self.segundos_de_voz(tramas), 0.6)
        self.pasa(s, 0.7, voz=True), self.pasa(s, 1.5)
        sistema, pregunta, respuesta, otra = cerebro.preguntas[-1]
        self.assertEqual((sistema["role"], pregunta["content"][0]["type"], respuesta["content"], otra["role"]),
                         ("system", "input_audio", "Son las tres.", "user"))
        self.assertIn("«¿Qué hora es?»", respuesta["reasoning_content"], "la misma cita: la caché sigue valiendo")

    def test_la_espera_no_incluye_el_silencio_con_que_empieza_la_voz(self):
        trozos = [np.full(480, 0.9, np.float32), np.zeros(9600, np.float32), np.full(4800, 0.3, np.float32)]
        sal = np.concatenate(list(ss.desde_la_voz(iter(trozos))))
        self.assertEqual(len(sal), 4800 + ss.ENTRADA, "se van el chasquido y el silencio, y queda una entrada suave")
        self.assertEqual(list(ss.desde_la_voz(iter([np.zeros(9600, np.float32)]))), [])

    def test_una_pausa_a_media_frase_no_es_el_final(self):
        cerebro = CerebroFalso(("Quiero", "No. "), ("Quiero un café", "Marchando. "))
        s = self.sesion(cerebro)
        self.pasa(s, 0.8, voz=True), self.pasa(s, 0.27)
        self.assertEqual(len(cerebro.preguntas), 1, "se adelanta a preparar la respuesta")
        antes = self.pasa(s, 0.8, voz=True)
        despues = self.pasa(s, 1.5)
        self.assertEqual([t.oido for t in antes + despues if t.oido], ["Quiero un café"])
        self.assertEqual("".join(t.text for t in antes + despues), "Marchando. ")

    def test_a_quien_se_para_en_mitad_de_una_frase_se_le_espera(self):
        cerebro = CerebroFalso(("Apaga el modelo de", "¿De qué? "), ("Apaga el modelo de imagen", "Hecho. "))
        s = self.sesion(cerebro)
        self.pasa(s, 0.8, voz=True)
        pausa = self.pasa(s, 0.9)                          # más del doble de lo que cierra un turno
        self.assertEqual([t.oido for t in pausa if t.oido], [])
        sal = [*self.pasa(s, 0.5, voz=True), *self.pasa(s, 1.2)]
        self.assertEqual([t.oido for t in sal if t.oido], ["Apaga el modelo de imagen"])
        # Si no sigue, se le contesta igual.
        s = self.sesion(CerebroFalso(("Y luego", "Dime. "), ("Apaga el", "¿Cuál? ")))
        self.pasa(s, 0.8, voz=True)
        self.assertEqual([t.oido for t in self.pasa(s, 0.7) if t.oido], ["Y luego"], "acaba en una palabra que cierra")
        self.pasa(s, 1.0), self.pasa(s, 0.8, voz=True)
        self.assertEqual([t.oido for t in self.pasa(s, 2.0) if t.oido], ["Apaga el"])

    def test_solo_espera_mas_si_la_frase_pide_otra_palabra(self):
        for dicho in ("Apaga el modelo de", "Borra Haru y", "Quiero un, eh,", "Descarga…", "Turn off the", "打开它然后"):
            self.assertTrue(ss.a_medias(dicho), dicho)
        for dicho in ("Apaga Haru", "Sí", "si", "No", "¿Qué es?", "enciende la API unificada", "Turn it off", "好的", "Mándaselo a él.", ""):
            self.assertFalse(ss.a_medias(dicho), dicho)

    def test_al_interrumpir_calla_y_solo_recuerda_lo_que_sono(self):
        largo = " ".join(f"palabra{i}" for i in range(40)) + " "
        s = self.sesion(CerebroFalso(("Cuéntame algo", largo), ("Para", "Vale. ")))
        self.pasa(s, 0.7, voz=True), self.pasa(s, 2.0)
        tramas = self.pasa(s, 0.8, voz=True)
        self.assertLess(self.segundos_de_voz(tramas), 0.45)
        corta = [t.corta for t in tramas if t.corta is not None]
        self.assertEqual(len(corta), 1)
        self.assertTrue(largo.startswith(corta[0]) and 0 < len(corta[0]) < len(largo) / 2, corta)
        self.assertEqual(s.mensajes[-1]["content"], corta[0])

    def test_un_golpe_no_es_un_turno(self):
        cerebro = CerebroFalso(("", ""))
        s = self.sesion(cerebro)
        for _ in range(3):
            s.feed(np.full(1200, 0.5, np.float32)), s.feed(np.zeros(8400, np.float32))
        self.assertEqual(cerebro.preguntas, [])
        self.pasa(s, 0.5, voz=True)                        # ruido largo que el oído no reconoce como palabras
        self.assertEqual([t for t in self.pasa(s, 1.0) if t.oido or t.text], [])
        self.assertIsNone(s.respuesta)

    def test_lo_antiguo_pasa_a_ser_su_transcripcion(self):
        s = self.sesion(CerebroFalso())
        for i in range(ss.TURNOS_CON_AUDIO + 1):
            s.pregunta, s.gasto_pregunta = ss.mensaje_hablado(np.zeros(1600, np.float32)), 5
            s.respuesta = ss.Respuesta(VozFalsa.ids)
            s.respuesta.dicho, s.respuesta.texto, s.respuesta.hablada = f"pregunta {i}", "sí", True
            s._cierra()
        self.assertEqual([m["content"] for m in s.mensajes[1:4:2]], ["pregunta 0", "pregunta 1"])
        self.assertIsInstance(s.mensajes[-2]["content"], list)

    def test_las_palabras_salen_enteras_y_dan_lo_mismo_que_de_una_vez(self):
        p = ss.Palabras(lambda t: [t])
        for trozo in ("Hol", "a, me lla", "mo  Lu", "cía.", "\n¿Y tú?"):
            p.suma(trozo)
        p.fin()
        dadas = list(p)
        self.assertEqual("".join(dadas), "Hola, me llamo Lucía. ¿Y tú?")
        self.assertTrue(all(d.startswith(" ") for d in dadas[1:]), dadas)


@unittest.skipIf(np is None, "este Python no tiene numpy")
class TestConAsistente(ConAudio):
    """El turno se transcribe y contesta la app: aquí no se decide ni se ejecuta nada."""

    def sesion(self, *oidos):
        dichos = list(oidos)
        s = ss.SesionHablada(ss.CerebroAsistente(lambda respuesta: dichos.pop(0)), ss.Altavoz(VozFalsa), sistema="")
        self.addCleanup(s.close)
        return s

    def pregunta(self, s):
        self.pasa(s, 0.7, voz=True)
        return [t.oido for t in self.pasa(s, 0.7) if t.oido]

    def test_dice_lo_que_escribe_el_asistente(self):
        s = self.sesion("Baja el volumen")
        self.assertEqual((self.pregunta(s), s.numero), (["Baja el volumen"], 1))
        self.assertEqual(self.segundos_de_voz(self.pasa(s, 0.5)), 0, "espera a que haya algo que decir")
        s.recibe({"tipo": "di", "texto": "Hecho, al ", "turno": 1})
        s.recibe({"tipo": "di", "texto": "treinta.", "turno": 1})
        s.recibe({"tipo": "dicho", "turno": 1})
        tramas = self.pasa(s, 1.5)
        self.assertEqual("".join(t.text for t in tramas), "Hecho, al treinta. ")
        self.assertEqual(self.segundos_de_voz(tramas), 0.6)
        self.assertEqual(len(s.mensajes), 1, "el historial es de la app")

    def test_lo_oido_y_el_principio_de_la_respuesta_no_esperan_al_microfono(self):
        s = self.sesion("Baja el volumen")
        self.pasa(s, 0.7, voz=True)
        self.assertIsNone(s.adelanta(), "aún está hablando")
        for _ in range(4):                                 # medio segundo callado: el turno acaba dentro de una trama
            s.feed(np.zeros(ss.MUESTRAS_TRAMA, np.float32))
        time.sleep(0.05)
        oido = s.adelanta()
        self.assertEqual((oido.oido, len(oido.audio), s.adelanta()), ("Baja el volumen", 0, None))
        while s.frames_ready:
            self.assertEqual(s.step().oido, "", "no se repite")
        s.recibe({"tipo": "di", "texto": "Hecho, al treinta. ", "turno": 1})
        s.recibe({"tipo": "dicho", "turno": 1})
        time.sleep(0.1)
        primera = s.adelanta()
        self.assertEqual((len(primera.audio), primera.text), (ss.MUESTRAS_TRAMA, "Hecho, al treinta. "))
        self.assertIsNone(s.adelanta(), "solo la primera: después marca el paso el micrófono")
        self.assertEqual(self.segundos_de_voz([primera, *self.pasa(s, 1.5)]), 0.6, "no se pierde ni se repite nada")

    def test_el_servicio_manda_los_adelantos_en_su_orden(self):
        """Con el micrófono parado, lo oído llega igual, y lo que esté vetado se corta igual."""
        class Ws:
            def __init__(self):
                self.mandado, self.cerrado = [], asyncio.Event()

            async def send(self, m):
                self.mandado.append(m if isinstance(m, bytes) else json.loads(m)["tipo"])

            async def close(self):
                self.cerrado.set()

            async def __aiter__(self):
                await asyncio.wait_for(self.cerrado.wait(), 5)
                return
                yield

        class Sesion:
            frame_samples, numero, texto_por_delante, frames_ready = 3200, 1, True, False
            salen = [ss.TramaSherry(b"", "", oido="Hola"), ss.TramaSherry(b"voz", "bien "), ss.TramaSherry(b"no", "vetada ")]

            def start(self):
                return ss.TramaSherry(b"inicio", "")

            def adelanta(self):
                return self.salen.pop(0) if self.salen else None
        ws = Ws()
        asyncio.run(haru_servicio_ejecutor._conversar(
            ws, cerrojo_ruta="", estado={"ultima": 0, "abiertas": 0}, cerrojo_unico=asyncio.Lock(), sesion_factory=Sesion,
            palabras=[re.compile(r"\bvetada\b")], subcadenas=[], audio_a_bytes=bytes, bytes_a_trama_audio=bytes,
            connection_closed=ConnectionError))
        self.assertEqual(ws.mandado[:6], ["listo", b"inicio", "oido", b"voz", "texto", "error"])
        self.assertNotIn(b"no", ws.mandado)

    def test_una_tos_no_pierde_la_respuesta_que_se_espera(self):
        s = self.sesion("Busca un vuelo", "")
        self.pregunta(s)
        self.pasa(s, 0.5, voz=True)                        # la tos, mientras el Asistente trabaja
        s.recibe({"tipo": "di", "texto": "He encontrado uno. ", "turno": 1})
        s.recibe({"tipo": "dicho", "turno": 1})
        self.assertEqual("".join(t.text for t in self.pasa(s, 2.0)), "He encontrado uno. ")

    def test_una_tos_tampoco_corta_lo_que_esta_haciendo_tras_avisar(self):
        s = self.sesion("Descarga Glimmer", "", "Déjalo")
        self.pregunta(s)
        s.recibe({"tipo": "di", "texto": "Un momento. ", "turno": 1})
        self.assertEqual(self.segundos_de_voz(self.pasa(s, 0.7)), 0.4)
        tos = self.pasa(s, 0.5, voz=True)
        self.assertTrue(s.hablan, "aún no se sabe si era para él")
        tos += self.pasa(s, 0.7)
        self.assertEqual(([t.corta for t in tos if t.corta is not None], s.numero, s.hablan), ([], 1, False))
        s.recibe({"tipo": "di", "texto": "Hecho. ", "turno": 1})
        self.assertEqual("".join(t.text for t in self.pasa(s, 0.7)), "Hecho. ")
        self.assertEqual((self.pregunta(s), s.numero), (["Déjalo"], 2), "si es para él, sustituye a lo que hacía")

    def test_otra_peticion_sustituye_a_la_que_estaba_en_marcha(self):
        s = self.sesion("Busca un vuelo", "Mejor un tren")
        self.pregunta(s)
        self.assertEqual((self.pregunta(s), s.numero), (["Mejor un tren"], 2))
        s.recibe({"tipo": "di", "texto": "Vuelo a las tres. ", "turno": 1})
        self.assertEqual(self.segundos_de_voz(self.pasa(s, 0.7)), 0, "lo del turno anterior llega tarde y no se dice")
        s.recibe({"tipo": "di", "texto": "Tren a las cinco. ", "turno": 2})
        s.recibe({"tipo": "dicho", "turno": 2})
        self.assertEqual("".join(t.text for t in self.pasa(s, 1.5)), "Tren a las cinco. ")

    def test_al_cerrar_no_parece_que_alguien_haya_dejado_de_hablar(self):
        s = self.sesion("Apaga Haru")
        self.pregunta(s)
        self.pasa(s, 0.5, voz=True)
        self.assertTrue(s.hablan)
        s.recibe({"tipo": "calla", "turno": 1})
        self.assertFalse(s.cerrada, "callarse no es irse")
        s.close()
        self.assertEqual((s.cerrada, s.hablan), (True, False))

    def test_puede_hablar_sin_que_le_pregunten_y_callarse(self):
        s = self.sesion()
        s.recibe({"tipo": "di", "texto": "¿Lo borro? Es para siempre y no se puede deshacer luego. ", "turno": 0})
        self.assertGreater(self.segundos_de_voz(self.pasa(s, 0.8)), 0)
        s.recibe({"tipo": "calla", "turno": 0})
        self.assertEqual(self.segundos_de_voz(self.pasa(s, 0.8)), 0)

    def test_la_pregunta_se_dice_aparte_y_acaba_por_su_cuenta(self):
        s = self.sesion("Borra eso")
        self.pregunta(s)
        for parte, texto in enumerate(("Voy a ello. ", "¿Lo hago? ")):   # la respuesta y, antes de que termine, la pregunta
            s.recibe({"tipo": "di", "texto": texto, "turno": 1, "parte": parte})
            s.recibe({"tipo": "dicho", "turno": 1, "parte": parte})
        tramas = self.pasa(s, 2.5)
        self.assertEqual("".join(t.text for t in tramas), "Voy a ello. ¿Lo hago? ")
        self.assertEqual([(t.acaba, t.parte) for t in tramas if t.acaba is not None], [(True, 0), (True, 1)])

    def test_el_filtro_ve_enteras_las_palabras_que_van_a_sonar(self):
        # Una palabra vetada al final de un trozo, o de una parte sin punto, se corta antes de oírla.
        vetada = [re.compile(r"\bvetada\b")]
        for texto, dicho in (("la vetada y", False), ("la vetada", True)):
            with self.subTest(texto=texto):
                s = self.sesion("Di algo")
                self.pregunta(s)
                s.recibe({"tipo": "di", "texto": texto, "turno": 1})
                if dicho:
                    s.recibe({"tipo": "dicho", "turno": 1})
                leido = "".join(t.text for t in self.pasa(s, 0.7))
                self.assertTrue(haru_servicio_ejecutor.excluido(leido, vetada), leido)

    def test_lo_que_puede_ser_un_permiso_se_transcribe_sin_contexto(self):
        turnos, interrumpen = [], []
        s = ss.SesionHablada(ss.CerebroAsistente(lambda r: turnos.append(r.tras_pregunta) or interrumpen.append(r.interrumpe) or "Sí"),
                             ss.Altavoz(VozFalsa), sistema="")
        self.addCleanup(s.close)
        self.pregunta(s)
        s.recibe({"tipo": "di", "texto": "¿Lo borro? ", "turno": 1})
        s.recibe({"tipo": "dicho", "turno": 1, "pregunta": True})
        self.pasa(s, 1.5)
        self.pregunta(s)
        self.pregunta(s)
        self.assertEqual(turnos, [False, True, False], "solo lo que va detrás de la pregunta")
        self.assertEqual(interrumpen, [False, False, True], "la última, sin esperar a que contestara")

    def test_quien_pide_permiso_no_transcribe_la_respuesta_con_eso_delante(self):
        modelo, citas = mock.Mock(), []
        modelo.para_citar.return_value = {"messages": ["la conversación entera"], "id_slot": 0}

        class Oido(ss.CerebroSherry):
            def cita(self, mensajes, respuesta, **opciones):
                citas.append(mensajes)
                return "Sí"
        with mock.patch.object(ss, "ModeloHablado", lambda *_, **__: modelo), mock.patch.object(ss, "CerebroSherry", Oido):
            abierto = ss._con_asistente({"clave_modelo": "k", "puerto_modelo": 1}, "http://127.0.0.1:1", "k", ss.Altavoz(VozFalsa), "mateo")
            sesion = next(abierto)()
            self.addCleanup(sesion.close)
            citas.clear()
            for tras_pregunta in (False, True):
                r = ss.Respuesta(VozFalsa().ids)
                r.clip, r.tras_pregunta = np.zeros(16000, np.float32), tras_pregunta
                sesion.cerebro.escribe([], r)
                self.assertEqual((r.dicho, r.sin_contexto), ("Sí", tras_pregunta))
            abierto.close()
        self.assertEqual(citas[0], ["la conversación entera"])
        self.assertEqual([m["role"] for m in citas[1]], ["system", "user"])

    def test_de_un_ruido_no_sale_nada_que_enviar(self):
        class Oido(ss.CerebroSherry):
            @contextlib.contextmanager
            def _pide(self, mensajes, dicho, **opciones):
                yield [b"data: " + json.dumps({"choices": [{"delta": {"reasoning_content": self.CITA + escrito}}]}).encode()]
        for escrito, cita in (("...", ""), ("...y el otro...", ""), ("…dos, dos…", ""), ("No, espera...", "No, espera..."), ("da da da da da da", ""), ("de, la, de, la, de, la", ""), ("No, no.", "No, no."),
                              ("Sí, sí, sí, sí.", "Sí, sí, sí, sí."), ("Baja el volumen", "Baja el volumen")):
            with self.subTest(escrito=escrito):
                self.assertEqual(Oido("", "").cita([{"content": []}], ss.Respuesta(VozFalsa().ids)), cita)

    def test_si_la_voz_falla_no_dice_que_ha_terminado(self):
        s = self.sesion("Borra eso")
        s.altavoz.voz.audio = mock.Mock(side_effect=RuntimeError("sin memoria"))
        self.pregunta(s)
        s.recibe({"tipo": "di", "texto": "¿Lo hago? ", "turno": 1})
        s.recibe({"tipo": "dicho", "turno": 1})
        self.assertEqual([t.acaba for t in self.pasa(s, 0.8) if t.acaba is not None], [False])

    def test_si_la_voz_se_queda_a_medias_tampoco(self):
        s = self.sesion("Borra eso")
        entera = s.altavoz.voz.audio
        s.altavoz.voz.audio = lambda palabras, voz="": (t for t, _ in zip(entera(palabras), range(3)))
        self.pregunta(s)
        s.recibe({"tipo": "di", "texto": "¿Borro el modelo grande del disco? ", "turno": 1})
        s.recibe({"tipo": "dicho", "turno": 1})
        self.assertEqual([t.acaba for t in self.pasa(s, 1.5) if t.acaba is not None], [False])

    def test_una_voz_muda_o_demasiado_corta_no_cuenta_como_dicha(self):
        for trozos in ([], [np.full(480, 0.3, np.float32)] * 4):
            s = self.sesion("Borra eso")

            def audio(palabras, voz="", _trozos=trozos):
                list(palabras)                             # toma todo el texto sin fallar
                return iter(_trozos)
            s.altavoz.voz.audio = audio
            self.pregunta(s)
            s.recibe({"tipo": "di", "texto": "¿Borro el modelo grande del disco para siempre? ", "turno": 1, "parte": 4})
            s.recibe({"tipo": "dicho", "turno": 1, "parte": 4})
            self.assertEqual([(t.acaba, t.parte) for t in self.pasa(s, 0.8) if t.acaba is not None], [(False, 4)])

    def test_si_la_voz_se_para_antes_lo_que_falta_no_pasa_por_la_pregunta(self):
        s = self.sesion("Borra eso")
        bien = s.altavoz.voz.audio
        s.altavoz.voz.audio = mock.Mock(side_effect=RuntimeError("sin memoria"))
        self.pregunta(s)
        s.recibe({"tipo": "di", "texto": "Voy a ", "turno": 1, "parte": 1})
        antes = self.pasa(s, 0.4)
        s.altavoz.voz.audio = bien
        s.recibe({"tipo": "di", "texto": "ello. ", "turno": 1, "parte": 1})
        s.recibe({"tipo": "dicho", "turno": 1, "parte": 1})
        self.assertEqual([(t.acaba, t.parte) for t in antes + self.pasa(s, 0.8) if t.acaba is not None], [(False, 1)])
        s.recibe({"tipo": "di", "texto": "¿Lo hago? ", "turno": 1, "parte": 2})
        s.recibe({"tipo": "dicho", "turno": 1, "parte": 2})
        self.assertEqual([(t.acaba, t.parte) for t in self.pasa(s, 1.5) if t.acaba is not None], [(True, 2)])

    def test_lo_que_va_a_sonar_se_anuncia_antes_tambien_sin_espacios(self):
        for texto in ("我们现在开始讲一个很长的故事，它没有任何空格", "Primera,segunda。Tercera,cuarta"):
            s = self.sesion("Cuenta algo")
            s.altavoz.voz.ids = lambda t: list(t)
            vistas = []
            s.altavoz.voz.audio = lambda palabras, voz="", _v=vistas: (
                _v.append(p) or np.full(SEGUNDO // 5, 0.3, np.float32) for p in palabras)
            self.pregunta(s)
            s.recibe({"tipo": "di", "texto": texto, "turno": 1})   # a medio escribir: no ha llegado `dicho`
            anunciado = "".join(t.text for t in self.pasa(s, 1.0))
            self.assertTrue(vistas and anunciado.startswith("".join(vistas).strip()), (vistas, anunciado))

    def test_un_dictado_que_falla_no_cierra_la_conversacion(self):
        s = self.sesion()                                  # sin guion: transcribir lanza un error
        self.assertEqual(self.pregunta(s), [])
        self.assertIsNone(s.respuesta)


@unittest.skipIf(np is not None, "las pruebas de audio ya han corrido en este Python")
class TestSesionConPythonDeMotor(unittest.TestCase):
    def test_en_un_python_con_numpy(self):
        candidatos = [os.path.join(rutas.NVME, "runtimes", m, "actual", ".venv", "bin", "python")
                      for m in ("mlx-audio", "haru-mlx", "comfyui")]
        python = next((c for c in [os.environ.get("BRIDA_PYTHON_NUMPY", ""), *candidatos] if os.path.isfile(c)), None)
        if python is None:
            self.skipTest("ningún motor instalado trae numpy")
        modulo = "gestor_modelos.pruebas.test_sherry_conversacion"
        r = subprocess.run([python, "-m", "unittest", f"{modulo}.TestSesion", f"{modulo}.TestConAsistente",
                            f"{modulo}.TestPiezas", f"{modulo}.TestServidorLigado"],
                           cwd=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
                           capture_output=True, text=True, env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])


if __name__ == "__main__":
    sys.exit(unittest.main())
