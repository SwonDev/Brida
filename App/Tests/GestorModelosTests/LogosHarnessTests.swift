import AppKit
import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Logos oficiales de harnesses", .estadoDePruebaPropio)
struct LogosHarnessTests {
    static var carpetaHarnesses: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/Resources/HarnessLogos")
    }

    @Test("Todos los 21 harnesses de CatalogoHarnesses tienen PNG oficial entre 128 y 256 px y ≤ 100 KB")
    func logosEmpaquetados() throws {
        #expect(CatalogoHarnesses.todos.count == 21)
        for harness in CatalogoHarnesses.todos {
            let url = try #require(ResolverLogoHarness.url(id: harness.id, bundle: .main),
                                   "Falta el logo empaquetado de \(harness.id)")
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let bytes = (attrs[.size] as? NSNumber)?.intValue ?? 0
            #expect(bytes > 0 && bytes <= 100_000,
                    "Logo de \(harness.id) pesa \(bytes) B (> 100 KB)")
            let img = try #require(NSImage(contentsOf: url),
                                   "No se puede decodificar el logo de \(harness.id)")
            let cg = try #require(img.cgImage(forProposedRect: nil, context: nil, hints: nil))
            #expect(cg.width >= 128 && cg.height >= 128,
                    "Logo de \(harness.id) menor de 128 px: \(cg.width)×\(cg.height)")
            #expect(cg.width <= 256 && cg.height <= 256,
                    "Logo de \(harness.id) mayor de 256 px: \(cg.width)×\(cg.height)")
        }
        #expect(ResolverLogoHarness.url(id: "../opencode", bundle: .main) == nil)
    }

    @Test("gentle-ai y gentle-shell usan logos distintos")
    func gentleAiYShellDistintos() throws {
        let ai = try Data(contentsOf: Self.carpetaHarnesses.appendingPathComponent("harness-gentle-ai.png"))
        let shell = try Data(contentsOf: Self.carpetaHarnesses.appendingPathComponent("harness-gentle-shell.png"))
        #expect(ai != shell, "harness-gentle-ai.png y harness-gentle-shell.png no deben ser el mismo archivo")
    }

    @Test("LICENCIAS-HARNESS.md documenta cada uno de los 21 harnesses")
    func licenciasDocumentadas() throws {
        let texto = try String(
            contentsOf: Self.carpetaHarnesses.appendingPathComponent("LICENCIAS-HARNESS.md"),
            encoding: .utf8)
        for harness in CatalogoHarnesses.todos {
            #expect(texto.contains("`harness-\(harness.id).png`"),
                    "LICENCIAS-HARNESS.md no cita harness-\(harness.id).png")
        }
    }
}
