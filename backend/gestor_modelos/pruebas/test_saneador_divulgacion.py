"""Saneador y política de divulgación: lista positiva, redacción de secretos y datos del equipo, vista
previa, fallo cerrado y retirada de campos. El corpus usa secretos SINTÉTICOS (prefijos
«sintetico»; ningún secreto real); el saneador es puro y no toca estado, red ni archivos."""
# portabilidad: fixture sintético — corpus del saneador de divulgación: secretos «sintetico» de mentira.

from __future__ import annotations

import getpass
import os
import socket
import sys
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import saneador_divulgacion as sd  # noqa: E402

USUARIO = "sinteticousuario"
ANFITRION = "mac-sintetica"

# Secretos y datos del equipo SINTÉTICOS que nunca deben aparecer en la salida.
SECRETOS = (
    "hf_sinteticoAAAAAAAAAAAAAAAAAAAAAA",
    "sk-ant-sintetico00000000000000000000000000",
    "ghp_sinteticoBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
    "api_key=sinteticaKEY123456",
    "password=sinteticaPASS789",
    "Bearer sinteticaBT999",
)
DATOS = (
    "/Users/sinteticousuario/proy/main.py",
    "/Users/sinteticousuario/log.txt",
    "10.0.0.1",
    "mac-sintetica.local",
)

# El mismo contenido sensible en los cinco formatos que puede llegar como adjunto.
FORMATOS = {
    "texto": "El asistente falló: hf_sinteticoAAAAAAAAAAAAAAAAAAAAAA y sk-ant-sintetico00000000000000000000000000",
    "url": ("https://user:sinteticaPASS789@ejemplo.com/descarga"
            "?token=hf_sinteticoBBBBBBBBBBBBBBBBBBBBBBBBBB&api_key=sinteticaKEY123456"),
    "config": ("api_key: hf_sinteticoCCCCCCCCCCCCCCCCCCCCCCCCCC\n"
               "password: sinteticaPASS789\nBearer sinteticaBT999"),
    "traza": ('Traceback (most recent call last):\n'
              '  File "/Users/sinteticousuario/proy/main.py", line 3, in cargar\n'
              '    usar(hf_sinteticoDDDDDDDDDDDDDDDDDDDDDDDDDD)'),
    "ocr": "Captura: error en 10.0.0.1 token hf_sinteticoEEEEEEEEEEEEEEEEEEEEEEEEEE en mac-sintetica.local, usuario sinteticousuario",
}

# Nada de esto puede salir: secretos, datos del equipo e identificadores de la máquina.
PROHIBIDO = (list(SECRETOS) + list(DATOS) + [USUARIO, ANFITRION, f"{ANFITRION}.local",
                                             "sinteticaPASS789", "sinteticaKEY123456", "ejemplo.com"])


def _strings(valor):
    """Todas las cadenas (claves y valores) de una estructura anidada."""
    if isinstance(valor, dict):
        for clave, hijo in valor.items():
            yield str(clave)
            yield from _strings(hijo)
    elif isinstance(valor, list):
        for hijo in valor:
            yield from _strings(hijo)
    elif isinstance(valor, str):
        yield valor


class _Base(unittest.TestCase):
    """Identificadores de máquina simulados: usuario y hostname no deben divulguen jamás."""

    def setUp(self):
        usuario = mock.patch.object(getpass, "getuser", return_value=USUARIO)
        anfitrion = mock.patch.object(socket, "gethostname", return_value=ANFITRION)
        usuario.start(); anfitrion.start()
        self.addCleanup(usuario.stop); self.addCleanup(anfitrion.stop)


