// portabilidad: fixture sintético — modelo inventado para provocar un resultado de gestión sin backend
import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Accesibilidad · resultado de gestión", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AccesibilidadGestionDescartarTests {
    @Test("Descartar el resultado es un botón propio que lo retira")
    func descartarEsBotonPropio() async throws {
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        await gestion.mostrarEnFinder(id: "modelo-sintetico", nombre: "Modelo sintético")
        let resultado = try #require(gestion.resultado)
        let etiqueta = TextosZona02b.texto("zona02b.gestionmodelovistasswift.054",
                                           [String(describing: resultado.titulo)])
        let arbol = ArbolAccesible(EstadoGestionVista(gestion: gestion), ancho: 640, alto: 160)
        defer { arbol.cerrar() }
        let boton = try await arbol.nodo(etiqueta)
        #expect(arbol.textos.contains("Error, \(resultado.titulo), \(resultado.detalle)"),
                "El resultado se lee entero antes del botón; se anuncian: \(arbol.textos)")
        ArbolAccesible.pulsar(boton)
        #expect(gestion.resultado == nil)
    }
}
