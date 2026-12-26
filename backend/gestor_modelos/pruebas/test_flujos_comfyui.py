"""Flujos oficiales de ComfyUI: se convierten como lo hace su interfaz, dicen qué necesitan y se usan como una plantilla más."""
# portabilidad: fixture sintético — pesos vacíos y planes inventados dentro del entorno aislado
from __future__ import annotations

import copy
import json
import os
import shutil
import unittest
from unittest import mock

from gestor_modelos import componentes, creacion_banco, eleccion_generacion, flujos_comfyui, generar, generar_recursos, generar_validacion, idioma, motores, rutas, util
from gestor_modelos.conversor_flujos import NoConvertible, convertir, es_cable
from gestor_modelos.pruebas import _parches_motores as parches_motores

with open(os.path.join(os.path.dirname(__file__), "fixtures", "flujos_comfyui_0493.json"), encoding="utf-8") as _f:
    MUESTRA = json.load(_f)
FLUX, ACE, VOZ_A_VIDEO = "flux_schnell_full_text_to_image", "audio_ace_step1_5_xl_sft", "video_humo"
PNG = b"\x89PNG\r\n\x1a\n" + bytes(24)
WAV = b"RIFF\x24\x00\x00\x00WAVEfmt " + bytes(24)


def _iguales(a, b) -> bool:
    try:
        return a == b or abs(float(a) - float(b)) < 1e-9
    except (TypeError, ValueError):
        return False


class Conversor(unittest.TestCase):
    def test_da_lo_mismo_que_la_interfaz_de_comfyui(self):
        for nombre, esperado in copy.deepcopy(MUESTRA["interfaz"]).items():
            with self.subTest(nombre):
                grafo = convertir(copy.deepcopy(MUESTRA["flujos"][nombre]), MUESTRA["fichas"])
                self.assertEqual(set(grafo), set(esperado))
                for i, nodo in esperado.items():
                    self.assertEqual(grafo[i]["class_type"], nodo["class_type"])
                    nodo["inputs"].pop("compare_view", None)   # control de la vista previa de la interfaz: no entra en el cálculo
                    self.assertEqual(set(grafo[i]["inputs"]), set(nodo["inputs"]), nodo["class_type"])
                    for k, v in nodo["inputs"].items():
                        self.assertTrue(_iguales(grafo[i]["inputs"][k], v), f"{i} {nodo['class_type']}.{k}")

    def test_un_subgrafo_que_se_contiene_a_si_mismo_no_se_despliega_sin_fin(self):
        ciclo = {"id": "s", "nodes": [{"id": 1, "type": "s"}], "links": [], "inputs": [], "outputs": []}
        with self.assertRaises(NoConvertible):
            convertir({"nodes": [{"id": 1, "type": "s"}], "links": [], "definitions": {"subgraphs": [ciclo]}}, MUESTRA["fichas"])


