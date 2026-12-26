//
//  BackendCliente+Unificada.swift — interruptor «API local unificada»
//
//  Las cuatro órdenes llevan el sobre común. Un estado `error` del backend
//  (p. ej. la API abierta pero sin responder) llega como dato y se pinta; por eso
//  aquí se descodifica la salida aunque el código de salida sea distinto de cero.
//  Solo `arranque` lleva stdin, y la huella viaja únicamente al confirmar.
//

import Foundation

extension BackendCliente {
    public func estadoApiUnificada() async throws -> RespuestaUnificada {
        try await decodificarSinSalir(.unificadaEstado)
    }

    public func iniciarApiUnificada() async throws -> RespuestaUnificada {
        try await decodificarSinSalir(.unificadaIniciar)
    }

    public func pararApiUnificada() async throws -> RespuestaUnificada {
        try await decodificarSinSalir(.unificadaParar)
    }

    /// Prepara (sin efectos) o confirma la instalación del LaunchAgent. Confirmar exige la huella de preparar.
    @concurrent
    public func arranqueApiUnificada(_ entrada: EntradaArranqueUnificada) async throws -> RespuestaArranqueUnificada {
        let respuesta = try await ejecutor.ejecutar(.unificadaArranque, jsonStdin: try entrada.datosJSON())
        do {
            return try JSONDecoder().decode(RespuestaArranqueUnificada.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    @concurrent
    private func decodificarSinSalir<T: Decodable>(_ orden: OrdenBackend) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
