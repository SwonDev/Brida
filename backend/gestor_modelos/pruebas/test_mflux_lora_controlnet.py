"""LoRAs nativas y ControlNet en MFLUX; qlip-mlx opt-in.

En un subproceso con GESTOR_PRUEBA y una carpeta temporal creada por la prueba dentro del aislamiento de pruebas (nunca datos
reales). Sin pesos reales: la LoRA, la imagen de entrada y la instantánea del modelo son fixtures; los pesos de
ControlNet no se descargan y qlip-mlx no se instala. Lo que sí llega a la implementación real: la sonda
`mflux-capabilities` del MFLUX instalado (la pila de LoRA), el adaptador `_mflux` completo con un doble del
proceso externo, y el lanzador de qlip-mlx ejecutado por el Python del entorno de MFLUX (con un doble de
`qlip_mlx`, porque el paquete no está instalado).
"""
from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
import zlib
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import casos_deteccion as banco   # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
NVME = rutas.NVME
NVME_PRUEBAS = os.environ.get("GESTOR_TMP_PRUEBAS", rutas.NVME_PRUEBAS)
CANARIO = "canario-r4-13-9c1e7 una casa azul junto al mar"
SHA = "c" * 64
REV = "a" * 40
DISPONIBLE = {"instalado": True, "disponible": True, "version": "0.1.0", "mlx": "0.31.0", "motivo": None}
NO_DISPONIBLE = {"instalado": False, "disponible": False, "version": None, "mlx": None,
                 "motivo": "qlip-mlx no está instalado en el entorno de MFLUX"}


def _mflux_real(binario, version_instalada) -> tuple[str | None, str | None]:
    """(binario, versión) del MFLUX instalado de verdad, o (None, None).

    Dentro del aislamiento la carpeta de runtimes es la del sandbox; el motor real vive en la del HOME o en la
    del volumen (según por dónde vaya la migración), y aquí se mira en las dos con las funciones reales de
    `motores` (las pruebas las sustituyen por un doble).
    """
    from gestor_modelos import rutas
    for base in (os.path.join(rutas.H_CANONICO, "AI", "runtimes"), os.path.join(rutas.NVME, "runtimes")):
        with mock.patch.object(rutas, "RUNTIMES", base), mock.patch.object(rutas, "RUNTIMES_DEDICADOS", base):
            ruta, version = binario("mflux"), version_instalada("mflux")
        if ruta:
            return ruta, version
    return None, None


