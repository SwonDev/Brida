"""Catálogo de la puesta en marcha: cada modelo es el que publica Hugging Face, su motor se puede instalar en un Mac sin nada
y la receta con la que se comprueba cabe en el Mac más pequeño al que se ofrece."""
import copy
import json
import os
import unittest
from unittest import mock

from gestor_modelos import ajuste, alta
from gestor_modelos import autoaprovision_catalogo as cat
from gestor_modelos import generar, hardware, hf, idioma, memoria, motores
from gestor_modelos.pruebas import _parches_motores as parches_motores

FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")
GIB = 1024 ** 3
# Memoria cableada en reposo que midió el vigilante en un Mac de 128 GB con macOS 27.2.1: la reserva de macOS crece con la
# memoria del equipo, así que en uno más pequeño es menor. No cubre los programas abiertos: los mide la guardia en cada Mac.
EN_REPOSO_GIB = 3.2
MEMORIAS = (8, 16, 18, 24, 32, 36, 48, 64, 96, 128, 192, 256, 512)
CON_SERVIDOR = ("chat", "vlm", "embeddings")
ANTIGUOS = ("stable-diffusion", "sdxl", "sd15", "whisper", "triposr", "kokoro", "dreamshaper", "embeddinggemma-300m")


def publicado():
    with open(os.path.join(FIXTURES, "publicado_puesta_en_marcha.json"), encoding="utf-8") as f:
        return json.load(f)["repos"]


def config(candidato):
    """Lo que dice de su memoria el `config.json` que publica el repositorio en la revisión del catálogo."""
    with open(os.path.join(FIXTURES, "configuraciones_puesta_en_marcha.json"), encoding="utf-8") as f:
        dato = json.load(f)["repos"][candidato["fuente"]["repo"]]
    assert dato["revision"] == candidato["fuente"]["revision"], candidato["id"]
    return dato["config"]


def contexto(candidato, ram, reposo=None):
    """El contexto que daría el alta al modelo en un Mac recién estrenado de `ram` GB, o `None` si lo rechaza. `reposo`: la
    memoria en reposo, si el vigilante ya la midió."""
    perfil = hardware._construir(ram, {} if reposo is None else {"wired_reposo_gib": reposo, "wired_reposo_medido": True})
    c = config(candidato)
    pesos = sum(a["bytes"] for a in candidato["archivos"] if a["ruta"].endswith(".safetensors"))
    return ajuste.contexto_que_cabe(round(pesos / GIB, 1), ajuste.kv_kib_por_token(c)[0], int(ajuste.contexto_del_config(c)), perfil)


def por_id():
    return {c["id"]: c for c in cat.cargar()["candidatos"]}


def receta(candidato):
    """La receta que ejecutaría la prueba del modelo, con sus pesos repartidos como los pide la plantilla."""
    plantilla = generar.plantillas()[(candidato["prueba"]["plantilla"], 1)]
    roles = {n: rol for rol, regla in (plantilla.get("componentes") or {}).items() for n in regla["oficiales"]}
    archivos = [(os.path.basename(a["ruta"]), a["bytes"]) for p in cat.piezas(candidato) for a in p["archivos"]]
    if plantilla["motor"] == "comfyui":
        componentes = {roles[n]: {"id": n, "bytes": b} for n, b in archivos if n in roles}
        [modelo] = [{"id": n, "bytes": b} for n, b in archivos if n not in roles]
    else:
        componentes, modelo = {}, {"id": candidato["fuente"]["repo"], "bytes": candidato["tamano_bytes"]}
    parametros = {k: r["defecto"] for k, r in plantilla["parametros"].items() if "defecto" in r}
    return plantilla, {"motor_id": plantilla["motor"], "tipo": plantilla["tipo"], "modelo": modelo,
                       "componentes": componentes, "parametros": {**parametros, **candidato["prueba"]["parametros"]},
                       "plantilla": {"id": plantilla["id"], "version": 1}}


