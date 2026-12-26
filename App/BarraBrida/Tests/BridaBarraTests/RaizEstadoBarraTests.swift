import Foundation
import Testing
import GestorModelosCore
@testable import BarraBrida

@Suite("La barra lee el estado que resuelve el backend", .estadoDePruebaPropio)
struct RaizEstadoBarraTests {
    @Test func laBarraSigueElAnclajeDeRaicesJson() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("barra-raiz-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let home = raiz.appendingPathComponent("home", isDirectory: true)
        let config = raiz.appendingPathComponent("config", isDirectory: true)
        let estado = raiz.appendingPathComponent("estado-real", isDirectory: true)
        for carpeta in [home, config, estado] {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        }
        let json = try JSONSerialization.data(withJSONObject: ["estado": estado.path])
        try json.write(to: config.appendingPathComponent("raices.json"))
        let rutas = RutasBarra(home: home, entorno: ["BRIDA_CONFIG_DIR": config.path])
        #expect(rutas.estadoDir.resolvingSymlinksInPath().path == estado.resolvingSymlinksInPath().path)
        #expect(rutas.estado("refresco-panel").path.hasSuffix("estado-real/refresco-panel"))
    }

    @Test func laBarraVigilaElEstadoDelHomeCuandoTieneContenido() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("barra-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let antiguo = home.appendingPathComponent(".local/state/modelos-motores", isDirectory: true)
        try FileManager.default.createDirectory(at: antiguo, withIntermediateDirectories: true)
        try "{}".write(to: antiguo.appendingPathComponent("vigilante.json"), atomically: true, encoding: .utf8)
        let rutas = RutasBarra(home: home, entorno: [:])
        #expect(rutas.estadoDir.resolvingSymlinksInPath().path == antiguo.resolvingSymlinksInPath().path)
    }

    @Test func laBarraConservaLaRaizAunqueElHomeGaneContenido() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("barra-estable-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let primera = RutasBarra(home: home, entorno: [:]).estadoDir.resolvingSymlinksInPath().path
        // Un archivo público aparece después en el estado antiguo del HOME: otra barra del mismo proceso no cambia de árbol.
        let antiguo = home.appendingPathComponent(".local/state/modelos-motores", isDirectory: true)
        try FileManager.default.createDirectory(at: antiguo, withIntermediateDirectories: true)
        try "{}".write(to: antiguo.appendingPathComponent("vigilante.json"), atomically: true, encoding: .utf8)
        let segunda = RutasBarra(home: home, entorno: [:]).estadoDir.resolvingSymlinksInPath().path
        #expect(segunda == primera)
        #expect(segunda != antiguo.resolvingSymlinksInPath().path)
    }
}
