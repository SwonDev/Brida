"""Contrato del dataset de LoRA: pares imagen/texto, identidad, destino verificado y abortos.

Todo es sintético: las imágenes se generan aquí en memoria y no se lee ni se escribe fuera del sandbox de la
prueba. Los casos siguen la aceptación y las pruebas negativas, uno por requisito.
"""
from __future__ import annotations

import contextlib
import io
import json
import os
import shutil
import struct
import tempfile
import unittest
import zlib
from unittest import mock

from gestor_modelos import almacenamiento_config, datasets_lora as ds, rutas

FECHA = "2026-12-08"
# La comprobación real de disco interno, guardada antes de que el doble de almacenamiento la sustituya.
EN_DISCO_INTERNO_REAL = ds._en_disco_interno_o_temporal


# ── Fixtures sintéticos: PNG y JPEG generados en memoria ───────────────────────────────────────────────────────
def _chunk(tipo: bytes, datos: bytes) -> bytes:
    return (struct.pack(">I", len(datos)) + tipo + datos
            + struct.pack(">I", zlib.crc32(tipo + datos) & 0xFFFFFFFF))


def png(ancho: int = 96, alto: int = 96, *, metadatos: bool = False) -> bytes:
    """PNG RGB mínimo y válido; con `metadatos`, añade chunks eXIf/tEXt que el saneado tiene que retirar."""
    filas = b""
    for y in range(alto):
        filas += b"\x00"
        for x in range(ancho):
            filas += bytes([(x * 7) % 256, (y * 11) % 256, 128])
    salida = bytearray(b"\x89PNG\r\n\x1a\n")
    salida += _chunk(b"IHDR", struct.pack(">IIBBBBB", ancho, alto, 8, 2, 0, 0, 0))
    if metadatos:
        salida += _chunk(b"tEXt", b"Author\x00Persona Real")
        salida += _chunk(b"eXIf", b"GPS: /Users/persona/foto.jpg")
    salida += _chunk(b"IDAT", zlib.compress(filas, 6))
    salida += _chunk(b"IEND", b"")
    return bytes(salida)


def jpeg(ancho: int = 96, alto: int = 96, *, exif: bool = True) -> bytes:
    """JPEG mínimo con un EXIF (APP1) que el saneado retira y su escaneo intacto."""
    salida = bytearray(b"\xff\xd8")
    salida += b"\xff\xe0" + struct.pack(">H", 16) + b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
    if exif:
        carga = b"Exif\x00\x00" + b"MM\x00*\x00\x00\x00\x08" + b"GPS /Users/persona/foto.jpg"
        salida += b"\xff\xe1" + struct.pack(">H", len(carga) + 2) + carga
    salida += b"\xff\xc0" + struct.pack(">H", 17) + bytes([8]) + struct.pack(">HH", alto, ancho) \
        + bytes([3]) + b"\x01\x11\x00\x02\x11\x01\x03\x11\x01"
    salida += b"\xff\xda" + struct.pack(">H", 12) + bytes([1]) + b"\x01\x00\x02\x11\x03\x11\x00\x3f\x00"
    salida += b"\x12\x34\x56\x78"      # datos entrópicos simulados
    salida += b"\xff\xd9"
    return bytes(salida)


class _Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="r425-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.origen = os.path.join(self.dir, "origen")
        os.makedirs(os.path.join(self.origen, ds.CARPETA_MUESTRAS))
        # Volumen de datos simulado: nunca se monta nada ni se toca /Volumes/DatosPrueba. La API pública no admite
        # una raíz inyectada, así que la prueba dobla el almacenamiento (asignación explícita de `datasets`,
        # volumen conectado con identidad válida) y la comprobación de disco interno, porque el sandbox está en él.
        self.volumen = os.path.join(self.dir, "volumen")
        self.destinos = os.path.join(self.volumen, "AI", "datasets", "lora")
        os.makedirs(self.destinos, exist_ok=True)
        self.asignacion = {"ruta": self.volumen, "uuid": "uuid-de-prueba"}
        dobles = mock.patch.multiple(
            almacenamiento_config,
            cargar=mock.Mock(return_value={"version": 1, "adicionales": [
                {"tipos": ["datasets"], "volumen": self.asignacion}]}),
            verificar_volumen=mock.Mock(return_value={"estado": almacenamiento_config.CONECTADO,
                                                      "raiz": self.volumen, "punto": self.volumen, "motivo": None}),
            raiz_modelos_biblioteca=mock.Mock(return_value=os.path.join(self.volumen, "AI")),
        )
        dobles.start()
        self.addCleanup(dobles.stop)
        interno = mock.patch.object(ds, "_en_disco_interno_o_temporal", lambda base, punto: False)
        interno.start()
        self.addCleanup(interno.stop)
        # Clave local de reservas dentro del sandbox: nunca se toca la `~/.config/brida` real.
        self.ruta_clave = os.path.join(self.dir, "config", "brida", "reservas.clave")
        clave = mock.patch.object(ds, "_ruta_clave", lambda: self.ruta_clave)
        clave.start()
        self.addCleanup(clave.stop)

    # ── utilidades de la prueba ────────────────────────────────────────────────────────────────────────────────
    def escribir(self, nombre: str, datos: bytes, *, carpeta: str | None = None) -> str:
        ruta = os.path.join(carpeta or self.origen, ds.CARPETA_MUESTRAS, nombre)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(datos)
        return ruta

    def pareja(self, ident: str, caption: str = "una silla azul", *, extension: str = ".png",
               datos: bytes | None = None) -> None:
        self.escribir(ident + extension, datos if datos is not None else png())
        self.escribir(ident + ".txt", caption.encode("utf-8"))

    def procedural(self, **cambios) -> dict:
        datos = {"dataset_id": "sillas-azules", "licencia": "CC-BY-4.0", "rights_basis": "permiso_explicito",
                 "entrenador": {"nombre": "mflux", "version": "0.24.0", "perfil": "flux2-klein-base-4b"},
                 "modelo_base": {"id": "black-forest-labs/FLUX.2-klein-base-4b", "revision": "b" * 40,
                                 "formato": "safetensors", "licencia": "Apache-2.0"},
                 "creado": FECHA, "procedencia": {"origen": "propia", "referencia": None}}
        datos.update(cambios)
        return datos

    def paquete_de_tres(self) -> dict:
        self.pareja("silla-01", "una silla azul sobre fondo blanco")
        self.pareja("silla-02", "silla azul de madera, vista lateral")
        self.pareja("silla-03", "SILLA AZUL con patas metálicas")
        manifiesto = ds.crear_manifiesto(self.origen, self.procedural())
        self.escribir_manifiesto(manifiesto)
        return manifiesto

    def escribir_manifiesto(self, manifiesto: dict, carpeta: str | None = None) -> None:
        with open(os.path.join(carpeta or self.origen, ds.NOMBRE_MANIFIESTO), "w", encoding="utf-8") as f:
            json.dump(manifiesto, f, ensure_ascii=False)

    def importar_a(self, origen: str | None = None, **kwargs) -> dict:
        return ds.importar(origen or self.origen, **kwargs)

    def absoluto(self, resultado: dict) -> str:
        """La respuesta publica `destino` relativo (`datasets/lora/<id>/<digest>`); la prueba lo une a su volumen."""
        self.assertFalse(os.path.isabs(resultado["destino"]))
        return os.path.join(self.volumen, "AI", resultado["destino"])

    @staticmethod
    def huella(carpeta: str) -> str:
        """Huella bit a bit del árbol, para comprobar que el origen no cambia."""
        import hashlib
        h = hashlib.sha256()
        for raiz, dirs, ficheros in os.walk(carpeta):
            dirs.sort()
            for nombre in sorted(ficheros):
                ruta = os.path.join(raiz, nombre)
                h.update(os.path.relpath(ruta, carpeta).encode())
                with open(ruta, "rb") as f:
                    h.update(f.read())
        return h.hexdigest()


class ManifiestoV1Tests(_Base):
    """Tres imágenes sintéticas con captions UTF-8 producen un manifiesto que valida."""

    def test_tres_parejas_producen_un_manifiesto_que_valida(self):
        manifiesto = self.paquete_de_tres()
        self.assertEqual(manifiesto["schema_version"], "lora-dataset/1")
        self.assertEqual(manifiesto["task_type"], "texto_a_imagen")
        self.assertEqual([m["id"] for m in manifiesto["muestras"]], ["silla-01", "silla-02", "silla-03"])
        for muestra in manifiesto["muestras"]:
            self.assertEqual(muestra["caption"], f"samples/{muestra['id']}.txt")
            self.assertEqual(muestra["imagen"], f"samples/{muestra['id']}.png")
        self.assertTrue(ds.RE_SHA.fullmatch(manifiesto["digest"]))
        self.assertEqual(manifiesto["digest"], ds.digest_de(manifiesto))
        # El manifiesto escrito en disco valida el paquete completo, hashes incluidos.
        self.escribir_manifiesto(manifiesto)
        self.assertEqual(ds.validar_paquete(self.origen)["digest"], manifiesto["digest"])

    def test_declara_licencia_modelo_base_y_entrenador_exactos(self):
        manifiesto = self.paquete_de_tres()
        self.assertEqual(manifiesto["licencia"], {"spdx": "CC-BY-4.0", "rights_basis": "permiso_explicito"})
        self.assertEqual(manifiesto["modelo_base"]["licencia"], "Apache-2.0")
        self.assertEqual((manifiesto["entrenador"]["nombre"], manifiesto["entrenador"]["version"]),
                         ("mflux", "0.24.0"))

    def test_el_exif_y_los_metadatos_no_entran_en_el_hash(self):
        """Se sanea la copia importada antes de calcular su hash."""
        limpio = ds.inspeccionar_imagen(self.escribir("a.png", png()), ".png",
                                        ds.PERFILES[("mflux", "0.24.0")])
        sucio = ds.inspeccionar_imagen(self.escribir("b.png", png(metadatos=True)), ".png",
                                       ds.PERFILES[("mflux", "0.24.0")])
        self.assertEqual(limpio["sha256"], sucio["sha256"])
        self.assertNotIn(b"Persona Real", sucio["bytes_saneados"])
        self.assertNotIn(b"/Users/persona", sucio["bytes_saneados"])
        jpeg_limpio = ds.inspeccionar_imagen(self.escribir("c.jpg", jpeg(exif=False)), ".jpg",
                                             ds.PERFILES[("mflux", "0.24.0")])
        jpeg_sucio = ds.inspeccionar_imagen(self.escribir("d.jpg", jpeg(exif=True)), ".jpg",
                                            ds.PERFILES[("mflux", "0.24.0")])
        self.assertEqual(jpeg_limpio["sha256"], jpeg_sucio["sha256"])
        self.assertNotIn(b"/Users/persona", jpeg_sucio["bytes_saneados"])


