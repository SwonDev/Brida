//
//  Limpieza.swift — preparación y ejecución de limpieza
//
//  La preparación solo inspecciona: devuelve los elementos, los bytes antes y
//  recuperables, la estimación de bytes después y, con una selección válida,
//  la huella que liga la confirmación. La ejecución exige esa huella y, fuera
//  de las pruebas, es una acción destructiva: la app no la lanza sola.
//
import Foundation

public struct ElementoLimpiezaContrato: Codable, Sendable, Equatable {
    public let id: String
    public let tipo: String
    public let ruta: String
    public let bytes: Int?
    public let riesgo: String?
    public let motivo: String?
    public let ejecutable: Bool
    public let motivoNoEjecutable: String?
    public let conserva: String?
    public let modeloId: String?
    /// Cómo se llama para la persona; sin él se enseña el modelo o la ruta.
    @Tolerante public var nombre: String? = nil
    /// Segundos desde 1970; ausente si no consta.
    @Tolerante public var ultimoUso: Double? = nil
    /// Qué deja de haber al quitarlo.
    @Tolerante public var pierde: String? = nil
    /// Cómo se vuelve a tener: `solo` (se rehace al usarlo), `papelera`, `descarga` o `no`.
    @Tolerante public var recuperable: String? = nil
    @Tolerante public var motor: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, tipo, ruta, bytes, riesgo, motivo, ejecutable, conserva, nombre, pierde, recuperable, motor
        case ultimoUso = "ultimo_uso"
        case motivoNoEjecutable = "motivo_no_ejecutable"
        case modeloId = "modelo_id"
    }
}

public struct VolumenLimpieza: Codable, Sendable, Equatable {
    public let volumenUsado: Int?
    public let volumenLibre: Int?

    enum CodingKeys: String, CodingKey {
        case volumenUsado = "volumen_usado"
        case volumenLibre = "volumen_libre"
    }
}

public struct SeleccionLimpieza: Codable, Sendable, Equatable {
    public let ids: [String]
    public let bytes: Int?
    /// Lo elegido, y qué va a pasar con ello, en palabras.
    @Tolerante public var elementos: [ElementoLimpiezaContrato]? = nil
    @Tolerante public var destino: String? = nil
}

/// Respuesta de `limpieza preparar --json-stdin`.
public struct RespuestaLimpiezaPreparar: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let elementos: [ElementoLimpiezaContrato]
    public let red: RedDeclarada
    public let leeLlavero: Bool
    public let bytesAntes: VolumenLimpieza?
    public let bytesRecuperables: Int?
    public let papelera: Bool?
    public let bytesDespuesEstimado: Int?
    public let seleccion: SeleccionLimpieza?
    public let confirmacion: DatosConfirmacionHuella?
    public let seleccionInvalida: [String]?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, elementos, red, papelera
        case leeLlavero = "lee_llavero"
        case bytesAntes = "bytes_antes"
        case bytesRecuperables = "bytes_recuperables"
        case bytesDespuesEstimado = "bytes_despues_estimado"
        case seleccion
        case confirmacion
        case seleccionInvalida = "seleccion_invalida"
    }
}

public struct BorradoLimpieza: Codable, Sendable, Equatable {
    public let id: String
    public let tipo: String
    public let ruta: String
    public let bytes: Int?
    public let papelera: String?
    @Tolerante public var nombre: String? = nil
}

public struct OmisionLimpieza: Codable, Sendable, Equatable {
    public let id: String
    public let motivo: String
    @Tolerante public var nombre: String? = nil
}

/// Respuesta de `limpieza ejecutar --json-stdin`.
public struct RespuestaLimpiezaEjecutar: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let modo: String?
    public let bytesAntes: VolumenLimpieza?
    public let bytesDespues: VolumenLimpieza?
    public let liberados: Int?
    public let enPapelera: Int?
    public let borrados: [BorradoLimpieza]?
    public let omitidos: [OmisionLimpieza]?
    /// Lo que estaba en uso: queda apuntado y se quita solo en cuanto se apague.
    @Tolerante public var esperan: [BorradoLimpieza]? = nil
    public let confirmacion: DatosConfirmacionHuella?
    public let propagacion: Propagacion?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, modo, borrados, omitidos, esperan, confirmacion, propagacion
        case bytesAntes = "bytes_antes"
        case bytesDespues = "bytes_despues"
        case liberados
        case enPapelera = "en_papelera"
    }
}

/// Cuerpo de stdin de `limpieza preparar|ejecutar --json-stdin`.
/// `seleccion` con ids de 16 hex; `incluir_huerfanos` conserva el valor tal cual. Con `repos`, solo esos repositorios.
public struct EntradaLimpieza: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let tipos: [String]?
    public let diasSinUso: Int?
    public let incluirHuerfanos: Bool?
    public let seleccion: [String]?
    public let repos: [String]?
    public let confirmacion: DatosConfirmacionHuella?

    public init(tipos: [String]? = nil, diasSinUso: Int? = nil,
                incluirHuerfanos: Bool? = nil, seleccion: [String]? = nil, repos: [String]? = nil,
                huella: String? = nil, confirmado: Bool = false, firma: DatosFirmaBrida? = nil) {
        self.tipos = tipos
        self.diasSinUso = diasSinUso
        self.incluirHuerfanos = incluirHuerfanos
        self.seleccion = seleccion?.isEmpty == true ? nil : seleccion
        self.repos = repos
        self.confirmacion = huella.map {
            DatosConfirmacionHuella(huella: $0, confirmado: confirmado, firma: firma)
        }
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case tipos
        case diasSinUso = "dias_sin_uso"
        case incluirHuerfanos = "incluir_huerfanos"
        case seleccion, repos
        case confirmacion
    }

    public func datosJSON() throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(self)
    }
}
