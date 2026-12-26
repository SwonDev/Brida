"""Qué modelo y qué receta usa una generación que no los nombra, y la petición que se prepara con ellos."""
from __future__ import annotations

import json
import os
import shutil
import tempfile
import unittest
import wave
from pathlib import Path
from unittest import mock

from gestor_modelos import eleccion_generacion as eleccion
from gestor_modelos import generar, generar_recursos, generar_validacion, idioma, motores, rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores

SHA, REV = "c" * 64, "a" * 40
PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 40
UUID = "0F2B7C1E-52A0-4C63-9C3E-7F1B2D4E5A60"
JOB = "ab12cd34ef56"


def recurso(ident, carpeta, familia, motor="comfyui", nombre=None, **extra):
    de_hf = motor != "comfyui"
    return {"id": ident, "carpeta": carpeta, "motor": motor, "nombre": nombre or ident.rsplit("/", 1)[-1],
            "archivo": None if de_hf else ident.rsplit("/", 1)[-1], "bytes": 1000, "sha256": None if de_hf else SHA,
            "revision": REV if de_hf else None, "base": None, "familia": familia, "origen": "huggingface",
            "marcas": {"minor": False, "poi": False, "nsfw": False}, "palabras": [], "verificado": True,
            "enlazado": True, **extra}


def inventario():
    voz = {"motor": "mlx-audio", "carpeta": "huggingface"}
    return [
        recurso("checkpoints/dibujo-fp16.safetensors", "checkpoints", "sdxl", nombre="Dibujo"),
        recurso("checkpoints/retrato-fp8.safetensors", "checkpoints", "sdxl", nombre="Retrato"),
        recurso("upscale_models/4x-nitidez.safetensors", "upscale_models", "upscaler", nombre="4x Nitidez"),
        recurso("diffusion_models/wan2.2_ti2v_5B_fp16.safetensors", "diffusion_models", "wan22_5b", nombre="Wan 5B"),
        recurso("text_encoders/umt5_xxl_fp8_e4m3fn_scaled.safetensors", "text_encoders", None),
        recurso("vae/wan2.2_vae.safetensors", "vae", None),
        recurso(f"hf:voces/kokoro@{REV}", familia="kokoro", nombre="Kokoro", voces=["af_heart", "ef_dora"],
                idiomas=["a", "e"], **voz),
        recurso(f"hf:voces/custom@{REV}", familia="qwen3_tts_custom", nombre="Voz Custom", voces=["serena"],
                idiomas=["spanish", "german"], **voz),
        recurso(f"hf:voces/base@{REV}", familia="qwen3_tts_base", nombre="Voz Base", voces=[],
                idiomas=["spanish", "auto"], **voz),
        recurso(f"hf:voces/oido@{REV}", familia="whisper", nombre="Oído", **voz),
        recurso(f"hf:ACE-Music/ACE-Music-V1-Flash@{REV}", "huggingface", "ace_music_flash", "acemusic",
                "ACE Music v1 Flash"),
        recurso("checkpoints/yue2.safetensors", "checkpoints", "yue2", nombre="YuE2"),
        recurso("checkpoints/sonidos.safetensors", "checkpoints", "stable_audio_3_sfx", nombre="Sonidos"),
        recurso("text_encoders/t5gemma_b_b_ul2.safetensors", "text_encoders", "t5gemma"),
        recurso("audio_encoders/sheetsage2.safetensors", "audio_encoders", "yue2"),
    ]


