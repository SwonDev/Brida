import Foundation
import Testing

@testable import GestorModelos

@Suite("Autocomprobación de instalación", .estadoDePruebaPropio)
struct AutocomprobacionInstalacionTests {
    private func informacion(_ id: String = "dev.swon.brida.pruebas") -> [String: Any] {
        [
            "CFBundleIdentifier": id,
            "CFBundleShortVersionString": "0.1.0",
            "CFBundleVersion": "2026.11.26",
        ]
    }

    private func recursosCompletos() throws -> URL {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-autocomprobacion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        for relativo in AutocomprobacionInstalacion.recursosRequeridos {
            let url = raiz.appendingPathComponent(relativo)
            if relativo == "IconosDock" {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url)
            }
        }
        return raiz
    }

    @Test("Un bundle completo no declara fallos")
    func bundleCompleto() throws {
        let raiz = try recursosCompletos()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let fallos = AutocomprobacionInstalacion.comprobarMetadatosYRecursos(
            info: informacion(), recursos: raiz)
        #expect(fallos.isEmpty)
    }

    @Test("Un recurso ausente impide aceptar la instalación")
    func recursoAusente() throws {
        let raiz = try recursosCompletos()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let recurso = raiz.appendingPathComponent("Fuentes/Inter-Regular.ttf")
        try FileManager.default.removeItem(at: recurso)
        let fallos = AutocomprobacionInstalacion.comprobarMetadatosYRecursos(
            info: informacion(), recursos: raiz)
        #expect(fallos.contains { $0.contains("Fuentes/Inter-Regular.ttf") })
    }

    @Test("Sin versión o con otro bundle la instalación no se acepta")
    func metadatosInvalidos() throws {
        let raiz = try recursosCompletos()
        defer { try? FileManager.default.removeItem(at: raiz) }
        var info = informacion("com.ejemplo.otra")
        info.removeValue(forKey: "CFBundleVersion")
        let fallos = AutocomprobacionInstalacion.comprobarMetadatosYRecursos(info: info, recursos: raiz)
        #expect(fallos.contains { $0.contains("CFBundleVersion") })
        #expect(fallos.contains { $0.contains("com.ejemplo.otra") })
    }

    /// Raíz de recursos real donde SwiftPM deja el bundle Core con su catálogo.
    private func raizRecursosReales() -> URL? {
        let candidatas = [
            Bundle.module.bundleURL.deletingLastPathComponent(),
            Bundle.main.resourceURL,
            Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent(),
            Bundle.main.bundleURL.deletingLastPathComponent(),
        ].compactMap { $0 }
        return candidatas.first { raiz in
            FileManager.default.fileExists(
                atPath: raiz.appendingPathComponent(AutocomprobacionInstalacion.recursoNucleo).path)
        }
    }

    @Test("El núcleo real del paquete supera la autocomprobación")
    func nucleoReal() throws {
        let raiz = try #require(raizRecursosReales(),
                                "no se encontró el bundle Core real del paquete")
        let fallos = AutocomprobacionInstalacion.comprobarNucleo(recursos: raiz)
        #expect(fallos.isEmpty)
    }

    @Test("Sin el catálogo de cadenas del núcleo la instalación no se acepta")
    func nucleoAusente() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-autocomprobacion-nucleo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let recurso = raiz.appendingPathComponent(AutocomprobacionInstalacion.recursoNucleo)
        try FileManager.default.createDirectory(
            at: recurso.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mensaje = TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.010")
        #expect(AutocomprobacionInstalacion.comprobarNucleo(recursos: raiz).contains(mensaje))
        try Data().write(to: recurso)
        #expect(AutocomprobacionInstalacion.comprobarNucleo(recursos: raiz).contains(mensaje))
        try Data("cadenas".utf8).write(to: recurso)
        #expect(AutocomprobacionInstalacion.comprobarNucleo(recursos: raiz).isEmpty)
        #expect(AutocomprobacionInstalacion.comprobarNucleo(recursos: nil)
            .contains(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.012")))
    }

    @Test("Si a la barra le faltan los textos de un módulo la instalación no se acepta")
    func ayudanteBarraIncompleto() throws {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-autocomprobacion-barra-\(UUID().uuidString).app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: app) }
        let recursos = app.appendingPathComponent("Contents/Library/LoginItems/BridaBarra.app/Contents/Resources")
        for relativo in AutocomprobacionInstalacion.recursosAyudanteBarra {
            let url = recursos.appendingPathComponent(relativo)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        #expect(AutocomprobacionInstalacion.comprobarAyudanteBarra(app: app).isEmpty)
        for modulo in ["GestorModelosCore", "BarraBrida", "BridaBarra"] {
            let paquete = recursos.appendingPathComponent("GestorModelos_\(modulo).bundle")
            let apartado = recursos.appendingPathComponent("apartado")
            try FileManager.default.moveItem(at: paquete, to: apartado)
            let fallos = AutocomprobacionInstalacion.comprobarAyudanteBarra(app: app)
            #expect(fallos.count == 1 && fallos[0].contains("GestorModelos_\(modulo).bundle"))
            try FileManager.default.moveItem(at: apartado, to: paquete)
        }
    }
}
