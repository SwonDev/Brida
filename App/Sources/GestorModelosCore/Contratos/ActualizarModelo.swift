//
//  ActualizarModelo.swift — aplicar una actualización con huella
//
//  El backend prepara el plan sin descargar nada y ofrece la huella; con la
//  confirmación ligada a esa huella acepta el trabajo. Nada de esto se ejecuta
//  sin huella: la app no lanza actualizaciones ni borrados por sí misma.
//
//  `estado` en la preparación es «preparado» o «error»; en borrado, «preparado» /
//  «borrado» / «error». Los errores del backend se conservan tal cual.
//
import Foundation

/// Archivos del plan: HF lista por ruta; Civitai por nombre.
public struct ArchivoActualizacion: Codable, Sendable, Equatable {
    public let nombre: String?
    public let bytes: Int?
    public let sha256: String?
    public let reutilizado: Bool?
}

/// Lo de/a: HF {revision} o Civitai {version_id}.
public struct DeActualizacion: Codable, Sendable, Equatable {
    public var revision: String?
    public var versionId: Int?

    enum CodingKeys: String, CodingKey {
        case revision
        case versionId = "version_id"
    }
}

public struct AActualizacion: Codable, Sendable, Equatable {
    public var revision: String?
    public var versionId: Int?

    enum CodingKeys: String, CodingKey {
        case revision
        case versionId = "version_id"
    }
}

public struct PlanActualizacion: Codable, Sendable, Equatable {
    public let modeloId: String
    public let origen: String?
    public let repo: String?
    public let de: DeActualizacion
    public let a: AActualizacion
    public let archivos: [ArchivoActualizacion]
    public let bytesADescargar: Int?
    public let destino: String?
    public let cabeAhora: Bool?
    public let motivoMemoria: String?

    enum CodingKeys: String, CodingKey {
        case modeloId = "modelo_id"
        case origen, repo, de, a, archivos, destino
        case bytesADescargar = "bytes_a_descargar"
        case cabeAhora = "cabe_ahora"
        case motivoMemoria = "motivo_memoria"
    }
}

public struct ConservaActualizacion: Codable, Sendable, Equatable {
    public let contexto: Int?
    public let motorElegido: String?
    public let ajustes: [String]

    enum CodingKeys: String, CodingKey {
        case contexto
        case motorElegido = "motor_elegido"
        case ajustes
    }
}

public struct AnteriorActualizacion: Codable, Sendable, Equatable {
    public var revision: String?
    public var versionId: Int?
    public var ruta: String?
    public var bytes: Int?
    public var borrable: Bool?
    public var huellaBorrado: String?

    enum CodingKeys: String, CodingKey {
        case revision, ruta, bytes, borrable
        case versionId = "version_id"
        case huellaBorrado = "huella_borrado"
    }
}

/// Respuesta de la preparación de «actualizar-modelo».
public struct RespuestaActualizarModelo: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let plan: PlanActualizacion?
    public let conserva: ConservaActualizacion?
    public let anterior: AnteriorActualizacion?
    public let efectos: [String]?
    public let confirmacion: DatosConfirmacionHuella?
    public let propagacion: Propagacion?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, plan, conserva, anterior, efectos, confirmacion, propagacion
    }
}

/// Datos del borrado: acciones y bytes liberados.
public struct BorradoAnterior: Codable, Sendable, Equatable {
    public let rutas: [String]
    public let bytesLiberados: Int?

    enum CodingKeys: String, CodingKey {
        case rutas
        case bytesLiberados = "bytes_liberados"
    }
}

/// Respuesta de «actualizar-modelo borrar-anterior» (solo con confirmación).
public struct RespuestaBorrarAnterior: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let modeloId: String?
    public let anterior: AnteriorActualizacion?
    public let confirmacion: DatosConfirmacionHuella?
    public let borrado: BorradoAnterior?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, modeloId = "modelo_id", anterior, confirmacion, borrado
    }
}

/// Cuerpo de stdin de «actualizar-modelo» (preparar o ejecutar).
public struct EntradaActualizarModelo: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let modeloId: String
    public let confirmacion: DatosConfirmacionHuella?

    public init(modeloId: String, huella: String? = nil, confirmado: Bool = false,
                firma: DatosFirmaBrida? = nil) {
        self.modeloId = modeloId
        self.confirmacion = huella.map {
            DatosConfirmacionHuella(huella: $0, confirmado: confirmado, firma: firma)
        }
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case modeloId = "modelo_id"
        case confirmacion
    }

    public func datosJSON() throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(self)
    }
}

/// Cuerpo de stdin de «actualizar-modelo borrar-anterior».
public struct EntradaBorrarAnterior: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let modeloId: String
    public let revision: String?
    public let versionId: Int?
    public let confirmacion: DatosConfirmacionHuella?

    public init(modeloId: String, revision: String? = nil, versionId: Int? = nil,
                huella: String? = nil, confirmado: Bool = false, firma: DatosFirmaBrida? = nil) {
        self.modeloId = modeloId
        self.revision = revision
        self.versionId = versionId
        self.confirmacion = huella.map {
            DatosConfirmacionHuella(huella: $0, confirmado: confirmado, firma: firma)
        }
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case modeloId = "modelo_id"
        case revision
        case versionId = "version_id"
        case confirmacion
    }

    public func datosJSON() throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(self)
    }
}
