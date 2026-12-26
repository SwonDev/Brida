"""«Describir imagen» sin red con mlx-vlm. Sin cargar ningún modelo: el contrato se prueba con
dobles del runtime gestionado, de los pesos y de la memoria; el ejecutor real se prueba con
su ruta de fallo tipado (mlx-vlm no instalado en la máquina de pruebas)."""

from __future__ import annotations

import json
import os
import pwd
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
import unittest
import zlib
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
from gestor_modelos.pruebas import casos_deteccion as banco

NVME_PRUEBAS = rutas.NVME_PRUEBAS
PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 32
REPO_PESOS = "mlx-community/Qwen3.5-2B-MLX-4bit"
COMMIT = "93760be4f1f69842a46bc13dbdc0f19e291392a3"
SHA_PESOS = "713fe7e5d3c3965f7106b0d0ee17615f7869c23c8d327996df8c1196fbcf07d5"


def _venv_con_pillow(venv: str) -> bool:
    """True si el venv tiene Pillow en su site-packages. Comprobación de filesystem, sin
    lanzar Python: la discovery no debe costar decenas de arranques bajo carga."""
    lib = os.path.join(venv, "lib")
    try:
        for python in os.listdir(lib):
            if os.path.isdir(os.path.join(lib, python, "site-packages", "PIL")):
                return True
    except OSError:
        pass
    return False


def _python_con_pillow():
    """Python con Pillow para las pruebas de decodificación real: la variable de entorno
    `GESTOR_VALIDADOR_PIL`, el intérprete de la suite o un venv de runtime gestionado. La
    suite aísla HOME, por eso se escanea el home real (passwd), no `~`. Los venvs se filtran
    por filesystem y solo los candidatos se verifican lanzando `import PIL`."""
    try:
        home = pwd.getpwuid(os.getuid()).pw_dir
    except (KeyError, OSError):
        home = os.path.expanduser("~")
    candidatos = [os.environ.get("GESTOR_VALIDADOR_PIL"), sys.executable]
    raiz = os.path.join(home, "AI", "runtimes")
    try:
        for carpeta in sorted(os.listdir(raiz)):
            base = os.path.join(raiz, carpeta)
            venvs = [os.path.join(base, ".venv")]
            try:
                venvs += [os.path.join(base, v, ".venv")
                          for v in sorted(os.listdir(base))]
            except OSError:
                pass
            candidatos += [os.path.join(v, "bin", "python")
                           for v in venvs if _venv_con_pillow(v)]
    except OSError:
        pass
    for py in candidatos:
        if not py or not os.path.isfile(py):
            continue
        try:
            r = subprocess.run([py, "-c", "import PIL"], capture_output=True, timeout=10)
        except (subprocess.TimeoutExpired, OSError):
            continue
        if r.returncode == 0:
            return py
    return None


_PILLOW_PY = _python_con_pillow()


def _chunk_png(tipo: bytes, datos: bytes) -> bytes:
    """Chunk PNG: longitud, cuerpo y CRC."""
    cuerpo = tipo + datos
    return (struct.pack(">I", len(datos)) + cuerpo
            + struct.pack(">I", zlib.crc32(cuerpo) & 0xFFFFFFFF))


def _png_valida(ancho: int, alto: int) -> bytes:
    """PNG mínimamente válido (firma, IHDR, IDAT con CRC y IEND) para las pruebas de contrato."""
    ihdr = struct.pack(">IIBBBBB", ancho, alto, 8, 2, 0, 0, 0)
    fila = b"\x00" + b"\x80\x40\x20" * ancho
    return (b"\x89PNG\r\n\x1a\n" + _chunk_png(b"IHDR", ihdr)
            + _chunk_png(b"IDAT", zlib.compress(fila * alto)) + _chunk_png(b"IEND", b""))


