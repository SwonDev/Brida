//
//  Planificar.swift — `modelos-control planificar <entrada> --json`
//

import Foundation

public enum EstadoPlan: String, Codable, Sendable, Equatable {
    case listo, requiereCuenta = "requiere_cuenta", noDisponible = "no_disponible", error
    /// ACE Music: los pesos de un motor exigen aceptar su licencia local; la ficha viaja en `licencia_pesos`.
    case requiereAceptacion = "requiere_aceptacion"
}

public enum PasoPlan: String, Codable, Sendable, Equatable {
    case descargar, verificar, instalarMotor = "instalar_motor", probar, alta
}

public struct PasoRequerido: Codable, Sendable, Equatable {
    public let id: PasoPlan
    public let requiereConfirmacion: Bool

    public enum CodingKeys: String, CodingKey {
        case id
        case requiereConfirmacion = "requiere_confirmacion"
    }
}

public struct EntradaPlan: Codable, Sendable, Equatable {
    public let origen: String
    @Requerido public var valor: String?
}

public struct ReferenciaHF: Codable, Sendable, Equatable {
    @Requerido public var repo: String?
    @Requerido public var revision: String?
    /// Archivo GGUF elegido: el backend lo devuelve como texto (null si se planea el repo entero).
    public var archivo: String?
}

public struct ReferenciaCivitai: Codable, Sendable, Equatable {
    @Requerido public var modeloId: String?
    @Requerido public var versionId: String?
    @Requerido public var air: String?

    public enum CodingKeys: String, CodingKey {
        case air
        case modeloId = "modelo_id"
        case versionId = "version_id"
    }
}

public struct ReferenciasPlan: Codable, Sendable, Equatable {
    @Requerido public var hf: ReferenciaHF?
    @Requerido public var civitai: ReferenciaCivitai?
}

/// Identificador que el backend envía como texto (Hugging Face) o como número
/// (id de archivo de Civitai). La clave sigue siendo obligatoria; el valor, texto.
@propertyWrapper
public struct RequeridoIdFlexible: Codable, Sendable, Equatable {
    public var wrappedValue: String?

    public init(wrappedValue: String?) { self.wrappedValue = wrappedValue }

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.singleValueContainer()
        if contenedor.decodeNil() {
            wrappedValue = nil
        } else if let texto = try? contenedor.decode(String.self) {
            wrappedValue = texto
        } else if let entero = try? contenedor.decode(Int.self) {
            wrappedValue = String(entero)
        } else {
            throw DecodingError.typeMismatch(
                String.self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "id: se esperaba texto o entero"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        try contenedor.encode(wrappedValue)
    }
}

public struct ArchivoPlan: Codable, Sendable, Equatable {
    @RequeridoIdFlexible public var id: String?
    public let nombre: String
    @Requerido public var ruta: String?
    @Requerido public var formato: String?
    @Requerido public var cuantizacion: String?
    @Requerido public var bytes: Int?
    @Requerido public var sha256: String?
    @Requerido public var pickleScan: String?
    @Requerido public var virusScan: String?
    @Requerido public var principal: Bool?

    public enum CodingKeys: String, CodingKey {
        case id, nombre, ruta, formato, cuantizacion, bytes, sha256, principal
        case pickleScan = "pickle_scan"
        case virusScan = "virus_scan"
    }
}

public struct LicenciaHF: Codable, Sendable, Equatable {
    @Requerido public var id: String?
    @Requerido public var fuente: String?
}

public struct PermisosCivitai: Codable, Sendable, Equatable {
    @Requerido public var allowNoCredit: Bool?
    /// Array en entrada y salida: un string singular se rechaza.
    public let allowCommercialUse: [String]
    @Requerido public var allowDerivatives: Bool?
    @Requerido public var allowDifferentLicense: Bool?
    @Tolerante public var matriz: MatrizPermisosCivitai? = nil

    public enum CodingKeys: String, CodingKey {
        case allowNoCredit = "allow_no_credit"
        case allowCommercialUse = "allow_commercial_use"
        case allowDerivatives = "allow_derivatives"
        case allowDifferentLicense = "allow_different_license"
        case matriz
    }
}

/// Matriz de permisos, con `nil` reservado para «No indicado».
public struct MatrizPermisosCivitai: Codable, Sendable, Equatable {
    public let venderImagenes: Bool?
    public let serviciosDePago: Bool?
    public let enCivitai: Bool?
    public let venderModelo: Bool?
    public let alguno: Bool?
    public let sinCredito: Bool?
    public let derivados: Bool?
    public let licenciaDistinta: Bool?

