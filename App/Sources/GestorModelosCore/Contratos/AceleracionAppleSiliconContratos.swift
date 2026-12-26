//
//  AceleracionAppleSiliconContratos.swift — contrato de `aceleracion-applesilicon`
//
//  Estado, preparación y resultado del complemento Apple Silicon de ComfyUI. El
//  backend decide compatibilidad, versión, licencia y si la acción puede hacerse;
//  la app solo pinta lo que informa. Un `error` es un dato válido del contrato.
//

import Foundation

public enum EstadoAceleracionAppleSilicon: String, Codable, Sendable, Equatable {
    case activa, desactivada
    case noCompatible = "no_compatible"
    case error

    public var titulo: String {
        switch self {
        case .activa: TextosZona02e.t("core.aceleracion-apple-silicon-contratos.activa")
        case .desactivada: TextosZona02e.t("core.aceleracion-apple-silicon-contratos.desactivada")
        case .noCompatible: TextosZona02e.t("core.aceleracion-apple-silicon-contratos.no-compatible")
        case .error: TextosZona02e.t("core.aceleracion-apple-silicon-contratos.error")
        }
    }
}

public enum SoporteAceleracionAppleSilicon: String, Codable, Sendable, Equatable {
    case compatible, experimental
    case noCompatible = "no_compatible"

    public var titulo: String {
        switch self {
        case .compatible: "Compatible"
        case .experimental: TextosZona02e.t("core.aceleracion-apple-silicon-contratos.soporte-experimental")
        case .noCompatible: TextosZona02e.t("core.aceleracion-apple-silicon-contratos.no-compatible")
        }
    }
}

public enum AccionAceleracionAppleSilicon: String, Codable, Sendable, Equatable, CaseIterable {
    case activar, desactivar
}

public struct ModosAproximadosAceleracion: Codable, Sendable, Equatable {
    public let cache: Bool
    public let atencionDispersa: Bool
    public let int8Atencion: Bool
    /// INT8 del paquete: fuera del perfil porque cambia el resultado de YuE. Opcional por compatibilidad.
    public let int8Ext: Bool?
    public let avisoInt8: String?
    public let detalle: String

    public enum CodingKeys: String, CodingKey {
        case cache, detalle
        case atencionDispersa = "atencion_dispersa"
        case int8Atencion = "int8_atencion"
        case int8Ext = "int8_ext"
        case avisoInt8 = "aviso_int8"
    }

    public var todosApagados: Bool { !cache && !atencionDispersa && !int8Atencion && !(int8Ext ?? false) }
}

/// Dependencia nativa del paquete, fijada por versión y SHA-256.
public struct DependenciaAceleracion: Codable, Sendable, Equatable {
    public let nombre: String
    public let version: String
    public let sha256: String

    public var texto: String { "\(nombre) \(version)" }
}

public struct AceleracionAppleSilicon: Codable, Sendable, Equatable {
    public let estado: EstadoAceleracionAppleSilicon
    public let soporte: SoporteAceleracionAppleSilicon
    public let chip: String
    public let macos: String
    public let macosMinimo: String
    public let commit: String
    public let version: String
    public let licencia: String
    public let licenciaURL: String
    public let repositorio: String
    public let instalada: Bool
    public let ruta: String
    public let runtime: String
    public let python: String
    public let torch: String?
    public let torchvision: String?
    public let torchMps: Bool?
    public let commitInstalado: String?
    public let respaldo: String?
    public let modosAproximados: ModosAproximadosAceleracion
    public let perfil: String?
    public let perfilDetalle: String?
    /// Resumen honesto del rendimiento medido (ganancia marginal en imagen; vídeo más lento).
    public let rendimiento: String?
    /// Siempre `false`: el complemento nace apagado y solo se instala por petición expresa.
    public let activadaPorDefecto: Bool?
    public let dependencias: [DependenciaAceleracion]?
    public let puedeActivar: Bool
    public let puedeDesactivar: Bool
    public let aviso: String?