def _png_idat_truncado() -> bytes:
    """PNG con estructura válida (CRC completos e IEND) pero el flujo zlib del IDAT recortado:
    el ataque exacto contra un lector artesanal."""
    ihdr = struct.pack(">IIBBBBB", 32, 32, 8, 2, 0, 0, 0)
    fila = b"\x00" + b"\x80\x40\x20" * 32
    completo = zlib.compress(fila * 32)
    return (b"\x89PNG\r\n\x1a\n" + _chunk_png(b"IHDR", ihdr)
            + _chunk_png(b"IDAT", completo[: len(completo) // 2]) + _chunk_png(b"IEND", b""))


def _png_zlib_corrupto() -> bytes:
    """PNG con estructura válida pero un byte del flujo zlib del IDAT volteado."""
    ihdr = struct.pack(">IIBBBBB", 32, 32, 8, 2, 0, 0, 0)
    fila = b"\x00" + b"\x80\x40\x20" * 32
    corrupto = bytearray(zlib.compress(fila * 32))
    corrupto[10] ^= 0xFF
    return (b"\x89PNG\r\n\x1a\n" + _chunk_png(b"IHDR", ihdr)
            + _chunk_png(b"IDAT", bytes(corrupto)) + _chunk_png(b"IEND", b""))


def _generar_imagen(fmt: str, base_png: str, salida: str) -> bool:
    """Convierte `base_png` al formato `fmt` en `salida` con sips (macOS) o con el Python con
    Pillow; True si la salida existe. Los fixtures se generan en la prueba, sin binarios
    grandes en el repo."""
    if shutil.which("sips"):
        r = subprocess.run(["sips", "-s", "format", fmt, base_png, "--out", salida],
                           capture_output=True, timeout=60)
        if r.returncode == 0 and os.path.isfile(salida):
            return True
    if _PILLOW_PY:
        r = subprocess.run([_PILLOW_PY, "-c",
                            "import sys; from PIL import Image; "
                            "Image.open(sys.argv[1]).save(sys.argv[2], format=sys.argv[3])",
                            base_png, salida, fmt.upper()], capture_output=True, timeout=60)
        if r.returncode == 0 and os.path.isfile(salida):
            return True
    return False


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        sandbox = tempfile.mkdtemp(prefix="gestor-r422-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, sandbox, True)  # cero residuo: el sandbox anidado se borra aun fallando
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_descripcion_imagen", "-v"],
            cwd=LIB, capture_output=True, text=True,
            env=entorno.entorno_aislado(sandbox=sandbox, GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"),
        )
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class MemoriaDoble:
    """Doble de `memoria`: veredicto de RAM inyectable."""

    def __init__(self, libre_gib):
        self._libre = libre_gib

    def disponible_para_generar(self, *args, **kwargs):
        return {"libre_gib": self._libre, "bruto_gib": self._libre,
                "chats": [], "reserva_chats_gib": 0.0, "presion": 0}

    def mensaje_falta_memoria(self, estado, necesita_gib):
        return f"hacen falta {necesita_gib} GB y hay {estado.get('libre_gib')} GB disponibles"


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRegistro(unittest.TestCase):
    def test_el_registro_ancla_la_ultima_version_verificada_con_el_sha_de_su_rueda(self):
        from gestor_modelos import motores
        entrada = motores.registro()["mlx-vlm"]
        self.assertEqual(entrada["origen"]["ultima_verificada"], "0.8.5")
        self.assertRegex(entrada["origen"]["sha256_rueda"], r"\A[0-9a-f]{64}\Z")
        self.assertEqual(motores.sha256_rueda_fijada(entrada["origen"], "mlx-vlm"),
                         entrada["origen"]["sha256_rueda"])

    def test_los_pesos_declan_qwen_con_revision_archivos_y_hash(self):
        from gestor_modelos import descripcion_imagen as di
        bloque = di._bloque_pesos()
        self.assertIsNotNone(bloque)
        self.assertEqual(bloque["repo"], REPO_PESOS)
        self.assertEqual(bloque["commit"], COMMIT)
        self.assertEqual(bloque["papel"], di.PAPEL_PESOS)
        archivos = {a["ruta"]: a for a in bloque["archivos"]}
        self.assertIn("config.json", archivos)
        pesos = archivos["model.safetensors"]
        self.assertEqual(pesos["sha256"], SHA_PESOS)
        self.assertEqual(pesos["tam"], 1722271785)
        for archivo in bloque["archivos"]:
            self.assertGreater(int(archivo["tam"]), 0)

    def test_el_registro_no_lleva_ninguna_ruta_fija(self):
        from gestor_modelos import motores
        entrada = motores.registro()["mlx-vlm"]
        crudo = json.dumps(entrada, ensure_ascii=False)
        self.assertNotIn("DiscoTrabajo", crudo)
        self.assertNotIn("/Volumes/", crudo)
        self.assertNotIn("aislado_en", entrada.get("entorno") or {})

    def test_ruta_pesos_resuelve_con_rutas_no_con_ruta_fija(self):
        from gestor_modelos import descripcion_imagen as di
        ruta = di.ruta_pesos({"repo": REPO_PESOS, "commit": COMMIT})
        raiz = os.path.realpath(rutas.HF_HUB)
        self.assertTrue(ruta.startswith(raiz), ruta)
        self.assertIn(f"models--{REPO_PESOS.replace('/', '--')}", ruta)
        self.assertIn(COMMIT, ruta)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestContrato(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import descripcion_imagen as di
        self.di = di
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="r422-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        os.makedirs(rutas.GENERACIONES, exist_ok=True)
        self.imagen = os.path.join(rutas.GENERACIONES, "fixture.png")
        with open(self.imagen, "wb") as f:
            f.write(_png_valida(64, 64))
        self.base = os.path.join(self.raiz, "base")

    def _snapshot(self):
        """Pesos «instalados»: el snapshot que Brida descargaría, con sus dos archivos clave.
        Se retira al terminar la prueba: cada prueba ve el sandbox como está en producción."""
        bloque = self.di._bloque_pesos()
        carpeta = self.di.ruta_pesos(bloque)
        self.addCleanup(shutil.rmtree, carpeta, True)
        os.makedirs(carpeta, exist_ok=True)
        for nombre in ("config.json", "model.safetensors"):
            ruta = os.path.join(carpeta, nombre)
            if not os.path.exists(ruta):
                with open(ruta, "wb") as f:
                    f.write(banco.CHAT.encode() if nombre == "config.json" else banco.safetensors())
        return bloque, carpeta

    def _runtime_falso(self, texto="Una imagen de prueba.", dormir=0.0, error=False):
        """Doble del runtime gestionado: recibe la configuración y el entorno por stdin y
        responde; deja lo recibido en un archivo que la prueba inspecciona."""
        recibido = os.path.join(self.raiz, "runtime-recibido.json")
        script = os.path.join(self.raiz, "runtime-falso.py")
        linea_final = ("print(json.dumps({'error': {'codigo': 'modelo', 'mensaje': 'falso'}})); "
                       "sys.exit(2)") if error else \
                      f"print(json.dumps({{'texto': {texto!r}}}, ensure_ascii=False))"
        cuerpo = (
            "import json, os, sys, time\n"
            "conf = json.loads(sys.stdin.read())\n"
            f"with open({recibido!r}, 'w', encoding='utf-8') as f:\n"
            "    json.dump({'conf': conf, 'offline': [os.environ.get('HF_HUB_OFFLINE'), "
            "os.environ.get('TRANSFORMERS_OFFLINE')]}, f)\n"
            f"time.sleep({dormir!r})\n"
            f"{linea_final}\n"
        )
        with open(script, "w", encoding="utf-8") as f:
            f.write(cuerpo)
        return script, recibido

    def _recibido(self, ruta):
        with open(ruta, encoding="utf-8") as f:
            return json.load(f)

    @unittest.skipUnless(_PILLOW_PY, "sin Pillow en el sandbox")
    def test_exito_con_el_runtime_falso_y_entorno_offline(self):
        bloque, carpeta = self._snapshot()
        script, recibido = self._runtime_falso()
        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable):
            salida = self.di.describir(self.imagen, binario=sys.executable, ejecutor=script,
                                       validador_python=_PILLOW_PY,
                                       memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual((salida["estado"], salida["error"]), ("ok", None))
        self.assertEqual(salida["version_contrato"], 1)
        self.assertEqual(salida["texto"], "Una imagen de prueba.")
        self.assertEqual(salida["modelo"], {"repo": REPO_PESOS, "revision": COMMIT,
                                           "papel": "descripcion"})
        self.assertIsInstance(salida["duracion_s"], float)
        datos = self._recibido(recibido)
        conf = datos["conf"]
        # Nunca descarga dentro de la orden: solo rutas locales, sin id de Hugging Face.
        self.assertEqual(conf["modelo"], carpeta)
        self.assertFalse(conf["modelo"].startswith("mlx-community"))
        self.assertEqual(conf["imagen"], os.path.realpath(self.imagen))
        self.assertEqual(conf["prompt"], self.di.PROMPT)
        self.assertEqual(conf["temperatura"], 0)
        self.assertEqual(conf["max_tokens"], 64)
        self.assertEqual(datos["offline"], ["1", "1"])

    def test_motor_ausente_pide_la_instalacion(self):
        with parches_motores.parchear(self.di.motores, "binario", return_value=None):
            salida = self.di.describir(self.imagen, memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "motor")
        self.assertEqual(salida["accion"], {"accion": "instalar", "motor": "mlx-vlm"})

    def test_modelo_ausente_no_lanza_nada(self):
        # Sin snapshot: el código «modelo» avisa y la orden no lanza runtime ninguno.
        lanzado = []

        def _prohibido(*args, **kwargs):
            lanzado.append(args)
            raise AssertionError("no se lanza el runtime sin pesos instalados")

        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable), \
                mock.patch.object(self.di.subprocess, "Popen", side_effect=_prohibido):
            salida = self.di.describir(self.imagen, binario=sys.executable,
                                       memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual(salida["error"]["codigo"], "modelo")
        self.assertEqual(lanzado, [])

    def test_imagen_ilegible_o_ajena(self):
        fuera = os.path.join(self.raiz, "ajena.png")
        with open(fuera, "wb") as f:
            f.write(PNG)
        texto = os.path.join(rutas.GENERACIONES, "no-es-imagen.png")
        with open(texto, "wb") as f:
            f.write(b"hola")
        for mala, codigo in ((fuera, "imagen"), (texto, "imagen"),
                             (os.path.join(rutas.GENERACIONES, "no-existe.png"), "imagen"),
                             ("", "entrada"), (None, "entrada"), ("x" * 2000, "entrada")):
            with self.subTest(ruta=mala):
                salida = self.di.describir(mala, memoria_mod=MemoriaDoble(8.0), base=self.base)
                self.assertEqual(salida["error"]["codigo"], codigo)

    def test_falta_de_memoria(self):
        self._snapshot()
        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable):
            salida = self.di.describir(self.imagen, binario=sys.executable,
                                       memoria_mod=MemoriaDoble(0.5), base=self.base)
        self.assertEqual(salida["error"]["codigo"], "memoria")
        self.assertIn("hacen falta", salida["error"]["mensaje"])
        # Sin medida de memoria tampoco se describe (falla cerrada).
        salida = self.di.describir(self.imagen, binario=sys.executable,
                                   memoria_mod=MemoriaDoble(None), base=self.base)
        self.assertEqual(salida["error"]["codigo"], "memoria")
        self.assertIn("no se pudo calcular", salida["error"]["mensaje"])

    @unittest.skipUnless(_PILLOW_PY, "sin Pillow en el sandbox")
    def test_plazo_agotado_mata_el_proceso(self):
        self._snapshot()
        script, _ = self._runtime_falso(dormir=120.0)
        inicio = time.monotonic()
        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable):
            salida = self.di.describir(self.imagen, binario=sys.executable, ejecutor=script,
                                       validador_python=_PILLOW_PY,
                                       plazo=self.di.PLAZO_MIN_S, memoria_mod=MemoriaDoble(8.0),
                                       base=self.base)
        self.assertEqual(salida["error"]["codigo"], "plazo")
        self.assertLess(time.monotonic() - inicio, self.di.PLAZO_MIN_S + 15)

    def test_el_plazo_se_acota(self):
        self.assertEqual(self.di._plazo(None), self.di.PLAZO_DEFECTO_S)
        self.assertEqual(self.di._plazo(1), self.di.PLAZO_MIN_S)
        self.assertEqual(self.di._plazo(10_000), self.di.PLAZO_TOPE_S)
        self.assertEqual(self.di._plazo("nada"), self.di.PLAZO_DEFECTO_S)

    def test_cancelacion_cooperativa_con_sigterm(self):
        with self.di._cancelacion() as estado:
            self.assertFalse(estado["cancelado"])
            os.kill(os.getpid(), signal.SIGTERM)
            limite = time.monotonic() + 30
            while not estado["cancelado"] and time.monotonic() < limite:
                time.sleep(0.01)
            self.assertTrue(estado["cancelado"])
        # Al salir, el handler anterior queda restaurado.

    def test_matar_termina_el_grupo_del_ejecutor(self):
        proc = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(120)"],
                                start_new_session=True)
        self.addCleanup(lambda: proc.poll() is None and self.di._matar(proc))
        self.di._matar(proc)
        self.assertIsNotNone(proc.poll())

    @unittest.skipUnless(_PILLOW_PY, "sin Pillow en el sandbox")
    def test_salida_vacia_o_fallida_es_error_tipado(self):
        self._snapshot()
        script, _ = self._runtime_falso(texto="")
        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable):
            salida = self.di.describir(self.imagen, binario=sys.executable, ejecutor=script,
                                       validador_python=_PILLOW_PY,
                                       memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual(salida["error"]["codigo"], "salida-no-valida")
        script2, _ = self._runtime_falso(error=True)
        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable):
            salida = self.di.describir(self.imagen, binario=sys.executable, ejecutor=script2,
                                       validador_python=_PILLOW_PY,
                                       memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual(salida["error"]["codigo"], "modelo")

    def test_la_imagen_se_puede_nombrar_por_su_id(self):
        carpeta = os.path.join(rutas.GENERACIONES, "entradas", "0a1b2c3d-foto")
        self.addCleanup(shutil.rmtree, carpeta, True)
        os.makedirs(carpeta)
        shutil.copyfile(self.imagen, os.path.join(carpeta, "foto.png"))
        with mock.patch.object(self.di, "describir", side_effect=lambda ruta: {"ruta": ruta}):
            self.assertEqual(self.di.despachar(["describir-imagen", "0a1b2c3d-foto", "--json"]),
                             {"ruta": os.path.join(carpeta, "foto.png")})
            self.assertEqual(self.di.despachar(["describir-imagen", self.imagen, "--json"]), {"ruta": self.imagen})
            falta = self.di.despachar(["describir-imagen", "0a1b2c3d-otra", "--json"])
        self.assertEqual(falta["error"]["codigo"], "imagen")
        self.assertIn("0a1b2c3d-otra", falta["error"]["mensaje"])

    def test_despachar_solo_admite_la_forma_cerrada(self):
        for argv in (["describir-imagen"], ["describir-imagen", "x"],
                     ["describir-imagen", "x", "--yaml"], ["otro", "x", "--json"]):
            with self.subTest(argv=argv):
                self.assertEqual(self.di.despachar(argv)["error"]["codigo"], "orden")
        marcador = {"version_contrato": 1, "estado": "ok", "error": None}
        with mock.patch.object(self.di, "describir", return_value=marcador) as describir:
            self.assertEqual(self.di.despachar(["describir-imagen", "x", "--json"]), marcador)
            describir.assert_called_once_with("x")

    def test_el_ejecutor_real_falla_tipado_sin_el_modelo(self):
        # El ejecutor de producción se ejecuta de verdad: sin pesos ni mlx-vlm en la máquina
        # de pruebas, devuelve su error tipado y nunca descarga.
        conf = {"modelo": os.path.join(self.raiz, "no-existe"), "imagen": self.imagen,
                "prompt": self.di.PROMPT, "max_tokens": 64, "temperatura": 0}
        r = subprocess.run([sys.executable, "-I", self.di.EJECUTOR], input=json.dumps(conf),
                           capture_output=True, text=True, timeout=60,
                           env={**os.environ, "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1"})
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        datos = json.loads(r.stdout.strip().splitlines()[-1])
        self.assertEqual(datos["error"]["codigo"], "modelo")

    def test_rechaza_un_componente_enlazado_de_la_ruta(self):
        # Un directorio intermedio enlazado se rechaza aunque el destino resuelva bajo la
        # raíz de generaciones; se comprueba con lstat por componente, sin seguir el enlace.
        destino = os.path.join(rutas.GENERACIONES, "r422-subdir")
        os.makedirs(destino, exist_ok=True)
        self.addCleanup(shutil.rmtree, destino, True)
        with open(os.path.join(destino, "fixture.png"), "wb") as f:
            f.write(_png_valida(32, 32))
        enlace = os.path.join(rutas.GENERACIONES, "r422-alias")
        if os.path.islink(enlace):
            os.unlink(enlace)
        os.symlink(destino, enlace)
        self.addCleanup(lambda: os.path.islink(enlace) and os.unlink(enlace))
        salida = self.di.describir(os.path.join(enlace, "fixture.png"),
                                   memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "imagen")

    @unittest.skipUnless(_PILLOW_PY, "sin Pillow en el sandbox")
    def test_rechaza_una_imagen_truncada_aunque_la_cabecera_sea_valida(self):
        # Una cabecera PNG válida pero el archivo no llega al IEND; el decodificador real lo
        # rechaza aunque la firma y la cabecera sean válidas.
        self._snapshot()
        ruta = os.path.join(rutas.GENERACIONES, "r422-truncada.png")
        ihdr = b"IHDR" + struct.pack(">IIBBBBB", 32, 32, 8, 2, 0, 0, 0)
        truncada = (b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + ihdr
                    + struct.pack(">I", zlib.crc32(ihdr) & 0xFFFFFFFF))
        with open(ruta, "wb") as f:
            f.write(truncada)
        self.addCleanup(lambda: os.path.exists(ruta) and os.remove(ruta))
        script, recibido = self._runtime_falso()
        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable):
            salida = self.di.describir(ruta, binario=sys.executable, ejecutor=script,
                                       validador_python=_PILLOW_PY,
                                       memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "imagen")
        self.assertFalse(os.path.exists(recibido), "el VLM no debe ejecutarse con imagen truncada")

    def test_rechaza_dimensiones_extremas(self):
        # Una imagen cuyas dimensiones superan el tope se rechaza antes de decodificarla.
        ruta = os.path.join(rutas.GENERACIONES, "r422-extrema.png")
        ihdr = b"IHDR" + struct.pack(">IIBBBBB", self.di.MAX_LADO + 1, 32, 8, 2, 0, 0, 0)
        iend = b"IEND"
        png = (b"\x89PNG\r\n\x1a\n"
               + struct.pack(">I", 13) + ihdr + struct.pack(">I", zlib.crc32(ihdr) & 0xFFFFFFFF)
               + struct.pack(">I", 0) + iend + struct.pack(">I", zlib.crc32(iend) & 0xFFFFFFFF))
        with open(ruta, "wb") as f:
            f.write(png)
        self.addCleanup(lambda: os.path.exists(ruta) and os.remove(ruta))
        salida = self.di.describir(ruta, memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "imagen")

    @unittest.skipUnless(_PILLOW_PY, "sin Pillow en el sandbox")
    def test_jpeg_valido_decodificable_se_acepta(self):
        # Un JPEG válido y decodificable debe aceptarse; el lector artesanal lo
        # rechazaba. Ahora lo decodifica Pillow en un subproceso del motor.
        base = os.path.join(rutas.GENERACIONES, "r422-base-jpeg.png")
        with open(base, "wb") as f:
            f.write(_png_valida(64, 64))
        self.addCleanup(lambda: os.path.exists(base) and os.remove(base))
        ruta = os.path.join(rutas.GENERACIONES, "r422-valida.jpg")
        self.addCleanup(lambda: os.path.exists(ruta) and os.remove(ruta))
        if not _generar_imagen("jpeg", base, ruta):
            self.skipTest("ni sips ni Pillow generan el JPEG de prueba")
        self._snapshot()
        script, _ = self._runtime_falso()
        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable):
            salida = self.di.describir(ruta, binario=sys.executable, ejecutor=script,
                                       validador_python=_PILLOW_PY,
                                       memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual((salida["estado"], salida["error"]), ("ok", None))
        self.assertEqual(salida["texto"], "Una imagen de prueba.")

    @unittest.skipUnless(_PILLOW_PY, "sin Pillow en el sandbox")
    def test_rechaza_png_con_idat_truncado(self):
        # Estructura PNG completa con CRC válidos pero el flujo zlib del IDAT recortado;
        # el decodificador real lo rechaza antes de ejecutar el VLM.
        ruta = os.path.join(rutas.GENERACIONES, "r422-idat-truncado.png")
        with open(ruta, "wb") as f:
            f.write(_png_idat_truncado())
        self.addCleanup(lambda: os.path.exists(ruta) and os.remove(ruta))
        self._snapshot()
        script, recibido = self._runtime_falso()
        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable):
            salida = self.di.describir(ruta, binario=sys.executable, ejecutor=script,
                                       validador_python=_PILLOW_PY,
                                       memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "imagen")
        self.assertFalse(os.path.exists(recibido), "el VLM no debe ejecutarse con imagen corrupta")

    @unittest.skipUnless(_PILLOW_PY, "sin Pillow en el sandbox")
    def test_rechaza_png_con_zlib_corrupto(self):
        # Estructura PNG válida con un byte del flujo zlib del IDAT volteado; el
        # decodificador real lo rechaza antes de ejecutar el VLM.
        ruta = os.path.join(rutas.GENERACIONES, "r422-zlib-corrupto.png")
        with open(ruta, "wb") as f:
            f.write(_png_zlib_corrupto())
        self.addCleanup(lambda: os.path.exists(ruta) and os.remove(ruta))
        self._snapshot()
        script, recibido = self._runtime_falso()
        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable):
            salida = self.di.describir(ruta, binario=sys.executable, ejecutor=script,
                                       validador_python=_PILLOW_PY,
                                       memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "imagen")
        self.assertFalse(os.path.exists(recibido), "el VLM no debe ejecutarse con imagen corrupta")

    def test_rechaza_gif_valido_no_admitido(self):
        # Formatos no admitidos: un GIF válido —no texto arbitrario— se rechaza por firma
        # antes de decodificar; la comprobación es barata y no necesita Pillow.
        base = os.path.join(rutas.GENERACIONES, "r422-base-gif.png")
        with open(base, "wb") as f:
            f.write(_png_valida(64, 64))
        self.addCleanup(lambda: os.path.exists(base) and os.remove(base))
        ruta = os.path.join(rutas.GENERACIONES, "r422-valido.gif")
        self.addCleanup(lambda: os.path.exists(ruta) and os.remove(ruta))
        if not _generar_imagen("gif", base, ruta):
            self.skipTest("ni sips ni Pillow generan el GIF de prueba")
        script, recibido = self._runtime_falso()
        with parches_motores.parchear(self.di.motores, "binario", return_value=sys.executable):
            salida = self.di.describir(ruta, binario=sys.executable, ejecutor=script,
                                       validador_python=_PILLOW_PY,
                                       memoria_mod=MemoriaDoble(8.0), base=self.base)
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "imagen")
        self.assertFalse(os.path.exists(recibido), "el VLM no debe ejecutarse con formato no admitido")


if __name__ == "__main__":
    unittest.main()