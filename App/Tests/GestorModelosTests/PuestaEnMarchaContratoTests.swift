//
//  PuestaEnMarchaContratoTests.swift — las respuestas reales de la puesta en marcha y sus órdenes
//

import Foundation
import GestorModelosCore
import Testing

private actor EjecutorPuestaEnMarcha: EjecutorBackend {
    private(set) var recibidas: [(OrdenBackend, Data?)] = []
    private let fixture: String

    init(_ fixture: String) { self.fixture = fixture }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        recibidas.append((orden, jsonStdin))
        let datos = try Fixture.datos(fixture)
        return RespuestaRunner(orden: orden, codigoSalida: fixture.contains("error") ? 1 : 0, datos: datos)
    }
}

@Suite("Contrato de la puesta en marcha", .estadoDePruebaPropio)
struct PuestaEnMarchaContratoTests {
    @Test("El plan dice qué baja, cuánto ocupa y qué licencias pide")
    func plan() async throws {
        let ejecutor = EjecutorPuestaEnMarcha("puesta-en-marcha-plan-catalogo")
        let plan = try await BackendCliente(ejecutor: ejecutor)
            .planPuestaEnMarcha([.chat, .imagen, .tts, .musica, .tresD])

        #expect(plan.pendiente)
        #expect(plan.capacidades.map(\.id) == [.chat, .imagen, .tts, .musica, .tresD])
        #expect(plan.capacidades.allSatisfy { $0.estado == .porInstalar && $0.modelo != nil })
        #expect(plan.descargaBytes == plan.motores.reduce(0) { $0 + $1.descargaBytes }
            + plan.modelos.reduce(0) { $0 + $1.faltaBytes })
        #expect(plan.licencias.allSatisfy { !$0.aceptada && !$0.condicion.isEmpty && !$0.modelos.isEmpty })
        #expect(plan.licencias.contains { $0.modelos.contains("Krea 2 Turbo") })
        #expect(await ejecutor.recibidas.map(\.0.argumentos)
            == [["autoaprovision", "plan", "--json", "--capacidades", "chat,imagen,tts,musica,3d"]])
    }

    @Test("El estado separa lo que ya funciona de lo que se ha detenido y por qué")
    func estado() async throws {
        let estado = try await BackendCliente(ejecutor: EjecutorPuestaEnMarcha("puesta-en-marcha-estado-pendiente"))
            .estadoPuestaEnMarcha()

        #expect(estado.estado == .pendiente)
        #expect(estado.capacidades.map(\.fase) == [.detenida(motivo: "pausada"), .lista, .detenida(motivo: "memoria")])
        #expect(estado.capacidades.map(\.memoria?.necesitaGiB) == [nil, nil, 12])
        #expect(estado.capacidades.map(\.memoria?.hayGiB) == [nil, nil, 7.5])
        #expect(estado.capacidades.map(\.enPausa.count) == [1, 0, 0])
        #expect(estado.capacidades[1].resultado?.ruta != nil)
        let fraccion = try #require(estado.fraccion)
        #expect(fraccion > 0 && fraccion < 1)

        let vacio = try await BackendCliente(ejecutor: EjecutorPuestaEnMarcha("puesta-en-marcha-estado-sin-plan"))
            .estadoPuestaEnMarcha()
        #expect(vacio.estado == .sinPlan && vacio.fraccion == nil)
    }

    @Test("Un rechazo llega con el mensaje del backend")
    func rechazo() async {
        await #expect(throws: ErrorBackend.self) {
            try await BackendCliente(ejecutor: EjecutorPuestaEnMarcha("puesta-en-marcha-error-huella"))
                .continuarPuestaEnMarcha()
        }
    }

    @Test("Cada orden se reconoce a partir de sus argumentos y ninguna otra forma pasa",
          arguments: [OrdenBackend.puestaEnMarchaPlan(capacidades: [.stt], rechazadas: []),
                      .puestaEnMarchaPlan(capacidades: [.chat, .tresD], rechazadas: ["krea-2-community"]),
                      .puestaEnMarchaPlan(capacidades: [.chat, .imagen], rechazadas: [], ligeras: [.chat]),
                      .puestaEnMarchaPlan(capacidades: [.chat, .imagen], rechazadas: ["krea-2-community"], ligeras: [.chat, .imagen]),
                      .puestaEnMarchaConfirmar, .puestaEnMarchaEstado, .puestaEnMarchaSeguir, .puestaEnMarchaContinuar, .puestaEnMarchaParar])
    func idaYVuelta(_ orden: OrdenBackend) {
        #expect(OrdenBackend(argv: orden.argumentos) == orden)
        #expect(OrdenBackend(argv: orden.argumentos + ["--forzar"]) == nil)
        #expect(OrdenBackend(argv: ["autoaprovision", "plan", "--json", "--capacidades", "chat,inventada"]) == nil)
        #expect(OrdenBackend(argv: ["autoaprovision", "plan", "--json", "--capacidades", "chat,"]) == nil)
        for cola in [["--ligeras"], ["--ligeras", "inventada"], ["--ligeras", "chat", "--rechazadas", "x"], ["--rechazadas"]] {
            #expect(OrdenBackend(argv: ["autoaprovision", "plan", "--json", "--capacidades", "chat"] + cola) == nil)
        }
    }

    @Test("En modo seguro se puede mirar, pero no instalar")
    func modoSeguro() {
        #expect(ModoSeguro.bloqueaOrden(.puestaEnMarchaConfirmar) && ModoSeguro.bloqueaOrden(.puestaEnMarchaContinuar))
        #expect(ModoSeguro.bloqueaOrden(.puestaEnMarchaSeguir))
        #expect(!ModoSeguro.bloqueaOrden(.puestaEnMarchaEstado) && !ModoSeguro.bloqueaOrden(.puestaEnMarchaParar))
    }
}