def _png(ancho: int = 1, alto: int = 1) -> bytes:
    """Un PNG válido y mínimo (el adaptador limpia sus metadatos y lee sus dimensiones)."""
    def bloque(tipo: bytes, datos: bytes) -> bytes:
        return struct.pack(">I", len(datos)) + tipo + datos + struct.pack(">I", zlib.crc32(tipo + datos) & 0xFFFFFFFF)
    ihdr = struct.pack(">IIBBBBB", ancho, alto, 8, 2, 0, 0, 0)
    idat = zlib.compress(b"\x00" + b"\xff\x00\x00" * ancho * alto)
    return b"\x89PNG\r\n\x1a\n" + bloque(b"IHDR", ihdr) + bloque(b"IDAT", idat) + bloque(b"IEND", b"")


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        sandbox = tempfile.mkdtemp(prefix="gestor-r413-", dir=rutas.NVME_PRUEBAS)
        # Volumen sintético por la vía oficial: `rutas` valida que cuelgue del sandbox antes de usarlo.
        volumen = os.path.join(sandbox, "volumen")
        os.makedirs(volumen, exist_ok=True)
        try:
            r = subprocess.run(
                [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_mflux_lora_controlnet", "-v"],
                cwd=LIB, capture_output=True, text=True,
                env={**os.environ, "GESTOR_PRUEBA": sandbox, "GESTOR_PRUEBA_RAIZ": volumen,
                     "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        finally:
            shutil.rmtree(sandbox, ignore_errors=True)
        self.assertEqual(r.returncode, 0, r.stdout[-4000:] + r.stderr[-6000:])
        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import generar, motor_mflux, motores, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.g, self.mf, self.rutas, self.motores = generar, motor_mflux, rutas, motores
        # La carpeta temporal va al espacio de pruebas del volumen, fuera del sandbox: `rutas.dentro_nvme` la
        # admite como scratch y los recursos de fixture se ven como recursos instalados.
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="r413-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        for nombre, valor in (("IMAGEN", os.path.join(self.raiz, "imagen")),
                              ("GENERACIONES", os.path.join(self.raiz, "gen")),
                              ("HF_HUB", os.path.join(self.raiz, "hub"))):
            p = mock.patch.object(rutas, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        with contextlib.suppress(OSError):
            os.unlink(rutas.estado(motor_mflux.ARCHIVO_QLIP))   # cada prueba empieza con el interruptor apagado
        # El entorno de MFLUX de la prueba: sus órdenes y su Python (el proceso externo es un doble).
        self.bin = os.path.join(self.raiz, "mflux", "actual", ".venv", "bin")
        os.makedirs(self.bin, exist_ok=True)
        for nombre in ("python", "mflux-generate", "mflux-generate-flux2", "mflux-generate-controlnet"):
            ruta = os.path.join(self.bin, nombre)
            with open(ruta, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\n")
            os.chmod(ruta, 0o755)
        self._binario, self._version = motores.binario, motores.version_instalada   # los reales, sin el doble
        p = parches_motores.parchear(motores, "binario",
                              lambda m: os.path.join(self.bin, "mflux-generate") if m == "mflux" else None)
        p.start()
        self.addCleanup(p.stop)

    # ── fixtures ──
    def repo(self, nombre="org/flux-dev", rev=REV):
        snap = os.path.join(self.rutas.HF_HUB, "models--" + nombre.replace("/", "--"), "snapshots", rev)
        os.makedirs(snap, exist_ok=True)
        with open(os.path.join(snap, "model_index.json"), "w", encoding="utf-8") as f:
            json.dump({"_class_name": "FluxPipeline"}, f)
        return f"hf:{nombre}@{rev}"

    def lora(self, rel="loras/Flux.1 D/estilo.safetensors", base="Flux.1 D", claves=None, **kw):
        claves = claves or ["lora_unet_double_blocks_0_img_attn_proj.lora_down.weight",
                            "lora_unet_double_blocks_0_img_attn_proj.lora_up.weight"]
        ruta = os.path.join(self.rutas.IMAGEN, rel)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        cabecera = {"__metadata__": {"format": "pt"},
                    **{k: {"dtype": "F16", "shape": [1, 1], "data_offsets": [0, 2]} for k in claves}}
        crudo = json.dumps(cabecera).encode()
        with open(ruta, "wb") as f:
            f.write(struct.pack("<Q", len(crudo)) + crudo + b"\x00\x00")
        sha = hashlib.sha256(open(ruta, "rb").read()).hexdigest()
        with open(ruta + ".civitai.json", "w", encoding="utf-8") as f:
            json.dump({"origen": "civitai", "nombre": "Estilo", "baseModel": base, "sha256": sha, **kw}, f)
        return rel, sha

    def modelo(self, rel, base=None, sha=SHA, nombre="Prueba"):
        ruta = os.path.join(self.rutas.IMAGEN, rel)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(banco.pesos(rel))
        with open(ruta + ".civitai.json", "w", encoding="utf-8") as f:
            json.dump({"origen": "civitai", "nombre": nombre, "baseModel": base, "sha256": sha}, f)
        return rel

    def entrada(self, nombre="entrada.png"):
        ruta = os.path.join(self.rutas.GENERACIONES, "entradas", nombre)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(_png())
        return ruta

    def pesos_controlnet(self):
        carpeta = os.path.join(self.rutas.HF_HUB, "models--" + self.mf.REPO_CONTROLNET.replace("/", "--"),
                               "snapshots", self.mf.REVISION_CONTROLNET)
        os.makedirs(carpeta, exist_ok=True)
        with open(os.path.join(carpeta, "diffusion_pytorch_model.safetensors"), "wb") as f:
            f.write(banco.pesos("x.safetensors"))
        return carpeta

    def falso_capacidades(self, contenido=None, codigo=0):
        """Un `mflux-capabilities` de fixture que cuenta cuántas veces se ejecuta."""
        ruta = os.path.join(self.bin, "mflux-capabilities")
        with open(ruta, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\necho x >> " + os.path.join(self.raiz, "sondeas.txt") + "\n")
            f.write("cat <<'FIN'\n" + contenido + "\nFIN\n" if contenido is not None else f"exit {codigo}\n")
        os.chmod(ruta, 0o755)
        return os.path.join(self.raiz, "sondeas.txt")

    def sondeas(self):
        try:
            return len(open(os.path.join(self.raiz, "sondeas.txt")).read().splitlines())
        except OSError:
            return 0

    def datos(self, **cambios):
        d = {"version_contrato": 1, "tipo": "imagen", "modo": "txt2img", "motor_id": "mflux",
             "plantilla": {"id": "mflux-flux", "version": 1}, "modelo": {"id": self.repo(), "revision": REV},
             "prompt": CANARIO, "negativo": "", "parametros": {"pasos": 4, "seed": 7}}
        d.update(cambios)
        return d

    def controlnet(self, **cambios):
        return self.datos(modo="img2img", plantilla={"id": "mflux-flux-controlnet", "version": 1},
                          entradas=[{"rol": "imagen", "ruta": self.entrada()}], **cambios)

    def error(self, **cambios):
        with self.assertRaises(self.g.ErrorEntrada) as c:
            self.g.validar(self.datos(**cambios))
        return c.exception.codigo


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestPilaLora(Base):
    def test_sonda_real_del_mflux_instalado(self):
        """La pila de LoRA se decide con `mflux-capabilities` del MFLUX instalado (no carga pesos)."""
        real, version = _mflux_real(self._binario, self._version)
        if real is None:
            self.skipTest("MFLUX no está instalado en esta máquina")
        with parches_motores.parchear(self.motores, "binario", lambda m: real if m == "mflux" else None), \
                parches_motores.parchear(self.motores, "version_instalada", lambda m: version if m == "mflux" else None):
            cap = self.mf.capacidades("mflux-generate", refrescar=True)
            self.assertEqual(cap["estado"], "verificada", cap["motivo"])
            self.assertEqual(cap["opciones"].get("--lora"), "honored")
            self.assertIs(self.mf.honra("mflux-generate", "--lora"), True)
            self.assertIs(self.mf.honra("mflux-generate-flux2", "--lora"), True)
            self.assertIs(self.mf.honra("mflux-generate-controlnet", "--lora"), True)
            self.assertIs(self.mf.honra("mflux-generate-controlnet", "--controlnet-image-path"), True)
            self.assertIs(self.mf.honra("mflux-generate-controlnet", "--controlnet-strength"), True)
            self.assertIs(self.mf.honra("mflux-generate", "--no-existe"), False)
            pila = self.mf.pila_lora(self.g.plantillas().values())
            self.assertEqual((pila["aplica_lora"], pila["estado"]), (True, "verificada"))
            self.assertEqual(sorted(pila["ordenes"]),
                             ["mflux-generate", "mflux-generate-controlnet", "mflux-generate-flux2"])
            self.assertEqual(pila["version"], cap["version"])
            d = self.g.recursos_contrato()
            self.assertIsNone(d["error"])
            self.assertEqual((d["motores"]["mflux"]["aplica_lora"], d["motores"]["mflux"]["pila_lora"]["estado"]),
                             (True, "verificada"))
            self.assertEqual(d["motores"]["mflux"]["pila_lora"]["version"], cap["version"])

    def test_sonda_con_un_binario_de_fixture(self):
        self.falso_capacidades(json.dumps({"schema_version": 1, "mflux_version": "0.0.0-doble", "commands": [
            {"command": "mflux-generate", "module": "mflux.x", "coverage": "full",
             "options": [{"flag": "--lora", "status": "honored"}, {"flag": "--guidance", "status": "conditional"}]}]}))
        cap = self.mf.capacidades("mflux-generate")
        self.assertEqual((cap["estado"], cap["version"], cap["modulo"]), ("verificada", "0.0.0-doble", "mflux.x"))
        self.assertEqual(cap["opciones"], {"--lora": "honored", "--guidance": "conditional"})
        self.assertIs(self.mf.honra("mflux-generate", "--lora"), True)
        self.assertIs(self.mf.honra("mflux-generate", "--guidance"), False)      # condicional: no la honra siempre
        self.assertIs(self.mf.honra("mflux-generate-flux2", "--lora"), False)     # esa orden no existe en este MFLUX
        self.assertEqual(self.sondeas(), 1)
        self.assertEqual(self.mf.capacidades("mflux-generate")["estado"], "verificada")   # la caché no vuelve a ejecutar
        self.assertEqual(self.sondeas(), 1)
        self.assertEqual(self.mf.capacidades("mflux-generate", refrescar=True)["estado"], "verificada")
        self.assertEqual(self.sondeas(), 2)
        # la caché vive en el estado y lleva la identidad del binario
        cache = json.load(open(self.rutas.estado(self.mf.ARCHIVO_CAPACIDADES), encoding="utf-8"))
        self.assertEqual(len(cache), 1)
        self.assertIn(os.path.realpath(os.path.join(self.bin, "mflux-capabilities")), next(iter(cache)))

    def test_sonda_que_falla_no_inventa(self):
        self.falso_capacidades(codigo=1)
        cap = self.mf.capacidades("mflux-generate")
        self.assertEqual((cap["estado"], cap["opciones"]), ("sin_verificar", {}))
        self.assertIn("salió con 1", cap["motivo"])
        self.assertIsNone(self.mf.honra("mflux-generate", "--lora"))
        self.falso_capacidades("esto no es un JSON")
        self.assertIn("no se entiende", self.mf.capacidades("mflux-generate", refrescar=True)["motivo"])
        self.assertEqual(self.mf.capacidades("mflux-generate", refrescar=True)["estado"], "sin_verificar")
        self.falso_capacidades(json.dumps({"schema_version": 1, "commands": []}))
        self.assertIn("ninguna orden", self.mf.capacidades("mflux-generate", refrescar=True)["motivo"])
        with self.assertRaises(ValueError):
            self.mf.capacidades("mflux-capabilities")

    def test_un_fallo_pasajero_no_se_queda_pegado(self):
        # Un fallo de la sonda se recuerda 5 minutos (para no repetir una sonda que tarda), no para siempre.
        from gestor_modelos import util
        self.falso_capacidades(codigo=1)
        self.assertEqual(self.mf.capacidades("mflux-generate")["estado"], "sin_verificar")
        self.assertEqual(self.sondeas(), 1)
        self.assertEqual(self.mf.capacidades("mflux-generate")["estado"], "sin_verificar")   # dentro del plazo
        self.assertEqual(self.sondeas(), 1)
        ruta = self.rutas.estado(self.mf.ARCHIVO_CAPACIDADES)
        cache = util.leer_json(ruta, {})
        clave = next(iter(cache))
        self.assertIsInstance(cache[clave]["ts"], float)
        cache[clave]["ts"] = time.time() - self.mf.CAPACIDADES_FALLO_TTL_S - 1
        util.guardar_json(ruta, cache)
        self.falso_capacidades(json.dumps({"schema_version": 1, "mflux_version": "0.0.0-doble", "commands": [
            {"command": "mflux-generate", "module": "mflux.x", "coverage": "full",
             "options": [{"flag": "--lora", "status": "honored"}]}]}))
        cap = self.mf.capacidades("mflux-generate")
        self.assertEqual((cap["estado"], cap["opciones"].get("--lora")), ("verificada", "honored"))
        self.assertEqual(self.sondeas(), 2)

    def test_una_cache_con_forma_rara_no_tumba(self):
        # Una entrada de la caché que no es la que escribe este módulo se ignora: se vuelve a preguntar.
        from gestor_modelos import util
        self.falso_capacidades(json.dumps({"schema_version": 1, "mflux_version": "0.0.0-doble", "commands": [
            {"command": "mflux-generate", "module": "mflux.x", "coverage": "full",
             "options": [{"flag": "--lora", "status": "honored"}]}]}))
        ruta = self.rutas.estado(self.mf.ARCHIVO_CAPACIDADES)
        clave = self.mf._identidad(os.path.join(self.bin, "mflux-capabilities"))
        for ficha in ({"estado": "verificada"}, {"ordenes": {}}, "no es una ficha", None, 7):
            util.guardar_json(ruta, {clave: ficha})
            cap = self.mf.capacidades("mflux-generate")
            self.assertEqual((cap["estado"], cap["opciones"].get("--lora")), ("verificada", "honored"), ficha)

    def test_pila_sin_verificar_incompatible_y_sin_plantillas(self):
        # Sin binario de capacidades (el doble de la prueba no lo trae): no se afirma ni se desmiente.
        pila = self.mf.pila_lora(self.g.plantillas().values())
        self.assertEqual((pila["aplica_lora"], pila["estado"]), (True, "sin_verificar"))
        self.assertEqual(sorted(pila["ordenes"]),
                         ["mflux-generate", "mflux-generate-controlnet", "mflux-generate-flux2"])
        self.assertIn("mflux-capabilities", pila["motivo"])
        self.assertEqual(self.mf.pila_lora([{"id": "x", "version": 1, "motor": "comfyui", "admite_loras": True}]),
                         {"aplica_lora": False, "estado": "sin_plantillas", "ordenes": {}, "version": None,
                          "motivo": "ninguna plantilla de MFLUX declara LoRA"})
        # Un MFLUX cuyas órdenes no honran --lora: incompatible, y aplica_lora es False.
        self.falso_capacidades(json.dumps({"schema_version": 1, "mflux_version": "0.0.0", "commands": [
            {"command": orden, "module": "m", "coverage": "full", "options": [{"flag": "--lora", "status": "ignored"}]}
            for orden in ("mflux-generate", "mflux-generate-flux2", "mflux-generate-controlnet")]}))
        pila = self.mf.pila_lora(self.g.plantillas().values())
        self.assertEqual((pila["aplica_lora"], pila["estado"]), (False, "incompatible"))
        self.assertEqual([o["honra"] for o in pila["ordenes"].values()], [False, False, False])

    def test_contrato_de_recursos_publica_la_pila(self):
        d = self.g.recursos_contrato()
        m = d["motores"]["mflux"]
        self.assertEqual((m["aplica_lora"], m["pila_lora"]["estado"]), (True, "sin_verificar"))
        self.assertTrue(d["motores"]["comfyui"]["aplica_lora"])
        self.assertNotIn("pila_lora", d["motores"]["comfyui"])
        pl = next(p for p in d["plantillas"] if p["id"] == "mflux-flux-controlnet")
        self.assertEqual((pl["modo"], pl["entradas_requeridas"], pl["admite_loras"]), ("img2img", ["imagen"], True))
        self.assertEqual((pl["controlnet"]["repo"], pl["controlnet"]["revision"]),
                         (self.mf.REPO_CONTROLNET, self.mf.REVISION_CONTROLNET))
        self.assertIsNone(next(p for p in d["plantillas"] if p["id"] == "mflux-flux")["controlnet"])
        self.assertNotIn(CANARIO, json.dumps(d))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestLoraCompatible(Base):
    def test_cabeceras_de_lora(self):
        casos = {
            "kohya": (["lora_unet_double_blocks_0_img_attn_proj.lora_down.weight"], True),
            "peft": (["transformer.double_transformer_blocks.0.attn.to_q.lora_A.weight"], True),
            "lokr": (["lokr_w1", "lokr_w2"], True),
            "dora": (["lora_unet_x.lora_down.weight", "lora_unet_x.lora_magnitude_vector"], False),
            "dora_peft": (["transformer.x.lora_A.weight", "transformer.x.dora_scale"], False),
            "sin_lora": (["double_blocks.0.img_attn.proj.weight"], False),
        }
        for nombre, (claves, esperado) in casos.items():
            rel, _ = self.lora(f"loras/Flux.1 D/{nombre}.safetensors", claves=claves)
            bien, motivo = self.mf.lora_compatible(os.path.join(self.rutas.IMAGEN, rel))
            self.assertEqual(bien, esperado, (nombre, motivo))
            self.assertTrue(motivo)
        fuera = os.path.join(self.raiz, "fuera")
        os.makedirs(fuera, exist_ok=True)
        with open(os.path.join(fuera, "x.gguf"), "wb") as f:
            f.write(b"GGUF")
        self.assertIn(".safetensors", self.mf.lora_compatible(os.path.join(fuera, "x.gguf"))[1])
        with open(os.path.join(fuera, "roto.safetensors"), "wb") as f:
            f.write(b"\x00" * 4)
        self.assertIn("cabecera", self.mf.lora_compatible(os.path.join(fuera, "roto.safetensors"))[1])

    def test_validar_rechaza_una_lora_dora_en_mflux(self):
        rel, sha = self.lora("loras/Flux.1 D/dora.safetensors",
                             claves=["lora_unet_x.lora_down.weight", "lora_unet_x.lora_magnitude_vector"])
        with self.assertRaises(self.g.ErrorEntrada) as c:
            self.g.validar(self.datos(loras=[{"id": rel, "sha256": sha}]))
        self.assertEqual(c.exception.codigo, "plantilla")
        self.assertIn("DoRA", str(c.exception))
        rel, sha = self.lora()
        receta, _, _ = self.g.validar(self.datos(loras=[{"id": rel, "sha256": sha, "peso_modelo": 0.7}]))
        self.assertEqual((receta["loras"][0]["id"], receta["loras"][0]["peso_modelo"], receta["loras"][0]["sha256"]),
                         (rel, 0.7, sha))

    def test_validar_rechaza_la_lora_si_la_orden_no_la_aplica(self):
        self.falso_capacidades(json.dumps({"schema_version": 1, "mflux_version": "0.0.0", "commands": [
            {"command": "mflux-generate", "module": "m", "coverage": "full",
             "options": [{"flag": "--lora", "status": "ignored"}]}]}))
        rel, sha = self.lora()
        with self.assertRaises(self.g.ErrorEntrada) as c:
            self.g.validar(self.datos(loras=[{"id": rel, "sha256": sha}]))
        self.assertEqual(c.exception.codigo, "plantilla")
        self.assertIn("no aplica LoRA", str(c.exception))
        # sin LoRA en la petición, la misma orden sirve para generar
        self.assertEqual(self.g.validar(self.datos())[0]["motor_id"], "mflux")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestControlNet(Base):
    def test_plantilla_y_modelos(self):
        pl = self.g.plantillas()[("mflux-flux-controlnet", 1)]
        self.assertEqual((pl["binario"], pl["modo"], pl["bases_mflux"], pl["admite_loras"]),
                         ("mflux-generate-controlnet", "img2img", ["dev"], True))
        self.assertEqual(self.g.base_de_mflux("org/flux-dev", pl), "dev")
        self.assertTrue(self.g._modelo_sirve_para({"motor": "mflux", "familia": "flux", "id": f"hf:org/flux-dev@{REV}"}, pl))
        self.assertFalse(self.g._modelo_sirve_para({"motor": "mflux", "familia": "flux", "id": f"hf:org/flux-schnell@{REV}"}, pl))
        self.assertFalse(self.g._modelo_sirve_para({"motor": "mflux", "familia": "flux", "id": f"hf:org/mi-flux@{REV}"}, pl))
        # Un repo que no parte de ningún modelo base de la plantilla ya no se ofrece para ella
        self.assertFalse(self.g._modelo_sirve_para({"motor": "mflux", "familia": "flux", "id": f"hf:org/mi-flux@{REV}"},
                                                   self.g.plantillas()[("mflux-flux", 1)]))
        self.assertTrue(self.g._modelo_sirve_para({"motor": "mflux", "familia": "flux", "id": f"hf:org/flux-schnell@{REV}"},
                                                   self.g.plantillas()[("mflux-flux", 1)]))

    def test_recursos_contrato_solo_para_dev(self):
        dev, schnell = self.repo("org/flux-dev"), self.repo("org/flux-schnell", rev="b" * 40)
        por = {r["id"]: r["plantillas"] for r in self.g.recursos_contrato()["recursos"]}
        self.assertEqual(sorted(por[dev]), ["mflux-flux-controlnet@v1", "mflux-flux@v1"])
        self.assertEqual(por[schnell], ["mflux-flux@v1"])

    def test_argumentos(self):
        # Sin `pasos` en la petición manda el defecto de la plantilla (20); con ellos, la petición.
        receta, plantilla, _ = self.g.validar(self.controlnet(parametros={"seed": 7}))
        self.assertEqual((receta["parametros"]["fuerza_control"], receta["parametros"]["pasos"]), (0.4, 20))
        self.assertEqual(self.g.validar(self.controlnet())[0]["parametros"]["pasos"], 4)
        self.assertEqual(self.mf.argumentos_controlnet(receta, self.g.plantillas()[("mflux-flux", 1)]), [])
        # Sin pesos: se dice cómo conseguirlos y no se lanza nada.
        with self.assertRaises(RuntimeError) as c:
            self.mf.argumentos_controlnet(receta, plantilla)
        self.assertIn(self.mf.REPO_CONTROLNET, str(c.exception))
        self.assertIn(self.mf.REVISION_CONTROLNET[:12], str(c.exception))
        self.assertEqual(self.mf.controlnet_estado()["presente"], False)
        # Con los pesos en la caché de HF (un fixture): los argumentos reales.
        self.pesos_controlnet()
        estado = self.mf.controlnet_estado()
        self.assertEqual((estado["presente"], estado["bytes"]), (True, len(banco.pesos("x.safetensors"))))
        self.assertEqual(self.mf.argumentos_controlnet(receta, plantilla),
                         ["--controlnet-image-path", receta["entradas"][0]["ruta"], "--controlnet-strength", "0.4"])
        receta, plantilla, _ = self.g.validar(self.controlnet(parametros={"fuerza_control": 1.0}))
        self.assertEqual(self.mf.argumentos_controlnet(receta, plantilla)[-1], "1")
        self.assertEqual(self.error(modo="img2img", plantilla={"id": "mflux-flux-controlnet", "version": 1},
                                    parametros={"fuerza_control": 1.5}), "entrada")
        # La imagen cambió desde la petición: no se usa.
        with open(receta["entradas"][0]["ruta"], "wb") as f:
            f.write(_png(ancho=2))
        with self.assertRaises(RuntimeError) as c:
            self.mf.argumentos_controlnet(receta, plantilla)
        self.assertIn("cambió desde la petición", str(c.exception))

    def test_la_orden_tiene_que_honrar_las_opciones(self):
        self.pesos_controlnet()
        self.falso_capacidades(json.dumps({"schema_version": 1, "mflux_version": "0.0.0", "commands": [
            {"command": "mflux-generate-controlnet", "module": "m", "coverage": "full",
             "options": [{"flag": "--controlnet-image-path", "status": "rejected"}]}]}))
        receta, plantilla, _ = self.g.validar(self.controlnet())
        with self.assertRaises(RuntimeError) as c:
            self.mf.argumentos_controlnet(receta, plantilla)
        self.assertIn("--controlnet-image-path", str(c.exception))

    def test_adaptador_real_con_controlnet(self):
        self.pesos_controlnet()
        rel, sha = self.lora()
        sal = self.g.iniciar(self.controlnet(loras=[{"id": rel, "sha256": sha}]), lanzar=lambda j: None)
        self.assertEqual(sal["estado"], "aceptado", sal.get("error"))
        ordenes = []
        with mock.patch.object(subprocess, "Popen", _PopenDoble(ordenes, self.bin)), \
                mock.patch.object(self.g.time, "sleep", lambda s: None):
            fin = self.g.ejecutar(sal["job_id"], adaptadores={"mflux": self.g._mflux}, turno=_turno_ok)
        self.assertEqual(fin["estado"], "completado", fin)
        orden = ordenes[0]
        self.assertEqual(orden[:2], [os.path.join(self.bin, "mflux-generate-controlnet"), "--model"])
        self.assertTrue(orden[2].endswith(os.path.join("models--org--flux-dev", "snapshots", REV)))
        self.assertEqual(orden[orden.index("--base-model") + 1], "dev")
        self.assertEqual(orden[orden.index("--controlnet-image-path") + 1], sal["receta"]["entradas"][0]["ruta"])
        self.assertEqual(orden[orden.index("--controlnet-strength") + 1], "0.4")
        self.assertEqual(orden[orden.index("--lora") + 1], os.path.realpath(os.path.join(self.rutas.IMAGEN, rel)))
        self.assertEqual(orden[orden.index("--lora") + 2], "1")
        self.assertIn("--no-exif", orden)
        est = self.g.estado(sal["job_id"])
        self.assertEqual((est["estado"], est["metricas"]["resolucion"]), ("completado", "1024x1024"))
        self.assertNotIn(CANARIO, json.dumps(est))

    def test_adaptador_real_sin_pesos_de_controlnet(self):
        sal = self.g.iniciar(self.controlnet(), lanzar=lambda j: None)
        ordenes = []
        with mock.patch.object(subprocess, "Popen", _PopenDoble(ordenes, self.bin)), \
                mock.patch.object(self.g.time, "sleep", lambda s: None):
            fin = self.g.ejecutar(sal["job_id"], adaptadores={"mflux": self.g._mflux}, turno=_turno_ok)
        self.assertEqual(fin["estado"], "fallido")
        self.assertEqual(ordenes, [])   # no se lanza nada
        est = self.g.estado(sal["job_id"])
        self.assertIn(self.mf.REPO_CONTROLNET, est["error"]["mensaje"])


def _turno_ok(trabajo, motor, bytes_modelo):
    import contextlib

    @contextlib.contextmanager
    def ctx():
        yield ""
    return ctx()


class _ProcDoble:
    def __init__(self, cwd):
        self.cwd, self.returncode, self._vueltas, self._escrito = cwd, None, 0, False

    def poll(self):
        self._vueltas += 1
        if self._vueltas == 1:
            return None
        if not self._escrito:
            self._escrito = True
            with open(os.path.join(self.cwd, "salida.png"), "wb") as f:
                f.write(_png())
        self.returncode = 0
        return 0


class _PopenDoble:
    """Doble del proceso externo. Solo registra las órdenes del entorno de MFLUX de la prueba; cualquier otra
    (p. ej. `pmset -g therm`, con el que el gestor lee el estado térmico) no se lanza."""

    def __init__(self, ordenes, bin):
        self.ordenes, self.bin = ordenes, bin

    def __call__(self, orden, **kw):
        if os.path.dirname(orden[0]) != self.bin:
            raise OSError("proceso ajeno al entorno de MFLUX de la prueba")
        self.ordenes.append(list(orden))
        return _ProcDoble(kw.get("cwd"))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestQlip(Base):
    def test_estado_real_sin_qlip_instalado(self):
        real, _ = _mflux_real(self._binario, self._version)
        if real is None:
            self.skipTest("MFLUX no está instalado en esta máquina")
        with parches_motores.parchear(self.motores, "binario", lambda m: real if m == "mflux" else None):
            estado = self.mf.qlip_estado(refrescar=True)
        self.assertEqual((estado["version_contrato"], estado["activo"], estado["instalado"], estado["disponible"]),
                         (1, False, False, False))
        self.assertIn("no está instalado", estado["motivo"])
        self.assertEqual((estado["fijado"]["paquete"], estado["fijado"]["version"], estado["fijado"]["commit"]),
                         ("qlip-mlx", "0.1.0", "142d28635aa65c57e6ee4168500f31033ee8a97a"))
        self.assertIsNone(estado["error"])

    def test_aviso_del_pin_de_mlx(self):
        # El entorno de MFLUX lleva una versión de MLX que no es la que fija qlip-mlx: se dice, no se bloquea.
        with mock.patch.object(self.mf, "_sondar_qlip", lambda python: {**DISPONIBLE, "mlx": "0.32.4"}):
            estado = self.mf.qlip_estado(refrescar=True)
        self.assertEqual((estado["disponible"], estado["mlx"]), (True, "0.32.4"))
        self.assertIn("MLX 0.32.4", estado["aviso"])
        with mock.patch.object(self.mf, "_sondar_qlip", lambda python: {**DISPONIBLE, "mlx": "0.31.0"}):
            self.assertIsNone(self.mf.qlip_estado(refrescar=True)["aviso"])

    def test_un_estado_con_la_fecha_mal_puesta_no_tumba(self):
        # El estado del interruptor es un archivo de este módulo: una fecha que no es un número se ignora.
        from gestor_modelos import util
        ruta = self.rutas.estado(self.mf.ARCHIVO_QLIP)
        for fecha in ("no es un número", 10 ** 400, None, [1]):
            util.guardar_json(ruta, {"activo": False, "sondeo": {**DISPONIBLE, "fecha": fecha}})
            with mock.patch.object(self.mf, "_sondar_qlip", lambda python: NO_DISPONIBLE):
                estado = self.mf.qlip_estado()
            self.assertEqual((estado["activo"], estado["instalado"], estado["disponible"], estado["error"]),
                             (False, False, False, None), fecha)

    def test_encender_exige_disponibilidad_y_confirmacion(self):
        from gestor_modelos import firmas
        with mock.patch.object(self.mf, "_sondar_qlip", lambda python: NO_DISPONIBLE):
            sal = self.mf.qlip_fijar({"version_contrato": 1, "activo": True})
        self.assertEqual((sal["cambiado"], sal["error"]["codigo"], sal["activo"]), (False, "no_disponible", False))
        self.assertFalse(self.mf.qlip_activo())
        with mock.patch.object(self.mf, "_sondar_qlip", lambda python: DISPONIBLE):
            self.assertEqual(self.mf.qlip_fijar({"activo": True})["error"]["codigo"], "entrada")
            self.assertEqual(self.mf.qlip_fijar({"version_contrato": 1, "activo": "si"})["error"]["codigo"], "entrada")
            prep = self.mf.qlip_fijar({"version_contrato": 1, "activo": True})
            self.assertEqual((prep["cambiado"], prep["confirmacion"]["requerida"], prep["confirmacion"]["confirmado"]),
                             (False, True, False))
            self.assertFalse(self.mf.qlip_activo())
            mal = self.mf.qlip_fijar({"version_contrato": 1, "activo": True,
                                      "confirmacion": {"confirmado": True, "huella": "sha256:mal"}})
            self.assertEqual((mal["cambiado"], mal["confirmacion"]["requerida"]), (False, True))
            self.assertFalse(self.mf.qlip_activo())
            # La acción está en la tabla de firmas; sin firma, el resultado depende del modo (hasta, compatibilidad).
            self.assertIn(self.mf.ACCION_QLIP, firmas.ACCIONES)
            con = {"confirmado": True, "huella": prep["confirmacion"]["huella"]}
            sal = self.mf.qlip_fijar({"version_contrato": 1, "activo": True, "confirmacion": con})
            self.assertEqual((sal["cambiado"], sal["activo"], sal["error"]["codigo"]), (False, False, "firma"))
            # Apagar no exige nada.
            sal = self.mf.qlip_fijar({"version_contrato": 1, "activo": False})
            self.assertEqual((sal["cambiado"], sal["activo"], sal["error"]), (True, False, None))
            self.assertFalse(self.mf.qlip_activo())

    def test_el_interruptor_cambia_la_aceleracion_por_defecto(self):
        from gestor_modelos import firmas
        receta, _, _ = self.g.validar(self.datos())
        self.assertNotIn("aceleracion", receta)                        # apagado: la receta de siempre
        with mock.patch.object(self.mf, "_sondar_qlip", lambda python: DISPONIBLE), \
                mock.patch.object(firmas, "verificar", lambda conf, **kw: None):
            self.mf.qlip_fijar({"version_contrato": 1, "activo": True,
                                "confirmacion": {"confirmado": True, "huella": self.mf._huella_qlip()}})
            self.assertEqual(self.g.validar(self.datos())[0]["aceleracion"], "qlip-mlx")
            self.assertEqual(self.g.validar(self.datos(aceleracion="mflux-estandar"))[0]["aceleracion"], "mflux-estandar")
            self.assertEqual(self.error(aceleracion="qlip-mlx", motor_id="comfyui",
                                        plantilla={"id": "sdxl-txt2img", "version": 1}), "entrada")
        self.mf.qlip_fijar({"version_contrato": 1, "activo": False})
        os.unlink(self.rutas.estado(self.mf.ARCHIVO_QLIP))     # sin el sondeo en caché: se vuelve a preguntar
        with mock.patch.object(self.mf, "_sondar_qlip", lambda python: NO_DISPONIBLE):
            with self.assertRaises(self.g.ErrorEntrada) as c:
                self.g.validar(self.datos(aceleracion="qlip-mlx"))
        self.assertEqual(c.exception.codigo, "no_disponible")
        self.assertIn("no está instalado", str(c.exception))
        self.assertEqual(self.error(aceleracion="otra"), "entrada")

    def test_orden_qlip(self):
        argumentos = ["--model", "x", "--steps", "4"]
        self.assertEqual(self.mf.orden_qlip(os.path.join(self.bin, "mflux-generate-flux2"), argumentos),
                         [os.path.join(self.bin, "python"), self.mf.LANZADOR_QLIP, "--orden", "mflux-generate-flux2",
                          *argumentos])
        self.assertTrue(os.path.isfile(self.mf.LANZADOR_QLIP))
        with self.assertRaises(RuntimeError):
            self.mf.orden_qlip(os.path.join(self.bin, "mflux-capabilities"), argumentos)
        os.unlink(os.path.join(self.bin, "python"))
        with self.assertRaises(RuntimeError) as c:
            self.mf.orden_qlip(os.path.join(self.bin, "mflux-generate"), argumentos)
        self.assertIn("Python", str(c.exception))

    def test_adaptador_real_con_qlip(self):
        with mock.patch.object(self.mf, "_sondar_qlip", lambda python: DISPONIBLE):
            sal = self.g.iniciar(self.datos(aceleracion="qlip-mlx"), lanzar=lambda j: None)
        self.assertEqual(sal["estado"], "aceptado", sal.get("error"))
        self.assertEqual(sal["receta"]["aceleracion"], "qlip-mlx")
        ordenes = []
        with mock.patch.object(subprocess, "Popen", _PopenDoble(ordenes, self.bin)), \
                mock.patch.object(self.g.time, "sleep", lambda s: None):
            fin = self.g.ejecutar(sal["job_id"], adaptadores={"mflux": self.g._mflux}, turno=_turno_ok)
        self.assertEqual(fin["estado"], "completado", self.g.estado(sal["job_id"]))
        orden = ordenes[0]
        self.assertEqual(orden[:4], [os.path.join(self.bin, "python"), self.mf.LANZADOR_QLIP, "--orden", "mflux-generate"])
        self.assertEqual(orden[4:6], ["--model", orden[5]])
        self.assertIn("--steps", orden)
        self.assertEqual(self.g.estado(sal["job_id"])["estado"], "completado")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestLanzador(unittest.TestCase):
    """El lanzador de qlip-mlx, ejecutado por el Python del entorno de MFLUX (MLX y numpy reales)."""

    def setUp(self):
        from gestor_modelos import motor_mflux, motores, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.mf = motor_mflux
        self.raiz = tempfile.mkdtemp(prefix="r413-lanzador-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.entorno = {"PATH": rutas.PATH_COMPLETO, "HOME": os.path.join(self.raiz, "home"),
                        "TMPDIR": os.path.join(self.raiz, "tmp"), "PYTHONDONTWRITEBYTECODE": "1", "LANG": "es_ES.UTF-8"}
        for clave in ("HOME", "TMPDIR"):
            os.makedirs(self.entorno[clave], exist_ok=True)
        real, _ = _mflux_real(motores.binario, motores.version_instalada)
        self.python = os.path.join(os.path.dirname(real), "python") if real else None
        self.stubs = os.path.join(self.raiz, "stubs")
        os.makedirs(self.stubs, exist_ok=True)

    def escribir(self, rel, texto):
        ruta = os.path.join(self.stubs, rel)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(textwrap.dedent(texto))
        return ruta

    def dobles_qlip(self):
        self.escribir("qlip_mlx/__init__.py", """
            import os
            import mlx.core as mx
            import numpy as np
            LLAMADAS = []
            __version__ = "0.1.0-doble"

            def is_available():
                return os.environ.get("QLIP_DOBLE_DISPONIBLE", "1") == "1"

            def sage_attention(q, k, v, scale=None):
                LLAMADAS.append((tuple(q.shape), scale))
                return mx.zeros_like(q)

            def quantize_weight_int8(w):
                w = np.asarray(w, dtype=np.float32)
                escala = (np.abs(w).max(axis=1) / 127.0 + 1e-6).astype(np.float32)
                return np.clip(np.round(w / escala[:, None]), -127, 127).astype(np.int8), escala
        """)
        self.escribir("qlip_mlx/nn.py", """
            from mlx import nn

            class W8A8Linear(nn.Module):
                def __init__(self, w, s, b=None):
                    super().__init__()
                    self.weight, self.scales, self.bias = w, s, b

                def __call__(self, x):
                    y = (x @ self.weight.T.astype(x.dtype)) * self.scales.astype(x.dtype)
                    return y + self.bias.astype(x.dtype) if self.bias is not None else y
        """)

    def dobles_mflux(self):
        self.escribir("mflux/__init__.py", "")
        self.escribir("mflux/models/__init__.py", "")
        self.escribir("mflux/models/flux/__init__.py", "")
        self.escribir("mflux/models/flux/model/__init__.py", "")
        self.escribir("mflux/models/flux/model/flux_transformer/__init__.py", "")
        self.escribir("mflux/models/flux/model/flux_transformer/common/__init__.py", "")
        self.escribir("mflux/models/flux/model/flux_transformer/common/attention_utils.py", """
            import mlx.core as mx
            from mlx.core.fast import scaled_dot_product_attention

            def compute_attention(q, k, v, scale=None, mask=None):
                return scaled_dot_product_attention(q, k, v, scale=scale, mask=mask)
        """)
        self.escribir("mflux/models/flux/variants/__init__.py", "")
        self.escribir("mflux/models/flux/variants/txt2img/__init__.py", "")
        self.escribir("mflux/models/flux/variants/txt2img/flux.py", """
            import mlx.core as mx
            from mlx import nn
            from mflux.models.flux.model.flux_transformer.common import attention_utils

            class Transformer(nn.Module):
                def __init__(self):
                    super().__init__()
                    self.to_q = nn.Linear(128, 128, bias=True)
                    self.to_k = nn.Linear(128, 64, bias=False)
                    self.bloques = [nn.Linear(128, 128, bias=False), nn.Linear(100, 128, bias=False)]
                    self.q = nn.QuantizedLinear(128, 128, bits=4, group_size=64)

                def __call__(self, x):
                    q = self.to_q(x)[:, None]
                    return attention_utils.compute_attention(q, q, q, scale=0.1)

            class Flux1(nn.Module):
                def __init__(self):
                    super().__init__()
                    self.transformer = Transformer()
        """)
        self.escribir("mflux/models/flux/cli/__init__.py", "")
        self.escribir("mflux/models/flux/cli/flux_generate.py", """
            import sys
            import mlx.core as mx
            import qlip_mlx
            from mflux.models.flux.variants.txt2img.flux import Flux1

            def main():
                print("argv:", " ".join(sys.argv[1:]))
                modelo = Flux1()
                modelo.transformer(mx.zeros((1, 4, 128)))
                t = modelo.transformer
                print("capas:", [type(x).__name__ for x in (t.to_q, t.to_k, *t.bloques, t.q)])
                print("sage:", len(qlip_mlx.LLAMADAS))
        """)
        self.escribir("mflux-0.24.0.dist-info/METADATA", """
            Metadata-Version: 2.1
            Name: mflux
            Version: 0.24.0
        """)
        self.escribir("mflux-0.24.0.dist-info/entry_points.txt", """
            [console_scripts]
            mflux-generate = mflux.models.flux.cli.flux_generate:main
        """)

    def correr(self, argumentos, **extra):
        if self.python is None or not os.path.isfile(self.python):
            self.skipTest("MFLUX no está instalado en esta máquina")
        return subprocess.run([self.python, *argumentos], capture_output=True, text=True, timeout=300,
                              env={**self.entorno, "PYTHONPATH": self.stubs, **extra}, cwd=self.raiz)

    def test_pila_completa_con_dobles(self):
        self.dobles_qlip()
        self.dobles_mflux()
        r = self.correr([self.mf.LANZADOR_QLIP, "--orden", "mflux-generate", "--model", "x", "--steps", "4"])
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])
        self.assertIn("argv: --model x --steps 4", r.stdout)
        self.assertIn("qlip-mlx: 4 lineales del transformador en W8A8; atención en sage_attention", r.stdout)
        self.assertIn("capas: ['W8A8Linear', 'W8A8Linear', 'W8A8Linear', 'Linear', 'W8A8Linear']", r.stdout)
        self.assertIn("sage: 1", r.stdout)

    def test_sin_qlip_instalado_no_se_genera(self):
        # Entorno real de MFLUX: qlip-mlx no está instalado y la generación no sigue a medias.
        r = self.correr([self.mf.LANZADOR_QLIP, "--orden", "mflux-generate", "--model", "x"])
        self.assertEqual(r.returncode, 3)
        self.assertIn("qlip-mlx no se puede importar", r.stderr)
        self.assertNotIn("argv:", r.stdout)

    def test_maquina_sin_soporte_no_se_genera(self):
        self.dobles_qlip()
        self.dobles_mflux()
        r = self.correr([self.mf.LANZADOR_QLIP, "--orden", "mflux-generate", "--model", "x"],
                        QLIP_DOBLE_DISPONIBLE="0")
        self.assertEqual(r.returncode, 3)
        self.assertIn("no se puede usar en esta máquina", r.stderr)
        self.assertNotIn("argv:", r.stdout)

    def test_uso_incorrecto(self):
        self.assertEqual(self.correr([self.mf.LANZADOR_QLIP]).returncode, 2)
        self.assertEqual(self.correr([self.mf.LANZADOR_QLIP, "--orden", "rm", "-rf"]).returncode, 2)

    def test_atencion_real_de_mflux(self):
        """El parche de atención, contra el módulo real de MFLUX 0.24.0 y MLX real (sin pesos)."""
        self.dobles_qlip()
        r = self.correr(["-c", textwrap.dedent("""
            import importlib.util, sys
            import mlx.core as mx
            spec = importlib.util.spec_from_file_location("lanzador", sys.argv[1])
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            import qlip_mlx
            n = mod._parchear_atencion({"sage_attention": qlip_mlx.sage_attention})
            from mflux.models.flux.model.flux_transformer.common.attention_utils import AttentionUtils
            q = mx.random.normal((1, 2, 8, 128))
            k = mx.random.normal((1, 2, 8, 128))
            v = mx.random.normal((1, 2, 8, 128))
            salida = AttentionUtils.compute_attention(q, k, v, 1, 2, 128)
            print("parcheados", n, "forma", salida.shape, "sage", len(qlip_mlx.LLAMADAS))
            mascara = mx.zeros((8, 8))
            mascara[0, 1] = -1e9
            AttentionUtils.compute_attention(q, k, v, 1, 2, 128, mask=mascara)
            print("sage tras mascara", len(qlip_mlx.LLAMADAS))
            q64 = mx.random.normal((1, 2, 8, 64))
            AttentionUtils.compute_attention(q64, q64, q64, 1, 2, 64)
            print("sage tras 64", len(qlip_mlx.LLAMADAS))
        """), self.mf.LANZADOR_QLIP])
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])
        self.assertIn("parcheados 1 forma (1, 8, 256) sage 1", r.stdout)
        self.assertIn("sage tras mascara 1", r.stdout)
        self.assertIn("sage tras 64 1", r.stdout)

    def test_conversion_sobre_capas_reales_de_mlx(self):
        """La conversión a W8A8, contra capas reales de MLX y las clases reales de MFLUX (sin pesos)."""
        self.dobles_qlip()
        r = self.correr(["-c", textwrap.dedent("""
            import importlib.util, sys
            import mlx.core as mx
            from mlx import nn
            spec = importlib.util.spec_from_file_location("lanzador", sys.argv[1])
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            import qlip_mlx
            from qlip_mlx.nn import W8A8Linear
            qlip = {"sage_attention": qlip_mlx.sage_attention,
                    "quantize_weight_int8": qlip_mlx.quantize_weight_int8, "W8A8Linear": W8A8Linear}
            print("parcheados", mod._parchear_modelos(qlip))
            from mflux.models.flux.variants.txt2img.flux import Flux1
            from mflux.models.flux.variants.controlnet.flux_controlnet import Flux1Controlnet
            from mflux.models.flux2.variants.txt2img.flux2_klein import Flux2Klein
            print("envueltos", Flux1.__init__._qlip, Flux1Controlnet.__init__._qlip, Flux2Klein.__init__._qlip)
            print("entradas", mod._entrada_de("mflux-generate"), mod._entrada_de("mflux-generate-controlnet"),
                  mod._entrada_de("mflux-generate-flux2"))

            class T(nn.Module):
                def __init__(self):
                    super().__init__()
                    self.a = nn.Linear(128, 128, bias=True)
                    self.b = nn.Linear(100, 128, bias=False)
                    self.c = nn.QuantizedLinear(128, 128, bits=4, group_size=64)
                    self.lista = [nn.Linear(64, 64, bias=False)]

            t = T()
            n = mod._conversion(qlip)(t)
            print("convertidas", n, [type(x).__name__ for x in (t.a, t.b, t.c, t.lista[0])])
            print("tipos", t.a.weight.dtype, t.a.scales.dtype, t.a.bias.dtype, t.a.weight.shape)
        """), self.mf.LANZADOR_QLIP])
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])
        self.assertIn("parcheados 3", r.stdout)
        self.assertIn("envueltos True True True", r.stdout)
        self.assertIn("entradas mflux.models.flux.cli.flux_generate:main "
                      "mflux.models.flux.cli.flux_generate_controlnet:main "
                      "mflux.models.flux2.cli.flux2_generate:main", r.stdout)
        self.assertIn("convertidas 3 ['W8A8Linear', 'Linear', 'W8A8Linear', 'W8A8Linear']", r.stdout)
        self.assertIn("tipos mlx.core.int8 mlx.core.float32 mlx.core.bfloat16 (128, 128)", r.stdout)


