//
//  AvisoObsoletoEstadoTests.swift — banner de obsoleto de los estados forzados
//
//  El banner va sin contenedor propio y «Actualizar» publica la sección a la que
//  pertenece, por el mismo camino que el reintento de la vista de estado.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Banner de obsoleto de los estados forzados", .estadoDePruebaPropio)
struct AvisoObsoletoEstadoTests {
    @Test("Actualizar publica la sección del estado")
    func actualizarPublicaLaSeccion() async {
        var recibida: String?
        let observador = NotificationCenter.default.addObserver(
            forName: .bridaActualizar, object: nil, queue: nil
        ) { nota in recibida = nota.object as? String }
        defer { NotificationCenter.default.removeObserver(observador) }

        VistaEstado.actualizar(seccionId: "galeria")
        #expect(recibida == "galeria")
    }
}
