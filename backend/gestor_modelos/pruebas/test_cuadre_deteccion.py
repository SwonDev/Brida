# portabilidad: fixture sintético — un Mac de mentira con sus modelos, sus motores y lo que Brida dice de ellos
"""Lo que Brida dice que hay, contra lo que hay: cada mentira posible se detecta, en los dos sentidos, y lo que no se ha podido
mirar no cuenta como mentira."""
from __future__ import annotations

import contextlib
import copy
import io
import json
import os
import sys
import tempfile
import time
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2]))
from gestor_modelos import cuadre_deteccion as cd, indice_instalados, pesos_estado, rutas, testigo  # noqa: E402
from gestor_modelos.pruebas import casos_deteccion as banco  # noqa: E402

GIB = 1024 ** 3


def _mac(raiz: str) -> tuple[dict, dict]:
    """(lo que dice Brida, lo que ve el testigo) en un Mac con un chat repartido con visión, un borrador y dos motores, y todo cuadra."""
    gguf = {"Uno-Q4_K_M-00001-of-00002.gguf": banco.gguf(trozo=(0, 2)), "Uno-Q4_K_M-00002-of-00002.gguf": banco.gguf(None, None, trozo=(1, 2)),
            "mmproj-Uno-F16.gguf": banco.gguf("clip", "mmproj")}
    borrador = {"config.json": banco.BORRADOR, "model.safetensors": banco.safetensors()}
    banco.montar(raiz, {r: banco._guardable(d) for r, d in {**banco.repo("a/Uno-GGUF", gguf), **banco.repo("a/Dflash", borrador)}.items()})
    carpeta = os.path.join(raiz, "hub", "models--a--Uno-GGUF", "snapshots", banco.REV)
    pesos, ojos = (os.path.join(carpeta, n) for n in ("Uno-Q4_K_M-00001-of-00002.gguf", "mmproj-Uno-F16.gguf"))
    repo_de = lambda r: os.path.join(raiz, "hub", "models--" + r.replace("/", "--"))   # noqa: E731
    ahora = time.time()
    dicho = {
        "estado-app": {"modelos": [{"id": "uno", "motor": "splash", "activo": True, "puerto": 8801, "ram_gib": 10.0, "vision": True, "contexto_max": 4096,
                                    "version_motor": "1.9.1", "trabajando": False, "en_reposo": False, "al_usar_gib": 36.0}],
                       "modelos_servicio": [{"id": "uno", "instalado": True, "pesos": pesos, "repo": "a/Uno-GGUF"},
                                            {"id": "otro", "instalado": False, "pesos": None, "repo": "a/Otro"}]},
        "motores": {"motores": [{"id": "splash", "version_instalada": "1.9.2", "situacion": "instalado",
                                 "siguen_con": [{"modelo": "uno", "version": "1.9.1"}]},
                                {"id": "ausente", "version_instalada": None, "situacion": "no_instalado"}]},
        "modelo-ejecucion listar": {"modelos": [{"repo": "a/Uno-GGUF", "estado": "motor_habitual", "pieza": None, "modalidad": "texto"},
                                                {"repo": "a/Dflash", "estado": "pieza", "pieza": {"papel": "borrador"}, "modalidad": "texto"}]},
        "almacenamiento": {"huggingface": [
            {"repo": r, "ruta": repo_de(r), "huerfano": False, "modalidad": "texto", "que_es": None, "usado_por": [{"modelo": "uno"}]}
            for r in ("a/Uno-GGUF", "a/Dflash")], "propuesta_limpieza": {"elementos": []}},
        "capacidad": {"memoria": {"para_modelos_gib": 92.8, "quedan_para_modelos_gib": 56.8}},
        "usan": {"a/dflash": ["splash", None]}, "listas": {},
        "gguf-locales": {"truncado": False, "modelos": [
            {"ruta": os.path.join(carpeta, n), "bytes": len(d), "cuantizacion": "F16" if "F16" in n else "Q4_K_M"} for n, d in gguf.items()]},
        "catalogo": {"uno": {"motor": "splash", "pesos": pesos, "mmproj": ojos, "pesos_gib": 17.0}}, "raiz_motores": "/motores",
        "indice": ["a/Uno-GGUF"], "detectados": [],
        "peticiones": [{"ts": ahora - i, "modelo": "uno", "prompt_tokens": 1000 + i, "cached_tokens": 900, "completion_tokens": 100 + i,
                        "decode_tok_s": 50.0} for i in range(8)]}

    def segundo(t: float) -> int:
        h = time.localtime(t)
        return h.tm_hour * 3600 + h.tm_min * 60 + h.tm_sec

    vistas = {r: testigo.mirar_ruta(r) for r in (pesos, ojos)}
    visto = {"bibliotecas": testigo.mirar_modelos([os.path.join(raiz, "hub")]), "rutas": {r: v["estado"] for r, v in vistas.items()},
             "conjuntos": {r: v["conjuntos"] for r, v in vistas.items()},
             "compilados": ["splash"], "listas": {}, "abiertos": {os.path.realpath(pesos): ["splash"]},
             "motores": {"splash": {"arranca": True, "dice": "1.9.2"}, "ausente": {"arranca": False, "dice": None}},
             "puertos": {"8801": {"pid": 7, "programas": ["/motores/splash/1.9.1/motor/splash"], "bytes": 10 * GIB}},
             "registros": {"uno": [{"segundo": segundo(ahora - i), "entrada": 1000 + i, "de_cache": 900, "salida": 100 + i, "tok_s": 50.0}
                                   for i in range(8)]}}
    return dicho, visto


