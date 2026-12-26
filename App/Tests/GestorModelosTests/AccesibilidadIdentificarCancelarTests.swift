// portabilidad: fixture sintético — trabajo de identificación inventado para montar la vista sin backend
import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Accesibilidad · progreso de identificación", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AccesibilidadIdentificarCancelarTests {
    @Test("Durante la identificación, Cancelar es un botón propio en el árbol AX")
    func cancelarEsBotonPropio() async throws {
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        almacen.identificar.ruta = "/tmp/pieza.gguf"
        almacen.identificar.trabajo = TrabajoIdentificacion(
            jobId: "trabajo-sintetico", tipo: "identificar", estado: .identificando,
            paso: "Calculando la huella del archivo.", hechos: 10, total: 20,
            cancelable: true, error: nil)
        almacen.identificar.fase = .identificando
        let arbol = ArbolAccesible(
            IdentificarModelo()
                .environment(almacen)
                .environment(SuperposicionesBrida()),
            ancho: 720, alto: 300)
        defer { arbol.cerrar() }
        let etiqueta = TextosZona02b.texto("zona02b.identificarmodelovistaswift.009")
        _ = try await arbol.nodo(etiqueta)
        #expect(arbol.textos.contains("IDENTIFICANDO, Calculando la huella del archivo."),
                "Rótulo y paso se leen de una vez; se anuncian: \(arbol.textos)")
    }
}
