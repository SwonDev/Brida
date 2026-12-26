import Foundation

/// Puerto que pide el usuario para el servidor de un modelo. Aplica los mismos límites que el
/// backend antes de construir la orden.
public struct CambioPuerto: Sendable, Equatable {
    public static let rango = 1024...65535
    public let modelo: String
    /// `nil`: Brida vuelve a elegirlo.
    public let puerto: Int?
    var valor: String { puerto.map(String.init) ?? "auto" }

    public init?(modelo: String, puerto: Int?) {
        guard modelo.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,79}/) != nil, modelo != "rango",
              puerto.map(Self.rango.contains) ?? true else { return nil }
        self.modelo = modelo
        self.puerto = puerto
    }

    init?(modelo: String, valor: String) {
        if valor == "auto" {
            self.init(modelo: modelo, puerto: nil)
        } else {
            guard let puerto = Int(valor), String(puerto) == valor else { return nil }
            self.init(modelo: modelo, puerto: puerto)
        }
    }
}

/// Resultado de `puerto <id> <n|auto> --json`. Un rechazo no es un fallo de la orden: dice por qué
/// y, si el puerto está ocupado, quién lo usa.
public struct RespuestaPuertoModelo: Codable, Sendable, Equatable {
    public struct Rechazo: Codable, Sendable, Equatable {
        public let codigo: String
        public let mensaje: String
    }

    public struct Ocupante: Codable, Sendable, Equatable {
        /// `modelo` y `programa` lo tienen reservado en Brida; `proceso` lo está usando.
        public let tipo: String
        public let nombre: String?
        public let pid: Int?
    }

    public let error: Rechazo?
    public let modelo: String
    public let puerto: Int?
    public let puertoFijo: Bool?
    public let ocupadoPor: Ocupante?

    public enum CodingKeys: String, CodingKey {
        case error, modelo, puerto
        case puertoFijo = "puerto_fijo"
        case ocupadoPor = "ocupado_por"
    }
}

extension BackendCliente {
    public func fijarPuerto(_ cambio: CambioPuerto) async throws -> RespuestaPuertoModelo {
        let salida = try await ejecutor.ejecutar(.modeloPuerto(cambio), jsonStdin: nil)
        try salida.comprobarSalida()
        let respuesta = try JSONDecoder().decode(RespuestaPuertoModelo.self, from: salida.datos)
        guard respuesta.modelo == cambio.modelo, respuesta.error != nil || respuesta.puerto != nil else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.b1-puerto-modelo.respuesta-puerto-no-cumple-contrato"))
        }
        return respuesta
    }
}