def _orden(nombre: str):
    """Una de las órdenes de `bin`, cargada como módulo."""
    ruta = next(str(p) for i in (3, 2) if (p := Path(__file__).resolve().parents[i] / "bin" / nombre).exists())
    cargador = SourceFileLoader(nombre.replace("-", "_") + "_cuadre", ruta)
    modulo = module_from_spec(spec_from_loader(cargador.name, cargador))
    cargador.exec_module(modulo)
    return modulo


class DiferenciasTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        t = tempfile.TemporaryDirectory()
        cls.addClassCleanup(t.cleanup)
        cls.raiz = os.path.realpath(t.name)
        cls.dicho, cls.visto = _mac(cls.raiz)

    def mienten(self, *cambios) -> list[tuple]:
        dicho, visto = copy.deepcopy(self.dicho), copy.deepcopy(self.visto)
        for cambio in cambios:
            cambio(dicho, visto)
        return [(d["que"], d["de"]) for d in cd.diferencias(dicho, visto)]

    def test_un_mac_en_el_que_todo_es_verdad_no_tiene_diferencias(self):
        self.assertEqual(cd.diferencias(self.dicho, self.visto), [])

    def test_cada_mentira_se_detecta(self):
        def app(d): return d["estado-app"]["modelos"][0]
        def ficha(d, cual): return d["almacenamiento"]["huggingface"][cual]

        def propone(d, tipo, ruta, **mas):
            d["almacenamiento"]["propuesta_limpieza"]["elementos"].append({"tipo": tipo, "ruta": ruta, "bytes": 1, **mas})

        def en_reposo(**dice):
            """El modelo ha soltado sus pesos: ocupa 0,9 GB de verdad, y Brida lo cuenta salvo en lo que diga `dice`."""
            def cambio(d, v):
                v["puertos"]["8801"].update(bytes=int(0.9 * GIB))
                v["conjuntos"] = {r: [{**c, "bytes": 17 * GIB} for c in cs] for r, cs in v["conjuntos"].items()}
                app(d).update({"ram_gib": 0.9, "en_reposo": True, **dice})
                if dice.get("al_usar_gib"):   # con esa cuenta, a Brida le parece que queda más
                    d["capacidad"]["memoria"].update(quedan_para_modelos_gib=56.8)
            return cambio
        self.assertEqual(self.mienten(en_reposo()), [], "0,9 GB en reposo es verdad si se dice lo que ocupará")
        mentiras = {
            "sin pesos y dicho instalado": (lambda d, v: d["estado-app"]["modelos_servicio"][1].update(instalado=True), ("modelo_instalado", "otro")),
            "con pesos y dicho que no": (lambda d, v: d["estado-app"]["modelos_servicio"][0].update(instalado=False), ("modelo_instalado", "uno")),
            "un borrador marcado instalado": (lambda d, v: d["indice"].append("a/Dflash"), ("modelo_instalado", "a/Dflash")),
            "un borrador que la barra ofrece activar": (lambda d, v: d["detectados"].append("a/Dflash"), ("modelo_instalado", "a/Dflash")),
            "un borrador listado como modelo": (lambda d, v: d["modelo-ejecucion listar"]["modelos"][1].update(estado="lista"),
                                                ("modelo_instalado", "a/Dflash")),
            "un modelo entero al que dice que le faltan pesos": (
                lambda d, v: d["modelo-ejecucion listar"]["modelos"][0].update(estado="faltan_pesos"), ("modelo_instalado", "a/Uno-GGUF")),
            "un modelo que nadie enseña": (lambda d, v: d["modelo-ejecucion listar"]["modelos"].pop(0), ("modelo_sin_ver", "a/Uno-GGUF")),
            "un modelo sin marcar en el explorador": (lambda d, v: d["indice"].clear(), ("modelo_sin_ver", "a/Uno-GGUF")),
            "un GGUF que no se encuentra": (lambda d, v: d["gguf-locales"]["modelos"].pop(), ("archivo_sin_ver", "mmproj-Uno-F16")),
            "un tamaño inventado": (lambda d, v: d["gguf-locales"]["modelos"][2].update(bytes=5), ("tamano", "mmproj-Uno-F16")),
            "otra cuantización": (lambda d, v: d["gguf-locales"]["modelos"][2].update(cuantizacion="Q8_0"), ("cuantizacion", "mmproj-Uno-F16")),
            "ve imágenes sin tener con qué": (lambda d, v: v["rutas"].update({d["catalogo"]["uno"]["mmproj"]: "danado"}), ("vision", "uno")),
            "más contexto del que admite": (lambda d, v: app(d).update(contexto_max=1 << 20), ("contexto_maximo", "uno")),
            "un motor que no arranca": (lambda d, v: v["motores"]["splash"].update(arranca=False, dice=None), ("motor_no_arranca", "splash")),
            "otra versión del motor": (lambda d, v: v["motores"]["splash"].update(dice="1.9.12"), ("motor_version", "splash")),
            "un motor que está y dice que no": (lambda d, v: v["motores"]["ausente"].update(arranca=True, dice="3.0.0"), ("motor_sin_ver", "ausente")),
            "encendido y no lo está": (lambda d, v: v["puertos"].update({"8801": None}), ("encendido", "uno")),
            "encendido y dice que no": (lambda d, v: app(d).update(activo=False), ("encendido", "uno")),
            "encendido, y en su puerto atiende otro programa": (
                lambda d, v: v["puertos"]["8801"].update(programas=["/usr/bin/python3"]), ("encendido", "uno")),
            "ocupa el doble": (lambda d, v: app(d).update(ram_gib=20.0), ("memoria", "uno")),
            "corre con otra versión": (lambda d, v: app(d).update(version_motor="1.9.2"), ("version_en_marcha", "uno")),
            "da por sobrante lo que usa un motor": (lambda d, v: ficha(d, 1).update(huerfano=True), ("sobra_y_se_usa", "a/Dflash")),
            "da por sobrante lo que un programa tiene abierto": (lambda d, v: ficha(d, 0).update(huerfano=True), ("sobra_y_se_usa", "a/Uno-GGUF")),
            "propone borrar un modelo que se usa": (
                lambda d, v: propone(d, "huerfano_repo_hf", ficha(d, 1)["ruta"]), ("sobra_y_se_usa", "a/Dflash")),
            "propone limpiar un archivo abierto": (
                lambda d, v: propone(d, "revision_antigua", "/otra", partes=[d["catalogo"]["uno"]["pesos"]]),
                ("sobra_y_se_usa", "Uno-Q4_K_M-00001-of-00002.gguf")),
            "no sabe de qué tipo es y sus archivos lo dicen": (
                lambda d, v: ficha(d, 0).update(modalidad=None), ("tipo_en_almacenamiento", "a/Uno-GGUF")),
            "no sabe de qué tipo es lo que acompaña a otro": (
                lambda d, v: d["modelo-ejecucion listar"]["modelos"][1].update(modalidad=None), ("tipo_en_inventario", "a/Dflash")),
            "calla que ha soltado sus pesos": (en_reposo(en_reposo=False), ("reposo_sin_decir", "uno")),
            "calla lo que ocupará al contestar": (en_reposo(al_usar_gib=0.9), ("memoria_al_usar", "uno")),
            "ofrece la memoria que otro va a volver a pedir": (
                lambda d, v: d["capacidad"]["memoria"].update(quedan_para_modelos_gib=91.9), ("memoria_que_queda", "uno")),
            "calla que sigue con la versión anterior": (
                lambda d, v: d["motores"]["motores"][0].update(siguen_con=[]), ("version_anterior_sin_decir", "uno")),
            "tokens contados dos veces": (lambda d, v: [p.update(prompt_tokens=p["prompt_tokens"] + 900) for p in d["peticiones"]], ("tokens_de_uso", "uno")),
            "una velocidad que no es": (lambda d, v: [p.update(decode_tok_s=90.0) for p in d["peticiones"]], ("velocidad_de_uso", "uno")),
        }
        for nombre, (cambio, esperada) in mentiras.items():
            with self.subTest(nombre):
                self.assertEqual(self.mienten(cambio), [esperada])

    def test_unos_pesos_enteros_que_no_dicen_que_son_no_pasan_por_ausentes(self):
        """Los de música, 3D o recortar van sueltos y sin ficha: darlos por ausentes pedía descargar otra vez algo que está bien."""
        pieza = lambda estado, papel=testigo.PIEZA: {"papel": papel, "estado": estado, "carpeta": "/x"}  # noqa: E731
        for conjuntos, dice in (([pieza("instalado")], "no_se_sabe"), ([pieza("instalado"), pieza("danado")], "danado"),
                                ([pieza("a_medias")], "a_medias"), ([pieza("instalado", testigo.BORRADOR)], "no_instalado"),
                                ([pieza("instalado", testigo.VISION), pieza("instalado")], "no_instalado"), ([], "no_instalado")):
            with self.subTest(dice, cuantos=len(conjuntos)):
                self.assertEqual(cd._resumen(conjuntos), dice)

    def test_lo_que_no_se_ha_podido_mirar_no_es_una_mentira(self):
        def disco_mudo(d, v):
            v["bibliotecas"] = [{"raiz": "/Volumes/X/hub", "estado": "no_contesta", "conjuntos": []}]
            v["rutas"] = dict.fromkeys(v["rutas"], "no_se_sabe")
            d["gguf-locales"]["modelos"].clear()
        self.assertEqual(self.mienten(disco_mudo), [])
        self.assertEqual(self.mienten(lambda d, v: v.update(motores={}, puertos={}, registros={})), [])

    def test_un_puerto_ocupado_por_otro_programa_no_es_un_modelo_encendido(self):
        def otro(d, v):
            d["estado-app"]["modelos"][0].update(activo=False)
            v["puertos"]["8801"].update(programas=["/usr/bin/python3"])
        self.assertEqual(self.mienten(otro), [])

    def test_un_proceso_que_acepta_pero_no_responde_no_es_un_modelo_encendido(self):
        def colgado(d, v):
            d["estado-app"]["modelos"][0].update(activo=False)
            v["puertos"]["8801"].update(responde=False)
        self.assertEqual(self.mienten(colgado), [])

    def test_las_versiones_se_comparan_como_versiones(self):
        for una, otra, igual in (("v0.3.75-31776940", "0.3.75", True), ("b13718", "b13718", True), ("1.9.1", "1.9.12", False),
                                 ("1.9.1", "1.9.1.2", False), ("prism-b12178-03ec600", "b12178", True), ("0.40.26", "v0.40.26", True)):
            self.assertIs(cd._misma(una, otra), igual, (una, otra))


