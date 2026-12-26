//
//  EstadoCompartidoEnVistasTests.swift — lo que leen el cuerpo y la tarea de una vista bajo el cerrojo
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Observable
@MainActor
final class SondaEstadoVista {
    var vistoBody = ""
    var vistoTarea = ""
}

private struct VistaSondaEstado: View {
    let sonda: SondaEstadoVista

    var body: some View {
        let cuerpo = IdiomaApp.localeActiva.identifier
        Text("body-\(cuerpo)")
            .task {
                sonda.vistoBody = cuerpo
                sonda.vistoTarea = "task-\(IdiomaApp.localeActiva.identifier)-\(PreferenciasCivitai.compartidas.contenidoAdultos)"
            }
    }
}

@Suite("La vista ve el estado compartido puesto en serie", .estadoCompartidoEnSerie)
@MainActor
struct EstadoCompartidoEnVistasTests {
    @Test("El cuerpo y la tarea de la vista leen el idioma y las preferencias cambiados por la prueba")
    func leeElEstadoCompartido() async throws {
        _ = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "en"), activar: true)
        PreferenciasCivitai.compartidas.contenidoAdultos = true
        let sonda = SondaEstadoVista()
        let escena = EscenaArbol(VistaSondaEstado(sonda: sonda))
        defer { escena.cerrar() }
        let leido = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(120)) {
            escena.host.layoutSubtreeIfNeeded()
            return sonda.vistoBody == "en" && sonda.vistoTarea == "task-en-true"
        }
        #expect(leido, "cuerpo: \(sonda.vistoBody); tarea: \(sonda.vistoTarea); textos: \(escena.textos)")
    }
}
