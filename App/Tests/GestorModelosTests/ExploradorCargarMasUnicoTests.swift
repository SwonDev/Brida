//
//  ExploradorCargarMasUnicoTests.swift — «Más resultados» no duplica la página
//
//  Doble del ejecutor con fixtures: no abre red ni toca modelos reales. La
//  puerta suspende la primera página siguiente para intercalar un segundo clic.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private actor PuertaCargarMas {
    private var llamadas = 0
    private var armada = false
    private var bloqueada = false
    private var espera: CheckedContinuation<Void, Never>?
    private var avisoEntrada: CheckedContinuation<Void, Never>?

    func armar() { armada = true }

    func entrar() async {
        llamadas += 1
        if armada && !bloqueada {
            bloqueada = true
            if let avisoEntrada {
                avisoEntrada.resume()
                self.avisoEntrada = nil
            }
            await withCheckedContinuation { continuacion in espera = continuacion }
        }
    }

    func esperarEntrada() async {
        if bloqueada { return }
        await withCheckedContinuation { continuacion in avisoEntrada = continuacion }
    }

    func abrir() {
        espera?.resume()
        espera = nil
    }
}

nonisolated private struct EjecutorExploradorConPuerta: EjecutorBackend, Sendable {
    let registro: Registro
    let puerta: PuertaCargarMas

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await MainActor.run { registro.registrar(orden, jsonStdin) }
        let objeto = jsonStdin.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        if objeto?["cursor"] as? String != nil { await puerta.entrar() }
        return try respuestaFixture(orden, "hf_buscar_exito").get()
    }
}

@Suite("Explorador — «Más resultados» no duplica la página", .estadoDePruebaPropio)
@MainActor
struct ExploradorCargarMasUnicoTests {
    @Test("Dos clics seguidos en Más resultados piden una sola página")
    func dobleClicNoDuplicaPagina() async throws {
        let registro = Registro()
        let puerta = PuertaCargarMas()
        let cliente = ClienteCatalogo(ejecutor: EjecutorExploradorConPuerta(registro: registro, puerta: puerta))
        let almacen = AlmacenExplorador(cliente: cliente)
        await almacen.buscar(proveedor: .hf, consulta: "qwen", filtros: FiltrosExplorador())
        #expect(almacen.hf.cursor != nil)

        await puerta.armar()
        let primero = Task { await almacen.cargarMas(proveedor: .hf) }
        await puerta.esperarEntrada()
        let segundo = Task { await almacen.cargarMas(proveedor: .hf) }
        await segundo.value
        await puerta.abrir()
        await primero.value

        let peticiones = registro.snapshot().stdin.map { datos -> String in
            let objeto = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any]
            let operacion = objeto?["operacion"] as? String ?? "?"
            let cursor = objeto?["cursor"] as? String ?? "nil"
            return "\(operacion):\(cursor.prefix(12))"
        }
        let paginas = peticiones.filter { !$0.hasSuffix(":nil") && !$0.hasPrefix("encaje") }.count
        #expect(paginas == 1, "una sola página siguiente, no dos: \(peticiones)")
        #expect(almacen.hf.fase == .listo)
    }
}
