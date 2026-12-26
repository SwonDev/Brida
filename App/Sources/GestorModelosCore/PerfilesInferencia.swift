//
//  PerfilesInferencia.swift — contratos del perfil de inferencia por modelo
//
//  Los perfiles viajan como datos cerrados: el backend valida rangos por motor y la
//  app solo muestra lo que él devuelve. No hay rutas, credenciales ni contenido de
//  conversación en ninguno de estos tipos. Los campos que un motor no admite llegan
//  como `nil` y la interfaz los oculta con su motivo.
//

import Foundation

/// Rango numérico publicado por el backend para un motor.
public struct RangoPerfilBrida: Codable, Sendable, Equatable {
    public let min: Double
    public let max: Double

    public init(min: Double, max: Double) {
        self.min = min
        self.max = max
    }
}

/// Capacidades y rangos de un motor, tal como los declara el backend.
public struct LimitesMotorPerfil: Codable, Sendable, Equatable {
    public let temperatura: RangoPerfilBrida
    public let topP: RangoPerfilBrida
    public let topK: RangoPerfilBrida
    public let repeticion: RangoPerfilBrida
    public let minP: RangoPerfilBrida
    public let semilla: RangoPerfilBrida
    public let presencia: RangoPerfilBrida
    public let frecuencia: RangoPerfilBrida
    public let contexto: RangoPerfilBrida
    public let maxTokens: RangoPerfilBrida
    public let admiteTopK: Bool
    public let admiteRepeticion: Bool
    public let admiteMinP: Bool
    public let admiteSemilla: Bool
    public let admitePenalizaciones: Bool

    private enum CodingKeys: String, CodingKey {
        case temperatura, repeticion, contexto
        case topK = "top_k"
        case topP = "top_p"
        case maxTokens = "max_tokens"
        case minP = "min_p", semilla, presencia, frecuencia
        case admiteTopK = "admite_top_k"
        case admiteRepeticion = "admite_repeticion"
        case admiteMinP = "admite_min_p"
        case admiteSemilla = "admite_semilla"
        case admitePenalizaciones = "admite_penalizaciones"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        temperatura = try c.decode(RangoPerfilBrida.self, forKey: .temperatura)
        topP = try c.decode(RangoPerfilBrida.self, forKey: .topP)
        topK = try c.decode(RangoPerfilBrida.self, forKey: .topK)
        repeticion = try c.decode(RangoPerfilBrida.self, forKey: .repeticion)
        // Campos nuevos: un backend anterior no los publica; se declara el rango neutro
        // y la capacidad como no admitida en vez de romper el listado.
        minP = (try? c.decode(RangoPerfilBrida.self, forKey: .minP))
               ?? RangoPerfilBrida(min: 0, max: 1)
        semilla = (try? c.decode(RangoPerfilBrida.self, forKey: .semilla))
                  ?? RangoPerfilBrida(min: -1, max: 2_147_483_647)
        presencia = (try? c.decode(RangoPerfilBrida.self, forKey: .presencia))
                    ?? RangoPerfilBrida(min: -2, max: 2)
        frecuencia = (try? c.decode(RangoPerfilBrida.self, forKey: .frecuencia))
                     ?? RangoPerfilBrida(min: -2, max: 2)
        contexto = try c.decode(RangoPerfilBrida.self, forKey: .contexto)
        maxTokens = try c.decode(RangoPerfilBrida.self, forKey: .maxTokens)
        admiteTopK = (try? c.decode(Bool.self, forKey: .admiteTopK)) ?? false
        admiteRepeticion = (try? c.decode(Bool.self, forKey: .admiteRepeticion)) ?? false
        admiteMinP = (try? c.decode(Bool.self, forKey: .admiteMinP)) ?? false
        admiteSemilla = (try? c.decode(Bool.self, forKey: .admiteSemilla)) ?? false
        admitePenalizaciones = (try? c.decode(Bool.self, forKey: .admitePenalizaciones)) ?? false
    }
}

