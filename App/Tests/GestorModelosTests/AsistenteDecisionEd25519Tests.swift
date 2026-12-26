//
//  AsistenteDecisionEd25519Tests — firma de las decisiones de confirmación.
//
//  La app firma `brida-decision/v2|<id>|<herramienta>|<huella>|<expira_ms>|<decisión>` con Ed25519. El
//  servidor solo verifica. La firma se pasa por stdin en hexadecimal, como espera
//  `python3 -m brida_mcp confirmar`. El vector fijo es el mismo que usa la prueba de Python
//  (`pruebas/test_firma_v2_ataque.py`, constante VECTOR): misma clave y misma firma.
//

import CryptoKit
import Foundation
import Testing
@testable import GestorModelos

@Suite("Asistente · firma Ed25519 de decisiones", .estadoDePruebaPropio)
struct AsistenteDecisionEd25519Tests {

    /// Almacén en memoria con la misma forma que el de producción.
    private final class AlmacenMemoria: AlmacenClaveFirmaBrida, @unchecked Sendable {
        var datos: [String: Data] = [:]
        var lecturas = 0
        func leer(slot: String) throws -> Data? { lecturas += 1; return datos[slot] }
        func leerConAutorizacion(slot: String) async throws -> Data? { datos[slot] }
        func guardar(_ valor: Data, slot: String) throws { datos[slot] = valor }
        func borrar(slot: String) throws { datos[slot] = nil }
    }

    // Vector fijo compartido con pruebas/test_firma_v2_ataque.py (constante VECTOR): misma clave
    // de prueba, mismos bytes de mensaje y la firma determinista de Python. CryptoKit firma Ed25519
    // de forma aleatorizada (hedged), así que no reproduce el byte a byte de la firma; lo que se
    // exige es lo que de verdad cruza el sistema: que CryptoKit verifique la firma de Python y que
    // Python verifique la de CryptoKit, sobre exactamente los mismos bytes.
    static let semillaHex = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
    static let cid = "Ab3_xY9-qW2-zQ7mNp5tR"
    static let herramienta = "ui_filtrar"
    static let huella = "bacc4c9b6bda131ccb7bdcd98008a0fbcc2bf079626265a9bacc886f63511d1c"
    static let expiraMs: Int64 = 1_700_000_000_000
    static let publicaHex = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
    static let mensajeHex =
        "62726964612d6465636973696f6e2f76327c4162335f7859392d7157322d7a51376d4e703574527c75695f6669"
        + "6c747261727c6261636334633962366264613133316363623762646364393830303861306662636332626630"
        + "37393632363236356139626163633838366636333531316431637c313730303030303030303030307c6170726f"
        + "62616461"
    static let firmaPythonHex =
        "a1739f012724ed770ef55ab475f873f44dff3470c69008d676a7789ef85274f0"
        + "9c25131d05206d9560ccf8566eaae5c37abdd2af375b6ab4abd1ccc1df748102"
    /// Firma real de CryptoKit sobre estos mismos bytes, la que guarda la prueba de Python: comprobar
    /// aquí que verifica deja constancia de su procedencia, no es una muestra copiada sin más.
    static let firmaCryptoKitHex =
        "d22564b72f9886a01681c082387d9c9a08e7aeeab2e56b31844759547c6f77ca"
        + "79f188d88f3a9812bab9aff316908ed715be1b85120bfee90b13535d0e695702"

    private static let huellaCero = "h" + String(repeating: "0", count: 63)
    private static let huellaF = "f" + String(repeating: "0", count: 63)

    private static func datos(hex: String) -> Data {
        var datos = Data()
        var indice = hex.startIndex
        while indice < hex.endIndex {
            let siguiente = hex.index(indice, offsetBy: 2)
            datos.append(UInt8(hex[indice..<siguiente], radix: 16) ?? 0)
            indice = siguiente
        }
        return datos
    }

