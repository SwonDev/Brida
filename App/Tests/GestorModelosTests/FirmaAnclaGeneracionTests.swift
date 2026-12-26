import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Lo que firma la app para el ancla. La vía real firma v2 «real» (la única confirmación de la principal que
/// el auxiliar acepta como prueba) y el alta inicial lleva su propia prueba. Solo almacén y motor temporales:
/// ni llavero real ni Secure Enclave.
@Suite("Firmas de la app para el ancla", .serialized, .estadoDePruebaPropio)
struct FirmaAnclaGeneracionTests {
    private static let accion = AccionFirmableBrida.benchmarkEjecutar.rawValue
    private static let huella = "sha256:" + String(repeating: "ab", count: 32)

    private func entorno() -> (AlmacenClaveFirmaBridaTemporal, MotorCriptograficoFirmaBridaTemporal) {
        (AlmacenClaveFirmaBridaTemporal(), MotorCriptograficoFirmaBridaTemporal())
    }

    private func pedir(_ servicio: ServicioAnclaBrida, _ peticion: [String: Any]) throws -> [String: Any] {
        servicio.responder(try JSONSerialization.data(withJSONObject: peticion))
    }

    private func prueba(_ datos: DatosFirmaBrida, accion: String, huella: String) -> [String: Any] {
        let mensaje = FirmaBrida.mensajeDominio("real", accion: accion, huella: huella, fecha: datos.fecha,
                                                nonce: datos.nonce)
        return ["mensaje": mensaje.base64EncodedString(), "valor": datos.valor, "firmante": "brida"]
    }

    @Test("la Brida de producción firma v2 «real»; una ranura sigue firmando su ranura:<n>")
    func dominioDeProduccion() {
        #expect(FirmaBrida.dominioProduccion() == "real", "este proceso no lleva --almacen: vía real")
        let entorno = ["BRIDA_BUILDS": "/Users/prueba/brida-builds"]
        let prefijo = AlmacenBrida.prefijoDeRanuras(entorno: entorno)
        #expect(FirmaBrida.dominioProduccion(argumentos: ["Brida", "--almacen=\(prefijo)/7/almacen"],
                                             entorno: entorno) == "ranura:7")
        #expect(FirmaBrida.dominioProduccion(argumentos: ["Brida"], entorno: entorno) == "real")
    }

    @Test("firmarAlta da la prueba que el auxiliar acepta para el alta, y solo para la clave activa")
    func firmarAltaEsLaPruebaDelAlta() async throws {
        let (almacen, motor) = entorno()
        let firmador = FirmaBrida(almacenamiento: almacen, motor: motor)
        let clave = try await firmador.asegurarClave()
        await #expect(throws: ErrorFirmaBrida.self) {
            _ = try await firmador.firmarAlta(huella: "sha256:" + String(repeating: "f", count: 32))
        }
        let alta = try #require(try await firmador.firmarAlta(huella: clave.huella))
        #expect(alta.dominio == "real")
        let servicio = ServicioAnclaBrida(almacen: almacen, motor: motor)
        let r = try pedir(servicio, ["orden": "alta", "generacion_registro": 0,
                                     "prueba": prueba(alta, accion: ServicioAnclaBrida.accionAlta, huella: clave.huella),
                                     "ledger_nuevo": "{\"\(alta.nonce)\":1}"])
        #expect(r["estado"] as? String == "alta", "\(r)")
        #expect(r["huella_principal"] as? String == clave.huella)
    }

    @Test("una confirmación v2 «real» de la app avanza el ancla; la misma, otra vez, no")
    func firmaRealAvanza() async throws {
        let (almacen, motor) = entorno()
        let firmador = FirmaBrida(almacenamiento: almacen, motor: motor, dominio: { "real" })
        let clave = try await firmador.asegurarClave()
        let servicio = ServicioAnclaBrida(almacen: almacen, motor: motor)
        let alta = try #require(try await firmador.firmarAlta(huella: clave.huella))
        let anclado = "{\"\(alta.nonce)\":1}"
        _ = try pedir(servicio, ["orden": "alta", "generacion_registro": 0, "ledger_nuevo": anclado,
                                 "prueba": prueba(alta, accion: ServicioAnclaBrida.accionAlta, huella: clave.huella)])
        let datos = try await firmador.firmar(
            accion: Self.accion, huella: Self.huella,
            confirmacion: .trasClicExplicito(accion: Self.accion, huella: Self.huella))
        #expect(datos.dominio == "real")
        let nuevo = "{\"\(alta.nonce)\":1,\"\(datos.nonce)\":2}"
        let peticion: [String: Any] = ["orden": "avanzar", "generacion_ledger": 1, "ledger_anterior": anclado,
                                       "ledger_nuevo": nuevo,
                                       "prueba": prueba(datos, accion: Self.accion, huella: Self.huella)]
        // La marca del alta (instante 1) es antigua: el backend la podaría; aquí se conserva, así que deriva.
        let r = try pedir(servicio, peticion)
        #expect(r["error"] == nil, "\(r)")
        #expect(r["ultimo_nonce"] as? String == datos.nonce)
        var repetida = peticion
        repetida["generacion_ledger"] = 2
        repetida["ledger_anterior"] = nuevo
        #expect(try pedir(servicio, repetida)["error"] as? String == "nonce_usado")
    }

    @Test("el Info.plist del empaquetado declara el modo auxiliar de esta versión del ancla")
    func marcaDelInfoPlist() throws {
        // El backend no ejecuta una Brida sin `BridaAnclaFirma` = versión del contrato (una anterior abriría la app).
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("empaquetar.sh")
        let texto = try String(contentsOf: script, encoding: .utf8)
        #expect(texto.contains("<key>BridaAnclaFirma</key>\n    <integer>\(AnclaFirmaBrida.version)</integer>"))
    }

    @Test("una prueba fuera de ±600 s del reloj del auxiliar no vale")
    func pruebaFueraDePlazo() async throws {
        let (almacen, motor) = entorno()
        let firmador = FirmaBrida(almacenamiento: almacen, motor: motor)
        let clave = try await firmador.asegurarClave()
        let alta = try #require(try await firmador.firmarAlta(huella: clave.huella))
        let tarde = ServicioAnclaBrida(almacen: almacen, motor: motor, ahora: { Date().addingTimeInterval(3600) })
        let r = try pedir(tarde, ["orden": "alta", "generacion_registro": 0, "ledger_nuevo": "{\"\(alta.nonce)\":1}",
                                  "prueba": prueba(alta, accion: ServicioAnclaBrida.accionAlta, huella: clave.huella)])
        #expect(r["error"] as? String == "prueba")
        #expect(try AnclaFirmaBrida.leer(de: almacen) == nil)
    }
}
