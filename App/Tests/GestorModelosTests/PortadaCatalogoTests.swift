//
//  PortadaCatalogoTests.swift — Hugging Face y Civitai abren con lo último que se vio, no con una espera
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Portada guardada de los catálogos", .estadoCompartidoEnSerie)
@MainActor
struct PortadaCatalogoTests {
    private static func ficha(_ id: String, adultos: Bool = false) throws -> ItemCatalogo {
        let sobre = try Fixture.objeto("civitai_buscar")
        var item = try #require((sobre["items"] as? [[String: Any]])?.first)
        item["id"] = id
        item["nsfw"] = adultos
        return try JSONDecoder().decode(ItemCatalogo.self, from: JSONSerialization.data(withJSONObject: item))
    }

    private static func almacen() -> AlmacenInstantaneaSeccion<PortadaCatalogo> {
        AlmacenInstantaneaSeccion(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("portada-\(UUID().uuidString)", isDirectory: true).appendingPathComponent("portada-v1.json"))
    }

    @Test("De una ficha apta no se guarda ninguna muestra para adultos")
    func sinMuestrasDeAdultos() throws {
        let sobre = try Fixture.objeto("civitai_buscar")
        var item = try #require((sobre["items"] as? [[String: Any]])?.first)
        let adulta: [String: Any] = ["miniatura": "https://image.civitai.com/x/adulta/width=450/1.jpeg", "nsfw_level": 16, "tipo": "imagen"]
        let apta: [String: Any] = ["miniatura": "https://image.civitai.com/x/apta/width=450/2.jpeg", "nsfw_level": 1, "tipo": "imagen"]
        item["nsfw"] = false
        item["imagen_previa"] = adulta["miniatura"]
        item["galeria"] = [adulta, apta]
        item["versiones"] = [["id": "1", "nombre": "v1", "palabras_entrenadas": [String](), "archivos": [[String: Any]](), "galeria": [adulta]]]
        let ficha = try JSONDecoder().decode(ItemCatalogo.self, from: JSONSerialization.data(withJSONObject: item))
        #expect(ficha.imagenPrevia?.contains("adulta") == true && ficha.versionesCivitai.first?.galeria.count == 1, "la muestra de la prueba llega")
        let guardado = String(decoding: try JSONEncoder().encode(PortadaCatalogo([ficha], filtros: FiltrosExplorador())), as: UTF8.self)
        #expect(guardado.contains("apta"))
        #expect(!guardado.contains("adulta"))
    }

    @Test("Se pinta con los mismos filtros con que se leyó, también con contenido para adultos activado")
    func conSusFiltros() async throws {
        let guardada = Self.almacen()
        defer { try? FileManager.default.removeItem(at: guardada.url.deletingLastPathComponent()) }
        var filtros = FiltrosExplorador()
        filtros.contenidoAdultos = true
        filtros.tipoCivitai = "LORA"
        let portada = try PortadaCatalogo([Self.ficha("1"), Self.ficha("2", adultos: true)], filtros: filtros)
        #expect(portada.items.map(\.id) == ["1"], "lo marcado para adultos no se guarda")
        try await guardada.escribir(portada, ahora: Date(), generacion: 1)

        let otros = AlmacenExplorador()
        await otros.pintarPortada(.civitai, filtros: FiltrosExplorador(), desde: guardada)
        #expect(otros.estado(.civitai).fase == .inicial, "con otros filtros no es lo que toca")

        let explorador = AlmacenExplorador()
        await explorador.pintarPortada(.civitai, filtros: filtros, desde: guardada)
        #expect(explorador.estado(.civitai).fase == .listo)
        #expect(explorador.estado(.civitai).items.map(\.id) == ["1"])
        #expect(explorador.estado(.civitai).filtros == filtros)
    }
}