class IdentidadTests(_Base):
    """Aceptación 2: mismo contenido ⇒ mismo digest; cambiar un campo semántico o los bytes ⇒ otro digest."""

    def test_el_orden_de_enumeracion_no_cambia_el_digest(self):
        manifiesto = self.paquete_de_tres()
        desordenado = dict(manifiesto, muestras=list(reversed(manifiesto["muestras"])))
        self.assertEqual(ds.digest_de(desordenado), manifiesto["digest"])
        # Y también al revés: el orden de las claves del JSON tampoco.
        reordenado = {k: manifiesto[k] for k in sorted(manifiesto)}
        self.assertEqual(ds.digest_de(reordenado), manifiesto["digest"])

    def test_variar_bytes_caption_licencia_o_revision_cambia_el_digest(self):
        base = self.paquete_de_tres()
        otra_imagen = self.escribir("silla-01.png", png(ancho=128, alto=96))
        base_otra = ds.crear_manifiesto(self.origen, self.procedural())
        self.assertNotEqual(base["digest"], base_otra["digest"], "cambiar los píxeles tiene que cambiar el digest")
        del otra_imagen

        self.pareja("silla-02", "otro texto completamente distinto")
        base_caption = ds.crear_manifiesto(self.origen, self.procedural())
        otro = ds.crear_manifiesto(self.origen, self.procedural(licencia="CC0-1.0", rights_basis="dominio_publico"))
        self.assertNotEqual(base_caption["digest"], otro["digest"], "cambiar la licencia cambia el digest")
        otra_revision = ds.crear_manifiesto(
            self.origen, self.procedural(modelo_base={**self.procedural()["modelo_base"], "revision": "c" * 40}))
        self.assertNotEqual(base_caption["digest"], otra_revision["digest"], "cambiar la revisión cambia el digest")

    def test_la_fecha_queda_fuera_de_la_identidad(self):
        """La fecha de creación va fuera de la identidad del contenido."""
        base = self.paquete_de_tres()
        otro = ds.crear_manifiesto(self.origen, self.procedural(creado="2027-01-31"))
        self.assertEqual(base["digest"], otro["digest"])
        self.assertEqual(otro["creado"], "2027-01-31")

    def test_normalizacion_nfc_estable(self):
        self.assertEqual(ds.normalizar_texto("cafe\u0301"), "café")
        self.assertEqual(ds.normalizar_texto("café"), "café")
        self.assertEqual(ds.sha256_json({"t": "cafe\u0301"}), ds.sha256_json({"t": "café"}))

    def test_un_digest_incorrecto_falla_cerrado(self):
        manifiesto = self.paquete_de_tres()
        self.escribir_manifiesto({**manifiesto, "digest": "sha256:" + "0" * 64})
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.validar_paquete(self.origen)
        self.assertEqual((c.exception.codigo, c.exception.campo), ("hash", "manifest.digest"))


class RechazosDelPaqueteTests(_Base):
    """Aceptación 3: parejas, captions, corrupción, extensión, límites, duplicados y hashes."""

    def _rechaza(self, codigo: str, *campos: str) -> contextlib.AbstractContextManager:
        contexto = self.assertRaises(ds.ErrorDataset)
        return contexto

    def _codigo(self, **cambios) -> str:
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural(**cambios))
        if campos := self._campos_esperados.get(self._testMethodName):
            self.assertIn(c.exception.campo, campos)
        return c.exception.codigo

    _campos_esperados: dict = {}

    def test_imagen_sin_caption(self):
        self.pareja("silla-01")
        self.escribir("silla-02.png", png())
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual((c.exception.codigo, c.exception.campo), ("pareja", "caption"))

    def test_caption_sin_imagen(self):
        self.pareja("silla-01")
        self.escribir("silla-02.txt", b"caption suelto")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual((c.exception.codigo, c.exception.campo), ("pareja", "imagen"))

    def test_caption_vacio(self):
        self.pareja("silla-01", "   ")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual((c.exception.codigo, c.exception.campo), ("vacio", "caption"))

    def test_caption_utf8_invalido(self):
        self.escribir("silla-01.png", png())
        self.escribir("silla-01.txt", b"\xff\xfe binario \x80")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual((c.exception.codigo, c.exception.campo), ("utf8", "caption"))

    def test_imagen_corrupta(self):
        self.escribir("silla-01.png", png()[:40])
        self.escribir("silla-01.txt", b"una silla")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertIn(c.exception.codigo, ("corrupta", "cabecera"))

    def test_extension_no_permitida(self):
        self.escribir("silla-01.gif", b"GIF89a" + b"\x00" * 40)
        self.escribir("silla-01.txt", b"una silla")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual((c.exception.codigo, c.exception.campo), ("extension", "samples.extension"))

    def test_dimensiones_excesivas(self):
        self.escribir("silla-01.png", png(ancho=4097, alto=64))
        self.escribir("silla-01.txt", b"una silla")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual((c.exception.codigo, c.exception.campo), ("dimensiones", "imagen"))

    def test_dimensiones_demasiado_pequenas(self):
        self.escribir("silla-01.png", png(ancho=32, alto=32))
        self.escribir("silla-01.txt", b"una silla")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual((c.exception.codigo, c.exception.campo), ("dimensiones", "imagen"))

    def test_tamano_excesivo(self):
        perfil = dict(ds.PERFILES[("mflux", "0.24.0")], max_bytes_imagen=64)
        with mock.patch.dict(ds.PERFILES, {("mflux", "0.24.0"): perfil}):
            self.escribir("silla-01.png", png())
            self.escribir("silla-01.txt", b"una silla")
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual((c.exception.codigo, c.exception.campo), ("tamano", "imagen"))

    def test_identificadores_y_nombres_duplicados(self):
        """Dos imágenes con el mismo nombre base (distinta extensión) son un identificador duplicado."""
        self.escribir("silla-01.png", png())
        self.escribir("silla-01.jpg", jpeg())
        self.escribir("silla-01.txt", b"una silla")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual((c.exception.codigo, c.exception.campo), ("duplicado", "samples.duplicado"))

    def test_hash_incorrecto_en_el_manifiesto(self):
        manifiesto = self.paquete_de_tres()
        roto = json.loads(json.dumps(manifiesto))
        roto["muestras"][0]["sha256_imagen"] = "sha256:" + "1" * 64
        roto["digest"] = ds.digest_de(roto)      # el digest cuadra con el manifiesto, pero no con los bytes
        self.escribir_manifiesto(roto)
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.validar_paquete(self.origen)
        self.assertEqual((c.exception.codigo, c.exception.campo),
                         ("hash", "manifest.muestras[0].sha256_imagen"))

    def test_hash_truncado(self):
        manifiesto = self.paquete_de_tres()
        roto = json.loads(json.dumps(manifiesto))
        roto["digest"] = roto["digest"][:32]
        self.escribir_manifiesto(roto)
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.validar_paquete(self.origen)
        self.assertEqual((c.exception.codigo, c.exception.campo), ("hash", "manifest.digest"))

    def test_manifiesto_con_esquema_desconocido(self):
        manifiesto = self.paquete_de_tres()
        self.escribir_manifiesto({**manifiesto, "schema_version": "lora-dataset/9"})
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.validar_paquete(self.origen)
        self.assertEqual((c.exception.codigo, c.exception.campo), ("esquema", "manifest.schema_version"))

    def test_manifiesto_incompatible_por_tarea(self):
        manifiesto = self.paquete_de_tres()
        self.escribir_manifiesto({**manifiesto, "task_type": "imagen_a_imagen"})
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.validar_paquete(self.origen)
        self.assertEqual(c.exception.codigo, "tarea")

    def test_entrenador_fuera_de_la_allowlist(self):
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural(
                entrenador={"nombre": "simpletuner", "version": "5.0.0", "perfil": "flux2-klein-base-4b"}))
        self.assertEqual(c.exception.codigo, "entrenador")

    def test_propiedad_adicional_en_el_manifiesto(self):
        manifiesto = self.paquete_de_tres()
        self.escribir_manifiesto({**manifiesto, "comentario": "campo inventado"})
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.validar_paquete(self.origen)
        self.assertEqual((c.exception.codigo, c.exception.campo), ("adicional", "manifest.adicional"))

    def test_json_invalido_en_el_manifiesto(self):
        with open(os.path.join(self.origen, ds.NOMBRE_MANIFIESTO), "w", encoding="utf-8") as f:
            f.write("{ no es json")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.validar_paquete(self.origen)
        self.assertEqual((c.exception.codigo, c.exception.campo), ("json", "manifest.json"))


