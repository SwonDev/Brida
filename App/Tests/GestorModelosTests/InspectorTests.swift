import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Inspector adaptable", .serialized, .estadoDePruebaPropio)
@MainActor
struct InspectorTests {
    private func fuente(_ nombre: String, subcarpeta: String = "") throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(subcarpeta).appendingPathComponent(nombre),
                          encoding: .utf8)
    }

    @Test("El inspector solo se muestra cuando hay una selección y está abierto")
    func requiereSeleccion() {
        #expect(!InspectorAdaptativo<EmptyView>.debeMostrar(abierto: false, seleccionado: "repo/modelo"))
        #expect(!InspectorAdaptativo<EmptyView>.debeMostrar(abierto: true, seleccionado: nil))
        #expect(InspectorAdaptativo<EmptyView>.debeMostrar(abierto: true, seleccionado: "repo/modelo"))
    }

    @Test("Una respuesta vieja de ficha no sustituye la selección más reciente")
    func respuestaFichaViejaNoPisaSeleccion() async throws {
        let items = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_exito").items
        let primero = try #require(items.first)
        let segundo = try #require(items.last)
        let compuerta = Compuerta()
        let cliente = ClienteCatalogo(ejecutor: EjecutorGuionado { orden, _, numero in
            if orden == .explorar, numero == 1 { await compuerta.aparcar() }
            return try respuestaFixture(orden, "hf_buscar_exito").get()
        })
        let almacen = AlmacenExplorador(cliente: cliente)

        let solicitudVieja = Task { await almacen.abrirFicha(proveedor: .hf, item: primero) }
        await compuerta.esperarLlegadas(1)
        await almacen.abrirFicha(proveedor: .hf, item: segundo)
        await compuerta.abrir()
        await solicitudVieja.value

        #expect(almacen.ficha.item?.id == segundo.id)
    }

    @Test("Explorador y Descargas comparten el inspector adaptable y conservan su detalle al cerrar")
    func explorerYDescargasUsanInspector() throws {
        let explorador = try fuente("VistaExplorador.swift")
        let descargas = try fuente("VistaDescargas.swift")
        let inspector = try fuente("Visual/InspectorAdaptativo.swift")

        // La ficha de HF es una superposición en el borde; Descargas conserva su inspector.
        #expect(explorador.contains(".overlay(alignment: .trailing)"))
        #expect(!explorador.contains(".fichaCivitai("))
        #expect(explorador.contains("posicionExterna: $posicionFichaHF"))
        #expect(explorador.contains("posicionExterna: $posicionFichaCivitai"))
        #expect(explorador.contains("focoResultado = idSeleccionado"))
        #expect(descargas.contains(".inspectorAdaptativo("))
        #expect(!descargas.contains("detalleTrabajo"))
        #expect(descargas.contains("focoTrabajo = id"))
        #expect(inspector.contains("reducirMovimientoBrida"))
        #expect(inspector.contains("onExitCommand"))
    }
}
