//
//  LecturasEnVueloTests.swift — cuándo dos consultas iguales son una, y cuándo no pueden serlo
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("Consultas iguales a la vez", .estadoDePruebaPropio)
struct LecturasEnVueloTests {
    /// Cuenta procesos y no contesta hasta que se le deja.
    private actor Servicio: EjecutorBackend {
        private(set) var lanzadas: [OrdenBackend] = []
        private(set) var cortadas = 0
        private var esperas: [CheckedContinuation<Void, Never>] = []
        private var abierto = false

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            lanzadas.append(orden)
            if !abierto { await withCheckedContinuation { esperas.append($0) } }
            if Task.isCancelled { cortadas += 1; throw RunnerError.cancelado }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data("\(lanzadas.count)".utf8))
        }

        func contestar() {
            abierto = true
            esperas.forEach { $0.resume() }
            esperas.removeAll()
        }

    }

    /// Las que tienen que compartir proceso no dependen de lo que tarde en llegar la segunda: con el Mac muy cargado, una
    /// ventana de un minuto también se pasaba, la segunda lanzaba el suyo y la prueba esperaba para siempre.
    private static let sinReloj: Duration = .seconds(86_400)

    /// Espera con plazo. Si no llega, deja contestar al servicio: quien siga esperando respuesta no puede colgar la prueba.
    private static func esperar(_ servicio: Servicio, _ que: Comment, _ condicion: () async -> Bool) async {
        if await esperarConPlazo(condicion) { return }
        await servicio.contestar()
        Issue.record("no llegó a tiempo: \(que)")
    }

    private static func lanzadas(_ cuantas: Int, _ servicio: Servicio) async {
        await esperar(servicio, "\(cuantas) procesos") { await servicio.lanzadas.count >= cuantas }
    }

    private static func interesados(_ cuantos: Int, en orden: OrdenBackend, _ cliente: LecturasEnVuelo, _ servicio: Servicio) async {
        await esperar(servicio, "\(cuantos) esperando la misma respuesta") { await cliente.interesados(en: orden) == cuantos }
    }

    @Test("Las que llegan juntas comparten proceso y respuesta")
    func juntas() async throws {
        let servicio = Servicio(), cliente = LecturasEnVuelo(servicio, ventana: Self.sinReloj)
        async let una = cliente.ejecutar(.motores, jsonStdin: nil)
        await Self.lanzadas(1, servicio)
        async let otra = cliente.ejecutar(.motores, jsonStdin: nil)
        async let distinta = cliente.ejecutar(.harnesses, jsonStdin: nil)
        await Self.lanzadas(2, servicio)
        await Self.interesados(2, en: .motores, cliente, servicio)
        await servicio.contestar()
        let respuestas = try await (una, otra, distinta)
        #expect(respuestas.0.datos == respuestas.1.datos)
        #expect(await servicio.lanzadas == [.motores, .harnesses])
        // Terminada, la siguiente pregunta otra vez.
        _ = try await cliente.ejecutar(.motores, jsonStdin: nil)
        #expect(await servicio.lanzadas.count == 3)
    }

    @Test("Mirar el inventario de la gestión no cambia nada: lo que ya se está leyendo se sigue compartiendo")
    func trasMirarElInventario() async throws {
        let servicio = Servicio(), cliente = LecturasEnVuelo(servicio, ventana: Self.sinReloj)
        async let una = cliente.ejecutar(.generarRecursos, jsonStdin: nil)
        await Self.lanzadas(1, servicio)
        async let inventario = cliente.ejecutar(.gestion(.inventario), jsonStdin: Data("{}".utf8))
        await Self.lanzadas(2, servicio)
        async let otra = cliente.ejecutar(.generarRecursos, jsonStdin: nil)
        await Self.interesados(2, en: .generarRecursos, cliente, servicio)
        await servicio.contestar()
        _ = try await (una, inventario, otra)
        #expect(await servicio.lanzadas == [.generarRecursos, .gestion(.inventario)])
    }

    @Test("Después de cambiar algo, la lectura es nueva aunque la de antes siga en marcha")
    func trasUnCambio() async throws {
        let servicio = Servicio(), cliente = LecturasEnVuelo(servicio)
        async let vieja = cliente.ejecutar(.perfiles, jsonStdin: nil)
        await Self.lanzadas(1, servicio)
        async let cambio = cliente.ejecutar(.modeloCargar("m"), jsonStdin: nil)
        await Self.lanzadas(2, servicio)
        async let nueva = cliente.ejecutar(.perfiles, jsonStdin: nil)
        await Self.lanzadas(3, servicio)
        await servicio.contestar()
        _ = try await (vieja, cambio, nueva)
        #expect(await servicio.lanzadas == [.perfiles, .modeloCargar("m"), .perfiles])
    }

    @Test("Quien se va no corta la lectura de los demás; sin nadie, el proceso se corta")
    func cancelar() async throws {
        let servicio = Servicio(), cliente = LecturasEnVuelo(servicio, ventana: Self.sinReloj)
        let queSeVa = Task { try await cliente.ejecutar(.cuentas, jsonStdin: nil) }
        await Self.lanzadas(1, servicio)
        async let queSeQueda = cliente.ejecutar(.cuentas, jsonStdin: nil)
        await Self.interesados(2, en: .cuentas, cliente, servicio)
        queSeVa.cancel()
        await Self.interesados(1, en: .cuentas, cliente, servicio)
        await servicio.contestar()
        #expect(try await queSeQueda.codigoSalida == 0)
        await #expect(throws: RunnerError.cancelado) { try await queSeVa.value }
        #expect(await servicio.cortadas == 0)

        let solo = Servicio(), otro = LecturasEnVuelo(solo)
        let unica = Task { try await otro.ejecutar(.cuentas, jsonStdin: nil) }
        await Self.lanzadas(1, solo)
        unica.cancel()
        await Self.interesados(0, en: .cuentas, otro, solo)
        await solo.contestar()
        await #expect(throws: RunnerError.cancelado) { try await unica.value }
        #expect(await solo.cortadas == 1)
    }
}
