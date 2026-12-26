//
//  BackendCliente+EntrenamientoLoRA.swift — estado y ciclo de vida del entrenamiento LoRA
//
//  Como en el complemento Apple Silicon, el sobre con `error` se decodifica como dato: un
//  entrenamiento pausado, cancelado o sin espacio son respuestas válidas que la UI muestra
//  sin convertirlas en un fallo de transporte. `estado` y `planificar` solo leen; `lanzar`,
//  `pausar`, `reanudar` y `cancelar` gestionan el trabajo.
//

import Foundation

public protocol ClienteEntrenamientoLoRA: Sendable {
    /// Estado vivo: recetas, runtime, espacio, memoria, trabajos y adaptadores publicados.
    @concurrent
    func estadoEntrenamientoLoRA() async throws -> RespuestaEstadoEntrenamientoLoRA
    /// Ensayo del entrenamiento sin escribir nada (dataset, espacio, memoria, motivos).
    func planificarEntrenamientoLoRA(_ entrada: EntradaEntrenamientoLoRA) async throws -> RespuestaPlanEntrenamientoLoRA
    /// Acepta y lanza el entrenamiento; devuelve el `trabajo_id` sin esperar al resultado.
    func lanzarEntrenamientoLoRA(_ entrada: EntradaEntrenamientoLoRA) async throws -> RespuestaTrabajoEntrenamientoLoRA
    func pausarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA
    func reanudarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA
    func cancelarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA
}

extension BackendCliente: ClienteEntrenamientoLoRA {
    public func estadoEntrenamientoLoRA() async throws -> RespuestaEstadoEntrenamientoLoRA {
        try await decodificarEntrenamiento(.entrenamientoLoRAEstado, jsonStdin: nil)
    }

    public func planificarEntrenamientoLoRA(
        _ entrada: EntradaEntrenamientoLoRA
    ) async throws -> RespuestaPlanEntrenamientoLoRA {
        try await decodificarEntrenamiento(
            .entrenamientoLoRAPlanificar, jsonStdin: try JSONEncoder().encode(entrada))
    }

    public func lanzarEntrenamientoLoRA(
        _ entrada: EntradaEntrenamientoLoRA
    ) async throws -> RespuestaTrabajoEntrenamientoLoRA {
        try await decodificarEntrenamiento(
            .entrenamientoLoRALanzar, jsonStdin: try JSONEncoder().encode(entrada))
    }

    public func pausarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA {
        try await decodificarEntrenamiento(.entrenamientoLoRAPausar(id), jsonStdin: nil)
    }

    public func reanudarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA {
        try await decodificarEntrenamiento(.entrenamientoLoRAReanudar(id), jsonStdin: nil)
    }

    public func cancelarEntrenamientoLoRA(_ id: String) async throws -> RespuestaTrabajoEntrenamientoLoRA {
        try await decodificarEntrenamiento(.entrenamientoLoRACancelar(id), jsonStdin: nil)
    }

    @concurrent
    private func decodificarEntrenamiento<T: Decodable>(
        _ orden: OrdenBackend, jsonStdin: Data?
    ) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}