PARTE = b"x" * 40


def _mac_de_la_voz(raiz: str) -> str:
    """Un disco con la voz del Asistente como la deja Brida: las tres piezas que usa, de un repositorio que además publica entero el
    modelo con el que piensa; el Qwen4 repartido en dos revisiones, su borrador, sus ojos y lo que carga Laya."""
    voz = {n: banco.safetensors("a", "b") if n.endswith("safetensors") else PARTE for n in (
        "speech.safetensors", "acoustic.safetensors", "speech_tokenizer/vocab.json", "chat_template.jinja")}
    voz["config.json"] = json.dumps({"architectures": ["SherryOmniForConditionalGeneration"], "model_type": "sherry_omni"})
    disco = banco.repo("valendra/sherryomni-1.0", voz)
    publica = {n: len(d) for n, d in voz.items()} | {f"model-{i:05d}-of-00033.safetensors": 1 << 20 for i in range(1, 34)}
    disco[f"hub/models--valendra--sherryomni-1.0/trees/{banco.REV}.json"] = banco._publica(**publica)
    vega = {"config.json": json.dumps({"model_type": "vega-universal"}), "engine.safetensors": banco.safetensors("v")}
    lector = {"config.json": json.dumps({"architectures": ["Qwen3_5ForConditionalGeneration"], "vision_config": {}}),
              "model.safetensors": banco.safetensors("l")}
    for repo, archivos in (("a/Uno-GGUF", {"Uno-Q4_K_M.gguf": banco.gguf()}), ("a/Ojos-GGUF", {"mmproj-Uno-F16.gguf": banco.gguf("clip", "mmproj")}),
                           ("a/Dflash", {"config.json": banco.BORRADOR, "model.safetensors": banco.safetensors()}),
                           ("nandakishorm/vega-U", vega), ("Qwen/Qwen3.5-0.8B", lector)):
        disco |= banco.repo(repo, archivos)
    banco.montar(raiz, {r: banco._guardable(d) for r, d in disco.items()})
    return os.path.join(raiz, "hub")


