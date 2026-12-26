//
//  Componentes.swift — resolver y descarga agrupada de componentes del Estudio.
//

import Foundation

public enum EstadoComponentes: String, Codable, Sendable, Equatable {
    case completo, preparado, sinPlantilla = "sin_plantilla", sinFlujo = "sin_flujo"
    case desconocido, aceptado, parcial, error
    case desconocidoFuturo

    public init(from decoder: Decoder) throws {
        let valor = try decoder.singleValueContainer().decode(String.self)
        self = EstadoComponentes(rawValue: valor) ?? .desconocidoFuturo
    }
}

/// Requisito resuelto por `componentes`. Una equivalencia instalada procede del
/// detector de cabeceras de ComfyUI y se conserva como evidencia, nunca se
/// adivina.
public struct ComponenteGeneracion: Codable, Sendable, Equatable, Identifiable {
    public let rol: String?
    public let carpeta: String?
    public let nombre: String?
    public let instalado: String?
    public let equivalente: Bool?
    public let equivalenteInstalado: String?
    public let motivo: String?
    public let repo: String?
    public let ruta: String?
    public let rama: String?
    public let flujo: String?
    public let bytes: Int64?

    public var id: String { [carpeta, nombre, rol].compactMap { $0 }.joined(separator: "/") }

    public enum CodingKeys: String, CodingKey {
        case rol, carpeta, nombre, instalado, equivalente, motivo, repo, ruta, rama, flujo, bytes
        case equivalenteInstalado = "equivalente_instalado"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rol = try? c.decodeIfPresent(String.self, forKey: .rol)
        carpeta = try? c.decodeIfPresent(String.self, forKey: .carpeta)
        nombre = try? c.decodeIfPresent(String.self, forKey: .nombre)
        instalado = try? c.decodeIfPresent(String.self, forKey: .instalado)
        equivalente = try? c.decodeIfPresent(Bool.self, forKey: .equivalente)
        equivalenteInstalado = try? c.decodeIfPresent(String.self, forKey: .equivalenteInstalado)
        motivo = try? c.decodeIfPresent(String.self, forKey: .motivo)
        repo = try? c.decodeIfPresent(String.self, forKey: .repo)
        ruta = try? c.decodeIfPresent(String.self, forKey: .ruta)
        rama = try? c.decodeIfPresent(String.self, forKey: .rama)
        flujo = try? c.decodeIfPresent(String.self, forKey: .flujo)
        bytes = try? c.decodeIfPresent(Int64.self, forKey: .bytes)
    }
}

public struct PlanComponente: Codable, Sendable, Equatable, Identifiable {
    public let planId: String
    public let huella: String
    public let repo: String?
    public let archivo: String?
    public let carpeta: String?
    public let revision: String?
    public let bytes: Int64
    public let sha256: String?

    public var id: String { planId }

    public enum CodingKeys: String, CodingKey {
        case repo, archivo, carpeta, revision, bytes, sha256
        case planId = "plan_id"
        case huella
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        planId = try c.decode(String.self, forKey: .planId)
        huella = (try? c.decode(String.self, forKey: .huella)) ?? ""
        repo = try? c.decodeIfPresent(String.self, forKey: .repo)
        archivo = try? c.decodeIfPresent(String.self, forKey: .archivo)
        carpeta = try? c.decodeIfPresent(String.self, forKey: .carpeta)
        revision = try? c.decodeIfPresent(String.self, forKey: .revision)
        bytes = (try? c.decode(Int64.self, forKey: .bytes)) ?? 0
        sha256 = try? c.decodeIfPresent(String.self, forKey: .sha256)
    }
}

public struct TrabajoComponente: Codable, Sendable, Equatable, Identifiable {
    public let planId: String?
    public let jobId: String?
    public let archivo: String?
    public let error: ErrorContrato

    public var id: String { jobId ?? planId ?? archivo ?? "trabajo-sin-id" }

    public enum CodingKeys: String, CodingKey {
        case archivo, error
        case planId = "plan_id"
        case jobId = "job_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        planId = try? c.decodeIfPresent(String.self, forKey: .planId)
        jobId = try? c.decodeIfPresent(String.self, forKey: .jobId)
        archivo = try? c.decodeIfPresent(String.self, forKey: .archivo)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
    }
}

public struct ConfirmacionPreparadaComponentes: Decodable, Sendable, Equatable {
    public let requerida: Bool
    public let huella: String?
    public let confirmado: Bool?
}

