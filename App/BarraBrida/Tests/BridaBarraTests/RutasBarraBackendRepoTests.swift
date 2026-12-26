//
//  RutasBarraBackendRepoTests.swift — BridaBarra prioriza el backend de Brida.app
//

import Foundation
import Testing
@testable import BarraBrida

@Suite("RutasBarra prioriza el backend empaquetado en la app contenedora", .estadoDePruebaPropio)
struct RutasBarraBackendRepoTests {
    @Test func priorizaBackendDeAppContenedoraSobreDotLocal() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch01-barra-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        let home = raiz.appendingPathComponent("home", isDirectory: true)
        let app = raiz.appendingPathComponent("Brida.app", isDirectory: true)
        let backendBin = app.appendingPathComponent("Contents/Resources/backend/bin", isDirectory: true)
        let backendPkg = app.appendingPathComponent("Contents/Resources/backend/gestor_modelos", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backendBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backendPkg, withIntermediateDirectories: true)

        let mc = backendBin.appendingPathComponent("modelos-control")
        let motores = backendPkg.appendingPathComponent("motores.json")
        try "#!/bin/sh\n".write(to: mc, atomically: true, encoding: .utf8)
        try "{}".write(to: motores, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mc.path)

        let rutas = RutasBarra(home: home, entorno: [:], appContenedora: app)
        #expect(rutas.control.standardizedFileURL == mc.standardizedFileURL)
        #expect(rutas.registroMotores.standardizedFileURL == motores.standardizedFileURL)
    }

    @Test func conGESTOR_PRUEBA_conservaAislamientoEnHomeDePrueba() {
        let prueba = FileManager.default.temporaryDirectory
            .appendingPathComponent("arch01-barra-prueba-\(UUID().uuidString)", isDirectory: true)
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("Brida.app", isDirectory: true)
        let rutas = RutasBarra(entorno: ["GESTOR_PRUEBA": prueba.path], appContenedora: app)
        let home = prueba.appendingPathComponent("home", isDirectory: true)
        #expect(rutas.control == home.appendingPathComponent(".local/lib/bin/modelos-control"))
    }
}
