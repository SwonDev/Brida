"""Entrenamiento LoRA de difusión (mflux + Krea 2 Raw): el ciclo entrenar → usar de la fila 4.

Estas pruebas solo se ejecutan en entorno aislado (`GESTOR_PRUEBA`): cada clase nace con sus propias
raíces (estado, imagen y generaciones) dentro de su directorio de caso, que se limpia al acabar sin cruzar
enlaces. El entrenamiento nunca se ejecuta en las pruebas: el entrenador oficial se sustituye por un
fixture que emite el mismo contrato de checkpoints (el formato del wheel mflux 0.24.0 vendorado), y el
wheel vendorado comprueba que sus resolvers reales leen esos checkpoints.
"""
import json
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zlib
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
if not os.environ.get("GESTOR_PRUEBA"):
    raise SystemExit("estas pruebas solo se ejecutan con GESTOR_PRUEBA apuntando a un sandbox")

from gestor_modelos import datasets_lora as ds, entrenamiento_lora as el, hf, instalar_motor, rutas, trabajos  # noqa: E402
from gestor_modelos.limites_entrenamiento import LIMITES  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

BASE_REPO = "krea/Krea-2-Raw"
FECHA = "2026-12-12"
# La versión real del runtime se conserva antes de que el setUp la doble (la prueba de la sonda la necesita).
_VERSION_MFLUX_REAL = el._version_mflux


def _png(ancho: int = 96, alto: int = 96) -> bytes:
    """PNG RGB mínimo y válido (el contrato del dataset exige imágenes reales)."""
    filas = b"".join(b"\x00" + bytes([(x * 7) % 256 for x in range(ancho)]) for _ in range(alto))

    def chunk(tipo: bytes, datos: bytes) -> bytes:
        return (struct.pack(">I", len(datos)) + tipo + datos
                + struct.pack(">I", zlib.crc32(tipo + datos) & 0xFFFFFFFF))

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", ancho, alto, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(filas, 6)) + chunk(b"IEND", b""))


# Entrenador de prueba: mismo contrato que `mflux-train --config` (excluye --config o --resume, escribe
# checkpoints {iteración}_checkpoint.zip con el estado reanudable del entrenador oficial y sale 0).
# El checkpoint reproduce el formato del wheel mflux 0.24.0 vendorado: checkpoint.json con «files» y
# run.json con la raíz de datos, como `TrainingState.save`. Las iteraciones del entrenamiento son
# lotes por época × épocas (como `total_number_of_steps` del iterador del wheel); «steps» es el nº de
# pasos de difusión de las previews y no alarga el entrenamiento.
ENTRENADOR_FIXTURE = r'''#!/usr/bin/env python3
import argparse
import json
import os
import signal
import struct
import sys
import time
import zipfile


def safetensors(entradas):
    cabecera, datos, offset = {}, bytearray(), 0
    for clave, dtype, forma, blob in entradas:
        cabecera[clave] = {"dtype": dtype, "shape": forma, "data_offsets": [offset, offset + len(blob)]}
        offset += len(blob)
        datos += blob
    encabezado = json.dumps(cabecera, separators=(",", ":")).encode("utf-8")
    return struct.pack("<Q", len(encabezado)) + encabezado + bytes(datos)


def claves_adapter(config):
    claves = []
    for target in config["lora_layers"]["targets"]:
        for n in range(target["blocks"]["start"], target["blocks"]["end"]):
            ruta = target["module_path"].format(block=n)
            claves.append(f"transformer.{ruta}.lora_A.weight")
            claves.append(f"transformer.{ruta}.lora_B.weight")
    return claves


def contar_muestras(carpeta):
    extensiones = (".png", ".jpg", ".jpeg", ".webp")
    return sum(1 for nombre in os.listdir(carpeta) if nombre.lower().endswith(extensiones))


def guardar_checkpoint(salida, iteracion, config, muestras):
    """El checkpoint con el formato del entrenador oficial (mflux 0.24.0): checkpoint.json con «files»
    (config, optimizer, lora_adapter, iterator y loss) y run.json con la raíz de datos resoluble."""
    dir_ck = os.path.join(salida, "checkpoints")
    os.makedirs(dir_ck, exist_ok=True)
    n = f"{iteracion:07d}"
    nombres = {"config": f"{n}_config.json", "optimizer": f"{n}_optimizer.safetensors",
               "lora_adapter": f"{n}_adapter.safetensors", "iterator": f"{n}_iterator.json",
               "loss": f"{n}_loss.json"}
    adaptador = safetensors([(c, "F32", [4, 4], bytes(64)) for c in claves_adapter(config)])
    optimizer = safetensors([("transformer.param", "F32", [1], bytes(4))])
    zip_path = os.path.join(dir_ck, f"{n}_checkpoint.zip")
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(nombres["lora_adapter"], adaptador)
        z.writestr(nombres["optimizer"], optimizer)
        z.writestr(nombres["iterator"], json.dumps({"num_iterations": iteracion,
                                                    "start_date_time": "2026-12-12 00:00:00"}))
        z.writestr(nombres["loss"], json.dumps({"steps": []}))
        z.writestr(nombres["config"], json.dumps(config))
        z.writestr("checkpoint.json", json.dumps({
            "metadata": {"start": "2026-12-12 00:00:00", "end": "2026-12-12 00:00:00",
                         "duration": "0", "number_of_training_data": muestras},
            "files": nombres}))
        data_root = config["data"]
        images = sorted(nombre for nombre in os.listdir(data_root)
                        if nombre.lower().endswith((".png", ".jpg", ".jpeg", ".webp")))
        z.writestr("run.json", json.dumps({
            "version": 1, "created_at": "2026-12-12 00:00:00", "model": config["model"],
            "is_edit": False, "data_root": data_root,
            "data_root_relative": os.path.relpath(data_root, dir_ck),
            "data_fingerprint": {"count": muestras, "images": images, "input_images": [],
                                 "is_edit": False},
            "checkpoint_files": nombres}))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--config")
    parser.add_argument("--resume")
    args = parser.parse_args()
    if bool(args.config) == bool(args.resume):
        parser.error("provee exactamente --config o --resume")
    signal.signal(signal.SIGINT, lambda *_a: sys.exit(130))
    if args.resume:
        # Como TrainingSpec._from_checkpoint del wheel oficial: checkpoint.json["files"] y run.json.
        with zipfile.ZipFile(args.resume) as z:
            checkpoint = json.loads(z.read("checkpoint.json"))
            nombres = checkpoint["files"]
            config = json.loads(z.read(nombres["config"]))
            iterator = json.loads(z.read(nombres["iterator"]))
            run = json.loads(z.read("run.json"))
        data_root = run.get("data_root") or os.path.join(
            os.path.dirname(args.resume), run.get("data_root_relative", ""))
        config["data"] = data_root
        inicio = int(iterator["num_iterations"])
    else:
        with open(args.config) as f:
            config = json.load(f)
        inicio = 0
    salida = config["checkpoint"]["output_path"]
    muestras = contar_muestras(config["data"])
    total = ((muestras + config["training_loop"]["batch_size"] - 1)
             // config["training_loop"]["batch_size"]) * config["training_loop"]["num_epochs"]
    guardado = int(config["checkpoint"]["save_frequency"])
    retardo = float(config.get("simular_retardo_s", 0))
    for it in range(inicio + 1, total + 1):
        time.sleep(retardo)
        if it % guardado == 0:
            guardar_checkpoint(salida, it, config, muestras)
    if total % guardado != 0:
        guardar_checkpoint(salida, total, config, muestras)
    print(f"entrenamiento fixture completado: {total} iteraciones")
    sys.exit(0)


if __name__ == "__main__":
    main()
'''

WHEEL_VENDOR = Path(__file__).resolve().parent / "fixtures" / "wheel_mflux_0240"


def _worker_falso(_tid):
    """Handle de worker vivo para pruebas que lo ejecutan manualmente o en línea."""
    return mock.Mock(pid=os.getpid())