class TestIdentidades(unittest.TestCase):
    def test_cada_archivo_es_el_que_publica_hugging_face(self):
        repos = publicado()
        for c in por_id().values():
            for pieza in cat.piezas(c):
                api = repos[pieza["fuente"]["repo"]]
                self.assertEqual(api["sha"], pieza["fuente"]["revision"], c["id"])
                self.assertIs(api["gated"], False, f"{c['id']}: la persona no debe necesitar cuenta en Hugging Face")
                archivos = {s["rfilename"]: s for s in api["siblings"]}
                for a in pieza["archivos"]:
                    s = archivos[a["ruta"]]
                    self.assertEqual(a["bytes"], s["size"], a["ruta"])
                    self.assertEqual(a.get("sha256") or a["sha1"], s["lfs"]["sha256"] if "sha256" in a else s["blobId"])
                    self.assertFalse(hf._coincide(a["ruta"].lower(), hf.PROHIBIDOS), a["ruta"])

    def test_ningun_modelo_es_de_una_generacion_anterior(self):
        for c in por_id().values():
            texto = f"{c['id']} {c['fuente']['repo']}".lower()
            self.assertFalse([a for a in ANTIGUOS if a in texto], texto)

    def test_ace_music_usa_la_lista_cerrada_de_su_motor(self):
        c = por_id()["musica-ace-music-flash"]
        [bloque] = [b for b in motores.registro()["acemusic"]["pesos"] if b["repo"] == c["fuente"]["repo"]]
        self.assertEqual(bloque["commit"], c["fuente"]["revision"])
        self.assertEqual({a["ruta"]: a["bytes"] for a in bloque["archivos"]}, {a["ruta"]: a["bytes"] for a in c["archivos"]})

    def test_cada_condicion_se_explica_en_los_tres_idiomas(self):
        for c in por_id().values():
            for pieza in cat.piezas(c):
                if pieza["licencia"]["consentimiento"] != "ninguno":
                    self.assertEqual(set(idioma._TEXTOS[pieza["licencia"]["condicion"]]), {"es", "en", "zh-Hans"})


class TestMotores(unittest.TestCase):
    def test_todos_se_instalan_en_un_mac_sin_nada_y_ninguno_esta_retenido(self):
        registro = motores.registro()
        for ident in {c["motor"] for c in por_id().values()}:
            entrada = registro[ident]
            if entrada.get("gestion") == "servicio":
                entrada = registro[entrada["origen"]["motor_base"]]
            self.assertEqual(entrada["gestion"], "registro", ident)
            self.assertFalse(entrada.get("bloqueo"), ident)
            self.assertFalse((entrada.get("requiere") or {}).get("herramientas_apple"), ident)


    def test_el_alta_sabe_servir_cada_modelo_de_chat_con_su_motor(self):
        for c in por_id().values():
            if "chat" not in c["modalidades"]:
                continue
            formato = "gguf" if any(a["ruta"].endswith(".gguf") for a in c["archivos"]) else "mlx"
            candidatos = [(i, e, i == c["motor"]) for i, e, _ in motores.candidatos(formato, "chat")]
            with parches_motores.parchear(motores, "candidatos", return_value=candidatos), \
                    parches_motores.parchear(motores, "binario", return_value="/x/motor"):
                specs = alta.specs_por_motor("m", formato, "/x/pesos", {})
            self.assertEqual((list(specs), specs[c["motor"]]["ruta"]), ([c["motor"]], "/x/pesos"), c["id"])