public struct RespuestaComponentes: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: EstadoComponentes
    public let modelo: String?
    public let clase: String?
    public let modo: String?
    public let flujo: String?
    public let exacto: Bool?
    public let necesarios: [ComponenteGeneracion]
    public let faltan: [ComponenteGeneracion]
    public let planes: [PlanComponente]
    public let bytes: Int64
    public let grupoId: String?
    public let plantillas: [String]
    public let trabajos: [TrabajoComponente]
    public let motivo: String?
    public let confirmacion: ConfirmacionPreparadaComponentes?
    public let error: ErrorContrato
    /// Solo en un lote: qué se descarga y con qué condiciones.
    public let titulo: String?
    public let condiciones: [CondicionLote]
    /// Algo que conviene saber antes de descargar, ya redactado: por ejemplo, que la memoria no alcanza.
    public let aviso: String?
    /// Solo en un lote: el motor que usa esos pesos y aún no está instalado.
    public let motorFalta: String?

    private enum CodingKeys: String, CodingKey {
        case estado, modelo, clase, modo, flujo, exacto, necesarios, faltan, planes, bytes, plantillas, trabajos
        case motivo, confirmacion, error, titulo, condiciones, aviso
        case versionContrato = "version_contrato"
        case grupoId = "grupo_id"
        case motorFalta = "motor_falta"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        motorFalta = try? c.decodeIfPresent(String.self, forKey: .motorFalta)
        versionContrato = (try? c.decode(VersionContrato.self, forKey: .versionContrato)) ?? VersionContrato()
        estado = (try? c.decode(EstadoComponentes.self, forKey: .estado)) ?? .desconocidoFuturo
        modelo = try? c.decodeIfPresent(String.self, forKey: .modelo)
        clase = try? c.decodeIfPresent(String.self, forKey: .clase)
        modo = try? c.decodeIfPresent(String.self, forKey: .modo)
        flujo = try? c.decodeIfPresent(String.self, forKey: .flujo)
        exacto = try? c.decodeIfPresent(Bool.self, forKey: .exacto)
        necesarios = (try? c.decodeIfPresent([ComponenteGeneracion].self, forKey: .necesarios)) ?? []
        faltan = (try? c.decodeIfPresent([ComponenteGeneracion].self, forKey: .faltan)) ?? []
        planes = (try? c.decodeIfPresent([PlanComponente].self, forKey: .planes)) ?? []
        bytes = (try? c.decodeIfPresent(Int64.self, forKey: .bytes)) ?? 0
        grupoId = try? c.decodeIfPresent(String.self, forKey: .grupoId)
        plantillas = (try? c.decodeIfPresent([String].self, forKey: .plantillas)) ?? []
        trabajos = (try? c.decodeIfPresent([TrabajoComponente].self, forKey: .trabajos)) ?? []
        motivo = try? c.decodeIfPresent(String.self, forKey: .motivo)
        confirmacion = try? c.decodeIfPresent(ConfirmacionPreparadaComponentes.self, forKey: .confirmacion)
        titulo = try c.decodeIfPresent(String.self, forKey: .titulo)
        condiciones = try c.decodeIfPresent([CondicionLote].self, forKey: .condiciones) ?? []
        aviso = try c.decodeIfPresent(String.self, forKey: .aviso)
        error = (try? c.decode(ErrorContrato.self, forKey: .error)) ?? .ninguno
    }
}

/// Primera llamada `componentes`: resolver requisitos y preparar un
/// `planificar` por archivo.
public struct EntradaResolverComponentes: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let modelo: String
    public let plantilla: PlantillaGenerar?

    public init(modelo: String, plantilla: PlantillaGenerar?) {
        self.modelo = modelo
        self.plantilla = plantilla
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case modelo, plantilla
    }
}

/// Segunda llamada `componentes`: una firma autoriza el grupo completo de
/// planes.
public struct EntradaConfirmarComponentes: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let grupoId: String
    public let confirmacion: Confirmacion

    public struct Confirmacion: Encodable, Sendable, Equatable {
        public let requerida = true
        public let huella: String
        public let confirmado = true
        public let firma: DatosFirmaBrida

        public init(huella: String, firma: DatosFirmaBrida) {
            self.huella = huella
            self.firma = firma
        }
    }

    public init(grupoId: String, huella: String, firma: DatosFirmaBrida) {
        self.grupoId = grupoId
        confirmacion = Confirmacion(huella: huella, firma: firma)
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case grupoId = "grupo_id"
        case confirmacion
    }
}
