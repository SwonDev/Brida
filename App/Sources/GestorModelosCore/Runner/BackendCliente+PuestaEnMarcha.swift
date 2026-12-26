//
//  BackendCliente+PuestaEnMarcha.swift — planear, aceptar y seguir la puesta en marcha
//

import Foundation

extension BackendCliente {
    public func planPuestaEnMarcha(_ capacidades: [CapacidadBrida],
                                   rechazadas: [String] = [],
                                   ligeras: [CapacidadBrida] = []) async throws -> PlanPuestaEnMarcha {
        try await puestaEnMarcha(.puestaEnMarchaPlan(capacidades: capacidades, rechazadas: rechazadas, ligeras: ligeras))
    }

    /// Guarda el sí de la persona y arranca la instalación, que sigue aunque se cierre la app.
    public func confirmarPuestaEnMarcha(_ entrada: ConfirmacionPuestaEnMarcha) async throws -> EstadoPuestaEnMarcha {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try await puestaEnMarcha(.puestaEnMarchaConfirmar, jsonStdin: codificador.encode(entrada))
    }

    public func estadoPuestaEnMarcha() async throws -> EstadoPuestaEnMarcha {
        try await puestaEnMarcha(.puestaEnMarchaEstado)
    }

    /// Retoma lo que se cortó o esperaba algo pasajero, sin repetir lo que falló o la persona canceló.
    public func seguirPuestaEnMarcha() async throws -> EstadoPuestaEnMarcha {
        try await puestaEnMarcha(.puestaEnMarchaSeguir)
    }

    /// Reintenta todo lo aceptado que no ha terminado.
    public func continuarPuestaEnMarcha() async throws -> EstadoPuestaEnMarcha {
        try await puestaEnMarcha(.puestaEnMarchaContinuar)
    }

    public func pararPuestaEnMarcha() async throws -> EstadoPuestaEnMarcha {
        try await puestaEnMarcha(.puestaEnMarchaParar)
    }

    /// Un error sale con código 1 y sin el resto de campos: se mira antes de leer la respuesta entera.
    @concurrent
    private func puestaEnMarcha<Respuesta: Decodable & Sendable>(_ orden: OrdenBackend,
                                                                 jsonStdin: Data? = nil) async throws -> Respuesta {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            let sobre = try respuesta.contrato ?? JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos)
            if case let .fallo(codigo, mensaje) = sobre.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            return try JSONDecoder().decode(Respuesta.self, from: respuesta.datos)
        } catch let error as DecodingError {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
