//
//  ExploradorConsultaTests.swift — la lista verifica cada resultado contra la consulta
//
//  El proveedor ordena por tendencia y su búsqueda por texto es difusa: la app
//  no presenta como respuesta lo que no contiene la consulta y dice cuántos
//  resultados descartó. Sin red: el backend es un doble con una página fija.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Páginas fabricadas sobre la plantilla real de `explorar`: solo cambia id,
/// nombre y etiquetas. La segunda página solo se entrega si la petición trae
/// cursor.
private struct EjecutorPagina: EjecutorBackend, Sendable {
    typealias Fila = (id: String, nombre: String, tags: [String])
    let primera: [Fila]
    let segunda: [Fila]
    let cursor: String?

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard orden == .explorar else { throw DobleAlmacenError.sinRespuesta(orden) }
        let peticion = try #require(try JSONSerialization.jsonObject(
            with: jsonStdin ?? Data()) as? [String: Any])
        let conCursor = !((peticion["cursor"] as? String) ?? "").isEmpty
        var cuerpo = try Fixture.objeto("hf_buscar_exito")
        let plantilla = try #require((cuerpo["items"] as? [[String: Any]])?.first)
        let filas = conCursor ? segunda : primera
        cuerpo["items"] = filas.map { fila -> [String: Any] in
            var item = plantilla
            item["id"] = fila.id
            item["nombre"] = fila.nombre
            item["tags"] = fila.tags
            return item
        }
        cuerpo["siguiente_cursor"] = conCursor ? NSNull() : (cursor.map { $0 as Any } ?? NSNull())
        return RespuestaRunner(orden: .explorar, codigoSalida: 0, datos: try Fixture.datos(cuerpo))
    }
}

@Suite("La consulta se verifica en la lista", .estadoDePruebaPropio)
@MainActor
struct ExploradorConsultaTests {
    private func almacen(_ filas: [EjecutorPagina.Fila],
                         segunda: [EjecutorPagina.Fila] = [],
                         cursor: String? = nil) -> AlmacenExplorador {
        AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: EjecutorPagina(
            primera: filas, segunda: segunda, cursor: cursor)))
    }

    @Test("Un repo id deja solo ese repo y explica los descartes")
    func repoIdExacto() async {
        let almacen = almacen([
            ("Qwen/Qwen3.5-0.8B", "Qwen3.5-0.8B", ["qwen3_5"]),
            ("Qwen/Qwen3.5-0.8B-Base", "Qwen3.5-0.8B-Base", ["qwen3_5"]),
            ("thinkingmachines/Inkling-2-Mini", "Inkling-2-Mini", ["multimodal"]),
        ])
        await almacen.buscar(proveedor: .hf, consulta: "Qwen/Qwen3.5-0.8B", filtros: FiltrosExplorador())
        #expect(almacen.hf.fase == .listo)
        #expect(almacen.hf.items.map(\.id) == ["Qwen/Qwen3.5-0.8B"])
        #expect(almacen.hf.descartados == 2)
        #expect(almacen.hf.notaBusqueda?.contains("Se descartaron 2 resultados") == true)
        #expect(almacen.hf.notaBusqueda?.contains("«Qwen/Qwen3.5-0.8B»") == true)
    }

    @Test("Sin coincidencias el estado es vacío y cuenta lo recibido")
    func sinCoincidencias() async {
        let almacen = almacen([
            ("org/uno", "Realistic Vision", ["sd 1.5"]),
            ("org/dos", "DreamShaper", ["sd 1.5"]),
        ])
        await almacen.buscar(proveedor: .civitai, consulta: "Qwen", filtros: FiltrosExplorador())
        #expect(almacen.civitai.fase == .vacio)
        #expect(almacen.civitai.items.isEmpty)
        #expect(almacen.civitai.descartados == 2)
    }

    @Test("El texto conserva solo los resultados que lo contienen, también en Civitai")
    func textoFiltrado() async {
        let almacen = almacen([
            ("1", "Qwen-Image", ["base model", "qwen"]),
            ("2", "DreamShaper", ["sd 1.5"]),
            ("3", "Mysterious", ["qwen"]),
        ])
        await almacen.buscar(proveedor: .civitai, consulta: "Qwen", filtros: FiltrosExplorador())
        #expect(almacen.civitai.items.map(\.id) == ["1", "3"])
        #expect(almacen.civitai.descartados == 1)
        #expect(almacen.civitai.fase == .listo)
    }

    @Test("Sin consulta se muestra el catálogo sin notas ni descartes")
    func sinConsulta() async {
        let almacen = almacen([
            ("org/uno", "Realistic Vision", ["sd 1.5"]),
            ("org/dos", "DreamShaper", ["sd 1.5"]),
        ])
        await almacen.buscar(proveedor: .civitai, consulta: "", filtros: FiltrosExplorador())
        #expect(almacen.civitai.items.count == 2)
        #expect(almacen.civitai.descartados == 0)
        #expect(almacen.civitai.notaBusqueda == nil)
    }

    @Test("La página siguiente vuelve a verificar y conserva el recuento")
    func paginaSiguiente() async {
        let almacen = almacen([
            ("1", "Qwen-Image", ["qwen"]),
            ("2", "DreamShaper", ["sd 1.5"]),
        ], segunda: [
            ("3", "Paisaje acuarela", ["lora"]),
            ("4", "Qwen Image Edit", ["qwen"]),
        ], cursor: "mc1:Mg.e2ce67692f23b548")
        await almacen.buscar(proveedor: .civitai, consulta: "Qwen", filtros: FiltrosExplorador())
        #expect(almacen.civitai.descartados == 1)
        await almacen.cargarMas(proveedor: .civitai)
        #expect(almacen.civitai.descartados == 2)
        #expect(almacen.civitai.items.map(\.id) == ["1", "4"])
    }
}