class ConComfyUI(unittest.TestCase):
    """Un ComfyUI instalado de mentira: su versión, las fichas de sus nodos y su paquete de flujos."""

    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.raiz = os.path.join(rutas.ESTADO, "comfyui-de-prueba")
        self.flujos = os.path.join(self.raiz, "templates")
        os.makedirs(self.flujos)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.publicar({**MUESTRA["flujos"], "api_de_pago": {"nodes": []}})
        util.guardar_json(os.path.join(self.flujos, "index.json"), [{"title": "Image", "templates": [
            {"name": n, "title": f"Title {n}", "description": "d", "mediaType": "image", "usage": 3}
            for n in (*MUESTRA["flujos"], "api_de_pago")]}])
        util.guardar_json(os.path.join(self.flujos, "index.es.json"), [{"title": "Imagen", "templates": [
            {"name": n, "title": f"Título {n}"} for n in MUESTRA["flujos"]]}])
        self.version = "v0.49.3"
        for objeto, nombre, valor in (
                (motores, "version_instalada", lambda _: self.version),
                (componentes, "plantillas_oficiales", lambda *_: (self.flujos, "0.1.165")),
                (idioma, "resolver", lambda *_: "es")):
            p = parches_motores.parchear(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        util.guardar_json(rutas.estado(flujos_comfyui.FICHAS), {"comfyui": self.version, "nodos": MUESTRA["fichas"]})
        for nombre in (flujos_comfyui.FICHAS, flujos_comfyui.VEREDICTOS, componentes.ARCHIVO):
            self.addCleanup(lambda n=nombre: os.path.exists(rutas.estado(n)) and os.unlink(rutas.estado(n)))
        self.addCleanup(shutil.rmtree, rutas.estado(flujos_comfyui.IMPORTADOS), True)

    def publicar(self, flujos):
        for nombre, flujo in flujos.items():
            util.guardar_json(os.path.join(self.flujos, nombre + ".json"), flujo)

    def pedir(self, orden, nombre):
        return orden({"version_contrato": 1, "flujo": nombre})

    def cambiar(self, nombre, cambio):
        flujo = copy.deepcopy(MUESTRA["flujos"][nombre])
        grafos = [flujo, *(flujo.get("definitions") or {}).get("subgraphs", [])]
        for grafo in grafos:
            for nodo in grafo["nodes"]:
                cambio(nodo)
        self.publicar({nombre: flujo})

    def instalar(self, plantilla):
        inventario = []
        for regla in plantilla["componentes"].values():
            nombre = regla["oficiales"][0]
            inventario.append({"id": f"{regla['carpeta']}/{nombre}", "archivo": nombre, "carpeta": regla["carpeta"],
                               "motor": "comfyui", "nombre": nombre, "bytes": 10, "sha256": "a" * 64, "familia": None, "marcas": {}})
        for objetivo, nombre, valor in (
                (generar, "recursos", lambda *_, **__: inventario),
                (generar_recursos, "recursos", lambda *_, **__: inventario),
                (generar_validacion, "recursos", lambda *_, **__: inventario),
                (generar_validacion, "_enlazar_cache", lambda r: r)):
            p = mock.patch.object(objetivo, nombre, valor)
            p.start()
            self.addCleanup(p.stop)


class Catalogo(ConComfyUI):
    def test_ensena_los_oficiales_en_el_idioma_de_la_app_y_nunca_los_de_pago(self):
        c = flujos_comfyui.catalogo()
        self.assertEqual({f["flujo"] for f in c["flujos"]}, set(MUESTRA["flujos"]))
        flux = next(f for f in c["flujos"] if f["flujo"] == FLUX)
        self.assertEqual((flux["titulo"], flux["seccion"], flux["tipo"], flux["modo"], flux["motivo"], flux["importado"]),
                         (f"Título {FLUX}", "Imagen", "imagen", "txt2img", None, False))

    def test_dice_por_que_no_se_puede_cada_uno(self):
        def otro(nodo):
            if nodo["type"] == "KSampler":
                nodo["type"] = "NodoDeOtro"
        self.cambiar(FLUX, otro)
        flux = next(f for f in flujos_comfyui.catalogo()["flujos"] if f["flujo"] == FLUX)
        self.assertEqual(flux["plantilla"], flujos_comfyui.identificador(FLUX), "el que figura en las recetas")
        self.assertEqual(flux["motivo"]["codigo"], "nodo_ajeno")
        self.assertIn("NodoDeOtro", flux["motivo"]["texto"])

    def test_un_flujo_con_nodos_de_pago_no_se_importa(self):
        nodos = copy.deepcopy(MUESTRA["fichas"])
        nodos["KSampler"]["api_node"] = True
        util.guardar_json(rutas.estado(flujos_comfyui.FICHAS), {"comfyui": self.version, "nodos": nodos})
        flux = next(f for f in flujos_comfyui.catalogo()["flujos"] if f["flujo"] == FLUX)
        self.assertEqual(flux["motivo"]["codigo"], "nube")
        self.assertIn("KSampler", flux["motivo"]["texto"])
        self.assertEqual(self.pedir(flujos_comfyui.importar, FLUX)["error"]["codigo"], "nube")
        self.assertFalse(os.path.isdir(rutas.estado(flujos_comfyui.IMPORTADOS)))

    def test_un_peso_sin_origen_oficial_no_se_puede_descargar(self):
        def sin_origen(nodo):
            nodo.pop("properties", None)
        self.cambiar(FLUX, sin_origen)
        r = self.pedir(flujos_comfyui.analizar, FLUX)
        self.assertEqual((r["motivo"]["codigo"], r["uso"]), ("sin_origen", None))
        self.assertIn(".safetensors", r["motivo"]["texto"])
        self.assertEqual(self.pedir(flujos_comfyui.importar, FLUX)["error"]["codigo"], "sin_origen")

    def test_un_modelo_con_carpeta_nombre_u_origen_peligrosos_no_se_acepta(self):
        for campo, valor in (("directory", "../../fuera"), ("directory", "/tmp"), ("name", "../fuera.safetensors"),
                             ("url", "https://example.com/org/repo/resolve/main/peso.safetensors"),
                             ("url", "https://huggingface.co/org/repo/resolve/main/../../peso.safetensors")):
            def peligroso(nodo, campo=campo, valor=valor):
                for modelo in (nodo.get("properties") or {}).get("models") or []:
                    modelo[campo] = valor
            with self.subTest(campo=campo, valor=valor):
                self.cambiar(FLUX, peligroso)
                self.assertEqual(self.pedir(flujos_comfyui.importar, FLUX)["error"]["codigo"], "sin_origen")
                self.assertFalse(os.path.isdir(rutas.estado(flujos_comfyui.IMPORTADOS)))

    def test_los_veredictos_se_recuerdan_hasta_que_cambia_comfyui(self):
        flujos_comfyui.catalogo()
        with mock.patch.object(flujos_comfyui, "plantilla_de") as leer:
            flujos_comfyui.catalogo()
            self.assertFalse(leer.called)
            self.version = "v0.50.0"
            leer.side_effect = flujos_comfyui.NoSePuede("incompleto", "x")
            with mock.patch.object(flujos_comfyui, "fichas", return_value=MUESTRA["fichas"]):
                c = flujos_comfyui.catalogo()
        self.assertEqual({f["motivo"]["codigo"] for f in c["flujos"]}, {"incompleto"})

    def test_sin_comfyui_se_dice_que_hay_que_instalarlo(self):
        self.version = None
        self.assertEqual(flujos_comfyui.catalogo()["error"]["codigo"], "sin_motor")

    def test_comfyui_a_medio_actualizar_se_dice_y_no_es_un_error_interno(self):
        os.unlink(rutas.estado(flujos_comfyui.FICHAS))   # versión nueva: hay que preguntarle por sus nodos, y no tiene Python
        self.assertEqual(flujos_comfyui.catalogo()["error"]["codigo"], "sin_nodos")

    def test_solo_flujos_del_paquete_instalado(self):
        for nombre in ("../index", "api_de_pago", "no_existe", "index"):
            self.assertEqual(self.pedir(flujos_comfyui.analizar, nombre)["motivo"]["codigo"], "no_existe", nombre)
        os.symlink(os.path.join(self.flujos, FLUX + ".json"), os.path.join(self.flujos, "enlace.json"))
        self.assertEqual(self.pedir(flujos_comfyui.analizar, "enlace")["motivo"]["codigo"], "no_existe")
        for datos in (None, {}, {"version_contrato": 1, "flujo": 3}, {"version_contrato": 1, "flujo": FLUX, "ruta": "/x"}):
            self.assertEqual(flujos_comfyui.importar(datos)["error"]["codigo"], "entrada")


class Analisis(ConComfyUI):
    def test_un_flujo_de_imagen_dice_sus_textos_parametros_y_piezas(self):
        r = self.pedir(flujos_comfyui.analizar, FLUX)
        self.assertTrue(r["uso"]["prompt"].startswith("Create a 3D"))
        self.assertEqual((r["uso"]["negativo"], r["uso"]["letra"], r["uso"]["entradas"]), (None, None, []))
        self.assertEqual(set(r["uso"]["parametros"]), {"seed", "ancho", "alto"})
        self.assertEqual({p["carpeta"] for p in r["piezas"]}, {"diffusion_models", "text_encoders", "vae"})
        self.assertTrue(all(p["repo"] and not p["instalada"] for p in r["piezas"]))
        self.assertIsNone(r["importado"])

    def test_la_musica_separa_estilo_y_letra(self):
        uso = self.pedir(flujos_comfyui.analizar, ACE)["uso"]
        self.assertTrue(uso["letra"].startswith("[Intro"))
        self.assertTrue(uso["prompt"].startswith("A lush neo-soul"))

    def test_un_video_con_voz_pide_imagen_y_audio(self):
        r = self.pedir(flujos_comfyui.analizar, VOZ_A_VIDEO)
        self.assertEqual((r["tipo"], r["modo"], r["uso"]["entradas"]), ("video", "img2vid", ["imagen", "audio"]))
        self.assertIn("fotogramas", r["uso"]["parametros"])

    def test_cada_hueco_del_grafo_tiene_quien_lo_rellene(self):
        for nombre, flujo in MUESTRA["flujos"].items():
            with self.subTest(nombre):
                p = flujos_comfyui.plantilla_de(nombre, nodos=MUESTRA["fichas"], flujo=copy.deepcopy(flujo))
                self.assertRegex(p["id"], generar.ID_PLANTILLA)
                self.assertIn(p["modo"], generar.TIPOS_ETAPA[p["tipo"]])
                huecos = {v[1:] for n in p["grafo"].values() for v in n["inputs"].values()
                          if isinstance(v, str) and v.startswith("$")}
                declarados = {*p["componentes"], *p["entradas_requeridas"], *p["parametros"], "prefijo"}
                declarados |= {k for k, si in (("prompt", "requiere_prompt"), ("negativo", "admite_negativo"),
                                               ("letra", "admite_letra")) if p[si]}
                self.assertEqual(huecos, declarados)
                self.assertTrue(all(v[0] in p["grafo"] for n in p["grafo"].values() for v in n["inputs"].values() if es_cable(v)))


class Importar(ConComfyUI):
    def test_importar_es_idempotente_y_guarda_otra_version_si_comfyui_cambia_el_flujo(self):
        primera = self.pedir(flujos_comfyui.importar, FLUX)["importado"]
        self.assertEqual((primera["version"], primera["al_dia"], primera["lote"]), (1, True, f"flujo:{primera['id']}"))
        self.assertEqual(self.pedir(flujos_comfyui.importar, FLUX)["importado"], primera)
        self.assertTrue(next(f for f in flujos_comfyui.catalogo()["flujos"] if f["flujo"] == FLUX)["importado"])
        self.assertEqual(os.stat(flujos_comfyui._archivo(primera["id"], 1)).st_mode & 0o777, 0o600)

        def mas_ancho(nodo):
            if nodo["type"] == "EmptySD3LatentImage":
                nodo["widgets_values"][0] = 768
                nodo.pop("widgets_values_named", None)
        self.cambiar(FLUX, mas_ancho)
        self.assertFalse(self.pedir(flujos_comfyui.analizar, FLUX)["importado"]["al_dia"])
        self.assertEqual(self.pedir(flujos_comfyui.importar, FLUX)["importado"]["version"], 2)
        # Lo que se encoló con la versión anterior sigue teniendo su plantilla.
        self.assertEqual(generar.plantilla_guardada(primera["id"], 1)["parametros"]["ancho"]["defecto"], 1024)
        self.assertEqual(generar.plantilla_guardada(primera["id"], 2)["parametros"]["ancho"]["defecto"], 768)

    def test_quitar_lo_olvida(self):
        ident = self.pedir(flujos_comfyui.importar, FLUX)["importado"]["id"]
        self.assertIsNone(self.pedir(flujos_comfyui.quitar, FLUX)["importado"])
        self.assertIsNone(generar.plantilla_guardada(ident, 1))
        self.assertIsNone(self.pedir(flujos_comfyui.quitar, FLUX)["error"])

    def test_solo_se_lee_lo_que_guardo_brida(self):
        ident = self.pedir(flujos_comfyui.importar, FLUX)["importado"]["id"]
        for pedido, version in ((ident, 9), (ident, "1"), ("flujo-../../x", 1), ("flujo-x", 1), (None, None)):
            self.assertIsNone(generar.plantilla_guardada(pedido, version))
        util.guardar_json(flujos_comfyui._archivo(ident, 1), {"id": "flujo-otro-aaaaaa", "version": 1, "motor": "comfyui"})
        self.assertIsNone(generar.plantilla_guardada(ident, 1))


class Descargar(ConComfyUI):
    def planificador(self, licencia="apache-2.0", bytes_=1024 ** 3):
        self.pedidos = []

        def planificar(entrada):
            self.pedidos.append(entrada)
            return {"estado": "listo", "plan_id": f"p{len(self.pedidos)}", "huella": f"h{len(self.pedidos)}",
                    "licencia_hf": {"id": licencia}, "acceso": {"gated": False},
                    "destino": {"bytes_necesarios": bytes_, "bytes_disponibles": 10 ** 15}, "archivos": [{"sha256": "d" * 64}]}
        return planificar

    def lote(self, ident, **k):
        return componentes.componentes({"version_contrato": 1, "lote": f"flujo:{ident}"}, planificar=self.planificador(**k))

    def test_lo_que_falta_va_en_una_sola_confirmacion_con_la_licencia_que_declara_cada_repo(self):
        ident = self.pedir(flujos_comfyui.importar, FLUX)["importado"]["id"]
        r = self.lote(ident)
        self.assertEqual((r["estado"], r["titulo"], r["bytes"]), ("preparado", f"Título {FLUX}", 4 * 1024 ** 3))
        self.assertTrue(all(p["archivo"].endswith(".safetensors") and p["componente_comfyui"] for p in self.pedidos))
        self.assertTrue(r["confirmacion"]["huella"].startswith("sha256:"))
        self.assertTrue(all(c["licencia"].startswith("apache-2.0 · ") and c["uso_comercial"] == "libre" for c in r["condiciones"]))
        self.assertIsNone(r["aviso"])
        sin_declarar = self.lote(ident, licencia=None)["condiciones"][0]
        self.assertEqual(sin_declarar["uso_comercial"], "desconocido")
        self.assertIn("sin licencia declarada", sin_declarar["licencia"])

    def test_avisa_si_la_memoria_del_mac_no_llega(self):
        ident = self.pedir(flujos_comfyui.importar, FLUX)["importado"]["id"]
        self.assertIn("memoria", self.lote(ident, bytes_=2 ** 42)["aviso"])

    def test_hay_que_importarlo_antes(self):
        r = componentes.componentes({"version_contrato": 1, "lote": f"flujo:{flujos_comfyui.identificador(FLUX)}"})
        self.assertEqual(r["error"], {"codigo": "entrada", "mensaje": idioma.texto("flujo_sin_importar")})

    def test_con_todo_instalado_no_falta_nada(self):
        ident = self.pedir(flujos_comfyui.importar, FLUX)["importado"]["id"]
        self.instalar(flujos_comfyui.ultima(ident))
        self.assertEqual(componentes.componentes({"version_contrato": 1, "lote": f"flujo:{ident}"})["estado"], "completo")
        self.assertTrue(all(p["instalada"] for p in self.pedir(flujos_comfyui.analizar, FLUX)["piezas"]))


class Generar(ConComfyUI):
    def importado(self, nombre):
        p = flujos_comfyui.ultima(self.pedir(flujos_comfyui.importar, nombre)["importado"]["id"])
        return p, {"version_contrato": 1, "tipo": p["tipo"], "modo": p["modo"], "motor_id": "comfyui",
                   "plantilla": {"id": p["id"], "version": p["version"]}}

    def entrada(self, nombre, contenido):
        carpeta = os.path.join(rutas.GENERACIONES, "entradas")
        os.makedirs(carpeta, exist_ok=True)
        ruta = os.path.join(carpeta, nombre)
        with open(ruta, "wb") as f:
            f.write(contenido)
        self.addCleanup(os.unlink, ruta)
        return ruta

    def test_la_peticion_llena_el_grafo_del_flujo(self):
        p, peticion = self.importado(FLUX)
        self.instalar(p)
        receta, plantilla, _ = generar.validar({**peticion, "prompt": "un faro", "parametros": {"ancho": 768, "seed": 7}})
        self.assertEqual(receta["plantilla"]["sha256"], plantilla["sha256"])
        grafo = generar.grafo_comfyui(plantilla, receta, "carpeta/salida")
        valores = [v for n in grafo.values() for v in n["inputs"].values()]
        self.assertFalse([v for v in valores if isinstance(v, str) and v.startswith("$")])
        for v in ("un faro", 768, 7, "carpeta/salida", p["componentes"]["pieza_1"]["oficiales"][0]):
            self.assertIn(v, valores)

    def test_se_propone_por_su_nombre_y_nunca_solo(self):
        p, _ = self.importado(FLUX)
        self.instalar(p)
        with parches_motores.parchear(motores, "binario", lambda motor: f"/motores/{motor}"):
            d = eleccion_generacion.proponer({"version_contrato": 1, "flujo": p["id"], "prompt": "un faro", "ancho": 768})
            self.assertEqual((d["error"], d["impedimento"], d["sin_efecto"]), (None, None, []))
            self.assertEqual((d["plantilla"]["id"], d["peticion"]["parametros"]["ancho"]), (p["id"], 768))
            self.assertEqual(generar.validar(d["peticion"])[0]["prompt"], "un faro")
            solo = eleccion_generacion.proponer({"version_contrato": 1, "tipo": p["tipo"], "modo": p["modo"], "prompt": "un faro"})
        self.assertNotEqual((solo["plantilla"] or {}).get("id"), p["id"])
        self.pedir(flujos_comfyui.quitar, FLUX)
        self.assertEqual(eleccion_generacion.proponer({"version_contrato": 1, "flujo": p["id"]})["impedimento"],
                         idioma.texto("flujo_sin_importar"))

    def test_lo_que_falta_al_proponerlo_se_dice_por_su_nombre(self):
        p, _ = self.importado(VOZ_A_VIDEO)
        self.instalar(p)
        with parches_motores.parchear(motores, "binario", lambda motor: f"/motores/{motor}"):
            pedido = {"version_contrato": 1, "flujo": p["id"], "prompt": "habla"}
            self.assertEqual(eleccion_generacion.proponer(pedido)["impedimento"], idioma.texto("generar_falta_imagen"))
            with mock.patch.object(eleccion_generacion, "ruta_de", lambda ident, clase: self.partida[clase]):
                self.partida = {"imagen": self.entrada("i.png", PNG), "audio": self.entrada("a.wav", WAV)}
                d = eleccion_generacion.proponer({**pedido, "entradas": {"imagen": "ab12cd34", "audio": "ef56ab78"}})
                self.assertEqual([e["rol"] for e in d["peticion"]["entradas"]], p["entradas_requeridas"])
                with mock.patch.object(generar, "recursos", lambda *_, **__: []), \
                        mock.patch.object(generar_recursos, "recursos", lambda *_, **__: []), \
                        mock.patch.object(generar_validacion, "recursos", lambda *_, **__: []):
                    falta = eleccion_generacion.proponer({**pedido, "entradas": {"imagen": "ab12cd34", "audio": "ef56ab78"}})
                    self.assertIn(p["descripcion"], falta["impedimento"])
                    self.assertIn("flujo_descargar", falta["impedimento"])

    def test_cada_entrada_se_comprueba_por_lo_que_es(self):
        p, peticion = self.importado(VOZ_A_VIDEO)
        self.instalar(p)
        imagen, audio = self.entrada("i.png", PNG), self.entrada("a.wav", WAV)
        peticion["prompt"] = "habla"
        receta, _, _ = generar.validar({**peticion, "entradas": [{"rol": "imagen", "ruta": imagen}, {"rol": "audio", "ruta": audio}]})
        self.assertEqual({e["rol"]: e["mime"] for e in receta["entradas"]}, {"imagen": "image/png", "audio": "audio/wav"})
        with self.assertRaisesRegex(generar.ErrorEntrada, "WAV"):
            generar.validar({**peticion, "entradas": [{"rol": "imagen", "ruta": imagen}, {"rol": "audio", "ruta": imagen}]})

    def test_el_banco_mide_los_importados_con_su_propio_ejemplo(self):
        self.assertIn("importa", creacion_banco.medir("flujos")["error"])
        p, _ = self.importado(VOZ_A_VIDEO)
        self.instalar(p)
        recetas = []

        def correr(peticion):
            recetas.append(generar.validar({"version_contrato": 1, **peticion})[0])
            return {"estado": "completado", "salidas": ["x"]}
        r = creacion_banco.medir("flujos", correr=correr)
        self.assertEqual(([f["nombre"] for f in r["filas"]], r["completo"], r["error"]), ([VOZ_A_VIDEO], True, None))
        self.assertEqual({e["rol"]: e["mime"] for e in recetas[0]["entradas"]}, {"imagen": "image/png", "audio": "audio/wav"})

    def test_si_falta_una_pieza_se_ofrece_su_descarga(self):
        _, peticion = self.importado(FLUX)
        pedidos = []
        with mock.patch.object(componentes, "componentes", side_effect=lambda d, **_: pedidos.append(d) or {
                "estado": "preparado", "grupo_id": "g", "faltan": [1], "lee_llavero": True}):
            r = generar.iniciar({**peticion, "prompt": "un faro"})
        self.assertEqual(pedidos, [{"version_contrato": 1, "lote": f"flujo:{peticion['plantilla']['id']}"}])
        self.assertEqual((r["error"]["codigo"], r["componentes"]["grupo_id"]), ("recurso", "g"))

    def test_los_modelos_de_lenguaje_de_musica_van_en_la_gpu(self):
        for nombre, opciones in ((ACE, ["--gpu-only"]), ("audio_yue2_text2music", ["--gpu-only"]), (FLUX, [])):
            p, _ = self.importado(nombre)
            piezas = {k: {"id": f"{r['carpeta']}/{r['oficiales'][0]}"} for k, r in p["componentes"].items()}
            self.assertEqual(generar.opciones_comfyui({"modelo": None, "componentes": piezas}), opciones, nombre)


if __name__ == "__main__":
    unittest.main()
