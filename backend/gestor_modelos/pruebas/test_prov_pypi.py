"""PROV-PYPI · los proveedores declarados coinciden con los hosts que Brida contacta de verdad.

Dos garantías: (1) la declaración de red del nodo de aceleración sale de sus constantes, así que
cambiar una URL cambia la declaración; (2) cada host que contactan las funciones de red citadas —las
de PyPI y las del Cua Driver— figura en la tabla de PRIVACY.md, que es la fuente que ve el usuario.
Sin red: las peticiones son dobles que registran la URL y nunca salen del proceso.
"""

from __future__ import annotations

import json
import os
import shutil
import tempfile
import unittest
import urllib.request
from unittest import mock
from urllib.parse import urlsplit

from gestor_modelos import aceleracion_applesilicon as aa
from gestor_modelos import cua_driver as cd
from gestor_modelos import mlx_entornos
from gestor_modelos import motores
from gestor_modelos import rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores

_PINS_REALES = aa.DEPENDENCIAS_FIJADAS


def _privacy() -> str:
    """Texto de PRIVACY.md. La batería aislada copia el backend sin la raíz; `GESTOR_APP_ROOT` dice dónde está."""
    raiz = os.environ.get("GESTOR_APP_ROOT") or os.path.join(os.path.dirname(os.path.abspath(__file__)), *[os.pardir] * 3)
    with open(os.path.join(raiz, "docs", "PRIVACY.es.md"), encoding="utf-8") as fh:
        return fh.read()


def _hosts(urls) -> set[str]:
    return {urlsplit(u).hostname for u in urls}


def _hosts_de_fila(fila: str) -> list[str]:
    """Hosts exactos de la columna «Destino» de una fila de la tabla (`a`, `b` → ["a", "b"])."""
    return [h.strip().strip("`") for h in fila.split("|")[1].split(",") if h.strip()]


def _host_declarado(texto: str, host: str) -> bool:
    """El host figura, tal cual, en la columna «Destino» de alguna fila de la tabla, no en la prosa de otra columna."""
    return any(host in _hosts_de_fila(fila) for fila in texto.splitlines() if fila.startswith("|"))


def _host_declarado_en_fila_de_cua(texto: str, host: str) -> bool:
    """El host figura en la columna «Destino» de una fila que describe el Cua Driver."""
    return any(host in _hosts_de_fila(fila) and "Cua Driver" in fila
               for fila in texto.splitlines() if fila.startswith("|"))


class TestProveedoresDesdeConstantes(unittest.TestCase):
    def test_red_declara_los_hosts_de_sus_constantes(self):
        self.assertEqual(
            aa._red_para("activar", False)["proveedores"], ["github.com", "files.pythonhosted.org"]
        )

    def test_cambiar_el_repo_cambia_la_declaracion(self):
        with mock.patch.object(aa, "REPO", "https://git.ejemplo.invalid/o/r.git"):
            self.assertEqual(
                aa._red_para("activar", False)["proveedores"],
                ["git.ejemplo.invalid", "files.pythonhosted.org"],
            )

    def test_cambiar_las_ruedas_cambia_la_declaracion(self):
        pins = tuple(
            dict(p, url=p["url"].replace("files.pythonhosted.org", "espejo.ejemplo.invalid"))
            for p in _PINS_REALES
        )
        with mock.patch.object(aa, "DEPENDENCIAS_FIJADAS", pins), mock.patch.object(
            aa, "URL_PERMITIDA", "https://espejo.ejemplo.invalid/packages/"
        ):
            self.assertEqual(
                aa._red_para("activar", False)["proveedores"], ["github.com", "espejo.ejemplo.invalid"]
            )

    def test_sin_red_y_desactivar_no_declaran_proveedores(self):
        self.assertEqual(aa._red_para("activar", True)["proveedores"], [])
        self.assertEqual(aa._red_para("desactivar", False)["proveedores"], [])


