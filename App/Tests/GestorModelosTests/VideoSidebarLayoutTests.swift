import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Ancho del lienzo vacío", .estadoDePruebaPropio)
@MainActor
struct VideoSidebarLayoutTests {
    @Test("El lienzo vacío se adapta al ancho de su columna")
    func vistaPreviaNoDesbordaColumnaEstrecha() throws {
        for ancho in [320.0, 420.0, 560.0, 720.0] as [CGFloat] {
            let medida = try MedidorBrida.medir(
                LienzoEstudio {
                    VacioLienzoEstudio(icono: .generarVideo, texto: TextosZona02c.t("estudio.video-vacio"), ejemplos: EjemplosEstudio.video)
                }, ancho: ancho, interior: true
            )

            #expect(medida.width <= ancho + 0.5,
                    "el lienzo mide \(medida.width) pt en una columna de \(ancho) pt")
        }
    }
}
