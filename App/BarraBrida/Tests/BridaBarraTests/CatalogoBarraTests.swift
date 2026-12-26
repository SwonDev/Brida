import Foundation
import Testing
@testable import BarraBrida

@Suite("Catálogo y nombres", .estadoDePruebaPropio)
struct CatalogoBarraTests {
    @Test func leeElCatalogoYResuelveElServidorPropio() throws {
        let specs = try CatalogoBarra.leer(Fixture.url("catalogo"))
        #expect(specs.map(\.id) == ["hy4-flash", "inkling-2-mini",
                                    "qwen2.5-0.5b-instruct", "qwen2.5-0.5b-instruct-4bit"])
        let inkling = try #require(specs.first { $0.id == "inkling-2-mini" })
        #expect(inkling.propio)
        #expect(inkling.puerto == 8811)
        #expect(inkling.servicio == "ai.gestor-modelos-app.modelo.inkling-2-mini")
        #expect(inkling.motorActual == "mtplx")
        #expect(inkling.motores == ["mtplx", "omlx"])
        let hy4 = try #require(specs.first { $0.id == "hy4-flash" })
        #expect(!hy4.propio)
        #expect(hy4.motorActual == "omlx")
    }

    @Test func nombresUnicosConPrecision() throws {
        let specs = try CatalogoBarra.leer(Fixture.url("catalogo"))
        let nombres = CatalogoBarra.nombres(specs)
        #expect(nombres["qwen2.5-0.5b-instruct"] == "Qwen2.5 0.5B Instruct")
        #expect(nombres["qwen2.5-0.5b-instruct-4bit"] == "Qwen2.5 0.5B Instruct · 4 bits")
    }

    @Test func losNombresDelCatalogoVanLimpiosYSeDistinguen() throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("catalogo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: carpeta) } catch { Issue.record("No se pudo borrar el temporal") }
        }
        let catalogo = carpeta.appendingPathComponent("catalogo.json")
        let nombres = ["solo": "Glimmer 1.5 (local, visión, INT4, 512K)",
                       "cuatro": "Prisma 7B (local, INT4)", "ocho": "Prisma 7B (local, INT8)",
                       "uno": "org-a/Faro-3", "dos": "org-b/Faro-3",
                       "gemelo-a": "Eco 2 (local)", "gemelo-b": "Eco 2 (visión)"]
        try JSONSerialization.data(withJSONObject: ["modelos": nombres.mapValues { ["motor": "splash", "nombre": $0] }])
            .write(to: catalogo)
        let specs = try CatalogoBarra.leer(catalogo)
        let visibles = CatalogoBarra.nombres(specs)
        #expect(visibles == ["solo": "Glimmer 1.5", "cuatro": "Prisma 7B · INT4", "ocho": "Prisma 7B · INT8",
                             "uno": "Faro 3 · org-a", "dos": "Faro 3 · org-b",
                             "gemelo-a": "Eco 2 · gemelo-a", "gemelo-b": "Eco 2 · gemelo-b"])
        // El nombre entero del catálogo, con su proveedor, queda en la ayuda.
        #expect(specs.first { $0.id == "uno" }?.nombreCompleto == "org-a/Faro-3")
    }

    @Test func nivelesRealesDelMenu() {
        let inkling: [String: ValorPlantillaBarra] = [
            "off": .texto("none"), "minimal": .texto("minimal"), "low": .texto("low"),
            "medium": .texto("medium"), "high": .texto("high"), "xhigh": .texto("xhigh"),
        ]
        let niveles = MotoresBarra.niveles(inkling)
        #expect(niveles.map(\.clave) == ["off", "minimal", "low", "medium", "high", "xhigh"])
        #expect(niveles.first?.etiqueta == "Esfuerzo 0 (piensa lo mínimo)")

        let hy4: [String: ValorPlantillaBarra] = [
            "off": .texto("no_think"), "minimal": .texto("no_think"),
            "low": .texto("low"), "high": .texto("high"), "xhigh": .texto("high"),
        ]
        let nivelesHy4 = MotoresBarra.niveles(hy4)
        #expect(nivelesHy4.map(\.clave) == ["off", "low", "high"])
        #expect(nivelesHy4.map(\.etiqueta) == ["Sin razonar", "Bajo", "Alto"])

        let booleano: [String: ValorPlantillaBarra] = ["low": .booleano(true)]
        #expect(MotoresBarra.niveles(booleano).first?.etiqueta == "Activado")
    }
}
