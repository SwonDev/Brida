//
//  BackendCliente+Flujos.swift — flujos oficiales de ComfyUI
//

import Foundation

extension BackendCliente {
    /// La primera lectura con una versión nueva de ComfyUI revisa todos sus flujos y tarda unos segundos.
    public func flujosComfyUI() async throws -> RespuestaFlujosComfyUI {
        try await leerFlujos(.comfyuiFlujos, flujo: nil)
    }

    /// Qué pide un flujo y qué piezas le faltan. No escribe ni descarga nada.
    public func analizarFlujo(_ flujo: String) async throws -> AnalisisFlujoComfyUI {
        try await leerFlujos(.comfyuiFlujosAnalizar, flujo: flujo)
    }

    public func importarFlujo(_ flujo: String) async throws -> RespuestaImportarFlujo {
        try await leerFlujos(.comfyuiFlujosImportar, flujo: flujo)
    }

    /// Olvida el flujo importado; sus modelos y lo generado se quedan.
    public func quitarFlujo(_ flujo: String) async throws -> RespuestaImportarFlujo {
        try await leerFlujos(.comfyuiFlujosQuitar, flujo: flujo)
    }

    @concurrent
    private func leerFlujos<Valor: Decodable>(_ orden: OrdenBackend, flujo: String?) async throws -> Valor {
        let entrada = try flujo.map { try JSONEncoder().encode(EntradaFlujoComfyUI(flujo: $0)) }
        return try Self.leida(try await ejecutor.ejecutar(orden, jsonStdin: entrada))
    }
}