class _Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("estas pruebas solo se ejecutan con GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="cflora-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(self._limpiar_caso)
        # Raíces propias del caso: trabajos, medición, adaptadores y caché nacen y mueren con su
        # directorio. Nada compartido que limpiar: la limpieza sólo toca este directorio.
        self.estado_caso = os.path.join(self.dir, "estado")
        self.imagen_caso = os.path.join(self.dir, "imagen")
        self.generaciones_caso = os.path.join(self.dir, "generaciones")
        self.imagen_compartida = rutas.IMAGEN   # valor original, para comprobar que el caso no lo toca
        for carpeta in (self.estado_caso, self.imagen_caso, self.generaciones_caso):
            os.makedirs(carpeta, exist_ok=True)
        estado = mock.patch.object(rutas, "estado",
                                   lambda nombre: os.path.join(self.estado_caso, nombre))
        estado.start()
        self.addCleanup(estado.stop)
        imagen = mock.patch.object(rutas, "IMAGEN", self.imagen_caso)
        imagen.start()
        self.addCleanup(imagen.stop)
        generaciones = mock.patch.object(rutas, "GENERACIONES", self.generaciones_caso)
        generaciones.start()
        self.addCleanup(generaciones.stop)
        self.origen = os.path.join(self.dir, "origen")
        os.makedirs(self.origen, exist_ok=True)
        self.paquete(muestras=3)
        self.entrenador = os.path.join(self.dir, "bin", "mflux-train")
        os.makedirs(os.path.dirname(self.entrenador), exist_ok=True)
        with open(self.entrenador, "w", encoding="utf-8") as f:
            f.write(ENTRENADOR_FIXTURE)
        os.chmod(self.entrenador, 0o755)
        # El espacio se comprueba con el disco real del sandbox (hay de sobra); el llavero se dobla:
        # nunca se toca el llavero real ni se abre ningún diálogo de SecurityAgent.
        credenciales = mock.patch.object(el.credenciales, "leer", lambda cuenta: "hf-token-de-prueba")
        credenciales.start()
        self.addCleanup(credenciales.stop)
        # Runtime «instalado» para la mayoría de las pruebas: la versión se lee del intérprete del runtime.
        version = mock.patch.object(el, "_version_mflux", lambda: "0.24.0")
        version.start()
        self.addCleanup(version.stop)
        entrenador = mock.patch.object(el, "_binario_entrenador", lambda: self.entrenador)
        entrenador.start()
        self.addCleanup(entrenador.stop)
        # La base de la receta «está en caché»: una instantánea diminuta de prueba (nunca se descarga).
        snapshot = os.path.join(rutas.HF_HUB, "models--" + BASE_REPO.replace("/", "--"),
                                "snapshots", "a" * 40)
        os.makedirs(snapshot, exist_ok=True)
        with open(os.path.join(snapshot, "config.json"), "wb") as f:
            f.write(b"{}")
        with open(os.path.join(snapshot, "transformer.safetensors"), "wb") as f:
            f.write(b"\x00\x00")
        el._guardar_manifiesto_base(el.RECETA_KREA2_RAW, {
            "repo": BASE_REPO, "sha": "a" * 40,
            "archivos": [{"ruta": "config.json", "tam": 2, "sha256": None},
                         {"ruta": "transformer.safetensors", "tam": 2, "sha256": None}],
        })

    def _limpiar_caso(self):
        """La limpieza sólo toca el directorio propio del caso y comprueba que no cruza enlaces: con un
        enlace intermedio hacia un vecino, el vecino sobrevive."""
        if os.path.islink(self.dir):
            raise AssertionError("la raíz del caso es un enlace: no se borra")
        sandbox = os.path.realpath(os.environ["GESTOR_PRUEBA"])
        if not os.path.realpath(self.dir).startswith(sandbox + os.sep):
            raise AssertionError("la raíz del caso está fuera del sandbox: no se borra")
        shutil.rmtree(self.dir, ignore_errors=True)

    def paquete(self, muestras=3):
        """Paquete de dataset válido del contrato de dataset (pares imagen+caption y manifiesto)."""
        shutil.rmtree(self.origen, ignore_errors=True)
        carpeta = os.path.join(self.origen, ds.CARPETA_MUESTRAS)
        os.makedirs(carpeta, exist_ok=True)
        for i in range(muestras):
            ident = f"muestra-{i + 1:02d}"
            with open(os.path.join(carpeta, ident + ".png"), "wb") as f:
                f.write(_png())
            with open(os.path.join(carpeta, ident + ".txt"), "w", encoding="utf-8") as f:
                f.write("una silla azul sobre fondo blanco\n")
        manifiesto = ds.crear_manifiesto(self.origen, {
            "dataset_id": "sillas-krea",
            "licencia": "CC-BY-4.0",
            "rights_basis": "permiso_explicito",
            "entrenador": {"nombre": "mflux", "version": "0.24.0", "perfil": "krea-2-raw"},
            "modelo_base": {"id": BASE_REPO, "revision": "a" * 40, "formato": "safetensors",
                            "licencia": "LicenseRef-krea-2-community-license"},
            "creado": FECHA,
            "procedencia": {"origen": "propia", "referencia": None},
        })
        with open(os.path.join(self.origen, ds.NOMBRE_MANIFIESTO), "w", encoding="utf-8") as f:
            json.dump(manifiesto, f, ensure_ascii=False)

    def _entrenar(self, steps=6, save_frequency=3):
        # El caso controla el worker manualmente abajo; el lanzamiento nunca debe dejar un proceso
        # asíncrono que compita con esa ejecución ni sobreviva a la limpieza del sandbox.
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": steps,
                                "epochs": 1, "save_frequency": save_frequency})
        self.assertIsNone(salida.get("error"), salida)
        tid = salida["trabajo_id"]
        el.ejecutar_trabajo(tid)
        return tid

    def _esperar_checkpoint(self, tid, iteracion, timeout=20):
        dir_ck = os.path.join(el._ruta_salida(tid), "checkpoints")
        nombre = f"{iteracion:07d}_checkpoint.zip"
        limite = time.time() + timeout
        while time.time() < limite:
            if os.path.isfile(os.path.join(dir_ck, nombre)):
                return
            time.sleep(0.05)
        self.fail(f"el checkpoint {nombre} no apareció: {trabajos.leer(tid)}")

    def _config_con_retardo(self, tid, retardo):
        config = el.util.leer_json(el._ruta_config(tid))
        config["simular_retardo_s"] = retardo
        el.util.guardar_json(el._ruta_config(tid), config, modo=0o600)


class SandboxTests(_Base):
    def test_base_y_worker_se_importan_sin_cargar_la_fachada(self):
        backend = str(Path(__file__).resolve().parents[2])
        raiz_pruebas = os.path.join(self.dir, "pruebas-gestor")
        sandbox = os.path.join(raiz_pruebas, "imports")
        nvme_prueba = os.path.join(sandbox, "nvme")
        os.makedirs(nvme_prueba, exist_ok=True)
        entorno = {
            "HOME": self.dir,
            "TMPDIR": self.dir,
            "BRIDA_TMP": self.dir,
            "GESTOR_PRUEBA": sandbox,
            "GESTOR_PRUEBA_RAIZ": nvme_prueba,
            "PYTHONPATH": backend,
            "PYTHONDONTWRITEBYTECODE": "1",
        }
        for modulo in ("entrenamiento_lora_base", "entrenamiento_lora_worker"):
            with self.subTest(modulo=modulo):
                resultado = subprocess.run(
                    [sys.executable, "-B", "-c", f"import gestor_modelos.{modulo}"],
                    cwd=self.dir, env=entorno, capture_output=True, text=True, timeout=20)
                self.assertEqual(resultado.returncode, 0, resultado.stderr)

    def test_la_limpieza_del_caso_no_cruza_un_enlace_intermedio(self):
        """Regresión: la reproducción creaba un enlace intermedio del estado del caso
        hacia un vecino y la limpieza lo seguía, borrando el vecino. Con la limpieza sólo sobre el
        directorio propio del caso, el vecino sobrevive."""
        vecino = tempfile.mkdtemp(prefix="vecino-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, vecino, True)
        os.makedirs(os.path.join(vecino, "trabajos"))
        with open(os.path.join(vecino, "trabajos", "testigo.json"), "w", encoding="utf-8") as f:
            json.dump({"id": "testigo", "tipo": "entrenamiento-lora"}, f)
        with open(os.path.join(vecino, el.RUTA_MEDICION), "w", encoding="utf-8") as f:
            f.write("{}")
        # El estado del caso se sustituye por un enlace al vecino (enlace intermedio).
        shutil.rmtree(self.estado_caso)
        os.symlink(vecino, self.estado_caso)
        self._limpiar_caso()
        self.assertTrue(os.path.isfile(os.path.join(vecino, "trabajos", "testigo.json")),
                        "la limpieza siguió el enlace intermedio y borró el vecino")

    def test_el_trabajo_y_la_medicion_viven_en_las_raices_del_caso(self):
        tid = self._entrenar(steps=2, save_frequency=1)
        self.assertTrue(os.path.isfile(os.path.join(self.estado_caso, "trabajos", f"{tid}.json")))
        self.assertTrue(os.path.isfile(os.path.join(self.estado_caso, el.RUTA_MEDICION)))
        trabajo = trabajos.leer(tid)
        self.assertEqual(trabajo["estado"], "completado")
        self.assertTrue(os.path.isfile(os.path.join(self.imagen_caso, trabajo["checkpoint_publicado"])))


class EstadoTests(_Base):
    def test_estado_informa_sin_dato_hasta_medir(self):
        estado = el.estado()
        self.assertEqual(estado["recetas"][0]["id"], "krea2-raw-lora")
        self.assertTrue(estado["recetas"][0]["base"]["gated"])
        self.assertTrue(estado["runtime"]["entrenador"])   # fixture del setUp
        self.assertIsNone(el.medicion_guardada())

    def test_la_base_de_la_receta_va_anidada_con_su_gated(self):
        estado = el.estado()
        receta = estado["recetas"][0]
        self.assertIsInstance(receta["base"], dict)
        self.assertEqual(receta["base"]["repo"], BASE_REPO)
        self.assertTrue(receta["base"]["gated"])
        self.assertEqual(receta["base"]["licencia"], "LicenseRef-krea-2-community-license")
        self.assertGreater(receta["base"]["bytes_aprox"], 1024 ** 3)

    def test_el_estado_no_reproduce_secrets(self):
        texto = json.dumps(el.estado(), ensure_ascii=False)
        self.assertNotIn("hf-token-de-prueba", texto)
        self.assertNotIn(os.path.expanduser("~"), texto)

    def test_sin_llavero_no_se_rompe_la_consulta(self):
        with mock.patch.object(el.credenciales, "leer", lambda cuenta: None):
            estado = el.estado()
        self.assertEqual(estado["error"], None)


class PlanTests(_Base):
    def test_una_receta_sucia_se_rechaza_antes_de_escribir(self):
        salida = el.planificar({"receta": "krea2-raw-lora", "carpeta": "/etc"})
        self.assertEqual(salida["error"]["codigo"], "dataset")   # receta válida, carpeta inexistente
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "cualcosa", "carpeta": self.origen})
        self.assertEqual(salida["error"]["codigo"], "receta")
        self.assertEqual(trabajos.listar(), [])

    def test_planificar_no_escribe_trabajos_ni_config(self):
        salida = el.planificar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 100})
        self.assertIsNone(salida["error"])
        self.assertEqual(trabajos.listar(), [])
        self.assertTrue(salida["listo"])   # el dataset existe y hay espacio

    def test_el_panel_distingue_pasos_de_difusion_de_iteraciones(self):
        salida = el.planificar({"receta": "krea2-raw-lora", "carpeta": self.origen,
                                "steps": 200, "epochs": 4})
        self.assertEqual(salida["pasos"], 200)            # pasos de difusión de las previews
        self.assertEqual(salida["iteraciones"], 12)       # 3 muestras, lote 1, 4 épocas → 3×4
        self.assertEqual(salida["dataset"]["muestras"], 3)

    def test_los_topes_del_catalogo_rigen_en_la_orden(self):
        for nombre, (minimo, maximo) in LIMITES.items():
            for valor in (minimo - 1, maximo + 1, True, "3"):
                for orden in (el.planificar, el.lanzar):
                    with self.subTest(nombre=nombre, valor=valor, orden=orden.__name__), \
                            mock.patch.object(el, "_lanzar_worker", _worker_falso):
                        salida = orden({"receta": "krea2-raw-lora", "carpeta": self.origen, nombre: valor})
                        self.assertEqual(salida["error"]["codigo"], "entrada")
                        self.assertIn(f"{nombre} debe ser un entero de {minimo} a {maximo}",
                                      salida["error"]["mensaje"])
            maxima = el.planificar({"receta": "krea2-raw-lora", "carpeta": self.origen, nombre: maximo})
            self.assertIsNone(maxima["error"])
        self.assertEqual(trabajos.listar(), [])

    def test_el_ensayo_dice_cuanto_descargara(self):
        datos = {"receta": "krea2-raw-lora", "carpeta": self.origen}
        casos = (
            (False, "/bin/true", "Descarga unos 35,7 GB del modelo base."),
            (True, "/bin/true", "El modelo base ya está en este Mac."),
            (True, None, "El modelo base ya está en este Mac. También descarga el entrenador, que ocupa "
             "alrededor de 1,1 GB."),
        )
        for en_cache, entrenador, texto in casos:
            with self.subTest(en_cache=en_cache, entrenador=entrenador), \
                    mock.patch.object(el, "_base_en_cache", lambda _receta: en_cache), \
                    mock.patch.object(el, "_binario_entrenador", lambda: entrenador), \
                    mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}):
                self.assertEqual(el.planificar(datos)["descarga"], texto)
        with mock.patch.object(el, "_base_en_cache", lambda _receta: False), \
                mock.patch.object(el, "_binario_entrenador", lambda: "/bin/true"), \
                mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "en"}):
            self.assertEqual(el.planificar(datos)["descarga"], "Downloads about 35.7 GB for the base model.")

    def test_el_ensayo_declara_como_impedimento_solo_la_falta_de_espacio(self):
        datos = {"receta": "krea2-raw-lora", "carpeta": self.origen}
        with mock.patch.object(el, "_base_en_cache", lambda _receta: False), \
                mock.patch.object(el, "_binario_entrenador", lambda: None):
            sin_entrenador = el.planificar(datos)
            self.assertFalse(sin_entrenador["listo"])
            self.assertIsNone(sin_entrenador["impedimento"])
            for idioma, texto in (("es", "No hay espacio para entrenar: hacen falta unos 63,1 GB libres."),
                                  ("en", "There isn’t enough space to train: about 63.1 GB must be free."),
                                  ("zh-Hans", "空间不足，无法训练：需要约 63.1 GB 可用空间。")):
                with self.subTest(idioma=idioma), mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": idioma}), \
                        mock.patch.object(el.espacio.shutil, "disk_usage", return_value=mock.Mock(free=10 ** 9)):
                    salida = el.planificar(datos)
                    self.assertIsNone(salida["error"])
                    self.assertEqual(salida["impedimento"], texto)
                    self.assertEqual(el.lanzar(datos)["error"], {"codigo": "espacio", "mensaje": texto})

    def test_un_dataset_de_cero_muestras_no_es_planificable(self):
        shutil.rmtree(os.path.join(self.origen, ds.CARPETA_MUESTRAS))
        salida = el.planificar({"receta": "krea2-raw-lora", "carpeta": self.origen})
        self.assertEqual(salida["error"]["codigo"], "dataset")

    def test_planificar_sin_runtime_indica_aprovisionamiento_automatico(self):
        with mock.patch.object(el, "_binario_entrenador", lambda: None):
            salida = el.planificar({"receta": "krea2-raw-lora", "carpeta": self.origen})
        self.assertIsNone(salida["error"])
        self.assertFalse(salida["listo"])
        self.assertIn("runtime", " ".join(salida["motivos"]))
        self.assertIn("aprovisiona solo", " ".join(salida["motivos"]))

    def test_espacio_insuficiente_bloquea_el_lanzado(self):
        with mock.patch.object(el.espacio, "comprobar",
                               side_effect=RuntimeError("no hay espacio suficiente en el volumen de destino")):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen})
        self.assertEqual(salida["error"]["codigo"], "espacio")
        self.assertEqual(trabajos.listar(), [])