class RechazosDePrivacidadYFormaTests(_Base):
    """Aceptación 4: enlaces, rutas, archivos especiales, cabecera falsa y licencias."""

    def test_symlink_en_la_muestra(self):
        real = self.escribir("real.png", png())
        os.symlink(real, os.path.join(self.origen, ds.CARPETA_MUESTRAS, "silla-01.png"))
        self.escribir("silla-01.txt", b"una silla")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual(c.exception.codigo, "enlace")

    def test_enlace_simbolico_de_la_carpeta_samples(self):
        otro = os.path.join(self.dir, "otro-samples")
        os.makedirs(otro)
        shutil.rmtree(os.path.join(self.origen, ds.CARPETA_MUESTRAS))
        os.symlink(otro, os.path.join(self.origen, ds.CARPETA_MUESTRAS))
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual(c.exception.codigo, "falta")

    def test_ruta_absoluta_y_traversal_en_el_manifiesto(self):
        manifiesto = self.paquete_de_tres()
        for malo in ("/etc/passwd", "../fuera.png", "samples/../../fuera.png", "samples\\..\\fuera.png"):
            roto = json.loads(json.dumps(manifiesto))
            roto["muestras"][0]["imagen"] = malo
            self.escribir_manifiesto(roto)
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.validar_paquete(self.origen)
            self.assertIn(c.exception.codigo, ("ruta", "pareja", "extension"), malo)

    def test_archivo_oculto_no_permitido(self):
        self.escribir(".oculto.png", png())
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual(c.exception.codigo, "oculto")

    def test_archivo_especial(self):
        os.mkfifo(os.path.join(self.origen, ds.CARPETA_MUESTRAS, "silla-01.png"))
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual(c.exception.codigo, "especial")

    def test_cabecera_falsa_con_extension_valida(self):
        """Un `.jpg` con bytes de PNG: la cabecera tiene que coincidir con la extensión."""
        self.escribir("silla-01.jpg", png())
        self.escribir("silla-01.txt", b"una silla")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual(c.exception.codigo, "cabecera")

    def test_licencia_ausente(self):
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural(licencia=""))
        self.assertEqual((c.exception.codigo, c.exception.campo), ("licencia", "procedencia.licencia"))

    def test_licencia_desconocida(self):
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural(licencia="la de internet"))
        self.assertEqual(c.exception.codigo, "licencia")

    def test_licencia_de_muestra_contradictoria(self):
        manifiesto = self.paquete_de_tres()
        roto = json.loads(json.dumps(manifiesto))
        roto["muestras"][0]["licencia"] = "MIT"      # el dataset declara CC-BY-4.0
        roto["digest"] = ds.digest_de(roto)
        self.escribir_manifiesto(roto)
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.validar_paquete(self.origen)
        self.assertEqual((c.exception.codigo, c.exception.campo), ("licencia", "manifest.muestras[0].licencia"))

    def test_derechos_no_admitidos(self):
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural(rights_basis="porque estaba en internet"))
        self.assertEqual(c.exception.codigo, "derechos")

    def test_caption_con_ruta_personal_o_secreto_se_rechaza_redactado(self):
        ruta_personal = "/Users/persona/Documentos/foto.png"
        self.pareja("silla-01", f"mira {ruta_personal}")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual(c.exception.codigo, "ruta_personal")
        self.assertNotIn(ruta_personal, str(c.exception))
        self.assertNotIn("/Users/persona", json.dumps(c.exception.como_dict(), ensure_ascii=False))

    def test_caption_con_secreto_se_rechaza_redactado(self):
        secreto = "sk-" + "a" * 24
        self.pareja("silla-01", f"usa la clave {secreto}")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual(c.exception.codigo, "secreto")
        self.assertNotIn("sk-", json.dumps(c.exception.como_dict(), ensure_ascii=False))

    def test_caption_con_referencia_remota(self):
        self.pareja("silla-01", "ver https://ejemplo.example/foto")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual(c.exception.codigo, "referencia_remota")


class DestinoVerificadoTests(_Base):
    """Aceptación 5: sin volumen válido no se escribe nada y no hay destino de reserva."""

    def _volumen(self, estado: str, *, motivo: str | None = None, raiz: str | None = None):
        """Dobla la verificación de volumen y la raíz de datasets, sin tocar ningún montaje real."""
        veredicto = {"estado": estado, "raiz": None, "punto": None, "motivo": motivo}
        if estado == almacenamiento_config.CONECTADO:
            veredicto.update(raiz=self.destinos, punto=self.destinos)
        return mock.patch.multiple(
            almacenamiento_config,
            verificar_volumen=mock.Mock(return_value=veredicto),
            cargar=mock.Mock(return_value={"version": 1, "adicionales": [
                {"tipos": ["datasets"], "volumen": self.asignacion}]}),
            raiz_modelos_biblioteca=mock.Mock(return_value=os.path.join(self.volumen, "AI")),
        )

    def test_sin_volumen_configurado_falla_cerrado(self):
        with mock.patch.object(almacenamiento_config, "cargar", lambda: {"version": 1}):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.raiz_de_datasets()
        self.assertEqual((c.exception.codigo, c.exception.campo), ("destino", "almacenamiento"))

    def test_volumen_desmontado_no_escribe_nada(self):
        self.paquete_de_tres()
        antes = sorted(os.listdir(self.destinos))
        with self._volumen(almacenamiento_config.NO_CONECTADO, motivo="no está montado"):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "destino")
        self.assertIn("no hay destino de reserva", str(c.exception))
        self.assertEqual(sorted(os.listdir(self.destinos)), antes)

    def test_identidad_distinta_no_escribe_nada(self):
        self.paquete_de_tres()
        with self._volumen(almacenamiento_config.SIN_VERIFICAR, motivo="hay otro volumen en su lugar"):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "destino")
        self.assertEqual(os.listdir(self.destinos), [])

    def test_volumen_lleno_no_escribe_nada(self):
        self.paquete_de_tres()
        with self._volumen(almacenamiento_config.CONECTADO), \
                mock.patch.object(ds.espacio, "comprobar", side_effect=RuntimeError("no hay espacio suficiente")):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "espacio")
        self.assertEqual(os.listdir(self.destinos), [])

    def test_raiz_fuera_del_volumen_verificado_se_rechaza(self):
        """La raíz tiene que colgar del volumen cuya identidad se verificó."""
        otro = os.path.join(self.dir, "otro")
        os.makedirs(otro)
        veredicto = {"estado": almacenamiento_config.CONECTADO, "raiz": otro, "punto": otro, "motivo": None}
        with mock.patch.multiple(
                almacenamiento_config,
                verificar_volumen=mock.Mock(return_value=veredicto),
                cargar=mock.Mock(return_value={"version": 1, "troncal": {}}),
                raiz_modelos_biblioteca=mock.Mock(return_value=self.destinos)):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.raiz_de_datasets()
        self.assertEqual(c.exception.codigo, "destino")

    def _sin_finales(self) -> list[str]:
        """Carpetas `<dataset_id>/<digest>` publicadas bajo la raíz de pruebas (no staging)."""
        finales = []
        for ident in sorted(os.listdir(self.destinos)):
            carpeta = os.path.join(self.destinos, ident)
            if ident.startswith(".") or not os.path.isdir(carpeta):
                continue
            finales += [os.path.join(carpeta, d) for d in sorted(os.listdir(carpeta))
                        if not d.startswith(".") and os.path.isdir(os.path.join(carpeta, d))]
        return finales

    def test_no_hay_reserva_en_el_home_ni_en_tmp(self):
        self.paquete_de_tres()
        with self._volumen(almacenamiento_config.NO_CONECTADO, motivo="no responde"):
            with self.assertRaises(ds.ErrorDataset):
                ds.importar(self.origen)
        self.assertFalse(os.path.exists(os.path.join(os.path.expanduser("~"), "AI", "datasets")))

    def test_la_api_no_admite_una_raiz_inyectada(self):
        """Destino arbitrario: `importar` no acepta una raíz y siempre pasa por la raíz verificada."""
        import inspect
        self.assertNotIn("destino_raiz", inspect.signature(ds.importar).parameters)
        self.paquete_de_tres()
        otro = os.path.join(self.dir, "arbitrario")
        os.makedirs(otro)
        with self.assertRaises(TypeError):
            ds.importar(self.origen, destino_raiz=otro)
        # Con el router fallando no se escribe nada en ningún sitio, tampoco en la carpeta «sugerida».
        with mock.patch.object(ds, "raiz_de_datasets", side_effect=ds.ErrorDataset("destino", "almacenamiento")):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "destino")
        self.assertEqual(self._sin_finales(), [])
        self.assertEqual(os.listdir(otro), [])

    def test_solo_troncal_sin_asignacion_de_datasets_no_es_destino(self):
        """Disco interno: sin asignación explícita de `datasets` no se cae al troncal (que puede ser `/`)."""
        self.paquete_de_tres()
        troncal = {"version": 1, "troncal": {"ruta": self.volumen, "uuid": "uuid-de-prueba"}}
        with mock.patch.object(almacenamiento_config, "cargar", mock.Mock(return_value=troncal)):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual((c.exception.codigo, c.exception.campo), ("destino", "almacenamiento"))
        self.assertEqual(self._sin_finales(), [])

    def test_el_disco_del_mac_vale_si_la_persona_lo_asigna_a_los_datasets(self):
        """Un Mac sin discos externos también entrena. Si la raíz deriva a otra carpeta del disco, se rechaza."""
        veredicto = {"estado": almacenamiento_config.CONECTADO, "raiz": "/", "punto": "/", "motivo": None}
        propia = str(almacenamiento_config.raiz_modelos("/"))
        for raiz, vale in ((propia, True), (str(almacenamiento_config.carpeta_personal()), False), ("/tmp/AI", False)):
            with self.subTest(vale=vale, raiz=os.path.basename(raiz)), \
                    mock.patch.object(ds, "_en_disco_interno_o_temporal", EN_DISCO_INTERNO_REAL), \
                    mock.patch.object(almacenamiento_config, "cargar", mock.Mock(return_value={
                        "adicionales": [{"tipos": ["datasets"], "volumen": self.asignacion}]})), \
                    mock.patch.object(almacenamiento_config, "verificar_volumen", mock.Mock(return_value=veredicto)), \
                    mock.patch.object(almacenamiento_config, "raiz_modelos_biblioteca", mock.Mock(return_value=raiz)):
                if vale:
                    self.assertTrue(ds.raiz_de_datasets().startswith(propia + "/"))
                else:
                    with self.assertRaises(ds.ErrorDataset) as c:
                        ds.raiz_de_datasets()
                    self.assertEqual(c.exception.codigo, "destino")

    def test_volumen_en_el_disco_interno_se_rechaza_con_la_comprobacion_real(self):
        """Disco interno: el volumen de datos del sistema, el HOME y los temporales nunca son destino.

        Sin el doble: el sandbox de la prueba está en el disco interno, así que la comprobación real lo rechaza.
        """
        self.assertTrue(EN_DISCO_INTERNO_REAL(self.destinos, self.volumen))
        self.assertTrue(EN_DISCO_INTERNO_REAL("/System/Volumes/Data/Users/x/AI/datasets/lora",
                                              "/System/Volumes/Data"))
        self.assertTrue(EN_DISCO_INTERNO_REAL("/private/tmp/AI/datasets/lora", "/private/tmp"))
        casa = str(almacenamiento_config.carpeta_personal())
        self.assertTrue(EN_DISCO_INTERNO_REAL(os.path.join(casa, "Brida", "AI", "datasets", "lora"), "/"))
        # Un punto que no se puede leer cuenta como interno (falla cerrado).
        self.assertTrue(EN_DISCO_INTERNO_REAL("/Volumes/no-existe-r425/AI/datasets/lora", "/Volumes/no-existe-r425"))
        self.paquete_de_tres()
        with mock.patch.object(ds, "_en_disco_interno_o_temporal", EN_DISCO_INTERNO_REAL):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "destino")
        self.assertEqual(self._sin_finales(), [])

    def test_raiz_no_escribible_falla_tipado_y_sin_rutas(self):
        """Negativo no cubierto: raíz no escribible ⇒ error tipado, sin ruta absoluta y sin restos."""
        self.paquete_de_tres()
        os.chmod(self.destinos, 0o500)
        self.addCleanup(os.chmod, self.destinos, 0o700)
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.importar(self.origen)
        self.assertEqual((c.exception.codigo, c.exception.campo), ("escritura", "destino"))
        texto = json.dumps(c.exception.como_dict(), ensure_ascii=False) + str(c.exception)
        self.assertNotIn(self.dir, texto)
        os.chmod(self.destinos, 0o700)
        self.assertEqual(os.listdir(self.destinos), [])