class _GenerarDoble:
    """Doble de `generar` para la prueba A/B: valida de verdad cada petición y registra el trabajo hijo."""

    def __init__(self, tm, g):
        self.tm, self.g, self.peticiones = tm, g, []

    def iniciar(self, peticion, *, benchmark=False):
        self.peticiones.append((peticion, benchmark))
        receta, _, _ = self.g.validar(peticion)
        segundos = 10.0 if peticion.get("aceleracion") == "mflux-estandar" else 5.0
        t = self.tm.registrar("generar", {"receta": self.g._publica(receta), "fase": "completado",
                                          "paso": "completado", "benchmark_multimedia": True, "salidas": [],
                                          "metricas": {"tipo": "imagen", "segundos_por_imagen": segundos,
                                                       "carga_s": 1.0, "duracion_s": segundos,
                                                       "resolucion": "1024x1024", "motor_version": "0.24.0"}})
        self.tm.actualizar(t["id"], estado="completado")
        return {"job_id": t["id"], "estado": "aceptado"}

    def estado(self, jid):
        t = self.tm.leer(jid) or {}
        return {"estado": t.get("estado"), "aplazado": None, "error": None}


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestPruebaAB(Base):
    def setUp(self):
        super().setUp()
        from gestor_modelos import benchmark_multimedia, rutas, trabajos
        self.b, self.tm = benchmark_multimedia, trabajos
        # Las pruebas del archivo comparten sandbox: la A/B parte de un registro de trabajos y de medidas vacío,
        # con su propio estado dentro de la carpeta temporal de la prueba.
        self.estado = os.path.join(self.raiz, "estado-ab")
        os.makedirs(self.estado, exist_ok=True)
        p = mock.patch.object(rutas, "ESTADO", self.estado)
        p.start()
        self.addCleanup(p.stop)
        self.repo()
        p = mock.patch.object(self.mf, "_sondar_qlip", lambda python: DISPONIBLE)
        p.start()
        self.addCleanup(p.stop)
        self.datos_ab = {"version_contrato": 1, "modalidad": "imagen", "modelo": f"hf:org/flux-dev@{REV}",
                         "repeticiones": 2}

    def test_preparar(self):
        prep = self.b.preparar_ab(self.datos_ab)
        self.assertEqual(prep["estado"], "preparado", prep["error"])
        self.assertEqual(prep["peticion"]["plantilla"]["id"], "mflux-flux")     # la medida estándar, no la de ControlNet
        self.assertEqual((prep["lados"]["a"]["aceleracion"], prep["lados"]["b"]["aceleracion"]),
                         ("mflux-estandar", "qlip-mlx"))
        self.assertEqual(prep["lados"]["a"]["parametros"], prep["lados"]["b"]["parametros"])
        self.assertEqual(prep["lados"]["a"]["prompt"], prep["lados"]["b"]["prompt"])
        self.assertTrue(prep["confirmacion"]["huella"].startswith("sha256:"))
        self.assertEqual(self.b.preparar_ab({**self.datos_ab, "concurrencia": 2})["error"]["codigo"], "entrada")
        self.assertEqual(self.b.preparar_ab({**self.datos_ab, "motor": "comfyui"})["error"]["codigo"], "motor")
        self.assertEqual(self.b.preparar_ab({**self.datos_ab, "version_contrato": 2})["error"]["codigo"], "entrada")
        self.assertEqual(self.b.preparar_ab({**self.datos_ab, "extra": 1})["error"]["codigo"], "entrada")
        self.assertEqual(self.b.preparar_ab({**self.datos_ab, "modelo": "no-existe"})["error"]["codigo"], "modelo")
        # La medida estándar también encuentra la plantilla real de un recurso de `recursos()`.
        self.assertEqual(self.b.preparar(self.datos_ab)["estado"], "preparado")

    def test_sin_qlip_no_se_prepara(self):
        with mock.patch.object(self.mf, "_sondar_qlip", lambda python: NO_DISPONIBLE):
            prep = self.b.preparar_ab(self.datos_ab)
        self.assertEqual((prep["estado"], prep["error"]["codigo"]), ("error", "no_disponible"))
        self.assertIn("no está instalado", prep["error"]["mensaje"])

    def test_ejecutar_trabajo_y_leer(self):
        from gestor_modelos import app_api, firmas, mantenimiento_app
        prep = self.b.preparar_ab(self.datos_ab)
        mal = self.b.ejecutar_ab({**self.datos_ab, "confirmacion": {"confirmado": True, "huella": "sha256:mal"}})
        self.assertEqual(mal["error"]["codigo"], "confirmacion")
        self.assertEqual(self.b.ejecutar_ab(self.datos_ab)["estado"], "preparado")
        with mock.patch.object(firmas, "verificar", lambda conf, **kw: None):
            sal = self.b.ejecutar_ab({**self.datos_ab, "confirmacion": {"confirmado": True,
                                                                        "huella": prep["confirmacion"]["huella"]}},
                                     lanzar=lambda j: None)
        self.assertEqual(sal["estado"], "aceptado")
        jid = sal["job_id"]
        self.assertEqual(self.tm.leer(jid)["tipo"], "benchmark_ab")
        self.assertEqual(self.b.estado(jid)["tipo"], "benchmark_ab")
        self.assertEqual(self.b.cancelar(jid)["error"]["codigo"], "no_cancelable")
        doble = _GenerarDoble(self.tm, self.g)
        fin = self.b.ejecutar_trabajo_ab(jid, generar_mod=doble, dormir=lambda s: None)
        self.assertEqual(fin["estado"], "completado")
        self.assertEqual([p["aceleracion"] for p, _ in doble.peticiones],
                         ["mflux-estandar", "qlip-mlx", "mflux-estandar", "qlip-mlx"])
        self.assertTrue(all(bandera for _, bandera in doble.peticiones))
        res = self.b.leer_ab(jid)
        self.assertEqual((res["estado"], res["modalidad"], res["metrica"], res["unidad"], res["mejor"]),
                         ("completado", "imagen", "segundos_por_imagen", "s", "menor"))
        self.assertEqual((res["lados"]["a"]["n"], res["lados"]["a"]["mediana"]), (2, 10.0))
        self.assertEqual((res["lados"]["b"]["n"], res["lados"]["b"]["mediana"]), (2, 5.0))
        self.assertNotEqual(res["lados"]["a"]["clave_comparacion"], res["lados"]["b"]["clave_comparacion"])
        self.assertEqual((res["comparacion"]["ratio_b_sobre_a"], res["comparacion"]["mejora"]), (0.5, True))
        self.assertIn("menos de tres medidas", res["comparacion"]["aviso"])
        self.assertEqual(len(res["hijos"]), 4)
        self.assertIsNone(res["error"])
        # Cada lado es una medida de benchmark-multimedia con su aceleración, en series distintas.
        d = self.b.leer(modalidad="imagen")
        self.assertEqual(sorted({m["condiciones"]["aceleracion"] for m in d["medidas"]}),
                         ["mflux-estandar", "qlip-mlx"])
        self.assertEqual(len(d["series"]), 2)
        self.assertNotIn(CANARIO, json.dumps(d))
        # Y el trabajo aparece en el historial de `benchmark-ejecutar`, sin sus
        # generaciones hijas.
        h = mantenimiento_app.historial_benchmark()
        fila = next(t for t in h["trabajos"] if t["job_id"] == jid)
        self.assertEqual((fila["tipo"], fila["modalidad"], fila["motor"], fila["hijos"], fila["estado"]),
                         ("benchmark_ab", "imagen", "mflux", 4, "completado"))
        self.assertEqual([t for t in h["trabajos"] if t["tipo"] == "generar"], [])
        # Por la vía real del despacho.
        sal2 = app_api.despachar(["benchmark-multimedia", "ab", "--json", jid], stdin=io.StringIO(""))
        self.assertEqual((sal2["job_id"], sal2["comparacion"]["ratio_b_sobre_a"]), (jid, 0.5))
        no_existe = app_api.despachar(["benchmark-multimedia", "ab", "--json", "no-existe"], stdin=io.StringIO(""))
        self.assertEqual(no_existe["error"]["codigo"], "no_encontrado")

    def test_una_generacion_fallida_deja_la_prueba_fallida(self):
        from gestor_modelos import firmas
        prep = self.b.preparar_ab(self.datos_ab)
        with mock.patch.object(firmas, "verificar", lambda conf, **kw: None):
            sal = self.b.ejecutar_ab({**self.datos_ab, "confirmacion": {"confirmado": True,
                                                                        "huella": prep["confirmacion"]["huella"]}},
                                     lanzar=lambda j: None)
        doble = _GenerarDoble(self.tm, self.g)
        original = doble.iniciar

        def iniciar(peticion, *, benchmark=False):
            if peticion.get("aceleracion") == "qlip-mlx":
                return {"error": {"codigo": "no_disponible", "mensaje": "qlip-mlx no está disponible"}}
            return original(peticion, benchmark=benchmark)
        doble.iniciar = iniciar
        fin = self.b.ejecutar_trabajo_ab(sal["job_id"], generar_mod=doble, dormir=lambda s: None)
        self.assertEqual(fin["estado"], "fallido")
        res = self.b.leer_ab(sal["job_id"])
        self.assertEqual((res["estado"], res["comparacion"]), ("fallido", None))
        self.assertIn("qlip-mlx no está disponible", res["error"]["mensaje"])

    def test_despacho_real(self):
        from gestor_modelos import app_api
        d = app_api.despachar(["mflux-qlip", "--json"], stdin=io.StringIO(""))
        self.assertEqual((d["version_contrato"], d["activo"], d["disponible"], d["error"]), (1, False, True, None))
        self.assertEqual(d["pila_lora"]["estado"], "sin_verificar")
        d = app_api.despachar(["mflux-qlip", "--json-stdin"],
                              stdin=io.StringIO(json.dumps({"version_contrato": 1, "activo": False})))
        self.assertEqual((d["cambiado"], d["activo"], d["error"]), (True, False, None))
        d = app_api.despachar(["benchmark-multimedia", "ab", "--json-stdin"], stdin=io.StringIO(json.dumps(self.datos_ab)))
        self.assertEqual((d["estado"], d["version_contrato"], d["error"]), ("preparado", 1, None))


if __name__ == "__main__":
    unittest.main()
