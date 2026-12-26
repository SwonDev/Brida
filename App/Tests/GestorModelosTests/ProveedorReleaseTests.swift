//
//  ProveedorReleaseTests.swift — manifiesto, confianza y proveedor local
//
//  Clave Ed25519 generada en la propia prueba: nunca se usa una clave real ni se
//  guarda un secreto. Los fixtures viven en un temporal propio y se borran al acabar.
//

import CryptoKit
import Foundation
import Testing
@testable import GestorModelos

@Suite("Manifiesto, confianza y proveedor local", .estadoDePruebaPropio)
struct ProveedorReleaseTests {
    private struct Fixture {
        let raiz: URL
        let contenido: ManifiestoRelease
        let datos: Data
        let clavePrivada: Curve25519.Signing.PrivateKey
        let paquete: URL
        var clavePublica: String { clavePrivada.publicKey.rawRepresentation.base64EncodedString() }
    }

    private static func clave(_ kid: String = "k1", publica: String,
                              retirada: Date? = nil) -> ClaveConfianzaRelease {
        ClaveConfianzaRelease(kid: kid, publica: publica, retirada: retirada)
    }

    private static func verificador(claves: [ClaveConfianzaRelease], canal: String = "estable",
                                    macOS: String = "27.0") -> VerificadorManifiestoRelease {
        VerificadorManifiestoRelease(
            claves: claves, canal: canal, appID: "dev.swon.brida",
            macOS: VersionBridaComparable(macOS)!,
            ahora: { ISO8601DateFormatter().date(from: "2026-12-07T00:00:00Z")! })
    }

    private static func verificador(_ clave: ClaveConfianzaRelease, canal: String = "estable",
                                    macOS: String = "27.0") -> VerificadorManifiestoRelease {
        verificador(claves: [clave], canal: canal, macOS: macOS)
    }

    private static func crearFixture(version: String = "1.4.0", build: Int = 140,
                                     publicado: String = "2026-12-01T00:00:00Z",
                                     caduca: String = "2027-06-01T00:00:00Z",
                                     macOSMinimo: String = "27.0", kid: String = "k1",
                                     nombre: String = "Brida-de-prueba.zip",
                                     tamanoDeclarado: Int? = nil) throws -> Fixture {
        let gestor = FileManager.default
        let raiz = EntornoActualizacion.raizTemporal
            .appendingPathComponent("brida-release-\(UUID().uuidString)", isDirectory: true)
        try gestor.createDirectory(at: raiz, withIntermediateDirectories: true)
        let paquete = raiz.appendingPathComponent("Brida-de-prueba.zip")
        let contenidoPaquete = Data("paquete de prueba".utf8)
        try contenidoPaquete.write(to: paquete)
        let clave = Curve25519.Signing.PrivateKey()
        let contenido = ManifiestoRelease(
            esquema: 1, canal: "estable", appID: "dev.swon.brida",
            version: version, build: build, macOSMinimo: macOSMinimo, arquitectura: "arm64",
            publicado: publicado, caduca: caduca,
            backendCompatible: "0.1", mcpCompatible: "0.1", esquemaEstado: 1, kid: kid,
            artefactos: [ArtefactoManifiestoRelease(
                nombre: nombre, tamano: tamanoDeclarado ?? contenidoPaquete.count,
                sha256: try VerificadorReleaseBrida.huella(archivo: paquete), tipo: "app")],
            firma: "")
        var firmado = contenido
        firmado.firma = try clave.signature(for: contenido.datosCanonicos()).base64EncodedString()
        let datos = try firmado.bytesPublicados()
        try datos.write(to: raiz.appendingPathComponent(ManifiestoRelease.nombreAppcast))
        return Fixture(raiz: raiz, contenido: contenido, datos: datos,
                       clavePrivada: clave, paquete: paquete)
    }