class Base(unittest.TestCase):
    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = os.path.realpath(tempfile.mkdtemp(prefix="eleccion-", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.lista = inventario()
        self.parches = {}
        for objeto, nombre, valor in (
                (rutas, "IMAGEN", os.path.join(self.raiz, "imagen")),
                (rutas, "GENERACIONES", os.path.join(self.raiz, "generaciones")),
                (motores, "binario", lambda motor: f"/motores/{motor}"),
                (generar, "recursos", lambda: json.loads(json.dumps(self.lista))),
                (generar_recursos, "recursos", lambda: json.loads(json.dumps(self.lista))),
                (generar_validacion, "recursos", lambda: json.loads(json.dumps(self.lista))),
                (generar, "memoria_suficiente", lambda _bytes: (True, "cabe")),
                (generar_recursos, "memoria_suficiente", lambda _bytes: (True, "cabe")),
                (idioma, "resolver", lambda *_: "es")):
            parche = parches_motores.parchear(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def entrada(self, ident, nombre, datos=PNG):
        carpeta = os.path.join(rutas.GENERACIONES, "entradas", ident)
        os.makedirs(carpeta, exist_ok=True)
        ruta = os.path.join(carpeta, nombre)
        if nombre.endswith(".wav"):
            with wave.open(ruta, "wb") as w:
                w.setnchannels(1)
                w.setsampwidth(2)
                w.setframerate(16000)
                w.writeframes(b"\x00\x00" * 160)
        else:
            with open(ruta, "wb") as f:
                f.write(datos)
        return ident

    def guardada(self, peticion, salida="salida.png", job=JOB, **extra):
        """Una generación terminada en la Galería, con la receta que congela `generar`."""
        receta = generar.validar({**peticion, **extra})[0]
        carpeta = os.path.join(rutas.GENERACIONES, receta["tipo"], "2026-01-02", job)
        os.makedirs(carpeta)
        ruta = os.path.join(carpeta, salida)
        with open(ruta, "wb") as f:
            f.write(PNG)
        receta["salidas"] = [{"ruta": ruta, "mime": "image/png", "bytes": 48, "sha256": SHA}]
        with open(os.path.join(carpeta, "receta.json"), "w", encoding="utf-8") as f:
            json.dump(receta, f)
        return job

    def proponer(self, tipo=None, modo=None, **campos):
        return eleccion.proponer({"version_contrato": 1, "tipo": tipo, "modo": modo, **campos})

    def bien(self, *args, **campos):
        d = self.proponer(*args, **campos)
        self.assertEqual((d["error"], d["impedimento"]), (None, None))
        return d


class TestPorModalidad(Base):
    """Cada modalidad acaba en una petición que `generar` acepta tal cual."""

    def comprobar(self, plantilla, *args, **campos):
        d = self.bien(*args, **campos)
        self.assertEqual(d["plantilla"]["id"], plantilla)
        self.assertEqual(d["destino"].split(os.sep)[:2], ["generaciones", args[0]])
        self.assertTrue(d["motivo"])
        self.assertEqual(generar.validar(d["peticion"])[0]["parametros"], d["peticion"]["parametros"])
        return d

    def test_imagen(self):
        d = self.comprobar("sdxl-txt2img", "imagen", "txt2img", prompt="un faro", ancho=1001, alto=99, semilla=7)
        p = d["peticion"]["parametros"]
        self.assertEqual((d["modelo"]["nombre"], p["ancho"], p["alto"], p["seed"]), ("Dibujo", 1000, 512, 7))

    def test_transformar_retocar_y_ampliar_una_imagen(self):
        foto, mascara = self.entrada(UUID, "imagen.png"), self.entrada("1" + UUID[1:], "mascara.png")
        d = self.comprobar("sdxl-img2img", "imagen", "img2img", prompt="de noche", cambio=0.3, entradas={"imagen": foto})
        self.assertEqual(d["peticion"]["parametros"]["denoise"], 0.3)
        self.comprobar("sdxl-inpaint", "imagen", "inpaint", prompt="un gato", entradas={"imagen": foto, "mascara": mascara})
        d = self.comprobar("upscale-modelo", "imagen", "upscale", ampliar=2, entradas={"imagen": foto})
        self.assertEqual((d["peticion"]["parametros"]["escala_final"], d["sin_efecto"]), (0.5, []))

    def test_video(self):
        d = self.comprobar("wan22-5b-t2v", "video", "txt2vid", prompt="olas", segundos=3)
        regla = generar.plantillas()[("wan22-5b-t2v", 1)]
        fotogramas = d["peticion"]["parametros"]["fotogramas"]
        self.assertAlmostEqual(fotogramas / generar.fps_de_plantilla(regla), 3, delta=0.2)

    def test_voz(self):
        d = self.comprobar("kokoro-tts", "audio_voz", "tts", prompt="Hola", idioma="es")
        self.assertEqual((d["peticion"]["parametros"]["idioma"], d["peticion"]["parametros"]["voz"]), ("e", "ef_dora"))
        d = self.bien("audio_voz", "tts", prompt="Hello", idioma="en")
        self.assertEqual(d["peticion"]["parametros"]["voz"], "af_heart")
        self.assertEqual(self.bien("audio_voz", "tts", prompt="Hola", voz="Dora")["peticion"]["parametros"]["voz"], "ef_dora")

    def test_una_voz_que_no_existe_dice_las_que_hay(self):
        self.assertIn("af_heart, ef_dora", self.proponer("audio_voz", "tts", prompt="Hola", voz="nadie",
                                                          modelo="Kokoro")["impedimento"])

    def test_transcribir(self):
        audio = self.entrada(UUID, "audio.wav")
        d = self.comprobar("whisper-stt", "audio_voz", "stt", idioma="es", entradas={"audio": audio})
        self.assertEqual(d["peticion"]["parametros"]["idioma"], "es")

    def test_clonar_y_convertir_la_voz(self):
        audio, otra = self.entrada(UUID, "audio.wav"), self.entrada("1" + UUID[1:], "audio.wav")
        d = self.comprobar("qwen3tts-clonacion", "audio_voz", "clonacion", prompt="Hola", texto_referencia="Buenas",
                           entradas={"referencia": audio}, consentimiento="autorizada")
        self.assertEqual(d["peticion"]["consentimiento"], "autorizada")
        self.comprobar("seedvc-conversion", "audio_voz", "conversion", consentimiento="propia",
                       entradas={"audio": audio, "referencia": otra})

    def test_musica(self):
        with mock.patch.object(generar_recursos, "_ram_total_gib", lambda: 64):
            d = self.comprobar("ace-music-flash-txt2music", "musica", "txt2music", prompt="jazz", segundos=5,
                               instrumental=True)
        p = d["peticion"]["parametros"]
        self.assertEqual((p["duracion"], p["instrumental"]), (10.0, "sí"))
        self.assertIn("recomienda", d["motivo"])
        audio = self.entrada(UUID, "audio.wav")
        d = self.comprobar("yue2-cover", "musica", "cover", prompt="rock", entradas={"audio": audio})
        self.assertEqual(d["peticion"]["letra"], "[instrumental]")
        self.comprobar("magenta-rt-acompanamiento", "musica", "acompanamiento", prompt="funk", instrumentos="drums",
                       entradas={"audio": audio})

    def test_sonidos(self):
        self.comprobar("stable-audio-3-small-sfx", "sfx", "txt2sfx", prompt="un portazo", segundos=2)
        audio = self.entrada(UUID, "audio.wav")
        self.comprobar("stable-audio-3-small-audio", "audio", "txt2audio", prompt="lluvia")
        self.comprobar("stable-audio-3-small-audio-transform", "audio", "audio2audio", prompt="lejano",
                       entradas={"audio": audio})

    def test_3d(self):
        foto = self.entrada(UUID, "imagen.png")
        self.comprobar("trellis-malla", "3d", "img2mesh", entradas={"imagen": foto})
        self.comprobar("idol-splat", "3d", "img2splat", entradas={"imagen": foto})


    def test_sin_modo_lo_dice_lo_que_se_aporta(self):
        dado = {"imagen": UUID, "imagen_final": UUID, "mascara": UUID, "audio": UUID}
        for tipo, roles, campos, modo in (
                ("imagen", (), {}, "txt2img"), ("imagen", ("imagen",), {}, "img2img"),
                ("imagen", ("imagen", "mascara"), {}, "inpaint"), ("imagen", ("imagen",), {"ampliar": 2}, "upscale"),
                ("video", (), {}, "txt2vid"), ("video", ("imagen",), {}, "img2vid"),
                ("video", ("imagen", "imagen_final"), {}, "flf2vid"), ("musica", (), {}, "txt2music"),
                ("musica", ("audio",), {}, "cover"), ("musica", ("audio",), {"instrumentos": "drums"}, "acompanamiento"),
                ("audio", (), {}, "txt2audio"), ("audio", ("audio",), {}, "audio2audio"), ("audio_voz", (), {}, None)):
            with self.subTest(tipo=tipo, modo=modo):
                # Un argumento que no llega puede venir como nulo: no cuenta como aportado.
                self.assertEqual(eleccion._modo({"tipo": tipo, "entradas": {r: dado[r] for r in roles}, "ampliar": None,
                                                 **campos}), modo)
        self.assertEqual(self.bien("video", prompt="olas")["peticion"]["modo"], "txt2vid")


class TestTranscripcion(Base):
    def oido(self, nombre, contenido):
        ruta = os.path.join(self.raiz, nombre)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(contenido)
        trabajo = {"id": JOB, "tipo": generar.TIPO, "estado": "completado",
                   "meta": {"receta": {"modo": "stt"}, "salidas": [{"ruta": ruta, "mime": generar._mime(ruta)}]}}
        return generar.estado(JOB, trabajos_mod=mock.Mock(leer=lambda _: trabajo))

    def test_el_estado_trae_el_texto_oido(self):
        self.assertEqual(self.oido("a.txt", "Buenos días")["resultado"], {"texto": "Buenos días"})
        self.assertEqual(self.oido("b.json", '{"texto": "Buenas", "segmentos": []}')["resultado"], {"texto": "Buenas"})
        largo = self.oido("c.txt", "a" * (generar.MAX_TRANSCRIPCION + 5))["resultado"]["texto"]
        self.assertEqual((len(largo), largo[-1]), (generar.MAX_TRANSCRIPCION + 1, "…"))
        for nombre, roto in (("d.json", "[1]"), ("e.json", "{"), ("f.txt", "")):
            self.assertNotIn("resultado", self.oido(nombre, roto))


class TestReglaCompartida(unittest.TestCase):
    """El Estudio se prueba con estas mismas fixtures: si la regla cambia aquí, cambia para los dos."""

    def test_los_predeterminados_de_un_inventario_real(self):
        fixtures = Path(__file__).resolve().parents[3] / "App/Tests/GestorModelosTests/Fixtures"
        if not fixtures.is_dir():
            self.skipTest("sin las fixtures de la app")
        contrato, esperado = (json.loads((fixtures / f"{nombre}_musica_real.json").read_text(encoding="utf-8"))
                              for nombre in ("generar_recursos", "predeterminados"))
        self.assertEqual(eleccion.predeterminados(contrato), esperado)

    def test_una_familia_con_relevo_solo_si_no_hay_otra(self):
        def eleccion_con(*familias):
            plantilla = {"id": "x", "version": 1, "tipo": "imagen", "modo": "txt2img", "motor": "comfyui"}
            recursos = [recurso(f"m/{f}", "diffusion_models", f, plantillas=["x@v1"], cuantizacion=c) for f, c in familias]
            contrato = {"recursos": recursos, "plantillas": [plantilla], "motores": {"comfyui": {"instalado": True}}}
            return eleccion.predeterminados(contrato)["imagen.txt2img"]["modelo"]
        self.assertEqual(eleccion_con(("sdxl", "fp16"), ("zimage", "q4")), "m/zimage")
        self.assertEqual(eleccion_con(("sdxl", "q4"), ("sd15", "fp16")), "m/sd15")


class TestEleccion(Base):
    def primero(self, *args, **campos):
        return self.bien(*args, **campos)["modelo"]["nombre"]

    def test_antes_lo_que_cabe_y_luego_la_calidad(self):
        self.assertEqual(self.primero("imagen", "txt2img", prompt="x"), "Dibujo")
        contrato = generar.recursos_contrato()
        dibujo = next(r for r in contrato["recursos"] if r["nombre"] == "Dibujo")
        dibujo["requisitos_por_plantilla"]["sdxl-txt2img"]["cabe_ahora"] = False
        self.assertEqual(eleccion.predeterminados(contrato)["imagen.txt2img"],
                         {"modelo": "checkpoints/retrato-fp8.safetensors", "plantilla": "sdxl-txt2img@v1", "listo": True})
        for r in contrato["recursos"]:
            for req in (r.get("requisitos_por_plantilla") or {}).values():
                req["cabe_ahora"] = False
        d = eleccion.proponer({"version_contrato": 1, "tipo": "imagen", "modo": "txt2img", "prompt": "x"},
                              contrato=contrato)
        self.assertEqual((d["modelo"]["nombre"], d["impedimento"]), ("Dibujo", None))
        self.assertIn("esperará", d["aviso"])

    def test_antes_un_motor_instalado_y_un_modelo_completo(self):
        contrato = generar.recursos_contrato()
        contrato["motores"]["mlx-audio"]["instalado"] = False
        self.assertIsNotNone(eleccion.predeterminados(contrato)["audio_voz.tts"])
        d = eleccion.proponer({"version_contrato": 1, "tipo": "audio_voz", "modo": "tts", "prompt": "x"},
                              contrato=contrato)
        self.assertIn("mlx-audio", d["impedimento"])
        self.lista.append(recurso("diffusion_models/krea2-fp32.safetensors", "diffusion_models", "krea2", nombre="Krea"))
        self.assertEqual(self.primero("imagen", "txt2img", prompt="x"), "Dibujo")   # a Krea le faltan piezas

    def test_el_modelo_pedido_manda_y_uno_que_no_sirve_se_dice(self):
        self.assertEqual(self.primero("imagen", "txt2img", prompt="x", modelo="retrato"), "Retrato")
        self.assertIn("«Kokoro»", self.proponer("imagen", "txt2img", prompt="x", modelo="Kokoro")["impedimento"])
        self.assertIn("ha", self.proponer("video", "flf2vid", prompt="x")["impedimento"])

    def test_antes_el_que_cumple_lo_pedido(self):
        """Kokoro va antes por nombre, pero no habla alemán ni admite instrucciones."""
        self.assertEqual(self.primero("audio_voz", "tts", prompt="Hallo", idioma="de"), "Voz Custom")
        self.assertEqual(self.primero("audio_voz", "tts", prompt="Hola", instrucciones="susurra"), "Voz Custom")
        self.assertEqual(self.bien("audio_voz", "tts", prompt="Hej", idioma="sv")["sin_efecto"], ["idioma"])

    def test_la_lora_pedida_lleva_a_un_modelo_que_la_admita(self):
        self.lista += [recurso("checkpoints/viejo-fp8.safetensors", "checkpoints", "sd15", nombre="Viejo"),
                       recurso("loras/acuarela.safetensors", "loras", "sd15", nombre="Acuarela", peso_recomendado=0.6)]
        d = self.bien("imagen", "txt2img", prompt="x", lora="acuarela", cantidad=3)
        self.assertEqual((d["modelo"]["nombre"], d["peticion"]["parametros"]["lote"]), ("Viejo", 3))
        self.assertEqual([(lora["id"], lora["peso_modelo"]) for lora in d["peticion"]["loras"]],
                         [("loras/acuarela.safetensors", 0.6)])
        self.assertIn("«acuarela»", self.proponer("imagen", "txt2img", prompt="x", lora="acuarela",
                                                  modelo="Dibujo")["impedimento"])

    def test_varias_piezas_del_mismo_tipo_no_bloquean(self):
        self.lista.append(recurso("vae/otra/wan2.2_vae.safetensors", "vae", None, archivo="wan2.2_vae.safetensors"))
        d = self.bien("video", "txt2vid", prompt="olas")
        self.assertIn(d["peticion"]["componentes"]["vae"]["id"],
                      ("vae/otra/wan2.2_vae.safetensors", "vae/wan2.2_vae.safetensors"))

    def test_sin_una_pieza_remite_a_su_descarga(self):
        self.lista = [r for r in self.lista if r["carpeta"] != "vae"]
        d = self.proponer("video", "txt2vid", prompt="olas")
        self.assertIsNone(d["peticion"])
        self.assertIn("generacion_componentes", d["impedimento"])
        self.assertEqual(d["modelo"]["nombre"], "Wan 5B")

    def test_no_se_pide_la_voz_de_nadie_sin_consentimiento(self):
        audio = self.entrada(UUID, "audio.wav")
        d = self.proponer("audio_voz", "clonacion", prompt="Hola", texto_referencia="Buenas",
                          entradas={"referencia": audio})
        self.assertIsNone(d["peticion"])
        self.assertIn("voz_clonar", d["impedimento"])

    def test_el_contrato_publica_los_predeterminados(self):
        elegidos = generar.recursos_contrato()["predeterminados"]
        self.assertEqual(elegidos["imagen.txt2img"]["modelo"], "checkpoints/dibujo-fp16.safetensors")
        self.assertEqual(elegidos["3d.img2mesh"], {"modelo": None, "plantilla": "trellis-malla@v1", "listo": True})
        self.assertNotIn("video.flf2vid", elegidos)


class TestPartida(Base):
    def test_solo_ids_nunca_rutas(self):
        self.entrada(UUID, "imagen.png")
        for ident in ("/etc/hosts", "../../etc/hosts", "..", "no-existe-nada"):
            d = self.proponer("3d", "img2mesh", entradas={"imagen": ident})
            self.assertIn("No hay ninguna imagen", d["impedimento"], ident)
        self.entrada("2" + UUID[1:], "audio.wav")
        self.assertIsNotNone(self.proponer("3d", "img2mesh", entradas={"imagen": "2" + UUID[1:]})["impedimento"])
        self.assertIn("imagenes_de_partida", self.proponer("3d", "img2mesh")["impedimento"])

    def test_no_sigue_enlaces(self):
        os.makedirs(os.path.join(rutas.GENERACIONES, "entradas", UUID))
        fuera = os.path.join(self.raiz, "fuera.png")
        with open(fuera, "wb") as f:
            f.write(PNG)
        os.symlink(fuera, os.path.join(rutas.GENERACIONES, "entradas", UUID, "imagen.png"))
        self.assertIsNotNone(self.proponer("3d", "img2mesh", entradas={"imagen": UUID})["impedimento"])
        self.assertEqual(eleccion.entradas({"version_contrato": 1})["elementos"], [])

    def test_lista_lo_de_la_galeria_y_lo_anadido_sin_rutas(self):
        self.guardada(self.bien("imagen", "txt2img", prompt="secreto")["peticion"])
        self.entrada(UUID, "audio.wav")
        d = eleccion.entradas({"version_contrato": 1})
        self.assertEqual({(e["id"], e["clase"], e["de"]) for e in d["elementos"]},
                         {(JOB, "imagen", "galeria"), (UUID, "audio", "estudio")})
        self.assertNotIn(self.raiz, json.dumps(d))
        self.assertNotIn("secreto", json.dumps(d))
        solo = eleccion.entradas({"version_contrato": 1, "clase": "audio"})["elementos"]
        self.assertEqual([e["id"] for e in solo], [UUID])
        self.assertIsNotNone(eleccion.entradas({"version_contrato": 1, "clase": "todo"})["error"])
        self.bien("3d", "img2mesh", entradas={"imagen": JOB})


class TestRepetir(Base):
    def test_repite_la_receta_con_otra_semilla(self):
        original = self.bien("imagen", "txt2img", prompt="un faro", negativo="gente", ancho=768, semilla=7)["peticion"]
        self.guardada(original)
        d = self.bien(repetir=JOB)
        self.assertEqual({k: v for k, v in d["peticion"].items() if k in ("prompt", "negativo", "modelo", "plantilla")},
                         {k: original[k] for k in ("prompt", "negativo", "modelo", "plantilla")})
        self.assertEqual(d["peticion"]["parametros"]["ancho"], 768)
        self.assertNotEqual(d["peticion"]["parametros"]["seed"], 7)
        d = self.bien(repetir=JOB, prompt="un puerto", semilla=7)
        self.assertEqual((d["peticion"]["prompt"], d["peticion"]["parametros"]["seed"]), ("un puerto", 7))

    def test_no_hereda_el_consentimiento_ni_el_origen(self):
        audio = self.entrada(UUID, "audio.wav")
        clon = self.bien("audio_voz", "clonacion", prompt="Hola", texto_referencia="Buenas",
                         entradas={"referencia": audio}, consentimiento="autorizada")["peticion"]
        self.guardada(clon, origen="operador", efimero=False)
        d = self.proponer(repetir=JOB)
        self.assertIsNone(d["peticion"])
        self.assertIn("voz_clonar", d["impedimento"])

    def test_conserva_de_que_generacion_salio_la_entrada(self):
        foto = self.entrada(UUID, "imagen.png")
        peticion = self.bien("imagen", "img2img", prompt="x", entradas={"imagen": foto})["peticion"]
        peticion["entradas"][0]["origen_job_id"] = "c" * 12
        self.guardada(peticion)
        self.assertEqual(self.bien(repetir=JOB)["peticion"]["entradas"], peticion["entradas"])

    def test_una_letra_guardada_no_se_pierde(self):
        audio = self.entrada(UUID, "audio.wav")
        letra = "[verse]\nBajo el sol"
        self.guardada(self.bien("musica", "cover", prompt="rock", letra=letra, entradas={"audio": audio})["peticion"])
        self.assertEqual(self.bien(repetir=JOB)["peticion"]["letra"], letra)

    def test_lo_que_ya_no_esta_se_dice(self):
        self.guardada(self.bien("imagen", "txt2img", prompt="x")["peticion"])
        self.assertIn("«ffffffffffff»", self.proponer(repetir="f" * 12)["impedimento"])
        self.lista = [r for r in self.lista if r["nombre"] != "Dibujo"]
        self.assertIn("dibujo", self.proponer(repetir=JOB)["impedimento"])


class TestEntradaMalFormada(Base):
    def test_se_rechaza_con_su_codigo(self):
        base = {"version_contrato": 1, "tipo": "imagen", "modo": "txt2img"}
        for campos in ({"otro": 1}, {"prompt": 3}, {"ancho": "mil"}, {"semilla": True}, {"segundos": -1},
                       {"consentimiento": "sí"}, {"tipo": []}, {"entradas": ["x"]}, {"entradas": {"ruta": "x"}}, {"entradas": {"imagen": 3}}):
            self.assertEqual(eleccion.proponer({**base, **campos})["error"]["codigo"], "entrada", campos)
        self.assertEqual(self.proponer("audio_voz")["error"]["codigo"], "entrada")
        self.assertEqual(self.proponer("imagen", "otro")["error"]["codigo"], "entrada")
        self.assertEqual(eleccion.proponer({"tipo": "imagen"})["error"]["codigo"], "entrada")


if __name__ == "__main__":
    unittest.main()
