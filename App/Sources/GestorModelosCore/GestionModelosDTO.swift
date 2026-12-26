//
//  GestionModelosDTO.swift — contrato de `modelos-control gestion`
//
//  Sobre común {version_contrato, estado, operacion, error, datos}. Un error del
//  backend NO se convierte en excepción: viaja en el sobre con sus `datos`
//  (bloqueos, rutas que quedan) para que la hoja explique la causa exacta.
//  Las claves llegan en snake_case y se decodifican con `.convertFromSnakeCase`.
//

import Foundation

/// Orden de gestión; mapea 1:1 con `gestion <orden> --json-stdin`.
public enum OperacionGestion: String, Sendable, Equatable, Hashable, CaseIterable {
    case tamano, inventario, impacto, eliminar, respaldar, restaurar, mover, verificar

    /// Lanza un trabajo con progreso y cancelación.
    public var esTrabajo: Bool { self == .respaldar || self == .restaurar || self == .mover }
}

/// Modo de eliminación: la Papelera del sistema o el borrado definitivo.
public enum ModoEliminarGestion: String, Sendable, Equatable, Codable, CaseIterable {
    case papelera, definitivo
}

public struct SobreGestion<Datos: Decodable & Sendable>: Decodable, Sendable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let operacion: String?
    public let error: ErrorContrato
    public let datos: Datos?

    public var correcto: Bool { estado == "ok" && error == .ninguno }

    /// Código y mensaje del backend, si el sobre trae un fallo.
    public var fallo: (codigo: String, mensaje: String)? {
        if case let .fallo(codigo, mensaje) = error { return (codigo, mensaje) }
        return nil
    }

    enum CodingKeys: String, CodingKey { case versionContrato, estado, operacion, error, datos }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        estado = try c.decode(String.self, forKey: .estado)
        operacion = try c.decodeIfPresent(String.self, forKey: .operacion)
        error = try c.decode(ErrorContrato.self, forKey: .error)
        datos = try c.decodeIfPresent(Datos.self, forKey: .datos)
    }
}

public struct BloqueoGestion: Codable, Sendable, Equatable, Identifiable {
    public let codigo: String
    public let mensaje: String?
    public var id: String { "\(codigo)-\(mensaje ?? "")" }
}

public struct UnidadGestion: Codable, Sendable, Equatable, Identifiable {
    public let tipo: String
    public let ruta: String
    public let revision: String?
    public let exclusiva: Bool?
    public let archivosN: Int?
    public var id: String { ruta }
}

public struct ExcluidaGestion: Codable, Sendable, Equatable, Identifiable {
    public let campo: String
    public let ruta: String
    public let motivo: String
    public var id: String { "\(campo)-\(ruta)" }
}

public struct CompartidoGestion: Codable, Sendable, Equatable, Identifiable {
    public let ruta: String
    public let bytes: Int64
    public let con: [String]
    public var id: String { ruta }
}

public struct ConsumidoresGestion: Codable, Sendable, Equatable {
    public let motores: [String]
    public let harnesses: [String]
    public let configuraciones: [String]
    public let modelos: [String]
    public let cargado: Bool
    public let trabajando: Bool

    public init(motores: [String] = [], harnesses: [String] = [], configuraciones: [String] = [],
                modelos: [String] = [], cargado: Bool = false, trabajando: Bool = false) {
        self.motores = motores
        self.harnesses = harnesses
        self.configuraciones = configuraciones
        self.modelos = modelos
        self.cargado = cargado
        self.trabajando = trabajando
    }
}

public struct PiezaMoverGestion: Codable, Sendable, Equatable, Identifiable {
    public let de: String
    public let a: String
    public var id: String { de }
}

public struct DestinoGestion: Codable, Sendable, Equatable {
    public let ruta: String
    public let paquete: String?
    public let libre: Int64?
    public let total: Int64?
    public let necesario: Int64?
    public let yaCopiado: Int64?
    public let reanuda: Bool?
    public let mismoVolumen: Bool?
    public let piezas: [PiezaMoverGestion]?
}

/// `gestion impacto`: lo que hará la operación, quién lo usa, qué lo impide y el token.
public struct ImpactoGestion: Codable, Sendable, Equatable {
    public let id: String
    public let operacion: String
    public let modo: String?
    public let raiz: String?
    public let protegido: Bool?
    public let bytesTotal: Int64?
    public let bytesLiberables: Int64?
    public let archivosN: Int?
    public let compartidos: [CompartidoGestion]?
    public let unidades: [UnidadGestion]?
    public let excluidas: [ExcluidaGestion]?
    public let consumidores: ConsumidoresGestion?
    public let bloqueos: [BloqueoGestion]
    public let reciclar: [String]?
    public let borrarN: Int?
    public let conservarN: Int?
    public let requiereNombre: Bool?
    public let destino: DestinoGestion?
    public let paquete: String?
    public let motor: String?
    public let token: String?
    public let expiraEn: String?

    public var sePuedeConfirmar: Bool { bloqueos.isEmpty && token?.isEmpty == false }
}

public struct ModeloInventarioGestion: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    /// `nil`: no se pudo medir; `sinMedir` dice por qué.
    public let bytesTotal: Int64?
    public let bytesLiberables: Int64
    public let protegido: Bool
    /// Dónde están los pesos, también si quedan fuera de la biblioteca de Brida.
    public var ruta: String?
    /// Los pesos no están en la biblioteca: Brida los usa, pero no los mueve ni los borra.
    public var externo: Bool?
    public var sinMedir: MotivoSinMedir?
    /// Piezas que no están donde dice su configuración; el tamaño no las cuenta.
    public var faltan: [PiezaAuxiliar]?
}

