//
//  Novedades.swift — descubrimiento de motores y novedades de X
//
//  Lecturas de solo observación: el backend no instala nada ni descarga
//  nada. El estado «desconocido» (`estado` de canal, errores por fuente)
//  se conserva como está; nada se convierte en un veredicto falso.
//
import Foundation

public struct NovedadMotores: Codable, Sendable, Equatable {
    public let nombre: String
    public var repo: String?
    public var enlace: String?
    public var fuente: String?
    public var fecha: String?
    public var actualizado: String?
    public var resumen: String?
    public var estrellas: Int?
    public var yaGestionado: Bool?
    public var topics: [String]?
    public var categoria: String?
    public var categoriaMotivo: String?
    public var modalidades: [String]?

    public enum CodingKeys: String, CodingKey {
        case nombre, repo, enlace, fuente, fecha, actualizado, resumen, estrellas, modalidades
        case yaGestionado = "ya_gestionado"
        case topics
        case categoria
        case categoriaMotivo = "categoria_motivo"
    }
}

public struct RespuestaMotoresDescubrir: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let capturado: String?
    public let estado: String
    public let error: ErrorContrato
    public let fuentes: [String]
    public let novedades: [NovedadMotores]
    public let errores: [String]
    public let desdeCache: Bool
    public let porCategoria: [String: Int]
    public let red: RedDeclarada
    public let instala: Bool?
    public let aviso: String?
    public let proximoPermitido: String?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case capturado, estado, error, fuentes, novedades, errores, red
        case desdeCache = "desde_cache"
        case porCategoria = "por_categoria"
        case instala
        case aviso
        case proximoPermitido = "proximo_permitido"
    }
}

/// Un motor descubierto (`motores-integrados`): de dónde salió, cómo se verificó y en qué quedó.
public struct MotorIntegrado: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public var repo: String?
    public var enlace: String?
    /// `integrado`, `propuesto`, `probando`, `no_compatible`, `cuarentena` o `retirado`; otro valor se muestra tal cual.
    public let estado: String
    public var causa: String?
    public var version: String?
    public var licencia: String?
    public var verificacion: String?
    public var sha256: String?
    public var prueba: String?
    public let retirable: Bool
    /// Presente mientras un motor fuera del catálogo de confianza espera que la persona lo active.
    public var confirmacion: Pendiente?

    public struct Pendiente: Codable, Sendable, Equatable {
        public let requerida: Bool
        /// Huella de repositorio, versión y suma: lo que se firma al activar.
        public let huella: String
    }
}

public struct RespuestaMotoresIntegrados: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    /// Ausentes cuando el sobre trae un error.
    public var automatica: Bool?
    public var motores: [MotorIntegrado]?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, automatica, motores
    }
}

public struct CanalX: Codable, Sendable, Equatable {
    public let estado: String?
    public let verificado: Bool?
}

public struct ItemNovedadX: Codable, Sendable, Equatable {
    public let tipo: String?
    public let nombre: String?
    public let enlace: String?
    public let autor: String?
    public let fecha: String?
    public let resumen: String?
    public let procedencia: String?
    public let capturado: String?
    public let destino: DestinoNovedadX?
    /// Modalidad explícita de la consulta; nunca se sustituye por `tipo` (motor/modelo).
    public let modalidad: String?
    /// Motivo por el que la entrada no tiene destino (`enlace_no_guardado`, `repo_sin_verificar`).
    public let destinoMotivo: String?

    public enum CodingKeys: String, CodingKey {
        case tipo, nombre, enlace, autor, fecha, resumen, procedencia, capturado, destino, modalidad
        case destinoMotivo = "destino_motivo"
    }
}

/// Recuento de entradas con destino tipado y motivo de las que no lo tienen.
public struct ResumenDestinosX: Codable, Sendable, Equatable {
    public let total: Int
    public let conFicha: Int
    public let motivos: [String: Int]

    public enum CodingKeys: String, CodingKey {
        case total, motivos
        case conFicha = "con_ficha"
    }
}

/// Destino tipado y validado por el backend para abrir una ficha de catálogo.
public struct DestinoNovedadX: Codable, Sendable, Equatable {
    public let proveedor: String?
    public let identificador: String?
    public let version: String?
    public let url: String?
}

extension DestinoNovedadX {
    /// Entrada de `planificar` solo para HF o Civitai con identificador válido; GitHub es solo ficha,
    /// sin plan.
    public var entradaPlan: EntradaPlanCatalogo? {
        guard let identificador, !identificador.isEmpty else { return nil }
        switch proveedor {
        case "hf" where identificador.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]{0,95}/[A-Za-z0-9][A-Za-z0-9_.-]{0,95}$"#, options: .regularExpression) != nil:
            return .hf(repo: identificador, revision: nil, archivo: nil)
        case "civitai" where identificador.range(of: #"^[0-9]{1,20}$"#, options: .regularExpression) != nil:
            let version = version.flatMap {
                $0.range(of: #"^[0-9]{1,20}$"#, options: .regularExpression) == nil ? nil : $0
            }
            return .civitai(modelo: identificador, version: version, archivo: nil)
        default:
            return nil
        }
    }
}

public struct RespuestaNovedadesX: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let capturado: String?
    public let estado: String
    public let error: ErrorContrato
    public let canal: CanalX?
    public let consultas: [String]
    public let archivoConsultas: String?
    public let items: [ItemNovedadX]
    public let errores: [String]
    public let recogiendo: Bool
    public let ultimaRecogida: String?
    public let red: RedDeclarada
    public let aviso: String?
    public let proximoPermitido: String?
    public let catalogoMotores: [FichaCatalogoMotor]?
    public let catalogoVersion: Int?
    public let destinos: ResumenDestinosX?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case capturado, estado, error, canal, consultas, items, errores, recogiendo, red, destinos
        case archivoConsultas = "archivo_consultas"
        case ultimaRecogida = "ultima_recogida"
        case aviso
        case proximoPermitido = "proximo_permitido"
        case catalogoMotores = "catalogo_motores"
        case catalogoVersion = "catalogo_version"
    }
}