class ImportacionTests(_Base):
    """Aceptación 6 y 7: staging propio, cancelación en cada fase, origen intacto y reanudación."""

    def test_importa_y_el_paquete_destino_valida(self):
        manifiesto = self.paquete_de_tres()
        resultado = self.importar_a()
        self.assertEqual(resultado["estado"], "importado")
        self.assertEqual(resultado["muestras"], 3)
        self.assertEqual(resultado["destino"],
                         "datasets/lora/sillas-azules/" + manifiesto["digest"].split(":", 1)[1])
        final = self.absoluto(resultado)
        self.assertEqual(ds.validar_paquete(final)["digest"], manifiesto["digest"])
        # El EXIF saneado no viaja al destino.
        for nombre in os.listdir(os.path.join(final, ds.CARPETA_MUESTRAS)):
            with open(os.path.join(final, ds.CARPETA_MUESTRAS, nombre), "rb") as f:
                self.assertNotIn(b"/Users/persona", f.read())
        # Sin staging suelto ni marca de reserva.
        self.assertEqual([n for n in os.listdir(os.path.dirname(final)) if ".staging" in n], [])
        self.assertFalse(os.path.exists(os.path.join(final, ds.NOMBRE_RESERVA)))

    def test_reimportar_el_mismo_contenido_es_ya_importado(self):
        self.paquete_de_tres()
        primero = self.importar_a()
        segundo = self.importar_a()
        self.assertEqual(segundo["estado"], "ya_importado")
        self.assertEqual(segundo["digest"], primero["digest"])

    def test_un_destino_ocupado_con_otro_contenido_es_conflicto(self):
        """Nunca se sobrescribe un dataset existente que no coincide."""
        manifiesto = self.paquete_de_tres()
        resultado = self.importar_a()
        with open(os.path.join(self.absoluto(resultado), ds.NOMBRE_MANIFIESTO), "w", encoding="utf-8") as f:
            json.dump({**manifiesto, "digest": "sha256:" + "9" * 64}, f)
        with self.assertRaises(ds.ErrorDataset) as c:
            self.importar_a()
        self.assertEqual((c.exception.codigo, c.exception.campo), ("existe", "destino"))

    def test_cancelar_antes_durante_y_despues_limpia_solo_su_staging(self):
        self.paquete_de_tres()
        original = self.huella(self.origen)
        previo = self.importar_a()          # un dataset final previo, que no puede cambiar
        previo_huella = self.huella(self.absoluto(previo))
        for fase in ("antes_de_empezar", "antes_de_copiar", "despues_de_copiar", "antes_del_manifiesto"):
            with self.subTest(fase=fase):
                def cancelar(actual, *_, objetivo=fase):
                    if actual == objetivo:
                        raise ds.ErrorDataset("cancelado", "trabajo", "cancelado por la prueba")
                otro = os.path.join(self.dir, f"origen-{fase}")
                shutil.copytree(self.origen, otro)
                # Otro contenido (y por tanto otro digest): si no, la reimportación sería «ya_importado» y no
                # llegaría a la fase que se quiere cancelar.
                with open(os.path.join(otro, ds.CARPETA_MUESTRAS, "silla-01.txt"), "w", encoding="utf-8") as f:
                    f.write("un caption distinto para esta copia")
                self.escribir_manifiesto(ds.crear_manifiesto(otro, self.procedural()), otro)
                huella_otro = self.huella(otro)
                with self.assertRaises(ds.ErrorDataset) as c:
                    self.importar_a(otro, cancelar=cancelar)
                self.assertEqual(c.exception.codigo, "cancelado")
                # Solo se retira el staging propio; el dataset previo y el origen no cambian.
                self.assertEqual(self._stagings_sueltos(), [], fase)
                self.assertEqual(self.huella(self.absoluto(previo)), previo_huella, fase)
                self.assertEqual(self.huella(otro), huella_otro, "el origen no se toca")
                self.assertEqual(self.huella(self.origen), original)

    def test_otro_trabajo_publica_el_destino_durante_la_copia(self):
        """Carrera: un destino VACÍO creado por otro trabajo justo antes de publicar no se reemplaza.

        En macOS `rename` de un directorio sustituye un directorio destino vacío, así que una promoción por
        renombrado lo pisaría. Se crea el hueco vacío justo antes de la operación que publica (`mkdir` o
        `rename` sobre `<id>/<digest>`): la importación tiene que fallar con `existe` y dejar lo ajeno intacto.
        """
        self.paquete_de_tres()
        mkdir_real, rename_real = os.mkdir, os.rename
        ajeno = []

        def publicar_ajeno(destino):
            if not ajeno and len(os.path.basename(destino)) == 64:
                mkdir_real(destino, 0o700)
                ajeno.append((destino, os.stat(destino).st_ino))

        def mkdir_con_carrera(ruta, *args, **kwargs):
            publicar_ajeno(os.fspath(ruta))
            return mkdir_real(ruta, *args, **kwargs)

        def rename_con_carrera(origen, destino, *args, **kwargs):
            publicar_ajeno(os.fspath(destino))
            return rename_real(origen, destino, *args, **kwargs)

        with mock.patch.object(ds.os, "mkdir", mkdir_con_carrera), \
                mock.patch.object(ds.os, "rename", rename_con_carrera):
            with self.assertRaises(ds.ErrorDataset) as c:
                self.importar_a()
        self.assertEqual((c.exception.codigo, c.exception.campo), ("existe", "destino"))
        self.assertEqual(len(ajeno), 1, "la carrera tiene que haberse producido")
        destino, inodo = ajeno[0]
        self.assertTrue(os.path.isdir(destino))
        self.assertEqual(os.stat(destino).st_ino, inodo, "el directorio ajeno no se reemplaza")
        self.assertEqual(os.listdir(destino), [], "y no se escribe nada dentro")
        self.assertEqual(self._stagings_sueltos(), [], "el staging propio se retira")

    def test_la_misma_importacion_concurrente_ya_publicada_es_ya_importado(self):
        """Si el otro trabajo publicó exactamente el mismo contenido, el perdedor informa `ya_importado`."""
        self.paquete_de_tres()
        mkdir_real = os.mkdir
        publicado = []

        def mkdir_con_ganador(ruta, *args, **kwargs):
            ruta = os.fspath(ruta)
            if not publicado and len(os.path.basename(ruta)) == 64:
                publicado.append(ruta)
                shutil.copytree(self.origen, ruta, ignore=shutil.ignore_patterns(ds.NOMBRE_PROCEDENCIA))
            return mkdir_real(ruta, *args, **kwargs)

        with mock.patch.object(ds.os, "mkdir", mkdir_con_ganador):
            resultado = self.importar_a()
        self.assertEqual(resultado["estado"], "ya_importado")
        self.assertEqual(self._stagings_sueltos(), [])

    def test_la_promocion_comprueba_el_renombrado(self):
        """SMB/Thunderbolt no se da por atómico; se comprueba que el renombrado dejó el dataset.

        Se dobla el renombrado para que «funcione» dejando el staging en su sitio: la importación tiene que
        detectarlo, retirar su staging y no devolver un dataset parcial como válido.
        """
        self.paquete_de_tres()
        with mock.patch.object(ds.os, "rename", lambda origen, destino: None):
            with self.assertRaises(ds.ErrorDataset) as c:
                self.importar_a()
        self.assertEqual((c.exception.codigo, c.exception.campo), ("promocion", "destino"))
        self.assertEqual(self._datasets_finales(), [])
        self.assertEqual(self._stagings_sueltos(), [], "el staging propio se retira aunque el renombrado falle")

    def test_un_corte_a_medias_no_deja_un_dataset_parcial_valido(self):
        """Un corte en la copia deja estado recuperable y no un dataset parcial que parezca válido."""
        self.paquete_de_tres()

        def cortar(fase):
            if fase == "despues_de_copiar":
                raise KeyboardInterrupt("corte simulado")

        with self.assertRaises(KeyboardInterrupt):
            self.importar_a(cancelar=cortar)
        self.assertEqual(self._datasets_finales(), [], "no puede quedar un dataset parcial en el destino")
        self.assertEqual(self._stagings_sueltos(), [])
        # Y la importación siguiente, sin corte, termina bien: el estado es recuperable.
        self.assertEqual(self.importar_a()["estado"], "importado")
        self.assertEqual(len(self._datasets_finales()), 1)

    def test_una_segunda_importacion_concurrente_no_se_toca(self):
        """Un staging ajeno ya presente no se borra al fallar la importación propia."""
        self.paquete_de_tres()
        os.makedirs(os.path.join(self.destinos, "sillas-azules"), exist_ok=True)
        ajeno = os.path.join(self.destinos, "sillas-azules", ".sillas-azules.ajeno.staging")
        os.makedirs(os.path.join(ajeno, ds.CARPETA_MUESTRAS))
        with open(os.path.join(ajeno, "testigo"), "w", encoding="utf-8") as f:
            f.write("de otro trabajo")

        def cortar(fase):
            if fase == "antes_del_manifiesto":
                raise ds.ErrorDataset("cancelado", "trabajo", "cancelado")

        with self.assertRaises(ds.ErrorDataset):
            self.importar_a(cancelar=cortar)
        self.assertTrue(os.path.isfile(os.path.join(ajeno, "testigo")), "el staging ajeno no se toca")

    def _stagings_sueltos(self) -> list[str]:
        """Staging directories que hayan quedado bajo la raíz de datasets."""
        return sorted(os.path.join(raiz, nombre) for raiz, dirs, _ in os.walk(self.destinos)
                      for nombre in dirs if nombre.startswith(".") and nombre.endswith(".staging"))

    def _datasets_finales(self) -> list[str]:
        """Carpetas `<dataset_id>/<digest>` publicadas: la unidad mínima que cuenta como dataset."""
        finales = []
        for ident in sorted(os.listdir(self.destinos)):
            carpeta = os.path.join(self.destinos, ident)
            if not os.path.isdir(carpeta) or ident.startswith("."):
                continue
            for digest in sorted(os.listdir(carpeta)):
                if not digest.startswith(".") and os.path.isdir(os.path.join(carpeta, digest)):
                    finales.append(os.path.join(carpeta, digest))
        return finales

    def test_sin_manifiesto_pero_con_procedencia_lo_crea_y_lo_escribe(self):
        self.paquete_de_tres()
        with open(os.path.join(self.origen, ds.NOMBRE_PROCEDENCIA), "w", encoding="utf-8") as f:
            json.dump(self.procedural(), f)
        os.unlink(os.path.join(self.origen, ds.NOMBRE_MANIFIESTO))
        resultado = self.importar_a()
        self.assertTrue(os.path.isfile(os.path.join(self.absoluto(resultado), ds.NOMBRE_MANIFIESTO)))
        self.assertFalse(os.path.exists(os.path.join(self.absoluto(resultado), ds.NOMBRE_PROCEDENCIA)))

    def test_origen_sin_procedencia_ni_manifiesto(self):
        self.paquete_de_tres()
        os.unlink(os.path.join(self.origen, ds.NOMBRE_MANIFIESTO))
        with self.assertRaises(ds.ErrorDataset) as c:
            self.importar_a()
        self.assertEqual((c.exception.codigo, c.exception.campo), ("falta", "procedencia.json"))


