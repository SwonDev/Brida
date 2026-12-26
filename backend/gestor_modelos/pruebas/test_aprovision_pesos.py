"""Pins de pesos de Hugging Face y Civitai por la cola real, con dobles sin red y modelos sintéticos.

La red y el Llavero fallan la prueba si alguien los toca. El trabajador (`descargas.trabajar`) es el de verdad; se
doblan la consulta al proveedor, la transferencia y el alta del motor."""

from __future__ import annotations

import hashlib
import io
import os
import shutil
import socket
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

from gestor_modelos import alta, aprovision_pesos, civitai, credenciales, descargas, hf, rangos, rutas

REPO, REVISION, ANTERIOR = "org/sintetico-mlx", "a" * 40, "b" * 40
PESOS, CONFIG = b"pesos sinteticos " * 8, b'{"model_type": "qwen3_5"}'
ARCHIVO_CV = b"checkpoint sintetico " * 8


def setUpModule():
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA apuntando a una carpeta de pruebas")


def sha256(datos: bytes) -> str:
    return hashlib.sha256(datos).hexdigest()


def sha1_git(datos: bytes) -> str:
    return hashlib.sha1(b"blob %d\0" % len(datos) + datos).hexdigest()


class _VolumenColgado(RuntimeError):
    """Tocar un volumen que no responde: la prueba falla en vez de colgarse como un stat real."""


def _colgado(prefijo: str, funcion):
    """`funcion` con trampa de volumen colgado: cualquier ruta bajo `prefijo` no devuelve — un stat real en un
    montaje colgado tampoco lo haría —; tras un plazo largo falla, así la prueba cae en vez de colgarse."""
    def envuelta(ruta, *a, **k):
        if str(ruta).startswith(prefijo):
            time.sleep(6)
            raise _VolumenColgado(f"el volumen no responde: {ruta}")
        return funcion(ruta, *a, **k)
    return envuelta


class _Base(unittest.TestCase):
    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="uap07-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, ignore_errors=True)
        self.hub = os.path.join(self.raiz, "hub")
        self.token = None
        for objeto, nombre, valor in ((rutas, "NVME", self.raiz), (rutas, "HF_HUB", self.hub),
                                      (rutas, "IMAGEN", os.path.join(self.raiz, "imagen"))):
            self._parchear(objeto, nombre, valor)
        self._parchear(socket.socket, "connect", mock.Mock(side_effect=AssertionError("prueba con red")))
        self._parchear(credenciales, "_security", mock.Mock(side_effect=AssertionError("prueba con Llavero")))
        self._parchear(credenciales, "leer", lambda cual: self.token)
        for ruta in (descargas.COLA, rutas.CATALOGO):
            if os.path.exists(ruta):
                os.unlink(ruta)

    def _parchear(self, objeto, nombre, valor):
        parche = mock.patch.object(objeto, nombre, valor)
        parche.start()
        self.addCleanup(parche.stop)
        return valor

    def caer_raiz(self):
        """La raíz de los modelos deja de contestar; la cola vive en otro disco y sigue disponible."""
        real = rutas.inaccesible
        self._parchear(rutas, "inaccesible", lambda ruta, **k: str(ruta).startswith(self.raiz) or real(ruta, **k))

    def assertEnEspera(self, trabajo):
        """El disco caído no gasta la descarga: vuelve a la cola, con la causa en la fila."""
        self.assertEqual((trabajo["estado"], trabajo["estado_pin"]), ("en cola", "bloqueado"), trabajo)
        self.assertIn("no responde", trabajo["mensaje"])

    def trabajar(self, resultado):
        self.assertEqual(resultado["estado"], "en_cola", resultado)
        descargas.trabajar()
        return next(t for t in descargas.cola() if t["id"] == resultado["trabajo"])


