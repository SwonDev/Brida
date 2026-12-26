//
//  BackendCliente+Espacio.swift — desinstalar motores, conversaciones guardadas y espacio retenido
//

import Foundation

extension BackendCliente {
    /// Lo que pasará al desinstalar ese motor. No toca nada.
    public func motorDesinstalarPreparar(_ motor: String) async throws -> RespuestaDesinstalarMotor {
        try await decodificarEspacio(.motorDesinstalarPreparar(motor))
    }

    /// Desinstala exactamente lo que enseñó la previa. Un motor en uso vuelve como `esperando`.
    public func motorDesinstalar(_ motor: String, huella: String, firma: DatosFirmaBrida) async throws -> RespuestaDesinstalarMotor {
        guard !huella.isEmpty else { throw ErrorBackend.confirmacionInvalida }
        let entrada = EntradaDesinstalarMotor(
            motor: motor, confirmacion: DatosConfirmacionHuella(huella: huella, confirmado: true, firma: firma))
        return try await decodificarEspacio(.motorDesinstalarConfirmar, jsonStdin: try JSONEncoder().encode(entrada))
    }

    /// Deja de esperar a que el motor quede libre: se queda instalado.
    public func motorDesinstalarCancelar(_ motor: String) async throws -> RespuestaDesinstalarMotor {
        try await decodificarEspacio(.motorDesinstalarCancelar(motor))
    }

    public func conversaciones() async throws -> RespuestaConversaciones {
        try await decodificarEspacio(.conversaciones)
    }

    /// `nil` devuelve el límite a automático. Cada modelo lo toma la próxima vez que arranca.
    public func conversacionesLimite(gib: Int?) async throws -> RespuestaConversaciones {
        try await decodificarEspacio(.conversacionesLimite(gib))
    }

    public func espacioRetenido() async throws -> RespuestaEspacioRetenido {
        try await decodificarEspacio(.espacioRetenido)
    }

    @concurrent
    private func decodificarEspacio<T: Decodable>(_ orden: OrdenBackend, jsonStdin: Data? = nil) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