    public enum CodingKeys: String, CodingKey {
        case estado, soporte, chip, macos, commit, version, licencia, repositorio,
             instalada, ruta, runtime, python, torch, torchvision, respaldo, aviso, perfil
        case macosMinimo = "macos_minimo"
        case licenciaURL = "licencia_url"
        case torchMps = "torch_mps"
        case commitInstalado = "commit_instalado"
        case modosAproximados = "modos_aproximados"
        case perfilDetalle = "perfil_detalle"
        case activadaPorDefecto = "activada_por_defecto"
        case rendimiento, dependencias
        case puedeActivar = "puede_activar"
        case puedeDesactivar = "puede_desactivar"
    }

    /// «2e388d9»: el commit fijado, sin la parte que no aporta.
    public var commitCorto: String {
        let limpio = commit.trimmingCharacters(in: .whitespacesAndNewlines)
        return limpio.count > 7 ? String(limpio.prefix(7)) : limpio
    }

    public var textoVersion: String { "\(version) · \(commitCorto)" }

    public var textoLicencia: String { TextosZona02e.t("core.aceleracion-apple-silicon-contratos.licencia-aparte", licencia) }

    public var estaActiva: Bool { estado == .activa }
    public var esCompatible: Bool { soporte == .compatible }
}

public struct RespuestaAceleracionAppleSilicon: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let aceleracion: AceleracionAppleSilicon?

    public enum CodingKeys: String, CodingKey {
        case estado, error, aceleracion
        case versionContrato = "version_contrato"
    }
}

public struct RedAceleracionAppleSilicon: Codable, Sendable, Equatable {
    public let usa: Bool
    public let proveedores: [String]
    public let detalle: String
}

public struct PreparacionAceleracionAppleSilicon: Codable, Sendable, Equatable {
    public let accion: AccionAceleracionAppleSilicon
    public let commit: String
    public let version: String
    public let licencia: String
    public let ruta: String
    public let runtime: String
    public let soporte: SoporteAceleracionAppleSilicon
    public let aviso: String?
    public let sinRed: Bool
    public let red: RedAceleracionAppleSilicon
    public let estadoActual: EstadoAceleracionAppleSilicon
    public let huella: String
    public let dependencias: [DependenciaAceleracion]?
    public let respaldo: String?

    public enum CodingKeys: String, CodingKey {
        case accion, commit, version, licencia, ruta, runtime, soporte, aviso, red, huella,
             dependencias, respaldo
        case sinRed = "sin_red"
        case estadoActual = "estado_actual"
    }

    public var esActivacion: Bool { accion == .activar }
}

public struct RespuestaPrepararAceleracionAppleSilicon: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let preparacion: PreparacionAceleracionAppleSilicon?

    public enum CodingKeys: String, CodingKey {
        case estado, error, preparacion
        case versionContrato = "version_contrato"
    }
}

public struct EntradaAceleracionAppleSilicon: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let accion: AccionAceleracionAppleSilicon
    public let huella: String?
    public let sinRed: Bool?

    public init(accion: AccionAceleracionAppleSilicon, huella: String? = nil,
                sinRed: Bool? = nil, versionContrato: Int = 1) {
        self.versionContrato = versionContrato
        self.accion = accion
        self.huella = huella
        self.sinRed = sinRed
    }

    public enum CodingKeys: String, CodingKey {
        case accion, huella
        case versionContrato = "version_contrato"
        case sinRed = "sin_red"
    }
}

public struct ResultadoAceleracionAppleSilicon: Codable, Sendable, Equatable {
    public let accion: AccionAceleracionAppleSilicon
    public let cambio: Bool
    public let mensaje: String
    public let commit: String?
    public let version: String?
    public let respaldo: String?
}

public struct RespuestaAplicarAceleracionAppleSilicon: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let resultado: ResultadoAceleracionAppleSilicon?
    public let aceleracion: AceleracionAppleSilicon?

    public enum CodingKeys: String, CodingKey {
        case estado, error, resultado, aceleracion
        case versionContrato = "version_contrato"
    }
}
