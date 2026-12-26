//
//  BackendCliente+3D.swift — puerta tipada de la pestaña 3D
//
//  Reutiliza los verbos `generar` ya permitidos (`generar-recursos`, `generar`,
//  `trabajo estado|cancelar`) sin añadir órdenes nuevas al runner.
//

import Foundation

extension BackendCliente {
    public func recursos3D() async throws -> RespuestaRecursos3D {
        let respuesta = try await ejecutor.ejecutar(.generarRecursos, jsonStdin: nil)
        return try decodificar3D(respuesta)
    }

    public func generar3D(_ entrada: Entrada3DGenerar) async throws -> RespuestaGenerar3D {
        try await pedir3D(.generar, entrada)
    }

    func pedir3D<T: Decodable>(_ orden: OrdenBackend, _ entrada: some Encodable) async throws -> T {
        try decodificar3D(try await ejecutor.ejecutar(orden, jsonStdin: try JSONEncoder().encode(entrada)))
    }

    public func estado3D(jobId: String) async throws -> Estado3D {
        try await leer3D(.trabajoEstado(jobId))
    }

    public func cancelar3D(jobId: String) async throws -> Estado3D {
        try await leer3D(.trabajoCancelar(jobId))
    }

    private func leer3D(_ orden: OrdenBackend) async throws -> Estado3D {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        return try decodificar3D(respuesta)
    }

    private func decodificar3D<T: Decodable>(_ respuesta: RespuestaRunner) throws -> T {
        if respuesta.esUnTrabajoAcabadoMal { return try JSONDecoder().decode(T.self, from: respuesta.datos) }
        let sobre = respuesta.contrato
            ?? (try? JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos))
        if let sobre, case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
