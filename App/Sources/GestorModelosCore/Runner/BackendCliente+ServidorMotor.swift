//
//  BackendCliente+ServidorMotor.swift: arrancar, parar y reiniciar servidores de motor
//
//  Preparar no cambia nada; confirmar es la única orden que actúa y solo lleva la huella que se
//  mostró. Como en la API unificada, el sobre con `error` se decodifica como dato, no como fallo.
//

import Foundation

/// Lo que la app necesita del control de servidores de motor. Protocolo para probar el almacén sin proceso.
public protocol ClienteServidoresMotor: Sendable {
    @concurrent
    func estadoServidoresMotor() async throws -> RespuestaEstadoServidorMotor
    func prepararServidorMotor(accion: AccionServidorMotor, instancia: String) async throws
        -> RespuestaPrepararServidorMotor
    func confirmarServidorMotor(_ entrada: EntradaConfirmarServidorMotor) async throws
        -> RespuestaConfirmarServidorMotor
}

extension BackendCliente: ClienteServidoresMotor {
    public func estadoServidoresMotor() async throws -> RespuestaEstadoServidorMotor {
        try await decodificarServidorMotor(.servidorMotorEstado, jsonStdin: nil)
    }

    public func prepararServidorMotor(accion: AccionServidorMotor, instancia: String) async throws
        -> RespuestaPrepararServidorMotor {
        try await decodificarServidorMotor(
            .servidorMotorPreparar(accion: accion.rawValue, instancia: instancia), jsonStdin: nil)
    }

    public func confirmarServidorMotor(_ entrada: EntradaConfirmarServidorMotor) async throws
        -> RespuestaConfirmarServidorMotor {
        let datos = try JSONEncoder().encode(entrada)
        return try await decodificarServidorMotor(.servidorMotorConfirmar, jsonStdin: datos)
    }

    @concurrent
    private func decodificarServidorMotor<T: Decodable>(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
