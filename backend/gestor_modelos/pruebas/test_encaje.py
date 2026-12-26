# portabilidad: fixture sintético — repositorios y huellas inventados
"""La fila del explorador, la ficha y la descarga dicen lo mismo: qué versión, cuánto ocupa y si cabe."""
import contextlib
import io
import json
import os
import re
import subprocess
import sys
import threading
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import ajuste, app_api, borrado_temporales, descargas, encaje, explorar, gguf_cabecera, hf, memoria  # noqa: E402
from gestor_modelos import motores, procesos, recomendaciones, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas.test_app_explorar import Api, ErrorFalso, entrada  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

GIB = 1024**3
# Lo que la medida del Mac da sin dejar nada a las apps, y lo mismo con sus 8 GiB ya quitados: con esto se juzga lo que cabe.
MEDIDO = {"ram_gib": 128.0, "techo_wired_gib": 56.0, "techo_wired_actual_gib": 48.0, "wired_reposo_gib": 4.0, "ancho_banda_gbs": 400}
PERFIL = {**MEDIDO, "techo_wired_gib": 48.0}
CONFIG = {"num_hidden_layers": 24, "num_key_value_heads": 2, "hidden_size": 896, "num_attention_heads": 14,
          "max_position_embeddings": 32768}


def info(repo, archivos, **cambios):
    base = {"repo": repo, "sha": "a" * 40, "tags": [], "config": {}, "gguf": None, "gated": False, "licencia": None,
            "safetensors_total": None, "descargas": 0, "likes": 0, "modificado": "2026-12-01", "library_name": None,
            "pipeline_tag": "text-generation",
            "archivos": [{"ruta": r, "tam": t, "sha256": None} for r, t in archivos.items()]}
    return {**base, **cambios}


GGUF = info("org/varias-GGUF", {"m-Q8_0.gguf": 60 * GIB, "m-Q6_K.gguf": 30 * GIB, "m-Q4_K_M.gguf": 20 * GIB,
                                "config.json": 500}, tags=["gguf"], gguf={"context_length": 32768})
GRANDE = info("org/enorme-GGUF", {"m-Q8_0.gguf": 300 * GIB, "m-Q4_K_M.gguf": 150 * GIB}, tags=["gguf"],
              gguf={"context_length": 32768})
PARTES = info("org/partes", {"model-00001-of-00002.safetensors": 5 * GIB, "model-00002-of-00002.safetensors": 4 * GIB,
                             "pytorch_model.bin": 9 * GIB, "config.json": 700}, tags=["mlx"], config=CONFIG)
SIN_CONFIG = info("org/sin-config", {"model.safetensors": 3 * GIB}, tags=["mlx"])
PIEZAS = info("org/piezas", {"diffusion_models/a-fp16.safetensors": 20 * GIB, "vae/b.safetensors": GIB},
              pipeline_tag="text-to-image")
# 80 capas y 8 cabezas KV: 320 KiB por token, diez veces la cota que se supone sin configuración.
DENSO = {"num_hidden_layers": 80, "num_key_value_heads": 8, "num_attention_heads": 64, "hidden_size": 8192,
         "max_position_embeddings": 131072}
VERSIONES = {"m-Q8_0.gguf": 60 * GIB, "m-Q6_K.gguf": 36 * GIB, "m-Q5_K_M.gguf": 30 * GIB, "m-Q4_K_M.gguf": 26 * GIB}
DENSO_GGUF = info("org/denso-GGUF", {**VERSIONES, "config.json": 500}, tags=["gguf"], config=DENSO,
                  gguf={"context_length": 131072})
SIN_DENSO = info("org/denso-sin-config-GGUF", VERSIONES, tags=["gguf"], gguf={"context_length": 131072})
CORTO = info("org/corto-GGUF", {"m-Q8_0.gguf": 60 * GIB, "m-Q6_K.gguf": 40 * GIB, "config.json": 500}, tags=["gguf"],
             config={**CONFIG, "max_position_embeddings": 4096}, gguf={"context_length": 4096})
CON_VISION = info("org/vision-GGUF", {"m-Q8_0.gguf": 38 * GIB, "m-Q4_K_M.gguf": 20 * GIB, "mmproj-F16.gguf": 4 * GIB},
                  tags=["gguf"], pipeline_tag="image-text-to-text", gguf={"context_length": 32768})
MFLUX = info("org/imagen-mflux", {"transformer/a.safetensors": 24 * GIB, "vae/b.safetensors": 6 * GIB}, tags=["mflux"],
             library_name="mflux", pipeline_tag="text-to-image")
IMAGEN_GGUF = info("org/imagen-GGUF", {"m-Q8_0.gguf": 35 * GIB}, tags=["gguf"], pipeline_tag="text-to-image")
VOZ = info("org/voz-mlx", {"model.safetensors": 4 * GIB, "config.json": 500}, tags=["mlx", "mlx-audio"],
           library_name="mlx-audio", pipeline_tag="text-to-speech")
TODOS = {i["repo"]: i for i in (GGUF, GRANDE, PARTES, SIN_CONFIG, PIEZAS, DENSO_GGUF, SIN_DENSO, CORTO, CON_VISION, MFLUX,
                                IMAGEN_GGUF, VOZ)}


def api_de(repos=TODOS, **cambios):
    pedidos = []

    def info_hf(repo, rev, token):
        pedidos.append(repo)
        dato = repos[repo]
        if isinstance(dato, Exception):
            raise dato
        return json.loads(json.dumps(dato))

    api = Api(info_hf=info_hf, evaluar=ajuste.evaluar, perfil=lambda: dict(PERFIL), calibra=lambda: {},
              leer_hf=lambda r, sha, ruta, t: b"{}" if ruta.endswith(".json") else b"# Modelo",
              **{"versiones_hf": lambda repo, t: [], **cambios})
    return api, pedidos


def pedir_encaje(repos, api, fecha="2026-12-01", **referencia):
    return explorar.explorar(entrada(operacion="encaje", referencia={
        "repos": [{"repo": r, "actualizado": fecha} for r in repos], **referencia}), api=api.__dict__)


