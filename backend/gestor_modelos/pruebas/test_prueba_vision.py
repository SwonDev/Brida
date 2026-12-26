"""Un motor solo se elige solo para un modelo con visión si su versión instalada ha contestado bien a imágenes
conocidas. Los motores son servidores de mentira: uno mira de verdad el PNG, otro no lo mira, otro lo rechaza."""
from __future__ import annotations

import base64
import http.server
import importlib.machinery
import importlib.util
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zlib
from pathlib import Path
from unittest import mock

LIB = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(LIB))
import motores_prueba  # noqa: E402
from gestor_modelos import alta, comparativa_motores as cm, ejecutar_plan, fallback_hardware as fh  # noqa: E402
from gestor_modelos import evidencia_motores, motores, motores_genericos, perfil_rendimiento  # noqa: E402
from gestor_modelos import prueba_vision as pv, rutas  # noqa: E402
from gestor_modelos import pruebas_pesadas as pp  # noqa: E402
from gestor_modelos import asistente_reparacion as ar  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores


def mirar(png: bytes) -> tuple[str, str, int]:
    """Color, figura y número de figuras leídos de los píxeles."""
    lado = int.from_bytes(png[16:20], "big")
    datos, i = b"", 8
    while i < len(png):
        largo = int.from_bytes(png[i:i + 4], "big")
        if png[i + 4:i + 8] == b"IDAT":
            datos += png[i + 8:i + 8 + largo]
        i += 12 + largo
    crudo = zlib.decompress(datos)
    paso = 1 + 3 * lado
    pixel = lambda x, y: crudo[y * paso + 1 + 3 * x:y * paso + 4 + 3 * x]  # noqa: E731
    tinta = {}
    for y in range(lado):
        for x in range(lado):
            if (p := pixel(x, y)) != b"\xff\xff\xff":
                tinta[p] = tinta.get(p, 0) + 1
    (color, area), = tinta.items()
    cuarto = lado // 4
    numero = sum(pixel(x, y) == color for x in (cuarto, 3 * cuarto) for y in (cuarto, 3 * cuarto))
    proporcion = area / numero / (2 * (lado // 7)) ** 2
    figura = "triángulo" if proporcion < 0.6 else "círculo" if proporcion < 0.9 else "cuadrado"
    nombre = next(n for n, rgb in {"rojo": (220, 30, 30), "verde": (20, 150, 60), "azul": (30, 70, 220),
                                   "amarillo": (250, 205, 20)}.items() if bytes(rgb) == color)
    return nombre, figura, numero


class Motor(http.server.BaseHTTPRequestHandler):
    modo = "ve"

    def do_GET(self):
        self.responder({"data": [{"id": "ojo"}]})

    def do_POST(self):
        cuerpo = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        contenido = cuerpo["messages"][0]["content"]
        self.server.cuerpos.append(cuerpo)
        if isinstance(contenido, str):
            return self.send_error(500) if self.modo == "roto" else self.responder(self.chat("hola"))
        if self.modo in ("rechaza", "roto"):
            return self.send_error(400)
        if self.modo == "cae":
            return self.connection.close()
        if self.modo == "ciego":
            return self.responder(self.chat("Rojo."))
        color, figura, numero = mirar(base64.b64decode(contenido[1]["image_url"]["url"].split(",", 1)[1]))
        pregunta = contenido[0]["text"]
        dicho = color if "color" in pregunta else figura if "figura aparece" in pregunta else str(numero)
        dicho, dudas = f"{dicho.capitalize()}.", "No es rojo ni verde: ¿dos o tres?"
        self.responder({
            "abierto": self.chat(f"{dudas}</think>{dicho}"),
            "cortado": self.chat(f"<think>{dudas}", "length"),
            "aparte": self.chat(None, "length", reasoning_content=dudas),
            "sin contestar": self.chat("", "stop", reasoning_content=dudas),
            "mudo": self.chat(""),
        }.get(self.modo) or self.chat(f"<think>{dudas}</think>{dicho}"))

    @staticmethod
    def chat(texto, fin="stop", **mensaje):
        return {"choices": [{"message": {"content": texto, **mensaje}, "finish_reason": fin}],
                "usage": {"completion_tokens": 3}}

    def responder(self, datos):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(datos).encode())

    def log_message(self, *_):
        pass


class Base(unittest.TestCase):
    def setUp(self):
        self.assertTrue(rutas.aislado())
        self.tmp = tempfile.mkdtemp(prefix="vision-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.tmp, True)
        for nombre in ("viejo", "nuevo"):
            for version in ("1.0", "2.0"):
                ruta = os.path.join(self.tmp, nombre, version, "bin")
                os.makedirs(ruta)
                Path(ruta, nombre).write_text("#!/bin/sh\n")
            os.symlink("1.0", os.path.join(self.tmp, nombre, "actual"))
            Path(self.tmp, f"{nombre}.gguf").write_text(nombre)
        registro = {n: {"nombre": n.capitalize(), "gestion": "registro", "tipo": "chat", "binario": f"bin/{n}"}
                    for n in ("viejo", "nuevo")}
        for objeto, atributo, valor in (
                (pv, "RESULTADOS", os.path.join(self.tmp, "vision.json")),
                (evidencia_motores, "_ruta", lambda: os.path.join(self.tmp, "evidencia.json")),
                (motores, "registro", lambda: registro),
                (motores, "carpeta", lambda ident: os.path.join(self.tmp, ident)),
                (cm, "COLA", os.path.join(self.tmp, "cola.json")), (cm, "AUDIT", os.path.join(self.tmp, "audit.jsonl")),
                (cm, "motores_candidatos", lambda spec, *a, **k: list(spec["motores"]))):
            parche = parches_motores.parchear(objeto, atributo, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def spec(self, elegido="viejo", **extra):
        return {"vision": True, "motor": elegido, "motor_elegido": elegido, "contexto": 32768, "contexto_max": 32768,
                "pesos_gib": 0.5, "kv_kib_por_token": 1,
                "motores": {n: {"motor": n, "binario": os.path.join(self.tmp, n, "actual", "bin", n),
                                "ruta": os.path.join(self.tmp, f"{n}.gguf")} for n in ("viejo", "nuevo")}, **extra}

    def consta(self, motor, estado, spec=None):
        spec = spec or self.spec()
        pv.anotar("ojo", motor, spec, {"estado": estado, "aciertos": 24 if estado == pv.APTO else 3, "total": 24})

    def activar(self, motor, version):
        enlace = os.path.join(self.tmp, motor, "actual")
        os.unlink(enlace)
        os.symlink(version, enlace)

    def servidor(self, modo):
        clase = type("M", (Motor,), {"modo": modo})
        servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), clase)
        servidor.cuerpos = []
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        self.addCleanup(servidor.server_close)
        self.addCleanup(servidor.shutdown)
        return servidor, f"http://127.0.0.1:{servidor.server_port}/v1/chat/completions"


class TestMedir(Base):
    def test_el_que_mira_acierta_las_24_y_sin_razonar(self):
        servidor, url = self.servidor("ve")
        r = pv.medir(url, "ojo", {"razonamiento_plantilla": {"clave": "enable_thinking"}})
        self.assertEqual((r["estado"], r["aciertos"], r["total"]), (pv.APTO, 24, 24))
        self.assertTrue(all(c["enable_thinking"] is False for c in servidor.cuerpos))

    def test_lo_que_razona_antes_no_cuenta_como_respuesta(self):
        self.assertEqual(pv.medir(self.servidor("abierto")[1], "ojo", {})["aciertos"], 24)

    def test_no_llegar_a_contestar_no_dice_si_ve(self):
        for modo in ("cortado", "aparte", "sin contestar"):
            self.assertEqual(pv.medir(self.servidor(modo)[1], "ojo", {})["estado"], pv.SIN_DATO, modo)
        self.assertEqual(pv.medir(self.servidor("mudo")[1], "ojo", {})["estado"], pv.NO_APTO)

    def test_contestar_sin_mirar_no_aprueba(self):
        r = pv.medir(self.servidor("ciego")[1], "ojo", {})
        self.assertEqual((r["estado"], r["aciertos"]), (pv.NO_APTO, 2))

    def test_rechazar_la_imagen_es_no_ver(self):
        r = pv.medir(self.servidor("rechaza")[1], "ojo", {})
        self.assertEqual((r["estado"], r["aciertos"]), (pv.NO_APTO, 0))

    def test_un_servidor_que_falla_no_dice_si_ve(self):
        for modo in ("roto", "cae"):
            self.assertEqual(pv.medir(self.servidor(modo)[1], "ojo", {})["estado"], pv.SIN_DATO, modo)

    def test_con_una_sola_imagen_hay_que_acertarlo_todo(self):
        for modo, estado, aciertos in (("ve", pv.APTO, 3), ("ciego", pv.NO_APTO, 1)):
            r = pv.medir(self.servidor(modo)[1], "ojo", {}, escenas=pv.ESCENAS[:1])
            self.assertEqual((r["estado"], r["aciertos"], r["total"]), (estado, aciertos, 3))

    def test_la_prueba_entera_tiene_un_plazo(self):
        servidor, url = self.servidor("ve")
        horas = iter(range(0, 10_000, 100))
        r = pv.medir(url, "ojo", {}, reloj=lambda: next(horas))
        self.assertEqual(r["estado"], pv.SIN_DATO)
        self.assertIn("900 s", r["motivo"])
        self.assertLess(len(servidor.cuerpos), 10)
        plazos = []

        def lento(peticion, timeout):
            plazos.append(timeout)
            raise TimeoutError

        horas = iter((0, 800))
        pv.medir(url, "ojo", {}, abrir=lento, reloj=lambda: next(horas))
        self.assertEqual(plazos, [100])   # una pregunta no se come más de lo que queda

    def test_la_respuesta_tiene_que_ser_solo_la_esperada(self):
        colores, _, cuenta = pv.VOCABULARIOS
        for texto, esperada, vocabulario, bien in (
                ("Rojo.", "rojo", colores, True), ("Son rojas", "rojo", colores, True), ("Red", "rojo", colores, True),
                ("no es azul", "azul", colores, False), ("rojo o azul", "rojo", colores, False),
                ("Hay tres.", "3", cuenta, True), ("3 de 4", "3", cuenta, False), ("", "3", cuenta, False)):
            self.assertIs(pv.acierta(texto, esperada, vocabulario), bien, texto)


class TestResultados(Base):
    def test_vale_para_una_version_y_unos_pesos(self):
        self.assertFalse(pv.elegible("ojo", self.spec(), "nuevo"))
        self.consta("nuevo", pv.APTO)
        self.assertTrue(pv.elegible("ojo", self.spec(), "nuevo"))
        self.activar("nuevo", "2.0")
        self.assertFalse(pv.elegible("ojo", self.spec(), "nuevo"))
        self.assertTrue(pv.pendiente("ojo", self.spec(), "nuevo"))
        self.activar("nuevo", "1.0")   # la vuelta atrás recupera lo que ya se sabía
        self.assertTrue(pv.elegible("ojo", self.spec(), "nuevo"))
        otros = self.spec()
        otros["motores"]["nuevo"]["ruta"] = "/pesos/otros"
        self.assertFalse(pv.elegible("ojo", otros, "nuevo"))

    def test_la_version_que_se_prueba_antes_de_activarla(self):
        ficha = self.spec()
        ficha["motores"]["nuevo"]["binario_forzado"] = os.path.join(self.tmp, "nuevo", "2.0.incoming", "bin", "nuevo")
        pv.anotar("ojo", "nuevo", ficha, {"estado": pv.APTO})
        self.assertFalse(pv.elegible("ojo", self.spec(), "nuevo"))
        self.activar("nuevo", "2.0")
        self.assertTrue(pv.elegible("ojo", self.spec(), "nuevo"))

    def test_una_prueba_a_medias_no_borra_otra_ni_se_repite_sin_fin(self):
        self.consta("viejo", pv.APTO)
        self.consta("viejo", pv.SIN_DATO)
        self.assertTrue(pv.elegible("ojo", self.spec(), "viejo"))
        for _ in range(pv.INTENTOS):
            self.assertTrue(pv.pendiente("ojo", self.spec(), "nuevo"))
            self.consta("nuevo", pv.SIN_DATO)
        self.assertFalse(pv.pendiente("ojo", self.spec(), "nuevo"))

    def test_cambiar_de_motor_no_borra_lo_que_se_sabe_de_los_demas(self):
        """El catálogo vuelca sobre la ficha los campos del motor elegido, y cada motor declara unos distintos."""
        def ficha(elegido):
            spec = self.spec(elegido)
            spec["motores"]["viejo"].update(pesos="/pesos/m.gguf", mmproj="/pesos/ojos.gguf")
            return {**spec, **spec["motores"][elegido]}
        for motor in ("viejo", "nuevo"):
            self.consta(motor, pv.APTO, ficha("viejo"))
        for elegido in ("viejo", "nuevo"):
            self.assertEqual([pv.elegible("ojo", ficha(elegido), m) for m in ("viejo", "nuevo")], [True, True], elegido)
            self.assertNotIn("pesos", cm._spec_motor(ficha(elegido), "ojo", "nuevo", "mtp"))

    def test_lo_guardado_con_la_huella_anterior_se_repite(self):
        self.consta("nuevo", pv.NO_APTO)
        guardado = json.loads(Path(pv.RESULTADOS).read_text())
        guardado["nuevo"]["1.0"]["ojo"].update(pesos=f"{self.tmp}/nuevo.gguf||", intentos=pv.INTENTOS)
        Path(pv.RESULTADOS).write_text(json.dumps(guardado))
        self.assertEqual(pv.resultado("ojo", self.spec(), "nuevo")["estado"], pv.SIN_DATO)
        self.assertTrue(pv.pendiente("ojo", self.spec(), "nuevo"))

    def test_un_modelo_sin_vision_no_la_necesita(self):
        self.assertTrue(pv.elegible("ojo", {**self.spec(), "vision": False}, "nuevo"))


# Lo que consta de «viejo» (20 tok/s) y «nuevo» (90 tok/s), y con cuál se queda Brida.
CRITERIO = ((pv.APTO, pv.NO_APTO, "viejo"), (pv.APTO, pv.SIN_DATO, "viejo"), (pv.SIN_DATO, pv.NO_APTO, "viejo"),
            (pv.APTO, pv.APTO, "nuevo"), (pv.SIN_DATO, pv.SIN_DATO, "nuevo"), (pv.NO_APTO, pv.NO_APTO, "nuevo"))


class TestElegir(Base):
    """Cada sitio en el que Brida elige motor por su cuenta."""

    def segun_criterio(self, elegir):
        for viejo, nuevo, esperado in CRITERIO:
            Path(pv.RESULTADOS).unlink(missing_ok=True)
            self.consta("viejo", viejo)
            self.consta("nuevo", nuevo)
            self.assertEqual(elegir(), esperado, (viejo, nuevo))

    def con_velocidad(self, elegido):
        spec = self.spec(elegido)
        for motor, tok_s in (("viejo", 20), ("nuevo", 90)):
            spec["motores"][motor]["tok_s_medido"] = tok_s
        return spec

    def test_el_mismo_criterio_en_el_alta(self):
        spec = self.spec()
        self.segun_criterio(lambda: alta._mejor_motor("ojo", spec, spec["motores"], {"viejo": 20, "nuevo": 90})[0])

    def test_el_mismo_criterio_al_retirar_un_motor_o_ponerlo_en_cuarentena(self):
        spec = self.con_velocidad("gen-x")
        spec["motores"]["gen-x"] = {"motor": "gen-x", "ruta": "/pesos/x"}
        for ruta in (rutas.CATALOGO, rutas.OVERRIDES):
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            Path(ruta).write_text(json.dumps({"ojo": spec}))
            self.addCleanup(Path(ruta).unlink)
        escrito = {}
        with mock.patch.object(alta, "reemplazar_override", escrito.__setitem__), mock.patch.object(alta, "publicar"):
            self.segun_criterio(lambda: motores_genericos._enlazar_modelos("gen-x", None)
                                and escrito["ojo"]["motor_elegido"])

    def test_el_mismo_criterio_en_el_catalogo(self):
        cargador = importlib.machinery.SourceFileLoader("mcode_catalogo_vision", str(LIB / "bin" / "mcode-catalogo"))
        catalogo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        cargador.exec_module(catalogo)
        spec = self.con_velocidad("retirado")
        pesos = Path(self.tmp, "pesos")
        pesos.mkdir()
        for motor in spec["motores"].values():
            motor["ruta"] = str(pesos)
        self.spec = lambda *a: spec
        Path(self.tmp, "overrides.json").write_text(json.dumps({"ojo": spec}))
        with parches_motores.parchear(catalogo, "OVERRIDES", os.path.join(self.tmp, "overrides.json")):
            self.segun_criterio(lambda: catalogo.construir()["ojo"]["motor_elegido"])

    def test_el_alta_se_queda_con_el_mas_rapido_de_los_que_ven(self):
        spec = self.spec()
        elegir = lambda: alta._mejor_motor("ojo", spec, spec["motores"], {"viejo": 20, "nuevo": 90})  # noqa: E731
        elegido, aviso = elegir()
        self.assertEqual(elegido, "nuevo")
        self.assertIn("aún no ha pasado la prueba de imágenes", aviso)
        self.consta("viejo", pv.APTO)
        self.assertEqual(elegir(), ("viejo", ""))

    def test_la_comparativa(self):
        def celda(v):
            return {f"{t}@{c}": {k: v, "disponible_gib": 40, "contexto": c} for c in (4096, 16384)
                    for t, k in (("prefill", "prefill_tok_s"), ("decode", "decode_tok_s"))}

        def puntuar(viejo, nuevo, rapido=100):
            return cm.puntuar({"contexto_max": 16384, "vision_requerida": True, "motores": {
                "viejo": {"estado": "medido", "estable": True, "celdas": celda(50), "vision": {"estado": viejo}},
                "nuevo": {"estado": "medido", "estable": True, "celdas": celda(rapido), "vision": {"estado": nuevo}}}},
                "viejo")["ganador"]
        self.assertEqual(puntuar(pv.APTO, pv.APTO), "nuevo")
        self.assertIsNone(puntuar(pv.APTO, pv.SIN_DATO))
        self.assertIsNone(puntuar(pv.NO_APTO, pv.NO_APTO))
        self.assertEqual(puntuar(pv.NO_APTO, pv.APTO, rapido=30), "nuevo")   # más lento, pero ve

    def test_la_degradacion(self):
        perfil = {"ram_gib": 64.0, "techo_wired_gib": 64.0, "techo_wired_actual_gib": 60.0, "wired_reposo_gib": 6.0}
        with mock.patch.object(fh, "_registrado", lambda m: True), mock.patch.object(cm, "motor_corresponde", lambda *a: True), \
                mock.patch.object(fh, "_motivo_bloqueo_o_veto", lambda m: None), mock.patch.object(fh, "_disponible", lambda *a: None), \
                mock.patch.object(fh, "_pesos_de", lambda *a: (0.5, None)):
            fila, = fh.candidatos("ojo", self.spec(), perfil, wired_actual=10.0)
            self.assertFalse(fila["cabe"])
            self.assertIn("prueba de imágenes", fila["motivo_descarte"])
            self.consta("nuevo", pv.APTO)
            self.assertTrue(fh.candidatos("ojo", self.spec(), perfil, wired_actual=10.0)[0]["cabe"])

    def test_el_perfil_maximo(self):
        medida = lambda ident, motor: {"viejo": 20, "nuevo": 90}[motor]  # noqa: E731
        elegir = lambda: perfil_rendimiento._motor("ojo", self.spec(), "maximo", set(), medida)[0]  # noqa: E731
        self.assertEqual(elegir(), "viejo")
        self.consta("nuevo", pv.APTO)
        self.assertEqual(elegir(), "nuevo")

    def test_la_reparacion_de_un_modelo_sin_su_motor(self):
        spec = self.spec()
        entorno = mock.Mock(catalogo=lambda: {"ojo": spec}, registro_motores=motores.registro,
                            overrides=lambda: {"ojo": spec}, motor_instalado=lambda m: m == "nuevo",
                            motor_reinstalable=lambda m: False, relevos=ar.Entorno().relevos)
        averia, = ar._detectar_incompatibles(entorno, 0)
        self.assertFalse(averia["reparable"])
        self.assertIn("prueba de imágenes", json.dumps(averia, ensure_ascii=False))
        self.consta("nuevo", pv.APTO)
        self.assertTrue(ar._detectar_incompatibles(entorno, 0)[0]["reparable"])

    def test_a_mano_se_respeta_y_se_avisa(self):
        with mock.patch.object(cm, "catalogo", lambda: {"ojo": self.spec()}), \
                mock.patch.object(ejecutar_plan, "_motor_bloqueado", lambda m: None):
            preparar = lambda: ejecutar_plan.accion_ajuste("motor", {"ident": "ojo", "motor": "nuevo"})  # noqa: E731
            plan = preparar()
            self.assertEqual((plan["estado"], plan["error"]), ("preparado", None))
            self.assertIn("aún no ha pasado la prueba de imágenes", plan["efectos"][0])
            self.consta("nuevo", pv.NO_APTO)
            self.assertIn("acertó 3 de 24", preparar()["efectos"][0])
            self.consta("nuevo", pv.APTO)
            self.assertEqual(len(preparar()["efectos"]), 1)


class TestRepetir(Base):
    def programar(self, spec=None, ahora=None):
        return cm.programar_vision(catalog={"ojo": spec or self.spec(), "sordo": {**self.spec(), "vision": False}},
                                   ahora=ahora)

    def test_se_programa_sola_y_vuelve_con_otra_version(self):
        self.consta("viejo", pv.APTO)
        self.assertEqual(self.programar(), ["comparativa:ojo"])
        self.assertEqual(cm.casos()["comparativa:ojo"]["motores"], ["nuevo"])
        self.assertEqual(self.programar(), [])
        self.assertTrue(cm.descartar_caso("comparativa:ojo"))
        self.assertEqual(self.programar(), [])   # la persona no la quiere
        self.activar("nuevo", "2.0")
        self.assertEqual(self.programar(), ["comparativa:ojo"])

    def cerrar(self, estados, estado="aplicado", contexto=32768):
        """Pasa la prueba de imágenes con esos resultados: a qué motor cambia y qué queda en la cola."""
        cm.guardar(cm.COLA, {})
        cm.guardar(pv.RESULTADOS, {})
        self.programar()

        def medir(ident, spec, motor, *, contextos, concurrencia):
            self.assertEqual((contextos, concurrencia), ((4096,), ()))
            self.consta(motor, estados[motor])
            return {"estado": "medido", "vision": {"estado": estados[motor], "aciertos": 1, "total": 24}}

        aplicar = mock.Mock(return_value={"estado": estado})
        r = cm.ejecutar_caso(cm.casos()["comparativa:ojo"], catalog={"ojo": self.spec()}, medir_fn=medir,
                             aplicar_fn=aplicar, avisar_fn=lambda *a: None, chats_fn=lambda: [],
                             contexto_fn=lambda *a: contexto)
        self.assertEqual(r["resultado"], "medido")
        return [(ll.args[1:], ll.kwargs) for ll in aplicar.call_args_list], [c.get("solo_vision") for c in cm.casos().values()]

    def test_si_el_actual_suspende_y_otro_aprueba_se_cambia_sin_la_comparativa_completa(self):
        cambio = (("nuevo", 32768, {"motor": "viejo", "contexto": 32768}), {"causa": "relevo"})
        suspende = {"viejo": pv.NO_APTO, "nuevo": pv.APTO}
        self.assertEqual(self.cerrar(suspende), ([cambio], []))
        self.assertEqual(self.cerrar(suspende, estado="revertido"), ([cambio], [None]))   # lo decide la completa
        self.assertEqual(self.cerrar(suspende, contexto=4096), ([], [None]))   # no cabe con su contexto

    def test_sin_haber_medido_al_actual_no_se_cambia(self):
        self.assertEqual(self.cerrar({"viejo": pv.SIN_DATO, "nuevo": pv.APTO}), ([], [None]))
        self.assertEqual(self.cerrar({"viejo": pv.APTO, "nuevo": pv.APTO}), ([], []))
        self.assertEqual(self.cerrar({"viejo": pv.NO_APTO, "nuevo": pv.NO_APTO}), ([], []))

    def test_un_motor_que_no_arranca_deja_de_reprogramarse(self):
        spec = self.spec()
        del spec["motores"]["nuevo"]
        ahora = [time.time()]
        with mock.patch("time.time", lambda: ahora[0]):
            for _ in range(pv.INTENTOS):
                self.assertEqual(self.programar(spec), ["comparativa:ojo"])
                cm.ejecutar_caso(cm.casos()["comparativa:ojo"], catalog={"ojo": spec}, avisar_fn=lambda *a: None,
                                 medir_fn=lambda *a, **k: {"estado": "fallo", "motivo": "no arrancó"}, chats_fn=lambda: [])
                self.assertEqual(self.programar(spec), [])   # no se repite enseguida
                ahora[0] += cm.REPETIR_S
            self.assertEqual(self.programar(spec), [])


class Ventanas(Base):
    """Varias ventanas ociosas seguidas, con la cola, `elegir` y `registrar` de verdad. Solo se finge la medida."""

    def setUp(self):
        super().setUp()
        self.ahora = time.time()
        self.estados = {"viejo": pv.NO_APTO, "nuevo": pv.APTO}
        self.medidas, self.aplicados = [], []
        self.elegido = "viejo"
        rutas_pp = {n: os.path.join(self.tmp, n.lower()) for n in ("ESTADO", "RESULTADOS", "AVISOS", "LOG")}
        for objeto, atributo, valor in (*((pp, n, v) for n, v in rutas_pp.items()), (pp, "PLAN", {}), (pp, "ORDEN", ()),
                                        (cm, "catalogo", lambda: {"ojo": self.spec(self.elegido)}),
                                        (time, "time", lambda: self.ahora)):
            parche = parches_motores.parchear(objeto, atributo, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def medir(self, ident, spec, motor, **_):
        self.medidas.append(motor)
        self.consta(motor, self.estados[motor])
        return {"estado": "medido", "vision": {"estado": self.estados[motor], "aciertos": 1, "total": 24}}

    def aplicar(self, _ident, motor, *_, **__):
        self.aplicados.append(motor)
        self.elegido = motor
        return {"estado": "aplicado"}

    def ventana(self, medir=None, horas=24, ventana_fn=lambda clave: {"ok": True}):
        """Una noche después: qué motores mide la ventana y cómo acaba cada caso."""
        self.ahora += horas * 3600
        self.medidas.clear()
        salida = pp.ejecutar_plan(
            parar=lambda: {"ok": True}, ventana_fn=ventana_fn, avisar_fn=lambda *a: None,
            informe_fn=lambda s: None, correr=lambda clave, caso: cm.ejecutar_caso(
                caso, medir_fn=medir or self.medir, avisar_fn=lambda *a: None, chats_fn=lambda: [],
                aplicar_fn=self.aplicar, contexto_fn=lambda _ident, _spec, _motor, contexto: contexto))
        return list(self.medidas), [c["resultado"] for c in salida["casos"]]

    def programar(self):
        return cm.programar_vision()

    def persona(self, accion):
        """Lo que hace `modelos-control pruebas <accion>`."""
        clave = "comparativa:ojo"
        getattr(pp, accion)(clave)
        self.assertTrue(getattr(cm, f"{accion}_caso")(clave))


class TestVentanas(Ventanas):
    def test_la_prueba_se_repite_con_cada_version_y_cambia_de_motor(self):
        self.assertEqual(self.programar(), ["comparativa:ojo"])
        self.assertEqual(self.ventana(), (["viejo", "nuevo"], ["medido"]))
        self.assertEqual(self.aplicados, ["nuevo"])
        self.assertEqual((self.programar(), self.ventana()), ([], ([], [])))
        self.activar("viejo", "2.0")
        self.assertEqual(self.programar(), ["comparativa:ojo"])
        self.assertEqual(self.ventana()[0], ["viejo"])
        self.assertEqual((self.aplicados, cm.casos()), (["nuevo"], {}))   # el que está en uso ve: no hay nada que decidir

    def test_una_prueba_a_medias_no_tapa_la_comparativa_que_la_sigue(self):
        self.estados["viejo"] = pv.SIN_DATO
        self.programar()
        self.ventana()
        self.assertEqual(self.programar(), [])   # «viejo» sigue sin dato, pero acaba de probarse
        self.assertNotIn("solo_vision", cm.casos()["comparativa:ojo"])
        self.assertEqual(self.ventana(), (["viejo", "nuevo"], ["medido"]))

    def test_lo_descartado_no_vuelve_hasta_otra_version_del_descartado(self):
        cm.programar("ojo", "prueba")
        self.ventana(lambda *a, **k: {"estado": "medido", "celdas": {}, "vision": {"estado": pv.SIN_DATO}})
        self.persona("descartar")
        for _ in range(3):
            self.assertEqual((self.programar(), cm.programar("ojo", "otra pasada"), self.ventana()), ([], None, ([], [])))
        self.activar("nuevo", "2.0")
        self.assertEqual(self.programar(), ["comparativa:ojo"])
        self.assertEqual(cm.casos()["comparativa:ojo"]["motores"], ["nuevo"])
        self.assertEqual(self.ventana()[0], ["nuevo"])

    def test_lo_descartado_vuelve_si_lo_pide_la_persona(self):
        for pedir in (lambda: self.persona("reintentar"), lambda: cm.programar("ojo", "petición manual", pedida=True)):
            cm.programar("ojo", "prueba", pedida=True)
            self.persona("descartar")
            self.assertEqual(self.ventana(), ([], []))
            pedir()
            self.assertEqual(self.ventana()[0], ["viejo", "nuevo"])

    def test_descartar_a_medias_de_una_version_no_descarta_a_otro_motor(self):
        self.consta("viejo", pv.APTO)
        self.programar()
        self.persona("descartar")   # solo «nuevo» 1.0
        self.activar("viejo", "2.0")
        self.assertEqual(self.programar(), ["comparativa:ojo"])
        self.assertEqual(cm.casos()["comparativa:ojo"]["motores"], ["viejo"])

    def test_lo_que_falla_por_el_entorno_no_gasta_intentos_ni_se_repite_seguido(self):
        poca = lambda *a, **k: cm.medir_motor(*a, memoria_fn=lambda: {"disponible_gib": 1},   # noqa: E731
                                              almacenamiento_conectado_fn=lambda: True, **k)
        self.programar()
        for _ in range(pv.INTENTOS + pp.MAX_INTENTOS):
            self.assertEqual(self.ventana(poca)[1], ["aplazado"])
            self.assertEqual(self.ventana(poca, horas=0)[1], [])
        self.assertTrue(pv.pendiente("ojo", self.spec(), "nuevo"))
        self.assertEqual(self.ventana(), (["viejo", "nuevo"], ["medido"]))

    def test_con_otra_prueba_en_marcha_se_aplaza(self):
        self.programar()
        with motores_prueba.turno() as ocupado:
            self.assertIsNone(ocupado)
            self.assertEqual(self.ventana(), ([], ["aplazado"]))
        self.assertTrue(pv.pendiente("ojo", self.spec(), "nuevo"))

    def test_una_carga_de_la_persona_cierra_la_ventana(self):
        self.programar()

        def cancelada(ident, spec, motor, **_):
            self.medidas.append(motor)
            return {"estado": "cancelada", "ajeno": True, "cancelada": True, "motivo": "se canceló para cargar un modelo"}

        self.assertEqual(self.ventana(cancelada), (["viejo"], ["aplazado"]))   # no arranca el siguiente motor
        self.assertEqual(self.ventana(), (["viejo", "nuevo"], ["medido"]))

    def test_la_prueba_corta_pide_y_arranca_con_su_contexto(self):
        grande = {**self.spec(), "pesos_gib": 8, "kv_kib_por_token": 64, "contexto_max": 262144}
        with mock.patch.object(cm, "catalogo", lambda: {"ojo": grande}):
            self.programar()
            caso = cm.casos()["comparativa:ojo"]
            self.assertEqual(caso["pico_gib"], cm.estimado_gib(grande, 4096))
            arrancadas = []
            cm.ejecutar_caso(caso, avisar_fn=lambda *a: None, chats_fn=lambda: [], medir_fn=lambda *a, **k: cm.medir_motor(
                *a, memoria_fn=lambda: {"disponible_gib": 30}, almacenamiento_conectado_fn=lambda: True,
                arrancar=lambda spec, *_: arrancadas.append(spec) or subprocess.Popen(["/usr/bin/false"]), **k))
        self.assertEqual([(s["contexto"], s["parallel_slots"]) for s in arrancadas], [(4096, 1)] * 2)


class TestVigilante(Ventanas):
    """La pasada de verdad de `modelos-vigilante` en un Mac de 32 GB, donde no cabe el contexto máximo del modelo."""

    def setUp(self):
        super().setUp()
        cargador = importlib.machinery.SourceFileLoader("modelos_vigilante_vision", str(LIB / "bin" / "modelos-vigilante"))
        self.vigilante = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        cargador.exec_module(self.vigilante)
        self.versiones, self.total, self.libre = {"viejo": "1.0", "nuevo": "1.0"}, 32, 26.0
        for atributo, valor in (("VERSIONES", os.path.join(self.tmp, "versiones.json")),
                                ("CAMBIOS", os.path.join(self.tmp, "cambios.json")),
                                ("AVISOS", os.path.join(self.tmp, "avisos-cm.json")),
                                ("almacenamiento_conectado", lambda: True),
                                ("versiones_actuales", lambda *_: dict(self.versiones))):
            parche = mock.patch.object(cm, atributo, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def spec(self, elegido="viejo", **extra):
        return super().spec(elegido, **{"pesos_gib": 8, "kv_kib_por_token": 64, "contexto_max": 262144, **extra})

    def programar(self):
        self.vigilante.vigilar_comparativas({"avisos": {}})
        return [c for c, caso in cm.casos().items() if caso.get("solo_vision")]

    def actualizar(self, motor, version):
        self.activar(motor, version)
        self.versiones[motor] = version

    def ventana(self, *args, **kwargs):
        return super().ventana(*args, **{"ventana_fn": self.cabe, **kwargs})

    def cabe(self, clave):
        plan = pp.plan_vivo()
        return pp.ventana({"disponible_gib": self.libre, "total_gib": self.total, "wired_gib": 3, "margen_gib": 2},
                          casos=[clave] if isinstance(clave, str) else clave, plan=plan)

    def test_una_version_nueva_se_prueba_y_se_elige_aunque_no_quepa_la_comparativa(self):
        self.estados = {"viejo": pv.NO_APTO, "nuevo": pv.NO_APTO}
        self.programar()
        self.ventana()
        self.assertEqual((self.aplicados, cm.casos()), ([], {}))
        self.estados["nuevo"] = pv.APTO
        self.actualizar("nuevo", "2.0")
        for _ in range(3):
            self.assertEqual(self.programar(), ["comparativa:ojo"])
        self.assertEqual(self.ventana(), (["nuevo"], ["medido"]))
        self.assertEqual(self.aplicados, ["nuevo"])

    def test_la_comparativa_de_la_version_nueva_espera_a_la_prueba_con_su_propia_memoria(self):
        for motor in ("viejo", "nuevo"):
            self.estados[motor] = pv.APTO
            self.consta(motor, pv.APTO)
        self.programar()   # línea base
        self.actualizar("nuevo", "2.0")
        self.assertEqual(self.programar(), ["comparativa:ojo"])
        corta = pp.memoria_de_arranque(cm.casos()["comparativa:ojo"])
        self.assertEqual(self.ventana()[0], ["nuevo"])
        self.assertEqual(self.programar(), [])
        completa = cm.casos()["comparativa:ojo"]
        self.assertEqual((completa["motivo"], completa["motores"]), ("nuevo 1.0→2.0", ["viejo", "nuevo"]))
        self.assertLess(corta, self.libre)
        self.assertGreater(pp.memoria_de_arranque(completa), self.libre)
        self.assertEqual(self.ventana()[0], [])
        self.total, self.libre = 64, 58.0   # el mismo caso en un Mac de 64 GB
        self.assertEqual(self.ventana()[0], ["viejo", "nuevo"])

    def test_una_comparativa_que_no_cabe_no_frena_los_reintentos_de_la_prueba(self):
        self.estados = {"viejo": pv.APTO, "nuevo": pv.SIN_DATO}
        for motor in self.estados:
            self.consta(motor, pv.APTO)
        self.programar()   # línea base
        self.actualizar("nuevo", "2.0")
        self.programar()
        self.assertEqual(self.ventana()[0], ["nuevo"])
        self.assertEqual(self.programar(), [])   # acaba de probarse
        self.estados["nuevo"] = pv.APTO
        self.assertEqual(self.ventana()[0], [])   # la completa no cabe
        self.assertEqual(self.programar(), ["comparativa:ojo"])
        self.assertEqual(self.ventana()[0], ["nuevo"])
        self.assertEqual((self.programar(), cm.casos()["comparativa:ojo"]["motivo"]), ([], "nuevo 1.0→2.0"))


class TestCancelar(Base):
    """Una carga de verdad cierra la prueba aunque el motor haya sustituido al proceso que lo lanzó."""

    MOTOR = ("import http.server, json, signal, sys\n"
             "class M(http.server.BaseHTTPRequestHandler):\n"
             "    def do_GET(s): s.send_response(200); s.end_headers(); s.wfile.write(b'{\"data\": [1]}')\n"
             "    def do_POST(s): open(sys.argv[2], 'a').close(); signal.pause()\n"
             "signal.signal(signal.SIGTERM, lambda *a: sys.exit(int(sys.argv[3])))\n"
             "http.server.HTTPServer(('127.0.0.1', int(sys.argv[1])), M).serve_forever()\n")

    def cancelar(self):
        cargador = importlib.machinery.SourceFileLoader("mcode_servidor_vision", str(LIB / "bin" / "mcode-servidor"))
        servidor = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        cargador.exec_module(servidor)
        return servidor._cancelar_prueba_de_motor

    def test_la_comparativa_cede_y_no_anota_nada(self):
        cancelar = self.cancelar()
        for codigo in ("143", "0"):
            with self.subTest(codigo=codigo):
                preguntado = os.path.join(self.tmp, f"preguntado-{codigo}")

                def arrancar(spec, ident, motor, puerto, ruta):
                    # Como mcode-servidor: `--probar-spec` está en la orden hasta que el motor lo sustituye.
                    orden = ["exec", sys.executable, "-c", shlex.quote(self.MOTOR), str(puerto), preguntado, codigo]  # noqa: B023
                    return subprocess.Popen(["/bin/sh", "-c", " ".join(orden), "--probar-spec"], start_new_session=True)

                def persona():
                    while not os.path.exists(preguntado):  # noqa: B023
                        time.sleep(0.05)
                    cancelar()

                hilo = threading.Thread(target=persona)
                hilo.start()
                r = cm.medir_motor("ojo", self.spec(), "nuevo", contextos=(4096,), concurrencia=(), arrancar=arrancar,
                                   memoria_fn=lambda: {"disponible_gib": 60}, almacenamiento_conectado_fn=lambda: True,
                                   dormir=lambda s: time.sleep(0.1), anotar_fn=lambda *a: None)
                hilo.join()
                self.assertEqual((r["estado"], r.get("cancelada")), ("cancelada", True))
                self.assertFalse(os.path.exists(pv.RESULTADOS))
                self.assertFalse(os.path.exists(motores_prueba.PRUEBA_EN_CURSO))

    def test_un_pid_reutilizado_no_se_toca(self):
        ajeno = subprocess.Popen(["/bin/sleep", "30"], start_new_session=True)
        self.addCleanup(ajeno.wait)
        self.addCleanup(ajeno.kill)
        motores_prueba.marcar(ajeno, "nuevo", "ojo", 1)
        marca = json.loads(Path(motores_prueba.PRUEBA_EN_CURSO).read_text())
        Path(motores_prueba.PRUEBA_EN_CURSO).write_text(json.dumps({**marca, "inicio": marca["inicio"] - 1}))
        self.cancelar()()
        self.assertIsNone(ajeno.poll())
        self.assertFalse(os.path.exists(motores_prueba.PRUEBA_EN_CURSO))


class TestAlProbarUnMotor(Base):
    def test_lo_probado_antes_de_instalar_la_version_vale_para_relevar(self):
        final = os.path.join(self.tmp, "nuevo", "2.0")
        os.rename(final, final + ".incoming")
        servidor, _ = self.servidor("ve")
        with mock.patch.object(motores_prueba, "_apagar"), mock.patch.object(motores_prueba, "cancelada", lambda *a: False), \
                mock.patch.object(motores_prueba.causas_ajenas.Vigia, "atiende", return_value=True):
            estado, detalle, _ = motores_prueba._ejecutar_en(
                ["/bin/sleep", "20"], "ojo", self.spec(), "nuevo",
                os.path.join(final + ".incoming", "bin", "nuevo"), servidor.server_port, 8)
        self.assertEqual(estado, "ok")
        self.assertIn("imágenes: 24 de 24", detalle)
        os.rename(final + ".incoming", final)
        self.activar("nuevo", "2.0")
        self.assertTrue(pv.elegible("ojo", self.spec(), "nuevo"))

        def suspende(_ident, _spec, motor, **_):
            self.consta(motor, pv.NO_APTO)
            return {"estado": "medido", "vision": {"estado": pv.NO_APTO, "aciertos": 3, "total": 24}}

        catalogo, aplicar = {"ojo": self.spec()}, mock.Mock(return_value={"estado": "aplicado"})
        cm.programar_vision(catalog=catalogo)
        cm.ejecutar_caso(cm.casos()["comparativa:ojo"], catalog=catalogo, medir_fn=suspende, aplicar_fn=aplicar,
                         avisar_fn=lambda *a: None, chats_fn=lambda: [], contexto_fn=lambda *a: a[-1])
        self.assertEqual([ll.args[1] for ll in aplicar.call_args_list], ["nuevo"])
        self.assertEqual(cm.casos(), {})


if __name__ == "__main__":
    unittest.main()