class LanzarTests(_Base):
    def test_lanzar_valida_antes_de_escribir(self):
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": "/etc/passwd"})
        self.assertEqual(salida["error"]["codigo"], "dataset")
        self.assertEqual(trabajos.listar(), [])

    def test_entrena_unos_pasos_convierte_y_publica_con_procedencia(self):
        tid = self._entrenar(steps=6, save_frequency=3)
        trabajo = trabajos.leer(tid)
        self.assertEqual(trabajo["estado"], "completado")
        self.assertTrue(trabajo["checkpoint_publicado"].startswith("loras/"))
        self.assertEqual(trabajo["meta"]["pasos"], 6)
        self.assertEqual(trabajo["meta"]["iteraciones"], 3)   # 3 muestras, lote 1, 1 época
        # Procedencia en la galería: receta, base, licencia y digest del dataset.
        ruta = os.path.join(rutas.IMAGEN, trabajo["checkpoint_publicado"])
        self.assertTrue(os.path.isfile(ruta))
        proc = el.util.leer_json(ruta + ".entrenamiento.json")
        self.assertEqual(proc["receta"], "krea2-raw-lora")
        self.assertEqual(proc["base"]["repo"], BASE_REPO)
        self.assertEqual(proc["licencia_base"], "LicenseRef-krea-2-community-license")
        self.assertEqual(proc["dataset_id"], "sillas-krea")
        self.assertEqual(len(proc["sha256"]), 64)
        self.assertEqual(proc["sha256"], hashlib_sha(ruta))
        # Calibración: dato medido con su configuración. Las claves son las que modela el contrato
        # Swift (`MedicionEntrenamientoLoRA`): pasos de difusión e iteraciones de entrenamiento.
        med = el.medicion_guardada()
        for clave in ("receta", "medido_en", "mflux_version", "duracion_s", "pasos", "iteraciones",
                      "segundos_por_paso", "pico_memoria_gib"):
            self.assertIn(clave, med)
        self.assertEqual(med["receta"], "krea2-raw-lora")
        self.assertEqual(med["pasos"], 6)          # pasos de difusión de las previews
        self.assertEqual(med["iteraciones"], 3)    # iteraciones de entrenamiento (3 muestras, lote 1, 1 época)
        self.assertEqual(el.estado_memoria()["estado"], "medido")

    def test_un_segundo_trabajo_pesado_se_rechaza(self):
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            primera = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
            segunda = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        self.assertIsNone(primera.get("error"))
        self.assertEqual(segunda["error"]["codigo"], "trabajo")

    def test_el_motivo_del_entrenador_no_reproduce_una_traza_inglesa(self):
        ruta = os.path.join(self.dir, "entrenamiento.log")
        with open(ruta, "w", encoding="utf-8") as f:
            f.write("Traceback: OSError: No space left on device\n")
        motivo = el._motivo_fallo(ruta)
        self.assertIn("El entrenador terminó con un error", motivo)
        self.assertNotIn("Traceback", motivo)
        self.assertNotIn("No space left", motivo)

    def test_un_segundo_lanzamiento_se_rechaza_durante_descarga(self):
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            primera = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
            trabajos.actualizar(primera["trabajo_id"], estado="descargando")
            segunda = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        self.assertIsNone(primera.get("error"))
        self.assertEqual(segunda["error"]["codigo"], "trabajo")
        self.assertEqual(len([t for t in trabajos.listar() if t.get("tipo") == el.TIPO_TRABAJO]), 1)

    def test_reanudar_no_compite_con_otro_entrenamiento(self):
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            primero = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
            trabajos.actualizar(primero["trabajo_id"], estado="pausado")
            segundo = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
            reanudar = el.reanudar(primero["trabajo_id"])
        self.assertIsNone(segundo.get("error"))
        self.assertEqual(reanudar["error"]["codigo"], "trabajo")
        self.assertEqual(trabajos.leer(primero["trabajo_id"])["estado"], "pausado")
        self.assertEqual(trabajos.leer(segundo["trabajo_id"])["estado"], "en_curso")

    def test_el_cerrojo_global_rechaza_dos_lanzamientos_solapados(self):
        ruta = rutas.estado(el.RUTA_CERROJO_COLA)
        soporte = os.path.join(self.dir, "mantener_cerrojo.py")
        with open(soporte, "w", encoding="utf-8") as f:
            f.write(
                "import fcntl, os, sys, time\n"
                "fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600)\n"
                "fcntl.flock(fd, fcntl.LOCK_EX)\n"
                "print('listo', flush=True)\n"
                "time.sleep(30)\n"
            )
        proceso = subprocess.Popen([sys.executable, "-B", soporte, ruta],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            aviso = proceso.stdout.readline()
            if aviso != "listo\n":
                detalle = proceso.stderr.read() if proceso.poll() is not None else ""
                self.fail(f"el proceso no adquirió el cerrojo de prueba: {aviso!r} {detalle!r}")
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
            self.assertEqual(salida["error"]["codigo"], "trabajo")
            self.assertEqual(trabajos.listar(), [])
        finally:
            if proceso.poll() is None:
                proceso.terminate()
            proceso.wait()
            for tubo in (proceso.stdout, proceso.stderr):
                if tubo is not None:
                    tubo.close()

    def test_fallo_de_medicion_deja_publicacion_completada_y_permita_seguir(self):
        with mock.patch.object(el, "_guardar_medicion", side_effect=OSError("disco de prueba lleno")):
            tid = self._entrenar(steps=2, save_frequency=1)
        trabajo = trabajos.leer(tid)
        self.assertEqual(trabajo["estado"], "completado")
        self.assertTrue(trabajo.get("checkpoint_publicado"))
        self.assertIn("medición", trabajo.get("aviso") or "")
        estado_trabajo = next(t for t in el.estado()["trabajos"] if t["id"] == tid)
        self.assertEqual(estado_trabajo["aviso"], trabajo["aviso"])
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            siguiente = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        self.assertIsNone(siguiente.get("error"))

    def test_el_adaptador_publicado_se_abre_con_el_lector_real(self):
        """Regresión: el adaptador publicado estaba corrupto (cabecera duplicada).
        El publicado se abre con el lector real del módulo y sus tamaños cuadran con la sección de
        datos; no queda ningún JSON de cabecera dentro de los datos."""
        tid = self._entrenar(steps=2, save_frequency=1)
        publicado = trabajos.leer(tid)["checkpoint_publicado"]
        ruta = os.path.join(rutas.IMAGEN, publicado)
        cabecera, datos = el._leer_safetensors(ruta)
        self.assertNotIn("__metadata__", cabecera, "el adaptador no debe arrastrar la cabecera vieja")
        fin = max(info["data_offsets"][1] for info in cabecera.values())
        self.assertEqual(fin, len(datos), "la sección de datos no termina en el último offset")
        for clave, info in cabecera.items():
            tam = math.prod(info["shape"]) * el._TAM_DTYPE[info["dtype"]]
            self.assertEqual(info["data_offsets"][1] - info["data_offsets"][0], tam)
            self.assertLessEqual(info["data_offsets"][1], len(datos))
        self.assertNotIn(b'{"transformer', datos)
        self.assertNotIn(b'{"diffusion_model', datos)

    def test_una_seccion_de_datos_a_medias_se_rechaza_antes_de_publicar(self):
        cabecera = el.convertir_claves(
            {"transformer.blocks.0.attn.wq.lora_A.weight":
             {"dtype": "F32", "shape": [4, 4], "data_offsets": [0, 64]}})
        el._verificar_adaptador(cabecera, bytes(64))   # cuadra: no lanza
        with self.assertRaises(el.ErrorEntrenamiento):
            el._verificar_adaptador(cabecera, bytes(32))   # truncada
        with self.assertRaises(el.ErrorEntrenamiento):
            el._verificar_adaptador(cabecera, bytes(128))  # sobra (la corrupción de cabecera duplicada)
        with self.assertRaises(el.ErrorEntrenamiento):
            el._verificar_adaptador({"x": {"dtype": "DESCONOCIDO", "shape": [1], "data_offsets": [0, 1]}},
                                    bytes(1))

    def test_dos_ejecuciones_no_pisan_el_adaptador_anterior(self):
        tid1 = self._entrenar(steps=2, save_frequency=1)
        pub1 = trabajos.leer(tid1)["checkpoint_publicado"]
        tid2 = self._entrenar(steps=2, save_frequency=1)
        pub2 = trabajos.leer(tid2)["checkpoint_publicado"]
        self.assertNotEqual(pub1, pub2)
        self.assertIn(tid1, pub1)
        self.assertIn(tid2, pub2)
        self.assertTrue(os.path.isfile(os.path.join(rutas.IMAGEN, pub1)), "se pisó el adaptador previo")
        self.assertTrue(os.path.isfile(os.path.join(rutas.IMAGEN, pub2)))
        self.assertEqual(len(el._listar_adaptadores()), 2)

    def test_si_falla_el_sidecar_se_retira_solo_la_publicacion_nueva(self):
        tid1 = self._entrenar(steps=2, save_frequency=1)
        pub1 = trabajos.leer(tid1)["checkpoint_publicado"]
        guardar_real = el.util.guardar_json

        def _fallar_sidecar(ruta, datos, **kw):
            if ruta.endswith(".entrenamiento.json"):
                raise OSError("disco lleno")
            guardar_real(ruta, datos, **kw)

        with mock.patch.object(el.util, "guardar_json", side_effect=_fallar_sidecar):
            tid2 = self._entrenar(steps=2, save_frequency=1)
        trabajo = trabajos.leer(tid2)
        self.assertEqual(trabajo["estado"], "fallido")
        self.assertIn("sidecar", trabajo.get("motivo") or "")
        nombre2 = f"krea2-lora-sillas-krea-{tid2}.safetensors"
        self.assertFalse(os.path.exists(os.path.join(rutas.IMAGEN, "loras", nombre2)),
                         "el adaptador nuevo quedó tras retirar su sidecar")
        self.assertTrue(os.path.isfile(os.path.join(rutas.IMAGEN, pub1)),
                        "se retiró también la publicación previa")


class PublicacionTests(_Base):
    def test_publicar_sin_checkpoint_falla_claro(self):
        with self.assertRaises(el.ErrorEntrenamiento) as ctx:
            el.publicar("t1", el.RECETA_KREA2_RAW, None)
        self.assertEqual(ctx.exception.codigo, "adaptador")


class PausaReanudacionTests(_Base):
    def test_pausa_deja_checkpoint_y_reanudar_continua_desde_el(self):
        self.paquete(muestras=6)   # 6 muestras, lote 1, 2 épocas → 12 iteraciones, guardado cada 4
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 10,
                                "epochs": 2, "save_frequency": 4})
        tid = salida["trabajo_id"]
        self._config_con_retardo(tid, 0.3)
        hilo = threading.Thread(target=el.ejecutar_trabajo, args=(tid,), daemon=True)
        hilo.start()
        self._esperar_checkpoint(tid, 4)
        el.pausar(tid)
        hilo.join(timeout=40)
        self.assertFalse(hilo.is_alive(), "el worker de la pausa no terminó")
        trabajo = trabajos.leer(tid)
        self.assertEqual(trabajo["estado"], "pausado")
        self.assertTrue(trabajo["checkpoint_reprise"], "la pausa dejó un checkpoint de reprise")
        with mock.patch.object(el, "_lanzar_worker", lambda t: el.ejecutar_trabajo(t)):
            salida = el.reanudar(tid)
        self.assertIsNone(salida.get("error"), salida)
        self.assertTrue(salida["checkpoint_reprise"])
        trabajo = trabajos.leer(tid)
        self.assertEqual(trabajo["estado"], "completado")
        self.assertTrue(trabajo["checkpoint_publicado"].startswith("loras/"))
        # El adaptador publicado procede del checkpoint final de la reprise.
        self.assertTrue(trabajo["checkpoint_reprise"].endswith("0000012_checkpoint.zip"),
                        trabajo["checkpoint_reprise"])

    def test_pausa_antes_del_primer_guardado_reanuda_desde_cero_con_salida_nueva(self):
        self.paquete()   # 3 muestras → 3 iteraciones, guardado cada 2 (primer checkpoint a ~3 s)
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 4,
                                "epochs": 1, "save_frequency": 2})
        tid = salida["trabajo_id"]
        self._config_con_retardo(tid, 2.0)
        hilo = threading.Thread(target=el.ejecutar_trabajo, args=(tid,), daemon=True)
        hilo.start()
        limite = time.time() + 30
        while time.time() < limite:
            trabajo_actual = trabajos.leer(tid) or {}
            meta_actual = trabajo_actual.get("meta") or {}
            if trabajo_actual.get("estado") == "en_curso" and meta_actual.get("pid_entrenador"):
                break
            time.sleep(0.05)
        else:
            self.fail(f"el entrenador no arrancó: {trabajos.leer(tid)}")
        carpeta_checkpoints = os.path.join(el._ruta_salida(tid), "checkpoints")
        self.assertFalse(os.path.isdir(carpeta_checkpoints) and os.listdir(carpeta_checkpoints),
                         "la prueba debía pedir pausa antes del primer checkpoint")
        pausa = el.pausar(tid)
        self.assertIsNone(pausa.get("error"), pausa)
        self.assertEqual(pausa.get("estado"), "pausando")
        self.assertEqual(trabajos.leer(tid)["estado"], "pausando")
        hilo.join(timeout=40)
        self.assertFalse(hilo.is_alive(), "el worker de la pausa no terminó")
        trabajo = trabajos.leer(tid)
        self.assertEqual(trabajo["estado"], "pausado")
        self.assertFalse(trabajo["checkpoint_reprise"], "no había checkpoint que reanudar")
        salida_base = el._ruta_salida(tid)
        with mock.patch.object(el, "_lanzar_worker", lambda t: el.ejecutar_trabajo(t)):
            salida = el.reanudar(tid)
        self.assertIsNone(salida.get("error"), salida)
        trabajo = trabajos.leer(tid)
        self.assertNotEqual(trabajo["meta"].get("salida"), "salida",
                            "el reinicio sin checkpoint no registra una salida nueva")
        nueva = os.path.join(el._carpeta_trabajo(tid), trabajo["meta"]["salida"])
        self.assertTrue(os.path.isdir(nueva), "el reinicio apunta a una salida inexistente")
        config = el.util.leer_json(el._ruta_config(tid))
        self.assertEqual(config["checkpoint"]["output_path"], nueva)
        self.assertEqual(trabajo["estado"], "completado")
        self.assertTrue(trabajo["checkpoint_publicado"].startswith("loras/"))

    def test_cancelar_un_pausado_lo_deja_cancelado_y_limpia_el_pid(self):
        self.paquete(muestras=6)
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 10,
                                "epochs": 2, "save_frequency": 4})
        tid = salida["trabajo_id"]
        self._config_con_retardo(tid, 0.3)
        hilo = threading.Thread(target=el.ejecutar_trabajo, args=(tid,), daemon=True)
        hilo.start()
        self._esperar_checkpoint(tid, 4)
        el.pausar(tid)
        hilo.join(timeout=40)
        self.assertFalse(hilo.is_alive(), "el worker de la pausa no terminó")
        self.assertEqual(trabajos.leer(tid)["estado"], "pausado")
        salida = el.cancelar(tid)
        self.assertIsNone(salida.get("error"), salida)
        self.assertEqual(salida["estado"], "cancelado")
        trabajo = trabajos.leer(tid)
        self.assertEqual(trabajo["estado"], "cancelado")
        self.assertIsNone(trabajo.get("pid"), "la cancelación no limpia el PID")
        self.assertNotIn("pid_entrenador", trabajo.get("meta") or {},
                         "la cancelación no limpia el PID del entrenador de la meta")
        self.assertFalse(trabajo["checkpoint_reprise"])


