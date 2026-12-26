import Foundation
import Testing
@testable import GestorModelos

/// `Metadata.appintents` solo se incrusta con un TeamIdentifier real. La decisión
/// vive en `scripts/identidad-firma.sh` (`metadatos_intents_incluir`), que
/// `empaquetar.sh` consulta antes de ensamblar el bundle. Estas pruebas ejecutan
/// esa misma función, no una copia.
@Suite("Metadata.appintents según TeamIdentifier", .fueraDelGrupoCooperativo, .estadoDePruebaPropio)
nonisolated struct MetadatosIntentsTeamIDTests {
    /// `Tests/GestorModelosTests/<archivo>.swift` → raíz de `App/`.
    private static let raizApp = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Devuelve el código de salida de `metadatos_intents_incluir <equipo>`.
    private static func decision(_ equipo: String) throws -> Int32 {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = raizApp.appendingPathComponent("scripts/identidad-firma.sh").path
        proceso.arguments = ["-c", #". "$1" && metadatos_intents_incluir "$2""#, "sh", script, equipo]
        proceso.environment = ["PATH": "/usr/bin:/bin"]
        try proceso.run()
        proceso.waitUntilExit()
        return proceso.terminationStatus
    }

    @Test(arguments: ["", "not set", "adhoc", "ABCDE1234", "ABCDE123456", "abcde12345", "ABCDE1234-"])
    func excluyeCuandoNoHayTeamIDValido(_ equipo: String) throws {
        #expect(try Self.decision(equipo) != 0)
    }

    @Test(arguments: ["ABCDE12345", "A1B2C3D4E5"])
    func incluyeConTeamIDDeDiezCaracteres(_ equipo: String) throws {
        #expect(try Self.decision(equipo) == 0)
    }
}

@Suite("Identidad estable de Brida: Developer ID", .estadoDePruebaPropio)
struct IdentidadDeveloperIDTests {
    @Test func laIdentidadLocalEsEstable() {
        let firma = FirmaEjecutableBrida(
            identificador: "dev.swon.brida", esAdHoc: false,
            hoja: "aa11", valida: true, sellada: .certificado("aa11")
        )
        #expect(firma.esIdentidadEstable)
    }

    /// Volver a firmar la app con otro certificado no la hace pasar por la que se empaquetó: falla cerrado, con el
    /// almacén aislado y sin tocar el llavero.
    @Test func unaFirmaDistintaDeLaDeclaradaNoEsEstable() {
        let otroEquipo = FirmaEjecutableBrida(
            identificador: "dev.swon.brida", esAdHoc: false,
            hoja: "bb22", valida: true, equipo: "ABCDE12345", sellada: .equipo("ZYXWV98765")
        )
        #expect(!otroEquipo.esIdentidadEstable)
        let otraHoja = FirmaEjecutableBrida(
            identificador: "dev.swon.brida", esAdHoc: false,
            hoja: "bb22", valida: true, sellada: .certificado("aa11")
        )
        #expect(!otraHoja.esIdentidadEstable)
        let sinDeclarar = FirmaEjecutableBrida(
            identificador: "dev.swon.brida", esAdHoc: false,
            hoja: "bb22", valida: true, equipo: "ABCDE12345"
        )
        #expect(!sinDeclarar.esIdentidadEstable)
    }

    /// Vale el equipo de quien compile, no el de una persona concreta.
    @Test(arguments: ["ABCDE12345", "ZYXWV98765"])
    func elEquipoDeclaradoEsEstable(_ equipo: String) {
        let firma = FirmaEjecutableBrida(
            identificador: "dev.swon.brida", esAdHoc: false,
            hoja: nil, valida: true, equipo: equipo, sellada: .equipo(equipo)
        )
        #expect(firma.esIdentidadEstable)
    }

    /// Declarar un equipo no rescata una firma inválida ni una ad hoc.
    @Test(arguments: [(false, false), (true, true)])
    func elEquipoDeclaradoExigeFirmaValida(_ adHoc: Bool, _ valida: Bool) {
        let firma = FirmaEjecutableBrida(
            identificador: "dev.swon.brida", esAdHoc: adHoc,
            hoja: nil, valida: valida, equipo: "ABCDE12345", sellada: .equipo("ABCDE12345")
        )
        #expect(!firma.esIdentidadEstable)
        #expect(!firma.esLocalDeclarada)
    }

    @Test func laIdentidadSeLeeDelInfoPlist() {
        func leer(_ tipo: String, _ valor: String) -> IdentidadSelladaBrida? {
            IdentidadSelladaBrida(info: ["BridaIdentidadFirma": ["tipo": tipo, "valor": valor]])
        }
        #expect(leer("equipo", "ABCDE12345") == .equipo("ABCDE12345"))
        #expect(leer("certificado", "aa11") == .certificado("aa11"))
        #expect(leer("proyecto", "aa11") == .proyecto("aa11"))
        #expect(leer("adhoc", "") == .adHoc)
        #expect(leer("proyecto", "") == nil)
        #expect(leer("equipo", "") == nil)
        #expect(leer("otro", "x") == nil)
        #expect(IdentidadSelladaBrida(info: [:]) == nil)
    }
}
