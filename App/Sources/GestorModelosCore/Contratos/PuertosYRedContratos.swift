//
//  PuertosYRedContratos.swift — `puertos …` y `red-local …`: por dónde se habla con Brida
//
//  La clave de la red local nunca viaja en el estado: la da su propia orden y solo se pide para copiarla.
//

import Foundation

public struct RangoPuertos: Codable, Sendable, Equatable {
    public let inicio: Int
    public let fin: Int

    public init(inicio: Int, fin: Int) {
        self.inicio = inicio
        self.fin = fin
    }
}

public struct FalloPuertosYRed: Codable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String
}

public struct RespuestaPuertos: Codable, Sendable, Equatable {
    public struct Programa: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let nombre: String
        public let puerto: Int
        public let deFabrica: Int
        /// Su configuración sigue con el puerto de antes.
        public let pendiente: Bool
        public var mudado: Bool { puerto != deFabrica }

        public enum CodingKeys: String, CodingKey {
            case id, nombre, puerto, pendiente
            case deFabrica = "de_fabrica"
        }
    }

    public let rango: RangoPuertos
    public let rangoDeFabrica: RangoPuertos
    public let programas: [Programa]
    public let error: FalloPuertosYRed?

    public enum CodingKeys: String, CodingKey {
        case rango, programas, error
        case rangoDeFabrica = "rango_de_fabrica"
    }
}

public struct RespuestaRedLocal: Codable, Sendable, Equatable {
    /// La persona la ha abierto.
    public let abierta: Bool
    /// Y contesta ahora mismo.
    public let atiende: Bool
    public let direcciones: [String]
    public let desde: String?
    /// Lo que hay que leer antes de abrirla por primera vez; nil si ya se leyó.
    public let aviso: String?
    public let error: FalloPuertosYRed?
}

extension BackendCliente {
    public func puertos() async throws -> RespuestaPuertos { try await leerPuertosYRed(.puertos) }

    /// Sin rango vuelve al de fábrica.
    public func cambiarRangoPuertos(_ rango: RangoPuertos?) async throws -> RespuestaPuertos {
        try await leerPuertosYRed(.puertosRango(rango))
    }

    public func redLocal() async throws -> RespuestaRedLocal { try await leerPuertosYRed(.redLocalEstado) }
    public func cerrarRedLocal() async throws -> RespuestaRedLocal { try await leerPuertosYRed(.redLocalCerrar) }

    /// `entendido`: la persona ha leído el aviso. Sin eso, la primera vez no se abre nada.
    public func abrirRedLocal(entendido: Bool) async throws -> RespuestaRedLocal {
        try await leerPuertosYRed(.redLocalAbrir, entrada: JSONEncoder().encode(["entendido": entendido]))
    }

    public func claveRedLocal() async throws -> String {
        let salida = try await ejecutor.ejecutar(.redLocalClave, jsonStdin: nil)
        let clave = String(decoding: salida.datos, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard salida.codigoSalida == 0, !clave.isEmpty else { throw ErrorBackend.datosNoValidos("código de salida \(salida.codigoSalida)") }
        return clave
    }

    /// Un error llega como dato, con el estado de siempre: se pinta en lugar de perderse.
    private func leerPuertosYRed<T: Decodable>(_ orden: OrdenBackend, entrada: Data? = nil) async throws -> T {
        let salida = try await ejecutor.ejecutar(orden, jsonStdin: entrada)
        do {
            return try JSONDecoder().decode(T.self, from: salida.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