/// Un perfil completo, con la procedencia de sus valores. Codable en las dos
/// direcciones: el mismo tipo se envía al guardar y se recibe al listar.
public struct PerfilInferenciaBrida: Codable, Sendable, Equatable {
    public var temperatura: Double
    public var topP: Double
    public var topK: Int
    public var repeticion: Double
    public var minP: Double
    public var semilla: Int
    public var presencia: Double
    public var frecuencia: Double
    public var contexto: Int
    public var maxTokens: Int
    public var sistema: String
    public var plantilla: String
    public var origenPlantilla: String
    public var origen: String
    public var origenContexto: String
    public var motor: String
    public var contextoModelo: Int

    private enum CodingKeys: String, CodingKey {
        case temperatura, contexto, sistema, plantilla, origen, motor
        case topP = "top_p"
        case topK = "top_k"
        case repeticion, maxTokens = "max_tokens"
        case minP = "min_p", semilla, presencia, frecuencia
        case origenPlantilla = "origen_plantilla"
        case origenContexto = "origen_contexto"
        case contextoModelo = "contexto_modelo"
    }

    public init(temperatura: Double = 0.2, topP: Double = 0.9, topK: Int = 0,
                repeticion: Double = 1.0, minP: Double = 0.0, semilla: Int = -1,
                presencia: Double = 0.0, frecuencia: Double = 0.0,
                contexto: Int = 32_768, maxTokens: Int = 4_096,
                sistema: String = "", plantilla: String = "", origenPlantilla: String = "motor",
                origen: String = "recomendado", origenContexto: String = "recomendado",
                motor: String = "omlx", contextoModelo: Int = 32_768) {
        self.temperatura = temperatura
        self.topP = topP
        self.topK = topK
        self.repeticion = repeticion
        self.minP = minP
        self.semilla = semilla
        self.presencia = presencia
        self.frecuencia = frecuencia
        self.contexto = contexto
        self.maxTokens = maxTokens
        self.sistema = sistema
        self.plantilla = plantilla
        self.origenPlantilla = origenPlantilla
        self.origen = origen
        self.origenContexto = origenContexto
        self.motor = motor
        self.contextoModelo = contextoModelo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        temperatura = (try? c.decode(Double.self, forKey: .temperatura)) ?? 0
        topP = (try? c.decode(Double.self, forKey: .topP)) ?? 1
        topK = (try? c.decode(Int.self, forKey: .topK)) ?? 0
        repeticion = (try? c.decode(Double.self, forKey: .repeticion)) ?? 1
        minP = (try? c.decode(Double.self, forKey: .minP)) ?? 0
        semilla = (try? c.decode(Int.self, forKey: .semilla)) ?? -1
        presencia = (try? c.decode(Double.self, forKey: .presencia)) ?? 0
        frecuencia = (try? c.decode(Double.self, forKey: .frecuencia)) ?? 0
        contexto = (try? c.decode(Int.self, forKey: .contexto)) ?? 32_768
        maxTokens = (try? c.decode(Int.self, forKey: .maxTokens)) ?? 4_096
        sistema = (try? c.decode(String.self, forKey: .sistema)) ?? ""
        plantilla = (try? c.decode(String.self, forKey: .plantilla)) ?? ""
        origenPlantilla = (try? c.decode(String.self, forKey: .origenPlantilla)) ?? "motor"
        origen = (try? c.decode(String.self, forKey: .origen)) ?? "recomendado"
        origenContexto = (try? c.decode(String.self, forKey: .origenContexto)) ?? "recomendado"
        motor = (try? c.decode(String.self, forKey: .motor)) ?? "omlx"
        contextoModelo = (try? c.decode(Int.self, forKey: .contextoModelo)) ?? contexto
    }

    /// De dónde vienen los valores: el nombre del preset, «recomendado», «medido» o «editado». Es un identificador:
    /// quien lo enseña lo nombra en el idioma de la app.
    public var claveOrigen: String {
        switch origen {
        case "medido": "medido"
        case "manual": "editado"
        default: origen.hasPrefix("preset:") ? String(origen.dropFirst("preset:".count)) : "recomendado"
        }
    }
}

/// Fila del listado: identidad del modelo más su perfil efectivo.
public struct MuestreoAutor: Codable, Sendable, Equatable {
    public let temperatura, topP, topK, minP, repeticion: Double?

