// portabilidad: fixture sintético — generación inventada para montar la receta sin backend
import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Accesibilidad · receta de la Galería", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AccesibilidadRecetaGaleriaTests {
    @Test("Los detalles técnicos de la receta se despliegan con su propio botón")
    func detallesTecnicosPropios() async throws {
        let elemento = ElementoGaleria(jobId: "sintetico", tipo: "imagen",
                                       motorId: "mlx", motorVersion: "1.0", estado: "completada")
        let vista = GaleriaDetalle.RecetaDetalle(elemento: elemento, textos: nil,
                                                 cargandoTextos: false, errorTextos: nil)
        let arbol = ArbolAccesible(vista, ancho: 640, alto: 480)
        defer { arbol.cerrar() }
        let etiqueta = TextosZona02b.texto("zona02b.galeriagaleriadetalleswift.041")
        let boton = try await arbol.nodo(etiqueta)
        #expect(ArbolAccesible.valor(boton) == TextosZona02d.t("filtros.cerrado"))
    }
}