class RedaccionTests(_Base):
    """Aceptación 8: ningún mensaje ni estado reproduce caption, ruta local ni literal sensible."""

    def test_el_estado_no_publica_captions_ni_rutas_de_origen(self):
        self.paquete_de_tres()
        self.importar_a()
        with mock.patch.object(ds, "raiz_de_datasets", lambda: self.destinos):
            informe = ds.estado()
        texto = json.dumps(informe, ensure_ascii=False)
        self.assertEqual(informe["estado"], "ok")
        self.assertNotIn("una silla azul", texto)
        self.assertNotIn(self.origen, texto)
        self.assertNotIn("Persona", texto)
        self.assertTrue(any(d["dataset_id"] == "sillas-azules" for d in informe["datasets"]))

    def test_un_paquete_invalido_en_el_destino_se_informa_sin_replicarlo(self):
        os.makedirs(os.path.join(self.destinos, "roto", "a" * 64))
        with open(os.path.join(self.destinos, "roto", "a" * 64, "manifest.json"), "w", encoding="utf-8") as f:
            f.write('{"caption": "texto privado del usuario"}')
        # Nombres de carpeta sin forma de identificador (podrían ser datos del usuario) no se publican.
        os.makedirs(os.path.join(self.destinos, "Fotos de Persona Real", "a" * 64))
        os.makedirs(os.path.join(self.destinos, "roto", "nombre privado"))
        informe = ds.estado()
        texto = json.dumps(informe, ensure_ascii=False)
        self.assertNotIn("texto privado del usuario", texto)
        self.assertNotIn("Persona Real", texto)
        self.assertNotIn("nombre privado", texto)
        self.assertEqual([(d["dataset_id"], d["estado"]) for d in informe["datasets"]], [("roto", "invalido")])


class CliTests(_Base):
    """La vía real del contrato: `python3.12 -m gestor_modelos.datasets_lora … --json`."""

    def _correr(self, argv, stdin: str = ""):
        salida = io.StringIO()
        with contextlib.redirect_stdout(salida):
            codigo = ds.main(argv, io.StringIO(stdin))
        return codigo, json.loads(salida.getvalue())

    def test_validar_por_cli(self):
        manifiesto = self.paquete_de_tres()
        self.escribir_manifiesto(manifiesto)
        codigo, salida = self._correr(["validar", self.origen, "--json"])
        self.assertEqual((codigo, salida["estado"], salida["muestras"]), (0, "ok", 3))

    def test_validar_invalido_sale_con_1_y_diagnostico_redactado(self):
        self.pareja("silla-01", "/Users/persona/foto.png")
        codigo, salida = self._correr(["validar", self.origen, "--json"])
        self.assertEqual((codigo, salida["estado"]), (1, "error"))
        self.assertNotIn("persona", json.dumps(salida, ensure_ascii=False))

    def test_importar_por_cli(self):
        self.paquete_de_tres()
        with mock.patch.object(ds, "importar", lambda origen: {"estado": "importado", "destino": "/x",
                                                              "digest": "sha256:" + "a" * 64, "muestras": 3}):
            codigo, salida = self._correr(["importar", "--json-stdin"], json.dumps({"origen": self.origen}))
        self.assertEqual((codigo, salida["estado"]), (0, "importado"))

    def test_importar_rechaza_otras_claves(self):
        codigo, salida = self._correr(["importar", "--json-stdin"],
                                      json.dumps({"origen": self.origen, "destino": "/otro"}))
        self.assertEqual((codigo, salida["error"]["codigo"]), (1, "entrada"))

    def test_estado_por_cli(self):
        codigo, salida = self._correr(["estado", "--json"])
        self.assertEqual(codigo, 0)
        self.assertIn(salida["estado"], ("ok", "error"))


# ── Un caso por fallo corregido ──────────
def _segmento(marcador: int, carga: bytes) -> bytes:
    return bytes([0xFF, marcador]) + struct.pack(">H", len(carga) + 2) + carga


def jpeg_con_metadatos() -> bytes:
    """El JPEG mínimo con IPTC (APP13), ICC (APP2), comentario, miniatura JFXX y datos detrás del fin de imagen."""
    limpio = jpeg(exif=False)
    soi_jfif = limpio[:20]                       # SOI + APP0 JFIF de 16 bytes sin miniatura
    resto = limpio[20:]
    extra = (_segmento(0xED, b"Photoshop 3.0\x008BIM\x04\x04 IPTC By-line: Persona Real")
             + _segmento(0xE2, b"ICC_PROFILE\x00\x01\x01 cprt Persona Real desc /Users/persona")
             + _segmento(0xFE, b"comentario de Persona Real")
             + _segmento(0xE0, b"JFXX\x00\x10 miniatura de Persona Real"))
    return soi_jfif + extra + resto + b"ARCHIVO OCULTO DE Persona Real"


def png_con_icc() -> bytes:
    """PNG cuyo perfil ICC (`iCCP`) lleva texto del autor en `desc`/`cprt`."""
    base = png()
    perfil = b"perfil\x00\x00" + zlib.compress(b"desc Persona Real cprt (c) Persona Real /Users/persona")
    return base[:33] + _chunk(b"iCCP", perfil) + base[33:]