    public init(temperatura: Double? = nil, topP: Double? = nil, topK: Double? = nil, minP: Double? = nil, repeticion: Double? = nil) {
        self.temperatura = temperatura
        self.topP = topP
        self.topK = topK
        self.minP = minP
        self.repeticion = repeticion
    }

    public enum CodingKeys: String, CodingKey {
        case temperatura, repeticion
        case topP = "top_p", topK = "top_k", minP = "min_p"
    }
}

public struct FilaPerfilInferencia: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var nombre: String
    public var motor: String
    public var modalidad: String
    public var perfil: PerfilInferenciaBrida
    public var personalizado: Bool
    public var activo: Bool
    /// El muestreo que publica el autor del modelo, si consta. No es lo que se envía: eso es `perfil`.
    @Tolerante public var autor: MuestreoAutor? = nil
    /// De dónde salió `autor`: `generation_config`, `gguf` o `ficha`. Identificador; la interfaz lo nombra.
    @Tolerante public var autorFuente: String? = nil

    private enum CodingKeys: String, CodingKey {
        case id, nombre, motor, modalidad, perfil, personalizado, activo, autor
        case autorFuente = "autor_fuente"
    }

    /// Copia con los valores del motor: ni `personalizado` ni `activo` sobreviven al restablecimiento.
    public func restablecida(con perfil: PerfilInferenciaBrida) -> FilaPerfilInferencia {
        FilaPerfilInferencia(id: id, nombre: nombre, motor: motor, modalidad: modalidad,
                             perfil: perfil, personalizado: false, activo: false, autor: autor,
                             autorFuente: autorFuente)
    }

    public init(id: String, nombre: String, motor: String, modalidad: String,
                perfil: PerfilInferenciaBrida, personalizado: Bool, activo: Bool,
                autor: MuestreoAutor? = nil, autorFuente: String? = nil) {
        self.autor = autor
        self.autorFuente = autorFuente
        self.id = id
        self.nombre = nombre
        self.motor = motor
        self.modalidad = modalidad
        self.perfil = perfil
        self.personalizado = personalizado
        self.activo = activo
    }

    /// Activar solo tiene sentido con un perfil guardado: sin él el backend rechaza la orden.
    public var puedeActivarse: Bool { personalizado && !activo }
}

public struct PresetInferencia: Codable, Sendable, Equatable, Identifiable {
    public let nombre: String
    public let detalle: String
    public var id: String { nombre }
}

/// Parámetros que consume el chat. Omite los campos que el motor no admite.
public struct ParametrosChatPerfil: Codable, Sendable, Equatable {
    public let modelo: String
    public let motor: String
    public let temperatura: Double
    public let topP: Double
    public let topK: Int?
    public let repeticion: Double?
    public let minP: Double?
    public let semilla: Int?
    public let presencia: Double?
    public let frecuencia: Double?
    public let maxTokens: Int
    public let sistema: String
    public let plantilla: String
    public let origenPlantilla: String
    public let origen: String
    public let activo: Bool

    private enum CodingKeys: String, CodingKey {
        case modelo, motor, temperatura, sistema, plantilla, origen, activo
        case topP = "top_p"
        case topK = "top_k"
        case repeticion, maxTokens = "max_tokens"
        case minP = "min_p", semilla, presencia, frecuencia
        case origenPlantilla = "origen_plantilla"
    }