class CheckpointOficialTests(_Base):
    def test_fixture_vendorizado_conserva_aviso_y_licencia_mit(self):
        aviso = (WHEEL_VENDOR / "README.md").read_text(encoding="utf-8")
        licencia = (WHEEL_VENDOR / "LICENSE").read_text(encoding="utf-8")
        self.assertIn("Filip Strand", aviso)
        self.assertIn("commit exacto", aviso)
        self.assertIn("MIT License", licencia)
        self.assertIn("Copyright (c) 2026 Filip Strand", licencia)
        self.assertIn("THE SOFTWARE IS PROVIDED \"AS IS\"", licencia)

    def test_el_checkpoint_del_fixture_es_reanudable_por_el_resolver_oficial(self):
        """Regresión: el ZIP del fixture fallaba con KeyError: 'files' en
        TrainingSpec.resolve del wheel oficial. Con el formato oficial del checkpoint, los resolvers
        reales del wheel vendorado lo leen."""
        tid = self._entrenar(steps=2, save_frequency=1)
        checkpoints = el._checkpoints(el._ruta_salida(tid))
        self.assertTrue(checkpoints, "el fixture no dejó un checkpoint válido")
        codigo = (
            "import json, sys\n"
            f"sys.path.insert(0, {str(WHEEL_VENDOR)!r})\n"
            "from mflux.models.common.training.state.training_spec import TrainingSpec\n"
            f"spec = TrainingSpec.resolve(None, {checkpoints[0]!r}, create_output_dir=False)\n"
            "print(json.dumps({'steps': spec.steps, 'checkpoint_path': spec.checkpoint_path}))\n"
        )
        r = subprocess.run([sys.executable, "-B", "-c", codigo], cwd=self.dir,
                           capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        datos = json.loads(r.stdout.strip().splitlines()[-1])
        self.assertEqual(datos["checkpoint_path"], checkpoints[0])

    def test_un_checkpoint_a_medias_no_es_punto_de_reprise(self):
        datos = os.path.join(self.dir, "datos")
        os.makedirs(datos)
        for i in range(4):
            with open(os.path.join(datos, f"muestra-{i + 1}.png"), "wb") as f:
                f.write(_png())
        config = {
            "checkpoint": {"output_path": os.path.join(self.dir, "salida"), "save_frequency": 4},
            "training_loop": {"num_epochs": 1, "batch_size": 1},
            "data": datos,
            "model": "krea2-raw",
            "lora_layers": {"targets": [{"module_path": "blocks.{block}.attn.wq",
                                         "blocks": {"start": 0, "end": 1}, "rank": 16}]},
            "simular_retardo_s": 0,
        }
        cfg_path = os.path.join(self.dir, "config.json")
        with open(cfg_path, "w", encoding="utf-8") as f:
            json.dump(config, f)
        r = subprocess.run([self.entrenador, "--config", cfg_path], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        dir_ck = os.path.join(config["checkpoint"]["output_path"], "checkpoints")
        # Un checkpoint a medias (no es un ZIP válido) no puede ser punto de reprise.
        with open(os.path.join(dir_ck, "0000008_checkpoint.zip"), "wb") as f:
            f.write(b"PK\x03\x04datos-a-medias")
        self.assertTrue(el._checkpoints(config["checkpoint"]["output_path"]))
        self.assertNotIn(os.path.join(dir_ck, "0000008_checkpoint.zip"),
                         el._checkpoints(config["checkpoint"]["output_path"]))


class DescargaYRuntimeTests(_Base):
    def test_version_mflux_acota_la_serie_probada(self):
        receta = el.RECETA_KREA2_RAW
        with mock.patch.object(el, "_binario_entrenador", lambda: self.entrenador), \
             mock.patch.object(el, "_version_mflux", lambda: "0.24.3"), \
             mock.patch.object(instalar_motor, "propuesta") as propuesta:
            self.assertIsNone(el._aprovisionar_runtime(receta))
            propuesta.assert_not_called()

        with mock.patch.object(el, "_binario_entrenador", lambda: self.entrenador), \
             mock.patch.object(el, "_version_mflux", lambda: "0.25.0"), \
             mock.patch.object(instalar_motor, "propuesta") as propuesta:
            with self.assertRaisesRegex(
                el.ErrorEntrenamiento,
                r"mflux requiere una versión >= 0\.24\.0 y < 0\.25\.0; la versión 0\.25\.0",
            ):
                el._aprovisionar_runtime(receta)
            propuesta.assert_not_called()

    def test_propuesta_mflux_fuera_de_serie_se_rechaza_antes_de_instalar(self):
        propuesta = {"estado": "preparado", "motor": "mflux", "version": "0.25.0"}
        with mock.patch.object(el, "_binario_entrenador", lambda: None), \
             mock.patch.object(el, "_version_mflux", lambda: None), \
             mock.patch.object(instalar_motor, "propuesta", return_value=propuesta), \
             mock.patch.object(instalar_motor, "iniciar") as iniciar:
            with self.assertRaisesRegex(el.ErrorEntrenamiento, "0.25.0.*no es compatible"):
                el._aprovisionar_runtime(el.RECETA_KREA2_RAW)
            iniciar.assert_not_called()

    def test_una_cache_vacia_no_cuenta_como_descargada(self):
        """Regresión: un directorio de caché vacío NO es una copia completa; el
        entrenamiento no se lanza en modo offline y se reserva la descarga con el descargador de Brida."""
        repo_dir = os.path.join(rutas.HF_HUB, "models--" + BASE_REPO.replace("/", "--"))
        shutil.rmtree(repo_dir, ignore_errors=True)
        os.makedirs(repo_dir, exist_ok=True)   # vacío: la reproducción
        self.assertFalse(el._base_en_cache(el.RECETA_KREA2_RAW))
        env = el._entorno_entrenador("t1", el.RECETA_KREA2_RAW)
        self.assertEqual(env["HF_HUB_OFFLINE"], "0")
        self.assertEqual(env["HF_TOKEN"], "hf-token-de-prueba")

    def test_con_la_base_incompleta_el_worker_descarga_antes_de_entrenar(self):
        self.paquete()
        descargas = []
        info = {"repo": BASE_REPO, "sha": "a" * 40, "archivos": [
            {"ruta": "config.json", "tam": 2, "sha256": None},
            {"ruta": "transformer.safetensors", "tam": 2, "sha256": None},
        ]}
        shutil.rmtree(os.path.join(rutas.HF_HUB, "models--" + BASE_REPO.replace("/", "--")),
                      ignore_errors=True)

        def _descargar(repo, sha, patrones, **kw):
            descargas.append(((repo, sha, patrones), kw))
            destino = os.path.join(rutas.HF_HUB, "models--" + repo.replace("/", "--"), "snapshots", sha)
            os.makedirs(destino, exist_ok=True)
            for archivo in kw["archivos"]:
                ruta = os.path.join(destino, *archivo["ruta"].split("/"))
                os.makedirs(os.path.dirname(ruta), exist_ok=True)
                with open(ruta, "wb") as f:
                    f.write(b"{}" if archivo["ruta"] == "config.json" else b"\x00\x00")
            return destino

        with mock.patch.object(hf, "info_modelo", lambda repo, token=None: info), \
             mock.patch.object(hf, "descargar", _descargar):
            tid = self._entrenar(steps=2, save_frequency=1)
        self.assertEqual(len(descargas), 1)
        (repo, sha, patrones), kw = descargas[0]
        self.assertEqual(repo, BASE_REPO)
        self.assertEqual(sha, "a" * 40)
        self.assertEqual(kw["cache_dir"], rutas.HF_HUB)
        self.assertEqual(kw["token"], "hf-token-de-prueba")
        self.assertEqual([archivo["ruta"] for archivo in kw["archivos"]],
                         ["config.json", "transformer.safetensors"])
        self.assertTrue(callable(kw["al_progreso"]))
        self.assertEqual(trabajos.leer(tid)["estado"], "completado")

    def test_si_la_descarga_falla_el_trabajo_falla_con_su_motivo(self):
        self.paquete()
        shutil.rmtree(os.path.join(rutas.HF_HUB, "models--" + BASE_REPO.replace("/", "--")),
                      ignore_errors=True)
        os.unlink(rutas.estado(el.RUTA_MANIFIESTO_BASE))
        with mock.patch.object(hf, "info_modelo",
                               side_effect=hf.AccesoDenegado("el repositorio es restringido y falta aceptar la licencia")):
            with mock.patch.object(el, "_lanzar_worker", lambda t: el.ejecutar_trabajo(t)):
                salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        trabajo = trabajos.leer(salida["trabajo_id"])
        self.assertEqual(trabajo["estado"], "fallido")
        self.assertIn("restringido", trabajo.get("motivo") or "")

    def test_oserror_al_descargar_cierra_el_trabajo_y_libera_la_cola(self):
        self.paquete()
        shutil.rmtree(os.path.join(rutas.HF_HUB, "models--" + BASE_REPO.replace("/", "--")),
                      ignore_errors=True)
        with mock.patch.object(hf, "descargar", side_effect=OSError("/tmp/disco-prueba lleno")), \
             mock.patch.object(el, "_lanzar_worker", lambda t: el.ejecutar_trabajo(t)):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        trabajo = trabajos.leer(salida["trabajo_id"])
        self.assertEqual(trabajo["estado"], "fallido")
        self.assertIn("No se pudo completar la descarga", trabajo.get("motivo") or "")
        self.assertNotIn("/tmp/disco-prueba", trabajo.get("motivo") or "")
        self.assertIsNone(trabajo.get("pid"))
        self.assertNotIn("pid_entrenador", trabajo.get("meta") or {})
        self.assertIsNone(trabajo.get("peticion"))
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            siguiente = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        self.assertIsNone(siguiente.get("error"))

    def test_error_inesperado_al_asegurar_base_cierra_el_trabajo_y_libera_la_cola(self):
        """La frontera del worker también debe cerrar el trabajo ante errores imprevistos del aprovisionador."""
        self.paquete()
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        tid = salida["trabajo_id"]
        with mock.patch.object(el, "_asegurar_base", side_effect=OSError("fallo inesperado de almacenamiento")):
            trabajo = el.ejecutar_trabajo(tid)
        self.assertEqual(trabajo["estado"], "fallido")
        self.assertIn("No se pudo completar la descarga", trabajo.get("motivo") or "")
        self.assertNotIn("fallo inesperado de almacenamiento", trabajo.get("motivo") or "")
        self.assertIsNone(trabajo.get("pid"))
        self.assertIsNone(trabajo.get("peticion"))
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            siguiente = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        self.assertIsNone(siguiente.get("error"), siguiente)

    def test_la_version_se_le_con_el_interprete_del_runtime(self):
        venv = os.path.join(self.dir, "venv", "bin")
        os.makedirs(venv)
        python = os.path.join(venv, "python")
        with open(python, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\necho 0.24.0\n")
        os.chmod(python, 0o755)
        bin_mflux = os.path.join(venv, "mflux-generate")
        with open(bin_mflux, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(bin_mflux, 0o755)
        with mock.patch.object(el, "_version_mflux", _VERSION_MFLUX_REAL), \
             parches_motores.parchear(el.motores, "binario", lambda ident: bin_mflux):
            self.assertEqual(el._version_mflux(), "0.24.0")
        # Sin intérprete, la versión no se escanea a ciegas: None.
        with mock.patch.object(el, "_version_mflux", _VERSION_MFLUX_REAL), \
             parches_motores.parchear(el.motores, "binario", lambda ident: "/nonexistent/mflux-generate"):
            self.assertIsNone(el._version_mflux())

    def test_firmador_ausente_o_rechazado_termina_con_motivo(self):
        """El helper compartido de firma (operador) informa su motivo: nunca se pide instalar nada a mano."""
        self.paquete()
        prop = {"estado": "preparado", "motor": "mflux", "version": "0.24.0",
                "sha256_esperado": "b" * 64}
        with mock.patch.object(el, "_binario_entrenador", lambda: None), \
             mock.patch.object(el, "_version_mflux", lambda: None), \
             mock.patch.object(instalar_motor, "propuesta", lambda ident, version=None: prop), \
             mock.patch.object(instalar_motor, "huella", lambda datos: "sha256:" + "c" * 64), \
             mock.patch.object(instalar_motor, "iniciar", lambda datos, **kw: {"estado": "instalado"}), \
             mock.patch.object(el, "_lanzar_worker", lambda t: el.ejecutar_trabajo(t)):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        trabajo = trabajos.leer(salida["trabajo_id"])
        self.assertEqual(trabajo["estado"], "fallido", salida)
        self.assertIn("el firmador de operador no está disponible en este Mac", trabajo.get("motivo") or "")

    def test_lanzar_aprovisiona_el_runtime_solo_sin_pedir_instalacion_a_mano(self):
        self.paquete()
        estado = {"train": None}

        def _instalar(datos, **kw):
            estado["train"] = self.entrenador
            return {"estado": "instalado"}

        def _bin_train():
            return estado["train"]

        prop = {"estado": "preparado", "motor": "mflux", "version": "0.24.0",
                "sha256_esperado": "b" * 64}
        with mock.patch.object(el, "_binario_entrenador", _bin_train), \
             mock.patch.object(el, "_version_mflux", lambda: "0.24.0" if estado["train"] else None), \
             mock.patch.object(instalar_motor, "propuesta", lambda ident, version=None: prop), \
             mock.patch.object(instalar_motor, "huella", lambda datos: "sha256:" + "c" * 64), \
             mock.patch.object(instalar_motor, "iniciar", _instalar), \
             mock.patch.object(el, "_firma_operador", lambda accion, huella: {"firmante": "operador"}), \
             mock.patch.object(el, "_lanzar_worker", lambda t: el.ejecutar_trabajo(t)):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2,
                                "epochs": 1, "save_frequency": 1})
        self.assertIsNone(salida.get("error"), salida)
        self.assertEqual(trabajos.leer(salida["trabajo_id"])["estado"], "completado")

    def test_catalogo_real_aprovisiona_mflux_sin_version_fijada_y_admite_superior(self):
        instalado = {"binario": None, "version": None, "propuesta": None}
        sha = el.RECETA_KREA2_RAW["entrenador"]["rueda_sha256"]
        archivo = {"filename": "mflux-0.24.0-py3-none-any.whl", "packagetype": "bdist_wheel",
                   "size": 1735010, "digests": {"sha256": sha},
                   "url": "https://files.pythonhosted.org/packages/91/5e/mflux-0.24.0-py3-none-any.whl"}
        respuesta = {"info": {"version": "0.24.0"}, "releases": {"0.24.0": [archivo]}}

        def _instalar(datos, **kw):
            instalado["propuesta"] = datos
            instalado["binario"] = self.entrenador
            instalado["version"] = "0.24.3"
            return {"estado": "instalado"}

        def _firma(_accion, huella):
            return {"huella": huella}

        def _pypi(url):
            if url != "https://pypi.org/pypi/mflux/json":
                raise AssertionError(f"consulta PyPI inesperada: {url}")
            return respuesta

        with parches_motores.parchear(el.motores, "binario", lambda _ident: instalado["binario"]), \
             mock.patch.object(el, "_binario_entrenador", lambda: instalado["binario"]), \
             mock.patch.object(el, "_version_mflux", lambda: instalado["version"]), \
             parches_motores.parchear(el.motores, "_get_json", side_effect=_pypi) as consulta_pypi, \
             mock.patch.object(instalar_motor, "iniciar", _instalar), \
             mock.patch.object(el, "_firma_operador", _firma):
            el._aprovisionar_runtime(el.RECETA_KREA2_RAW)

        consulta_pypi.assert_called_once_with("https://pypi.org/pypi/mflux/json")
        self.assertIsNotNone(instalado["propuesta"])
        self.assertEqual(instalado["propuesta"]["estado"], "preparado")
        self.assertEqual(instalado["propuesta"]["version"], "0.24.0")
        self.assertEqual(instalado["version"], "0.24.3")

    def test_version_inferior_a_la_minima_cierra_el_trabajo_con_motivo(self):
        instalado = {"binario": None, "version": None}
        sha = el.RECETA_KREA2_RAW["entrenador"]["rueda_sha256"]
        archivo = {"filename": "mflux-0.24.0-py3-none-any.whl", "packagetype": "bdist_wheel",
                   "size": 1735010, "digests": {"sha256": sha},
                   "url": "https://files.pythonhosted.org/packages/91/5e/mflux-0.24.0-py3-none-any.whl"}
        respuesta = {"info": {"version": "0.24.0"}, "releases": {"0.24.0": [archivo]}}

        def _pypi(url):
            if url != "https://pypi.org/pypi/mflux/json":
                raise AssertionError(f"consulta PyPI inesperada: {url}")
            return respuesta

        def _instalar(_datos, **kw):
            instalado["binario"] = self.entrenador
            instalado["version"] = "0.23.9"
            return {"estado": "instalado"}

        with parches_motores.parchear(el.motores, "binario", lambda _ident: instalado["binario"]), \
             mock.patch.object(el, "_binario_entrenador", lambda: instalado["binario"]), \
             mock.patch.object(el, "_version_mflux", lambda: instalado["version"]), \
             parches_motores.parchear(el.motores, "_get_json", side_effect=_pypi) as consulta_pypi, \
             mock.patch.object(instalar_motor, "iniciar", _instalar), \
             mock.patch.object(el, "_firma_operador", lambda _accion, huella: {"huella": huella}), \
             mock.patch.object(el, "_lanzar_worker", lambda tid: el.ejecutar_trabajo(tid)):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})

        consulta_pypi.assert_called_once_with("https://pypi.org/pypi/mflux/json")
        trabajo = trabajos.leer(salida["trabajo_id"])
        self.assertEqual(trabajo["estado"], "fallido")
        self.assertIn(">= 0.24.0 y < 0.25.0", trabajo.get("motivo") or "")
        self.assertIsNone(trabajo.get("pid"))

    def test_si_el_runtime_no_se_puede_aprovisionar_el_trabajo_falla_con_motivo(self):
        self.paquete()
        with mock.patch.object(el, "_binario_entrenador", lambda: None), \
             mock.patch.object(el, "_version_mflux", lambda: None), \
             mock.patch.object(instalar_motor, "propuesta",
                               lambda ident, version=None: {"estado": "error",
                                                             "error": {"codigo": "bloqueo",
                                                                      "mensaje": "el motor está vetado"}}):
            with mock.patch.object(el, "_lanzar_worker", lambda t: el.ejecutar_trabajo(t)):
                salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        trabajo = trabajos.leer(salida["trabajo_id"])
        self.assertEqual(trabajo["estado"], "fallido")
        self.assertIn("vetado", trabajo.get("motivo") or "")