/// Parte de un modelo que acompaña a sus pesos.
public enum PiezaAuxiliar: String, Codable, Sendable, Equatable, CaseIterable {
    case vision, borrador, otra

    public init(from decoder: any Decoder) throws {
        self = PiezaAuxiliar(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .otra
    }
}

/// Por qué no se conoce el tamaño de un modelo registrado.
public enum MotivoSinMedir: String, Codable, Sendable, Equatable, CaseIterable {
    case ausente, estructural
    case sinRespuesta = "sin_respuesta"
    case sinRuta = "sin_ruta"

    /// Un motivo que esta versión no conoce equivale a no saber dónde están los pesos.
    public init(from decoder: any Decoder) throws {
        self = MotivoSinMedir(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .sinRuta
    }
}

public struct VolumenGestion: Codable, Sendable, Equatable {
    public let ruta: String
    public let total: Int64?
    public let libre: Int64?
}

/// `gestion inventario`: total sin contar dos veces lo compartido y espacio del volumen.
public struct InventarioGestion: Codable, Sendable, Equatable {
    public let bytesTotal: Int64
    public let volumen: VolumenGestion
    public let modelos: [ModeloInventarioGestion]
    public let nota: String?

    public func modelo(_ id: String) -> ModeloInventarioGestion? { modelos.first { $0.id == id } }
}

public struct ArchivoTamanoGestion: Codable, Sendable, Equatable, Identifiable {
    public let ruta: String
    public let unidad: Int
    public let bytes: Int64
    public let rol: String
    public let compartido: Bool
    public var id: String { "\(unidad)/\(ruta)" }
}

public struct TamanoGestion: Codable, Sendable, Equatable {
    public let id: String
    public let bytesTotal: Int64
    public let bytesLiberables: Int64
    public let desglose: [String: Int64]
    public let archivosN: Int
    public let unidades: [UnidadGestion]
    public let excluidas: [ExcluidaGestion]
    public let archivos: [ArchivoTamanoGestion]
    public var ruta: String?
    public var externo: Bool?
    public var sinMedir: MotivoSinMedir?
    public var faltan: [PiezaAuxiliar]?
}

public struct EliminarGestion: Codable, Sendable, Equatable {
    public let id: String
    public let modo: String
    public let fase: String?
    public let reciclar: [String]?
    public let raiz: String?
    public let bytesLiberados: Int64?
    public let bytesLiberables: Int64?
    public let borradosN: Int?
    public let conservados: [String]?
    public let reciclados: [String]?
}

public struct TrabajoIniciadoGestion: Codable, Sendable, Equatable {
    public let id: String
    public let jobId: String
    public let tipo: String
}

public struct VerificarGestion: Codable, Sendable, Equatable {
    public let id: String
    public let estadoIntegridad: String
    public let problemas: [String]
    public let archivosN: Int
}

/// `trabajo estado <id> --json` de un trabajo de gestión.
public struct EstadoTrabajoGestion: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let jobId: String
    public let tipo: String
    public let estado: String
    public let paso: String?
    public let progreso: ProgresoTrabajo?
    public let cancelable: Bool
    public let idModelo: String?
    public let error: ErrorContrato

    public var terminal: Bool { esEstadoTerminal(estado) }

    /// Fracción 0…1 del progreso en bytes, si el backend ya la publicó.
    public var fraccion: Double? {
        guard let p = progreso, let hechos = p.hechos, let total = p.total, total > 0 else { return nil }
        return min(1, max(0, Double(hechos) / Double(total)))
    }
}

/// Entrada JSON de las órdenes de gestión (siempre con `version_contrato`).
public struct EntradaGestion: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public var operacion: String?
    public var id: String?
    public var modo: String?
    public var fase: String?
    public var destino: String?
    public var paquete: String?
    public var token: String?
    public var nombreConfirmado: String?

    public init(operacion: OperacionGestion? = nil, id: String? = nil, modo: ModoEliminarGestion? = nil,
                fase: String? = nil, destino: String? = nil, paquete: String? = nil, token: String? = nil,
                nombreConfirmado: String? = nil) {
        self.operacion = operacion?.rawValue
        self.id = id
        self.modo = modo?.rawValue
        self.fase = fase
        self.destino = destino
        self.paquete = paquete
        self.token = token
        self.nombreConfirmado = nombreConfirmado
    }

    enum CodingKeys: String, CodingKey {
        case operacion, id, modo, fase, destino, paquete, token
        case versionContrato = "version_contrato"
        case nombreConfirmado = "nombre_confirmado"
    }

    public func datosJSON() throws -> Data { try JSONEncoder().encode(self) }
}

/// Defensa en profundidad antes de reciclar: solo rutas absolutas, normalizadas y
/// estrictamente dentro de la raíz que declaró el backend.
public enum ReciclajeGestion {
    public static func rutasValidas(_ rutas: [String], raiz: String) -> [URL]? {
        let base = URL(fileURLWithPath: raiz).standardizedFileURL.path
        guard base.count > 1, base.hasPrefix("/") else { return nil }
        var urls: [URL] = []
        for ruta in rutas {
            guard ruta.hasPrefix("/"), !ruta.contains("\0"),
                  !ruta.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
            let normal = URL(fileURLWithPath: ruta).standardizedFileURL.path
            guard normal == ruta, normal.hasPrefix(base + "/") else { return nil }
            urls.append(URL(fileURLWithPath: normal))
        }
        return urls
    }
}
