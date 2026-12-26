import CryptoKit
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Con el `--almacen` de una ranura la app firma el formato v2 con `ranura:<n>`. Sin `--almacen`
/// `DominioFirmaBrida.actual()` es nil; la Brida de producción firma v2 «real»
/// (`FirmaBrida.dominioProduccion()`, ver `FirmaAnclaGeneracionTests`).
@Suite("Dominio de la firma en ranura", .serialized, .estadoDePruebaPropio)
struct FirmaDominioRanuraTests {
    private static let builds = "/Users/prueba/brida-builds"
    private static let entorno = ["BRIDA_BUILDS": builds]
    private static var prefijo: String { AlmacenBrida.prefijoDeRanuras(entorno: entorno) }
    private static let accion = AccionFirmableBrida.benchmarkEjecutar.rawValue
    private static let huella = "sha256:" + String(repeating: "ab", count: 32)

    private func dominio(_ argumentos: [String], entorno: [String: String] = Self.entorno) -> String? {
        DominioFirmaBrida.actual(argumentos: ["Brida"] + argumentos, entorno: entorno)
    }

    private func firmador(dominio: String?) -> (FirmaBrida, MotorFirmaBridaSimulado) {
        let motor = MotorFirmaBridaSimulado()
        let firmador = FirmaBrida(
            almacenamiento: AlmacenMemoriaFirmaBrida(), motor: motor,
            ahora: { Date(timeIntervalSince1970: 0) }, nonce: { "nonce-dominio-0001" },
            dominio: { dominio }
        )
        return (firmador, motor)
    }

    private func firmar(_ firmador: FirmaBrida) async throws -> DatosFirmaBrida {
        _ = try await firmador.asegurarClave()
        return try await firmador.firmar(
            accion: Self.accion, huella: Self.huella,
            confirmacion: .trasClicExplicito(accion: Self.accion, huella: Self.huella)
        )
    }

    private func clavesJSON(_ datos: DatosFirmaBrida) throws -> Set<String> {
        Set(try datos.objetoJSON().keys)
    }

