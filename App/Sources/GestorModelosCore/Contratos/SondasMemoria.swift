//
//  SondasMemoria.swift — «Antes de cargar» sobre la guardia del backend
//
//  La app no calcula memoria: reenvía los contextos que quiere evaluar y
//  muestra la respuesta de `prever-memoria --json-stdin`, calculada con las
//  mismas funciones que una carga real. Lo que el servicio no informa queda
//  como `nil` y se presenta como «sin dato».
//

import Foundation

public struct EntradaPreverMemoria: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let modelo: String
    public let motor: String?
    public let contextos: [Int]?

    public init(modelo: String, motor: String? = nil, contextos: [Int]? = nil) {
        self.modelo = modelo
        self.motor = motor
        self.contextos = contextos
    }

    public enum CodingKeys: String, CodingKey {
        case modelo, motor, contextos
        case versionContrato = "version_contrato"
    }
}

public struct EvaluacionMemoria: Codable, Sendable, Equatable {
    public let contexto: Int
    @Requerido public var configurado: Bool?
    @Requerido public var pediraGib: Double?
    @Requerido public var origen: String?
    @Requerido public var resultanteGib: Double?
    @Requerido public var veredicto: String?
    @Requerido public var cabeAhora: Bool?
    @Requerido public var motivo: String?
    @Requerido public var puedeCargar: Bool?

    public enum CodingKeys: String, CodingKey {
        case contexto, configurado, origen, veredicto, motivo
        case pediraGib = "pedira_gib"
        case resultanteGib = "resultante_gib"
        case cabeAhora = "cabe_ahora"
        case puedeCargar = "puede_cargar"
    }
}

public struct BloqueoArranque: Codable, Sendable, Equatable {
    @Requerido public var bloqueado: Bool?
    @Requerido public var motivo: String?
}

public struct RespuestaPreverMemoria: Codable, Sendable, Equatable, EnvolventeConError {
    public let versionContrato: VersionContrato
    public let error: ErrorContrato
    @Requerido public var modelo: String?
    @Requerido public var motor: String?
    @Requerido public var contextoConfigurado: Int?
    @Requerido public var contextoMaximo: Int?
    @Requerido public var wiredGib: Double?
    @Requerido public var techoWiredGib: Double?
    @Requerido public var techoResultanteGib: Double?
    @Requerido public var umbralJustoGib: Double?
    @Requerido public var requiereLiberar: Bool?
    public let evaluaciones: [EvaluacionMemoria]
    @Requerido public var fuente: String?
    @Requerido public var cargado: Bool?
    @Requerido public var arranqueBloqueado: BloqueoArranque?
    @Requerido public var nota: String?

    public enum CodingKeys: String, CodingKey {
        case error, modelo, motor, evaluaciones, fuente, cargado, nota
        case versionContrato = "version_contrato"
        case contextoConfigurado = "contexto_configurado"
        case contextoMaximo = "contexto_maximo"
        case wiredGib = "wired_gib"
        case techoWiredGib = "techo_wired_gib"
        case techoResultanteGib = "techo_resultante_gib"
        case umbralJustoGib = "umbral_justo_gib"
        case requiereLiberar = "requiere_liberar"
        case arranqueBloqueado = "arranque_bloqueado"
    }
}
