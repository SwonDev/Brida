"""La firma v2 cubre la herramienta, sus argumentos y su caducidad.

Reproduce el escenario del informe: el usuario aprueba una acción (`entrenamiento_lora_lanzar`) y un
proceso local con escritura en el directorio de datos reescribe `pendientes/<cid>.json` para
convertirla en una destructiva (`entrenamiento_lora_cancelar`) con otros argumentos. Antes del arreglo (v1) la
firma seguía valiendo y la acción se ejecutaba; ahora el consumo devuelve INVALIDA o NO_COINCIDE
y la herramienta no se ejecuta.

Cubre además la repetición: una aprobación consumida no se puede reutilizar aunque se recreen el pendiente y
la decisión, y reescribir la caducidad invalida la firma. Hay un control positivo (la aprobación sin manipular
sí se ejecuta una vez) para que «no se ejecutó» no sea una afirmación vacía: el invocador registra cada
ejecución real en `self.ejecutadas`.

Contra una versión v1 (que vuelve a firmar `brida-decision/v1|<cid>|<decisión>`) estas pruebas fallan por
comportamiento: el resultado es «ejecutada» y `self.ejecutadas` deja de estar vacío.
"""

import json
import unittest
from pathlib import Path

from brida_mcp.confirmaciones import Confirmaciones, EstadoConfirmacion, FirmaInvalida
from brida_mcp.firma import mensaje_decision, verificar
from brida_mcp.herramientas import construir_catalogo
from brida_mcp.nucleo import MOTIVO_POR_ESTADO, Invocador, huella
from brida_mcp.servidor import Servidor

from .ayudas import catalogo_backend, directorio_temporal
from .firma_prueba import clave_publica, firmar, firmar_decision, nuevo_par

BENIGNA = "entrenamiento_lora_lanzar"
DESTRUCTIVA = "entrenamiento_lora_cancelar"
ARGUMENTOS_BENIGNOS = {"receta": "krea2-raw-lora", "carpeta": "/datos"}
# Un valor que el esquema admite: la sustitución llega hasta la verificación de la firma.
ARGUMENTOS_SUSTITUIDOS = {"trabajo_id": "job-01"}
MOTIVO_FIRMA_INVALIDA = MOTIVO_POR_ESTADO[EstadoConfirmacion.INVALIDA]
MOTIVO_YA_USADA = MOTIVO_POR_ESTADO[EstadoConfirmacion.DESCONOCIDA]
MOTIVO_CADUCADA = MOTIVO_POR_ESTADO[EstadoConfirmacion.CADUCADA]

# Vector fijo compartido con AsistenteDecisionEd25519Tests.swift: misma semilla (RFC 8032 TEST 1),
# mismo mensaje y la misma pública. `FIRMA_PYTHON` es la determinista que produce `firmar`; la de
# CryptoKit no es reproducible byte a byte (firma Ed25519 aleatorizada), así que se guarda una real
# y se exige que este verificador la acepte: es lo que de verdad cruza Swift → servidor.
VECTOR = {
    "semilla": "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
    "cid": "Ab3_xY9-qW2-zQ7mNp5tR",
    "herramienta": "ui_filtrar",
    "huella": "bacc4c9b6bda131ccb7bdcd98008a0fbcc2bf079626265a9bacc886f63511d1c",
    "expira_ms": 1_700_000_000_000,
    "publica": "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
    "mensaje": ("brida-decision/v2|Ab3_xY9-qW2-zQ7mNp5tR|ui_filtrar|"
                "bacc4c9b6bda131ccb7bdcd98008a0fbcc2bf079626265a9bacc886f63511d1c|"
                "1700000000000|aprobada"),
    "firma_python": ("a1739f012724ed770ef55ab475f873f44dff3470c69008d676a7789ef85274f0"
                     "9c25131d05206d9560ccf8566eaae5c37abdd2af375b6ab4abd1ccc1df748102"),
    "firma_cryptokit": ("d22564b72f9886a01681c082387d9c9a08e7aeeab2e56b31844759547c6f77ca"
                        "79f188d88f3a9812bab9aff316908ed715be1b85120bfee90b13535d0e695702"),
}


