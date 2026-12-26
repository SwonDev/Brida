//
//  ConversionContratos.swift — contrato de `mcode-servidor --conversion`
//
//  Espejo de la salida de `conversion_modelos.py` (cerrado): `formatos`,
//  `planificar`/`ejecutar` (plan y aceptación) y `estado`/`cancelar` (trabajo). Un
//  `error` del backend es un dato válido (p. ej. `sin_memoria` o una huella
//  caducada), así que las respuestas se decodifican aunque traigan `error`.
//
//  La app no recalcula nada: RAM, disco, temporal y destino son los campos del
//  plan que devuelve el backend. Las claves que la UI no usa (p. ej. `parametros`,
//  `licencia`) se omiten a propósito: `Codable` las ignora al decodificar.
//

import Foundation

/// `error` del backend de conversión: `{codigo, mensaje, detalle?}`.
public struct ConversionError: Codable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String
    public let detalle: String?

    public init(codigo: String, mensaje: String, detalle: String? = nil) {
        self.codigo = codigo
        self.mensaje = mensaje
        self.detalle = detalle
    }
}

/// Un formato objetivo publicado por `formatos`: sus cuantizaciones, su motor y
/// las arquitecturas verificadas. La clave del diccionario es `gguf` o `mlx`.
public struct ConversionFormato: Codable, Sendable, Equatable {
    public var cuantizaciones: [String]?
    public var motor: String?
    public var arquitecturas: [String]?

    public init(cuantizaciones: [String]? = nil, motor: String? = nil, arquitecturas: [String]? = nil) {
        self.cuantizaciones = cuantizaciones
        self.motor = motor
        self.arquitecturas = arquitecturas
    }
}

/// Respuesta de `--conversion formatos`: catálogo cerrado, sin rutas ni estado.
public struct RespuestaFormatosConversion: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public var error: ConversionError?
    public var formatos: [String: ConversionFormato]?

    public init(versionContrato: VersionContrato = VersionContrato(),
                error: ConversionError? = nil,
                formatos: [String: ConversionFormato]? = nil) {
        self.versionContrato = versionContrato
        self.error = error
        self.formatos = formatos
    }

    private enum CodingKeys: String, CodingKey {
        case error, formatos
        case versionContrato = "version_contrato"
    }

    /// Orden estable para pintar: GGUF primero, después MLX y el resto alfabético.
    public var ordenados: [(clave: String, formato: ConversionFormato)] {
        let dic = formatos ?? [:]
        func prioridad(_ clave: String) -> Int {
            switch clave {
            case "gguf": return 0
            case "mlx": return 1
            default: return 2
            }
        }
        return dic.keys.sorted { a, b in
            let pa = prioridad(a), pb = prioridad(b)
            return pa != pb ? pa < pb : a < b
        }.map { ($0, dic[$0] ?? ConversionFormato()) }
    }
}

/// Bloque `compatibilidad` del plan: motor, arquitectura, cuantización y contexto.
public struct ConversionCompatibilidad: Codable, Sendable, Equatable {
    public var motor: String?
    public var arquitectura: String?
    public var cuantizacion: String?
    public var contexto: Int?
    public var nota: String?

    public init(motor: String? = nil, arquitectura: String? = nil, cuantizacion: String? = nil,
                contexto: Int? = nil, nota: String? = nil) {
        self.motor = motor
        self.arquitectura = arquitectura
        self.cuantizacion = cuantizacion
        self.contexto = contexto
        self.nota = nota
    }
}

/// `confirmacion` del plan: la huella que autoriza `ejecutar`.
public struct ConversionConfirmacion: Codable, Sendable, Equatable {
    public var requerida: Bool?
    public var huella: String?
    public var confirmado: Bool?

    public init(requerida: Bool? = nil, huella: String? = nil, confirmado: Bool? = nil) {
        self.requerida = requerida
        self.huella = huella
        self.confirmado = confirmado
    }
}

