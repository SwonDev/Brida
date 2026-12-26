//
//  LimpiezaPreferenciasTests.swift — la ventana principal recuerda su sitio al actualizar
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("El sitio de la ventana principal", .estadoDePruebaPropio)
struct LimpiezaPreferenciasTests {
    private static let antiguas = [
        "NSWindow Frame SwiftUI.WindowGroup<GestorModelos.(unknown context at $106bd59f8).Vista>-1-AppWindow-1",
        "NSWindow Frame SwiftUI.WindowGroup<GestorModelos.(unknown context at $106c3b0e8).Vista>-1-AppWindow-1",
        "NSWindow Frame SwiftUI.WindowGroup<GestorModelos.RaizConEntorno<SwiftUI.EmptyView>>-1-AppWindow-1",
    ]
    private static let marco = "240 108 1440 900 0 0 1920 1050 "

    @Test("Al actualizar, el sitio pasa a la clave fija y las antiguas se borran")
    func mudanza() {
        let defaults = DefaultsDePrueba.nuevo()
        for clave in Self.antiguas { defaults.set(Self.marco, forKey: clave) }
        let ajenas = ["NSWindow Frame ficha-modelo-AppWindow-1", "NSWindow Frame manual-brida", "brida.restauracion.v1"]
        for clave in ajenas { defaults.set("suyo", forKey: clave) }

        #expect(LimpiezaPreferencias.mudarMarcos(defaults) == Self.antiguas.count)
        #expect(defaults.string(forKey: LimpiezaPreferencias.claveMarcoPrincipal) == Self.marco)
        for clave in Self.antiguas { #expect(defaults.object(forKey: clave) == nil) }
        for clave in ajenas { #expect(defaults.string(forKey: clave) == "suyo") }
    }

    @Test("El sitio que ya tiene la ventana no lo pisa una clave antigua")
    func noPisa() {
        let defaults = DefaultsDePrueba.nuevo()
        defaults.set("1 2 1100 800 0 0 1920 1050 ", forKey: LimpiezaPreferencias.claveMarcoPrincipal)
        defaults.set(Self.marco, forKey: Self.antiguas[0])
        #expect(LimpiezaPreferencias.mudarMarcos(defaults) == 1)
        #expect(defaults.string(forKey: LimpiezaPreferencias.claveMarcoPrincipal)?.hasPrefix("1 2 1100") == true)
        #expect(LimpiezaPreferencias.mudarMarcos(defaults) == 0)
    }

    @Test("Toda ventana de Brida lleva un nombre propio")
    func ventanasConNombre() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GestorModelos/AppEntry.swift")
        let grupos = try String(contentsOf: app, encoding: .utf8).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("WindowGroup") || $0.hasPrefix("Window(") }
        #expect(grupos.count >= 6)
        for grupo in grupos { #expect(grupo.contains("id: "), "\(grupo)") }
    }
}
