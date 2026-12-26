//
//  Magnitude.swift — catálogo recomendado, GGUF locales y margen dinámico.
//
//  Los DTO conservan las salidas del backend. La app no calcula cuantizaciones,
//  compatibilidad ni presión de memoria a partir de señales parciales.
//

import Foundation

/// Margen de memoria publicado por `magnitude`. `presion` llega como nivel
/// numérico de macOS en las salidas actuales y como texto en versiones
/// anteriores.
public struct MargenMemoriaDinamico: Codable, Sendable, Equatable {
    public let presion: String?
    public let sistemaGib: Double?
    public let techoSeguroGib: Double?

    private enum CodingKeys: String, CodingKey {
        case presion
        case sistemaGib = "sistema_gib"
        case techoSeguroGib = "techo_seguro_gib"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let nivel = try? c.decodeIfPresent(Int.self, forKey: .presion) {
            switch nivel {
            case 1: presion = "normal"
            case 2: presion = "warning"
            case 4: presion = "critical"
            default: presion = String(nivel)
            }
        } else {
            presion = try c.decodeIfPresent(String.self, forKey: .presion)
        }
        sistemaGib = try c.decodeIfPresent(Double.self, forKey: .sistemaGib)
        techoSeguroGib = try c.decodeIfPresent(Double.self, forKey: .techoSeguroGib)
    }
}

/// Cuantización disponible en el catálogo curado de Magnitude.
public struct CuantizacionMagnitude: Codable, Sendable, Equatable, Identifiable {
    public let formato: String
    public let estado: String
    public let bytes: Int?
    public let tamanoEstimadoGb: Double?
    public let tamanoEstimadoGib: Double?
    public let archivos: [String]
    public let modeloMagnitude: String?

    public var id: String { formato }

    private enum CodingKeys: String, CodingKey {
        case formato, estado, bytes, archivos
        case tamanoEstimadoGb = "tamano_estimado_gb"
        case tamanoEstimadoGib = "tamano_estimado_gib"
        case modeloMagnitude = "modelo_magnitude"
    }
}

/// Acelerador declarado para la variante. `medido == false` nunca se presenta
/// como una ganancia de rendimiento comprobada.
public struct AceleradorMagnitude: Codable, Sendable, Equatable, Identifiable {
    public let tipo: String
    public let motor: String
    public let estado: String
    public let medido: Bool
    public let nota: String?

    public var id: String { "\(tipo)|\(motor)|\(estado)" }
}

/// Modelo del catálogo local curado por el backend.
public struct ModeloCatalogoMagnitude: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let familia: String?
    public let estado: String
    public let sustituto: String?
    public let motor: String
    public let repositorio: String
    public let commit: String?
    public let cuantizaciones: [CuantizacionMagnitude]
    public let aceleradores: [AceleradorMagnitude]
}

/// Salida de `modelos-control catalogo-recomendados --json`.
public struct RespuestaCatalogoMagnitude: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let modelos: [ModeloCatalogoMagnitude]

    private enum CodingKeys: String, CodingKey {
        case estado, modelos
        case versionContrato = "version_contrato"
    }
}

/// GGUF descubierto sin abrir sus pesos ni seguir enlaces simbólicos.
public struct GGUFLocalDescubierto: Codable, Sendable, Equatable, Identifiable {
    public let ruta: String
    public let nombre: String
    public let fuente: String
    public let bytes: Int
    public let cuantizacion: String?
    public let formato: String?

    public var id: String { ruta }
}

/// Salida de `modelos-control gguf-locales --json`.
public struct RespuestaGGUFLocales: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let soloLectura: Bool
    public let modelos: [GGUFLocalDescubierto]
    public let raices: Int
    public let entradasRevisadas: Int
    public let truncado: Bool

    private enum CodingKeys: String, CodingKey {
        case estado, modelos, raices, truncado
        case versionContrato = "version_contrato"
        case soloLectura = "solo_lectura"
        case entradasRevisadas = "entradas_revisadas"
    }
}