class TestHuggingFace(_Base):
    def setUp(self):
        super().setUp()
        self.contenido = {"model.safetensors": PESOS, "config.json": CONFIG}
        self.servido = dict(self.contenido)   # lo que de verdad llega al transferir
        self.gated = False
        self.publicado = {r: {"ruta": r, "tam": len(d), "sha256": sha256(d) if r.endswith(".safetensors") else None}
                          for r, d in self.contenido.items()}
        self.publicado["extra.txt"] = {"ruta": "extra.txt", "tam": 3, "sha256": None}
        self.info = self._parchear(hf, "info_modelo", mock.Mock(side_effect=self._info))
        self._parchear(hf, "completar_config", lambda info, token=None: info)
        self.descarga = self._parchear(hf, "descargar", mock.Mock(side_effect=self._transferir))
        self.alta = self._parchear(alta, "dar_de_alta",
                                   mock.Mock(return_value={"estado": "ok", "detalle": "alta", "ident": "sintetico"}))

    def _info(self, repo, revision=None, token=None):
        return {"repo": repo, "sha": revision or REVISION, "archivos": [dict(a) for a in self.publicado.values()],
                "tags": ["mlx"], "library_name": "mlx", "pipeline_tag": "text-generation", "gated": self.gated,
                "licencia": "apache-2.0", "config": {"model_type": "qwen3_5"}}

    def instantanea(self, revision=REVISION, repo=REPO):
        return os.path.join(hf._carpeta_repo(self.hub, repo), "snapshots", revision)

    def poner(self, ruta, datos, revision=REVISION, blob=None):
        """Deja un archivo en la caché como la de Hugging Face: blob direccionado y enlace en la instantánea."""
        destino = os.path.join(hf._carpeta_repo(self.hub, REPO), "blobs", blob or sha256(datos))
        enlace = os.path.join(self.instantanea(revision), ruta)
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        if not os.path.exists(destino):
            with open(destino, "wb") as f:
                f.write(datos)
        if not os.path.lexists(enlace):
            os.symlink(os.path.relpath(destino, os.path.dirname(enlace)), enlace)
        return enlace, destino

    def _transferir(self, repo, revision, patrones, *args, **kwargs):
        for ruta, datos in self.servido.items():
            if hf._coincide(ruta, patrones):
                # Como el Hub: el blob se llama por la identidad publicada, no por lo que llegó.
                self.poner(ruta, datos, revision, blob=sha256(datos))
        return self.instantanea(revision)

    def pin(self, *, consentimiento="ninguno", gated=False, **cambios):
        archivos = [{"ruta": "model.safetensors", "bytes": len(PESOS), "sha256": sha256(PESOS)},
                    {"ruta": "config.json", "bytes": len(CONFIG), "sha1": sha1_git(CONFIG)}]
        return {"id": "chat-sintetico", "fuente": {"repo": REPO, "revision": REVISION, "gated": gated},
                "licencia": {"identificador": "apache-2.0", "consentimiento": consentimiento},
                "archivos": archivos, **cambios}

    def assertSinTransferir(self, resultado, estado):
        self.assertEqual(resultado["estado"], estado, resultado)
        self.assertEqual(descargas.cola(), [])
        self.descarga.assert_not_called()
        self.assertFalse(os.path.exists(self.hub))

    def test_huellas_correctas_dan_de_alta_exactamente_lo_fijado(self):
        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        self.assertEqual(trabajo["estado"], "hecho", trabajo)
        self.assertIsNone(trabajo["estado_pin"])
        self.assertEqual(trabajo["entrada"]["revision"], REVISION)
        repo, revision, patrones = self.descarga.call_args.args[:3]
        self.assertEqual((repo, revision), (REPO, REVISION))
        self.assertEqual(sorted(patrones), ["config.json", "model.safetensors"])   # ni extra.txt ni comodines
        self.assertEqual(sorted(trabajo["plan"]["plan"]["archivos"]), ["config.json", "model.safetensors"])
        self.alta.assert_called_once()
        self.assertTrue(os.path.isfile(os.path.join(self.instantanea(), "model.safetensors")))

    def _anterior(self):
        """Revisión activa previa que comparte el config.json (mismo blob) con la nueva."""
        pesos, _ = self.poner("model.safetensors", b"pesos anteriores", ANTERIOR)
        config, blob = self.poner("config.json", CONFIG, ANTERIOR)
        return pesos, config, blob

    def _comprobar_descartado(self, trabajo, estado, anterior):
        self.assertEqual((trabajo["estado"], trabajo["estado_pin"]), ("fallo", estado), trabajo)
        self.alta.assert_not_called()
        for ruta in self.contenido:
            self.assertFalse(os.path.lexists(os.path.join(self.instantanea(), ruta)), ruta)
        pesos, config, _ = anterior
        with open(pesos, "rb") as f:
            self.assertEqual(f.read(), b"pesos anteriores")
        with open(config, "rb") as f:
            self.assertEqual(f.read(), CONFIG)

    def test_sha_incorrecto_borra_el_staging_y_respeta_la_revision_anterior(self):
        anterior = self._anterior()
        malo = bytes(len(PESOS))
        self.servido["model.safetensors"] = malo

        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        self._comprobar_descartado(trabajo, "hash_incorrecto", anterior)
        blobs = os.listdir(os.path.join(hf._carpeta_repo(self.hub, REPO), "blobs"))
        self.assertNotIn(sha256(malo), blobs)
        self.assertIn(sha256(CONFIG), blobs)   # lo usa la revisión anterior

    def test_sha1_de_un_archivo_sin_lfs_incorrecto(self):
        anterior = self._anterior()
        self.servido["config.json"] = CONFIG.replace(b"5", b"4")

        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        self._comprobar_descartado(trabajo, "hash_incorrecto", anterior)

    def test_tamano_distinto_tras_transferir(self):
        anterior = self._anterior()
        self.servido["model.safetensors"] = PESOS[:-1]

        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        self._comprobar_descartado(trabajo, "tamano_incorrecto", anterior)

    def test_fallo_de_integridad_de_la_transferencia_por_rangos(self):
        def cortar(repo, revision, patrones, *args, **kwargs):
            self.poner("config.json", CONFIG, revision)
            raise hf.ErrorIntegridad("model.safetensors: SHA-256 distinto del publicado; descartado")
        self.descarga.side_effect = cortar

        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        self.assertEqual((trabajo["estado"], trabajo["estado_pin"]), ("fallo", "hash_incorrecto"))
        self.assertFalse(os.path.lexists(os.path.join(self.instantanea(), "config.json")))
        self.alta.assert_not_called()

    def test_lo_que_ya_estaba_antes_del_trabajo_no_se_borra(self):
        enlace, _ = self.poner("config.json", CONFIG)
        self.servido["model.safetensors"] = bytes(len(PESOS))

        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        self.assertEqual(trabajo["estado_pin"], "hash_incorrecto")
        self.assertTrue(os.path.isfile(enlace))
        self.assertFalse(os.path.lexists(os.path.join(self.instantanea(), "model.safetensors")))

    def test_dos_trabajos_de_la_misma_revision_no_borran_lo_ya_instalado(self):
        # Los dos se encolan antes de transferir nada: el segundo, con un SHA-1 erróneo, no borra lo del primero.
        bueno = self.pin()
        pesos, config = bueno["archivos"]
        malo = {**bueno, "archivos": [pesos, {**config, "sha1": "0" * 40}]}
        primero, segundo = aprovision_pesos.encolar(bueno), aprovision_pesos.encolar(malo)

        self.assertEqual(self.trabajar(primero)["estado"], "hecho")
        trabajo = next(t for t in descargas.cola() if t["id"] == segundo["trabajo"])

        self.assertEqual((trabajo["estado"], trabajo["estado_pin"]), ("fallo", "hash_incorrecto"))
        for ruta in self.contenido:
            self.assertTrue(os.path.isfile(os.path.join(self.instantanea(), ruta)), ruta)

    def test_reintentar_conserva_lo_que_habia_antes_del_primer_intento(self):
        self.servido["model.safetensors"] = bytes(len(PESOS))
        resultado = aprovision_pesos.encolar(self.pin())
        self.assertEqual(self.trabajar(resultado)["estado_pin"], "hash_incorrecto")
        self._parchear(descargas, "lanzar_trabajador", mock.Mock())
        self.servido["model.safetensors"] = PESOS
        descargas.reintentar(resultado["trabajo"])

        trabajo = self.trabajar(resultado)

        self.assertEqual(trabajo["estado"], "hecho", trabajo)
        self.assertIsNone(trabajo["estado_pin"])

    def test_el_hub_publica_otra_huella_u_otro_tamano_y_no_se_transfiere(self):
        for campo, valor, estado in (("sha256", "0" * 64, "hash_incorrecto"), ("tam", 7, "tamano_incorrecto")):
            with self.subTest(campo):
                original = dict(self.publicado["model.safetensors"])
                self.publicado["model.safetensors"][campo] = valor
                self.assertSinTransferir(aprovision_pesos.encolar(self.pin()), estado)
                self.publicado["model.safetensors"] = original

    def test_gated_sin_token_requiere_aceptacion_sin_consultar_ni_transferir(self):
        self.assertSinTransferir(aprovision_pesos.encolar(self.pin(gated=True), aceptado=True),
                                 "requiere_aceptacion")
        self.info.assert_not_called()

    def test_el_hub_declara_gated_aunque_el_pin_no(self):
        self.gated = "manual"
        self.assertSinTransferir(aprovision_pesos.encolar(self.pin()), "requiere_aceptacion")

    def test_licencia_sin_aceptar_y_aceptada(self):
        pin = self.pin(consentimiento="openrail")
        for sin_aceptar in (False, "no", 1):
            self.assertSinTransferir(aprovision_pesos.encolar(pin, aceptado=sin_aceptar), "requiere_aceptacion")
        self.assertEqual(aprovision_pesos.preparar(pin, aceptado=True)["estado"], "listo")

    def test_acceso_denegado_del_proveedor(self):
        self.info.side_effect = hf.AccesoDenegado("403: acepta las condiciones")
        self.assertSinTransferir(aprovision_pesos.encolar(self.pin()), "requiere_aceptacion")

    def test_token_retirado_entre_encolar_y_transferir(self):
        self.token, self.gated = "hf_" + "x" * 32, "auto"
        resultado = aprovision_pesos.encolar(self.pin(gated=True), aceptado=True)
        self.token = None

        trabajo = self.trabajar(resultado)

        self.assertEqual((trabajo["estado"], trabajo["estado_pin"]), ("fallo", "requiere_aceptacion"))
        self.descarga.assert_not_called()
        self.assertNotIn("hf_x", str(trabajo))

    def test_raiz_colgada_queda_bloqueado(self):
        self.caer_raiz()
        self.assertSinTransferir(aprovision_pesos.encolar(self.pin()), "bloqueado")
        self.info.assert_not_called()

    def test_raiz_que_se_cuelga_despues_de_encolar(self):
        resultado = aprovision_pesos.encolar(self.pin())
        self.caer_raiz()

        trabajo = self.trabajar(resultado)

        self.assertEnEspera(trabajo)
        self.descarga.assert_not_called()

    def test_raiz_que_cae_a_mitad_de_la_transferencia_deja_la_descarga_en_espera(self):
        def caer(repo, revision, patrones, *args, **kwargs):
            self.poner("config.json", CONFIG, revision)   # lo primero que ya había llegado
            self.caer_raiz()
            raise OSError("I/O error al escribir en el volumen")
        self.descarga.side_effect = caer

        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        self.assertEnEspera(trabajo)
        self.alta.assert_not_called()                           # sin registrar nada
        # La raíz caída no se toca (ni borrar, ni listar, ni stat): el parcial queda para limpiarse
        # en la pasada siguiente, cuando la raíz vuelva a responder.
        self.assertTrue(os.path.lexists(os.path.join(self.instantanea(), "config.json")))
        self.assertEqual(os.listdir(os.path.join(hf._carpeta_repo(self.hub, REPO), "blobs")), [sha256(CONFIG)])

    def test_disco_colgado_a_mitad_no_se_toca_y_la_descarga_espera(self):
        # Con el volumen colgado no se toca (ni borrar, ni listar, ni stat): el fallo queda registrado en
        # segundos y los restos se limpian en la pasada siguiente, cuando la raíz vuelva a responder.
        resultado = aprovision_pesos.encolar(self.pin())
        real_lexists, real_path, real_inaccesible = os.path.lexists, os.path.realpath, rutas.inaccesible

        def caer(repo, revision, patrones, *a, **k):
            self.poner("config.json", CONFIG, revision)   # lo primero que ya había llegado
            self.caer_raiz()
            self._parchear(os.path, "realpath", _colgado(self.raiz, real_path))
            self._parchear(os.path, "lexists", _colgado(self.raiz, real_lexists))
            raise OSError("I/O error al escribir en el volumen")
        self.descarga.side_effect = caer

        inicio = time.monotonic()
        descargas.trabajar()
        self.assertLess(time.monotonic() - inicio, 5, "el fallo debe registrarse en pocos segundos")

        trabajo = next(t for t in descargas.cola() if t["id"] == resultado["trabajo"])
        self.assertEnEspera(trabajo)
        self.alta.assert_not_called()                           # sin registrar nada
        self.assertTrue(real_lexists(os.path.join(self.instantanea(), "config.json")))   # el parcial queda

        # Segunda pasada con la raíz que vuelve a responder: el trabajo entra por el mismo plan, se
        # completa y el parcial queda como el archivo final; no se repite ni se borra nada a medias.
        self._parchear(rutas, "inaccesible", real_inaccesible)
        self._parchear(os.path, "realpath", real_path)
        self._parchear(os.path, "lexists", real_lexists)
        self.descarga.side_effect = self._transferir
        self.assertTrue(descargas.revisar(), "al volver la raíz hay cola que atender sin que nadie lo pida")

        descargas.trabajar()

        trabajo = next(t for t in descargas.cola() if t["id"] == resultado["trabajo"])
        self.assertEqual(trabajo["estado"], "hecho", trabajo)
        self.assertIsNone(trabajo["estado_pin"])
        self.alta.assert_called_once()
        self.assertTrue(os.path.isfile(os.path.join(self.instantanea(), "model.safetensors")))
        self.assertTrue(os.path.isfile(os.path.join(self.instantanea(), "config.json")))

    def test_error_de_escritura_con_la_raiz_accesible_no_es_bloqueado(self):
        def caer(repo, revision, patrones, *args, **kwargs):
            raise OSError("I/O error al escribir en el volumen")
        self.descarga.side_effect = caer

        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        # «bloqueado» solo con la raíz caída; con la raíz buena el fallo no se clasifica como tal.
        self.assertEqual((trabajo["estado"], trabajo["estado_pin"]), ("fallo", None), trabajo)

    def test_destino_fuera_de_la_raiz_configurada(self):
        self._parchear(rutas, "dentro_nvme", lambda ruta: False)
        self.assertSinTransferir(aprovision_pesos.encolar(self.pin()), "bloqueado")

    def test_conserva_los_rechazos_de_descargas(self):
        self._parchear(hf, "clasificar", lambda info: {"tipo": "otro", "formato": "desconocido", "motivo": "reranker",
                                                      "vision": False, "catalogada": True})
        with self.assertRaises(descargas.SinMotorModalidad):
            aprovision_pesos.encolar(self.pin())
        self.assertEqual(descargas.cola(), [])

    def test_pins_sin_identidad_se_rechazan(self):
        bueno = self.pin()
        pesos, config = bueno["archivos"]
        malos = {
            "rama": {**bueno, "fuente": {"repo": REPO, "revision": "main"}},
            "sin licencia": {k: v for k, v in bueno.items() if k != "licencia"},
            "sin archivos": {**bueno, "archivos": []},
            "pickle": {**bueno, "archivos": [{**pesos, "ruta": "model.bin"}]},
            "ruta que escapa": {**bueno, "archivos": [{**pesos, "ruta": "../x.safetensors"}]},
            "pesos con sha1": {**bueno, "archivos": [{**config, "ruta": "model.safetensors"}]},
            "dos huellas": {**bueno, "archivos": [{**pesos, "sha1": "0" * 40}]},
            "sin tamaño": {**bueno, "archivos": [{**pesos, "bytes": True}]},
            "repetido": {**bueno, "archivos": [pesos, pesos]},
            "archivo que no existe": {**bueno, "archivos": [pesos, {**config, "ruta": "no-esta.json"}]},
        }
        for nombre, pin in malos.items():
            with self.subTest(nombre), self.assertRaises(ValueError):
                aprovision_pesos.encolar(pin)
        self.assertEqual(descargas.cola(), [])

    def test_dependencia_del_catalogo_sin_bloque_fuente(self):
        pin = self.pin()
        pin.update(pin.pop("fuente"))
        self.assertEqual(aprovision_pesos.preparar(pin)["estado"], "listo")

    def test_componente_de_comfyui_solo_se_enlaza_si_verifica(self):
        componente = self.pin(carpeta_comfyui="vae", archivos=[
            {"ruta": "model.safetensors", "bytes": len(PESOS), "sha256": sha256(PESOS)}])
        enlace = os.path.join(rutas.IMAGEN, "vae", "huggingface", "model.safetensors")
        self.servido["model.safetensors"] = bytes(len(PESOS))

        self.assertEqual(self.trabajar(aprovision_pesos.encolar(componente))["estado_pin"], "hash_incorrecto")
        self.assertFalse(os.path.lexists(enlace))

        self.servido["model.safetensors"] = PESOS
        self.assertEqual(self.trabajar(aprovision_pesos.encolar(componente))["estado"], "hecho")
        self.assertTrue(os.path.isfile(enlace))


