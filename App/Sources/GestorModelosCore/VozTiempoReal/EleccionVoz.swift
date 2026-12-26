//
//  EleccionVoz.swift — qué modelos hablan y escuchan, por qué y con qué medidas
//
//  Contratos de `voz-servicio opciones|elegir|medir` y del trabajo del banco
//  de voz. El backend decide; aquí solo se leen sus fichas y su motivo.
//

import Foundation

/// Lo necesario para usar un modelo de voz sin conocer su familia.
public struct FichaModeloVoz: Decodable, Sendable, Equatable {
    public let alias: String
    public let modelo: String
    public let nombre: String
    public let voces: [String]
    /// `nil`: el modelo no tiene voces con nombre.
    public let voz: String?
    /// Código de idioma que entiende el modelo; `nil` si no admite ninguno.
    public let idioma: String?

    private enum CodingKeys: String, CodingKey { case alias, modelo, nombre, voces, voz, idioma }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        alias = try c.decode(String.self, forKey: .alias)
        modelo = try c.decode(String.self, forKey: .modelo)
        nombre = try c.decode(String.self, forKey: .nombre)
        voces = try c.decodeIfPresent([String].self, forKey: .voces) ?? []
        voz = try c.decodeIfPresent(String.self, forKey: .voz)
        idioma = try c.decodeIfPresent(String.self, forKey: .idioma)
    }
}

public enum UsoVoz: String, Codable, Sendable, CaseIterable { case tts, dictado }

/// Una celda del banco: un modelo en un idioma.
public struct MedidaVoz: Decodable, Sendable, Equatable {
    /// Proporción de palabras (o caracteres, en chino) equivocadas, de 0 a 1.
    public let error: Double?
    public let esperaS: Double?
    public let primerTrozoS: Double?
    public let primerTextoS: Double?
    public let interrupcionS: Double?
    public let fallos: Int?
    public let peticiones: Int?
    /// Motivo por el que este idioma no se midió.
    public let noMedido: String?

    private enum CodingKeys: String, CodingKey {
        case error, fallos, peticiones
        case esperaS = "espera_s", primerTrozoS = "primer_trozo_s", primerTextoS = "primer_texto_s"
        case interrupcionS = "interrupcion_s", noMedido = "no_medido"
    }
}

/// Un modelo instalado, con sus medidas por idioma (`es`, `en`, `zh`).
public struct ModeloVozInstalado: Decodable, Sendable, Equatable, Identifiable {
    public let ficha: FichaModeloVoz
    public let hablaIdioma: Bool
    public let reserva: Bool
    public let medidas: [String: MedidaVoz]
    public var id: String { ficha.modelo }

    private enum CodingKeys: String, CodingKey { case reserva, medidas, hablaIdioma = "habla_idioma" }

    public init(from decoder: Decoder) throws {
        ficha = try FichaModeloVoz(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hablaIdioma = try c.decodeIfPresent(Bool.self, forKey: .hablaIdioma) ?? true
        reserva = try c.decodeIfPresent(Bool.self, forKey: .reserva) ?? false
        medidas = try c.decodeIfPresent([String: MedidaVoz].self, forKey: .medidas) ?? [:]
    }
}

public struct ElegidoVoz: Decodable, Sendable, Equatable {
    public let ficha: FichaModeloVoz
    /// Frase del backend, ya en el idioma de la app.
    public let motivo: String

    private enum CodingKeys: String, CodingKey { case motivo = "motivo_texto" }

    public init(from decoder: Decoder) throws {
        ficha = try FichaModeloVoz(from: decoder)
        motivo = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .motivo)
    }
}

public struct OpcionesUsoVoz: Decodable, Sendable, Equatable {
    /// `nil`: no hay ningún modelo instalado para este uso.
    public let elegido: ElegidoVoz?
    public let automatico: Bool
    public let instalados: [ModeloVozInstalado]
}

