"""Catálogo y gestor de paquetes de traducción Argos, sin red.

Las pruebas usan un catálogo sintético completo para el gestor y el catálogo real para
comprobar que las filas sin expediente no se presentan como instalables. La descarga y
el runtime son dobles: ninguna prueba abre red ni carga Argos.

Los casos negativos cubren `cancelar` confinado, activación con vuelta atrás (incluido
el guardado de estado), cadena del pivote y errores tipados por el CLI real.
"""

from __future__ import annotations

import copy
import errno
import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import app_api, rutas, traduccion  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

DATOS = b"paquete-argos-de-prueba"
SHA = hashlib.sha256(DATOS).hexdigest()
RECURSO = b"recurso-de-stanza"
CC_BY = "https://creativecommons.org/licenses/by/4.0/"
URL_RECURSO = "https://example.invalid/stanza/{}"


def recursos():
    """Los tres archivos de Stanza que acompañan a cada paquete: resources.json, tokenizador y mwt."""
    return [{"ruta": ruta, "url": URL_RECURSO.format(ruta.replace("/", "-")), "bytes": len(RECURSO),
             "sha256": hashlib.sha256(RECURSO).hexdigest()}
            for ruta in ("resources.json", "es/tokenize/combined.pt", "es/mwt/combined.pt")]


def fila(ident="es_en-prueba", **cambios):
    base = {
        "id": ident,
        "origen": "es",
        "destino": "en",
        "tipo": "directo",
        "motor": "argos",
        "motor_version": "1.11.0",
        "version": "1_9",
        "revision": "a" * 40,
        "licencia_codigo": "MIT",
        "licencia_paquete": "CC-BY-4.0",
        "licencia_fuente": "README del paquete de prueba",
        "licencia_url": CC_BY,
        "atribucion": "OPUS-MT (prueba)",
        "recursos": recursos(),
        "procedencia": "fixture de prueba",
        "bytes": len(DATOS),
        "sha256": SHA,
        "url": "https://example.invalid/paquete.argosmodel",
        "estado": "disponible",
        "causa": None,
    }
    base.update(cambios)
    return base


class Descarga:
    """Doble del descargador: escribe los bytes tal cual, sin red. `datos` solo altera el paquete; `recurso`, los de Stanza."""

    def __init__(self, datos=DATOS, fallar=False, recurso=RECURSO):
        self.datos, self.fallar, self.recurso, self.llamadas, self.urls = datos, fallar, recurso, 0, []

    def __call__(self, url, destino, bytes_esperados, sha256):
        self.llamadas += 1
        self.urls.append(url)
        if self.fallar:
            raise traduccion.DescargaFallida("descarga rota")
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        with open(destino, "wb") as f:
            f.write(self.datos if url.endswith(".argosmodel") else self.recurso)


class Runtime:
    """Doble de Argos: registra las llamadas y devuelve un texto distinto de la entrada."""

    def __init__(self, salida="hello"):
        self.salida, self.llamadas = salida, []

    def traducir(self, texto, origen, destino, paquetes=None):
        self.llamadas.append((texto, origen, destino))
        return self.salida


class RuntimePaso(Runtime):
    def traducir(self, texto, origen, destino, paquetes=None):
        self.llamadas.append((texto, origen, destino))
        return f"{texto}-{len(self.llamadas)}"


class RuntimeEco(Runtime):
    """Devuelve la entrada sin traducir: el humo tiene que rechazarlo."""

    def traducir(self, texto, origen, destino, paquetes=None):
        self.llamadas.append((texto, origen, destino))
        return texto


class RuntimeEspia(Runtime):
    """Registra qué carpeta de paquetes ve el runtime en el humo."""

    def __init__(self):
        super().__init__("hello")
        self.paquetes = None
        self.dentro = None
        self.metadata = None
        self.recursos = None

    def traducir(self, texto, origen, destino, paquetes=None):
        self.paquetes = paquetes
        self.dentro = sorted(os.listdir(paquetes)) if paquetes and os.path.isdir(paquetes) else None
        self.metadata = bool(
            paquetes and os.path.isfile(os.path.join(paquetes, "es_en-prueba", "metadata.json"))
        )
        self.recursos = sorted(r["ruta"] for r in recursos()
                               if os.path.isfile(os.path.join(paquetes, "es_en-prueba", "stanza", r["ruta"])))
        return super().traducir(texto, origen, destino, paquetes)


def _extraer_falso(archivo, destino, p) -> None:
    """Imita un `.argosmodel` extraído: metadata con el par declarado y un README."""
    os.makedirs(destino, exist_ok=True)
    with open(os.path.join(destino, "metadata.json"), "w", encoding="utf-8") as f:
        json.dump({"from_code": p["origen"], "to_code": p["destino"]}, f)
    with open(os.path.join(destino, "README.md"), "w", encoding="utf-8") as f:
        f.write("paquete de prueba\n")


def _extraer_par_cruzado(archivo, destino, p) -> None:
    """Un zip cuyo metadata no coincide con la fila: el gestor tiene que rechazarlo."""
    raise traduccion.PaqueteDanado(
        f"el par del paquete no coincide con la fila del catálogo: en→es frente a {p['origen']}→{p['destino']}"
    )


class TraduccionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="traduccion-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.raiz = os.path.join(self.tmp, "traduccion")
        self.estado = os.path.join(self.tmp, "estado.json")
        os.makedirs(self.raiz)
        # La extracción real de zip se prueba aparte; aquí el paquete extraído es un doble.
        self.extraer_real = traduccion._extraer
        parche = mock.patch.object(traduccion, "_extraer", side_effect=_extraer_falso)
        parche.start()
        self.addCleanup(parche.stop)

    def catalogo(self, *filas):
        return {"version_catalogo": "prueba", "paquetes": list(filas)}

    def instalar(self, cat, ident="es_en-prueba", descarga=None, runtime=None, datos=None):
        return traduccion.instalar(
            ident,
            datos if datos is not None else {"consentimiento": True},
            catalogo=cat,
            raiz=self.raiz,
            estado_path=self.estado,
            descargar=descarga or Descarga(),
            runtime=runtime or Runtime(),
            libre=100 * 1024**3,
        )

    # --- catálogo real -------------------------------------------------------

    def test_catalogo_real_no_inventa_y_marca_no_disponible(self):
        salida = traduccion.listar()
        por_id = {p["id"]: p for p in salida["paquetes"]}
        self.assertTrue(por_id["es_en-1_9"]["disponible"])
        self.assertEqual(por_id["es_en-1_9"]["bytes"], 285208831)
        self.assertRegex(por_id["es_en-1_9"]["sha256"], r"^[0-9a-f]{64}$")
        self.assertEqual(por_id["es_en-1_9"]["licencia_paquete"], "CC-BY-4.0")
        self.assertIn("Tiedemann", por_id["es_en-1_9"]["atribucion"])
        # en→es se habilita por la declaración del mantenedor, con su fuente y la fecha.
        self.assertTrue(por_id["en_es-1_0"]["disponible"])
        self.assertEqual(por_id["en_es-1_0"]["licencia_paquete"], "CC0-1.0")
        self.assertEqual(por_id["en_es-1_0"]["licencia_url"], "https://creativecommons.org/publicdomain/zero/1.0/")
        self.assertIn("libretranslate", por_id["en_es-1_0"]["licencia_fuente"])
        self.assertIn("mantenedor", por_id["en_es-1_0"]["licencia_fuente"])
        # La URL de la licencia es la de la licencia, nunca el paquete ni el README.
        for p in salida["paquetes"]:
            self.assertEqual(p["licencia_url"], traduccion.LICENCIAS_URL[p["licencia_paquete"]], p["id"])
        pivote = por_id["es_pt-pivote-en"]
        self.assertTrue(pivote["requiere_aceptacion"])
        self.assertTrue(pivote["disponible"])
        self.assertEqual(len(pivote["segmentos"]), 2)
        directos = [p for p in salida["paquetes"] if p["disponible"] and p["tipo"] == "directo"]
        self.assertTrue(all(p["bytes"] and p["sha256"] for p in directos))
        self.assertRegex(salida["runtime"]["sha256"], r"^[0-9a-f]{64}$")

    def test_fila_sin_atribucion_queda_no_disponible(self):
        r = traduccion.preparar(
            "es_en-prueba",
            catalogo=self.catalogo(fila(atribucion="")),
            raiz=self.raiz,
            libre=100 * 1024**3,
        )
        self.assertEqual(r["error"]["codigo"], "no-disponible")
        self.assertIn("atribución", r["error"]["mensaje"])

    def test_sin_url_de_licencia_no_disponible(self):
        """CC-BY exige atribución verificable: sin URL de la fuente no se ofrece."""
        r = traduccion.preparar(
            "es_en-prueba",
            catalogo=self.catalogo(fila(licencia_url="")),
            raiz=self.raiz,
            libre=100 * 1024**3,
        )
        self.assertEqual(r["error"]["codigo"], "no-disponible")
        self.assertIn("URL", r["error"]["mensaje"])

    def test_licencia_en_prosa_se_rechaza(self):
        """La licencia es una etiqueta filtrable por máquina, no una frase."""
        r = traduccion.preparar(
            "es_en-prueba",
            catalogo=self.catalogo(fila(licencia_paquete="CC-BY-4.0: el README dice que…")),
            raiz=self.raiz,
            libre=100 * 1024**3,
        )
        self.assertEqual(r["error"]["codigo"], "no-disponible")
        self.assertIn("SPDX", r["error"]["mensaje"])

    def test_licencia_ausente_no_instala(self):
        r = traduccion.preparar(
            "es_en-prueba",
            catalogo=self.catalogo(fila(licencia_paquete="sin dato")),
            raiz=self.raiz,
            libre=100 * 1024**3,
        )
        self.assertEqual(r["error"]["codigo"], "no-disponible")

    def test_revision_mutable_no_instala(self):
        r = traduccion.preparar(
            "es_en-prueba",
            catalogo=self.catalogo(fila(revision="main")),
            raiz=self.raiz,
            libre=100 * 1024**3,
        )
        self.assertEqual(r["error"]["codigo"], "no-disponible")

    # --- cadena del pivote ---------------------------------------------------

    def test_pivote_declarado_y_requiere_aceptacion(self):
        cat = self.catalogo(
            fila("es_en-prueba"),
            fila("en_pt-prueba", origen="en", destino="pt"),
            fila("es_pt-prueba", destino="pt", tipo="pivote", segmentos=["es_en-prueba", "en_pt-prueba"]),
        )
        self.assertEqual(self.instalar(cat, "es_en-prueba")["estado"], "ok")
        self.assertEqual(self.instalar(cat, "en_pt-prueba")["estado"], "ok")
        r = traduccion.traducir("hola", "es", "pt", catalogo=cat, raiz=self.raiz, runtime=Runtime())
        self.assertEqual(r["error"]["codigo"], "pivote-requiere-aceptacion")
        self.assertEqual(r["segmentos"], ["es_en-prueba", "en_pt-prueba"])

    def test_pivote_con_aceptacion_ejecuta_los_dos_segmentos(self):
        cat = self.catalogo(
            fila("es_en-prueba"),
            fila("en_pt-prueba", origen="en", destino="pt"),
            fila("es_pt-prueba", destino="pt", tipo="pivote", segmentos=["es_en-prueba", "en_pt-prueba"]),
        )
        self.assertEqual(self.instalar(cat, "es_en-prueba")["estado"], "ok")
        self.assertEqual(self.instalar(cat, "en_pt-prueba")["estado"], "ok")
        runtime = RuntimePaso()
        r = traduccion.traducir(
            "hola", "es", "pt", acepto_pivote=True, catalogo=cat, raiz=self.raiz, runtime=runtime
        )
        self.assertTrue(r["pivote"])
        self.assertEqual(r["texto"], "hola-1-2")
        self.assertEqual([x[1:] for x in runtime.llamadas], [("es", "en"), ("en", "pt")])

    def test_pivote_con_cadena_rota_no_esta_disponible(self):
        """Un pivote «es→pt» cuyos segmentos son es→en y fr→de no se ofrece como disponible."""
        cat = self.catalogo(
            fila("es_en-prueba"),
            fila("fr_de-prueba", origen="fr", destino="de"),
            fila("es_pt-prueba", destino="pt", tipo="pivote", segmentos=["es_en-prueba", "fr_de-prueba"]),
        )
        pivote = next(p for p in traduccion.listar(cat)["paquetes"] if p["tipo"] == "pivote")
        self.assertFalse(pivote["disponible"])
        self.assertTrue(any("continúa desde" in d for d in pivote["defectos"]), pivote["defectos"])
        r = traduccion.traducir(
            "hola", "es", "pt", acepto_pivote=True, catalogo=cat, raiz=self.raiz, runtime=Runtime()
        )
        self.assertEqual(r["error"]["codigo"], "pivote-no-disponible")

    def test_pivote_que_termina_en_otro_destino_no_esta_disponible(self):
        cat = self.catalogo(
            fila("es_en-prueba"),
            fila("en_fr-prueba", origen="en", destino="fr"),
            fila("es_pt-prueba", destino="pt", tipo="pivote", segmentos=["es_en-prueba", "en_fr-prueba"]),
        )
        pivote = next(p for p in traduccion.listar(cat)["paquetes"] if p["tipo"] == "pivote")
        self.assertFalse(pivote["disponible"])
        self.assertTrue(any("termina en" in d for d in pivote["defectos"]), pivote["defectos"])

    def test_pivote_con_segmento_inexistente_no_esta_disponible(self):
        cat = self.catalogo(
            fila("es_en-prueba"),
            fila("es_pt-prueba", destino="pt", tipo="pivote", segmentos=["es_en-prueba", "no-existe"]),
        )
        pivote = next(p for p in traduccion.listar(cat)["paquetes"] if p["tipo"] == "pivote")
        self.assertFalse(pivote["disponible"])
        self.assertTrue(any("inexistente" in d for d in pivote["defectos"]), pivote["defectos"])

    # --- instalación ---------------------------------------------------------

    def test_sin_consentimiento_no_descarga(self):
        descarga = Descarga()
        r = traduccion.instalar(
            "es_en-prueba",
            {},
            catalogo=self.catalogo(fila()),
            raiz=self.raiz,
            estado_path=self.estado,
            descargar=descarga,
            runtime=Runtime(),
            libre=100 * 1024**3,
        )
        self.assertEqual(r["estado"], "consentimiento-requerido")
        self.assertIsNone(r["error"])
        self.assertEqual(descarga.llamadas, 0)
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "paquetes")))

    def test_consentimiento_estricto(self):
        for valor in ("true", 1, "si", None, False, {}):
            with self.subTest(valor=valor):
                descarga = Descarga()
                r = self.instalar(self.catalogo(fila()), descarga=descarga, datos={"consentimiento": valor})
                self.assertEqual(r["estado"], "consentimiento-requerido")
                self.assertEqual(descarga.llamadas, 0)

    def test_instala_verifica_y_activa(self):
        descarga, runtime = Descarga(), Runtime("hello")
        r = self.instalar(self.catalogo(fila()), descarga=descarga, runtime=runtime)
        self.assertEqual(r["estado"], "ok", r)
        activo = os.path.join(self.raiz, "paquetes", "es_en-prueba")
        self.assertTrue(os.path.islink(activo))
        self.assertTrue(os.path.isfile(os.path.join(activo, "metadata.json")))
        self.assertEqual(runtime.llamadas[0], ("Buenos días, el tren sale a las nueve.", "es", "en"))
        self.assertEqual(descarga.llamadas, 4)  # el paquete y sus tres recursos de Stanza

    def test_humo_sobre_el_paquete_exacto(self):
        """El humo solo ve el paquete del staging: su carpeta existe y contiene ese paquete."""
        runtime = RuntimeEspia()
        r = self.instalar(self.catalogo(fila()), runtime=runtime)
        self.assertEqual(r["estado"], "ok", r)
        self.assertEqual(runtime.dentro, ["es_en-prueba"])
        self.assertTrue(runtime.metadata)

    def test_hash_incorrecto_no_activa_y_conserva_anterior(self):
        cat = self.catalogo(fila())
        self.assertEqual(self.instalar(cat, runtime=Runtime("hola"))["estado"], "ok")
        activo = os.path.realpath(os.path.join(self.raiz, "paquetes", "es_en-prueba"))
        with open(os.path.join(activo, "metadata.json"), encoding="utf-8") as f:
            antes = f.read()
        r = self.instalar(cat, descarga=Descarga(b"otro"), runtime=Runtime())
        self.assertEqual(r["error"]["codigo"], "hash-distinto")
        self.assertFalse(r["reintentar"])
        self.assertEqual(os.path.realpath(os.path.join(self.raiz, "paquetes", "es_en-prueba")), activo)
        with open(os.path.join(activo, "metadata.json"), encoding="utf-8") as f:
            self.assertEqual(f.read(), antes)
        self.assertFalse(os.path.exists(os.path.join(self.raiz, ".staging", "es_en-prueba")))

    def test_causas_distintas_no_son_paquete_danado(self):
        """Red caída, humo que devuelve la entrada y par cruzado no comparten código."""
        cat = self.catalogo(fila())
        casos = [
            (Descarga(fallar=True), Runtime(), _extraer_falso, "descarga-fallida"),
            (Descarga(), RuntimeEco(), _extraer_falso, "paquete-danado"),
            (Descarga(), Runtime(), _extraer_par_cruzado, "paquete-danado"),
        ]
        for descarga, runtime, extraer, esperado in casos:
            with self.subTest(esperado=esperado, extraer=extraer.__name__):
                with mock.patch.object(traduccion, "_extraer", side_effect=extraer):
                    r = self.instalar(cat, descarga=descarga, runtime=runtime)
                self.assertEqual(r["error"]["codigo"], esperado, r)

    def test_el_humo_rechaza_texto_vacio(self):
        r = self.instalar(self.catalogo(fila()), runtime=Runtime("   "))
        self.assertEqual(r["error"]["codigo"], "paquete-danado")
        self.assertIn("vacío", r["error"]["mensaje"])

    # --- activación atómica y vuelta atrás -----------------------------------

    def test_fallo_de_la_conmutacion_restaura_el_activo(self):
        """Si la conmutación falla a medias, el paquete anterior sigue activo y traducible."""
        cat = self.catalogo(fila())
        self.assertEqual(self.instalar(cat, runtime=Runtime("hello"))["estado"], "ok")
        activo = os.path.realpath(os.path.join(self.raiz, "paquetes", "es_en-prueba"))
        real = os.replace
        llamadas = {"n": 0}

        def replace_falla(origen, destino):
            llamadas["n"] += 1
            if llamadas["n"] == 1:  # el rename de conmutación
                raise OSError("disco lleno a mitad de conmutación")
            return real(origen, destino)

        with mock.patch.object(traduccion.os, "replace", side_effect=replace_falla):
            r = self.instalar(cat, runtime=Runtime("hello"))
        self.assertEqual(r["error"]["codigo"], "activacion", r)
        self.assertEqual(os.path.realpath(os.path.join(self.raiz, "paquetes", "es_en-prueba")), activo)
        r = traduccion.traducir("hola", "es", "en", catalogo=cat, raiz=self.raiz, runtime=Runtime("hello"))
        self.assertEqual(r["estado"], "ok", r)
        self.assertEqual(len(os.listdir(os.path.join(self.raiz, ".versiones"))), 1)

    def test_fallo_al_guardar_estado_vuelve_atras(self):
        """El paquete nuevo no queda activo si el estado no se pudo guardar."""
        cat = self.catalogo(fila())
        self.assertEqual(self.instalar(cat, runtime=Runtime("hello"))["estado"], "ok")
        activo = os.path.realpath(os.path.join(self.raiz, "paquetes", "es_en-prueba"))
        with mock.patch.object(traduccion.util, "guardar_json", side_effect=OSError("estado bloqueado")):
            r = self.instalar(cat, runtime=Runtime("hello"))
        self.assertEqual(r["error"]["codigo"], "almacenamiento", r)
        self.assertEqual(os.path.realpath(os.path.join(self.raiz, "paquetes", "es_en-prueba")), activo)
        self.assertEqual(len(os.listdir(os.path.join(self.raiz, ".versiones"))), 1)

    def test_primera_instalacion_que_falla_no_deja_enlace(self):
        """Sin paquete anterior, una activación fallida no deja un activo roto."""
        with mock.patch.object(traduccion.util, "guardar_json", side_effect=OSError("estado bloqueado")):
            r = self.instalar(self.catalogo(fila()))
        self.assertEqual(r["error"]["codigo"], "almacenamiento", r)
        self.assertFalse(os.path.lexists(os.path.join(self.raiz, "paquetes", "es_en-prueba")))
        versiones = os.path.join(self.raiz, ".versiones")
        self.assertEqual(os.listdir(versiones) if os.path.isdir(versiones) else [], [])

    def test_reinstalar_poda_la_version_anterior(self):
        """No se acumulan copias de 285 MB: la versión que deja de estar activa se borra."""
        cat = self.catalogo(fila())
        self.assertEqual(self.instalar(cat)["estado"], "ok")
        primera = os.path.realpath(os.path.join(self.raiz, "paquetes", "es_en-prueba"))
        self.assertEqual(self.instalar(cat)["estado"], "ok")
        versiones = os.listdir(os.path.join(self.raiz, ".versiones"))
        self.assertEqual(len(versiones), 1, versiones)
        self.assertFalse(os.path.exists(primera))

    # --- cancelar confinado ---------------------------------------------

    def test_cancelar_rechaza_ids_fuera_del_catalogo(self):
        """`cancelar` acepta solo ids del catálogo: sin `..`, sin rutas y sin salir del staging."""
        cat = self.catalogo(fila())
        ajeno = os.path.join(self.tmp, "carpeta-ajena")
        os.makedirs(ajeno, exist_ok=True)
        centinela = os.path.join(ajeno, "no-borrar.txt")
        open(centinela, "w").close()
        for ident in ("..", "../paquetes", "../..", ajeno, "/tmp", "a/b", "", None, 7):
            with self.subTest(ident=ident):
                r = traduccion.cancelar(ident, catalogo=cat, raiz=self.raiz)
                self.assertEqual(r["error"]["codigo"], "no-existe", r)
        self.assertTrue(os.path.isfile(centinela))
        self.assertTrue(os.path.isdir(self.raiz))

    def test_cancelar_no_sale_del_staging_ni_con_id_similares(self):
        cat = self.catalogo(fila(), fila("es_en..x"))
        for ident in ("es_en..x", "..es_en", "es_en/../../x", ".hidden"):
            with self.subTest(ident=ident):
                r = traduccion.cancelar(ident, catalogo=cat, raiz=self.raiz)
                self.assertEqual(r["error"]["codigo"], "no-existe", r)

    def test_cancelar_limpia_solo_staging(self):
        cat = self.catalogo(fila())
        self.assertEqual(self.instalar(cat)["estado"], "ok")
        staging = os.path.join(self.raiz, ".staging", "es_en-prueba")
        os.makedirs(staging)
        open(os.path.join(staging, "parcial"), "w").close()
        r = traduccion.cancelar("es_en-prueba", catalogo=cat, raiz=self.raiz)
        self.assertTrue(r["staging_limpiado"])
        self.assertFalse(os.path.exists(staging))
        self.assertTrue(os.path.isfile(os.path.join(self.raiz, "paquetes", "es_en-prueba", "metadata.json")))

    # --- reparar -------------------------------------------------------------

    def test_reparar_reintenta_la_misma_revision(self):
        cat = self.catalogo(fila())
        self.assertEqual(self.instalar(cat)["estado"], "ok")
        r = self.instalar(cat, descarga=Descarga(fallar=True), runtime=Runtime())
        self.assertEqual(r["error"]["codigo"], "descarga-fallida")
        r = self.instalar(cat, descarga=Descarga(), runtime=Runtime())
        self.assertEqual(r["estado"], "ok")
        self.assertEqual(r["paquete"], "es_en-prueba")
        self.assertRegex(r["sha256"], r"^[0-9a-f]{64}$")

    # --- extracción real -----------------------------------------------------

    def test_extraer_zip_real_normaliza_la_raiz(self):
        """Un `.argosmodel` real con carpeta interna se extrae, se aplana y se valida el par."""
        archivo = os.path.join(self.tmp, "paquete.argosmodel")
        with zipfile.ZipFile(archivo, "w") as z:
            z.writestr("translate-es_en-1_9/metadata.json", json.dumps({"from_code": "es", "to_code": "en"}))
            z.writestr("translate-es_en-1_9/README.md", "prueba")
            z.writestr("translate-es_en-1_9/model/model.bin", b"0" * 32)
        destino = os.path.join(self.tmp, "extraido")
        self.extraer_real(archivo, destino, fila("es_en-1_9"))
        self.assertTrue(os.path.isfile(os.path.join(destino, "metadata.json")))
        self.assertTrue(os.path.isfile(os.path.join(destino, "model", "model.bin")))
        self.assertFalse(os.path.exists(os.path.join(destino, "translate-es_en-1_9")))

    def test_extraer_rechaza_par_cruzado(self):
        """El zip trae en→es pero la fila dice es→en: no se activa."""
        archivo = os.path.join(self.tmp, "paquete.argosmodel")
        with zipfile.ZipFile(archivo, "w") as z:
            z.writestr("metadata.json", json.dumps({"from_code": "en", "to_code": "es"}))
        with self.assertRaises(traduccion.PaqueteDanado) as ctx:
            self.extraer_real(archivo, os.path.join(self.tmp, "extraido-par"), fila())
        self.assertIn("no coincide", str(ctx.exception))

    def test_extraer_rechaza_zip_con_traversal(self):
        """Una ruta que sale del paquete se rechaza antes de escribir nada."""
        archivo = os.path.join(self.tmp, "malicioso.argosmodel")
        with zipfile.ZipFile(archivo, "w") as z:
            z.writestr("../fuera.json", "{}")
        with self.assertRaises(traduccion.PaqueteDanado):
            self.extraer_real(archivo, os.path.join(self.tmp, "extraido-mal"), fila())
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "fuera.json")))

    # --- traducción ----------------------------------------------------------

    def test_traducir_texto_con_paquete_activo_sin_red(self):
        cat = self.catalogo(fila())
        self.assertEqual(self.instalar(cat)["estado"], "ok")
        runtime = Runtime("hello")
        r = traduccion.traducir("hola", "es", "en", catalogo=cat, raiz=self.raiz, runtime=runtime)
        self.assertEqual(r["texto"], "hello")
        self.assertFalse(r["pivote"])
        self.assertEqual(runtime.llamadas, [("hola", "es", "en")])

    def test_traducir_no_abre_red(self):
        cat = self.catalogo(fila())
        self.assertEqual(self.instalar(cat)["estado"], "ok")
        with mock.patch("urllib.request.urlopen", side_effect=AssertionError("egreso de red")):
            r = traduccion.traducir("hola", "es", "en", catalogo=cat, raiz=self.raiz, runtime=Runtime("hello"))
        self.assertEqual(r["texto"], "hello")

    def test_traducir_sin_paquete_no_descarga(self):
        cat = self.catalogo(fila())
        r = traduccion.traducir("hola", "es", "en", catalogo=cat, raiz=self.raiz, runtime=Runtime())
        self.assertEqual(r["error"]["codigo"], "paquete-no-instalado")

    def test_traducir_sin_runtime_esta_tipado(self):
        """Sin Argos y con paquete instalado, el código es propio y nunca «error interno»."""
        cat = self.catalogo(fila())
        self.assertEqual(self.instalar(cat)["estado"], "ok")
        with mock.patch.object(
            traduccion, "_runtime_argos", side_effect=traduccion.RuntimeNoInstalado("falta Argos")
        ):
            r = traduccion.traducir("hola", "es", "en", catalogo=cat, raiz=self.raiz)
        self.assertEqual(r["error"]["codigo"], "runtime-no-instalado", r)

    def test_pivote_comprueba_la_ruta_antes_que_el_runtime(self):
        """Sin paquetes ni runtime, el error es «instala primero», no «falta el runtime»."""
        cat = self.catalogo(
            fila("es_en-prueba"),
            fila("en_pt-prueba", origen="en", destino="pt"),
            fila("es_pt-prueba", destino="pt", tipo="pivote", segmentos=["es_en-prueba", "en_pt-prueba"]),
        )
        r = traduccion.traducir("hola", "es", "pt", acepto_pivote=True, catalogo=cat, raiz=self.raiz)
        self.assertEqual(r["error"]["codigo"], "paquete-no-instalado", r)

    # --- CLI real (contrato JSON v1) ----------------------------------------

    def test_cli_listar_y_forma_invalida(self):
        r = app_api.despachar(["traduccion", "listar", "--json"])
        self.assertEqual(r["version_contrato"], 1)
        self.assertIsNone(r["error"])
        self.assertIn("paquetes", r)
        r = app_api.despachar(["traduccion", "instalar", "x", "--json"])
        self.assertEqual(r["error"]["codigo"], "no-existe")
        r = app_api.despachar(["traduccion", "traducir", "--json-stdin"], io.StringIO(json.dumps({"texto": "hola"})))
        self.assertEqual(r["error"]["codigo"], "par-no-disponible")
        r = app_api.despachar(["traduccion", "listar", "--otra-cosa"])
        self.assertEqual(r["error"]["codigo"], "entrada")

    def test_cli_traducir_sin_runtime_no_dice_error_interno(self):
        """Con paquete real en el catálogo y sin runtime, el CLI devuelve su causa tipada."""
        with mock.patch.object(
            traduccion, "_runtime_argos", side_effect=traduccion.RuntimeNoInstalado("falta Argos")
        ), mock.patch.object(traduccion, "_ruta_activa", return_value="/tmp/paquete-falso"):
            r = app_api.despachar(
                ["traduccion", "traducir", "--json-stdin"],
                io.StringIO(json.dumps({"texto": "hola", "origen": "es", "destino": "en"})),
            )
        self.assertEqual(r["error"]["codigo"], "runtime-no-instalado", r)
        self.assertNotIn("error interno", r["error"]["mensaje"])

    def test_cli_cancelar_no_acepta_traversal(self):
        r = app_api.despachar(["traduccion", "cancelar", "..", "--json"])
        self.assertEqual(r["error"]["codigo"], "no-existe")
        r = app_api.despachar(["traduccion", "cancelar", "../paquetes", "--json"])
        self.assertEqual(r["error"]["codigo"], "no-existe")

    def test_cli_no_responde_error_interno_si_falla_el_catalogo(self):
        """Un fallo no tipado dentro de la orden devuelve su causa, no el mensaje genérico."""
        with mock.patch.object(traduccion, "listar", side_effect=RuntimeError("catálogo ilegible")):
            r = app_api.despachar(["traduccion", "listar", "--json"])
        self.assertEqual(r["error"]["codigo"], "traduccion")
        self.assertIn("catálogo ilegible", r["error"]["mensaje"])

    def test_preparar_sin_volumen_esta_tipado(self):
        """Con el volumen sin montar, el plan no ofrece consentimiento ni un destino falso."""
        with mock.patch.object(traduccion.rutas, "exigir_nvme", side_effect=traduccion.rutas.SinNvme("sin volumen")):
            r = traduccion.preparar("es_en-1_9")
        self.assertEqual(r["error"]["codigo"], "volumen-no-montado")
        self.assertNotIn("destino_final", r)

    def test_espacio_insuficiente(self):
        r = traduccion.preparar("es_en-prueba", catalogo=self.catalogo(fila()), raiz=self.raiz, libre=0)
        self.assertEqual(r["error"]["codigo"], "espacio")

    # --- La URL de la licencia es la canónica de su SPDX -------------------

    def test_url_https_equivocada_de_la_licencia_no_esta_disponible(self):
        """Un enlace HTTPS cualquiera (el paquete, el README, otra licencia) no vale para ninguna licencia conocida."""
        for licencia, canonica in traduccion.LICENCIAS_URL.items():
            for url in ("https://argos-net.com/v1/translate-es_en-1_9.argosmodel", "https://example.com/licencia"):
                with self.subTest(licencia=licencia, url=url):
                    r = traduccion.preparar("es_en-prueba", raiz=self.raiz, libre=100 * 1024**3,
                                            catalogo=self.catalogo(fila(licencia_paquete=licencia, licencia_url=url)))
                    self.assertEqual(r["error"]["codigo"], "no-disponible", r)
                    self.assertIn("canónica", r["error"]["mensaje"])
            with self.subTest(licencia=licencia, url="canónica"):
                r = traduccion.preparar("es_en-prueba", raiz=self.raiz, libre=100 * 1024**3,
                                        catalogo=self.catalogo(fila(licencia_paquete=licencia, licencia_url=canonica)))
                self.assertEqual(r["estado"], "consentimiento-requerido", r)

    def test_pivote_comparte_las_reglas_de_licencia_de_los_directos(self):
        """El pivote no salta la URL canónica, el SPDX ni la atribución; ninguna rama sale antes de comprobarlas."""
        malos = {
            "una URL https equivocada": ({"licencia_url": "https://example.com/wrong-license"}, "canónica"),
            "una licencia en prosa": ({"licencia_paquete": "licencia libre del autor"}, "SPDX"),
            "una licencia vacía": ({"licencia_paquete": "pendiente"}, "sin verificar"),
            "sin fuente de la licencia": ({"licencia_fuente": ""}, "fuente de la licencia"),
            "sin atribución": ({"atribucion": ""}, "atribución"),
        }
        for nombre, (cambio, texto) in malos.items():
            with self.subTest(pivote=nombre):
                cat = self.catalogo(fila("es_en-prueba"), fila("en_pt-prueba", origen="en", destino="pt"),
                                    fila("es_pt-prueba", destino="pt", tipo="pivote",
                                         segmentos=["es_en-prueba", "en_pt-prueba"], **cambio))
                pivote = next(p for p in traduccion.listar(cat)["paquetes"] if p["tipo"] == "pivote")
                self.assertFalse(pivote["disponible"], pivote)
                self.assertTrue(any(texto in d for d in pivote["defectos"]), pivote["defectos"])
                r = traduccion.traducir("hola", "es", "pt", acepto_pivote=True, catalogo=cat, raiz=self.raiz,
                                        runtime=Runtime())
                self.assertEqual(r["error"]["codigo"], "pivote-no-disponible", r)

    def test_pivote_real_con_url_https_equivocada_no_esta_disponible(self):
        """El caso: se parte del catálogo real y solo se cambia la URL de la licencia del pivote."""
        cat = copy.deepcopy(traduccion._catalogo())
        self.assertTrue(next(p for p in traduccion.listar(cat)["paquetes"] if p["tipo"] == "pivote")["disponible"])
        next(p for p in cat["paquetes"] if p["tipo"] == "pivote")["licencia_url"] = "https://example.com/wrong-license"
        pivote = next(p for p in traduccion.listar(cat)["paquetes"] if p["tipo"] == "pivote")
        self.assertFalse(pivote["disponible"], pivote)
        self.assertTrue(any("canónica" in d for d in pivote["defectos"]), pivote["defectos"])

    def test_licencia_sin_url_canonica_conocida_acepta_cualquier_https(self):
        r = traduccion.preparar("es_en-prueba", raiz=self.raiz, libre=100 * 1024**3, catalogo=self.catalogo(
            fila(licencia_paquete="BSD-3-Clause", licencia_url="https://example.com/bsd")))
        self.assertEqual(r["estado"], "consentimiento-requerido", r)

    # --- Aviso de Stanza en el catálogo y en NOTICE ------------------------

    def test_todas_las_atribuciones_y_el_notice_nombran_a_stanza(self):
        filas = traduccion.listar()["paquetes"]
        self.assertEqual(len(filas), 7)  # seis paquetes directos y el pivote
        for p in filas:
            with self.subTest(paquete=p["id"]):
                for clave in ("Stanza", "Apache-2.0", "The Board of Trustees of the Leland Stanford Junior University"):
                    self.assertIn(clave, p["atribucion"])
        notice = Path(LIB).parent / "NOTICE"
        if not notice.is_file():
            self.skipTest("NOTICE no está junto a backend en este árbol")
        texto = notice.read_text(encoding="utf-8")
        for clave in ("Stanza", "Apache-2.0", "The Board of Trustees of the Leland Stanford Junior University"):
            self.assertIn(clave, texto)
        for ident in (p["id"] for p in filas if p["tipo"] == "directo"):
            self.assertIn(ident, texto)

    # --- recursos de Stanza dentro del consentimiento --------------------------

    def test_plan_declara_recursos_y_cuenta_todos_los_bytes(self):
        plan = traduccion.preparar("es_en-prueba", catalogo=self.catalogo(fila()), raiz=self.raiz, libre=100 * 1024**3)
        self.assertEqual(plan["bytes_total"], len(DATOS) + 3 * len(RECURSO))
        self.assertEqual([r["ruta"] for r in plan["recursos"]], [r["ruta"] for r in recursos()])
        self.assertTrue(all(r["url"].startswith("https://") for r in plan["recursos"]))
        # El espacio exigido incluye los recursos: lo justo para el paquete solo no basta.
        def necesario(n):
            return traduccion.espacio.comprobar(self.raiz, n, libre=10**13)["necesario_bytes"]

        total = len(DATOS) + 3 * len(RECURSO)
        r = traduccion.preparar("es_en-prueba", catalogo=self.catalogo(fila()), raiz=self.raiz, libre=necesario(total))
        self.assertEqual(r["estado"], "consentimiento-requerido", r)
        r = traduccion.preparar("es_en-prueba", catalogo=self.catalogo(fila()), raiz=self.raiz, libre=necesario(len(DATOS)))
        self.assertEqual(r["error"]["codigo"], "espacio", r)

    def test_instalar_descarga_los_recursos_dentro_del_paquete_antes_del_humo(self):
        descarga, runtime = Descarga(), RuntimeEspia()
        r = self.instalar(self.catalogo(fila()), descarga=descarga, runtime=runtime)
        self.assertEqual(r["estado"], "ok", r)
        self.assertEqual(runtime.recursos, sorted(x["ruta"] for x in recursos()))
        self.assertEqual(len(descarga.urls), 4)
        activo = os.path.join(self.raiz, "paquetes", "es_en-prueba", "stanza")
        with open(os.path.join(activo, "resources.json"), "rb") as f:
            self.assertEqual(f.read(), RECURSO)

    def test_recurso_alterado_no_activa_y_no_deja_residuos(self):
        cat = self.catalogo(fila())
        self.assertEqual(self.instalar(cat)["estado"], "ok")
        activo = os.path.realpath(os.path.join(self.raiz, "paquetes", "es_en-prueba"))
        r = self.instalar(cat, descarga=Descarga(recurso=b"otro"))
        self.assertEqual(r["error"]["codigo"], "hash-distinto", r)
        self.assertEqual(os.path.realpath(os.path.join(self.raiz, "paquetes", "es_en-prueba")), activo)
        self.assertEqual(len(os.listdir(os.path.join(self.raiz, ".versiones"))), 1)
        self.assertFalse(os.path.exists(os.path.join(self.raiz, ".staging", "es_en-prueba")))

    def test_fila_sin_recursos_o_con_ruta_insegura_no_esta_disponible(self):
        casos = {"sin recursos": None, "vacíos": [], "ruta con ..": [{**recursos()[0], "ruta": "../fuera.json"}],
                 "ruta absoluta": [{**recursos()[0], "ruta": "/etc/x"}], "sin hash": [{**recursos()[0], "sha256": ""}],
                 "http": [{**recursos()[0], "url": "http://example.invalid/x"}]}
        for nombre, valor in casos.items():
            with self.subTest(caso=nombre):
                r = traduccion.preparar("es_en-prueba", catalogo=self.catalogo(fila(recursos=valor)), raiz=self.raiz,
                                        libre=100 * 1024**3)
                self.assertEqual(r["error"]["codigo"], "no-disponible", r)
                self.assertIn("recursos", r["error"]["mensaje"])

    def test_catalogo_real_fija_los_recursos_por_commit(self):
        for p in traduccion.listar()["paquetes"]:
            if p["tipo"] != "directo":
                continue
            with self.subTest(paquete=p["id"]):
                self.assertEqual(sorted(r["ruta"].split("/")[-1] for r in p["recursos"]).count("resources.json"), 1)
                for r in p["recursos"]:
                    self.assertRegex(r["url"], r"/[0-9a-f]{40}/")
                    self.assertRegex(r["sha256"], r"^[0-9a-f]{64}$")

    # --- El almacenamiento falla tipado por el CLI real --------------------

    def _cli_con_catalogo(self, cat):
        ruta = os.path.join(self.tmp, "catalogo.json")
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump(cat, f)
        return ruta

    def test_cli_catalogo_ilegible_responde_almacenamiento(self):
        ruta = self._cli_con_catalogo(self.catalogo(fila()))
        os.chmod(ruta, 0)
        self.addCleanup(os.chmod, ruta, 0o600)
        with mock.patch.object(traduccion, "CATALOGO", ruta):
            for orden in (["listar", "--json"], ["instalar", "es_en-prueba", "--json"], ["cancelar", "es_en-prueba", "--json"]):
                with self.subTest(orden=orden):
                    r = app_api.despachar(["traduccion", *orden])
                    self.assertEqual(r["error"]["codigo"], "almacenamiento", r)
                    self.assertNotIn("error interno", r["error"]["mensaje"])
        os.chmod(ruta, 0o600)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write("{ no es json")
        with mock.patch.object(traduccion, "CATALOGO", ruta):
            r = app_api.despachar(["traduccion", "listar", "--json"])
        self.assertEqual(r["error"]["codigo"], "almacenamiento", r)

    def test_cli_catalogo_ausente_responde_almacenamiento(self):
        with mock.patch.object(traduccion, "CATALOGO", os.path.join(self.tmp, "no-existe.json")):
            r = app_api.despachar(["traduccion", "listar", "--json"])
        self.assertEqual(r["error"]["codigo"], "almacenamiento", r)

    def test_cli_oserror_del_estado_responde_almacenamiento_y_vuelve_atras(self):
        """El `OSError` al guardar el estado sale por el CLI real como `almacenamiento` y el paquete no queda activo."""
        ruta = self._cli_con_catalogo(self.catalogo(fila()))
        with mock.patch.object(traduccion, "CATALOGO", ruta), mock.patch.object(traduccion.rutas, "NVME", self.tmp), \
                mock.patch.object(traduccion.rutas, "exigir_nvme"), \
                mock.patch.object(traduccion.rutas, "estado", lambda nombre: os.path.join(self.tmp, nombre)), \
                mock.patch.object(traduccion, "_descargar", Descarga()), \
                mock.patch.object(traduccion, "_runtime_argos", return_value=Runtime()), \
                mock.patch.object(traduccion.util, "guardar_json", side_effect=OSError("estado ilegible")):
            r = app_api.despachar(["traduccion", "instalar", "es_en-prueba", "--json-stdin"],
                                  io.StringIO('{"consentimiento": true}'))
        self.assertEqual(r["error"]["codigo"], "almacenamiento", r)
        self.assertNotIn("error interno", r["error"]["mensaje"])
        self.assertFalse(os.path.lexists(os.path.join(self.tmp, "traduccion", "paquetes", "es_en-prueba")))

    # --- La causa de la extracción no se disfraza de paquete dañado --------

    def test_extraccion_clasifica_disco_zip_y_otros_fallos(self):
        cat = self.catalogo(fila())
        casos = [
            (OSError(errno.ENOSPC, "No space left on device"), "espacio", False),
            (OSError(errno.EDQUOT, "Disc quota exceeded"), "espacio", False),
            (OSError(errno.EIO, "Input/output error"), "activacion", True),
            (zipfile.BadZipFile("no es un zip"), "paquete-danado", True),
        ]
        for fallo, codigo, reintentar in casos:
            with self.subTest(fallo=repr(fallo)), mock.patch.object(traduccion, "_extraer", self.extraer_real), \
                    parches_motores.parchear(traduccion.motores, "_extraer_zip", side_effect=fallo):
                r = self.instalar(cat)
                self.assertEqual(r["error"]["codigo"], codigo, r)
                self.assertEqual(r["reintentar"], reintentar)
                self.assertFalse(os.path.lexists(os.path.join(self.raiz, "paquetes", "es_en-prueba")))

    def test_zip_corrupto_real_es_paquete_danado(self):
        with mock.patch.object(traduccion, "_extraer", self.extraer_real):
            r = self.instalar(self.catalogo(fila()))  # los bytes del doble no son un ZIP
        self.assertEqual(r["error"]["codigo"], "paquete-danado", r)

    # --- El propio .staging enlazado fuera de la raíz ----------------------

    def test_cancelar_no_sigue_un_staging_enlazado_a_una_carpeta_externa(self):
        ajena = os.path.join(self.tmp, "ajena")
        os.makedirs(os.path.join(ajena, "es_en-prueba"))
        centinela = os.path.join(ajena, "es_en-prueba", "no-borrar.txt")
        open(centinela, "w").close()
        os.symlink(ajena, os.path.join(self.raiz, ".staging"))
        r = traduccion.cancelar("es_en-prueba", catalogo=self.catalogo(fila()), raiz=self.raiz)
        self.assertEqual(r["error"]["codigo"], "entrada", r)
        self.assertTrue(os.path.isfile(centinela))

    # --- Dos procesos, un solo trabajo por paquete --------------------------

    def test_dos_procesos_con_el_mismo_paquete_la_segunda_orden_responde_ocupado(self):
        senales = os.path.join(self.tmp, "senales")
        os.makedirs(senales)
        cat = self.catalogo(fila())
        guion = (
            "import json, os, sys, time\nfrom unittest import mock\nsys.path.insert(0, sys.argv[1])\n"
            "from gestor_modelos import traduccion\nfrom gestor_modelos.pruebas import test_traduccion as T\n"
            "raiz, estado, senales = sys.argv[2:5]\ncat = json.loads(sys.argv[5])\n"
            "def lenta(url, destino, n, sha):\n    open(os.path.join(senales, 'dentro'), 'w').close()\n"
            "    while not os.path.exists(os.path.join(senales, 'seguir')):\n        time.sleep(0.05)\n"
            "    T.Descarga()(url, destino, n, sha)\n"
            "with mock.patch.object(traduccion, '_extraer', side_effect=T._extraer_falso):\n"
            "    r = traduccion.instalar('es_en-prueba', {'consentimiento': True}, catalogo=cat, raiz=raiz,"
            " estado_path=estado, descargar=lenta, runtime=T.Runtime(), libre=10**13)\nprint(r['estado'])\n"
        )
        primero = subprocess.Popen([sys.executable, "-c", guion, LIB, self.raiz, self.estado, senales, json.dumps(cat)],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(primero.kill)
        limite = time.time() + 60
        while not os.path.exists(os.path.join(senales, "dentro")):
            if primero.poll() is not None:
                self.fail(primero.stderr.read())
            self.assertLess(time.time(), limite, "el primer proceso no llegó a la descarga")
            time.sleep(0.05)
        descarga = Descarga()
        for orden in (lambda: self.instalar(cat, descarga=descarga),
                      lambda: traduccion.reparar("es_en-prueba", {"consentimiento": True}, catalogo=cat, raiz=self.raiz,
                                                 estado_path=self.estado, descargar=descarga, runtime=Runtime(),
                                                 libre=10**13),
                      lambda: traduccion.cancelar("es_en-prueba", catalogo=cat, raiz=self.raiz)):
            r = orden()
            self.assertEqual(r["error"]["codigo"], "ocupado", r)
            self.assertTrue(r["reintentar"])
        self.assertEqual(descarga.llamadas, 0)
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, ".staging", "es_en-prueba")))  # el staging ajeno sigue
        open(os.path.join(senales, "seguir"), "w").close()
        salida, error = primero.communicate(timeout=60)
        self.assertEqual((primero.returncode, salida.strip()), (0, "ok"), error)
        self.assertEqual(self.instalar(cat)["estado"], "ok")  # liberado el cerrojo, la orden vuelve a funcionar


if __name__ == "__main__":
    unittest.main()