class TestHostsContactadosFiguranEnPrivacy(unittest.TestCase):
    def setUp(self):
        self.texto = _privacy()

    def test_metadatos_de_pypi_van_solo_a_pypi_org(self):
        vistos: list[str] = []

        def doble(url, *args, **kwargs):
            vistos.append(url)
            return {"info": {"version": "1.0"}, "urls": [], "releases": {"1.0": []}}

        with mock.patch.object(mlx_entornos, "_json_web", side_effect=doble):
            mlx_entornos.pypi_json("rapid-mlx")
        with parches_motores.parchear(motores, "_get_json", side_effect=doble):
            for origen in ({"paquete": "rapid-mlx"}, {"paquete": "rapid-mlx", "version_fijada": "1.0"}):
                # Sin rueda para este Mac la función se detiene después de consultar: basta la petición.
                with self.assertRaises(motores.SinMotor):
                    motores._ultima_pypi({"nombre": "rapid-mlx"}, origen, set())
        self.assertEqual(len(vistos), 3)
        self.assertEqual(_hosts(vistos), {"pypi.org"})
        self.assertTrue(_host_declarado(self.texto, "pypi.org"))

    def test_sdist_consulta_pypi_org_antes_de_bajar_nada(self):
        vistos: list[str] = []

        def doble(url):
            vistos.append(url)
            return {"urls": []}  # PyPI sin sdist con ese sha256: la función se detiene antes de descargar

        etapa = tempfile.mkdtemp(dir=rutas.BRIDA_TMP)
        self.addCleanup(shutil.rmtree, etapa, True)
        m = {"nombre": "p", "origen": {"sdist_permitidos": [{"paquete": "p", "version": "1.0", "sha256": "0" * 64}]}}
        with parches_motores.parchear(motores, "_get_json", side_effect=doble), parches_motores.parchear(
            motores, "_descargar"
        ) as descargar:
            with self.assertRaises(motores.SinMotor):
                motores._compilar_sdist(m, etapa, "python3", "", "uv")
        descargar.assert_not_called()
        self.assertEqual(vistos, ["https://pypi.org/pypi/p/1.0/json"])
        self.assertTrue(_host_declarado(self.texto, "pypi.org"))

    def test_ruedas_fijadas_van_a_files_pythonhosted_declarado(self):
        urls = [pin["url"] for pin in _PINS_REALES]
        for url in urls:
            mlx_entornos._validar_url_pypi(url)  # la descarga solo acepta este host
        self.assertEqual(_hosts(urls), {"files.pythonhosted.org"})
        self.assertTrue(_host_declarado(self.texto, "files.pythonhosted.org"))

    def test_comprobador_detecta_un_host_que_la_tabla_no_declara(self):
        # Mutación: quitar files.pythonhosted.org del destino de la fila que lo declara debe dar falso, aunque
        # otra fila (o la prosa de la misma) lo nombre. Se localiza por host exacto, no por el orden de la tabla.
        lineas = self.texto.splitlines()
        filas = [i for i, fila in enumerate(lineas)
                 if fila.startswith("|") and "files.pythonhosted.org" in _hosts_de_fila(fila)]
        self.assertEqual(len(filas), 1)
        columnas = lineas[filas[0]].split("|")
        resto = [f"`{h}`" for h in _hosts_de_fila(lineas[filas[0]]) if h != "files.pythonhosted.org"]
        columnas[1] = " " + ", ".join(resto) + " "
        lineas[filas[0]] = "|".join(columnas)
        sin_pythonhosted = "\n".join(lineas)
        self.assertFalse(_host_declarado(sin_pythonhosted, "files.pythonhosted.org"))
        self.assertFalse(_host_declarado(self.texto, "pythonhosted.org"))
        self.assertFalse(_host_declarado(self.texto, "ejemplo.invalid"))


class TestHostsCuaDriverFiguranEnPrivacy(unittest.TestCase):
    """Los hosts que el Cua Driver contacta de verdad figuran en la tabla de PRIVACY.md."""

    def setUp(self):
        self.texto = _privacy()

    def test_el_canal_npm_declara_registry_npmjs_org(self):
        vistos: list[str] = []

        class _Respuesta:
            def __init__(self, contenido: bytes):
                self._contenido = contenido

            def read(self):
                return self._contenido

            def __enter__(self):
                return self

            def __exit__(self, *_):
                return False

        def doble(req, *args, **kwargs):
            vistos.append(req.full_url)
            return _Respuesta(json.dumps({"version": "9.9.9"}).encode())

        with mock.patch.object(urllib.request, "urlopen", doble):
            self.assertEqual(cd._ultima_estable(), "9.9.9")
        self.assertEqual(_hosts(vistos), {"registry.npmjs.org"})
        self.assertTrue(_host_declarado_en_fila_de_cua(self.texto, "registry.npmjs.org"))

    def test_las_descargas_del_cua_declaran_github_y_rekor(self):
        vistos: list[str] = []
        etapa = tempfile.mkdtemp(dir=rutas.BRIDA_TMP)
        self.addCleanup(shutil.rmtree, etapa, True)

        def doble(url, destino):
            vistos.append(url)
            contenido = ({"rekorBundle": {"Payload": {"logIndex": 7}}}
                         if url.endswith(".sigstore.json") else {"entrada": {}})
            with open(destino, "w", encoding="utf-8") as fh:
                json.dump(contenido, fh)
            return "0" * 64

        # El doble no verifica de verdad: la reconstrucción y la verificación del bundle se detienen,
        # pero las dos descargas (el cosign de github y la entrada de Rekor) ya quedaron registradas.
        with mock.patch.object(cd, "_bundle_sigstore", return_value={}), mock.patch.object(
            cd, "_verificar_sigstore", side_effect=cd.ErrorCua("origen", "doble de prueba")
        ):
            with self.assertRaises(cd.ErrorCua):
                cd._origen_verificado("0.73.8", "cua-driver-rs-v0.73.8",
                                      cd.ASSET.format(v="0.73.8"), "0" * 64, etapa, doble)
        self.assertEqual(_hosts(vistos), {"github.com", "rekor.sigstore.dev"})
        self.assertTrue(_host_declarado_en_fila_de_cua(self.texto, "github.com"))
        self.assertTrue(_host_declarado_en_fila_de_cua(self.texto, "rekor.sigstore.dev"))

    def test_la_verificacion_declara_el_tuf_de_sigstore(self):
        # La verificación en línea lee la raíz de confianza de DEFAULT_TUF_URL (sigstore 4.6.0).
        self.assertTrue(_host_declarado_en_fila_de_cua(self.texto, "tuf-repo-cdn.sigstore.dev"))


if __name__ == "__main__":
    unittest.main()