public struct OpcionesVoz: Decodable, Sendable, Equatable {
    public let versionContrato: Int
    /// Idioma de la app como lo nombra el banco: `es`, `en` o `zh`.
    public let idioma: String
    /// Fecha ISO de la última medida guardada.
    public let medido: String?
    /// `false` si el motor cambió de versión después de medir.
    public let medidasVigentes: Bool
    /// Trabajo del banco en marcha, para seguirlo al volver a la pantalla.
    public let midiendo: String?
    public let tts: OpcionesUsoVoz
    public let dictado: OpcionesUsoVoz

    private enum CodingKeys: String, CodingKey {
        case idioma, medido, midiendo, tts, dictado
        case versionContrato = "version_contrato", medidasVigentes = "medidas_vigentes"
    }

    public subscript(uso: UsoVoz) -> OpcionesUsoVoz {
        switch uso {
        case .tts: tts
        case .dictado: dictado
        }
    }

    /// Hay algo que medir: para comprobar una voz también hace falta un dictado que la escuche.
    public var medible: Bool { !dictado.instalados.isEmpty }
}

/// `voz-servicio elegir --json-stdin`. Sin modelo, vuelve la elección automática.
public struct EntradaElegirVoz: Encodable, Sendable, Equatable {
    public let uso: UsoVoz
    public let modelo: String?
    public let voz: String?

    private enum CodingKeys: String, CodingKey { case uso, modelo, voz, versionContrato = "version_contrato" }

    public init(uso: UsoVoz, modelo: String?, voz: String? = nil) {
        self.uso = uso
        self.modelo = modelo
        self.voz = voz
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .versionContrato)
        try c.encode(uso, forKey: .uso)
        try c.encode(modelo, forKey: .modelo)   // `null` explícito: «automático»
        try c.encodeIfPresent(voz, forKey: .voz)
    }
}

/// Respuesta de `voz-servicio medir`: el banco corre en segundo plano.
public struct RespuestaMedirVoz: Decodable, Sendable, Equatable {
    public let jobId: String
    private enum CodingKeys: String, CodingKey { case jobId = "job_id" }
}

/// `trabajo estado|cancelar` de un banco de voz.
public struct EstadoBancoVoz: Decodable, Sendable, Equatable {
    public struct Paso: Decodable, Sendable, Equatable {
        public let numero: Int
        public let total: Int
        public let nombre: String
    }

    /// Modelo o idioma que no se pudo medir y por qué.
    public struct Saltado: Decodable, Sendable, Equatable {
        public let nombre: String
        public let motivo: String
    }

    public let jobId: String
    public let estado: String
    public let modelo: Paso?
    public let saltados: [Saltado]
    public let cancelable: Bool
    /// Por qué espera: alguien está usando la voz.
    public let aplazadoMotivo: String?
    public let errorMensaje: String?

    /// Parte del banco ya hecha, por modelos completos.
    public var fraccion: Double {
        guard let modelo, modelo.total > 0 else { return 0 }
        return Double(max(0, modelo.numero - 1)) / Double(modelo.total)
    }

    public var terminado: Bool { ["completado", "fallido", "cancelado"].contains(estado) }

    private struct Fallo: Decodable { let mensaje: String? }
    private struct Aplazado: Decodable { let motivo: String }
    private enum CodingKeys: String, CodingKey {
        case estado, modelo, saltados, cancelable, aplazado, error, jobId = "job_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try c.decode(String.self, forKey: .jobId)
        estado = try c.decode(String.self, forKey: .estado)
        modelo = try c.decodeIfPresent(Paso.self, forKey: .modelo)
        saltados = try c.decodeIfPresent([Saltado].self, forKey: .saltados) ?? []
        cancelable = try c.decodeIfPresent(Bool.self, forKey: .cancelable) ?? false
        aplazadoMotivo = try c.decodeIfPresent(Aplazado.self, forKey: .aplazado)?.motivo
        errorMensaje = try c.decodeIfPresent(Fallo.self, forKey: .error)?.mensaje
    }
}
