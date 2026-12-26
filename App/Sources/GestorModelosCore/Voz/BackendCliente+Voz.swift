//
//  BackendCliente+Voz.swift — puerta tipada de la pestaña Voz
//
//  Usa solo verbos ya permitidos: `generar-recursos`, `generar --json-stdin`,
//  `trabajo estado` y `trabajo cancelar`. No añade ninguna orden al runner ni
//  expone argv, rutas arbitrarias ni el contenido de los textos del usuario.
//

import Foundation

extension BackendCliente {
    /// Inventario de solo lectura, decodificado con el contrato completo de voz
    /// (incluye `requiere_consentimiento` y `voces`/`idiomas` del modelo).
    public func recursosVoz() async throws -> RespuestaRecursosVoz {
        let respuesta = try await ejecutor.ejecutar(.generarRecursos, jsonStdin: nil)
        try Self.comprobarSobreVoz(respuesta)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(RespuestaRecursosVoz.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// Encola un trabajo de voz. Los textos van en el JSON de stdin (receta
    /// privada 0600 en el backend) y jamás en el registro de la app.
    public func generarVoz(_ entrada: EntradaVozGenerar) async throws -> RespuestaGenerarVoz {
        let datos = try JSONEncoder().encode(entrada)
        let respuesta = try await ejecutor.ejecutar(.generar, jsonStdin: datos)
        try Self.comprobarSobreVoz(respuesta)
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(RespuestaGenerarVoz.self, from: respuesta.datos)
            if case let .fallo(codigo, mensaje) = valor.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            return valor
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    public func estadoVoz(jobId: String) async throws -> EstadoVoz {
        try await leerVoz(.trabajoEstado(jobId))
    }

    public func cancelarVoz(jobId: String) async throws -> EstadoVoz {
        try await leerVoz(.trabajoCancelar(jobId))
    }

    private func leerVoz(_ orden: OrdenBackend) async throws -> EstadoVoz {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        if respuesta.esUnTrabajoAcabadoMal { return try JSONDecoder().decode(EstadoVoz.self, from: respuesta.datos) }
        try Self.comprobarSobreVoz(respuesta)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(EstadoVoz.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    private static func comprobarSobreVoz(_ respuesta: RespuestaRunner) throws {
        let sobre = respuesta.contrato
            ?? (try? JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos))
        if let sobre, case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
    }
}