    @Test("solo el --almacen de una ranura válida da ranura:<n>; lo demás, nil (v1)")
    func dominioDesdeElAlmacen() {
        #expect(Self.prefijo == "\(Self.builds)/ranuras")
        #expect(dominio(["--almacen=\(Self.prefijo)/7/almacen"]) == "ranura:7")
        #expect(dominio(["--almacen=\(Self.prefijo)/12/almacen/"]) == "ranura:12")
        #expect(dominio(["--almacen=\(Self.prefijo)/1/almacen", "--modalidad-benchmark=texto"]) == "ranura:1")
        // Sin --almacen (la vía real) no hay dominio: v1 de siempre.
        #expect(dominio([]) == nil)
        #expect(dominio(["--seccion=inicio"]) == nil)
        // Formas que no son el almacén de una ranura: fallan cerrado a v1.
        for raro in ["0", "13", "07", "+7", "siete"] {
            #expect(dominio(["--almacen=\(Self.prefijo)/\(raro)/almacen"]) == nil, "número \(raro)")
        }
        #expect(dominio(["--almacen=\(Self.prefijo)/7"]) == nil)
        #expect(dominio(["--almacen=\(Self.prefijo)/7/otra"]) == nil)
        #expect(dominio(["--almacen=\(Self.prefijo)/7/almacen/sub"]) == nil)
        #expect(dominio(["--almacen=\(Self.prefijo)"]) == nil)
        #expect(dominio(["--almacen=/Users/prueba/otra/ranuras/7/almacen"]) == nil)
        #expect(dominio(["--almacen=\(Self.prefijo)/7/../8/almacen"]) == nil)
        #expect(dominio(["--almacen=ranuras/7/almacen"]) == nil)
        // La variable de respaldo no obliga al almacén aislado: no da dominio de ranura.
        #expect(dominio([], entorno: Self.entorno.merging(
            ["BRIDA_ALMACEN_RUTA": "\(Self.prefijo)/7/almacen"]) { $1 }) == nil)
        // Este proceso de pruebas no lleva --almacen: el dominio por omisión es el real.
        #expect(DominioFirmaBrida.actual() == nil)
    }

    @Test("en ranura firma brida-confirmacion:v2 con ranura:<n> y lo declara en firma.dominio")
    func firmaV2EnRanura() async throws {
        let (firmador, motor) = firmador(dominio: dominio(["--almacen=\(Self.prefijo)/7/almacen"]))
        let datos = try await firmar(firmador)

        let esperado = "brida-confirmacion:v2\nranura:7\n\(Self.accion)\n\(Self.huella)\n1970-01-01T00:00:00Z\nnonce-dominio-0001"
        #expect(motor.mensajesFirmados() == [Data(esperado.utf8)])
        #expect(datos.dominio == "ranura:7")
        #expect(try clavesJSON(datos) == ["algoritmo", "fecha", "nonce", "valor", "dominio"])
        #expect(try datos.objetoJSON()["dominio"] as? String == "ranura:7")
    }

    @Test("la vía real no cambia: mensaje v1 y JSON sin la clave dominio")
    func viaRealSinCambios() async throws {
        let (firmador, motor) = firmador(dominio: nil)
        let datos = try await firmar(firmador)

        let esperado = FirmaBrida.mensaje(accion: Self.accion, huella: Self.huella,
                                          fecha: "1970-01-01T00:00:00Z", nonce: "nonce-dominio-0001")
        #expect(String(decoding: esperado, as: UTF8.self)
                == "brida-confirmacion:v1\n\(Self.accion)\n\(Self.huella)\n1970-01-01T00:00:00Z\nnonce-dominio-0001")
        #expect(motor.mensajesFirmados() == [esperado])
        #expect(datos.dominio == nil)
        #expect(try clavesJSON(datos) == ["algoritmo", "fecha", "nonce", "valor"])
        // El cuerpo que viaja al backend tampoco lleva «dominio» (ni como null).
        let cuerpo = String(decoding: try JSONEncoder().encode(datos), as: UTF8.self)
        #expect(!cuerpo.contains("\"dominio\""))
    }

    @Test("con una clave P-256 real la firma de ranura verifica el mensaje v2 y no el v1")
    func firmaRealVerificaV2() async throws {
        let firmador = FirmaBrida(
            almacenamiento: AlmacenClaveFirmaBridaTemporal(), motor: MotorCriptograficoFirmaBridaTemporal(),
            dominio: { "ranura:3" }
        )
        let publica = try P256.Signing.PublicKey(derRepresentation: try await firmador.asegurarClave().der)
        let datos = try await firmar(firmador)
        let firma = try P256.Signing.ECDSASignature(derRepresentation: try #require(Data(base64Encoded: datos.valor)))
        let v2 = FirmaBrida.mensajeDominio("ranura:3", accion: Self.accion, huella: Self.huella,
                                           fecha: datos.fecha, nonce: datos.nonce)
        #expect(publica.isValidSignature(firma, for: v2))
        #expect(!publica.isValidSignature(firma, for: FirmaBrida.mensaje(
            accion: Self.accion, huella: Self.huella, fecha: datos.fecha, nonce: datos.nonce)))
        #expect(!publica.isValidSignature(firma, for: FirmaBrida.mensajeDominio(
            "ranura:4", accion: Self.accion, huella: Self.huella, fecha: datos.fecha, nonce: datos.nonce)))
    }

    /// Solo para el E2E aislado: exporta la clave pública y tres firmas reales (ranura 2 desde su
    /// `--almacen`, ranura 3 y vía real) de la misma clave para que el backend las verifique. No
    /// corre en la suite normal.
    @Test("exportación para el E2E aislado del backend",
          .enabled(if: ProcessInfo.processInfo.environment["BRIDA_E2E_FIRMA_RANURA_SALIDA"] != nil))
    func exportarParaE2E() async throws {
        let salida = try #require(ProcessInfo.processInfo.environment["BRIDA_E2E_FIRMA_RANURA_SALIDA"])
        let huella = ProcessInfo.processInfo.environment["BRIDA_E2E_FIRMA_RANURA_HUELLA"] ?? Self.huella
        let almacen = AlmacenClaveFirmaBridaTemporal()
        let motor = MotorCriptograficoFirmaBridaTemporal()
        func firmar(_ dominio: String?) async throws -> DatosFirmaBrida {
            let firmador = FirmaBrida(almacenamiento: almacen, motor: motor, dominio: { dominio })
            _ = try await firmador.asegurarClave()
            return try await firmador.firmar(
                accion: Self.accion, huella: huella,
                confirmacion: .trasClicExplicito(accion: Self.accion, huella: huella))
        }
        let clave = try await FirmaBrida(almacenamiento: almacen, motor: motor).asegurarClave()
        let ranura2 = dominio(["--almacen=\(Self.prefijo)/2/almacen"])
        #expect(ranura2 == "ranura:2")
        let cuerpo: [String: Any] = [
            "clave_publica": clave.base64,
            "accion": Self.accion,
            "huella": huella,
            "ranura2": try await firmar(ranura2).objetoJSON(),
            "ranura3": try await firmar("ranura:3").objetoJSON(),
            "real": try await firmar(nil).objetoJSON(),
        ]
        try JSONSerialization.data(withJSONObject: cuerpo, options: [.sortedKeys])
            .write(to: URL(fileURLWithPath: salida), options: .atomic)
    }
}