    private static func verificado(_ fixture: Fixture, versionInstalada: String = "1.3.0",
                                   build: Int = 130) throws -> ManifiestoVerificado {
        try verificador(clave(publica: fixture.clavePublica)).verificar(
            fixture.datos, versionInstalada: VersionBridaComparable(versionInstalada)!,
            buildInstalado: build)
    }

    @Test("El appcast local se lee y verifica; el artefacto se copia con su tope")
    func appcastYArtefactoLocal() async throws {
        let fixture = try Self.crearFixture()
        defer { try? FileManager.default.removeItem(at: fixture.raiz) }
        let proveedor = ProveedorReleaseLocal(carpeta: fixture.raiz)
        let datos = try await proveedor.leerManifiesto()
        #expect(datos == fixture.datos)
        let verificado = try Self.verificado(fixture)
        let destino = fixture.raiz.appendingPathComponent("copia.zip")
        try await proveedor.descargarArtefacto(verificado.manifiesto.artefactos[0].nombre,
                                               a: destino, en: verificado)
        #expect(try Data(contentsOf: destino) == Data(contentsOf: fixture.paquete))
        let corto = try Self.crearFixture(tamanoDeclarado: 5)
        defer { try? FileManager.default.removeItem(at: corto.raiz) }
        let verificadoCorto = try Self.verificado(corto)
        let destinoCorto = corto.raiz.appendingPathComponent("corta.zip")
        await #expect(throws: ErrorManifiestoRelease.tamanoNoCoincide) {
            try await ProveedorReleaseLocal(carpeta: corto.raiz)
                .descargarArtefacto(verificadoCorto.manifiesto.artefactos[0].nombre,
                                    a: destinoCorto, en: verificadoCorto)
        }
        #expect(!FileManager.default.fileExists(atPath: destinoCorto.path))
        #expect((try? FileManager.default.contentsOfDirectory(atPath: corto.raiz.path))?
            .contains { $0.contains(".tmp-") } != true)
    }

    @Test("Ningún proveedor de appcast entrega huellas sin verificar")
    func ultimoReleaseFallaCerrado() async throws {
        let fixture = try Self.crearFixture()
        defer { try? FileManager.default.removeItem(at: fixture.raiz) }
        await #expect(throws: ErrorActualizacionBrida.sinVerificacion) {
            _ = try await ProveedorReleaseLocal(carpeta: fixture.raiz)
                .ultimoRelease(ConfiguracionActualizacionBrida())
        }
    }

    @Test("Firma, JCS, artefacto y reglas de confianza")
    func firmaJCSYReglas() throws {
        let fixture = try Self.crearFixture()
        let caducado = try Self.crearFixture(caduca: "2026-01-01T00:00:00Z")
        let peligroso = try Self.crearFixture(nombre: "../evil.zip")
        let beta = try Self.crearFixture(version: "1.5.0-beta", build: 150)
        let moderno = try Self.crearFixture(macOSMinimo: "28.0")
        let ilegible = try Self.crearFixture(version: "1.4.x")
        defer { for caso in [fixture, caducado, peligroso, beta, moderno, ilegible] {
            try? FileManager.default.removeItem(at: caso.raiz)
        } }
        let verificador = Self.verificador(Self.clave(publica: fixture.clavePublica))
        let verificado = try Self.verificado(fixture)
        var alterado = fixture.datos
        alterado.replaceSubrange(alterado.range(of: Data("1.4.0".utf8))!, with: Data("1.4.1".utf8))
        #expect(throws: ErrorManifiestoRelease.firmaInvalida) { try verificador.verificar(alterado, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130) }
        let otra = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        #expect(throws: ErrorManifiestoRelease.firmaInvalida) { try Self.verificador(Self.clave("k1", publica: otra)).verificar(fixture.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130) }
        #expect(throws: ErrorManifiestoRelease.firmaAusente) { try verificador.verificar(try fixture.contenido.bytesPublicados(), versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130) }
        #expect(throws: ErrorManifiestoRelease.sinClaveFijada) { try Self.verificador(claves: []).verificar(fixture.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130) }
        try verificador.verificarArtefacto("Brida-de-prueba.zip", archivo: fixture.paquete, en: verificado)
        let enlaceArtefacto = fixture.raiz.appendingPathComponent("enlace.zip")
        try FileManager.default.createSymbolicLink(at: enlaceArtefacto,
                                                   withDestinationURL: fixture.paquete)
        #expect(throws: ErrorManifiestoRelease.artefactoNoPermitido) {
            try verificador.verificarArtefacto("Brida-de-prueba.zip",
                                               archivo: enlaceArtefacto, en: verificado)
        }
        let alteradoFichero = fixture.raiz.appendingPathComponent("alterado.zip")
        try Data("paquete de pruebo".utf8).write(to: alteradoFichero)
        #expect(throws: ErrorManifiestoRelease.huellaNoCoincide) {
            try verificador.verificarArtefacto("Brida-de-prueba.zip", archivo: alteradoFichero, en: verificado)
        }
        let corto = fixture.raiz.appendingPathComponent("corto.zip")
        try Data("paquete".utf8).write(to: corto)
        #expect(throws: ErrorManifiestoRelease.tamanoNoCoincide) {
            try verificador.verificarArtefacto("Brida-de-prueba.zip", archivo: corto, en: verificado)
        }
        #expect(throws: ErrorManifiestoRelease.caducado) {
            try Self.verificador(Self.clave(publica: caducado.clavePublica)).verificar(caducado.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        }
        #expect(throws: ErrorManifiestoRelease.versionNoNueva) { try verificador.verificar(fixture.datos, versionInstalada: VersionBridaComparable("1.4.0")!, buildInstalado: 130) }
        #expect(throws: ErrorManifiestoRelease.versionNoNueva) { try verificador.verificar(fixture.datos, versionInstalada: VersionBridaComparable("1.5.0")!, buildInstalado: 130) }
        #expect(throws: ErrorManifiestoRelease.versionNoNueva) { try verificador.verificar(fixture.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 140) }
        #expect(throws: ErrorManifiestoRelease.manifiestoIlegible) { try Self.verificador(Self.clave(publica: ilegible.clavePublica)).verificar(ilegible.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130) }
        #expect(throws: ErrorManifiestoRelease.manifiestoIncompatible("sufijo en canal estable")) {
            try Self.verificador(Self.clave(publica: beta.clavePublica)).verificar(beta.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        }
        #expect(VersionBridaComparable("1.5.0-beta.10")! > VersionBridaComparable("1.5.0-beta.9")!)
        #expect(VersionBridaComparable("1.4.9")! < VersionBridaComparable("1.4.10")!)
        #expect(throws: ErrorManifiestoRelease.manifiestoIncompatible("macOS mínimo")) {
            try Self.verificador(Self.clave(publica: moderno.clavePublica)).verificar(moderno.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        }
        #expect(throws: ErrorManifiestoRelease.manifiestoIncompatible("esquema, canal, app o arquitectura")) {
            try Self.verificador(Self.clave(publica: fixture.clavePublica), canal: "pruebas").verificar(fixture.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        }
        #expect(throws: ErrorManifiestoRelease.artefactoNoPermitido) {
            try Self.verificador(Self.clave(publica: peligroso.clavePublica)).verificar(peligroso.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        }
        let conExtra = try JSONSerialization.jsonObject(with: fixture.datos) as? [String: Any] ?? [:]
        var conExtra2 = conExtra
        conExtra2["extra"] = true
        let datosExtra = try CanonicalizacionJCS.canonico(conExtra2)
        #expect(throws: ErrorManifiestoRelease.manifiestoIlegible) {
            try verificador.verificar(datosExtra, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        }
        #expect(String(data: try fixture.contenido.datosCanonicos().prefix(26), encoding: .utf8)
                == "brida-release-manifest-v1\n")
        var textoDuplicado = String(data: fixture.datos, encoding: .utf8)!
        textoDuplicado.insert(contentsOf: "\"kid\":\"k1\",",
                              at: textoDuplicado.index(after: textoDuplicado.startIndex))
        let duplicado = Data(textoDuplicado.utf8)
        #expect(throws: ErrorJSONCanonico.duplicado("kid")) {
            try CanonicalizacionJCS.objeto(duplicado)
        }
    }

    @Test("Rotación con kid y retirada, configuración y límites del proveedor local")
    func rotacionConfiguracionYLimites() async throws {
        let fixture = try Self.crearFixture()
        defer { try? FileManager.default.removeItem(at: fixture.raiz) }
        let otra = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let actual = Self.clave("k1", publica: fixture.clavePublica)
        #expect(try Self.verificador(claves: [Self.clave("k2", publica: otra), actual]).verificar(
            fixture.datos, versionInstalada: VersionBridaComparable("1.3.0")!,
            buildInstalado: 130).manifiesto.version == "1.4.0")
        #expect(throws: ErrorManifiestoRelease.kidDesconocido) {
            try Self.verificador(claves: [Self.clave("k2", publica: otra)]).verificar(
                fixture.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        }
        let sinKid = try Self.crearFixture(kid: "")
        defer { try? FileManager.default.removeItem(at: sinKid.raiz) }
        #expect(throws: ErrorManifiestoRelease.kidDesconocido) {
            try Self.verificador(Self.clave(publica: sinKid.clavePublica)).verificar(
                sinKid.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        }
        let retirada = Self.clave("k1", publica: fixture.clavePublica,
                                  retirada: ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z"))
        #expect(throws: ErrorManifiestoRelease.claveRetirada) {
            try Self.verificador(retirada).verificar(
                fixture.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        }
        var configuracion = ConfiguracionCanalEstable(
            repositorio: "proyecto/brida", claves: [actual])
        #expect(configuracion.estaHabilitada)
        #expect(configuracion.urlAppcast()?.absoluteString
                == "https://github.com/proyecto/brida/releases/latest/download/appcast.json")
        let k1 = Self.clave("k1", publica: fixture.clavePublica)
        let k2 = Self.clave("k2", publica: otra)
        #expect(VerificadorManifiestoRelease.clavesValidas([k1, k2]))
        #expect(!VerificadorManifiestoRelease.clavesValidas([]))
        #expect(!VerificadorManifiestoRelease.clavesValidas([k1, k2, k1]))
        #expect(!VerificadorManifiestoRelease.clavesValidas([k1, Self.clave("k1", publica: otra)]))
        #expect(!VerificadorManifiestoRelease.clavesValidas([k1, Self.clave("k2", publica: k1.publica)]))
        #expect(!VerificadorManifiestoRelease.clavesValidas([Self.clave("", publica: fixture.clavePublica)]))
        let sinClaves = ConfiguracionCanalEstable(repositorio: "proyecto/brida", claves: [])
        #expect(sinClaves.urlAppcast() != nil)
        #expect(!sinClaves.estaHabilitada)
        configuracion.claves = [k1, k2]
        #expect(configuracion.estaHabilitada)
        configuracion.claves = [k1, k2, k1]
        #expect(!configuracion.estaHabilitada)
        configuracion.claves = [Self.clave("k1", publica: "abc")]
        #expect(!configuracion.estaHabilitada)
        #expect(!ConfiguracionCanalEstable.desactivada.estaHabilitada)
        let grande = fixture.raiz.appendingPathComponent("grande", isDirectory: true)
        try FileManager.default.createDirectory(at: grande, withIntermediateDirectories: true)
        try Data(count: ManifiestoRelease.tope + 1).write(
            to: grande.appendingPathComponent(ManifiestoRelease.nombreAppcast))
        await #expect(throws: ErrorActualizacionBrida.respuestaInvalida) {
            try await ProveedorReleaseLocal(carpeta: grande).leerManifiesto()
        }
        let enlace = fixture.raiz.appendingPathComponent("enlace", isDirectory: true)
        try FileManager.default.createDirectory(at: enlace, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: enlace.appendingPathComponent(ManifiestoRelease.nombreAppcast),
            withDestinationURL: fixture.raiz.appendingPathComponent(ManifiestoRelease.nombreAppcast))
        await #expect(throws: ErrorActualizacionBrida.respuestaInvalida) {
            try await ProveedorReleaseLocal(carpeta: enlace).leerManifiesto()
        }
        let conFraccion = try Self.crearFixture(caduca: "2027-06-01T00:00:00.123Z")
        defer { try? FileManager.default.removeItem(at: conFraccion.raiz) }
        #expect(try Self.verificado(conFraccion).manifiesto.version == "1.4.0")
    }

    @Test("Reglas estrictas de JCS, fechas y confianza")
    func reglasEstrictas() throws {
        let futuro = try Self.crearFixture(publicado: "2027-01-01T00:00:00Z")
        let cercano = try Self.crearFixture(caduca: "2026-12-07T00:00:01Z")
        defer { for caso in [futuro, cercano] {
            try? FileManager.default.removeItem(at: caso.raiz)
        } }
        #expect(throws: ErrorManifiestoRelease.manifiestoIncompatible("publicado")) {
            try Self.verificado(futuro)
        }
        let reloj = RelojPrueba(ISO8601DateFormatter().date(from: "2026-12-07T00:00:00Z")!)
        let verificador = VerificadorManifiestoRelease(
            claves: [Self.clave(publica: cercano.clavePublica)], canal: "estable",
            appID: "dev.swon.brida", macOS: VersionBridaComparable("27.0")!,
            ahora: { reloj.fecha })
        #expect(try verificador.verificar(cercano.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130).manifiesto.version == "1.4.0")
        reloj.fecha = reloj.fecha.addingTimeInterval(2)
        #expect(throws: ErrorManifiestoRelease.caducado) {
            try verificador.verificar(cercano.datos, versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        }
        #expect(throws: ErrorJSONCanonico.duplicado("é")) {
            try CanonicalizacionJCS.objeto(Data("{\"é\":1,\"é\":2}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.profundidad) {
            try CanonicalizacionJCS.objeto(Data((String(repeating: "[", count: 17)
                + String(repeating: "]", count: 17)).utf8))
        }
        #expect(throws: ErrorJSONCanonico.numeroNoSoportado) {
            try CanonicalizacionJCS.objeto(Data("{\"build\":140.0}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.numeroNoSoportado) {
            try CanonicalizacionJCS.objeto(Data("{\"n\":9007199254740992}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.numeroNoSoportado) {
            try CanonicalizacionJCS.objeto(Data("{\"n\":-9007199254740992}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.numeroNoSoportado) {
            try CanonicalizacionJCS.objeto(Data("{\"n\":18446744073709551615}".utf8))
        }
        #expect(throws: ErrorJSONCanonico.numeroNoSoportado) {
            try CanonicalizacionJCS.objeto(Data("{\"n\":9223372036854775808}".utf8))
        }
        #expect(try CanonicalizacionJCS.objeto(Data("{\"n\":9007199254740991}".utf8))["n"] as? Int
                == 9_007_199_254_740_991)
        #expect(throws: ErrorManifiestoRelease.manifiestoIlegible) {
            try VerificadorManifiestoRelease.versionInstalada("")
        }
        #expect(VersionBridaComparable("1.5.0+meta")! == VersionBridaComparable("1.5.0")!)
        #expect(!VerificadorManifiestoRelease.nombrePermitido(String(repeating: "é", count: 128)))
        let vector: [String: Any] = [
            "\r": "Carriage Return", "1": "One", "\u{0080}": "Control",
            "ö": "Latin Small Letter O With Diaeresis", "€": "Euro Sign",
            "😀": "Emoji: Grinning Face", "\u{FB33}": "Hebrew Letter Dalet With Dagesh",
        ]
        #expect(String(data: try CanonicalizacionJCS.canonico(vector), encoding: .utf8)
            == "{\"\\r\":\"Carriage Return\",\"1\":\"One\",\"\u{0080}\":\"Control\",\"ö\":\"Latin Small Letter O With Diaeresis\",\"€\":\"Euro Sign\",\"😀\":\"Emoji: Grinning Face\",\"דּ\":\"Hebrew Letter Dalet With Dagesh\"}")
    }

    @Test("Un manifiesto firmado solo se acepta con sus bytes exactos")
    func manifiestoFirmadoRecodificado() throws {
        let fixture = try Self.crearFixture()
        defer { try? FileManager.default.removeItem(at: fixture.raiz) }
        #expect(try Self.verificado(fixture).manifiesto.version == "1.4.0")
        let texto = try #require(String(data: fixture.datos, encoding: .utf8))
        var variantes: [Data] = [
            Data([0xEF, 0xBB, 0xBF]) + fixture.datos,
            Data((texto.dropLast() + ",}").utf8),
        ]
        for codificacion in [String.Encoding.utf16, .utf16LittleEndian, .utf16BigEndian,
                             .utf32, .utf32LittleEndian, .utf32BigEndian] {
            variantes.append(try #require(texto.data(using: codificacion)))
        }
        // JSON estricto con el mismo contenido firmado, pero con otros bytes.
        let primera = "\"appID\":\"dev.swon.brida\""
        #expect(texto.hasPrefix("{" + primera + ","))
        let mismoContenido = [
            " " + texto,
            texto + "\n",
            "{" + texto.dropFirst(primera.count + 2).dropLast() + "," + primera + "}",
            texto.replacingOccurrences(of: "\"estable\"", with: "\"\\u0065stable\""),
        ].map { Data($0.utf8) }
        for variante in mismoContenido {
            #expect(variante != fixture.datos)
            #expect(throws: Never.self) { try CanonicalizacionJCS.objeto(variante) }
        }
        variantes += mismoContenido
        let verificador = Self.verificador(Self.clave(publica: fixture.clavePublica))
        for variante in variantes {
            #expect(throws: ErrorManifiestoRelease.manifiestoIlegible) {
                try verificador.verificar(variante, versionInstalada: VersionBridaComparable("1.3.0")!,
                                          buildInstalado: 130)
            }
        }
    }

    @Test("Fechas estrictas: forma exacta y fecha imposible rechazada")
    func fechasEstrictas() throws {
        #expect(VerificadorManifiestoRelease.fechaISO("2026-12-01T00:00:00Z") != nil)
        #expect(VerificadorManifiestoRelease.fechaISO("2026-12-01T00:00:00.123Z") != nil)
        #expect(VerificadorManifiestoRelease.fechaISO("2026-12-01T01:02:03+02:00") != nil)
        for laxa in [" 2026-12-01T00:00:00Z", "26-12-01T00:00:00Z", "12026-12-01T00:00:00Z",
                     "2026-12-01T00:00:00z", "2026-12-01T00:00:00.123456Z",
                     "2026-02-30T00:00:00Z", "2026-12-01T24:00:00Z", "2026-12-01T00:00:60Z",
                     "2026-12-01T00:00:00", "2026-12-01T00:00:00Zjunk"] {
            #expect(VerificadorManifiestoRelease.fechaISO(laxa) == nil, "debía rechazar \(laxa)")
        }
        let imposible = try Self.crearFixture(publicado: "2026-11-31T00:00:00Z")
        defer { try? FileManager.default.removeItem(at: imposible.raiz) }
        #expect(throws: ErrorManifiestoRelease.manifiestoIncompatible("publicado")) {
            try Self.verificado(imposible)
        }
    }
}

private nonisolated final class RelojPrueba: @unchecked Sendable {
    var fecha: Date
    init(_ fecha: Date) { self.fecha = fecha }
}
