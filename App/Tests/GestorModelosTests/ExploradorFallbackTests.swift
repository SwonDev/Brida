//
//  ExploradorFallbackTests.swift — Civitai exige cursor firmado con texto
//
//  El backend rechaza `query` sin cursor. La app lo intenta, comunica el
//  alcance y muestra la página leída filtrada localmente, sin inventar cursor.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private struct EjecutorCursor: EjecutorBackend, Sendable {
    let respuesta: Data

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard orden == .explorar else { throw DobleAlmacenError.sinRespuesta(orden) }
        let objeto = try #require(try JSONSerialization.jsonObject(with: jsonStdin ?? Data()) as? [String: Any])
        if objeto["consulta"] as? String == "flux" {
            throw ErrorCatalogo.fallo(codigo: "entrada", mensaje: "búsqueda Civitai exige cursor")
        }
        return RespuestaRunner(orden: .explorar, codigoSalida: 0, datos: respuesta)
    }
}

/// Página 1 = fixture (cursor firmado); página 2 mezcla coincidencias y ajenos.
private struct EjecutorDosPaginas: EjecutorBackend, Sendable {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard orden == .explorar else { throw DobleAlmacenError.sinRespuesta(orden) }
        let peticion = try #require(try JSONSerialization.jsonObject(with: jsonStdin ?? Data()) as? [String: Any])
        if peticion["consulta"] as? String == "flux" {
            throw ErrorCatalogo.fallo(codigo: "entrada", mensaje: "búsqueda Civitai exige cursor")
        }
        var cuerpo = try Fixture.objeto("civitai_buscar_exito")
        guard let cursor = peticion["cursor"] as? String, !cursor.isEmpty else {
            return RespuestaRunner(orden: .explorar, codigoSalida: 0, datos: try Fixture.datos(cuerpo))
        }
        #expect(cursor == "mc1:Mg.e2ce67692f23b548")
        var plantilla = try #require((cuerpo["items"] as? [[String: Any]])?.first)
        func item(_ id: String, _ nombre: String, _ tags: [String]) -> [String: Any] {
            plantilla["id"] = id
            plantilla["nombre"] = nombre
            plantilla["tags"] = tags
            return plantilla
        }
        cuerpo["items"] = [
            item("p2-flux", "Flux página dos", ["flux.1"]),
            item("p2-ajeno", "Paisaje acuarela", ["lora"]),
        ]
        cuerpo["siguiente_cursor"] = NSNull()
        return RespuestaRunner(orden: .explorar, codigoSalida: 0, datos: try Fixture.datos(cuerpo))
    }
}

@Suite("Civitai sin cursor firmado", .estadoDePruebaPropio)
struct ExploradorFallbackTests {
    @Test("Texto sin cursor: nota de alcance y filtro local sin cursor inventado")
    @MainActor
    func textoSinCursor() async throws {
        let datos = try Fixture.datos("civitai_buscar_exito")
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: EjecutorCursor(respuesta: datos)))
        await almacen.buscar(proveedor: .civitai, consulta: "flux", filtros: FiltrosExplorador())
        #expect(almacen.civitai.notaBusqueda?.contains("filtrados por «flux»") == true)
        #expect(almacen.civitai.notaBusqueda?.localizedCaseInsensitiveContains("cursor") == false)
        #expect(almacen.civitai.fase == .listo)
        #expect(almacen.civitai.items.count == 2)
        #expect(almacen.civitai.items.allSatisfy {
            $0.nombre?.lowercased().contains("flux") == true || $0.tags.contains { $0.lowercased().contains("flux") }
        })
        // El cursor viene de la respuesta del backend, nunca se inventa.
        #expect(almacen.civitai.cursor == "mc1:Mg.e2ce67692f23b548")
    }

    @Test("Segunda página: el filtro local se reaplica y no entran ajenos")
    @MainActor
    func segundaPaginaFiltrada() async throws {
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: EjecutorDosPaginas()))
        await almacen.buscar(proveedor: .civitai, consulta: "flux", filtros: FiltrosExplorador())
        #expect(almacen.civitai.items.count == 2)
        await almacen.cargarMas(proveedor: .civitai)
        let ids = almacen.civitai.items.map(\.id)
        #expect(ids.contains("p2-flux"))
        #expect(!ids.contains("p2-ajeno"))
        #expect(almacen.civitai.items.count == 3)
        #expect(almacen.civitai.cursor == nil)
        #expect(almacen.civitai.fase == .listo)
    }

    @Test("Una búsqueda nueva descarta el filtro local anterior")
    @MainActor
    func filtroLocalSeReinicia() async throws {
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: EjecutorDosPaginas()))
        await almacen.buscar(proveedor: .civitai, consulta: "flux", filtros: FiltrosExplorador())
        #expect(almacen.civitai.filtroLocal == "flux")
        await almacen.buscar(proveedor: .civitai, consulta: "", filtros: FiltrosExplorador())
        #expect(almacen.civitai.filtroLocal == nil)
        await almacen.cargarMas(proveedor: .civitai)
        #expect(almacen.civitai.items.map(\.id).contains("p2-ajeno"))
    }
}