class LaVozDelAsistenteTests(unittest.TestCase):
    """El estado de un Mac: SherryOmni completo y dado por huérfano, incompleto y sin tipo; los que acompañan a otros, sin clasificar;
    Glimmer, en reposo con 0,9 GB; y Qwen4, con la versión anterior de Splash."""

    @classmethod
    def setUpClass(cls):
        t = tempfile.TemporaryDirectory()
        cls.addClassCleanup(t.cleanup)
        cls.raiz = os.path.realpath(t.name)
        cls.hub = _mac_de_la_voz(cls.raiz)
        voz = os.path.join(cls.hub, "models--valendra--sherryomni-1.0", "snapshots", banco.REV)

        def bloque(papel, *nombres, **mas):
            return {"repo": "valendra/sherryomni-1.0", "commit": banco.REV, "papel": papel, "licencia": "MIT", "licencia_url": "", "uso_comercial": "libre",
                    "archivos": [{"ruta": n, "bytes": os.path.getsize(os.path.join(voz, n))} for n in nombres], **mas}
        from gestor_modelos import motores
        real = motores.registro()
        cls.registro = {**real, **{ident: {**real[ident], "pesos": [*(p for p in real[ident]["pesos"] if p["repo"] != "valendra/sherryomni-1.0"), suyo]}
                                   for ident, suyo in (("mlx-audio", bloque("sherry-voz", "speech.safetensors", "speech_tokenizer/vocab.json")),
                                                       ("llamacpp-sherry", bloque("sherry-oido", "acoustic.safetensors", "chat_template.jinja",
                                                                                  acompana_a="sherry-voz")))}}
        cls.catalogo = {"uno": {"motor": "splash", "pesos_gib": 17.0,
                                "pesos": os.path.join(cls.hub, "models--a--Uno-GGUF", "snapshots", banco.REV, "Uno-Q4_K_M.gguf"),
                                "mmproj": os.path.join(cls.hub, "models--a--Ojos-GGUF", "snapshots", banco.REV, "mmproj-Uno-F16.gguf"),
                                "draft": os.path.join(cls.hub, "models--a--Dflash", "snapshots", banco.REV)}}

    def mirando(self):
        """Todo lo que lee el registro, el catálogo o las bibliotecas mira este disco."""
        from gestor_modelos import bibliotecas, motores
        pila = contextlib.ExitStack()
        pila.enter_context(mock.patch.object(motores, "registro", return_value=self.registro))
        pila.enter_context(mock.patch.object(bibliotecas, "hubs", return_value=[self.hub]))
        pila.enter_context(mock.patch.object(motores, "instalado", side_effect=lambda ident: ident == "laya-mlx"))
        pila.enter_context(mock.patch.object(rutas, "HF_HUB", self.hub))
        cd.util.guardar_json(rutas.CATALOGO, self.catalogo)
        pila.callback(Path(rutas.CATALOGO).unlink, missing_ok=True)
        return pila

    def _visto(self, dicho: dict) -> dict:
        visto = cd.mirar_mac(dicho, raices=[self.hub], binarios={})
        return {**visto, "abiertos": {}, "motores": {"splash": {"arranca": True, "dice": "1.9.2"}}, "compilados": ["splash"],
                "conjuntos": {r: [{**c, "bytes": 17 * GIB} for c in cs] for r, cs in visto["conjuntos"].items()},
                "puertos": {"8814": {"programas": ["/motores/splash/1.9.1/motor/splash"], "bytes": int(0.9 * GIB)}}}

    def _contrasta(self, respuestas: dict) -> dict[str, set[str]]:
        usan, listas = cd._declarados()
        listas = {r: b for r, b in listas.items() if r == "valendra/sherryomni-1.0"}   # de las demás no hay nada en este disco
        dicho = {"gguf-locales": {}, "indice": None, "detectados": None, "peticiones": [], "catalogo": self.catalogo, "raiz_motores": "/motores",
                 "usan": usan, "listas": listas, **respuestas}
        salida: dict[str, set[str]] = {}
        for d in cd.diferencias(dicho, self._visto(dicho)):
            salida.setdefault(d["que"], set()).add(d["de"])
        return salida

    def _chat(self, **mas) -> dict:
        return {"estado-app": {"modelos": [{"id": "uno", "motor": "splash", "activo": True, "trabajando": False, "puerto": 8814, "ram_gib": 0.9,
                                            "version_motor": "1.9.1", **mas}]}}

    def test_el_contraste_ve_lo_que_decia_brida_aquel_dia(self):
        voz, vega, lector = "valendra/sherryomni-1.0", "nandakishorm/vega-U", "Qwen/Qwen3.5-0.8B"
        otros = ("a/Uno-GGUF", "a/Ojos-GGUF", "a/Dflash")
        ficha = {r: {"repo": r, "ruta": os.path.join(self.hub, "models--" + r.replace("/", "--")), "huerfano": r == voz,
                     "usado_por": [{"modelo": "uno"}] if r in otros else []} for r in (voz, vega, lector, *otros)}
        with self.mirando():
            visto = self._contrasta({
                **self._chat(), "motores": {"motores": [{"id": "splash", "version_instalada": "1.9.2", "situacion": "instalado"}]},
                "modelo-ejecucion listar": {"modelos": [
                    {"repo": voz, "estado": "faltan_pesos", "modalidad": None}, {"repo": "a/Uno-GGUF", "estado": "motor_habitual", "modalidad": None},
                    *({"repo": r, "estado": "pieza", "pieza": {"papel": "servicio"}, "modalidad": None} for r in (vega, lector, "a/Ojos-GGUF", "a/Dflash"))]},
                "almacenamiento": {"huggingface": list(ficha.values()), "propuesta_limpieza": {"elementos": [
                    {"tipo": "huerfano_repo_hf", "ruta": ficha[voz]["ruta"], "bytes": 1}]}},
                "capacidad": {"memoria": {"para_modelos_gib": 92.8, "quedan_para_modelos_gib": 91.9}}})
        self.assertEqual(visto, {"modelo_instalado": {voz}, "sobra_y_se_usa": {voz},
                                 "tipo_en_almacenamiento": {voz, lector, *otros}, "tipo_en_inventario": {voz, lector, *otros},
                                 "sin_explicar": {vega}, "reposo_sin_decir": {"uno"}, "memoria_al_usar": {"uno"},
                                 "version_anterior_sin_decir": {"uno"}})

    def test_y_ahora_brida_dice_la_verdad_del_mismo_disco(self):
        """Las respuestas son las de verdad, sobre el mismo disco: no queda ninguna diferencia."""
        from gestor_modelos import almacenamiento, memoria, modelo_ejecutable
        spec = self.catalogo["uno"]
        chat = self._chat(en_reposo=memoria.en_reposo(spec, 0.9, False), al_usar_gib=memoria.al_usar_gib("uno", spec, None, 0.9))
        with (self.mirando(), mock.patch.object(almacenamiento, "HUB", self.hub), mock.patch.object(almacenamiento, "CATALOGOS", [rutas.CATALOGO]),
              mock.patch.object(almacenamiento, "CONSUMIDORES", []), mock.patch.object(almacenamiento, "montado", return_value=True),
              mock.patch.object(almacenamiento, "_leer_usos", return_value=mock.Mock(quien=lambda *_: None, pasa_por=lambda *_: None))):
            lectura, lista = almacenamiento.calcular(), modelo_ejecutable.listar()
            visto = self._contrasta({
                **chat, "motores": {"motores": [{"id": "splash", "version_instalada": "1.9.2", "situacion": "instalado",
                                                 "siguen_con": [{"modelo": "uno", "version": "1.9.1"}]}]},
                "modelo-ejecucion listar": lista, "almacenamiento": lectura,
                "capacidad": {"memoria": {"para_modelos_gib": 92.8, "quedan_para_modelos_gib": 92.8 - chat["estado-app"]["modelos"][0]["al_usar_gib"]}}})
        self.assertEqual(visto, {})
        self.assertEqual((lectura["estado"], lectura["huerfanos"]), ("ok", []))
        voz = next(m for m in lista["modelos"] if m["repo"] == "valendra/sherryomni-1.0")
        self.assertEqual((voz["estado"], voz["entero"], voz["modalidad"], voz["lote"]), ("falta_motor", True, "audio_voz", "sherry-voz"))
        self.assertIn("para hablar contigo de viva voz", voz["motivo"])
        self.assertIn("Sus archivos están completos", voz["motivo"])