class TestEleccion(unittest.TestCase):
    def test_la_prueba_de_cada_modelo_cabe_en_su_mac_mas_pequeno(self):
        for c in por_id().values():
            with self.subTest(c["id"]):
                if set(c["modalidades"]) & set(CON_SERVIDOR):
                    self.assertGreaterEqual(contexto(c, c["memoria_minima_gib"]) or 0, 32768)
                    continue
                plantilla, r = receta(c)
                self.assertEqual(plantilla["motor"], c["motor"])
                self.assertEqual(set(r["componentes"]), set(plantilla.get("componentes") or {}))
                self.assertEqual(generar._parametros(plantilla["parametros"], c["prueba"]["parametros"]).keys(),
                                 plantilla["parametros"].keys())
                ram = c["memoria_minima_gib"]
                self.assertLessEqual(generar.necesidad_bytes(r) / GIB,
                                     ram - memoria.margen_sistema_gib(1, ram) - EN_REPOSO_GIB)

    def test_el_alta_acepta_lo_que_se_ofrece_en_cada_mac_este_o_no_medida_su_memoria(self):
        for ram in MEMORIAS:
            for capacidad, x in cat.elegir(ram, CON_SERVIDOR).items():
                for reposo in (None, 2.0, EN_REPOSO_GIB):
                    if x["candidato"]:
                        with self.subTest(ram=ram, capacidad=capacidad, reposo=reposo):
                            self.assertGreaterEqual(contexto(x["candidato"], ram, reposo) or 0, 32768)

    def test_un_mac_de_8_gb_dice_que_conversar_ver_y_buscar_necesitan_16(self):
        self.assertEqual({k: (x["candidato"], x["motivo"], x["memoria_minima_gib"]) for k, x in cat.elegir(8, CON_SERVIDOR).items()},
                         dict.fromkeys(CON_SERVIDOR, (None, "no_cabe", 16)))

    def test_un_mac_de_16_gb_conversa_ve_dibuja_habla_clona_transcribe_y_busca(self):
        e = cat.elegir(16)
        con = {m for m, x in e.items() if x["candidato"]}
        self.assertEqual(con, {"chat", "vlm", "imagen", "tts", "clonacion", "stt", "embeddings"})
        self.assertEqual((e["video"]["motivo"], e["video"]["memoria_minima_gib"]), ("no_cabe", 48))

    def test_desde_48_gb_hay_modelo_para_todo(self):
        for ram in (48, 64, 128):
            self.assertTrue(all(x["candidato"] for x in cat.elegir(ram).values()), ram)

    def test_nunca_se_ofrece_un_modelo_que_no_cabe(self):
        for ram in MEMORIAS:
            for x in cat.elegir(ram).values():
                self.assertLessEqual((x["candidato"] or {"memoria_minima_gib": 0})["memoria_minima_gib"], ram)

    def test_rechazar_una_licencia_da_la_alternativa_libre_o_lo_dice(self):
        antes = cat.elegir(64, ("imagen", "musica", "3d"))
        rechazadas = set().union(*(cat.a_aceptar(x["candidato"]) for x in antes.values()))
        self.assertEqual(rechazadas, {"krea-2-community-license", "ace-music-v1-flash-community-license", "dinov3-license"})
        despues = cat.elegir(64, ("imagen", "musica", "3d"), rechazadas)
        self.assertEqual({m: (x["candidato"] or {}).get("id", x["motivo"]) for m, x in despues.items()},
                         {"imagen": "imagen-flux2-klein-4b", "musica": "musica-ace-step-15", "3d": "licencia_rechazada"})

    def test_una_capacidad_desconocida_no_se_ignora(self):
        with self.assertRaises(ValueError):
            cat.elegir(64, ("telepatia",))


class TestValidacion(unittest.TestCase):
    def test_un_catalogo_alterado_no_se_usa(self):
        def en(ident, cambiar):
            def aplicar(d):
                cambiar(next(c for c in d["candidatos"] if c["id"] == ident))
            return aplicar
        krea, idol = "imagen-krea2-turbo", "3d-idol"
        casos = {
            "versión": lambda d: d.update(version=4),
            "clave no reconocida": en(krea, lambda c: c.update(sorpresa=1)),
            "revision": en(krea, lambda c: c["fuente"].update(revision="main")),
            "no suma": en(krea, lambda c: c.update(tamano_bytes=c["tamano_bytes"] + 1)),
            "sha256": en(krea, lambda c: c["archivos"][0].update(sha256="0" * 63)),
            "una sola huella": en(krea, lambda c: c["archivos"][0].pop("sha256")),
            "archivo: ruta": en(krea, lambda c: c["archivos"][0].update(ruta="a/../b.safetensors")),
            "texto_sha256": en(krea, lambda c: c["licencia"].pop("texto_sha256")),
            "su sitio no está en la lista": en(idol, lambda c: c["licencia"].update(texto_url="https://ejemplo.org/l")),
            "no es https": en(idol, lambda c: c["licencia"].update(url="http://github.com/x")),
            "id duplicado": lambda d: d["candidatos"].append(copy.deepcopy(d["candidatos"][0])),
            "perfil medio: video": lambda d: d["perfiles"]["medio"].update(video=[krea]),
        }
        for mensaje, alterar in casos.items():
            with self.subTest(mensaje):
                d = cat.cargar()
                alterar(d)
                with self.assertRaisesRegex(ValueError, mensaje):
                    cat.validar(d)

    def test_la_huella_cambia_con_lo_que_se_acepta(self):
        c = cat.candidato("3d-idol")
        antes = cat.huella([c])
        self.assertEqual(antes, cat.huella([cat.candidato("3d-idol")]))
        for alterar in (lambda x: x["licencia"].update(texto_sha256="0" * 64), lambda x: x.update(motor="mflux"),
                        lambda x: x["dependencias"][0]["archivos"][0].update(sha256="0" * 64)):
            otro = copy.deepcopy(c)
            alterar(otro)
            self.assertNotEqual(antes, cat.huella([otro]))


if __name__ == "__main__":
    unittest.main()
