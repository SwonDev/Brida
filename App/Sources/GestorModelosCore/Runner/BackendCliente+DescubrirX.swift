//
//  BackendCliente+DescubrirX.swift — novedades de lo que le interesa a la persona, según lo guardado de X
//

import Foundation

/// Lo que contesta `x-descubrir` (contrato v1).
public struct DescubiertoX: Decodable, Equatable, Sendable {
    public struct Interes: Decodable, Equatable, Identifiable, Sendable {
        public let nombre: String
        public let peso: Double
        public let fijado: Bool
        public var id: String { nombre }

        public init(nombre: String, peso: Double, fijado: Bool) {
            (self.nombre, self.peso, self.fijado) = (nombre, peso, fijado)
        }
    }

    public enum Clase: String, Decodable, Sendable {
        case repositorio, modelo, articulo, noticia, publicacion, otra
        public init(from decoder: any Decoder) throws {
            self = Clase(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .otra
        }
    }

    public struct Datos: Decodable, Equatable, Sendable {
        public var estrellas: Int?
        public var descargas: Int?
        public var lenguaje: String?
        public init(estrellas: Int? = nil, descargas: Int? = nil, lenguaje: String? = nil) {
            (self.estrellas, self.descargas, self.lenguaje) = (estrellas, descargas, lenguaje)
        }
    }

    public struct Hallazgo: Decodable, Equatable, Identifiable, Sendable {
        public let id: String
        public let clase: Clase
        public let titulo: String
        public let descripcion: String?
        public let enlace: URL
        public let fuente: String
        public let fecha: String?
        public let datos: Datos?
        public let interes: String
        public var nuevo: Bool
        public var decision: String?
        public var guardado: Bool { decision == "guardado" }

        public init(id: String, clase: Clase, titulo: String, descripcion: String? = nil, enlace: URL, fuente: String, fecha: String? = nil,
                    datos: Datos? = nil, interes: String, nuevo: Bool = false, decision: String? = nil) {
            (self.id, self.clase, self.titulo, self.descripcion, self.enlace, self.fuente) = (id, clase, titulo, descripcion, enlace, fuente)
            (self.fecha, self.datos, self.interes, self.nuevo, self.decision) = (fecha, datos, interes, nuevo, decision)
        }
    }

    public struct Fallo: Decodable, Equatable, Error, LocalizedError, Sendable {
        public let codigo: String
        public let mensaje: String
        public var errorDescription: String? { mensaje }
    }

    let version_contrato: Int
    let estado: String
    let error: Fallo?
    public var activo: Bool
    public var actualizado: String?
    public var buscando: Bool
    public var aviso: String?
    public var intereses: [Interes]
    public var silenciados: [String]
    public var hallazgos: [Hallazgo]
    /// Las fuentes que no contestaron la última vez.
    public var sin_respuesta: [String]

    public init(activo: Bool = true, actualizado: String? = nil, buscando: Bool = false, aviso: String? = nil, intereses: [Interes] = [],
                silenciados: [String] = [], hallazgos: [Hallazgo] = [], sinRespuesta: [String] = []) {
        (version_contrato, estado, error) = (1, "ok", nil)
        (self.activo, self.actualizado, self.buscando, self.aviso) = (activo, actualizado, buscando, aviso)
        (self.intereses, self.silenciados, self.hallazgos, sin_respuesta) = (intereses, silenciados, hallazgos, sinRespuesta)
    }
}

/// Lo que decide la persona sobre lo descubierto.
public enum DecisionNovedadX: Equatable, Sendable {
    public enum Sobre: String, Sendable { case guardado, descartado, visto, ninguna }
    public enum Accion: String, Sendable { case fijar, silenciar, quitar }
    case hallazgo(String, Sobre)
    case interes(String, Accion)
    case vistos([String])
    case activo(Bool)
}

extension BackendCliente {
    private struct SoloVersion: Encodable { let version_contrato = 1 }
    private struct Decision: Encodable {
        let version_contrato = 1
        var id: String?, decision: String?, interes: String?, accion: String?, vistos: [String]?, activo: Bool?

        init(_ decision: DecisionNovedadX) {
            switch decision {
            case let .hallazgo(id, sobre): (self.id, self.decision) = (id, sobre.rawValue)
            case let .interes(nombre, accion): (interes, self.accion) = (nombre, accion.rawValue)
            case let .vistos(ids): vistos = Array(ids.prefix(100))
            case let .activo(valor): activo = valor
            }
        }
    }

    @concurrent public func descubiertoX() async throws -> DescubiertoX { try await novedades(.xDescubrirVer, SoloVersion()) }
    /// Lanza una búsqueda; contesta enseguida con `buscando`.
    @concurrent public func buscarDescubiertoX() async throws -> DescubiertoX { try await novedades(.xDescubrirRefrescar, SoloVersion()) }
    @concurrent public func decidirDescubiertoX(_ decision: DecisionNovedadX) async throws -> DescubiertoX {
        try await novedades(.xDescubrirDecidir, Decision(decision))
    }

    private func novedades(_ orden: OrdenBackend, _ entrada: some Encodable & Sendable) async throws -> DescubiertoX {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: try JSONEncoder().encode(entrada))
        let leidas = try JSONDecoder().decode(DescubiertoX.self, from: respuesta.datos)
        guard leidas.version_contrato == 1, leidas.estado == "ok" else {
            throw leidas.error ?? DescubiertoX.Fallo(codigo: "contrato", mensaje: TextosZona02e.t("x.descubrir.no-responde"))
        }
        return leidas
    }
}