class PasadaTests(unittest.TestCase):
    def setUp(self):
        for ruta in (cd.ARCHIVO, indice_instalados.ARCHIVO):
            Path(ruta).unlink(missing_ok=True)
            self.addCleanup(Path(ruta).unlink, missing_ok=True)
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.dicho, self.visto = _mac(os.path.realpath(t.name))

    def pasar(self, corregir=None) -> dict:
        def leer(_pedir):
            indice = json.loads(Path(indice_instalados.ARCHIVO).read_text())["repos_hf"]
            return {**self.dicho, "indice": indice}
        with mock.patch.object(cd, "leer_brida", side_effect=leer):
            return cd.pasada(lambda _o: {}, mirar=lambda _d: self.visto, **({"corregir": corregir} if corregir else {}))

    def test_un_indice_viejo_se_corrige_solo_y_queda_apuntado(self):
        indice_instalados._guardar([], repos=["a/Dflash"])
        hub = self.visto["bibliotecas"][0]["raiz"]
        with mock.patch.object(indice_instalados.bibliotecas, "hubs", return_value=[hub]):
            r = self.pasar()
        self.assertEqual((r["estado"], r["diferencias"], r["arreglado"]), ("cuadra", [], ["indice"]))
        self.assertEqual({(d["que"], d["de"]) for d in r["corregidas"]}, {("modelo_instalado", "a/Dflash"), ("modelo_sin_ver", "a/Uno-GGUF")})
        self.assertIsNone(cd.aviso(cd.ultima()))

    def test_lo_que_apunto_otra_version_no_da_diferencias_ni_en_la_primera_lectura(self):
        hub = self.visto["bibliotecas"][0]["raiz"]
        viejo = {"version": 1, "_t": time.time(), "parcial": False, "sidecars": [], "origenes": {}, "repos_hf": ["a/Dflash"]}
        cd.util.guardar_json(indice_instalados.ARCHIVO, viejo)
        cd.util.guardar_json(indice_instalados.DETECTADOS, [{"repo": "a/Dflash", "ruta": hub, "gib": 1.0, "formato": "hf"}])
        self.addCleanup(Path(indice_instalados.DETECTADOS).unlink, missing_ok=True)
        cd.util.guardar_json(rutas.CATALOGO, self.dicho["catalogo"])
        self.addCleanup(Path(rutas.CATALOGO).unlink, missing_ok=True)
        with (mock.patch.object(indice_instalados.bibliotecas, "hubs", return_value=[hub]),
              mock.patch.object(rutas, "RUNTIMES", self.dicho["raiz_motores"])):
            r = cd.comprobar(lambda orden: self.dicho[orden], mirar=lambda _d: self.visto, dormir=lambda _s: None)
            self.assertEqual((r["estado"], r["diferencias"]), ("cuadra", []))
            self.assertEqual(indice_instalados.repos_hf(), {"a/uno-gguf"}, "el explorador contesta lo mismo")
        self.assertIsNone(indice_instalados.detectados(), "la barra no ofrece lo que encontró otra versión")

    def test_modelos_control_acepta_la_orden_que_lanza_el_vigilante(self):
        vigilante, control = (_orden(n) for n in ("modelos-vigilante", "modelos-control"))
        with mock.patch.object(vigilante.subprocess, "Popen") as lanzar:
            vigilante._lanzar_deteccion()
        orden = lanzar.call_args.args[0]
        argumentos = orden[next(i for i, p in enumerate(orden) if p.endswith("modelos-control")) + 1:]
        with (mock.patch.object(sys, "argv", ["modelos-control", *argumentos]), mock.patch.object(cd, "pasada", return_value={"estado": "cuadra"}) as pasada,
              mock.patch("sys.stdout", io.StringIO()) as salida):
            self.assertFalse(control.main())
        pasada.assert_called_once_with()
        self.assertEqual(json.loads(salida.getvalue()), {"estado": "cuadra"})

    def test_lo_que_no_se_corrige_se_dice_con_palabras_y_en_su_idioma(self):
        indice_instalados._guardar([], repos=["a/Uno-GGUF", "a/Dflash"])
        r = self.pasar(corregir=lambda _d: [])
        self.assertEqual(r["estado"], "distinto")
        for idioma, dice in (("es", "no encuentra todos sus archivos"), ("en", "can’t find all of its files"), ("zh-Hans", "找不到")):
            with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": idioma}):
                self.assertIn(dice, cd.aviso(r))
        for que in ("modelo_sin_ver", "motor_no_arranca", "motor_version", "memoria"):
            texto = cd.aviso({"estado": "distinto", "diferencias": [{"que": que, "de": "splash", "brida": 1, "mac": "instalado"}]})
            self.assertNotRegex(texto, r"_|None|\{")

    def test_corregir_no_borra_ni_descarga_ni_enciende(self):
        ordenes = []
        with mock.patch.object(indice_instalados, "recalcular") as recalcular:
            hecho = cd.arreglar([cd._fila("modelo_instalado", "x", "instalado (explorador)", "no_instalado"), cd._fila("vision", "m", True, "danado"),
                                 cd._fila("memoria", "m", 3, 9)], orden=ordenes.append)
        recalcular.assert_called_once_with()
        self.assertEqual((hecho, [[os.path.basename(p) for p in o] for o in ordenes]), (["indice", "catalogo"], [["mcode-catalogo"]]))

    def test_se_vuelve_a_mirar_al_cambiar_algo_y_una_vez_al_dia(self):
        firma, ahora = cd.firma(), time.time()
        self.assertIsNone(cd.toca(ahora), "sin pasada anterior no se sabe si algo está cambiando")
        self.assertEqual(cd.toca(ahora, vista=firma), firma)
        cd.util.guardar_json(cd.ARCHIVO, {"firma": firma, "capturado": ahora, "estado": "cuadra"})
        self.assertIsNone(cd.toca(ahora, vista=firma))
        self.assertEqual(cd.toca(ahora + cd.CADA_S + 1, vista=firma), firma)
        os.makedirs(rutas.HF_HUB, exist_ok=True)
        nuevo = os.path.join(rutas.HF_HUB, "models--a--nuevo")
        os.mkdir(nuevo)
        self.addCleanup(os.rmdir, nuevo)
        self.assertIsNone(cd.toca(ahora, vista=firma), "mientras sigue cambiando se espera")
        self.assertEqual(cd.toca(ahora, vista=cd.firma()), cd.firma())


class ConElDiscoDeVerdadTests(unittest.TestCase):
    def test_un_disco_que_se_desconecta_mientras_se_mira(self):
        """El testigo mira una biblioteca que se va: no la da por vacía ni acusa a Brida."""
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        dicho, visto = _mac(os.path.realpath(t.name))
        os.rename(os.path.join(t.name, "hub"), os.path.join(t.name, "fuera"))
        self.assertEqual(testigo.mirar_modelos([os.path.join(t.name, "hub")])[0]["estado"], "ausente")
        with mock.patch.object(rutas, "volumen_caido", return_value="el disco no está conectado"):
            self.assertEqual(pesos_estado.modelo(dicho["catalogo"]["uno"]["pesos"]), "no_se_sabe")


if __name__ == "__main__":
    unittest.main()