/// Respuesta de `--conversion planificar` y `--conversion ejecutar`: el plan previo
/// con RAM, disco, temporal y destino, o el error accionable que lo impide.
public struct RespuestaPlanConversion: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public var jobId: String?
    public var origen: String?
    public var destino: String?
    public var formato: String?
    public var cuantizacion: String?
    public var arquitectura: String?
    public var compatibilidad: ConversionCompatibilidad?
    public var tamanoOrigenBytes: Int?
    public var memoriaPrevistaGib: Double?
    public var memoriaDisponibleGib: Double?
    public var espacioPrevistoBytes: Int?
    public var espacioDisponibleBytes: Int?
    public var espacioTemporalBytes: Int?
    public var temporalCarpeta: String?
    public var efectos: [String]?
    public var confirmacion: ConversionConfirmacion?
    public var error: ConversionError?

    public init(versionContrato: VersionContrato = VersionContrato(), estado: String,
                jobId: String? = nil, origen: String? = nil, destino: String? = nil,
                formato: String? = nil, cuantizacion: String? = nil, arquitectura: String? = nil,
                compatibilidad: ConversionCompatibilidad? = nil, tamanoOrigenBytes: Int? = nil,
                memoriaPrevistaGib: Double? = nil, memoriaDisponibleGib: Double? = nil,
                espacioPrevistoBytes: Int? = nil, espacioDisponibleBytes: Int? = nil,
                espacioTemporalBytes: Int? = nil, temporalCarpeta: String? = nil,
                efectos: [String]? = nil, confirmacion: ConversionConfirmacion? = nil,
                error: ConversionError? = nil) {
        self.versionContrato = versionContrato
        self.estado = estado
        self.jobId = jobId
        self.origen = origen
        self.destino = destino
        self.formato = formato
        self.cuantizacion = cuantizacion
        self.arquitectura = arquitectura
        self.compatibilidad = compatibilidad
        self.tamanoOrigenBytes = tamanoOrigenBytes
        self.memoriaPrevistaGib = memoriaPrevistaGib
        self.memoriaDisponibleGib = memoriaDisponibleGib
        self.espacioPrevistoBytes = espacioPrevistoBytes
        self.espacioDisponibleBytes = espacioDisponibleBytes
        self.espacioTemporalBytes = espacioTemporalBytes
        self.temporalCarpeta = temporalCarpeta
        self.efectos = efectos
        self.confirmacion = confirmacion
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case estado, origen, destino, formato, cuantizacion, arquitectura, compatibilidad, efectos, error, confirmacion
        case jobId = "job_id"
        case tamanoOrigenBytes = "tamano_origen_bytes"
        case memoriaPrevistaGib = "memoria_prevista_gib"
        case memoriaDisponibleGib = "memoria_disponible_gib"
        case espacioPrevistoBytes = "espacio_previsto_bytes"
        case espacioDisponibleBytes = "espacio_disponible_bytes"
        case espacioTemporalBytes = "espacio_temporal_bytes"
        case temporalCarpeta = "temporal_carpeta"
        case versionContrato = "version_contrato"
    }

    /// El plan se puede confirmar: `preparado` con huella.
    public var preparada: Bool { estado == "preparado" && (confirmacion?.huella?.isEmpty == false) }
}

/// Manifiesto publicado junto al resultado (`estado.resultado`); solo se pintan
/// algunos campos en el resumen final.
public struct ConversionManifiesto: Codable, Sendable, Equatable {
    public var destino: String?
    public var formato: String?
    public var cuantizacion: String?
    public var tamanoDestinoBytes: Int?
    public var herramienta: String?
    public var hashDestino: String?

    public init(destino: String? = nil, formato: String? = nil, cuantizacion: String? = nil,
                tamanoDestinoBytes: Int? = nil, herramienta: String? = nil, hashDestino: String? = nil) {
        self.destino = destino
        self.formato = formato
        self.cuantizacion = cuantizacion
        self.tamanoDestinoBytes = tamanoDestinoBytes
        self.herramienta = herramienta
        self.hashDestino = hashDestino
    }

    private enum CodingKeys: String, CodingKey {
        case destino, formato, cuantizacion, herramienta
        case tamanoDestinoBytes = "tamano_destino_bytes"
        case hashDestino = "hash_destino"
    }
}

/// Validación que el backend hizo del resultado (`estado.validacion`).
public struct ConversionValidacion: Codable, Sendable, Equatable {
    public var estado: String?
    public var arquitectura: String?
    public var carga: ConversionValidacionCarga?