/// Cabecera leída de un GGUF disponible en la recomendación. Capas es opcional:
/// el contrato actual no lo emite y no debe deducirse del número de tensores.
public struct CabeceraGGUFRecomendacion: Codable, Sendable, Equatable {
    public let estado: String
    public let version: Int?
    public let tensores: Int?
    public let arquitectura: String?
    public let nombre: String?
    public let contextoMaximo: Int?
    public let tipoArchivo: Int?
    public let formatoAproximado: String?
    public let fuente: String?
    public let sha256: String?
    public let capas: Int?
    public let motivo: String?

    public enum CodingKeys: String, CodingKey {
        case estado, version, tensores, arquitectura, nombre, fuente, sha256, capas, motivo
        case contextoMaximo = "contexto_maximo"
        case tipoArchivo = "tipo_archivo"
        case formatoAproximado = "formato_aproximado"
    }
}

/// Contexto y memoria evaluados por el backend para una cuantización.
/// `cuantizacion` puede llegar nula: hay repos con los pesos partidos en varios
/// ficheros y sin cuantización declarada. Los campos que el backend publica
/// como nulos no rompen la lectura; el `id` sigue siendo único dentro de la
/// lista de su candidato.
public struct CuantizacionEvaluadaRecomendacion: Codable, Sendable, Equatable, Identifiable {
    public let cuantizacion: String?
    public let bytes: Int?
    public let partes: [String]
    public let contexto: Int?
    public let memoriaGib: Double?
    public let tokSRef: Double?
    public let nivel: String?
    public let cabe: Bool?
    public let cargaS: Double?
    public let seleccionada: Bool?

    public var id: String {
        if let cuantizacion, !cuantizacion.isEmpty { return cuantizacion }
        let ficheros = partes.joined(separator: "+")
        return ficheros.isEmpty ? "sin-cuantizacion" : ficheros
    }

    /// Texto visible cuando el repo no declara cuantización (pesos partidos en varios ficheros).
    public var titulo: String {
        if let cuantizacion, !cuantizacion.isEmpty { return cuantizacion }
        return partes.isEmpty ? TextosZona02e.t("core.b30-magnitude.sin-cuantizacion-declarada") : TextosZona02e.t("core.b30-magnitude.pesos-partidos")
    }

    public enum CodingKeys: String, CodingKey {
        case cuantizacion, bytes, partes, contexto, nivel, cabe, seleccionada
        case memoriaGib = "memoria_gib"
        case tokSRef = "tok_s_ref"
        case cargaS = "carga_s"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cuantizacion = try c.decodeIfPresent(String.self, forKey: .cuantizacion)
        bytes = try c.decodeIfPresent(Int.self, forKey: .bytes)
        partes = (try? c.decodeIfPresent([String].self, forKey: .partes)) ?? []
        contexto = try c.decodeIfPresent(Int.self, forKey: .contexto)
        memoriaGib = try c.decodeIfPresent(Double.self, forKey: .memoriaGib)
        tokSRef = try c.decodeIfPresent(Double.self, forKey: .tokSRef)
        nivel = try c.decodeIfPresent(String.self, forKey: .nivel)
        cabe = try c.decodeIfPresent(Bool.self, forKey: .cabe)
        cargaS = try c.decodeIfPresent(Double.self, forKey: .cargaS)
        seleccionada = try c.decodeIfPresent(Bool.self, forKey: .seleccionada)
    }

    public init(cuantizacion: String?, bytes: Int?, partes: [String], contexto: Int?,
                memoriaGib: Double?, tokSRef: Double?, nivel: String?, cabe: Bool?,
                cargaS: Double?, seleccionada: Bool?) {
        self.cuantizacion = cuantizacion
        self.bytes = bytes
        self.partes = partes
        self.contexto = contexto
        self.memoriaGib = memoriaGib
        self.tokSRef = tokSRef
        self.nivel = nivel
        self.cabe = cabe
        self.cargaS = cargaS
        self.seleccionada = seleccionada
    }
}

/// Señal de tendencia publicada por la fuente, no una medida de Brida.
public struct TendenciaHFRecomendacion: Codable, Sendable, Equatable {
    public let trendingScore: Double?
    public let likes: Int?
    public let modificado: String?

    public enum CodingKeys: String, CodingKey {
        case likes, modificado
        case trendingScore = "trending_score"
    }
}