class CancelacionTests(_Base):
    def test_cancelar_conserva_dataset_y_checkpoint(self):
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 20,
                                "epochs": 3, "save_frequency": 2})
        tid = salida["trabajo_id"]
        self._config_con_retardo(tid, 0.4)
        self.assertTrue(os.path.isdir(os.path.join(self.origen, ds.CARPETA_MUESTRAS)))
        hilo = threading.Thread(target=el.ejecutar_trabajo, args=(tid,), daemon=True)
        hilo.start()
        self._esperar_checkpoint(tid, 2)
        el.cancelar(tid)
        hilo.join(timeout=40)
        self.assertFalse(hilo.is_alive(), "el worker de la cancelación no terminó")
        trabajo = trabajos.leer(tid)
        self.assertEqual(trabajo["estado"], "cancelado")
        self.assertTrue(os.path.isdir(os.path.join(self.origen, ds.CARPETA_MUESTRAS)))

    def test_cancelar_un_terminal_falla_claro(self):
        tid = self._entrenar(steps=2, save_frequency=1)
        salida = el.cancelar(tid)
        self.assertEqual(salida["error"]["codigo"], "trabajo")


class EspacioYEntornoTests(_Base):
    def test_con_la_base_en_caché_no_se_pide_descarga_ni_token(self):
        env = el._entorno_entrenador("t1", el.RECETA_KREA2_RAW)
        self.assertEqual(env["HF_HUB_OFFLINE"], "1")
        self.assertNotIn("HF_TOKEN", env)

    def test_sin_la_base_en_caché_se_pide_token_del_llavero(self):
        with mock.patch.object(el, "_instantánea_local", lambda r, manifiesto=None: None):
            env = el._entorno_entrenador("t1", el.RECETA_KREA2_RAW)
        self.assertEqual(env["HF_HUB_OFFLINE"], "0")
        self.assertEqual(env["HF_TOKEN"], "hf-token-de-prueba")

    def test_las_variables_mflux_apuntan_a_las_raices_del_caso_sin_caches_bajo_home(self):
        with mock.patch.object(el, "_instantánea_local", lambda r, manifiesto=None: None):
            env = el._entorno_entrenador("t1", el.RECETA_KREA2_RAW)
        base = os.path.join(rutas.GENERACIONES, ".mflux")
        self.assertTrue(env["MFLUX_CACHE_DIR"].startswith(base))
        self.assertEqual(env["HF_HOME"], os.path.dirname(rutas.HF_HUB))
        self.assertNotIn(os.path.expanduser("~"), env["MFLUX_CACHE_DIR"])
        self.assertNotIn(os.path.expanduser("~"), env["HF_HOME"])

    def test_el_espacio_cuenta_la_descarga_de_la_base_cuando_falta(self):
        with mock.patch.object(el, "_base_en_cache", lambda r: False):
            requeridos = el._bytes_requeridos(el.RECETA_KREA2_RAW)
        self.assertGreater(requeridos, 30 * 1024 ** 3)

    def test_oserror_al_comprobar_espacio_no_expone_la_ruta(self):
        with mock.patch.object(el.espacio, "comprobar", side_effect=OSError("/ruta/privada/volumen")):
            resultado = el.espacio_estado(el.RECETA_KREA2_RAW)
        self.assertFalse(resultado["suficiente"])
        self.assertEqual(resultado["motivo"], "No se pudo comprobar el espacio disponible.")
        self.assertNotIn("/ruta/privada", resultado["motivo"])