class _Respuesta(io.BytesIO):
    status = 200

    def __init__(self, datos):
        super().__init__(datos)
        self.headers = {"Content-Type": "application/octet-stream", "Content-Length": str(len(datos))}


class TestCivitai(_Base):
    def setUp(self):
        super().setUp()
        self.publicado, self.size_kb, self.servido = sha256(ARCHIVO_CV), len(ARCHIVO_CV) / 1024, ARCHIVO_CV
        self._parchear(civitai, "version", lambda ident, token=None: {
            "id": ident, "baseModel": "Krea 2", "model": {"type": "Checkpoint", "name": "Sintético"},
            "files": [{"id": 11, "name": "sintetico.safetensors", "primary": True, "sizeKB": self.size_kb,
                       "metadata": {"format": "SafeTensor"}, "pickleScanResult": "Success",
                       "virusScanResult": "Success", "hashes": {"SHA256": self.publicado.upper()},
                       "downloadUrl": "https://civitai.com/api/download/models/5"}]})
        self.cuenta = self._parchear(civitai, "exige_cuenta", mock.Mock(return_value=False))
        self._parchear(civitai, "_metadatos", lambda *a: (None, None, None))
        self.abrir = self._parchear(hf, "abrir", mock.Mock(side_effect=lambda *a, **k: _Respuesta(self.servido)))

    def pin(self, **archivo):
        return {"fuente": {"civitai_version": 5},
                "licencia": {"identificador": "sintetica", "consentimiento": "ninguno"},
                "archivos": [{"id": 11, "bytes": len(ARCHIVO_CV), "sha256": sha256(ARCHIVO_CV), **archivo}]}

    def destino(self):
        return aprovision_pesos.preparar(self.pin())["plan"]["destino"]

    def assertSinRegistro(self, trabajo, estado):
        self.assertEqual((trabajo["estado"], trabajo["estado_pin"]), ("fallo", estado), trabajo)
        destino = trabajo["plan"]["destino"]
        for ruta in (destino, destino + ".part", destino + ".civitai.json"):
            self.assertFalse(os.path.lexists(ruta), ruta)

    def test_huella_correcta(self):
        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        self.assertEqual(trabajo["estado"], "hecho", trabajo)
        with open(trabajo["plan"]["destino"], "rb") as f:
            self.assertEqual(f.read(), ARCHIVO_CV)
        self.assertTrue(os.path.isfile(trabajo["plan"]["destino"] + ".civitai.json"))
        self.assertTrue(rutas.dentro_nvme(trabajo["plan"]["destino"]))

    def test_el_servidor_entrega_otro_contenido(self):
        self.servido = bytes(len(ARCHIVO_CV))
        self.assertSinRegistro(self.trabajar(aprovision_pesos.encolar(self.pin())), "hash_incorrecto")

    def test_comprobacion_de_digest_aunque_la_transferencia_no_lo_mire(self):
        # Mutación: sin la comprobación de `comprobar_civitai`, este archivo quedaría instalado y con su ficha.
        def sin_mirar(url, f, *a):
            f.write(bytes(len(ARCHIVO_CV)))
            f.flush()
        self._parchear(civitai, "_transferir", sin_mirar)
        self.assertSinRegistro(self.trabajar(aprovision_pesos.encolar(self.pin())), "hash_incorrecto")

    def test_si_comprobar_lanza_se_borra_el_part_y_no_queda_destino(self):
        # Contrato de civitai.descargar: si la comprobación del llamante lanza, se borra el `.part` y no se
        # escriben ni el destino ni la ficha (la cola lo retira después, pero el contrato es de civitai).
        destino = self.destino()
        os.makedirs(os.path.dirname(destino))

        def escribir(url, f, *a):
            f.write(ARCHIVO_CV)
            f.flush()
        self._parchear(civitai, "_transferir", escribir)

        def rechazar(ruta):
            raise aprovision_pesos.Rechazo("hash_incorrecto", "el SHA-256 del archivo no es el fijado")

        with self.assertRaises(aprovision_pesos.Rechazo):
            civitai.descargar("https://civitai.com/api/download/models/5", destino,
                              sha256(ARCHIVO_CV), None, comprobar=rechazar)

        self.assertFalse(os.path.lexists(destino))
        self.assertFalse(os.path.lexists(destino + ".part"))
        self.assertFalse(os.path.lexists(destino + ".civitai.json"))

    def test_tamano_fijado_distinto_dentro_del_redondeo_publicado(self):
        pin = self.pin(bytes=len(ARCHIVO_CV) + 5)
        self.assertSinRegistro(self.trabajar(aprovision_pesos.encolar(pin)), "tamano_incorrecto")

    def test_lo_publicado_no_es_lo_fijado_y_no_se_transfiere(self):
        for campo, valor, estado in (("publicado", "0" * 64, "hash_incorrecto"),
                                     ("size_kb", 900.0, "tamano_incorrecto")):
            with self.subTest(campo):
                original = getattr(self, campo)
                setattr(self, campo, valor)
                self.assertEqual(aprovision_pesos.encolar(self.pin())["estado"], estado)
                setattr(self, campo, original)
        self.assertEqual(descargas.cola(), [])
        self.abrir.assert_not_called()

    def test_lo_publicado_cambia_despues_de_encolar(self):
        resultado = aprovision_pesos.encolar(self.pin())
        self.publicado = sha256(b"otra version")

        trabajo = self.trabajar(resultado)

        self.assertEqual((trabajo["estado"], trabajo["estado_pin"]), ("fallo", "hash_incorrecto"))
        self.abrir.assert_not_called()

    def test_raiz_que_cae_a_mitad_de_la_transferencia_deja_la_descarga_en_espera(self):
        def caer(url, f, *a):
            f.write(ARCHIVO_CV[:64])   # parte ya transferida
            f.flush()
            self.caer_raiz()
            raise OSError("I/O error al escribir en el volumen")
        self._parchear(civitai, "_transferir", caer)

        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        self.assertEnEspera(trabajo)
        destino = trabajo["plan"]["destino"]
        # La raíz caída no se toca (ni borrar, ni listar, ni stat): el parcial queda para limpiarse
        # en la pasada siguiente, cuando la raíz vuelva a responder.
        self.assertFalse(os.path.lexists(destino), destino)
        self.assertFalse(os.path.lexists(destino + ".civitai.json"))
        self.assertTrue(os.path.lexists(destino + ".part"))     # el parcial queda, sin tocarse

    def test_disco_colgado_a_mitad_no_se_toca_y_la_descarga_espera(self):
        # Con el volumen colgado no se toca (ni borrar, ni listar, ni stat): el fallo queda registrado en
        # segundos y los restos se limpian en la pasada siguiente, cuando la raíz vuelva a responder.
        resultado = aprovision_pesos.encolar(self.pin())
        real_lexists = os.path.lexists   # antes de que la trampa lo parchee

        def caer(url, f, *a):
            f.write(ARCHIVO_CV[:64])   # parte ya transferida
            f.flush()
            self.caer_raiz()
            self._parchear(os.path, "realpath", _colgado(self.raiz, os.path.realpath))
            self._parchear(os.path, "lexists", _colgado(self.raiz, os.path.lexists))
            self._parchear(os.path, "getsize", _colgado(self.raiz, os.path.getsize))
            raise OSError("I/O error al escribir en el volumen")
        self._parchear(civitai, "_transferir", caer)

        inicio = time.monotonic()
        descargas.trabajar()
        self.assertLess(time.monotonic() - inicio, 5, "el fallo debe registrarse en pocos segundos")

        trabajo = next(t for t in descargas.cola() if t["id"] == resultado["trabajo"])
        self.assertEnEspera(trabajo)
        destino = trabajo["plan"]["destino"]
        self.assertFalse(real_lexists(destino))
        self.assertFalse(real_lexists(destino + ".civitai.json"))
        self.assertTrue(real_lexists(destino + ".part"))        # el parcial queda, sin tocarse

    def test_comprobar_que_lanza_con_la_raiz_caid_a_no_borrar_el_part(self):
        # Con la raíz caída y comprobar lanzando, el borrado del .part no toca el volumen colgado; el
        # fallo se registra en segundos y el parcial queda para la pasada siguiente.
        resultado = aprovision_pesos.encolar(self.pin())

        def transferir(url, f, *a):
            f.write(ARCHIVO_CV[:64])   # parte ya transferida
            f.flush()

        def comprobar_caer(*a):
            self.caer_raiz()
            raise OSError("EIO al leer el archivo")

        self._parchear(civitai, "_transferir", transferir)
        self._parchear(aprovision_pesos, "comprobar_civitai", comprobar_caer)
        self._parchear(os, "unlink", _colgado(self.raiz, os.unlink))

        inicio = time.monotonic()
        descargas.trabajar()
        self.assertLess(time.monotonic() - inicio, 5, "el fallo debe registrarse en pocos segundos")

        trabajo = next(t for t in descargas.cola() if t["id"] == resultado["trabajo"])
        self.assertEnEspera(trabajo)
        # El .part queda: con la raíz caída no se borra; se limpia en la pasada siguiente.
        self.assertTrue(os.path.lexists(trabajo["plan"]["destino"] + ".part"))

    def test_exige_cuenta_sin_token(self):
        self.cuenta.return_value = True
        self.assertEqual(aprovision_pesos.encolar(self.pin())["estado"], "requiere_aceptacion")
        self.assertEqual(descargas.cola(), [])
        self.abrir.assert_not_called()

    def test_el_activo_anterior_con_el_mismo_nombre_queda_intacto(self):
        destino = self.destino()
        os.makedirs(os.path.dirname(destino))
        with open(destino, "wb") as f:
            f.write(b"activo anterior")

        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin()))

        self.assertEqual(trabajo["estado"], "fallo")
        with open(destino, "rb") as f:
            self.assertEqual(f.read(), b"activo anterior")

    def test_un_destino_que_ya_existia_no_se_borra_al_no_cuadrar_el_tamano(self):
        destino = self.destino()
        os.makedirs(os.path.dirname(destino))
        with open(destino, "wb") as f:
            f.write(ARCHIVO_CV)

        trabajo = self.trabajar(aprovision_pesos.encolar(self.pin(bytes=len(ARCHIVO_CV) + 5)))

        self.assertEqual(trabajo["estado_pin"], "tamano_incorrecto")
        self.assertTrue(os.path.isfile(destino))
        self.assertFalse(os.path.exists(destino + ".civitai.json"))


