import CryptoKit
import Foundation
import Testing
@testable import GestorModelos

/// Los `try?` de `FirmaBrida.swift` sustituidos por `do/catch` fallan cerrados. Cada prueba fuerza el error
/// con una entrada ilegible y comprueba que el resultado es un rechazo, nunca «firmado», «válido» o «sin
/// alta». Solo usan el almacén y el motor temporales del proceso de pruebas: ni llavero real ni Secure
/// Enclave.
@Suite("El ancla de la firma falla cerrada", .serialized, .estadoDePruebaPropio)
struct FirmaAnclaFalloCerradoTests {
    private static let anclaDanada = ErrorFirmaBrida.errorSistema("El ancla de la firma está dañada; no se acepta ninguna firma.")

    @Test("un ancla que no se puede decodificar lanza el error de ancla dañada y no equivale a «sin alta»")
    func anclaIlegibleLanza() throws {
        let almacen = AlmacenClaveFirmaBridaTemporal()
        try almacen.guardar(Data("esto no es JSON".utf8), slot: AnclaFirmaBrida.slot)
        #expect(throws: Self.anclaDanada) { try AnclaFirmaBrida.leer(de: almacen) }
        // Sin tipos: un objeto JSON válido de otra forma tampoco es un ancla.
        try almacen.guardar(Data("[]".utf8), slot: AnclaFirmaBrida.slot)
        #expect(throws: Self.anclaDanada) { try AnclaFirmaBrida.leer(de: almacen) }
        // Control: sin elemento «ancla» no hay error, hay «sin alta».
        let vacio = AlmacenClaveFirmaBridaTemporal()
        #expect(try AnclaFirmaBrida.leer(de: vacio) == nil)
    }

    @Test("el auxiliar responde «almacen» ante un ancla ilegible, también con la clave activa presente")
    func auxiliarConAnclaIlegible() async throws {
        let almacen = AlmacenClaveFirmaBridaTemporal()
        let motor = MotorCriptograficoFirmaBridaTemporal()
        _ = try await FirmaBrida(almacenamiento: almacen, motor: motor).asegurarClave()
        try almacen.guardar(Data("esto no es JSON".utf8), slot: AnclaFirmaBrida.slot)
        let servicio = ServicioAnclaBrida(almacen: almacen, motor: motor)
        let respuesta = servicio.responder(Data(#"{"orden":"atestar"}"#.utf8))
        #expect(respuesta["error"] as? String == "almacen")
        #expect(respuesta["estado"] == nil)
    }

    @Test("una entrada que no es JSON, ni objeto, ni lleva «orden», se rechaza como «entrada»")
    func entradaIlegible() {
        let servicio = ServicioAnclaBrida(almacen: AlmacenClaveFirmaBridaTemporal(),
                                          motor: MotorCriptograficoFirmaBridaTemporal())
        for entrada in ["", "no es json", "[1,2]", "{}", #"{"orden":7}"#] {
            let respuesta = servicio.responder(Data(entrada.utf8))
            #expect(respuesta["error"] as? String == "entrada", "entrada: \(entrada)")
            #expect(respuesta["version"] as? Int == AnclaFirmaBrida.version)
        }
    }

    @Test("un ledger que no es un objeto JSON válido se rechaza (nil)")
    func ledgerIlegible() {
        #expect(ServicioAnclaBrida.ledger("") == nil)
        #expect(ServicioAnclaBrida.ledger("no es json") == nil)
        #expect(ServicioAnclaBrida.ledger("[1]") == nil)
        #expect(ServicioAnclaBrida.ledger(#"{"no-es-un-nonce":1}"#) == nil)
        #expect(ServicioAnclaBrida.ledger("{}") == [:])
        #expect(ServicioAnclaBrida.ledger(##"{"#barrera":1000.5}"##) == ["#barrera": 1000.5])
    }

    @Test("una clave o una firma ilegibles nunca verifican; el par válido sí")
    func verificarIlegiblesFallaCerrado() throws {
        let clave = P256.Signing.PrivateKey()
        let mensaje = Data("mensaje".utf8)
        let firma = try clave.signature(for: mensaje).derRepresentation
        let der = clave.publicKey.derRepresentation
        // Control positivo: el par válido verifica.
        #expect(ServicioAnclaBrida.verificar(firma.base64EncodedString(), de: mensaje, con: der))
        // Clave que no es DER, con firma de longitud admitida.
        #expect(!ServicioAnclaBrida.verificar(firma.base64EncodedString(), de: mensaje, con: Data(repeating: 7, count: 91)))
        #expect(!ServicioAnclaBrida.verificar(firma.base64EncodedString(), de: mensaje, con: Data()))
        // Firma de longitud admitida (8…80 bytes) que no es DER.
        #expect(!ServicioAnclaBrida.verificar(Data(repeating: 9, count: 40).base64EncodedString(), de: mensaje, con: der))
        // Firma válida de otro mensaje, ausente, no base64 o fuera de longitud.
        #expect(!ServicioAnclaBrida.verificar(firma.base64EncodedString(), de: Data("otro".utf8), con: der))
        #expect(!ServicioAnclaBrida.verificar(nil, de: mensaje, con: der))
        #expect(!ServicioAnclaBrida.verificar("***", de: mensaje, con: der))
        #expect(!ServicioAnclaBrida.verificar(Data(repeating: 1, count: 4).base64EncodedString(), de: mensaje, con: der))
    }

    @Test("la salida del modo auxiliar nunca es una línea vacía con código 0")
    func salidaDelAuxiliarFallaCerrada() throws {
        func leer(_ datos: Data) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        }
        // Respuesta normal: JSON con claves ordenadas y código 0; con «error», código 1.
        let normal = ModoAnclaBrida.linea(de: ["version": 2, "estado": "sin_alta"])
        #expect(String(decoding: normal.datos, as: UTF8.self) == #"{"estado":"sin_alta","version":2}"#)
        #expect(normal.codigo == 0)
        let rechazo = ModoAnclaBrida.linea(de: ["version": 2, "error": "prueba"])
        #expect(try leer(rechazo.datos)["error"] as? String == "prueba")
        #expect(rechazo.codigo == 1)
        // Valores que JSONSerialization no admite (lanzaría una excepción de Objective-C): error fijo y código 1.
        for invalida in [["version": 2, "x": Double.nan], ["version": 2, "x": Date()],
                         ["version": 2, "x": Double.infinity]] as [[String: Any]] {
            let salida = ModoAnclaBrida.linea(de: invalida)
            #expect(salida.codigo == 1)
            #expect(!salida.datos.isEmpty)
            let objeto = try leer(salida.datos)
            #expect(objeto["error"] as? String == "serializacion")
            #expect(objeto["version"] as? Int == AnclaFirmaBrida.version)
        }
    }
}
