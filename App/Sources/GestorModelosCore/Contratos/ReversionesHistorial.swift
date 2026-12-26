//
//  ReversionesHistorial.swift — datos cerrados de las reversiones del historial
//

import Foundation

/// Descripción de una reversión publicada por `historial-operaciones`. Acepta
/// tanto el booleano histórico como el objeto enriquecido.
public struct ReversionHistorial: Codable, Sendable, Equatable {
    public let verbo: String?
    public let requiereConfirmacion: Bool?
    public let entrada: EntradaReversionHistorial?
    public let argumentos: [String]?
    public let descripcion: String?
    public let estado: String?
    public let error: ErrorReversionHistorial?

    private enum CodingKeys: String, CodingKey {
        case verbo, entrada, argumentos, descripcion, estado, error
        case requiereConfirmacion = "requiere_confirmacion"
    }

    public init(verbo: String? = nil, requiereConfirmacion: Bool? = nil,
                entrada: EntradaReversionHistorial? = nil, argumentos: [String]? = nil,
                descripcion: String? = nil, estado: String? = nil,
                error: ErrorReversionHistorial? = nil) {
        self.verbo = verbo
        self.requiereConfirmacion = requiereConfirmacion
        self.entrada = entrada
        self.argumentos = argumentos
        self.descripcion = descripcion
        self.estado = estado
        self.error = error
    }
}

public struct EntradaReversionHistorial: Codable, Sendable, Equatable {
    public let versionContrato: Int?
    public let motor: String?
    public let modeloId: String?
    public let operacionId: String?
    public let jobId: String?
    public let confirmacion: HuellaReversionHistorial?

    private enum CodingKeys: String, CodingKey {
        case motor
        case versionContrato = "version_contrato"
        case modeloId = "modelo_id"
        case operacionId = "operacion_id"
        case jobId = "job_id"
        case confirmacion
    }

    public init(versionContrato: Int? = nil, motor: String? = nil, modeloId: String? = nil,
                operacionId: String? = nil, jobId: String? = nil,
                confirmacion: HuellaReversionHistorial? = nil) {
        self.versionContrato = versionContrato
        self.motor = motor
        self.modeloId = modeloId
        self.operacionId = operacionId
        self.jobId = jobId
        self.confirmacion = confirmacion
    }
}

public struct HuellaReversionHistorial: Codable, Sendable, Equatable {
    public let huella: String?
    public init(huella: String? = nil) { self.huella = huella }
}

public struct ErrorReversionHistorial: Codable, Sendable, Equatable {
    public let codigo: String?
    public let mensaje: String?
    public init(codigo: String? = nil, mensaje: String? = nil) {
        self.codigo = codigo
        self.mensaje = mensaje
    }
}

public struct ElementoReversionHistorial: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let tipo: String?
    public let bytes: Int64?
    public let motivo: String?

    public init(id: String, tipo: String? = nil, bytes: Int64? = nil, motivo: String? = nil) {
        self.id = id
        self.tipo = tipo
        self.bytes = bytes
        self.motivo = motivo
    }
}