class AdaptadorTests(_Base):
    def test_las_claves_del_comfyui_se_convierte_una_sola_vez(self):
        cabecera = {"transformer.blocks.0.attn.wq.lora_A.weight":
                    {"dtype": "F32", "shape": [16, 16], "data_offsets": [0, 1024]}}
        nueva = el.convertir_claves(cabecera)
        self.assertIn("diffusion_model.blocks.0.attn.wq.lora_A.weight", nueva)
        self.assertEqual(len(el.convertir_claves(nueva)), len(nueva))   # idempotente

    def test_un_pickle_no_se_publica(self):
        # Un .safetensors falso (pickle) se rechaza al extraer.
        import zipfile
        with tempfile.NamedTemporaryFile(suffix=".zip", delete=False) as tf:
            with zipfile.ZipFile(tf, "w") as z:
                z.writestr("0000001_adapter.safetensors", b"\x80\x04pickle-falso")
            ruta = tf.name
        self.addCleanup(os.unlink, ruta)
        with self.assertRaises(el.ErrorEntrenamiento) as ctx:
            el.extraer_adapter(ruta)
        self.assertEqual(ctx.exception.codigo, "adaptador")


class CierreCriticaR2Tests(_Base):
    """Regresiones de los bloqueantes: cancelar no mata procesos ajenos, un fallo al lanzar o publicar
    no deja la cola bloqueada, cancelar durante la descarga se respeta y un snapshot parcial no se
    toma como base completa."""

    def test_cancelar_no_mata_un_pid_ajeno(self):
        """Cancelar solo señala el proceso que se registró. Un PID que apunta a un proceso ajeno
        (sin la marca de inicio) NO se termina."""
        ajeno = subprocess.Popen(["sleep", "30"], start_new_session=True)
        def cerrar_ajeno():
            if ajeno.poll() is None:
                ajeno.kill()
            ajeno.wait()
        self.addCleanup(cerrar_ajeno)
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        tid = salida["trabajo_id"]
        trabajos.actualizar(tid, estado="en_curso",
                            meta={**(trabajos.leer(tid)["meta"] or {}), "pid_entrenador": ajeno.pid,
                                  "inicio_entrenador": 1})
        with mock.patch("os.killpg") as killpg:
            resultado = el.cancelar(tid)
        self.assertIsNone(resultado.get("error"), resultado)
        killpg.assert_not_called()
        self.assertIsNone(ajeno.poll(), "cancelar terminó un proceso ajeno: mató un PID reciclado")
        ajeno.kill()
        ajeno.wait()
        self.assertEqual(trabajos.leer(tid)["estado"], "cancelando")

    def test_systemexit_en_descarga_cierra_el_registro_y_se_relanza(self):
        repo_dir = os.path.join(rutas.HF_HUB, "models--" + BASE_REPO.replace("/", "--"))
        shutil.rmtree(repo_dir, ignore_errors=True)
        manifiesto = rutas.estado(el.RUTA_MANIFIESTO_BASE)
        if os.path.exists(manifiesto):
            os.unlink(manifiesto)
        info = {"repo": BASE_REPO, "sha": "b" * 40, "archivos": [
            {"ruta": "config.json", "tam": 2, "sha256": None},
            {"ruta": "transformer.safetensors", "tam": 2, "sha256": None},
        ]}
        ids = []

        def _ejecutar(tid):
            ids.append(tid)
            return el.ejecutar_trabajo(tid)

        with mock.patch.object(hf, "info_modelo", return_value=info), \
             mock.patch.object(hf, "descargar", side_effect=SystemExit(9)), \
             mock.patch.object(el, "_lanzar_worker", _ejecutar):
            with self.assertRaises(SystemExit) as salida:
                el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})

        self.assertEqual(salida.exception.code, 9)
        self.assertEqual(len(ids), 1)
        trabajo = trabajos.leer(ids[0])
        self.assertEqual(trabajo["estado"], "fallido")
        self.assertIsNone(trabajo.get("pid"))
        self.assertEqual(trabajo.get("motivo"),
                         "El entrenamiento se interrumpió antes de terminar; puedes lanzarlo de nuevo.")

    def test_worker_muerto_en_descarga_bloquea_la_cola(self):
        """Un PID reciclado o ya muerto no puede dejar la cola en «descargando»."""
        trabajo = trabajos.registrar(el.TIPO_TRABAJO, {"receta": "krea2-raw-lora"})
        trabajos.actualizar(trabajo["id"], estado="descargando", pid=9_999_999, inicio=1)

        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})

        interrumpido = trabajos.leer(trabajo["id"])
        self.assertEqual(interrumpido["estado"], "fallido")
        self.assertEqual(interrumpido.get("motivo"),
                         "El entrenamiento se interrumpió antes de terminar; puedes lanzarlo de nuevo.")
        self.assertIsNone(salida.get("error"), salida)

    def test_cancelar_worker_muerto_cierra_como_fallido(self):
        trabajo = trabajos.registrar(el.TIPO_TRABAJO, {"receta": "krea2-raw-lora"})
        trabajos.actualizar(trabajo["id"], estado="descargando", pid=9_999_999, inicio=1)

        salida = el.cancelar(trabajo["id"])

        actual = trabajos.leer(trabajo["id"])
        self.assertEqual(actual["estado"], "fallido")
        self.assertEqual(actual.get("motivo"),
                         "El entrenamiento se interrumpió antes de terminar; puedes lanzarlo de nuevo.")
        self.assertEqual(salida.get("estado"), "fallido")

    def test_worker_registra_pid_y_marca_de_inicio(self):
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        tid = salida["trabajo_id"]

        def observar_worker(_receta):
            trabajo = trabajos.leer(tid)
            self.assertEqual(trabajo["pid"], os.getpid())
            self.assertEqual(trabajo["inicio"], el.procesos.inicio(os.getpid()))

        with mock.patch.object(el, "_aprovisionar_runtime", side_effect=observar_worker), \
             mock.patch.object(el, "_asegurar_base",
                               side_effect=el.ErrorEntrenamiento("descarga", "fin controlado")):
            trabajo = el.ejecutar_trabajo(tid)

        self.assertEqual(trabajo["estado"], "fallido")
        self.assertIsNone(trabajo.get("pid"))
        self.assertIsNone(trabajo.get("inicio"))

    def test_error_tras_el_bucle_no_deja_en_curso(self):
        """Un error al recoger checkpoints tras el bucle cierra el trabajo y libera la cola."""
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        tid = salida["trabajo_id"]

        class ProcesoFinalizado:
            pid = 987654321
            returncode = 0

            def poll(self):
                return 0

        with mock.patch.object(el.subprocess, "Popen", return_value=ProcesoFinalizado()), \
             mock.patch.object(el, "_checkpoints", side_effect=OSError("/ruta/privada/checkpoints")):
            trabajo = el.ejecutar_trabajo(tid)

        self.assertEqual(trabajo["estado"], "fallido")
        self.assertEqual(trabajo.get("motivo"),
                         "El entrenador terminó con un error. Consulta el registro técnico para más detalle.")
        self.assertNotIn("/ruta/privada", trabajo.get("motivo", ""))
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            siguiente = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        self.assertIsNone(siguiente.get("error"), siguiente)

    def test_pausar_antes_de_returncode_cero_no_publica(self):
        """Una señal de pausa pedida justo al salir con 0 conserva el estado pausado."""
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        tid = salida["trabajo_id"]

        class ProcesoFinalizado:
            pid = 987654321
            returncode = 0

            def poll(self):
                return 0

        def _popen(*_args, **_kw):
            trabajos.actualizar(tid, peticion="pausar")
            return ProcesoFinalizado()

        with mock.patch.object(el.subprocess, "Popen", side_effect=_popen), \
             mock.patch.object(el, "publicar", return_value={"id": "loras/no-publicar", "iteraciones": 1}) as publicar, \
             mock.patch.object(el, "_guardar_medicion"):
            trabajo = el.ejecutar_trabajo(tid)

        self.assertEqual(trabajo["estado"], "pausado")
        self.assertIsNone(trabajo.get("checkpoint_publicado"))
        publicar.assert_not_called()

    def test_oserror_al_publicar_motivo_sanitizado(self):
        """Un OSError inesperado al publicar pasa por el traductor y oculta rutas."""
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        tid = salida["trabajo_id"]

        class ProcesoFinalizado:
            pid = 987654321
            returncode = 0

            def poll(self):
                return 0

        with mock.patch.object(el.subprocess, "Popen", return_value=ProcesoFinalizado()), \
             mock.patch.object(el, "_checkpoints", return_value=[]), \
             mock.patch.object(el, "publicar", side_effect=OSError("/ruta/privada/adaptador")):
            trabajo = el.ejecutar_trabajo(tid)

        self.assertEqual(trabajo["estado"], "fallido")
        self.assertEqual(trabajo.get("motivo"), "No se pudo publicar el adaptador de entrenamiento.")
        self.assertNotIn("/ruta/privada", trabajo.get("motivo", ""))

    def test_fallo_al_lanzar_no_bloquea_la_cola(self):
        """Un OSError al lanzar cierra el trabajo como «fallido» con motivo; la cola sigue y un
        segundo lanzamiento no queda bloqueado por un «en_curso» fantasma."""
        with mock.patch.object(el, "_lanzar_worker",
                               side_effect=OSError("no se pudo crear el proceso")):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        self.assertIsNotNone(salida.get("error"), salida)
        fallidos = [t for t in trabajos.listar() if t.get("tipo") == el.TIPO_TRABAJO
                    and t.get("estado") == "fallido"]
        self.assertTrue(fallidos)
        self.assertIn("No se pudo preparar o iniciar", fallidos[0].get("motivo") or "")
        self.assertNotIn("OSError", fallidos[0].get("motivo") or "")
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida2 = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        self.assertIsNone(salida2.get("error"), salida2)

    def test_cancelar_justo_antes_de_un_entrenador_que_ya_termino_no_publica(self):
        """La petición se comprueba después del bucle incluso si Popen ya devuelve código 0."""
        with mock.patch.object(el, "_lanzar_worker", _worker_falso):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        tid = salida["trabajo_id"]

        class ProcesoFinalizado:
            pid = 987654321
            returncode = 0

            def poll(self):
                return 0

        def _popen(*_args, **_kw):
            trabajos.actualizar(tid, peticion="cancelar")
            return ProcesoFinalizado()

        with mock.patch.object(el.subprocess, "Popen", side_effect=_popen), \
             mock.patch.object(el, "publicar", return_value={"id": "loras/no-publicar", "iteraciones": 1}) as publicar, \
             mock.patch.object(el, "_guardar_medicion"):
            trabajo = el.ejecutar_trabajo(tid)
        self.assertEqual(trabajo["estado"], "cancelado")
        self.assertIsNone(trabajo.get("checkpoint_publicado"))
        publicar.assert_not_called()

    def test_cancelar_durante_descarga_no_publica_completado(self):
        """Una cancelación pedida durante la descarga se respeta: el trabajo termina «cancelado» y
        nunca se publica como «completado» aunque el entrenador saliera a tiempo."""
        repo_dir = os.path.join(rutas.HF_HUB, "models--" + BASE_REPO.replace("/", "--"))
        shutil.rmtree(repo_dir, ignore_errors=True)

        def _descargar(*a, **k):
            for t in trabajos.listar():
                if t.get("tipo") == el.TIPO_TRABAJO and t.get("estado") in ("en_curso", "descargando"):
                    el.cancelar(t["id"])
            if k["al_progreso"](0, k["total"]):
                raise hf.Cancelado("descarga cancelada")
            return "/snap"

        with mock.patch.object(hf, "descargar", _descargar), \
             mock.patch.object(el, "_lanzar_worker", lambda t: el.ejecutar_trabajo(t)):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2})
        self.assertIsNone(salida.get("error"), salida)
        trabajo = trabajos.leer(salida["trabajo_id"])
        self.assertEqual(trabajo["estado"], "cancelado")
        self.assertIsNone(trabajo.get("checkpoint_publicado"))

    def test_cancelar_hf_descargar_termina_el_grupo_y_sus_hijos(self):
        """hf.descargar crea un grupo propio; cancelar lo detiene también si el hijo sigue vivo."""
        import signal

        cache = os.path.join(self.dir, "hf-cache")
        os.makedirs(cache)
        pid_hijo = os.path.join(self.dir, "hijo.pid")
        script = os.path.join(self.dir, "descargador_fixture.py")
        with open(script, "w", encoding="utf-8") as f:
            f.write(
                "import json, subprocess, time\n"
                "hijo = subprocess.Popen(['/bin/sleep', '30'])\n"
                f"open({pid_hijo!r}, 'w', encoding='utf-8').write(str(hijo.pid))\n"
                "time.sleep(30)\n"
                f"print(json.dumps({{'ok': True, 'ruta': {cache!r}}}), flush=True)\n"
            )

        procesos_descarga = []
        popen_real = subprocess.Popen

        def _popen(_args, **kw):
            self.assertTrue(kw.get("start_new_session"), "el descargador debe tener su propio grupo")
            proc = popen_real([sys.executable, script], **kw)
            procesos_descarga.append(proc)
            return proc

        inicio = time.monotonic()
        try:
            with mock.patch.object(hf.rutas, "exigir_nvme", lambda: None), \
                 mock.patch.object(hf, "_bajo_nvme", lambda _ruta: True), \
                 mock.patch.object(hf, "_python_hf", lambda: sys.executable), \
                 mock.patch.object(hf, "INTERVALO_PROGRESO", 0.1), \
                 mock.patch.object(hf.subprocess, "Popen", side_effect=_popen):
                with self.assertRaises(hf.Cancelado):
                    hf.descargar(BASE_REPO, "a" * 40, ["weights.bin"], cache_dir=cache,
                                 archivos=[{"ruta": "weights.bin", "tam": 1, "sha256": None}],
                                 al_progreso=lambda _hechos, _total: os.path.isfile(pid_hijo))
            self.assertLess(time.monotonic() - inicio, 20,
                            "cancelar debe detener la descarga sin esperar el timeout largo de 30 s")
            self.assertTrue(procesos_descarga)
            pid = int(Path(pid_hijo).read_text(encoding="utf-8"))
            limite = time.monotonic() + 30
            while time.monotonic() < limite and pid_vivo(pid):
                time.sleep(0.05)
            self.assertFalse(pid_vivo(pid), "cancelar solo terminó al descargador padre; su hijo quedó vivo")
            self.assertIsNotNone(procesos_descarga[0].poll(), "no se recogió el proceso descargador")
        finally:
            for proc in procesos_descarga:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except (OSError, ProcessLookupError):
                    pass
                if proc.poll() is None:
                    proc.wait()
            if os.path.isfile(pid_hijo):
                try:
                    os.kill(int(Path(pid_hijo).read_text(encoding="utf-8")), signal.SIGKILL)
                except (OSError, ProcessLookupError, ValueError):
                    pass

    def test_snapshot_parcial_no_cuenta_como_descargada(self):
        """Faltas y tamaños incorrectos del manifiesto se rechazan aunque no exista .incomplete."""
        repo_dir = os.path.join(rutas.HF_HUB, "models--" + BASE_REPO.replace("/", "--"))
        shutil.rmtree(repo_dir, ignore_errors=True)
        manifiesto = {"repo": BASE_REPO, "sha": "b" * 40, "archivos": [
            {"ruta": "config.json", "tam": 2, "sha256": None},
            {"ruta": "transformer.safetensors", "tam": 2, "sha256": None},
        ]}
        el._guardar_manifiesto_base(el.RECETA_KREA2_RAW, manifiesto)
        snap = os.path.join(repo_dir, "snapshots", "b" * 40)
        os.makedirs(snap, exist_ok=True)
        with open(os.path.join(snap, "config.json"), "wb") as f:
            f.write(b"{}")
        self.assertFalse(el._base_en_cache(el.RECETA_KREA2_RAW))
        ruta_peso = os.path.join(snap, "transformer.safetensors")
        with open(ruta_peso, "wb") as f:
            f.write(b"\x00")
        self.assertFalse(el._base_en_cache(el.RECETA_KREA2_RAW), "un peso con tamaño incorrecto no vale")
        with open(ruta_peso, "wb") as f:
            f.write(b"\x00\x00")
        self.assertTrue(el._base_en_cache(el.RECETA_KREA2_RAW), "todos los archivos y tamaños coinciden")
        os.unlink(ruta_peso)
        env = el._entorno_entrenador("t1", el.RECETA_KREA2_RAW)
        self.assertEqual(env["HF_HUB_OFFLINE"], "0")
        self.assertGreater(el._bytes_requeridos(el.RECETA_KREA2_RAW), 30 * 1024 ** 3)
        descargas = []

        def _descargar(repo, sha, patrones, **kw):
            descargas.append((repo, sha, patrones, kw))
            destino = os.path.join(rutas.HF_HUB, "models--" + repo.replace("/", "--"), "snapshots", sha)
            for archivo in kw["archivos"]:
                ruta = os.path.join(destino, *archivo["ruta"].split("/"))
                os.makedirs(os.path.dirname(ruta), exist_ok=True)
                with open(ruta, "wb") as f:
                    f.write(b"{}" if archivo["ruta"] == "config.json" else b"\x00\x00")
            return destino

        with mock.patch.object(hf, "descargar", _descargar), \
             mock.patch.object(el, "_lanzar_worker", lambda t: el.ejecutar_trabajo(t)):
            salida = el.lanzar({"receta": "krea2-raw-lora", "carpeta": self.origen, "steps": 2,
                               "epochs": 1, "save_frequency": 1})
        self.assertIsNone(salida.get("error"), salida)
        tid = salida["trabajo_id"]
        self.assertEqual(len(descargas), 1)
        self.assertEqual(descargas[0][1], "b" * 40)
        self.assertTrue(callable(descargas[0][3]["al_progreso"]))
        self.assertEqual(trabajos.leer(tid)["estado"], "completado")


def hashlib_sha(ruta: str) -> str:
    import hashlib
    with open(ruta, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def pid_vivo(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    estado = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True,
                            text=True, timeout=2).stdout.strip()
    return bool(estado) and not estado.startswith("Z")


if __name__ == "__main__":
    unittest.main()