class SaneadoDeMetadatosTests(_Base):
    """EXIF de JPEG: APP13/IPTC, APP2/ICC, comentarios, miniaturas y colas tras EOI no entran en la copia."""

    PERFIL = ds.PERFILES[("mflux", "0.24.0")]

    def test_jpeg_sin_iptc_icc_comentario_miniatura_ni_cola(self):
        limpio = ds.inspeccionar_imagen(self.escribir("a.jpg", jpeg(exif=False)), ".jpg", self.PERFIL)
        sucio = ds.inspeccionar_imagen(self.escribir("b.jpg", jpeg_con_metadatos()), ".jpg", self.PERFIL)
        self.assertNotIn(b"Persona Real", sucio["bytes_saneados"])
        self.assertNotIn(b"/Users/persona", sucio["bytes_saneados"])
        self.assertNotIn(b"8BIM", sucio["bytes_saneados"])
        self.assertTrue(sucio["bytes_saneados"].endswith(b"\xff\xd9"))
        self.assertEqual(sucio["sha256"], limpio["sha256"], "los metadatos no pueden cambiar la identidad")
        self.assertEqual((sucio["ancho"], sucio["alto"]), (96, 96))

    def test_png_sin_perfil_icc_con_texto(self):
        limpio = ds.inspeccionar_imagen(self.escribir("a.png", png()), ".png", self.PERFIL)
        sucio = ds.inspeccionar_imagen(self.escribir("b.png", png_con_icc()), ".png", self.PERFIL)
        self.assertNotIn(b"iCCP", sucio["bytes_saneados"])
        self.assertEqual(sucio["sha256"], limpio["sha256"])

    def test_la_copia_importada_no_lleva_metadatos(self):
        self.pareja("silla-01", extension=".jpg", datos=jpeg_con_metadatos())
        self.escribir_manifiesto(ds.crear_manifiesto(self.origen, self.procedural()))
        final = self.absoluto(self.importar_a())
        with open(os.path.join(final, ds.CARPETA_MUESTRAS, "silla-01.jpg"), "rb") as f:
            self.assertNotIn(b"Persona Real", f.read())
        with open(os.path.join(self.origen, ds.CARPETA_MUESTRAS, "silla-01.jpg"), "rb") as f:
            self.assertEqual(f.read(), jpeg_con_metadatos(), "el original no se toca")


class LicenciaYProcedenciaTests(_Base):
    """LicenseRef y procedencia: documento obligatorio y verificable; licencia, derechos y procedencia por
    muestra, dentro del digest."""

    def _documento(self, texto: bytes = b"Licencia de prueba: uso para entrenar permitido.") -> None:
        os.makedirs(os.path.join(self.origen, ds.CARPETA_LICENCIAS), exist_ok=True)
        with open(os.path.join(self.origen, ds.CARPETA_LICENCIAS, "propia.txt"), "wb") as f:
            f.write(texto)

    def test_license_ref_sin_documento_se_rechaza(self):
        self.pareja("silla-01")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural(licencia="LicenseRef-SinDocumento"))
        self.assertEqual((c.exception.codigo, c.exception.campo), ("licencia", "procedencia.licencia_documento"))

    def test_license_ref_con_documento_ausente_del_paquete_se_rechaza(self):
        self.pareja("silla-01")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural(licencia="LicenseRef-Propia",
                                                             licencia_documento="licenses/propia.txt"))
        self.assertEqual((c.exception.codigo, c.exception.campo), ("falta", "licencia.documento"))

    def test_manifiesto_con_license_ref_sin_documento_no_valida(self):
        self.pareja("silla-01")
        self._documento()
        manifiesto = ds.crear_manifiesto(self.origen, self.procedural(licencia="LicenseRef-Propia",
                                                                      licencia_documento="licenses/propia.txt"))
        roto = json.loads(json.dumps(manifiesto))
        del roto["licencia"]["documento"]
        roto["digest"] = ds.digest_de(roto)
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.validar_manifiesto(roto)
        self.assertEqual((c.exception.codigo, c.exception.campo), ("licencia", "manifest.licencia.documento"))

    def test_license_ref_con_documento_se_importa_y_se_verifica(self):
        self.pareja("silla-01")
        self._documento()
        manifiesto = ds.crear_manifiesto(self.origen, self.procedural(licencia="LicenseRef-Propia",
                                                                      licencia_documento="licenses/propia.txt"))
        self.assertEqual(manifiesto["licencia"]["documento"]["ruta"], "licenses/propia.txt")
        self.escribir_manifiesto(manifiesto)
        final = self.absoluto(self.importar_a())
        self.assertTrue(os.path.isfile(os.path.join(final, "licenses", "propia.txt")))
        self.assertEqual(ds.validar_paquete(final)["digest"], manifiesto["digest"])
        # Cambiar el documento después invalida el paquete: el documento forma parte de lo verificado.
        self._documento(b"otra licencia distinta")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.validar_paquete(self.origen)
        self.assertEqual(c.exception.codigo, "hash")
        # Y el documento entra en la identidad.
        otro = ds.crear_manifiesto(self.origen, self.procedural(licencia="LicenseRef-Propia",
                                                                licencia_documento="licenses/propia.txt"))
        self.assertNotEqual(otro["digest"], manifiesto["digest"])

    def test_procedencia_y_derechos_por_muestra_se_conservan_y_cambian_el_digest(self):
        self.pareja("silla-01")
        self.pareja("silla-02", "otra silla")
        declaradas = {"silla-02": {"rights_basis": "propiedad", "licencia": "CC0-1.0",
                                   "procedencia": {"origen": "encargo", "referencia": "lote-7"}}}
        manifiesto = ds.crear_manifiesto(self.origen, self.procedural(muestras=declaradas))
        por_id = {m["id"]: m for m in manifiesto["muestras"]}
        self.assertEqual(por_id["silla-01"]["procedencia"], {"origen": "propia", "referencia": None})
        self.assertEqual(por_id["silla-01"]["rights_basis"], "permiso_explicito")
        self.assertEqual(por_id["silla-02"]["procedencia"], {"origen": "encargo", "referencia": "lote-7"})
        self.assertEqual((por_id["silla-02"]["rights_basis"], por_id["silla-02"]["licencia"]),
                         ("propiedad", "CC0-1.0"))
        otra = {"silla-02": {**declaradas["silla-02"], "procedencia": {"origen": "encargo", "referencia": "lote-8"}}}
        self.assertNotEqual(ds.crear_manifiesto(self.origen, self.procedural(muestras=otra))["digest"],
                            manifiesto["digest"], "la procedencia de una sola muestra entra en la identidad")

    def test_procedencia_ausente_o_personal_se_rechaza(self):
        self.pareja("silla-01")
        datos = self.procedural()
        del datos["procedencia"]
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, datos)
        self.assertEqual(c.exception.codigo, "requerida")
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural(
                procedencia={"origen": "propia", "referencia": "/Users/alguien-xyz/fotos"}))
        self.assertEqual(c.exception.codigo, "ruta_personal")
        self.assertNotIn("alguien-xyz", json.dumps(c.exception.como_dict(), ensure_ascii=False))
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural(procedencia={"origen": "internet", "referencia": None}))
        self.assertEqual(c.exception.codigo, "procedencia")


class RespuestasSinRutasTests(_Base):
    """Rutas absolutas: ni la importación, ni el estado, ni los errores publican rutas o nombres brutos."""

    def test_importacion_y_estado_sin_rutas_locales(self):
        self.paquete_de_tres()
        resultado = self.importar_a()
        informe = ds.estado()
        ya = self.importar_a()
        for respuesta in (resultado, informe, ya):
            texto = json.dumps(respuesta, ensure_ascii=False)
            self.assertNotIn(self.dir, texto)
            self.assertNotIn(self.volumen, texto)
            self.assertNotIn(os.path.expanduser("~"), texto)
            self.assertNotIn("raiz", respuesta)
        self.assertEqual(informe["almacenamiento"], "verificado")

    def test_errores_de_nombre_no_publican_el_nombre_del_archivo(self):
        casos = {"oculto": ".Persona-Real.png", "extension": "Persona-Real.gif"}
        for codigo, nombre in casos.items():
            with self.subTest(codigo=codigo):
                carpeta = os.path.join(self.origen, ds.CARPETA_MUESTRAS)
                shutil.rmtree(carpeta)
                os.makedirs(carpeta)
                self.escribir(nombre, png())
                with self.assertRaises(ds.ErrorDataset) as c:
                    ds.crear_manifiesto(self.origen, self.procedural())
                self.assertEqual(c.exception.codigo, codigo)
                texto = json.dumps(c.exception.como_dict(), ensure_ascii=False) + str(c.exception)
                self.assertNotIn("Persona", texto)

    def test_clave_desconocida_del_usuario_no_llega_al_diagnostico(self):
        self.pareja("silla-01")
        base = {**self.procedural()["modelo_base"], "clave-privada-de-Persona": 1.5}
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.crear_manifiesto(self.origen, self.procedural(modelo_base=base))
        self.assertNotIn("Persona", json.dumps(c.exception.como_dict(), ensure_ascii=False) + str(c.exception))

    def test_el_error_de_espacio_no_publica_la_ruta(self):
        self.paquete_de_tres()
        with mock.patch.object(ds.espacio, "comprobar", side_effect=OSError(28, "sin espacio", self.destinos)):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "espacio")
        self.assertNotIn(self.dir, json.dumps(c.exception.como_dict(), ensure_ascii=False) + str(c.exception))


