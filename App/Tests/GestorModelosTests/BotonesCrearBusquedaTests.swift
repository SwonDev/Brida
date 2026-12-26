// portabilidad: fixture sintético — búsqueda de artefactos con respuestas y rutas inventadas para probar el doble clic
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private actor EjecutorArtefactosConPuerta: EjecutorBackend {
    private var continuaciones: [CheckedContinuation<Void, Never>] = []
    private var totalConsultas = 0

    var consultas: Int { totalConsultas }

    /// Responde primero a la última consulta y después a las anteriores.
    func liberarUltima() {
        continuaciones.popLast()?.resume()
    }

    func liberar() {
        let pendientes = continuaciones
        continuaciones = []
        pendientes.forEach { $0.resume() }
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard orden == .artefactosConsultar else { throw DobleAlmacenError.sinRespuesta(orden) }
        totalConsultas += 1
        // `indexados` numera la respuesta: así se ve cuál se está enseñando.
        let numero = totalConsultas
        await withCheckedContinuation { continuaciones.append($0) }
        let json = #"{"version_contrato":1,"estado":"ok","error":null,"consulta":{"tipo":"texto","valor":"zorro"},"resultados":[],"total":0,"cubierto":{"total":9,"indexados":\#(numero),"con_error":0}}"#
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(json.utf8))
    }
}

@Suite("Botones crear · búsqueda de artefactos", .serialized, .estadoDePruebaPropio)
@MainActor
struct BotonesCrearBusquedaArtefactosTests {
    private func esperar(_ motivo: String, _ condicion: () async -> Bool) async throws {
        guard await esperarConPlazo(condicion) else {
            Issue.record("No llega: \(motivo)")
            throw CancellationError()
        }
    }

    @Test("Dos búsquedas seguidas consultan al backend una sola vez")
    func dobleBusquedaSoloConsultaUnaVez() async throws {
        let ejecutor = EjecutorArtefactosConPuerta()
        let almacen = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.consulta = "zorro"

        let primero = Task { await almacen.buscar() }
        try await esperar("la primera consulta") { await ejecutor.consultas == 1 }
        #expect(almacen.fase == .buscando)
        let segundo = Task { await almacen.buscar() }
        try await Task.sleep(for: .milliseconds(80))
        #expect(await ejecutor.consultas == 1)

        await ejecutor.liberar()
        await primero.value
        await segundo.value
        #expect(await ejecutor.consultas == 1)
        #expect(almacen.fase == .listo)
    }

    @Test("Buscar otra cosa mientras se busca vale: se enseña la última, aunque la primera conteste después")
    func ganaLaUltimaConsulta() async throws {
        let ejecutor = EjecutorArtefactosConPuerta()
        let almacen = AlmacenArtefactosBusqueda(cliente: BackendCliente(ejecutor: ejecutor))
        almacen.consulta = "zorro"
        let primera = Task { await almacen.buscar() }
        try await esperar("la primera consulta") { await ejecutor.consultas == 1 }
        almacen.consulta = "faro"
        let segunda = Task { await almacen.buscar() }
        try await esperar("la segunda consulta") { await ejecutor.consultas == 2 }

        await ejecutor.liberarUltima()
        await segunda.value
        #expect(almacen.fase == .listo)
        #expect(almacen.cubierto?.indexados == 2)
        await ejecutor.liberar()
        await primera.value
        #expect(almacen.cubierto?.indexados == 2)
    }
}