class TestCorpus(_Base):
    """0 fugas de secretos y datos del equipo en los cinco formatos de adjunto."""

    def test_cinco_formatos_no_divulgan_nada(self):
        for formato, texto in FORMATOS.items():
            limpio = sd.sanear_texto(texto)
            for malo in PROHIBIDO:
                self.assertNotIn(malo, limpio, f"fuga de {malo!r} en el formato {formato}")

    def test_reutiliza_el_detector_unico_de_privacidad(self):
        # Un bloque PEM solo lo capta el detector unificado de `privacidad`: prueba de delegación.
        pem = "-----BEGIN PRIVATE KEY-----\ncuerpo sintético\n-----END PRIVATE KEY-----"
        limpio = sd.sanear_texto(pem)
        self.assertNotIn("BEGIN PRIVATE KEY", limpio)
        self.assertNotIn("cuerpo", limpio)

    def test_caso_completo_no_divulga_y_omite_lo_no_previsto(self):
        caso = {
            "version_contrato": 1,
            "id": "cas_0123456789abcdef",
            "estado": "diagnosticando",
            "origen": "adjunto",
            "modelo": "Qwen4-35B-A3B",
            "adjuntos": [{"id": "ad_aaaaaaaaaaaaaaaa", "tipo": "log",
                          "nombre": "log-sinteticousuario.txt", "bytes": 2048}],
            "evidencias": [{"id": "ev_bbbbbbbbbbbbbbbb", "fuente": "adjunto",
                            "referencia": "/Users/sinteticousuario/log.txt",
                            "resumen": "fallo con hf_sinteticoAAAAAAAAAAAAAAAAAAAAAA en /Users/sinteticousuario",
                            "capturado": "2026-12-07T00:00:00Z"}],
            "hallazgos": [{"id": "ha_cccccccccccccccc", "codigo": "cache_corrupta", "origen": "adjunto",
                           "resumen": "JSON roto en 10.0.0.1", "evidencias": ["ev_bbbbbbbbbbbbbbbb"]}],
        }
        resultado = sd.saneador(caso)
        texto = "\n".join(list(_strings(resultado["datos"])) + [resultado["preview"]])
        for malo in PROHIBIDO:
            self.assertNotIn(malo, texto, f"fuga de {malo!r} en el payload")
        # Lista positiva: lo no previsto se omite; los IDs opacos y el código se conservan.
        self.assertIn("adjuntos[].nombre", resultado["omitidos"])
        self.assertIn("evidencias[].referencia", resultado["omitidos"])
        self.assertIn("version_contrato", resultado["omitidos"])
        self.assertNotIn("nombre", resultado["datos"]["adjuntos"][0])
        self.assertEqual(resultado["datos"]["id"], "cas_0123456789abcdef")
        self.assertEqual(resultado["datos"]["hallazgos"][0]["codigo"], "cache_corrupta")
        # El texto divulgable queda redactado, no vacío ni omitido en exceso.
        self.assertIn("***", resultado["datos"]["evidencias"][0]["resumen"])


class TestFalloCerrado(_Base):
    """Lo que no se puede clasificar no sale."""

    def test_valor_no_clasifiable_se_omite(self):
        resultado = sd.saneador({"modelo": {"no", "clasifiable"}, "id": "cas_1111111111111111"})
        self.assertIn("modelo", resultado["omitidos"])
        self.assertNotIn("no", list(_strings(resultado["datos"])))
        self.assertEqual(resultado["datos"]["id"], "cas_1111111111111111")

    def test_campo_no_divulgable_nunca_sale_aunque_tenga_texto_seguro(self):
        resultado = sd.saneador({"nombre": "archivo segurasinsecretos.txt", "codigo": "permisos"})
        self.assertIn("nombre", resultado["omitidos"])
        self.assertNotIn("archivo", resultado["preview"])
        self.assertEqual(resultado["datos"]["codigo"], "permisos")

    def test_payload_benigno_sobrevive_sin_omision_en_exceso(self):
        # La verificación de fallo cerrado no debe vaciar un payload legítimo: lo sano se conserva.
        caso = {
            "version_contrato": 1, "id": "cas_9999999999999999", "estado": "abierto",
            "origen": "diagnostico", "modelo": "Qwen4-35B-A3B",
            "capacidad": {"modelo": "Qwen4-35B-A3B", "modalidades": ["texto"], "contexto": 32000, "local": True},
            "hallazgos": [{"id": "ha_0000000000000000", "codigo": "motor_caido", "origen": "catalogo",
                           "resumen": "el motor no responde al servicio", "evidencias": []}],
        }
        resultado = sd.saneador(caso)
        self.assertEqual(resultado["omitidos"], ["version_contrato"])
        self.assertEqual(resultado["datos"]["capacidad"]["contexto"], 32000)
        self.assertEqual(resultado["datos"]["hallazgos"][0]["resumen"], "el motor no responde al servicio")


class TestRetiradaYPrevia(_Base):
    """La persona retira campos y ve el payload exacto antes de enviarlo."""

    def test_retirar_un_campo_lo_quita_del_payload(self):
        caso = {"id": "cas_2222222222222222", "estado": "abierto",
                "evidencias": [{"id": "ev_3333333333333333", "resumen": "hf_sinteticoAAAAAAAAAAAAAAAAAAAAAA"}]}
        resultado = sd.saneador(caso, retirar={"resumen"})
        self.assertIn("evidencias[].resumen", resultado["retirados"])
        self.assertNotIn("resumen", resultado["datos"]["evidencias"][0])
        self.assertNotIn("hf_sintetico", resultado["preview"])
        self.assertEqual(resultado["datos"]["id"], "cas_2222222222222222")

    def test_vista_previa_muestra_el_payload_saneado(self):
        resultado = sd.saneador({"id": "cas_4444444444444444",
                                 "hallazgos": [{"codigo": "motor_caido",
                                                "resumen": "token hf_sinteticoBBBBBBBBBBBBBBBBBBBBBBBBBB"}]})
        self.assertIn("motor_caido", resultado["preview"])
        self.assertIn("***", resultado["preview"])
        self.assertNotIn("hf_sintetico", resultado["preview"])


if __name__ == "__main__":
    unittest.main()