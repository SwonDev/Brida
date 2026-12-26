//
//  DescargasObservacionTests.swift — progreso solo con trabajo activo
//
//  El observador se detiene al ocultar la ventana; sin trabajo activo no hay
//  sondeo. La velocidad se calcula solo con dos lecturas reales de bytes.
//

import Foundation
import GestorModelosCore
import GestorModelos
import Synchronization
import Testing

@Suite("Observación acotada", .serialized, .estadoDePruebaPropio)
struct DescargasObservacionTests {
    nonisolated private static func respuestaBase(_ orden: OrdenBackend) -> Result<RespuestaRunner, RunnerError> {
        respuestaFixture(orden, "ejecucion_exito")
    }

    @Test("Sin trabajo activo no hay observador y la ventana inactiva lo detiene")
    func sinSondeoEnReposo() async throws {
        let registro = RegistroDescargas()
        let store = AlmacenDescargas(cliente: BackendCliente(
            ejecutor: EjecutorDescargas(registro: registro, responder: { Self.respuestaBase($0) })))
        #expect(store.hayTrabajosActivos == false)
        #expect(store.observador == nil)

        store.ejecucion = try Fixture.decodificar(RespuestaEjecucion.self, "ejecucion_exito")
        #expect(store.hayTrabajosActivos == true)
        store.alMostrarVista(escenaActiva: true)
        #expect(store.observador != nil)
        store.alCambiarEscena(false)
        #expect(store.observador == nil)

        var terminal = try Fixture.objeto("ejecucion_exito")
        terminal["estado"] = "completado"
        store.ejecucion = try JSONDecoder().decode(
            RespuestaEjecucion.self, from: Fixture.datos(terminal))
        #expect(store.hayTrabajosActivos == false)
    }

    @Test("Velocidad surge de dos lecturas de bytes; sin previa es sin dato")
    func velocidadDerivada() async throws {
        let registro = RegistroDescargas()
        let vuelta = Mutex(0)
        let store = AlmacenDescargas(cliente: BackendCliente(
            ejecutor: EjecutorDescargas(registro: registro, responder: { orden in
                guard orden == .descargas,
                      var objeto = try? Fixture.objeto("descargas_exito") else {
                    return Self.respuestaBase(orden)
                }
                let n = vuelta.withLock { valor -> Int in
                    valor += 1
                    return valor
                }
                objeto["bytes_hechos"] = n * 1_048_576
                guard let datos = try? JSONSerialization.data(withJSONObject: [objeto]) else {
                    return Self.respuestaBase(orden)
                }
                return .success(RespuestaRunner(
                    orden: orden, codigoSalida: 0, datos: datos))
            })))

        await store.cargarCola()
        #expect(store.velocidades["desc-91"] == nil)
        await store.cargarCola()
        if let velocidad = store.velocidades["desc-91"] {
            #expect(velocidad > 0)
        } else {
            Issue.record("No se calculó la velocidad tras dos lecturas")
        }
    }

    @Test("Al aparecer con la ventana activa se arranca la observación y se reactiva al volver")
    func apareceConVentanaActiva() throws {
        let store = AlmacenDescargas(cliente: BackendCliente(
            ejecutor: EjecutorDescargas(registro: RegistroDescargas(), responder: { Self.respuestaBase($0) })))
        store.ejecucion = try Fixture.decodificar(RespuestaEjecucion.self, "ejecucion_exito")
        // Entrada inicial (`onAppear`): la ventana ya estaba activa.
        store.alMostrarVista(escenaActiva: true)
        #expect(store.observador != nil)
        // Salir de la sección (`onDisappear`) y volver con la ventana activa.
        store.alOcultarVista()
        #expect(store.observador == nil)
        store.alMostrarVista(escenaActiva: true)
        #expect(store.observador != nil)
        // Ventana oculta con la sección visible: también se detiene.
        store.alCambiarEscena(false)
        #expect(store.observador == nil)
        store.alOcultarVista()
    }

    @Test("El observador no termina por tiempo mientras el estado no sea final")
    func observadorSinTope() async throws {
        let registro = RegistroDescargas()
        let store = AlmacenDescargas(cliente: BackendCliente(
            ejecutor: EjecutorDescargas(registro: registro, responder: { Self.respuestaBase($0) })))
        store.intervaloObservacion = .milliseconds(1)
        store.ejecucion = try Fixture.decodificar(RespuestaEjecucion.self, "ejecucion_exito")
        store.alMostrarVista(escenaActiva: true)
        // Más de las 150 lecturas que antes agotaban el observador.
        for _ in 0..<2000 {
            if await registro.instantanea().filter({ $0 == .trabajoEstado("desc-91") }).count > 160 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let lecturas = await registro.instantanea().filter { $0 == .trabajoEstado("desc-91") }.count
        #expect(lecturas > 160)
        #expect(store.observador != nil)
        #expect(store.observador?.isCancelled == false)
        store.alCambiarEscena(false)
        #expect(store.observador == nil)
    }
}