    @Test("el mensaje firmado tiene el formato que verifica el servidor")
    func formatoDelMensaje() {
        #expect(String(decoding: DecisionEd25519.mensaje(
            confirmacion: "abc123", herramienta: "ui_filtrar", huella: Self.huellaCero,
            expiraMs: Self.expiraMs, decision: .aprobada), as: UTF8.self)
                == "brida-decision/v2|abc123|ui_filtrar|\(Self.huellaCero)|1700000000000|aprobada")
        #expect(String(decoding: DecisionEd25519.mensaje(
            confirmacion: "abc123", herramienta: "ui_comando", huella: Self.huellaF,
            expiraMs: Self.expiraMs, decision: .cancelada), as: UTF8.self)
                == "brida-decision/v2|abc123|ui_comando|\(Self.huellaF)|1700000000000|cancelada")
    }

    @Test("vector fijo compartido con Python: misma clave, mismos bytes y firma cruzada")
    func vectorCompartido() throws {
        // 1. La clave y el mensaje son exactamente los de Python.
        let firmante = FirmanteDecisionEd25519(
            almacen: AlmacenMemoriaConSemilla(semilla: Self.datos(hex: Self.semillaHex)))
        #expect(try firmante.clavePublica() == Self.datos(hex: Self.publicaHex))
        let mensaje = DecisionEd25519.mensaje(confirmacion: Self.cid, herramienta: Self.herramienta,
                                              huella: Self.huella, expiraMs: Self.expiraMs,
                                              decision: .aprobada)
        #expect(Self.datos(hex: Self.mensajeHex) == mensaje, "los bytes deben coincidir con Python")

        // 2. CryptoKit acepta la firma determinista que produce Python sobre ese mensaje.
        let publica = try Curve25519.Signing.PublicKey(rawRepresentation: Self.datos(hex: Self.publicaHex))
        #expect(publica.isValidSignature(Self.datos(hex: Self.firmaPythonHex), for: mensaje))

        // 2b. Y la firma real de CryptoKit que guarda la prueba de Python también verifica aquí.
        #expect(publica.isValidSignature(Self.datos(hex: Self.firmaCryptoKitHex), for: mensaje))

        // 3. La firma que produce CryptoKit (no determinista) se verifica con la misma pública.
        let firmaSwift = try firmante.firmar(confirmacion: Self.cid, herramienta: Self.herramienta,
                                             huella: Self.huella, expiraMs: Self.expiraMs,
                                             decision: .aprobada)
        #expect(publica.isValidSignature(firmaSwift, for: mensaje))
    }

    @Test("la clave se crea al primer uso y después se reutiliza")
    func creaAlPrimerUso() throws {
        let almacen = AlmacenMemoria()
        let firmante = FirmanteDecisionEd25519(almacen: almacen)
        #expect(almacen.datos[DecisionEd25519.slot] == nil)
        let publica = try firmante.clavePublica()
        #expect(publica.count == 32)
        #expect(almacen.datos[DecisionEd25519.slot]?.count == 32)
        #expect(try FirmanteDecisionEd25519(almacen: almacen).clavePublica() == publica)
    }

    @Test("la firma verifica con la pública y es de 64 bytes")
    func firmaVerifica() throws {
        let firmante = FirmanteDecisionEd25519(almacen: AlmacenMemoria())
        let huella = String(repeating: "a", count: 64)
        let firma = try firmante.firmar(confirmacion: "c1", herramienta: "ui_filtrar",
                                        huella: huella, expiraMs: Self.expiraMs, decision: .aprobada)
        #expect(firma.count == 64)
        let publica = try Curve25519.Signing.PublicKey(rawRepresentation: firmante.clavePublica())
        #expect(publica.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: "c1", herramienta: "ui_filtrar", huella: huella, expiraMs: Self.expiraMs,
            decision: .aprobada)))
    }

    @Test("una firma no vale para otra herramienta, otra huella, otra caducidad, otra confirmación, la decisión contraria ni otra clave")
    func negativos() throws {
        let firmante = FirmanteDecisionEd25519(almacen: AlmacenMemoria())
        let huellaA = String(repeating: "a", count: 64)
        let huellaB = String(repeating: "b", count: 64)
        let firma = try firmante.firmar(confirmacion: "c1", herramienta: "ui_filtrar",
                                        huella: huellaA, expiraMs: Self.expiraMs, decision: .aprobada)
        let publica = try Curve25519.Signing.PublicKey(rawRepresentation: firmante.clavePublica())

        // El ataque: la misma confirmación aprobada para otra herramienta u otros argumentos.
        #expect(!publica.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: "c1", herramienta: "ui_comando", huella: huellaA, expiraMs: Self.expiraMs,
            decision: .aprobada)))
        #expect(!publica.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: "c1", herramienta: "ui_filtrar", huella: huellaB, expiraMs: Self.expiraMs,
            decision: .aprobada)))
        // Alargar la caducidad en el pendiente cambia el mensaje: la aprobación deja de valer.
        #expect(!publica.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: "c1", herramienta: "ui_filtrar", huella: huellaA,
            expiraMs: Self.expiraMs + 10_000_000, decision: .aprobada)))
        // Los demás enlaces que ya cubría v1.
        #expect(!publica.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: "c2", herramienta: "ui_filtrar", huella: huellaA, expiraMs: Self.expiraMs,
            decision: .aprobada)))
        #expect(!publica.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: "c1", herramienta: "ui_filtrar", huella: huellaA, expiraMs: Self.expiraMs,
            decision: .cancelada)))
        let otra = try Curve25519.Signing.PublicKey(
            rawRepresentation: FirmanteDecisionEd25519(almacen: AlmacenMemoria()).clavePublica())
        #expect(!otra.isValidSignature(firma, for: DecisionEd25519.mensaje(
            confirmacion: "c1", herramienta: "ui_filtrar", huella: huellaA, expiraMs: Self.expiraMs,
            decision: .aprobada)))
    }

    @Test("la firma v2 no verifica el mensaje v1: una decisión antigua no sirve")
    func elMensajeV1NoCoincide() throws {
        let firmante = FirmanteDecisionEd25519(almacen: AlmacenMemoria())
        let mensajeV1 = Data("brida-decision/v1|c1|aprobada".utf8)
        let firmaV2 = try firmante.firmar(confirmacion: "c1", herramienta: "ui_filtrar",
                                          huella: String(repeating: "a", count: 64),
                                          expiraMs: Self.expiraMs, decision: .aprobada)
        let publica = try Curve25519.Signing.PublicKey(rawRepresentation: firmante.clavePublica())
        #expect(!publica.isValidSignature(firmaV2, for: mensajeV1))
    }

    @Test("fuera de la Brida instalada el Llavero de decisiones no se toca")
    func llaveroSoloInstalada() {
        #expect(throws: ErrorFirmaBrida.self) { try LlaveroDecisionEd25519().leer(slot: DecisionEd25519.slot) }
        #expect(throws: ErrorFirmaBrida.self) { try LlaveroDecisionEd25519().guardar(Data(repeating: 1, count: 32), slot: DecisionEd25519.slot) }
    }

    @Test("la firma se envía en hexadecimal minúscula de 128 caracteres")
    func hexadecimal() throws {
        let firma = try FirmanteDecisionEd25519(almacen: AlmacenMemoria()).firmar(
            confirmacion: "c1", herramienta: "ui_filtrar",
            huella: String(repeating: "a", count: 64), expiraMs: Self.expiraMs, decision: .cancelada)
        let hex = FirmanteDecisionEd25519.hex(firma)
        #expect(hex.count == 128)
        #expect(hex == hex.lowercased())
        #expect(hex == firma.map { String(format: "%02x", $0) }.joined())
    }
}

/// Almacén con la semilla ya puesta: reproduce la clave del vector fijo.
private final class AlmacenMemoriaConSemilla: AlmacenClaveFirmaBrida, @unchecked Sendable {
    var datos: [String: Data] = [:]
    init(semilla: Data) { datos[DecisionEd25519.slot] = semilla }
    func leer(slot: String) throws -> Data? { datos[slot] }
    func leerConAutorizacion(slot: String) async throws -> Data? { datos[slot] }
    func guardar(_ valor: Data, slot: String) throws { datos[slot] = valor }
    func borrar(slot: String) throws { datos[slot] = nil }
}

@Suite("Asistente · harnesses aptos para el chat", .estadoDePruebaPropio)
struct AsistenteCatalogoHarnessTests {

    @Test("sin harness apto no hay ninguno que elegir")
    func sinAptos() {
        #expect(CatalogoHarnessChat.aptos(disponible: { _ in false }).isEmpty)
    }

    @Test("hoy solo aparece omp, y solo si su binario existe")
    func soloOmpSiExiste() {
        #expect(CatalogoHarnessChat.aptos(disponible: { $0 == .omp }) == [.omp])
        #expect(CatalogoHarnessChat.aptos(disponible: { _ in true }) == [.omp])
    }

}