class TestRaizCaidaR6(_Base):
    """Ninguna operación de archivo toca la raíz caída en las rutas de fallo, las limpiezas ni el monitor. Cada
    prueba atrapa las operaciones del volumen, mide que el fallo se registra en < 5 s y exige mutación."""

    def test_hf_exactos_con_la_raiz_caida_no_reviente_sobre_el_volumen(self):
        # Al fallar la descarga cerrada (exactos) con la raíz caída, no se registran ni revierten artefactos
        # sobre el volumen colgado; el error se propaga para que el trabajador lo registre.
        cache_dir = os.path.join(self.raiz, "hf-cache")
        exactos = [{"ruta": "model.safetensors", "sha256": "0" * 64, "tam": 1024}]

        def caer(repo, sha, ruta, sha256, tam, cache, token, avisar, **k):
            self.caer_raiz()
            self._parchear(os.path, "lexists", _colgado(self.raiz, os.path.lexists))
            self._parchear(os.path, "isdir", _colgado(self.raiz, os.path.isdir))
            self._parchear(os, "unlink", _colgado(self.raiz, os.unlink))
            self._parchear(os, "rmdir", _colgado(self.raiz, os.rmdir))
            raise OSError("EIO simulado durante la transferencia")

        self._parchear(rangos, "descargar_archivo", caer)
        self._parchear(hf, "_python_hf", lambda: sys.executable)
        inicio = time.monotonic()
        with self.assertRaises(OSError):
            hf.descargar("org/sintetico", "a" * 40, [], cache_dir=cache_dir, exactos=exactos)
        self.assertLess(time.monotonic() - inicio, 5, "el fallo debe registrarse en pocos segundos")

    def test_sobrepaso_de_tamano_con_la_raiz_caida_no_borra_el_part(self):
        # Con la raíz caída, el sobrepaso de tamaño no trunca ni borra el .part; queda para la pasada siguiente.
        parte = os.path.join(self.raiz, "grande.part")
        with open(parte, "wb") as f:
            f.write(b"x" * 200)
            f.flush()
            self.caer_raiz()
            self._parchear(os, "unlink", _colgado(self.raiz, os.unlink))
            with self.assertRaises(civitai.ErrorCivitai):
                civitai._transferir("https://civitai.com/api/download/models/1", f, parte, "0" * 64, None, None, 100)
        self.assertTrue(os.path.lexists(parte), "el parcial queda, sin tocarse")

    def test_hash_incorrecto_con_la_raiz_caida_no_borra_el_part(self):
        # Con la raíz caída, el error de integridad no trunca ni borra el .part; queda para la pasada siguiente.
        contenido = b"datos que no coinciden con el hash esperado"
        parte = os.path.join(self.raiz, "malo.part")
        self._parchear(hf, "abrir", mock.Mock(side_effect=lambda *a, **k: _Respuesta(contenido)))
        self.caer_raiz()
        self._parchear(os, "unlink", _colgado(self.raiz, os.unlink))
        with open(parte, "ab+") as f:
            with self.assertRaises(hf.ErrorIntegridad):
                civitai._transferir("https://civitai.com/api/download/models/1", f, parte, "0" * 64, None, None, 1024)
        self.assertTrue(os.path.lexists(parte), "el parcial queda, sin tocarse")

    def test_monitor_deja_de_leer_con_la_raiz_caida(self):
        # Con la raíz caída, el monitor de progreso no lee el progreso; deja de leer.
        lecturas = []

        def medir():
            lecturas.append(1)
            return 0

        parar = threading.Event()
        self.caer_raiz()
        hilo = threading.Thread(target=descargas._vigilar_progreso, args=("t1", medir, 100, parar), daemon=True)
        hilo.start()
        if not hilo.join(timeout=4):   # sin guarda seguiría leyendo cada 3 s; se detiene aquí
            parar.set()
            hilo.join(timeout=1)
        self.assertEqual(len(lecturas), 0, "el monitor no debe leer con la raíz caída")


if __name__ == "__main__":
    unittest.main()
