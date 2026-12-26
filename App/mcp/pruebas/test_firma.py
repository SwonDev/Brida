"""Firma Ed25519 de las decisiones: vectores de la RFC 8032 y rechazos.

El verificador es el que usa el servidor. El firmante de prueba debe reproducir los vectores,
para que las pruebas de confirmación firmen de verdad y no con una simulación.
"""

import unittest

from brida_mcp.firma import L, mensaje_decision, verificar

from .firma_prueba import firmar

# RFC 8032, sección 7.1, TEST 1 y TEST 2.
VECTORES = [
    {
        "secreto": "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
        "publica": "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
        "mensaje": b"",
        "firma": ("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555"
                  "fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"),
    },
    {
        "secreto": "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
        "publica": "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
        "mensaje": bytes.fromhex("72"),
        "firma": ("92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da"
                  "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"),
    },
]


class VectoresRfc8032(unittest.TestCase):
    def test_el_verificador_acepta_los_vectores_de_la_rfc(self):
        for vector in VECTORES:
            with self.subTest(publica=vector["publica"][:8]):
                self.assertTrue(verificar(bytes.fromhex(vector["publica"]), vector["mensaje"],
                                          bytes.fromhex(vector["firma"])))

    def test_el_firmante_de_prueba_reproduce_los_vectores(self):
        for vector in VECTORES:
            with self.subTest(publica=vector["publica"][:8]):
                firma = firmar(bytes.fromhex(vector["secreto"]), vector["mensaje"])
                self.assertEqual(firma.hex(), vector["firma"])


class RechazosFirma(unittest.TestCase):
    def setUp(self):
        self.vector = VECTORES[1]
        self.publica = bytes.fromhex(self.vector["publica"])
        self.mensaje = self.vector["mensaje"]
        self.firma = bytes.fromhex(self.vector["firma"])

    def test_mensaje_alterado_no_verifica(self):
        self.assertFalse(verificar(self.publica, self.mensaje + b"x", self.firma))

    def test_firma_alterada_no_verifica(self):
        alterada = bytearray(self.firma)
        alterada[10] ^= 0x01

        self.assertFalse(verificar(self.publica, self.mensaje, bytes(alterada)))

    def test_escalar_s_fuera_de_rango_no_verifica(self):
        s = int.from_bytes(self.firma[32:], "little") + L
        fuera = self.firma[:32] + s.to_bytes(32, "little")

        self.assertFalse(verificar(self.publica, self.mensaje, fuera))

    def test_clave_de_otro_no_verifica(self):
        otra = bytes.fromhex(VECTORES[0]["publica"])

        self.assertFalse(verificar(otra, self.mensaje, self.firma))

    def test_longitudes_invalidas_no_verifican(self):
        self.assertFalse(verificar(self.publica[:31], self.mensaje, self.firma))
        self.assertFalse(verificar(self.publica, self.mensaje, self.firma[:63]))
        self.assertFalse(verificar(b"\x00" * 32, self.mensaje, self.firma))

    def test_la_decision_queda_ligada_a_confirmacion_herramienta_argumentos_caducidad_y_resultado(self):
        huella = "b" * 64
        base = mensaje_decision("abc", "ui_filtrar", huella, 1_700_000_000_000, "aprobada")
        self.assertEqual(base.decode(),
                         f"brida-decision/v2|abc|ui_filtrar|{huella}|1700000000000|aprobada")
        self.assertNotEqual(base, mensaje_decision("abd", "ui_filtrar", huella,
                                                   1_700_000_000_000, "aprobada"))
        self.assertNotEqual(base, mensaje_decision("abc", "ui_comando", huella,
                                                   1_700_000_000_000, "aprobada"))
        self.assertNotEqual(base, mensaje_decision("abc", "ui_filtrar", "c" * 64,
                                                   1_700_000_000_000, "aprobada"))
        # Una caducidad distinta cambia el mensaje: alargar la aprobación invalida la firma.
        self.assertNotEqual(base, mensaje_decision("abc", "ui_filtrar", huella,
                                                   1_700_000_300_000, "aprobada"))
        self.assertNotEqual(base, mensaje_decision("abc", "ui_filtrar", huella,
                                                   1_700_000_000_000, "cancelada"))
