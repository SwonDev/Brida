// portabilidad: fixture sintético — aviso de transferencia inventado para montar la vista sin backend
import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Accesibilidad · aviso de transferencia", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AccesibilidadDescargasAvisoTests {
    @Test("El aviso de descarga conserva Cerrar como botón propio y anuncia el aviso")
    func cerrarEsBotonPropio() async throws {
        let descargas = AlmacenDescargas(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        let aviso = "No se pudo guardar el archivo descargado."
        descargas.avisoTransferencia = aviso
        let vista = VistaDescargas()
            .environment(descargas)
            .environment(SuperposicionesBrida())
            .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo()))
        let arbol = ArbolAccesible(vista, ancho: 1000, alto: 480)
        defer { arbol.cerrar() }
        let cerrar = try await arbol.nodo(TextosZona02c.t("comun.cerrar"))
        #expect(arbol.textos.contains(TextosZona02c.t("descargas.aviso-accesible", aviso)))
        ArbolAccesible.pulsar(cerrar)
        #expect(descargas.avisoTransferencia == nil)
    }
}