    public enum CodingKeys: String, CodingKey {
        case venderImagenes = "vender_imagenes"
        case serviciosDePago = "servicios_de_pago"
        case enCivitai = "en_civitai"
        case venderModelo = "vender_modelo"
        case alguno, derivados
        case sinCredito = "sin_credito"
        case licenciaDistinta = "licencia_distinta"
    }
}

/// Metadatos que `planificar` escribirá en el sidecar al completar la descarga.
public struct SidecarPlan: Codable, Sendable, Equatable {
    @Tolerante public var ruta: String? = nil
    @Tolerante public var fuente: String? = nil
    @Tolerante public var modeloId: String? = nil
    @Tolerante public var versionId: String? = nil
    @ListaTolerante public var palabrasEntrenadas: [String]? = nil
    @Tolerante public var sha256: String? = nil
    @Tolerante public var base: String? = nil
    @Tolerante public var archivo: String? = nil
    @Tolerante public var repo: String? = nil
    @Tolerante public var revision: String? = nil

    public enum CodingKeys: String, CodingKey {
        case ruta, fuente, base, archivo, repo, revision, sha256
        case modeloId = "modelo_id"
        case versionId = "version_id"
        case palabrasEntrenadas = "palabras_entrenadas"
    }

    public init(ruta: String? = nil, fuente: String? = nil, modeloId: String? = nil,
                versionId: String? = nil, palabrasEntrenadas: [String]? = nil,
                sha256: String? = nil, base: String? = nil, archivo: String? = nil,
                repo: String? = nil, revision: String? = nil) {
        _ruta = Tolerante(wrappedValue: ruta)
        _fuente = Tolerante(wrappedValue: fuente)
        _modeloId = Tolerante(wrappedValue: modeloId)
        _versionId = Tolerante(wrappedValue: versionId)
        _palabrasEntrenadas = ListaTolerante(wrappedValue: palabrasEntrenadas)
        _sha256 = Tolerante(wrappedValue: sha256)
        _base = Tolerante(wrappedValue: base)
        _archivo = Tolerante(wrappedValue: archivo)
        _repo = Tolerante(wrappedValue: repo)
        _revision = Tolerante(wrappedValue: revision)
    }
}

public struct AccesoPlan: Codable, Sendable, Equatable {
    public let gated: GatedHF
    @Requerido public var availability: String?
    @Requerido public var requireAuth: Bool?
    @Requerido public var earlyAccessEndsAt: String?

    public enum CodingKeys: String, CodingKey {
        case gated, availability
        case requireAuth = "require_auth"
        case earlyAccessEndsAt = "early_access_ends_at"
    }
}

public struct DestinoPlan: Codable, Sendable, Equatable {
    @Requerido public var ruta: String?
    @Requerido public var volumenMontado: Bool?
    @Requerido public var bytesNecesarios: Int?
    @Requerido public var bytesDisponibles: Int?

    public enum CodingKeys: String, CodingKey {
        case ruta
        case volumenMontado = "volumen_montado"
        case bytesNecesarios = "bytes_necesarios"
        case bytesDisponibles = "bytes_disponibles"
    }
}

public struct MotorPlan: Codable, Sendable, Equatable {
    @Requerido public var id: String?
    @Requerido public var version: String?
    @Requerido public var instalado: Bool?
    /// Aditivo: si el gestor puede instalarlo y, si no, por qué.
    @Tolerante public var instalable: Bool? = nil
    @Tolerante public var motivo: String? = nil
    /// Modalidad declarada del motor; en un plan sin motor, `nil`.
    @Tolerante public var modalidad: String? = nil
}

public struct CompatibilidadPlan: Codable, Sendable, Equatable {
    /// `null` significa «desconocido»; nunca se convierte en «no cabe».
    @Requerido public var cabeAhora: Bool?
    @Requerido public var motivo: String?
    @Requerido public var memoriaGib: Double?
    @Requerido public var contexto: Int?
    @Requerido public var tokS: Double?
    @Requerido public var kvKib: Int?
    @Requerido public var kvFuente: String?
    /// Velocidad a la profundidad de referencia y nivel alcanzado. Claves
    /// aditivas: ausentes en los planes anteriores al bloque 3.
    public var tokSRef: Double?
    public var profundidadRef: Int?
    public var nivel: String?

    public enum CodingKeys: String, CodingKey {
        case motivo, contexto, nivel
        case cabeAhora = "cabe_ahora"
        case memoriaGib = "memoria_gib"
        case tokS = "tok_s"
        case tokSRef = "tok_s_ref"
        case profundidadRef = "profundidad_ref"
        case kvKib = "kv_kib"
        case kvFuente = "kv_fuente"
    }
}
