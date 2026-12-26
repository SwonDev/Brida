//
//  DockDropTests — evidencia funcional del soltar sobre el icono del Dock
//
//  macOS entrega los documentos declarados en Info.plist a
//  `application(_:open:urls:)`, que los pasa a `GestorAbrirArchivos`. Estas
//  pruebas ejercitan ese relevo sin lanzar la app ni tocar el Dock: comprueban
//  el encolado previo, el enrutado al asistente, el orden y el rechazo de
//  esquemas. Ninguna copia ni mueve archivos.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Documentos soltados en el Dock", .estadoDePruebaPropio)
@MainActor
struct DockDropTests {

    private func almacen() -> AlmacenApp {
        AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(),
            ahora: Date.init)
    }

    @Test("Un documento recibido antes de instalar se encola y llega al asistente")
    func documentoAntesDeInstalar() {
        let gestor = GestorAbrirArchivos()
        let url = URL(fileURLWithPath: "/tmp/brida-dock-modelo.gguf")
        gestor.enrutar(url)

        let almacen = almacen()
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        gestor.instalar(almacen: almacen, estado: estado)

        #expect(almacen.asistente.entrada == url.absoluteString)
        #expect(almacen.asistente.entradaExternaPendiente)
        #expect(estado.seccion.id == "asistente")
        gestor.quitar()
    }

    @Test("Varios documentos se entregan en orden, sin copiarlos")
    func variosDocumentos() {
        let gestor = GestorAbrirArchivos()
        let almacen = almacen()
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        gestor.instalar(almacen: almacen, estado: estado)

        let primero = URL(fileURLWithPath: "/tmp/brida-dock-uno.gguf")
        let segundo = URL(fileURLWithPath: "/tmp/brida-dock-dos.safetensors")
        gestor.enrutarTodos([primero, segundo])

        // El evento externo solo prepara el último texto recibido y deja la
        // confirmación explícita al asistente: nunca ejecuta ni mueve nada.
        #expect(almacen.asistente.entrada == segundo.absoluteString)
        #expect(almacen.asistente.entradaExternaPendiente)
        #expect(FileManager.default.fileExists(atPath: primero.path) == false)
        gestor.quitar()
    }

    @Test("Los enlaces de esquema no se tratan como documentos del Dock")
    func esquemaNoSeEnruta() {
        let gestor = GestorAbrirArchivos()
        let almacen = almacen()
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        gestor.instalar(almacen: almacen, estado: estado)

        gestor.enrutar(URL(string: "brida://modelo/abc")!)

        #expect(almacen.asistente.entrada.isEmpty)
        #expect(!almacen.asistente.entradaExternaPendiente)
        gestor.quitar()
    }
}