    public init(estado: String? = nil, arquitectura: String? = nil,
                carga: ConversionValidacionCarga? = nil) {
        self.estado = estado
        self.arquitectura = arquitectura
        self.carga = carga
    }
}

/// Bloque `carga` de la validación: prueba real del modelo pequeño, si se hizo.
public struct ConversionValidacionCarga: Codable, Sendable, Equatable {
    public var estado: String?
    public var motivo: String?

    public init(estado: String? = nil, motivo: String? = nil) {
        self.estado = estado
        self.motivo = motivo
    }
}

/// Respuesta de `--conversion estado` y `--conversion cancelar`: el trabajo vivo.
/// La forma de `no_disponible` trae menos claves; todas las opcionales decodifican
/// ausentes como `nil`.
public struct RespuestaEstadoConversion: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public var jobId: String?
    public var paso: String?
    public var progreso: Double?
    public var origen: String?
    public var destino: String?
    public var formato: String?
    public var cuantizacion: String?
    public var cancelable: Bool?
    public var resultado: ConversionManifiesto?
    public var validacion: ConversionValidacion?
    public var revertirHuella: String?
    public var error: ConversionError?

    public init(versionContrato: VersionContrato = VersionContrato(), estado: String,
                jobId: String? = nil, paso: String? = nil, progreso: Double? = nil,
                origen: String? = nil, destino: String? = nil, formato: String? = nil,
                cuantizacion: String? = nil, cancelable: Bool? = nil,
                resultado: ConversionManifiesto? = nil, validacion: ConversionValidacion? = nil,
                revertirHuella: String? = nil, error: ConversionError? = nil) {
        self.versionContrato = versionContrato
        self.estado = estado
        self.jobId = jobId
        self.paso = paso
        self.progreso = progreso
        self.origen = origen
        self.destino = destino
        self.formato = formato
        self.cuantizacion = cuantizacion
        self.cancelable = cancelable
        self.resultado = resultado
        self.validacion = validacion
        self.revertirHuella = revertirHuella
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case estado, paso, progreso, origen, destino, formato, cuantizacion, cancelable,
             resultado, validacion, error
        case jobId = "job_id"
        case revertirHuella = "revertir_huella"
        case versionContrato = "version_contrato"
    }

    /// Estados terminales del trabajo: no se sigue sondeando ni se puede cancelar.
    public var terminal: Bool {
        ["completado", "fallido", "cancelado", "no_disponible"].contains(estado)
    }
}

/// Cuerpo de stdin de `--conversion planificar`. Solo las claves de `CLAVES_PLAN`
/// son válidas; la app envía origen+formato+cuantización y el backend detecta el
/// resto (arquitectura, parámetros) desde el origen. `version_contrato` va como 1.
public struct EntradaPlanConversion: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let origen: String
    public let formato: String
    public let cuantizacion: String

    public init(origen: String, formato: String, cuantizacion: String) {
        self.origen = origen
        self.formato = formato
        self.cuantizacion = cuantizacion
    }

    private enum CodingKeys: String, CodingKey {
        case origen, formato, cuantizacion
        case versionContrato = "version_contrato"
    }
}

/// Cuerpo de stdin de `--conversion ejecutar`: los mismos campos del plan y la
/// confirmación con la huella que se mostró, firmada por Brida (el backend la verifica
/// antes de encolar). La firma viaja como en `componentes`: `{confirmado, huella,
/// firma}`.
public struct EntradaEjecutarConversion: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let origen: String
    public let formato: String
    public let cuantizacion: String
    public let confirmacion: Confirmacion

    public struct Confirmacion: Encodable, Sendable, Equatable {
        public let confirmado = true
        public let huella: String
        public let firma: DatosFirmaBrida

        public init(huella: String, firma: DatosFirmaBrida) {
            self.huella = huella
            self.firma = firma
        }
    }

    public init(origen: String, formato: String, cuantizacion: String,
                huella: String, firma: DatosFirmaBrida) {
        self.origen = origen
        self.formato = formato
        self.cuantizacion = cuantizacion
        self.confirmacion = Confirmacion(huella: huella, firma: firma)
    }

    private enum CodingKeys: String, CodingKey {
        case origen, formato, cuantizacion, confirmacion
        case versionContrato = "version_contrato"
    }
}
