//
//  BackendCliente+GuardadosX.swift — lo guardado de X que habla de lo mismo que una consulta
//

import Foundation

/// Lo que se parece a la consulta, lo más parecido delante, y cuántas publicaciones faltan por comparar.
public struct ParecidasX: Equatable, Sendable {
    public let ids: [UUID]
    public let faltan: Int
    public init(ids: [UUID], faltan: Int = 0) { (self.ids, self.faltan) = (ids, faltan) }

    /// Medido con EmbeddingGemma y publicaciones cortas: por debajo de 0,68 ya sale cualquier cosa, y lo que queda lejos de
    /// la mejor no habla de lo mismo.
    static let minimo = 0.68, margen = 0.08

    static func de(_ puntuadas: [(id: UUID, puntuacion: Double)]) -> [UUID] {
        guard let mejor = puntuadas.map(\.puntuacion).max() else { return [] }
        return puntuadas.filter { $0.puntuacion >= max(minimo, mejor - margen) }.map(\.id)
    }
}

extension BackendCliente {
    private struct Entrada: Encodable {
        let version_contrato = 1
        let texto: String
        let limite: Int
    }
    private struct Respuesta: Decodable {
        struct Resultado: Decodable { let id: UUID; let puntuacion: Double }
        let version_contrato: Int, estado: String, modo: String, sin_indexar: Int, resultados: [Resultado]
    }

    /// `nil` si este Mac no puede comparar significados: la búsqueda por palabras ya la hace la app.
    @concurrent
    public func parecidasX(_ consulta: String, limite: Int = 20) async throws -> ParecidasX? {
        let respuesta = try await ejecutor.ejecutar(.xGuardadosBuscar, jsonStdin: try JSONEncoder().encode(
            Entrada(texto: String(consulta.prefix(500)), limite: limite)))
        let valor = try JSONDecoder().decode(Respuesta.self, from: respuesta.datos)
        guard valor.version_contrato == 1, valor.estado == "ok", valor.modo == "semantico" else { return nil }
        return ParecidasX(ids: ParecidasX.de(valor.resultados.map { ($0.id, $0.puntuacion) }), faltan: valor.sin_indexar)
    }
}
