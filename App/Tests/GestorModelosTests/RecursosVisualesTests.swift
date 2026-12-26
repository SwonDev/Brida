//
//  RecursosVisualesTests — regresión del cierre por Bundle.module
//
//  El valor de `LogoProveedor` es que nunca hace fatalError: si el logo no
//  está, devuelve nil y la vista usa un SF Symbol. Estas pruebas fijan ese
//  contrato y la resolución desde el directorio Logos del bundle.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Logotipos de proveedores", .estadoDePruebaPropio)
struct RecursosVisualesTests {
    /// PNG válido de 1x1 píxel; solo importa que exista como fichero.
    private static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg==")!

    @Test("Resuelve el logo desde Logos/ del bundle, con nombre normalizado")
    func logoDesdeSubdirectorio() throws {
        let raiz = try bundleTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let bundle = try #require(Bundle(url: raiz))
        let url = LogoProveedor.url(nombre: "QWEN", en: bundle)
        #expect(url?.lastPathComponent == "qwen.png")
        #expect(url?.deletingLastPathComponent().lastPathComponent == "Logos")
    }

    @Test("Un nombre ajeno a la lista nunca se resuelve")
    func nombreDesconocido() {
        #expect(LogoProveedor.url(nombre: "../secreto", en: .main) == nil)
        #expect(LogoProveedor.url(nombre: "proveedor-inexistente", en: .main) == nil)
    }

    private func bundleTemporal() throws -> URL {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("logo-proveedor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: raiz.appendingPathComponent("Logos", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Self.png.write(to: raiz.appendingPathComponent("Logos/qwen.png"))
        return raiz
    }
}
