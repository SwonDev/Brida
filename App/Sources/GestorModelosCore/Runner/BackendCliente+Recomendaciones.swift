//
//  BackendCliente+Recomendaciones.swift — señales sin red
//
//  La orden `recomendaciones --json` sin `--refrescar` compone en local las
//  señales de las cachés de recomendaciones, motores y X. La denylist del
//  runner rechaza explícitamente `--refrescar`, así que esta lectura nunca
//  consulta la red ni la cuenta del Llavero.
//

import Foundation

extension BackendCliente {
    /// Lectura completa de recomendaciones con señales tipadas por fuente.
    @concurrent
    public func recomendaciones() async throws -> CacheRecomendaciones {
        let respuesta = try await ejecutor.ejecutar(.recomendaciones, jsonStdin: nil)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(CacheRecomendaciones.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