def envejecer(repo, segundos):
    """Lo guardado de `repo` pasa a ser de hace `segundos`."""
    datos = json.loads(Path(encaje._ruta()).read_text())
    datos[repo]["fecha"] -= segundos
    Path(encaje._ruta()).write_text(json.dumps(datos))


def planificar(dato, archivo=None):
    """El plan de descarga de verdad, con el Hub y el Mac de la prueba."""
    api = type("Api", (), {"preparar": staticmethod(descargas.preparar), "evaluar": staticmethod(ajuste.evaluar)})
    # El Hub da la configuración resumida; la de verdad está en su `config.json`.
    with mock.patch.object(hf, "info_modelo", side_effect=lambda *a: json.loads(json.dumps({**dato, "config": {}}))), \
            mock.patch.object(hf, "completar_config", side_effect=lambda i, t=None: {**i, "config": dato["config"]}), \
            mock.patch.object(hf, "leer_archivo", return_value=json.dumps(dato["config"]).encode()), \
            mock.patch.object(descargas.hardware, "perfil", return_value=dict(MEDIDO)), \
            mock.patch.object(ajuste, "calibracion", return_value={}), \
            parches_motores.parchear(motores, "instalado", return_value=True), \
            mock.patch.object(descargas.credenciales, "leer", return_value=None):
        return app_api.planificar({"origen": "hf", "repo": dato["repo"], **({"archivo": archivo} if archivo else {})},
                                  api=api)


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_encaje", "-v"],
            cwd=LIB, capture_output=True, text=True,
            env=entorno.entorno_aislado(
                sandbox=borrado_temporales.sandbox_fresca(self, "gestor-encaje-", rutas.NVME_PRUEBAS),
                GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"))
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])
        hechas = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        self.assertGreater(int(hechas.group(1)) if hechas else 0, 1, r.stderr[-2000:])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEncaje(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin aislar: no se escribe el estado real")
        Path(encaje._ruta()).unlink(missing_ok=True)

    def test_la_lista_la_ficha_y_la_descarga_dicen_lo_mismo(self):
        api, _ = api_de()
        filas = {i["id"]: i for i in pedir_encaje(TODOS, api)["items"]}
        for repo, dato in TODOS.items():
            ficha = explorar.explorar(entrada(operacion="ficha", referencia={"repo": repo}), api=api.__dict__)["items"][0]
            for clave in ("encaje", "cabe_ahora", "bytes_total"):
                self.assertEqual(filas[repo][clave], ficha[clave], (repo, clave))
        for repo, dato in TODOS.items():
            if dato in (GRANDE, PIEZAS):   # lo que no se puede bajar entero no llega a tener plan
                continue
            plan = planificar(dato)
            self.assertEqual(plan["encaje"], filas[repo]["encaje"], repo)
            self.assertEqual((plan["compatibilidad"]["cabe_ahora"], plan["compatibilidad"]["memoria_gib"]),
                             (filas[repo]["cabe_ahora"], filas[repo]["encaje"]["memoria_gib"]), repo)
        grande = planificar(GRANDE)
        self.assertEqual((grande["estado"], grande["error"]["codigo"], grande["error"]["mensaje"]),
                         ("error", "no_cabe", "Ninguna de sus versiones cabe en la memoria de este Mac."))

    def test_se_elige_con_la_misma_cuenta_que_juzga(self):
        api, _ = api_de()
        casos = {DENSO_GGUF["repo"]: (30, "Q5_K_M"),   # con su KV real, la Q6_K se pasa y la siguiente cabe
                 SIN_DENSO["repo"]: (36, "Q6_K"),      # sin configuración, con la cota
                 CORTO["repo"]: (40, "Q6_K")}          # 4K de contexto: no se le exigen 32K para elegirla
        for repo, (gib, cuantizacion) in casos.items():
            ficha = explorar.explorar(entrada(operacion="ficha", referencia={"repo": repo}), api=api.__dict__)["items"][0]
            self.assertIs(ficha["encaje"]["cabe"], True, repo)
            self.assertEqual(ficha["bytes_total"] // GIB, gib, repo)
            tabla = {f["cuantizacion"]: f for f in ficha["cabe_por_cuantizacion"]}
            self.assertEqual((tabla[cuantizacion]["cabe"], tabla[cuantizacion]["bytes"]), (True, ficha["bytes_total"]))
            self.assertIs(tabla["Q8_0"]["cabe"], False, repo)

    def test_si_ninguna_cabe_con_holgura_se_elige_la_mejor_de_las_justas(self):
        dato = info("org/justas-GGUF", {"m-Q8_0.gguf": 60 * GIB, "m-Q6_K.gguf": 35 * GIB, "m-Q4_K_M.gguf": 33 * GIB},
                    tags=["gguf"], pipeline_tag="text-to-image")
        api, _ = api_de({dato["repo"]: dato})
        fila = pedir_encaje([dato["repo"]], api)["items"][0]
        self.assertEqual((fila["encaje"]["razon"], fila["bytes_total"]), ("justo", 35 * GIB))

    def test_la_tabla_de_versiones_no_cuenta_las_piezas_y_suma_la_vision(self):
        dato = info("org/piezas-GGUF", {"m-Q8_0.gguf": 38 * GIB, "m-Q4_K_M.gguf": 20 * GIB, "mmproj-F16.gguf": 4 * GIB,
                                        "ngram/m-Q8_0.gguf": 30 * GIB, "m-lora-Q4_K_M.gguf": GIB}, tags=["gguf"],
                    pipeline_tag="image-text-to-text", gguf={"context_length": 32768})
        api, _ = api_de({dato["repo"]: dato})
        ficha = explorar.explorar(entrada(operacion="ficha", referencia={"repo": dato["repo"]}), api=api.__dict__)["items"][0]
        self.assertEqual([(f["cuantizacion"], f["bytes"] // GIB, f["cabe"], f["archivos"])
                          for f in ficha["cabe_por_cuantizacion"]],
                         [("Q4_K_M", 24, True, ["m-Q4_K_M.gguf"]), ("Q8_0", 42, False, ["m-Q8_0.gguf"])])
        self.assertEqual((ficha["bytes_total"] // GIB, ficha["gguf_total_file_size"] // GIB), (24, 20))

    def test_el_plan_juzga_la_version_pedida_y_no_la_que_elegiria(self):
        plan = planificar(GGUF, archivo="m-Q8_0.gguf")
        self.assertEqual((plan["encaje"]["cabe"], plan["encaje"]["bytes"]), (False, 60 * GIB + 500))
        self.assertIs(plan["compatibilidad"]["cabe_ahora"], False)

    def test_todo_plan_dice_su_encaje(self):
        """Un archivo suelto para ComfyUI, los pesos de un motor y uno de Civitai: ninguno se queda sin respuesta."""
        def juicio(preparado):
            with mock.patch.object(descargas.hardware, "perfil", return_value=dict(MEDIDO)):
                return app_api._encaje_del_plan(preparado)[0]

        def suelto(carpeta, gib):
            ruta = f"{carpeta}/m.safetensors"
            return {"origen": "hf", "modalidad": "imagen", "bytes": gib * GIB, "plan": {"archivos": [ruta]},
                    "clasificacion": {"formato": "componente-comfyui", "tipo": "imagen", "carpeta_comfyui": carpeta}}

        self.assertEqual([juicio(suelto(c, g))["razon"] for c, g in (
            ("diffusion_models", 8), ("diffusion_models", 60), ("loras", 1), ("vae", 1), ("diffusion_models", 0))],
            ["cabe", "no_cabe", "complemento", "complemento", "sin_medida"])
        motor = juicio({"origen": "hf", "modalidad": "audio_voz", "bytes": GIB, "plan": {"archivos": ["a.pt"]},
                        "clasificacion": {"formato": "pesos-motor", "tipo": "motor"}})
        self.assertEqual((motor["razon"], motor["bytes"]), ("sin_medida", GIB))
        civitai = juicio({"origen": "civitai", "tipo": "Checkpoint", "modalidad": "imagen", "bytes": 60 * GIB,
                          "archivo": {"name": "m.safetensors", "formato": "safetensors", "sizeKB": 60 * 1024**2}})
        self.assertEqual((civitai["razon"], civitai["bytes"]), ("no_cabe", 60 * GIB))

    def test_un_dato_mal_escrito_no_se_entiende_pero_no_rompe_la_ficha(self):
        malo = info("org/malo", {"model.safetensors": 3 * GIB, "config.json": 9}, tags=["mlx"],
                    config={**CONFIG, "max_position_embeddings": "32768"})
        api, _ = api_de({malo["repo"]: malo})
        fila = pedir_encaje([malo["repo"]], api)["items"][0]
        ficha = explorar.explorar(entrada(operacion="ficha", referencia={"repo": malo["repo"]}), api=api.__dict__)
        self.assertEqual((ficha["estado"], fila["encaje"]["razon"]), ("ok", "sin_medida"))
        self.assertEqual(ficha["items"][0]["encaje"], fila["encaje"])

    def test_un_archivo_sin_tamano_publicado_no_cuenta_como_cero(self):
        repos = {r["repo"]: r for r in (
            info("org/sin-tam", {"model-00001-of-00002.safetensors": 5 * GIB, "model-00002-of-00002.safetensors": 0,
                                 "config.json": 9}, tags=["mlx"], config=CONFIG),
            info("org/sin-tam-GGUF", {"m-Q4_K_M-00001-of-00002.gguf": 5 * GIB, "m-Q4_K_M-00002-of-00002.gguf": 0},
                 tags=["gguf"]))}
        api, _ = api_de(repos)
        for fila in pedir_encaje(repos, api)["items"]:
            self.assertEqual((fila["cabe_ahora"], fila["encaje"]["razon"], fila["bytes_total"]),
                             (None, "sin_medida", None), fila["id"])

    def test_la_tarea_que_falta_se_toma_del_modelo_base_y_se_pregunta_una_vez(self):
        base = info("org/base-video", {}, pipeline_tag="text-to-video")
        hijos = {f"org/hijo-{n}": info(f"org/hijo-{n}", {"m.safetensors": 6 * GIB, "config.json": 9}, pipeline_tag=None,
                                       tags=["base_model:org/base-video"], config={"model_type": "x"}) for n in range(5)}
        api, pedidos = api_de({**hijos, base["repo"]: base})
        filas = pedir_encaje(hijos, api)["items"]
        ficha = explorar.explorar(entrada(operacion="ficha", referencia={"repo": "org/hijo-0"}), api=api.__dict__)["items"][0]
        self.assertEqual({f["encaje"]["razon"] for f in filas}, {"cabe"})
        self.assertEqual(ficha["encaje"], filas[0]["encaje"])
        self.assertEqual(pedidos.count(base["repo"]), 2)   # una por la lista entera y otra por la ficha

    def test_si_el_original_no_cabe_se_ofrece_la_version_que_si(self):
        original = info("org/grande", {"m.safetensors": 113 * GIB, "config.json": 9}, config=CONFIG)
        pieza = info("otro/grande-MTP-GGUF", {"m-Q4_K_M.gguf": GIB}, tags=["gguf"], gguf={"context_length": 32768})
        repos = {o["repo"]: o for o in (original, GGUF, GRANDE, pieza)}
        versiones = [{"id": r["repo"], "lastModified": "2026-12-02"} for r in (pieza, GRANDE, GGUF)]
        pedidas = []
        api, _ = api_de(repos, versiones_hf=lambda repo, t: pedidas.append(repo) or versiones)
        encajado = pedir_encaje(["org/grande"], api)["items"][0]["encaje"]
        self.assertEqual((encajado["cabe"], encajado["razon"]), (False, "no_cabe"))
        suelto = pedir_encaje([GGUF["repo"]], api)["items"][0]["encaje"]
        # Ni la que tampoco cabe ni la que es solo una pieza (cien veces más pequeña que el original).
        self.assertEqual(encajado["version"], {"repo": GGUF["repo"], "bytes": suelto["bytes"], "memoria_gib": suelto["memoria_gib"]})
        self.assertNotIn("version", suelto)
        self.assertEqual(pedidas, ["org/grande"])
        pedir_encaje(["org/grande"], api)
        self.assertEqual(pedidas, ["org/grande"], "lo encontrado se recuerda")

    def test_buscar_otra_version_no_deja_sin_respuesta_ni_se_da_por_mirado_si_falla_la_red(self):
        original = info("org/grande", {"m.safetensors": 113 * GIB, "config.json": 9}, config=CONFIG)
        repos, versiones = {original["repo"]: original, GGUF["repo"]: GGUF}, [ErrorFalso("no responde")]

        def pedir(repo, t):
            if isinstance(versiones[0], Exception):
                raise versiones[0]
            return versiones
        api, _ = api_de(repos, versiones_hf=pedir)
        encajado = pedir_encaje(["org/grande"], api)["items"][0]["encaje"]
        self.assertEqual(encajado["razon"], "no_cabe")
        self.assertNotIn("version", encajado)
        versiones[:] = [{"id": GGUF["repo"], "lastModified": "2026-12-02"}]
        self.assertEqual(pedir_encaje(["org/grande"], api)["items"][0]["encaje"]["version"]["repo"], GGUF["repo"])

    def test_si_el_modelo_base_no_contesta_no_se_guarda_un_veredicto_que_no_es_suyo(self):
        hijo = info("org/hijo", {"m.safetensors": 6 * GIB, "config.json": 9}, pipeline_tag=None,
                    tags=["base_model:org/base"], config={"model_type": "x"})
        repos = {hijo["repo"]: hijo, "org/base": ErrorFalso("no responde")}
        api, _ = api_de(repos)
        self.assertEqual(pedir_encaje([hijo["repo"]], api)["items"][0]["encaje"]["razon"], "sin_respuesta")
        repos["org/base"] = info("org/base", {}, pipeline_tag="text-to-video")
        self.assertEqual(pedir_encaje([hijo["repo"]], api)["items"][0]["encaje"]["razon"], "cabe")

    def test_el_cliente_de_verdad_deja_de_preguntar_cuando_le_piden_esperar(self):
        """Con el cliente HTTP de Brida y un proveedor que solo contesta un error: nada de dobles del cliente."""
        for codigo, razon in ((429, "limite"), (403, "cuenta")):
            peticiones = []

            class Proveedor:
                @staticmethod
                def open(peticion, timeout, codigo=codigo, peticiones=peticiones):
                    peticiones.append(peticion.full_url)
                    raise urllib.error.HTTPError(peticion.full_url, codigo, "no", {}, io.BytesIO(b""))

            plazo = explorar._Plazo()
            plazo.opener, plazo.dormir = Proveedor, lambda s: None
            get = explorar._Llamadas({"perfil": lambda: dict(PERFIL), "calibra": lambda: {}}, plazo)
            pedidos = [{"repo": f"org/m{n}", "actualizado": None} for n in range(20)]
            filas = explorar._encajes_hf(pedidos, get, plazo, None)
            self.assertEqual({f["encaje"]["razon"] for f in filas}, {razon})
            tope = explorar.HILOS_ENCAJE * (explorar.REINTENTOS + 1) if codigo == 429 else 20
            self.assertLessEqual(len(peticiones), tope)

    def test_elige_la_mejor_version_que_cabe_y_no_la_mas_pequena(self):
        api, _ = api_de()
        fila = pedir_encaje([GGUF["repo"]], api)["items"][0]
        self.assertEqual((fila["encaje"]["cabe"], fila["encaje"]["razon"]), (True, "cabe"))
        self.assertEqual(fila["bytes_total"], 30 * GIB + 500)   # Q6_K: la Q8_0 no cabe en 44 GiB
        self.assertEqual(fila["encaje"]["tope_gib"], 44.0)

    def test_si_no_cabe_ninguna_se_dice_con_la_mas_pequena(self):
        api, _ = api_de()
        fila = pedir_encaje([GRANDE["repo"]], api)["items"][0]
        self.assertEqual((fila["cabe_ahora"], fila["bytes_total"]), (False, 150 * GIB))
        self.assertGreater(fila["encaje"]["memoria_gib"], fila["encaje"]["tope_gib"])

    def test_sin_datos_no_se_adivina(self):
        api, _ = api_de()
        sin_config, piezas = pedir_encaje([SIN_CONFIG["repo"], PIEZAS["repo"]], api)["items"]
        self.assertEqual((sin_config["cabe_ahora"], sin_config["encaje"]["razon"], sin_config["bytes_total"]),
                         (None, "sin_medida", 3 * GIB))
        # Un repositorio de piezas no se descarga entero: decir su suma sería una cifra falsa.
        self.assertEqual((piezas["cabe_ahora"], piezas["encaje"]["razon"], piezas["bytes_total"]),
                         (None, "piezas_sueltas", None))

    def test_lo_que_falla_no_deja_a_los_demas_sin_respuesta(self):
        api, _ = api_de({**TODOS, "org/caido": ErrorFalso("no responde"), "org/privado": ErrorFalso("no", codigo=403)})
        r = pedir_encaje(["org/caido", GGUF["repo"], "org/privado"], api)
        self.assertEqual(r["estado"], "ok")
        self.assertEqual([i["encaje"]["razon"] for i in r["items"]], ["sin_respuesta", "cabe", "cuenta"])

    def test_lo_comprobado_se_recuerda_hasta_que_cambia_el_repositorio_o_el_mac(self):
        api, pedidos = api_de({**TODOS, "org/caido": ErrorFalso("no responde")})
        primero = pedir_encaje([GGUF["repo"], "org/caido"], api)["items"]
        self.assertEqual(sorted(pedidos), ["org/caido", GGUF["repo"]])
        segundo = pedir_encaje([GGUF["repo"], "org/caido"], api)["items"]
        self.assertEqual(pedidos.count(GGUF["repo"]), 1)
        self.assertEqual(pedidos.count("org/caido"), 2)   # un fallo no se guarda
        self.assertEqual(primero[0]["encaje"], segundo[0]["encaje"])
        pedir_encaje([GGUF["repo"]], api, fecha="2026-12-20")
        self.assertEqual(pedidos.count(GGUF["repo"]), 1, "lo comprobado hoy vale aunque su autor haya tocado algo")
        envejecer(GGUF["repo"], encaje.VALE_AUNQUE_CAMBIE_S + 60)
        pedir_encaje([GGUF["repo"]], api)
        self.assertEqual(pedidos.count(GGUF["repo"]), 1, "sin cambios vale una semana")
        pedir_encaje([GGUF["repo"]], api, fecha="2026-12-20")
        self.assertEqual(pedidos.count(GGUF["repo"]), 2)
        api.perfil = lambda: {**PERFIL, "techo_wired_gib": 24.0}
        menor = pedir_encaje([GGUF["repo"]], api, fecha="2026-12-20")["items"][0]
        self.assertEqual((pedidos.count(GGUF["repo"]), menor["cabe_ahora"]), (3, False))

    def test_un_fallo_al_leer_la_configuracion_no_se_guarda_como_veredicto(self):
        for codigo, razon in ((429, "limite"), (403, "cuenta"), (None, "sin_respuesta")):
            repo = f"org/config-{razon}"
            api, _ = api_de({repo: {**PARTES, "repo": repo, "config": {}}})
            fallos = [ErrorFalso("no", codigo=codigo)]

            def leer(r, sha, ruta, t, fallos=fallos):
                if fallos:
                    raise fallos.pop()
                return json.dumps(CONFIG).encode()

            api.leer_hf = leer
            primero = pedir_encaje([repo], api)["items"][0]
            self.assertEqual((primero["cabe_ahora"], primero["encaje"]["razon"]), (None, razon))
            self.assertIs(pedir_encaje([repo], api)["items"][0]["cabe_ahora"], True, razon)

    def test_un_gguf_cuya_configuracion_no_se_pudo_leer_no_se_guarda_con_la_cota(self):
        repo = DENSO_GGUF["repo"]
        api, _ = api_de({repo: {**DENSO_GGUF, "config": {}}})
        fallos = [ErrorFalso("no responde")]

        def leer(r, sha, ruta, t):
            if fallos:
                raise fallos.pop()
            return json.dumps(DENSO).encode()

        api.leer_hf = leer
        self.assertEqual(pedir_encaje([repo], api)["items"][0]["encaje"]["razon"], "sin_respuesta")
        self.assertEqual(pedir_encaje([repo], api)["items"][0]["bytes_total"] // GIB, 30)

    def test_un_gguf_con_la_configuracion_a_medias_se_calcula_con_la_cota(self):
        medio = {**GGUF, "repo": "org/medio-GGUF", "config": {"model_type": "raro"}, "gguf": {}}
        api, _ = api_de({medio["repo"]: medio})
        fila = pedir_encaje([medio["repo"]], api)["items"][0]
        self.assertEqual((fila["cabe_ahora"], fila["bytes_total"]), (True, 30 * GIB + 500))

    def test_un_gguf_al_que_le_falta_una_parte_no_promete_nada(self):
        cojo = info("org/cojo-GGUF", {"m-Q4_K_M-00001-of-00002.gguf": 20 * GIB, "ngram/m-ngram-Q8_0.gguf": 20 * GIB}, tags=["gguf"])
        api, _ = api_de({cojo["repo"]: cojo})
        fila = pedir_encaje([cojo["repo"]], api)["items"][0]
        self.assertEqual((fila["encaje"]["razon"], fila["bytes_total"]), ("sin_motor", None))

    def test_tras_un_limite_deja_de_preguntar(self):
        repos = {f"org/m{n}": ErrorFalso("espera", codigo=429) for n in range(explorar.MAX_ENCAJES)}
        api, pedidos = api_de(repos)
        r = pedir_encaje(repos, api)
        self.assertEqual({i["encaje"]["razon"] for i in r["items"]}, {"limite"})
        self.assertLessEqual(len(pedidos), explorar.HILOS_ENCAJE * 2)

    def test_el_veredicto_no_espera_a_que_se_busque_otra_version(self):
        original = info("org/grande", {"m.safetensors": 113 * GIB, "config.json": 9}, config=CONFIG)
        buscadas = []
        api, pedidos = api_de({original["repo"]: original, GGUF["repo"]: GGUF},
                              versiones_hf=lambda repo, t: buscadas.append(repo) or [{"id": GGUF["repo"], "lastModified": "2026-12-02"}])
        encajado = pedir_encaje(["org/grande"], api, sin_versiones=True)["items"][0]["encaje"]
        self.assertEqual((encajado["cabe"], encajado["busca_version"]), (False, True))
        self.assertEqual((pedidos, buscadas), (["org/grande"], []), "una sola petición por fila")
        pedir_encaje(["org/grande"], api, sin_versiones=True)
        self.assertEqual(pedidos, ["org/grande"], "el veredicto ya se sabe aunque falte la versión")
        completo = pedir_encaje(["org/grande"], api)["items"][0]["encaje"]
        self.assertEqual(completo["version"]["repo"], GGUF["repo"])
        self.assertNotIn("busca_version", completo)
        self.assertEqual(pedir_encaje(["org/grande"], api, sin_versiones=True)["items"][0]["encaje"], completo)

    def test_la_lista_trae_lo_que_ya_se_comprobo_sin_volver_a_preguntar(self):
        api, pedidos = api_de()
        pedir_encaje([GGUF["repo"]], api)
        api.listar_hf = lambda p, t: ([{"repo": r, "modificado": "2026-12-01"} for r in (GGUF["repo"], PARTES["repo"])], None)
        sabido, nuevo = explorar.explorar(entrada(), api=api.__dict__)["items"]
        self.assertEqual((sabido["encaje"]["razon"], sabido["cabe_ahora"], sabido["bytes_total"]), ("cabe", True, 30 * GIB + 500))
        self.assertIsNone(nuevo["encaje"])
        self.assertEqual(pedidos, [GGUF["repo"]])

    def test_una_configuracion_enorme_no_se_toma_por_un_fallo_de_la_red(self):
        original = info("org/grande", {"m.safetensors": 113 * GIB, "config.json": 9}, config=CONFIG)
        rara = info("otro/grande-FP4", {"m.safetensors": 60 * GIB, "config.json": explorar.MAX_ARCHIVO_HF + 1})
        leidas, buscadas = [], []
        api, _ = api_de({original["repo"]: original, rara["repo"]: rara},
                        versiones_hf=lambda repo, t: buscadas.append(repo) or [{"id": rara["repo"], "lastModified": "2026-12-02"}])
        api.leer_hf = lambda r, sha, ruta, t: leidas.append(r) or b"{}"
        for _ in range(2):
            self.assertNotIn("version", pedir_encaje(["org/grande"], api)["items"][0]["encaje"])
        self.assertEqual((buscadas, leidas), (["org/grande"], []), "se ha mirado y no se repite")

    def test_un_modelo_base_lento_no_detiene_a_los_demas(self):
        lento, libre = threading.Event(), threading.Event()

        def pedir(repo):
            if repo == "org/lento":
                libre.set()
                lento.wait(5)
            return {"repo": repo}

        bases = explorar._Bases(pedir)
        hilo = threading.Thread(target=bases, args=("org/lento",))
        hilo.start()
        try:
            self.assertTrue(libre.wait(5))
            otro = threading.Thread(target=bases, args=("org/otro",), daemon=True)
            otro.start()
            otro.join(2)
            self.assertFalse(otro.is_alive(), "esperaba a un modelo que no es el suyo")
        finally:
            lento.set()
            hilo.join(5)

    def test_solo_admite_repositorios_bien_escritos(self):
        api, pedidos = api_de()
        for repos in ([], ["sin-barra"], ["org/m"] * (explorar.MAX_ENCAJES + 1)):
            self.assertEqual(pedir_encaje(repos, api)["estado"], "error", repos[:1])
        self.assertEqual(explorar.explorar(entrada(referencia={"repos": [{"repo": "org/m"}]}), api=api.__dict__)["estado"],
                         "error")
        self.assertEqual(pedidos, [])

    # ── Lo recomendado ───────────────────────────────────────────────────────────────────────────────────

    def test_lo_recomendado_se_puede_descargar_y_encender_en_este_mac(self):
        pequeno = info("org/pequeno-4bit", {"model.safetensors": 2 * GIB, "config.json": 9}, tags=["mlx"], config=CONFIG)
        # Con la cota de 32 KiB cabría la Q6_K; con su KV real y el margen del sistema, la Q4_K_M.
        denso = {**DENSO_GGUF, "repo": "org/denso-GGUF"}
        a_trozos = info("org/a-trozos", {"model.safetensors": 3 * GIB, "ple_ngram.bin": 4 * GIB, "layer_00_cold.bin": 9 * GIB,
                                         "config.json": 9}, tags=["mlx"], config=CONFIG)
        repos = {i["repo"]: i for i in (pequeno, denso, a_trozos, SIN_DENSO)}
        pedidos = []

        def listar(filtro, tag, orden, n, token=None, parametros=None):
            pedidos.append(parametros)
            fila = {"gated": False, "tendencia": 1, "likes": 1}
            if parametros:
                return [{**fila, "repo": "org/antiguo", "modificado": "2020-01-01T00:00:00.000Z"},
                        {**fila, "repo": pequeno["repo"], "modificado": "2999-01-01T00:00:00.000Z"}]
            return [{**fila, "repo": r, "modificado": None} for r in (a_trozos["repo"], denso["repo"], SIN_DENSO["repo"])]

        def calcular(perfil):
            with contextlib.ExitStack() as pila:
                for donde, que, cambio in (
                        (hf, "listar", {"side_effect": listar}),
                        (hf, "info_modelo", {"side_effect": lambda r, *a: json.loads(json.dumps({**repos[r], "config": {}}))}),
                        (hf, "completar_config", {"side_effect": lambda i, t=None: {**i, "config": repos[i["repo"]]["config"]}}),
                        (recomendaciones.hardware, "perfil", {"return_value": dict(perfil)}),
                        (recomendaciones.ajuste, "calibracion", {"return_value": {}}),
                        (recomendaciones.motores, "candidatos", {"side_effect": lambda f, u: [("motor", {}, True)]
                                                                 if f in ("mlx", "gguf") else []}),
                        (recomendaciones, "evaluaciones", {"return_value": None}),
                        (recomendaciones, "instalados", {"return_value": set()}),
                        (recomendaciones.origen_modelo, "lo_que_tengo", {"return_value": {}}),
                        (memoria, "margen_sistema_gib", {"return_value": 3.0}),
                        (procesos, "presion_memoria", {"return_value": 1}),
                        (gguf_cabecera, "leer", {"return_value": {"estado": "sin_datos"}})):
                    pila.enter_context(parches_motores.parchear(donde, que, **cambio))
                return recomendaciones.calcular(token="sin-uso")

        r = calcular(PERFIL)
        self.assertEqual({c["repo"]: c["cuantizacion"] for c in r["candidatos"]}, {denso["repo"]: "Q4_K_M"})
        self.assertIn("Brida no la descarga", r["descartes"][a_trozos["repo"]])
        self.assertIn("no se puede calcular el KV", r["descartes"][SIN_DENSO["repo"]])
        self.assertEqual(set(pedidos), {None})   # con memoria de sobra no se busca por tamaño

        poca = {**PERFIL, "techo_wired_gib": 13.0, "techo_wired_actual_gib": 10.7}
        chico = calcular(poca)
        self.assertEqual([c["repo"] for c in chico["candidatos"]], [pequeno["repo"]])
        self.assertIn("min:3B,max:6B", pedidos)
        self.assertNotIn("org/antiguo", chico["descartes"])

        # Solo cabe a 16K (3,8 GiB de los 3,85 que hay): lo de «a 32K» lleva la memoria de 32K y dice que no cabe.
        corto = calcular({**PERFIL, "techo_wired_gib": 10.85, "techo_wired_actual_gib": 8.9})["candidatos"][0]
        self.assertEqual((corto["contexto"], corto["memoria_gib"], corto["cabe"]), (16384, 3.8, True))
        self.assertEqual(corto["a_32k"], {"contexto": 32768, "memoria_gib": 4.0, "margen_gib": -0.1, "cabe": False})

        for perfil, resultado in ((PERFIL, r), (poca, chico)):
            for c in resultado["candidatos"]:
                archivo = next((x["partes"][0] for x in c["cuantizaciones_evaluadas"] if x["seleccionada"]), None)
                dato = repos[c["repo"]]
                juicio = encaje.elegir(dato, hf.clasificar(dato), "texto", perfil, encaje.evaluador(perfil),
                                       preferido=archivo)[1]
                self.assertEqual((juicio["cabe"], juicio["bytes"]), (True, c["bytes"]), c["repo"])

    def test_un_repositorio_con_capas_que_brida_no_baja_no_promete_nada(self):
        a_trozos = info("org/a-trozos", {"model.safetensors": 3 * GIB, "ple_ngram.bin": 4 * GIB, "layer_00_cold.bin": 9 * GIB,
                                         "config.json": 9}, tags=["mlx"], config=CONFIG)
        api, _ = api_de({a_trozos["repo"]: a_trozos})
        fila = pedir_encaje([a_trozos["repo"]], api)["items"][0]
        self.assertEqual((fila["cabe_ahora"], fila["encaje"]["razon"], fila["bytes_total"]), (None, "pesos_aparte", None))
        plan = planificar(a_trozos)
        self.assertEqual((plan["encaje"], plan["estado"], plan["error"]["codigo"], plan.get("plan_id")),
                         (fila["encaje"], "no_disponible", "pesos_aparte", None))

    def test_unos_pesos_repetidos_en_dos_formatos_se_pueden_descargar(self):
        voz = info("org/voz-4bit", {"voz-v1.safetensors": 290 * 1024**2, "voz-v1.pth": 330 * 1024**2, "config.json": 9,
                                    "voices/a.safetensors": 21 * 1024**2, "voices/a.pt": 25 * 1024**2},
                   tags=["mlx", "mlx-audio"], library_name="mlx-audio", pipeline_tag="text-to-speech")
        api, _ = api_de({voz["repo"]: voz})
        fila = pedir_encaje([voz["repo"]], api)["items"][0]
        plan = planificar(voz)
        self.assertEqual((fila["encaje"]["razon"], plan["estado"], plan["encaje"]), ("cabe", "listo", fila["encaje"]))

    def test_un_plan_sin_ningun_peso_no_se_prepara(self):
        vacio = info("org/en-npz", {"weights.npz": GIB, "config.json": 9}, tags=["mlx"], config=CONFIG)
        api, _ = api_de({vacio["repo"]: vacio})
        fila, plan = pedir_encaje([vacio["repo"]], api)["items"][0], planificar(vacio)
        self.assertEqual((fila["encaje"]["razon"], plan["encaje"]["razon"], plan["estado"], plan["error"]["codigo"]),
                         ("sin_archivos", "sin_archivos", "no_disponible", "sin_archivos"))

    def test_unos_embeddings_que_ningun_servicio_carga_no_prometen_nada(self):
        suyo = motores.registro()["egemma"]["modelo"]["repo"]
        repos = {r: info(r, {"model.safetensors": GIB, "config.json": 9}, tags=["mlx"], pipeline_tag="feature-extraction",
                         library_name="sentence-transformers") for r in ("org/otros-embeddings", suyo)}
        api, _ = api_de(repos)
        with parches_motores.parchear(motores, "instalado", return_value=True):
            filas = {i["id"]: i["encaje"]["razon"] for i in pedir_encaje(repos, api)["items"]}
        self.assertEqual(filas, {"org/otros-embeddings": "sin_motor", suyo: "cabe"})
        self.assertEqual(planificar(repos["org/otros-embeddings"])["error"]["codigo"], "sin_motor")

    def test_un_repositorio_con_varios_modelos_no_se_descarga_sin_elegir_cual(self):
        cajon = info("org/cajon-GGUF", {"a-27B-MTP-Q8_0.gguf": GIB // 2, "b-9B-Q8_0.gguf": 9 * GIB}, tags=["gguf"])
        mitades = info("org/mitades-GGUF", {"HighNoise/w-HighNoise-Q8_0.gguf": 14 * GIB, "LowNoise/w-LowNoise-Q8_0.gguf": 14 * GIB},
                       tags=["gguf"], pipeline_tag="text-to-video")
        parecidos = info("org/parecidos-GGUF", {"m-Q8_0.gguf": 9 * GIB, "m-MTP-Q8_0.gguf": 10 * GIB}, tags=["gguf"])
        repos = {i["repo"]: i for i in (cajon, mitades, parecidos)}
        api, _ = api_de(repos)
        razones = {f["id"]: f["encaje"]["razon"] for f in pedir_encaje(repos, api)["items"]}
        self.assertEqual(razones, {cajon["repo"]: "varios_modelos", mitades["repo"]: "varios_modelos",
                                   parecidos["repo"]: "cabe"})
        plan = planificar(cajon)
        self.assertEqual((plan["estado"], plan["error"]["codigo"]), ("no_disponible", "varios_modelos"))
        elegido = planificar(cajon, archivo="b-9B-Q8_0.gguf")
        self.assertEqual((elegido["encaje"]["razon"], elegido["encaje"]["bytes"]), ("cabe", 9 * GIB))

    def test_el_plan_no_sigue_a_ciegas_si_falla_la_red(self):
        """Sin su configuración o sin su modelo base se bajaría otra cosa que la que enseña la lista."""
        hijo = info("org/hijo-GGUF", {"m-Q8_0.gguf": GIB}, tags=["gguf", "base_model:org/base"], pipeline_tag=None)
        api = type("Api", (), {"preparar": staticmethod(descargas.preparar)})

        def pedir(dato, fallo):
            def info_modelo(repo, *a):
                if repo != dato["repo"]:
                    raise fallo
                return json.loads(json.dumps({**dato, "config": {}}))

            with mock.patch.object(hf, "info_modelo", side_effect=info_modelo), \
                    mock.patch.object(hf, "leer_archivo", side_effect=fallo), \
                    mock.patch.object(descargas.hardware, "perfil", return_value=dict(MEDIDO)), \
                    mock.patch.object(descargas.credenciales, "leer", return_value=None):
                return app_api.planificar({"origen": "hf", "repo": dato["repo"]}, api=api)

        for dato in (DENSO_GGUF, hijo):
            for fallo, codigo in ((hf.ErrorHf("espera", 429), "hf"), (hf.ErrorRed("sin red"), "red")):
                plan = pedir(dato, fallo)
                self.assertEqual((plan["estado"], plan["error"]["codigo"]), ("error", codigo), dato["repo"])
        # Que la base ya no exista sí es una respuesta: se planifica con lo que se sabe.
        self.assertEqual(pedir(hijo, hf.NoEncontrado("ya no existe", 404))["encaje"]["razon"], "cabe")

    def test_los_pesos_de_un_motor_dicen_lo_mismo_en_la_lista_y_en_el_plan(self):
        bloque = {"repo": "org/voz-fijada", "archivos": [{"ruta": "a.safetensors", "bytes": 4 * GIB}]}
        dato = info(bloque["repo"], {"a.safetensors": 4 * GIB}, pipeline_tag="text-to-speech")
        with mock.patch.object(descargas, "_bloque_pesos_catalogo", return_value=("mlx-audio", bloque)):
            lista = encaje.de_hf(dato, PERFIL, encaje.evaluador(PERFIL))[1]
        modalidad = motores.registro()["mlx-audio"]["modalidades"][0]   # la que lleva el plan de esos pesos
        plan = encaje.del_plan({"origen": "hf", "modalidad": modalidad, "bytes": 4 * GIB, "plan": {"archivos": ["a.safetensors"]},
                                "clasificacion": {"formato": "pesos-motor", "tipo": "motor", "motor": "mlx-audio"}},
                               PERFIL, encaje.evaluador(PERFIL))[0]
        self.assertEqual(lista, plan)
        self.assertEqual(plan["razon"], "cabe")

    # ── Civitai: lo dice la propia lista, sin otra consulta ──────────────────────────────────────────────

    def _civitai(self, tipo, gib, base="SDXL 1.0", escaneo="Success"):
        principal = {"id": 5, "name": "m.safetensors", "primary": True, "type": "Model", "sizeKB": gib * 1024**2,
                     "metadata": {"format": "SafeTensor"}, "hashes": {"SHA256": "b" * 64},
                     "pickleScanResult": escaneo, "virusScanResult": "Success"}
        otro = {**principal, "id": 6, "name": "entrenamiento.zip", "primary": False, "sizeKB": 40 * 1024**2}
        version = {"id": 7, "baseModel": base, "files": [otro, principal]}
        api, _ = api_de()
        api.resultado_cv = ([{"id": 42, "name": "m", "type": tipo, "nsfw": False, "modelVersions": [version]}], None)
        api.version_cv = lambda i, t: {**version, "modelId": 42, "model": {"name": "m", "type": tipo}}
        api.modelo_cv = lambda i, t: {"id": 42, "name": "m", "type": tipo, "modelVersions": [version]}
        lista = explorar.explorar(entrada(proveedor="civitai"), api=api.__dict__)["items"][0]
        ficha = explorar.explorar(entrada(proveedor="civitai", operacion="ficha",
                                          referencia={"modelo_id": "42", "version_id": "7"}), api=api.__dict__)["items"][0]
        self.assertEqual((lista["encaje"], lista["bytes_total"]), (ficha["encaje"], ficha["bytes_total"]))
        return lista

    def test_un_modelo_completo_de_civitai_se_compara_con_la_memoria_del_mac(self):
        cabe = self._civitai("Checkpoint", 6)
        self.assertEqual((cabe["cabe_ahora"], cabe["bytes_total"]), (True, 6 * GIB))   # un archivo, no la suma
        self.assertIs(self._civitai("Checkpoint", 60)["cabe_ahora"], False)
        justo = self._civitai("Checkpoint", 30)
        self.assertEqual((justo["cabe_ahora"], justo["encaje"]["razon"]), (None, "justo"))

    def test_una_fila_rara_de_civitai_no_deja_la_pagina_sin_respuesta(self):
        def modelo(ident, **cambios):
            archivo = {"id": 5, "name": "m.safetensors", "primary": True, "sizeKB": 6 * 1024**2,
                       "metadata": {"format": "SafeTensor"}, "hashes": {"SHA256": "b" * 64},
                       "pickleScanResult": "Success", "virusScanResult": "Success", **cambios}
            return {"id": ident, "name": "m", "type": "Checkpoint", "nsfw": False,
                    "modelVersions": [{"id": ident, "baseModel": "SDXL 1.0", "files": [archivo]}]}

        api, _ = api_de()
        api.resultado_cv = ([modelo(1), modelo(2, hashes=["b"]), modelo(3, name=7), modelo(4, sizeKB="mucho"), modelo(5)], None)
        r = explorar.explorar(entrada(proveedor="civitai"), api=api.__dict__)
        self.assertEqual(r["estado"], "ok")
        self.assertEqual({i["id"] for i in r["items"]} & {"1", "5"}, {"1", "5"})
        self.assertTrue(all(i["encaje"] for i in r["items"]))

    def test_un_complemento_o_un_archivo_que_no_se_descarga_no_promete_nada(self):
        lora = self._civitai("LORA", 0.2)
        self.assertEqual((lora["cabe_ahora"], lora["encaje"]["razon"]), (None, "complemento"))
        inseguro = self._civitai("Checkpoint", 6, escaneo="Danger")
        self.assertEqual((inseguro["cabe_ahora"], inseguro["encaje"]["razon"]), (None, "no_descargable"))


if __name__ == "__main__":
    unittest.main()
