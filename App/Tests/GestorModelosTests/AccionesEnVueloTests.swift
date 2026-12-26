import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// El freno común al segundo clic, y las órdenes de Descargas que lo usan.
@Suite("Acciones en vuelo", .serialized, .estadoDePruebaPropio)
@MainActor
struct AccionesEnVueloTests {
    @Test("La misma acción no empieza dos veces, otra distinta sí, y al acabar se puede repetir")
    func unaVez() async {
        let acciones = AccionesEnVuelo()
        let puerta = SeñalPrueba()
        var hechas: [String] = []
        let primera = Task {
            await acciones.unaVez("a") {
                hechas.append("a")
                _ = await puerta.esperar(techo: 60)
            }
        }
        while !acciones.enVuelo("a") { await Task.yield() }
        await acciones.unaVez("a") { hechas.append("repetida") }
        await acciones.unaVez("b") { hechas.append("b") }
        #expect(hechas == ["a", "b"])
        puerta.marcar()
        await primera.value
        #expect(!acciones.enVuelo("a"))
        await acciones.unaVez("a") { hechas.append("a otra vez") }
        #expect(hechas == ["a", "b", "a otra vez"])
    }

    private func descarga(_ estado: String) throws -> Descarga {
        try JSONDecoder().decode(Descarga.self, from: Data("""
        {"id": "d1", "entrada": "hf:org/modelo", "estado": "\(estado)", "archivos": []}
        """.utf8))
    }

    @Test("Reintentar dos veces una descarga pide un solo plan")
    func reintentarNoSeDuplica() async throws {
        let plan = try Fixture.datos("plan_exito")
        let ejecutor = EjecutorRetenido(respuesta: { _ in plan })
        let almacen = AlmacenDescargas(cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorFalsoBrida())
        let fila = try descarga("error")
        let primera = Task { await almacen.reintentar(fila) }
        await ejecutor.esperarRetenida()
        #expect(almacen.ocupada(fila.id))
        await almacen.reintentar(fila)
        #expect(ejecutor.todas().count == 1)
        ejecutor.liberarRetenida()
        await primera.value
        #expect(!almacen.ocupada(fila.id))
        #expect(almacen.planes.count == 1)
    }

    @Test("Cancelar una descarga llega aunque la pausa siga en marcha")
    func cancelarNoSePierde() async throws {
        let ejecutor = EjecutorRetenido(respuesta: { _ in Data(#"{"estado":"ok"}"#.utf8) })
        let almacen = AlmacenDescargas(cliente: BackendCliente(ejecutor: ejecutor), firmador: FirmadorFalsoBrida())
        let fila = try descarga("descargando")
        let pausa = Task { await almacen.pausarOReanudar(fila) }
        await ejecutor.esperarRetenida()
        await almacen.cancelarEnCola(fila)
        #expect(ejecutor.todas().contains(.descargaCancelar("d1")))
        ejecutor.liberarRetenida()
        await pausa.value
    }

    @Test("Cerrar el plan mientras se prepara no lo reabre, y el de otro modelo no sale bajo su nombre")
    func planCerradoNoVuelve() async throws {
        let plan = try Fixture.datos("plan_exito")
        let ejecutor = EjecutorRetenido(respuesta: { _ in plan })
        let almacen = AlmacenRecomendados(ejecutor: ejecutor)
        let primero = Task { await almacen.abrirPlan(.hf(repo: "org/uno", revision: nil, archivo: nil), titulo: "uno", modalidadClave: nil) }
        await ejecutor.esperarRetenida()
        almacen.cerrarPlan()
        ejecutor.liberarRetenida()
        await primero.value
        #expect(almacen.planEstado == .inactivo)
        #expect(almacen.plan == nil)
        await almacen.abrirPlan(.hf(repo: "org/dos", revision: nil, archivo: nil), titulo: "dos", modalidadClave: nil)
        #expect(almacen.planEstado == .listo)
        #expect(almacen.planTitulo == "dos")
    }
}