/// Respuesta común a preparar/ejecutar una reversión. Los campos son opcionales
/// porque cada verbo `motor instalar`, `actualizar-modelo`, `limpieza` y
/// `autopiloto` publica solo los suyos.
public struct RespuestaReversionHistorial: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let jobId: String?
    public let de: String?
    public let a: String?
    public let motor: String?
    public let modeloId: String?
    public let operacionId: String?
    public let efectos: [String]
    public let cambios: [String]
    public let confirmacion: HuellaReversionHistorial?
    public let elementos: [ElementoReversionHistorial]
    public let noRestaurables: [ElementoReversionHistorial]
    public let restaurados: [String]
    public let fallos: [ElementoReversionHistorial]
    public let motores: [String: String]?
    public let bytes: Int64?
    public let error: ErrorReversionHistorial?

    public var huella: String? { confirmacion?.huella }

    public init(versionContrato: VersionContrato = VersionContrato(), estado: String,
                jobId: String? = nil, de: String? = nil, a: String? = nil, motor: String? = nil,
                modeloId: String? = nil, operacionId: String? = nil, efectos: [String] = [],
                cambios: [String] = [], confirmacion: HuellaReversionHistorial? = nil,
                elementos: [ElementoReversionHistorial] = [], noRestaurables: [ElementoReversionHistorial] = [],
                restaurados: [String] = [], fallos: [ElementoReversionHistorial] = [],
                motores: [String: String]? = nil, bytes: Int64? = nil,
                error: ErrorReversionHistorial? = nil) {
        self.versionContrato = versionContrato
        self.estado = estado
        self.jobId = jobId
        self.de = de
        self.a = a
        self.motor = motor
        self.modeloId = modeloId
        self.operacionId = operacionId
        self.efectos = efectos
        self.cambios = cambios
        self.confirmacion = confirmacion
        self.elementos = elementos
        self.noRestaurables = noRestaurables
        self.restaurados = restaurados
        self.fallos = fallos
        self.motores = motores
        self.bytes = bytes
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case estado, de, a, motor, efectos, cambios, elementos, bytes, error, motores, restaurados, fallos
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case modeloId = "modelo_id"
        case operacionId = "operacion_id"
        case noRestaurables = "no_restaurables"
        case confirmacion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(VersionContrato.self, forKey: .versionContrato)) ?? VersionContrato()
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "error"
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        de = try? c.decodeIfPresent(String.self, forKey: .de)
        a = try? c.decodeIfPresent(String.self, forKey: .a)
        motor = try? c.decodeIfPresent(String.self, forKey: .motor)
        modeloId = try? c.decodeIfPresent(String.self, forKey: .modeloId)
        operacionId = try? c.decodeIfPresent(String.self, forKey: .operacionId)
        efectos = (try? c.decodeIfPresent([String].self, forKey: .efectos)) ?? []
        cambios = (try? c.decodeIfPresent([String].self, forKey: .cambios)) ?? []
        confirmacion = try? c.decodeIfPresent(HuellaReversionHistorial.self, forKey: .confirmacion)
        elementos = (try? c.decodeIfPresent([ElementoReversionHistorial].self, forKey: .elementos)) ?? []
        noRestaurables = (try? c.decodeIfPresent([ElementoReversionHistorial].self, forKey: .noRestaurables)) ?? []
        restaurados = (try? c.decodeIfPresent([String].self, forKey: .restaurados)) ?? []
        fallos = (try? c.decodeIfPresent([ElementoReversionHistorial].self, forKey: .fallos)) ?? []
        motores = try? c.decodeIfPresent([String: String].self, forKey: .motores)
        bytes = try? c.decodeIfPresent(Int64.self, forKey: .bytes)
        error = try? c.decodeIfPresent(ErrorReversionHistorial.self, forKey: .error)
    }
}

/// Cuerpo firmado común a los tres verbos de reversión que aceptan stdin.
public struct EntradaConfirmarReversionHistorial: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let motor: String?
    public let modeloId: String?
    public let operacionId: String?
    public let jobId: String?
    public let confirmacion: Confirmacion

    public struct Confirmacion: Encodable, Sendable, Equatable {
        public let confirmado = true
        public let huella: String
        public let firma: DatosFirmaBrida
        public init(huella: String, firma: DatosFirmaBrida) {
            self.huella = huella
            self.firma = firma
        }
        private enum CodingKeys: String, CodingKey { case confirmado, huella, firma }
    }

    public init(motor: String? = nil, modeloId: String? = nil, operacionId: String? = nil,
                jobId: String? = nil, huella: String, firma: DatosFirmaBrida) {
        self.motor = motor
        self.modeloId = modeloId
        self.operacionId = operacionId
        self.jobId = jobId
        self.confirmacion = Confirmacion(huella: huella, firma: firma)
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case motor, confirmacion
        case modeloId = "modelo_id"
        case operacionId = "operacion_id"
        case jobId = "job_id"
    }
}