class LimpiezaYCortesTests(_Base):
    """Negativos: fallo al crear el staging, sustitución por enlace y corte duro."""

    def _stagings(self) -> list[str]:
        return sorted(os.path.join(raiz, nombre) for raiz, dirs, _ in os.walk(self.destinos)
                      for nombre in dirs if nombre.endswith(".staging"))

    def test_fallo_a_medias_al_crear_el_staging_no_deja_restos(self):
        """`makedirs` crea `.<id>.<trabajo>.staging` y falla en `samples`: el staging propio se retira."""
        self.paquete_de_tres()
        mkdir_real = os.mkdir

        def mkdir_que_falla(ruta, *args, **kwargs):
            ruta = os.fspath(ruta)
            if ruta.endswith(os.sep + ds.CARPETA_MUESTRAS) and ".staging" in ruta:
                raise PermissionError(13, "permiso denegado", ruta)
            return mkdir_real(ruta, *args, **kwargs)

        with mock.patch.object(ds.os, "mkdir", mkdir_que_falla):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual((c.exception.codigo, c.exception.campo), ("escritura", "destino"))
        self.assertNotIn(self.dir, str(c.exception))
        self.assertEqual(self._stagings(), [])

    def test_un_enlace_que_aparece_entre_la_comprobacion_y_la_lectura_se_rechaza(self):
        """Ventana `islink` → `open`: aunque la comprobación previa no lo vea, `open` no sigue el enlace."""
        real = os.path.join(self.dir, "fuera.png")
        with open(real, "wb") as f:
            f.write(png())
        os.symlink(real, os.path.join(self.origen, ds.CARPETA_MUESTRAS, "silla-01.png"))
        self.escribir("silla-01.txt", b"una silla")
        with mock.patch.object(ds.os.path, "islink", lambda ruta: False):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.crear_manifiesto(self.origen, self.procedural())
        self.assertEqual((c.exception.codigo, c.exception.campo), ("enlace", "imagen"))

    def _reserva_huerfana(self, manifiesto: dict, reserva) -> str:
        """Destino sin manifiesto con una marca: `dict` (se serializa tal cual), `bytes` o None (sin marca)."""
        final = ds.destino_de(manifiesto["dataset_id"], manifiesto["digest"])
        os.makedirs(os.path.join(final, ds.CARPETA_MUESTRAS))
        with open(os.path.join(final, ds.CARPETA_MUESTRAS, "silla-01.png"), "wb") as f:
            f.write(png())
        if reserva is not None:
            datos = reserva if isinstance(reserva, bytes) else json.dumps(reserva).encode("utf-8")
            with open(os.path.join(final, ds.NOMBRE_RESERVA), "wb") as f:
                f.write(datos)
        return final

    @staticmethod
    def _relativo(manifiesto: dict) -> str:
        return ds.destino_relativo(manifiesto["dataset_id"], manifiesto["digest"])

    def _marca_propia(self, manifiesto: dict, *, pid: int, arranque: str | None, clave: bytes | None = None,
                      relativo: str | None = None) -> bytes:
        """Marca firmada como la escribiría un trabajo de este Mac (con la clave local, salvo que se indique otra)."""
        clave = clave if clave is not None else ds._clave_local(crear=True)
        return ds._marca_de_reserva(relativo or self._relativo(manifiesto), clave, pid=pid, arranque=arranque)

    @staticmethod
    def _pid_muerto() -> int:
        import subprocess
        proceso = subprocess.Popen(["/usr/bin/true"])
        proceso.wait()
        return proceso.pid

    def _sin_restos(self) -> None:
        restos = [n for raiz, dirs, _ in os.walk(self.destinos) for n in dirs
                  if n.endswith(".staging") or n.endswith(".reclamo")]
        self.assertEqual(restos, [], "no quedan staging ni nombres de reclamación")

    def test_corte_duro_de_otro_mac_o_sin_reserva_es_incompleto_y_no_se_toca(self):
        manifiesto = self.paquete_de_tres()
        with mock.patch.object(ds, "_huella_de_host", lambda: "sha256:" + "0" * 64):
            firmada_por_otro_mac = self._marca_propia(manifiesto, pid=self._pid_muerto(), arranque=None)
        casos = {"sin marca": None,
                 "marca r2 sin firma": {"host": ds._huella_de_host(), "pid": self._pid_muerto(), "trabajo": "x"},
                 "otro Mac, firma válida": firmada_por_otro_mac}
        for nombre, reserva in casos.items():
            with self.subTest(nombre):
                final = self._reserva_huerfana(manifiesto, reserva)
                antes = self.huella(final)
                with self.assertRaises(ds.ErrorDataset) as c:
                    ds.importar(self.origen)
                self.assertEqual((c.exception.codigo, c.exception.campo), ("incompleto", "destino"))
                self.assertEqual(self.huella(final), antes, "lo ajeno no se toca")
                shutil.rmtree(final)

    def test_corte_duro_propio_con_el_proceso_muerto_se_recupera(self):
        manifiesto = self.paquete_de_tres()
        self._reserva_huerfana(manifiesto, self._marca_propia(manifiesto, pid=self._pid_muerto(),
                                                              arranque="Thu Jan 1 00:00:00 1970"))
        resultado = ds.importar(self.origen)
        self.assertEqual(resultado["estado"], "importado")
        final = self.absoluto(resultado)
        self.assertEqual(ds.validar_paquete(final)["digest"], manifiesto["digest"])
        self.assertFalse(os.path.exists(os.path.join(final, ds.NOMBRE_RESERVA)))
        self._sin_restos()
        self.assertEqual(len(self._entradas_de_cuarentena()), 1, "lo reclamado queda apartado, no borrado")

    def test_reserva_propia_con_el_proceso_vivo_no_se_reclama(self):
        manifiesto = self.paquete_de_tres()
        vivo = os.getppid()
        final = self._reserva_huerfana(manifiesto, self._marca_propia(manifiesto, pid=vivo,
                                                                      arranque=ds._hora_arranque(vivo)))
        antes = self.huella(final)
        with self.assertRaises(ds.ErrorDataset) as c:
            ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "incompleto")
        self.assertEqual(self.huella(final), antes)

    # ── Marca no falsificable, PID reutilizado y reclamación atómica ──────────────────────────────────

    def test_la_clave_local_se_crea_en_exclusiva_con_0600_y_se_reutiliza(self):
        self.assertFalse(os.path.exists(self.ruta_clave))
        clave = ds._clave_local(crear=True)
        self.assertEqual(len(clave), ds.LARGO_CLAVE)
        self.assertEqual(os.stat(self.ruta_clave).st_mode & 0o777, 0o600)
        self.assertEqual(ds._clave_local(crear=True), clave, "una segunda llamada no la sustituye")
        self.assertEqual(os.listdir(os.path.dirname(self.ruta_clave)), ["reservas.clave"], "sin temporales")
        os.chmod(self.ruta_clave, 0o644)
        self.assertIsNone(ds._clave_local(crear=True), "una clave legible por otros no vale y no se reemplaza")

    def test_marca_fabricada_o_copiada_con_identidad_local_no_se_reclama(self):
        """La huella de máquina es la local y el PID está muerto, pero la firma no verifica con la clave local."""
        manifiesto = self.paquete_de_tres()
        muerto = self._pid_muerto()
        legitima = json.loads(self._marca_propia(manifiesto, pid=muerto, arranque=None))
        fabricada = dict(legitima, mac="0" * 64)
        pid_cambiado = dict(legitima, pid=self._pid_muerto() + 1)
        casos = {
            "HMAC inventado": json.dumps(fabricada).encode(),
            "firmada con otra clave": self._marca_propia(manifiesto, pid=muerto, arranque=None,
                                                         clave=b"\x01" * ds.LARGO_CLAVE),
            "copiada de otro destino": self._marca_propia(manifiesto, pid=muerto, arranque=None,
                                                          relativo="datasets/lora/otro/" + "a" * 64),
            "PID cambiado tras firmar": json.dumps(pid_cambiado).encode(),
        }
        for nombre, marca in casos.items():
            with self.subTest(nombre):
                final = self._reserva_huerfana(manifiesto, marca)
                antes = self.huella(final)
                with self.assertRaises(ds.ErrorDataset) as c:
                    ds.importar(self.origen)
                self.assertEqual((c.exception.codigo, c.exception.campo), ("incompleto", "destino"))
                self.assertEqual(self.huella(final), antes, "una marca ajena nunca se borra")
                shutil.rmtree(final)

    def test_pid_reutilizado_con_otra_hora_de_arranque_se_recupera(self):
        """El PID de la marca existe, pero es otro proceso (otra hora de arranque): la reserva está abandonada."""
        manifiesto = self.paquete_de_tres()
        self._reserva_huerfana(manifiesto, self._marca_propia(manifiesto, pid=os.getppid(),
                                                              arranque="Thu Jan 1 00:00:00 1970"))
        resultado = ds.importar(self.origen)
        self.assertEqual(resultado["estado"], "importado")
        self._sin_restos()

    def test_pid_vivo_con_hora_de_arranque_indeterminable_es_conservador(self):
        manifiesto = self.paquete_de_tres()
        vivo = os.getppid()
        final = self._reserva_huerfana(manifiesto, self._marca_propia(manifiesto, pid=vivo,
                                                                      arranque=ds._hora_arranque(vivo)))
        antes = self.huella(final)
        with mock.patch.object(ds, "_hora_arranque", lambda pid: None):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "incompleto")
        self.assertEqual(self.huella(final), antes)

    def test_dos_recuperadores_intercalados_el_primero_no_borra_lo_del_segundo(self):
        """A decide que la reserva está abandonada; antes de que limpie, B la reclama, importa y publica.

        Al continuar, A no puede borrar nada de B: su reclamación comprueba inodo, manifiesto y marca, devuelve el
        destino a su sitio sin reemplazar nada y responde `incompleto`.
        """
        manifiesto = self.paquete_de_tres()
        self._reserva_huerfana(manifiesto, self._marca_propia(manifiesto, pid=self._pid_muerto(), arranque=None))
        segundo = []

        def intercalar(final, reclamo):
            if not segundo:
                segundo.append(None)
                segundo[0] = ds.importar(self.origen)       # B entra en el mismo gancho, pero ya no intercala

        with mock.patch.object(ds, "_entre_decision_y_reclamacion", intercalar):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "incompleto")
        self.assertEqual(segundo[0]["estado"], "importado")
        final = self.absoluto(segundo[0])
        self.assertEqual(ds.validar_paquete(final)["digest"], manifiesto["digest"], "lo de B sigue entero")
        self.assertEqual(sorted(os.listdir(final)), sorted([ds.CARPETA_MUESTRAS, ds.NOMBRE_MANIFIESTO]))
        self._sin_restos()

    def test_reclamacion_perdida_no_toca_nada(self):
        """Si otro reclamante renombró el destino primero, el rename de este falla y no se borra nada."""
        manifiesto = self.paquete_de_tres()
        final = self._reserva_huerfana(manifiesto, self._marca_propia(manifiesto, pid=self._pid_muerto(),
                                                                      arranque=None))
        ajeno = final + ".otro-reclamante"

        def gana_otro(destino, reclamo):
            os.rename(destino, ajeno)

        with mock.patch.object(ds, "_entre_decision_y_reclamacion", gana_otro):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "incompleto")
        self.assertTrue(os.path.isfile(os.path.join(ajeno, ds.NOMBRE_RESERVA)), "lo del otro reclamante sigue")
        self.assertFalse(os.path.lexists(final))
        self.assertEqual(self._entradas_de_cuarentena(), [], "la entrada preparada se retira")

    # ── Reclamación sin reemplazo y cuarentena en lugar de borrado ────────────────────────────────────

    def _cuarentena(self) -> str:
        return os.path.join(self.destinos, ds.CARPETA_CUARENTENA)

    def _entradas_de_cuarentena(self) -> list[str]:
        carpeta = self._cuarentena()
        return sorted(os.path.join(carpeta, n) for n in os.listdir(carpeta)) if os.path.isdir(carpeta) else []

    def _recuperar(self) -> tuple[dict, dict, str]:
        """Reserva propia abandonada → importación que la reclama. Devuelve (manifiesto, resultado, entrada)."""
        manifiesto = self.paquete_de_tres()
        self._reserva_huerfana(manifiesto, self._marca_propia(manifiesto, pid=self._pid_muerto(), arranque=None))
        resultado = ds.importar(self.origen)
        self.assertEqual(resultado["estado"], "importado")
        entradas = self._entradas_de_cuarentena()
        self.assertEqual(len(entradas), 1, "lo reclamado queda en cuarentena, no se borra")
        return manifiesto, resultado, entradas[0]

    def _purgar(self, *, horas: float = 0, **kwargs) -> dict:
        ahora = ds._ahora() + int(horas * 3600)
        with mock.patch.object(ds, "_ahora", lambda: ahora):
            return ds._purgar_cuarentena(self.destinos, **kwargs)

    def test_la_recuperacion_mueve_a_cuarentena_y_no_borra(self):
        _, _, entrada = self._recuperar()
        contenido = os.path.join(entrada, ds.CONTENIDO_CUARENTENA)
        self.assertTrue(os.path.isfile(os.path.join(contenido, ds.NOMBRE_RESERVA)))
        self.assertTrue(os.path.isfile(os.path.join(contenido, ds.CARPETA_MUESTRAS, "silla-01.png")))
        self._sin_restos()

    def test_nombre_de_reclamacion_vacio_preexistente_queda_intacto(self):
        """El renombrado de la reclamación es `RENAME_EXCL`; no sustituye un directorio vacío ya existente."""
        manifiesto = self.paquete_de_tres()
        final = self._reserva_huerfana(manifiesto, self._marca_propia(manifiesto, pid=self._pid_muerto(),
                                                                      arranque=None))
        antes = self.huella(final)
        ocupado = []

        def ocupar(destino, reclamo):
            os.mkdir(reclamo, 0o700)
            ocupado.append((reclamo, os.stat(reclamo).st_ino))

        with mock.patch.object(ds, "_entre_decision_y_reclamacion", ocupar):
            with self.assertRaises(ds.ErrorDataset) as c:
                ds.importar(self.origen)
        self.assertEqual(c.exception.codigo, "incompleto")
        reclamo, inodo = ocupado[0]
        self.assertEqual(os.stat(reclamo).st_ino, inodo, "el directorio ocupado no se sustituye")
        self.assertEqual(os.listdir(reclamo), [], "y sigue vacío")
        self.assertEqual(self.huella(final), antes, "la reserva sigue en su nombre")
        self.assertEqual(self._entradas_de_cuarentena(), [])

    def test_manifiesto_publicado_entre_verificacion_y_cuarentena_nunca_se_borra(self):
        """Un manifiesto que aparece tras la última comprobación viaja a la cuarentena y no se purga."""
        manifiesto = self.paquete_de_tres()
        self._reserva_huerfana(manifiesto, self._marca_propia(manifiesto, pid=self._pid_muerto(), arranque=None))
        publicado = []

        def publicar(reclamo):
            with open(os.path.join(reclamo, ds.NOMBRE_MANIFIESTO), "w", encoding="utf-8") as f:
                json.dump(manifiesto, f)
            publicado.append(os.stat(os.path.join(reclamo, ds.NOMBRE_MANIFIESTO)).st_ino)

        with mock.patch.object(ds, "_entre_verificacion_y_cuarentena", publicar):
            ds.importar(self.origen)
        self.assertEqual(len(publicado), 1, "la carrera tiene que haberse producido")
        entradas = self._entradas_de_cuarentena()
        self.assertEqual(len(entradas), 1)
        publicado_en = os.path.join(entradas[0], ds.CONTENIDO_CUARENTENA, ds.NOMBRE_MANIFIESTO)
        self.assertEqual(os.stat(publicado_en).st_ino, publicado[0], "el manifiesto sigue intacto en cuarentena")
        resumen = self._purgar(horas=48)
        self.assertEqual((resumen["purgadas"], resumen["incompletas"]), (0, 1))
        self.assertTrue(os.path.isfile(publicado_en), "ni la purga lo borra")

    def test_manifiesto_que_aparece_en_cuarentena_no_se_purga(self):
        _, _, entrada = self._recuperar()
        with open(os.path.join(entrada, ds.CONTENIDO_CUARENTENA, ds.NOMBRE_MANIFIESTO), "w") as f:
            f.write("{}")
        resumen = self._purgar(horas=25)
        self.assertEqual((resumen["purgadas"], resumen["incompletas"]), (0, 1))
        self.assertTrue(os.path.isdir(entrada))

    def test_entrada_de_menos_de_24_horas_no_se_purga(self):
        _, _, entrada = self._recuperar()
        for horas in (0, 23.9):
            with self.subTest(horas=horas):
                resumen = self._purgar(horas=horas)
                self.assertEqual((resumen["purgadas"], resumen["pendientes"]), (0, 1))
                self.assertTrue(os.path.isdir(entrada))
        resumen = self._purgar(horas=24.01)       # control positivo: pasado el plazo sí se purga
        self.assertEqual(resumen["purgadas"], 1)
        self.assertFalse(os.path.lexists(entrada))

    def test_marca_de_cuarentena_con_hmac_invalido_no_se_purga(self):
        _, _, entrada = self._recuperar()
        ruta = os.path.join(entrada, ds.NOMBRE_MARCA_CUARENTENA)
        with open(ruta, "rb") as f:
            original = json.loads(f.read())
        casos = {"HMAC inventado": dict(original, mac="0" * 64),
                 "hora adelantada sin volver a firmar": dict(original, desde=original["desde"] - 10 * 86400)}
        for nombre, marca in casos.items():
            with self.subTest(nombre):
                os.chmod(ruta, 0o600)
                with open(ruta, "w", encoding="utf-8") as f:
                    json.dump(marca, f)
                resumen = self._purgar(horas=48)
                self.assertEqual((resumen["purgadas"], resumen["ajenas"]), (0, 1))
                self.assertTrue(os.path.isdir(os.path.join(entrada, ds.CONTENIDO_CUARENTENA)))

    def test_la_purga_tiene_tope_de_entradas_por_llamada(self):
        _, _, primera = self._recuperar()
        segunda = ds._preparar_entrada_de_cuarentena(self.destinos, ds._clave_local(crear=False))
        resumen = self._purgar(horas=25, maximo=1)
        self.assertEqual(resumen["purgadas"], 1)
        self.assertEqual(len(self._entradas_de_cuarentena()), 1, "la otra queda para la siguiente llamada")
        self.assertEqual(self._purgar(horas=25, maximo=1)["purgadas"], 1)
        self.assertEqual(self._entradas_de_cuarentena(), [])
        self.assertTrue(primera and segunda)


class IdentidadCanonicaTests(unittest.TestCase):
    """Unidad del cálculo: JCS mínimo, NFC y tipos no permitidos."""

    def test_coma_flotante_y_nan_se_rechazan(self):
        for valor in (float("nan"), float("inf"), 1.5):
            with self.assertRaises(ds.ErrorDataset):
                ds.sha256_json({"x": valor})

    def test_claves_ordenadas_y_sin_espacios(self):
        self.assertEqual(ds._canonico({"b": 1, "a": [True, None]}), '{"a":[true,null],"b":1}')

    def test_texto_con_caracter_de_control_se_rechaza(self):
        with self.assertRaises(ds.ErrorDataset):
            ds.normalizar_texto("hola\x00mundo")


if __name__ == "__main__":
    unittest.main()
