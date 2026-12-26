//
//  BackendCliente+Historial.swift — historial unificado de operaciones
//
//  Lectura pura de `historial-operaciones --json`. No lanza nada de trabajo
//  ni ejecuta acciones; devolver lo que devuelve el backend pasa tal cual.
//  La apariencia y los filtros son de la app, nunca del contrato.
//
import Foundation

extension BackendCliente {
    /// Un historial unificado de operaciones (solo lectura). Nunca lanza ni
    /// ejecuta; `nil` solo si el backend no respondió.
    public func historialOperaciones() async throws -> RespuestaHistorialOperaciones {
        try await decodificarB12(.historialOperaciones, jsonStdin: nil)
    }
}
