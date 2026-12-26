//
//  OcultosRecomendados.swift — ocultos de Recomendados
//
//  «No me interesa» guarda el motivo del repo para que la lista no reaparezca
//  sin ser rescatada a mano. Solo oculta en pantalla, nunca borra datos del
//  caché. El registro vive en el archivo local de Recomendados
//  (`EstadoLocalRecomendados.swift`), no en las preferencias del sistema.
//

import Foundation

public struct OcultoRecomendado: Codable, Sendable, Equatable, Identifiable {
    public let repo: String
    public let motivo: String
    public let fecha: TimeInterval

    public var id: String { repo }

    public init(repo: String, motivo: String, fecha: TimeInterval) {
        self.repo = repo
        self.motivo = motivo
        self.fecha = fecha
    }
}