class ModelosFalsos:
    """Doble mínimo: ninguna prueba llama al modelos-control real."""

    def ejecutar(self, operacion, _argumentos, *_fase):
        if operacion["id"] == "entrenamiento_lora_planificar":
            return {"listo": True, "descarga": "No descarga nada."}
        return {"trabajo_id": "job-01", "estado": "en_curso"}

    def preparar(self, operacion, _argumentos):
        raise AssertionError(f"{operacion['id']} no se prepara en estas pruebas")

    def catalogo_operaciones(self):
        return catalogo_backend()


class AuditoriaNula:
    """La auditoría no interviene en lo que se comprueba aquí; el invocador la necesita."""

    def __init__(self):
        self.registros = []

    def registrar(self, **campos):
        self.registros.append(campos)


class FirmaV2CubreHerramientaYArgumentos(unittest.TestCase):
    def setUp(self):
        self._tmp = directorio_temporal()
        self.dir = Path(self._tmp.name) / "confirmaciones"
        self.reloj = [1_000.0]
        self.secreto, self.publica = nuevo_par()
        self.enlaces = []
        self.ejecutadas = []
        self.confirmaciones = Confirmaciones(self.dir, self.publica, ahora=lambda: self.reloj[0],
                                             caducidad_s=300)
        catalogo = []
        for herramienta in construir_catalogo(ModelosFalsos(), self.enlaces.append):
            ejecutar = herramienta.ejecutar

            def registrar(argumentos, _ejecutar=ejecutar, _nombre=herramienta.nombre):
                self.ejecutadas.append((_nombre, dict(argumentos)))
                self.enlaces.append((_nombre, dict(argumentos)))
                return _ejecutar(argumentos)

            catalogo.append(type(herramienta)(
                nombre=herramienta.nombre, nivel=herramienta.nivel,
                descripcion=herramienta.descripcion, esquema=herramienta.esquema,
                ejecutar=registrar, impacto=herramienta.impacto, objetivo=herramienta.objetivo,
                exige=herramienta.exige,
                tras_privado=herramienta.tras_privado, esquema_publicado=herramienta.esquema_publicado,
                resumen_auditoria=herramienta.resumen_auditoria))
        self.invocador = Invocador(catalogo, self.confirmaciones, AuditoriaNula())

    def tearDown(self):
        self._tmp.cleanup()

    # --- ayudas ---

    def pedir(self, herramienta, argumentos):
        resultado = self.invocador.invocar(herramienta, argumentos)
        self.assertEqual(resultado.estado, "pendiente_confirmacion")
        return resultado.confirmacion

    def aprobar_lo_visto(self, confirmacion):
        self.confirmaciones.aprobar(confirmacion["id"], firmar_decision(
            self.secreto, confirmacion["id"], "aprobada", confirmacion["herramienta"],
            confirmacion["huella"], confirmacion["expira_ms"]))

    def fijar_pendiente(self, cid, herramienta, huella_argumentos):
        """Lo que haría un proceso local: reescribir el pendiente (sin tocar el lock ni la firma)."""
        ruta = self.dir / "pendientes" / f"{cid}.json"
        registro = json.loads(ruta.read_text(encoding="utf-8"))
        registro["herramienta"] = herramienta
        registro["huella"] = huella_argumentos
        ruta.write_text(json.dumps(registro, ensure_ascii=False), encoding="utf-8")

    def copiar_ficheros(self, cid):
        pendiente = (self.dir / "pendientes" / f"{cid}.json").read_text(encoding="utf-8")
        decision = (self.dir / "decisiones" / f"{cid}.json").read_text(encoding="utf-8")
        return pendiente, decision

    def restaurar_ficheros(self, cid, pendiente, decision, expira_s=None, expira_ms=None):
        """Reescribe el pendiente y la decisión como lo haría un proceso local.

        `expira_s` cambia a la vez el campo en segundos y el firmado (`expira_ms`), que es el caso
        que invalida la firma. `expira_ms=None` deja el campo firmado como estaba: con `expira_s`
        solo se toca el campo sin firmar, que es el ataque real.
        """
        registro = json.loads(pendiente)
        if expira_s is not None:
            registro["expira"] = expira_s
        if expira_ms is not None:
            registro["expira_ms"] = expira_ms
        (self.dir / "pendientes").mkdir(parents=True, exist_ok=True)
        (self.dir / "decisiones").mkdir(parents=True, exist_ok=True)
        (self.dir / "pendientes" / f"{cid}.json").write_text(
            json.dumps(registro, ensure_ascii=False), encoding="utf-8")
        (self.dir / "decisiones" / f"{cid}.json").write_text(decision, encoding="utf-8")

    def cambiar_solo_expira(self, cid, expira_s):
        """El ataque: reescribir **solo** el campo `expira` (sin firmar) del pendiente."""
        ruta = self.dir / "pendientes" / f"{cid}.json"
        registro = json.loads(ruta.read_text(encoding="utf-8"))
        registro["expira"] = expira_s
        ruta.write_text(json.dumps(registro, ensure_ascii=False), encoding="utf-8")

    def cambiar_expira_firmada(self, cid, expira_ms):
        """Reescribir el campo firmado `expira_ms`: la decisión deja de verificar (control negativo)."""
        ruta = self.dir / "pendientes" / f"{cid}.json"
        registro = json.loads(ruta.read_text(encoding="utf-8"))
        registro["expira_ms"] = expira_ms
        ruta.write_text(json.dumps(registro, ensure_ascii=False), encoding="utf-8")

    def nombres_ejecutados(self):
        return [nombre for nombre, _ in self.ejecutadas]

    # --- lo que se firma ---

    def test_el_pendiente_expone_la_herramienta_la_huella_y_la_caducidad_que_firma_la_app(self):
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)

        self.assertEqual(confirmacion["herramienta"], BENIGNA)
        self.assertEqual(confirmacion["huella"], huella(ARGUMENTOS_BENIGNOS))
        # El reloj de la prueba empieza en 1 000 s y la caducidad es de 300 s, en milisegundos enteros.
        self.assertEqual(confirmacion["expira_ms"], 1_300_000)
        self.assertIsInstance(confirmacion["expira_ms"], int)
        # El pendiente guarda el mismo valor firmado y ningún campo de caducidad en segundos.
        registro = self.confirmaciones.pendiente(confirmacion["id"])
        self.assertEqual(registro["expira_ms"], 1_300_000)
        self.assertNotIn("expira", registro)

    # --- escenario del informe, por las tres vías ---

    def test_sustituir_el_pendiente_tras_aprobar_no_ejecuta_la_accion_destructiva(self):
        """El escenario exacto del informe: aprobar lo benigno y mutar el pendiente antes de consumir."""
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
        cid = confirmacion["id"]
        # El usuario aprueba lo que vio: la firma cubre el lanzamiento, su huella y su caducidad.
        self.aprobar_lo_visto(confirmacion)
        # El atacante cambia el pendiente a la acción destructiva con otros argumentos.
        self.fijar_pendiente(cid, DESTRUCTIVA, huella(ARGUMENTOS_SUSTITUIDOS))

        consumo = self.confirmaciones.consumir(cid, DESTRUCTIVA, huella(ARGUMENTOS_SUSTITUIDOS))

        self.assertEqual(consumo.estado, EstadoConfirmacion.INVALIDA)
        self.assertEqual(self.ejecutadas, [])

    def test_el_invocador_con_confirmacion_id_no_ejecuta_lo_sustituido(self):
        """Por la vía Invocador, `confirmacion_id` como argumento con nombre (no dentro del diccionario)."""
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
        cid = confirmacion["id"]
        self.aprobar_lo_visto(confirmacion)
        self.fijar_pendiente(cid, DESTRUCTIVA, huella(ARGUMENTOS_SUSTITUIDOS))

        resultado = self.invocador.invocar(DESTRUCTIVA, ARGUMENTOS_SUSTITUIDOS,
                                           confirmacion_id=cid)

        self.assertEqual(resultado.estado, "denegada")
        self.assertEqual(resultado.motivo, MOTIVO_FIRMA_INVALIDA)
        self.assertEqual(self.ejecutadas, [])

    def test_la_via_completa_por_el_servidor_no_ejecuta_lo_sustituido(self):
        """De punta a punta por la frontera pública MCP; `confirmacion_id` viaja dentro de `arguments`."""
        servidor = Servidor(self.invocador)
        pendiente = servidor.atender({
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": {"name": BENIGNA, "arguments": ARGUMENTOS_BENIGNOS},
        })
        confirmacion = json.loads(pendiente["result"]["content"][0]["text"])["confirmacion"]
        cid = confirmacion["id"]
        self.aprobar_lo_visto(confirmacion)
        self.fijar_pendiente(cid, DESTRUCTIVA, huella(ARGUMENTOS_SUSTITUIDOS))

        respuesta = servidor.atender({
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": {"name": DESTRUCTIVA,
                       "arguments": {**ARGUMENTOS_SUSTITUIDOS, "confirmacion_id": cid}},
        })
        contenido = json.loads(respuesta["result"]["content"][0]["text"])

        self.assertEqual(contenido["estado"], "denegada")
        self.assertEqual(contenido["motivo"], MOTIVO_FIRMA_INVALIDA)
        self.assertEqual(self.ejecutadas, [])

    def test_el_control_benigno_si_se_ejecuta_una_vez(self):
        """Control positivo: sin manipulación la acción se ejecuta y el registro la ve.

        Sin esto, «ejecutadas == []» no demuestra nada: el instrumento podría no registrar nunca.
        """
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
        self.aprobar_lo_visto(confirmacion)

        resultado = self.invocador.invocar(BENIGNA, ARGUMENTOS_BENIGNOS,
                                           confirmacion_id=confirmacion["id"])

        self.assertEqual(resultado.estado, "ejecutada")
        self.assertEqual(self.ejecutadas, [(BENIGNA, ARGUMENTOS_BENIGNOS)])

    # --- repetición de una aprobación ---

    def test_repetir_una_aprobacion_ya_consumida_no_la_ejecuta(self):
        """Tras consumir, recrear pendiente y decisión con el mismo cid no la vuelve a ejecutar."""
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
        cid = confirmacion["id"]
        self.aprobar_lo_visto(confirmacion)
        pendiente, decision = self.copiar_ficheros(cid)

        primera = self.invocador.invocar(BENIGNA, ARGUMENTOS_BENIGNOS, confirmacion_id=cid)
        self.assertEqual(primera.estado, "ejecutada")
        self.assertEqual(len(self.ejecutadas), 1)

        # Pasa un minuto (la caducidad firmada sigue vigente) y el atacante recrea los dos ficheros.
        self.reloj[0] += 60
        self.restaurar_ficheros(cid, pendiente, decision)
        segunda = self.invocador.invocar(BENIGNA, ARGUMENTOS_BENIGNOS, confirmacion_id=cid)

        self.assertEqual(segunda.estado, "denegada")
        self.assertEqual(segunda.motivo, MOTIVO_YA_USADA)
        self.assertEqual(len(self.ejecutadas), 1, "la aprobación ya usada no puede ejecutarse otra vez")

    def test_reescribir_el_pendiente_con_otra_caducidad_no_reutiliza_la_aprobacion(self):
        """Reescribir la caducidad **firmada** (`expira_ms`) cambia lo firmado: la decisión deja de valer."""
        # Con un plazo posible, la firma cubría el original; con uno que ninguna petición tiene, ni se mira.
        for plazo_s, motivo in ((299, MOTIVO_FIRMA_INVALIDA), (10_000, "la confirmación caducó")):
            with self.subTest(plazo_s=plazo_s):
                confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
                cid = confirmacion["id"]
                self.aprobar_lo_visto(confirmacion)
                self.cambiar_expira_firmada(cid, int((self.reloj[0] + plazo_s) * 1000))
                segunda = self.invocador.invocar(BENIGNA, ARGUMENTOS_BENIGNOS, confirmacion_id=cid)

                self.assertEqual((segunda.estado, segunda.motivo), ("denegada", motivo))
                self.assertEqual(len(self.ejecutadas), 0)

    def test_pasado_el_plazo_firmado_cambiar_solo_expira_da_caducada(self):
        """Agotado el plazo firmado, reescribir **solo** `expira` no revive una aprobación consumida."""
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
        cid = confirmacion["id"]
        self.aprobar_lo_visto(confirmacion)
        pendiente, decision = self.copiar_ficheros(cid)

        primera = self.invocador.invocar(BENIGNA, ARGUMENTOS_BENIGNOS, confirmacion_id=cid)
        self.assertEqual(primera.estado, "ejecutada")
        self.assertEqual(len(self.ejecutadas), 1)

        # Mucho más allá del plazo firmado de 300 s. El registro de consumidos purga el cid caducado.
        self.reloj[0] += 10_000
        self.restaurar_ficheros(cid, pendiente, decision)
        self.cambiar_solo_expira(cid, self.reloj[0] + 100_000)
        segunda = self.invocador.invocar(BENIGNA, ARGUMENTOS_BENIGNOS, confirmacion_id=cid)

        self.assertEqual(segunda.estado, "denegada")
        self.assertEqual(segunda.motivo, MOTIVO_CADUCADA)
        self.assertEqual(len(self.ejecutadas), 1, "la caducidad firmada acota la repetición")

    def test_no_se_puede_alargar_una_aprobacion_no_consumida(self):
        """Sin consumo previo, editar `expira` no alarga una aprobación cuyo plazo firmado venció."""
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
        cid = confirmacion["id"]
        self.aprobar_lo_visto(confirmacion)

        self.reloj[0] += 10_000
        self.cambiar_solo_expira(cid, self.reloj[0] + 100_000)
        resultado = self.invocador.invocar(BENIGNA, ARGUMENTOS_BENIGNOS, confirmacion_id=cid)

        self.assertEqual(resultado.estado, "denegada")
        self.assertEqual(resultado.motivo, MOTIVO_CADUCADA)
        self.assertEqual(self.ejecutadas, [])

    def test_una_firma_benigna_no_autoriza_la_accion_destructiva_por_si_sola(self):
        """Aunque el pendiente diga cancelar, la firma de lanzar no vale: el mensaje cambia."""
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
        cid = confirmacion["id"]
        firma_de_lanzar = firmar_decision(
            self.secreto, cid, "aprobada", BENIGNA, confirmacion["huella"], confirmacion["expira_ms"])
        # El atacante cambia el pendiente y luego intenta aprobarlo con la firma antigua.
        self.fijar_pendiente(cid, DESTRUCTIVA, huella(ARGUMENTOS_SUSTITUIDOS))

        with self.assertRaises(FirmaInvalida):
            self.confirmaciones.aprobar(cid, firma_de_lanzar)

        self.assertEqual(self.ejecutadas, [])

    def test_una_decision_v1_pendiente_se_trata_como_invalida(self):
        """Nada de aceptar v1 por compatibilidad: una firma vieja no vale ni para lo benigno."""
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
        cid = confirmacion["id"]
        firma_v1 = firmar(self.secreto, f"brida-decision/v1|{cid}|aprobada".encode())
        decision = self.dir / "decisiones" / f"{cid}.json"
        decision.parent.mkdir(parents=True, exist_ok=True)
        decision.write_text(json.dumps({"id": cid, "decision": "aprobada",
                                        "firma": firma_v1.hex()}), encoding="utf-8")

        consumo = self.confirmaciones.consumir(cid, BENIGNA, confirmacion["huella"])

        self.assertEqual(consumo.estado, EstadoConfirmacion.INVALIDA)
        self.assertEqual(self.ejecutadas, [])

    def test_aprobar_con_v1_pendiente_falla(self):
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
        cid = confirmacion["id"]
        firma_v1 = firmar(self.secreto, f"brida-decision/v1|{cid}|aprobada".encode())

        with self.assertRaises(FirmaInvalida):
            self.confirmaciones.aprobar(cid, firma_v1)

    def test_cancelar_tambien_liga_herramienta_argumentos_y_caducidad(self):
        """Cancelar firma la misma herramienta, huella y caducidad: si el pendiente se manipuló, no borra nada."""
        confirmacion = self.pedir(BENIGNA, ARGUMENTOS_BENIGNOS)
        cid = confirmacion["id"]
        firma = firmar_decision(self.secreto, cid, "cancelada", BENIGNA,
                                confirmacion["huella"], confirmacion["expira_ms"])
        self.fijar_pendiente(cid, DESTRUCTIVA, huella(ARGUMENTOS_SUSTITUIDOS))

        with self.assertRaises(FirmaInvalida):
            self.confirmaciones.cancelar(cid, firma)

        self.assertIsNotNone(self.confirmaciones.pendiente(cid),
                             "una cancelación con el pendiente manipulado no debe borrar la confirmación")

    def test_el_mensaje_v2_liga_los_cinco_campos(self):
        mensaje = mensaje_decision("cid", "ui_filtrar", "h" * 64, 1_700_000_000_000, "aprobada")
        self.assertEqual(mensaje.decode(),
                         "brida-decision/v2|cid|ui_filtrar|" + "h" * 64
                         + "|1700000000000|aprobada")

    def test_vector_compartido_con_swift_se_verifica_en_ambos_sentidos(self):
        """La clave, el mensaje y la pública son los del test Swift; este verificador acepta las dos firmas."""
        mensaje = mensaje_decision(VECTOR["cid"], VECTOR["herramienta"], VECTOR["huella"],
                                   VECTOR["expira_ms"], "aprobada")
        publica = bytes.fromhex(VECTOR["publica"])

        self.assertEqual(mensaje.decode(), VECTOR["mensaje"])
        self.assertEqual(clave_publica(bytes.fromhex(VECTOR["semilla"])), publica)
        self.assertEqual(firmar(bytes.fromhex(VECTOR["semilla"]), mensaje).hex(),
                         VECTOR["firma_python"])
        self.assertTrue(verificar(publica, mensaje, bytes.fromhex(VECTOR["firma_python"])))
        # La firma que produjo CryptoKit sobre los mismos bytes también vale: es la que envía la app.
        self.assertTrue(verificar(publica, mensaje, bytes.fromhex(VECTOR["firma_cryptokit"])))
        # Y no vale para otra herramienta ni para otra caducidad: el mensaje cambia.
        self.assertFalse(verificar(publica, mensaje_decision(
            VECTOR["cid"], "ui_comando", VECTOR["huella"], VECTOR["expira_ms"], "aprobada"),
            bytes.fromhex(VECTOR["firma_cryptokit"])))
        self.assertFalse(verificar(publica, mensaje_decision(
            VECTOR["cid"], VECTOR["herramienta"], VECTOR["huella"],
            VECTOR["expira_ms"] + 300_000, "aprobada"),
            bytes.fromhex(VECTOR["firma_cryptokit"])))


if __name__ == "__main__":
    unittest.main()
