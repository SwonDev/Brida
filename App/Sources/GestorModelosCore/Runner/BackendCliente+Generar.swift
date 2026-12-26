//
//  BackendCliente+Generar.swift — puerta tipada del Estudio (propuesta de
//  `generar`)
//
//  `generar` crea un trabajo de tipo «generar». El estado y la cancelación
//  reutilizan los verbos `trabajo` existentes; la app nunca pasa argv de motor,
//  rutas arbitrarias ni un grafo de nodos.
//

import Foundation

extension BackendCliente {
    /// Crea el trabajo `generar` desde una receta ya congelada por la capa
    /// pura.
    @concurrent
    public func generar(_ entrada: EntradaGenerar) async throws -> RespuestaGenerar {
        let datos = try JSONEncoder().encode(entrada)
        let respuesta = try await ejecutor.ejecutar(.generar, jsonStdin: datos)
        try Self.comprobarSobre(respuesta)
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(RespuestaGenerar.self, from: respuesta.datos)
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

    /// Inventario de solo lectura de modelos, LoRA y plantillas de generación.
    @concurrent
    public func recursosGenerar() async throws -> RespuestaRecursosGenerar {
        let respuesta = try await ejecutor.ejecutar(.generarRecursos, jsonStdin: nil)
        try Self.comprobarSobre(respuesta)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// Estado puntual de un trabajo de generación; nunca se sondea en reposo.
    public func estadoGenerar(jobId: String) async throws -> EstadoGenerar {
        try await leerGenerar(.trabajoEstado(jobId))
    }

    /// Cancela solo ese trabajo; el backend informa si la etapa lo permite.
    public func cancelarGenerar(jobId: String) async throws -> EstadoGenerar {
        try await leerGenerar(.trabajoCancelar(jobId))
    }

    @concurrent
    private func leerGenerar(_ orden: OrdenBackend) async throws -> EstadoGenerar {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        if respuesta.esUnTrabajoAcabadoMal { return try JSONDecoder().decode(EstadoGenerar.self, from: respuesta.datos) }
        try Self.comprobarSobre(respuesta)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(EstadoGenerar.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// El sobre de error puede llegar sin las claves del DTO de generación.
    private static func comprobarSobre(_ respuesta: RespuestaRunner) throws {
        let sobre = respuesta.contrato
            ?? (try? JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos))
        if let sobre, case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
    }
}
