"""Identificar e importar un modelo local por su hash. En un subproceso con GESTOR_PRUEBA y una carpeta de prueba dentro
de DiscoTrabajo (nunca datos reales). Civitai y Hugging Face son dobles."""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos import firmas, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
NVME = rutas.NVME
NVME_PRUEBAS = rutas.NVME_PRUEBAS


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_identificar", "-v"], cwd=LIB,
                           capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-b22-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


def gguf(claves: list[tuple[str, int, object]]) -> bytes:
    """Un GGUF mínimo (v3, sin tensores) con esas claves: tipo 8 = cadena, 4 = uint32."""
    cuerpo = b""
    for clave, tipo, valor in claves:
        k = clave.encode()
        cuerpo += struct.pack("<Q", len(k)) + k + struct.pack("<I", tipo)
        if tipo == 8:
            v = str(valor).encode()
            cuerpo += struct.pack("<Q", len(v)) + v
        else:
            cuerpo += struct.pack("<I", int(valor))
    return b"GGUF" + struct.pack("<IQQ", 3, 0, len(claves)) + cuerpo + b"\x00" * 64


def safetensors(claves: list[str]) -> bytes:
    cab = json.dumps({**{k: {"dtype": "F16", "shape": [1], "data_offsets": [0, 2]} for k in claves},
                      "__metadata__": {"format": "pt"}}).encode()
    return struct.pack("<Q", len(cab)) + cab + b"\x00\x00"


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestIdentificar(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import identificar, rutas, trabajos
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.i, self.rutas, self.tm = identificar, rutas, trabajos
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.nvme = tempfile.mkdtemp(prefix="b22-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.nvme, True)
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-b22-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        for d in (os.path.join(NVME_PRUEBAS, "locales"),):
            self.addCleanup(shutil.rmtree, d, True)

    def firmar(self, accion, huella):
        return _firma_clave.confirmacion(firmas, self.clave, accion, huella)

    def archivo(self, nombre, datos, carpeta=None):
        ruta = os.path.join(carpeta or self.nvme, nombre)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        open(ruta, "wb").write(datos)
        return ruta

    def test_rutas_permitidas(self):
        bueno = self.archivo("m.gguf", gguf([("general.architecture", 8, "llama")]))
        self.assertEqual(self.i.validar_ruta(bueno)[1], "archivo")
        for malo in ("relativa.gguf", "/etc/hosts", self.archivo("x.bin", b"pickle"), self.archivo("v.gguf", b"")):
            with self.assertRaises(self.i.ErrorEntrada, msg=malo):
                self.i.validar_ruta(malo)
        fuga = os.path.join(self.nvme, "fuga.gguf")
        os.symlink("/etc/hosts", fuga)
        with self.assertRaises(self.i.ErrorEntrada):
            self.i.validar_ruta(fuga)                                         # el enlace sale de la raíz
        mlx = os.path.join(self.nvme, "mlx")
        self.archivo("config.json", json.dumps({"model_type": "qwen3", "quantization": {"bits": 4}}).encode(), mlx)
        self.archivo("model.safetensors", safetensors(["model.layers.0.w"]), mlx)
        self.assertEqual(self.i.validar_ruta(mlx)[1], "carpeta_mlx")
        self.assertEqual(self.i.describir(mlx, "carpeta_mlx")["cuantizacion"], "4 bits")

    def test_cabeceras(self):
        g = self.archivo("q.gguf", gguf([("general.architecture", 8, "qwen3"), ("general.file_type", 4, 15),
                                         ("general.source.huggingface.repository", 8, "org/repo-GGUF"),
                                         ("qwen3.context_length", 4, 32768)]))
        d = self.i.describir(g, "archivo")
        self.assertEqual((d["formato"], d["arquitectura"], d["cuantizacion"], d["contexto"], d["pistas_repo"]),
                         ("gguf", "qwen3", "Q4_K_M", 32768, ["org/repo-GGUF"]))
        lora = self.archivo("l.safetensors", safetensors(["lora_unet_down.lora_down.weight"]))
        self.assertEqual(self.i.describir(lora, "archivo")["familia"], "lora")
        sdxl = self.archivo("s.safetensors", safetensors(["conditioner.embedders.1.model.ln_final.weight"]))
        self.assertEqual(self.i.describir(sdxl, "archivo")["familia"], "sdxl")

    def identificar(self, ruta, abrir, sha=None):
        datos = {"version_contrato": 1, "ruta": ruta, **({"sha256": sha} if sha else {})}
        sal = self.i.iniciar(datos, lanzar=lambda j: None)
        self.assertEqual(sal["estado"], "aceptado", sal.get("error"))
        fin = self.i.ejecutar_trabajo(sal["job_id"], abrir=abrir)
        return fin, self.i.estado(sal["job_id"])

    def hf_doble(self, sha, repo="org/repo-GGUF", archivo="q.gguf"):
        def abrir(url, token, servicio):
            if "civitai.com" in url:
                raise RuntimeError("404")
            if "/api/models?" in url:
                return [{"id": repo}]
            if url.endswith(f"/api/models/{repo}?blobs=true"):
                return {"id": repo, "sha": "a" * 40, "siblings": [{"rfilename": archivo, "lfs": {"sha256": sha}}]}
            raise RuntimeError("404")
        return abrir

    def test_identifica_por_hash_exacto_y_propone_la_cache_de_hf(self):
        datos = gguf([("general.architecture", 8, "qwen3"), ("general.source.huggingface.repository", 8, "org/repo-GGUF")])
        ruta = self.archivo("q.gguf", datos)
        sha = hashlib.sha256(datos).hexdigest()
        fin, est = self.identificar(ruta, self.hf_doble(sha))
        self.assertEqual(fin["estado"], "completado", est.get("error"))
        r = est["resultado"]
        self.assertEqual((r["sha256"], r["coincidencia"], r["referencia"]["repo"]), (sha, "exacta", "org/repo-GGUF"))
        self.assertEqual(r["plan"]["acciones"], ["enlazar", "mover"])           # está en DiscoTrabajo
        self.assertTrue(r["plan"]["destino"].endswith(f"/blobs/{sha}"))
        self.assertEqual(r["plan"]["siguiente"]["planificar"]["repo"], "org/repo-GGUF")
        # Sin coincidencia (otro hash): destino local, también en la biblioteca.
        fin, est = self.identificar(self.archivo("otro.gguf", datos + b"x"), self.hf_doble(sha))
        self.assertEqual((est["resultado"]["coincidencia"], est["resultado"]["referencia"]), ("ninguna", None))
        self.assertIn("/locales/", est["resultado"]["plan"]["destino"])

    def test_hash_dado_distinto_y_cancelacion(self):
        ruta = self.archivo("q.gguf", gguf([("general.architecture", 8, "x")]))
        fin, est = self.identificar(ruta, self.hf_doble("0" * 64), sha="f" * 64)
        self.assertEqual((fin["estado"], est["error"]["codigo"]), ("fallido", "hash_no_coincide"))
        sal = self.i.iniciar({"version_contrato": 1, "ruta": ruta}, lanzar=lambda j: None)
        self.i.cancelar(sal["job_id"])
        viejo = self.i.BLOQUE
        try:
            self.i.BLOQUE = 1
            grande = self.archivo("g.gguf", b"GGUF" + b"\x00" * (64 * 1024 * 1024 + 10))
            s2 = self.i.iniciar({"version_contrato": 1, "ruta": grande}, lanzar=lambda j: None)
            self.i.cancelar(s2["job_id"])
            self.i.BLOQUE = 8 * 1024 * 1024
            self.assertEqual(self.i.ejecutar_trabajo(s2["job_id"], abrir=self.hf_doble("0" * 64))["estado"], "cancelado")
        finally:
            self.i.BLOQUE = viejo

    def test_importar_exige_confirmacion_y_nunca_sobrescribe(self):
        datos = gguf([("general.architecture", 8, "qwen3"), ("general.source.huggingface.repository", 8, "org/repo-GGUF")])
        ruta = self.archivo("q.gguf", datos)
        sha = hashlib.sha256(datos).hexdigest()
        _, est = self.identificar(ruta, self.hf_doble(sha))
        plan = est["resultado"]["plan"]
        base = {"version_contrato": 1, "job_id": est["job_id"], "accion": "enlazar"}
        self.assertEqual(self.i.importar({**base, "confirmacion": {"confirmado": True, "huella": "otra"}})["error"]["codigo"],
                         "confirmacion")
        self.assertEqual(self.i.importar({**base, "accion": "copiar", "confirmacion": {"confirmado": True,
                                                                                         "huella": plan["huella"]}}
                                         )["error"]["codigo"], "accion")
        # Revisión de seguridad: la huella general o la de otra acción no sirven; solo la de la acción elegida.
        for h in (plan["huella"], plan["huellas_por_accion"]["mover"]):
            self.assertEqual(self.i.importar({**base, "confirmacion": {"confirmado": True, "huella": h}},
                                             lanzar=lambda j: self.fail("no se lanza"))["error"]["codigo"], "confirmacion")
        h_enlazar = plan["huellas_por_accion"]["enlazar"]
        sal = self.i.importar({**base, "confirmacion": self.firmar("identificar.importar.enlazar", h_enlazar)},
                              lanzar=lambda j: None)
        self.assertEqual(sal["estado"], "aceptado")
        self.assertEqual(self.i.ejecutar_trabajo(sal["job_id"])["estado"], "completado")
        self.assertEqual(os.readlink(plan["destino"]), ruta)                   # enlace, el original intacto
        snap = os.path.join(os.path.dirname(os.path.dirname(plan["destino"])), "snapshots", "a" * 40, "q.gguf")
        self.assertEqual(open(snap, "rb").read(), datos)                       # `planificar` y `plan ejecutar` lo verán
                                                                               # ya descargado
        otra = self.i.importar({**base, "confirmacion": self.firmar("identificar.importar.enlazar", h_enlazar)},
                               lanzar=lambda j: None)
        self.assertEqual(otra["error"]["codigo"], "destino_existe")
        shutil.rmtree(os.path.join(self.rutas.HF_HUB, "models--org--repo-GGUF"), ignore_errors=True)

    def test_copiar_desde_fuera_de_la_biblioteca_verifica_y_conserva_el_original(self):
        datos = gguf([("general.architecture", 8, "llama")])
        fuera = self.archivo("descarga.gguf", datos, os.path.join(self.rutas.PRUEBA, "Descargas"))
        _, est = self.identificar(fuera, self.hf_doble("0" * 64))
        plan = est["resultado"]["plan"]
        self.assertEqual(plan["acciones"], ["copiar"])
        open(fuera, "ab").write(b"cambio")                                     # cambia tras identificarlo
        self.assertEqual(self.i.importar({"version_contrato": 1, "job_id": est["job_id"], "accion": "copiar",
                                          "confirmacion": self.firmar("identificar.importar.copiar",
                                                                      plan["huellas_por_accion"]["copiar"])})["estado"],
                         "obsoleto")
        open(fuera, "wb").write(datos)
        _, est = self.identificar(fuera, self.hf_doble("0" * 64))
        plan = est["resultado"]["plan"]
        sal = self.i.importar({"version_contrato": 1, "job_id": est["job_id"], "accion": "copiar",
                               "confirmacion": self.firmar("identificar.importar.copiar",
                                                           plan["huellas_por_accion"]["copiar"])},
                              lanzar=lambda j: None)
        self.assertEqual(self.i.ejecutar_trabajo(sal["job_id"])["estado"], "completado")
        self.assertEqual(open(plan["destino"], "rb").read(), datos)
        self.assertTrue(os.path.isfile(fuera))                                  # el original sigue donde estaba

    def test_carpeta_mlx_con_enlace_se_rechaza(self):
        carpeta = os.path.join(self.rutas.PRUEBA, "Descargas", "modelo-mlx")
        os.makedirs(carpeta, exist_ok=True)
        open(os.path.join(carpeta, "config.json"), "w").write("{}")
        open(os.path.join(carpeta, "model.safetensors"), "wb").write(b"\x08\x00\x00\x00\x00\x00\x00\x00{}      ")
        secreto = os.path.join(self.rutas.PRUEBA, "secreto.txt")
        open(secreto, "w").write("clave")
        os.symlink(secreto, os.path.join(carpeta, "tokenizer.json"))
        with self.assertRaises(self.i.ErrorEntrada) as e:              # el estado aislado es una raíz permitida
            self.i.validar_ruta(carpeta)
        self.assertIn("enlace", e.exception.mensaje)
        os.unlink(os.path.join(carpeta, "tokenizer.json"))
        self.assertEqual(self.i.validar_ruta(carpeta)[1], "carpeta_mlx")

    def test_nombres_remotos_no_salen_de_la_biblioteca(self):
        self.assertIsNone(self.i.referencia_segura({"proveedor": "hf", "repo": "org/r", "revision": "a" * 40,
                                                    "archivo": "../../../etc/x.gguf"}))
        self.assertIsNone(self.i.referencia_segura({"proveedor": "hf", "repo": "../x", "revision": "a" * 40,
                                                    "archivo": "q.gguf"}))
        self.assertIsNone(self.i.referencia_segura({"proveedor": "hf", "repo": "org/r", "revision": "main",
                                                    "archivo": "q.gguf"}))
        cv = self.i.referencia_segura({"proveedor": "civitai", "archivo": "../../../../tmp/malo.safetensors",
                                       "tipo": "LORA", "base": "SDXL 1.0"})
        self.assertEqual(cv["archivo"], "malo.safetensors")
        destino = self.i.destino_de("/x/y.safetensors", "archivo", "a" * 64, cv, {"formato": "safetensors"})
        self.assertTrue(destino.startswith(self.rutas.IMAGEN + os.sep) and ".." not in destino)
        self.assertIsNone(self.i._nombre_seguro(".oculto"))

    def test_despacho(self):
        from gestor_modelos import app_api
        import io
        r = app_api.despachar(["identificar", "--json-stdin"], stdin=io.StringIO(json.dumps({"version_contrato": 1,
                                                                                              "ruta": "/etc/hosts"})))
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "ruta"))


if __name__ == "__main__":
    unittest.main()
