//
//  RegistroPrivacidad.swift — registro local de la red propia
//
//  Guarda solo host, bytes y hora de las peticiones de imágenes y de los enlaces de X que se comprueban. Nunca la URL
//  completa (con consulta ni fragmento), nunca cabeceras ni credenciales.
//

import Foundation
import Synchronization

public struct EntradaRedPrivada: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let host: String
    public let bytes: Int
    public let fecha: Date

    public init(id: UUID = UUID(), host: String, bytes: Int, fecha: Date = Date()) {
        self.id = id
        self.host = host
        self.bytes = max(0, bytes)
        self.fecha = fecha
    }
}

/// Registro acotado a 100 entradas, en memoria, sin persistencia.
public final class RegistroPrivacidad: Sendable {
    public static let compartido = RegistroPrivacidad()
    public static let maxEntradas = 100

    private let estado = Mutex<[EntradaRedPrivada]>([])

    public init() {}

    /// Solo acepta hosts de las dos listas cerradas y guarda el host, no la URL.
    public func registrar(host: String?, bytes: Int, fecha: Date = Date()) {
        guard let host, let url = URL(string: "https://\(host)"),
              let permitido = url.host?.lowercased(),
              PoliticaImagenes.hostsIniciales.union(PoliticaImagenes.hostsRedireccion).contains(permitido)
                || PoliticaInvestigacionX.permiteHost(permitido)
        else { return }
        estado.withLock { entradas in
            entradas.insert(EntradaRedPrivada(host: permitido, bytes: bytes, fecha: fecha), at: 0)
            if entradas.count > Self.maxEntradas { entradas.removeLast(entradas.count - Self.maxEntradas) }
        }
    }

    /// Más recientes primero.
    public func entradas() -> [EntradaRedPrivada] { estado.withLock { $0 } }

    public func limpiar() { estado.withLock { $0.removeAll() } }
}