    public init(modelo: String, motor: String, temperatura: Double, topP: Double,
                topK: Int? = nil, repeticion: Double? = nil,
                minP: Double? = nil, semilla: Int? = nil,
                presencia: Double? = nil, frecuencia: Double? = nil,
                maxTokens: Int,
                sistema: String = "", plantilla: String = "", origenPlantilla: String = "motor",
                origen: String = "recomendado", activo: Bool = false) {
        self.modelo = modelo
        self.motor = motor
        self.temperatura = temperatura
        self.topP = topP
        self.topK = topK
        self.repeticion = repeticion
        self.minP = minP
        self.semilla = semilla
        self.presencia = presencia
        self.frecuencia = frecuencia
        self.maxTokens = maxTokens
        self.sistema = sistema
        self.plantilla = plantilla
        self.origenPlantilla = origenPlantilla
        self.origen = origen
        self.activo = activo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modelo = (try? c.decode(String.self, forKey: .modelo)) ?? ""
        motor = (try? c.decode(String.self, forKey: .motor)) ?? ""
        temperatura = (try? c.decode(Double.self, forKey: .temperatura)) ?? 0
        topP = (try? c.decode(Double.self, forKey: .topP)) ?? 1
        topK = try? c.decode(Int.self, forKey: .topK)
        repeticion = try? c.decode(Double.self, forKey: .repeticion)
        minP = try? c.decode(Double.self, forKey: .minP)
        semilla = try? c.decode(Int.self, forKey: .semilla)
        presencia = try? c.decode(Double.self, forKey: .presencia)
        frecuencia = try? c.decode(Double.self, forKey: .frecuencia)
        maxTokens = (try? c.decode(Int.self, forKey: .maxTokens)) ?? 4_096
        sistema = (try? c.decode(String.self, forKey: .sistema)) ?? ""
        plantilla = (try? c.decode(String.self, forKey: .plantilla)) ?? ""
        origenPlantilla = (try? c.decode(String.self, forKey: .origenPlantilla)) ?? "motor"
        origen = (try? c.decode(String.self, forKey: .origen)) ?? "recomendado"
        activo = (try? c.decode(Bool.self, forKey: .activo)) ?? false
    }
}

public struct DetalleErrorPerfil: Codable, Sendable, Equatable {
    public let codigo: String?
    public let campo: String?
    public let mensaje: String?
}

public struct PerfilSinModelo: Codable, Sendable, Equatable {
    public let id: String
    public let perfil: PerfilInferenciaBrida
}

public struct RespuestaPerfilesBrida: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: DetalleErrorPerfil?
    /// Por qué faltan los guardados aunque se pueda seguir trabajando: son de otra versión de Brida.
    public let aviso: DetalleErrorPerfil?
    public var perfiles: [FilaPerfilInferencia]
    /// Los guardados de modelos que ya no están instalados.
    public let sinModelo: [PerfilSinModelo]
    public let presets: [PresetInferencia]
    public let limites: [String: LimitesMotorPerfil]
    public let descartados: [String]

    private enum CodingKeys: String, CodingKey {
        case estado, error, aviso, perfiles, presets, limites, descartados
        case sinModelo = "sin_modelo"
        case versionContrato = "version_contrato"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = (try? c.decode(Int.self, forKey: .versionContrato)) ?? 0
        estado = (try? c.decode(String.self, forKey: .estado)) ?? "error"
        error = try? c.decode(DetalleErrorPerfil.self, forKey: .error)
        aviso = try c.decodeIfPresent(DetalleErrorPerfil.self, forKey: .aviso)
        perfiles = (try? c.decode([FilaPerfilInferencia].self, forKey: .perfiles)) ?? []
        sinModelo = try c.decodeIfPresent([PerfilSinModelo].self, forKey: .sinModelo) ?? []
        presets = (try? c.decode([PresetInferencia].self, forKey: .presets)) ?? []
        limites = (try? c.decode([String: LimitesMotorPerfil].self, forKey: .limites)) ?? [:]
        descartados = (try? c.decode([String].self, forKey: .descartados)) ?? []
    }
}

public struct RespuestaGuardarPerfil: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let error: DetalleErrorPerfil?
    public let perfil: PerfilInferenciaBrida?

    private enum CodingKeys: String, CodingKey {
        case estado, error, perfil
        case versionContrato = "version_contrato"
    }
}

/// Entradas de mutación: solo campos cerrados, nunca un diccionario libre.
public struct EntradaGuardarPerfil: Encodable, Sendable {
    public let versionContrato = 1
    public let id: String
    public let perfil: PerfilInferenciaBrida

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case id, perfil
    }
}

public struct EntradaPerfilSimple: Encodable, Sendable {
    public let versionContrato = 1
    public let id: String
    public let preset: String?

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case id, preset
    }

    public init(id: String, preset: String? = nil) {
        self.id = id
        self.preset = preset
    }
}
