//
//  ModelosComparacion.swift — tipos de dominio para comparar respuestas lado a lado
//
//  Define los perfiles de columna, métricas con procedencia explícita (motor vs Brida),
//  votación, notas y el registro persistible dentro de una conversación del historial.
//

import Foundation
import GestorModelosCore

/// Presets de muestreo reutilizables en cualquier columna de comparación.
enum PresetComparacion: String, CaseIterable, Codable, Sendable, Equatable, Identifiable {
    case equilibrado
    case preciso
    case creativo
    case codigo

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .equilibrado: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.012")
        case .preciso: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.013")
        case .creativo: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.014")
        case .codigo: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.001")
        }
    }

    var temperatura: Double {
        switch self {
        case .equilibrado: 0.7
        case .preciso: 0.1
        case .creativo: 1.0
        case .codigo: 0.15
        }
    }

    var topP: Double {
        switch self {
        case .equilibrado: 0.9
        case .preciso: 0.85
        case .creativo: 0.95
        case .codigo: 0.9
        }
    }

    var maxTokens: Int {
        SolicitudChatVLM.maxTokensPorDefecto
    }

    var sistema: String {
        switch self {
        case .equilibrado: ""
        case .preciso: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.004")
        case .creativo: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.005")
        case .codigo: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.006")
        }
    }
}

/// Selección de perfil de una columna: el perfil activo del modelo o un preset.
enum PerfilColumnaComparacion: Hashable, Codable, Sendable {
    case activo
    case preset(PresetComparacion)

    var clave: String {
        switch self {
        case .activo: "activo"
        case .preset(let p): "preset:\(p.rawValue)"
        }
    }

    init(clave: String) {
        if clave.hasPrefix("preset:"),
           let preset = PresetComparacion(rawValue: String(clave.dropFirst("preset:".count))) {
            self = .preset(preset)
        } else {
            self = .activo
        }
    }

    static var opcionesMenu: [(String, String)] {
        [("activo", TextosZona02a.t("zona02a.compararmodeloscomparacionswift.011"))] + PresetComparacion.allCases.map { ("preset:\($0.rawValue)", $0.titulo) }
    }

    var titulo: String {
        switch self {
        case .activo: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.008")
        case .preset(let p): p.titulo
        }
    }

    /// Resuelve parámetros efectivos de muestreo para la columna.
    /// Usa el `max_tokens` del perfil activo o, por defecto, el mismo umbral generoso que el chat (4 096).
    func parametrosEfectivos(perfilActivo: ParametrosChatPerfil?) -> ParametrosEfectivosComparacion {
        let maxTokensEfectivo = perfilActivo.map { max(64, $0.maxTokens) } ?? SolicitudChatVLM.maxTokensPorDefecto
        switch self {
        case .activo:
            if let p = perfilActivo {
                return ParametrosEfectivosComparacion(
                    temperatura: p.temperatura,
                    topP: p.topP,
                    maxTokens: maxTokensEfectivo,
                    sistema: p.sistema
                )
            }
            return ParametrosEfectivosComparacion(
                temperatura: PresetComparacion.equilibrado.temperatura,
                topP: PresetComparacion.equilibrado.topP,
                maxTokens: maxTokensEfectivo,
                sistema: ""
            )
        case .preset(let preset):
            return ParametrosEfectivosComparacion(
                temperatura: preset.temperatura,
                topP: preset.topP,
                maxTokens: maxTokensEfectivo,
                sistema: preset.sistema.isEmpty ? (perfilActivo?.sistema ?? "") : preset.sistema
            )
        }
    }

    func resumenCorto(perfilActivo: ParametrosChatPerfil?) -> String {
        let p = parametrosEfectivos(perfilActivo: perfilActivo)
        return TextosZona02a.t("zona02a.compararmodeloscomparacionswift.009", String(describing: (FormatoNumeros.decimal(p.temperatura))), String(describing: (FormatoNumeros.decimal(p.topP))))
    }
}

nonisolated struct ParametrosEfectivosComparacion: Equatable, Sendable {
    let temperatura: Double
    let topP: Double
    let maxTokens: Int
    let sistema: String
}

/// Utilidades de presentación de `MetricasRespuestaVLM` para las columnas de comparación,
/// reutilizando `FilasMetricasChatVLM` de `MetricasChatVLM.swift`.
extension MetricasRespuestaVLM {
    var textoTTFTComparacion: String {
        FilasMetricasChatVLM.valorTTFT(self) ?? FilasMetricasChatVLM.sinDato
    }

    var textoDecodeComparacion: String {
        guard let decodeTokS else { return FilasMetricasChatVLM.sinDato }
        let valor = FormatoNumeros.tokS(decodeTokS)
        return decodeTokSCalculado == true ? "\(valor) (Brida)" : valor
    }

    var tieneAlgunaMetricaComparacion: Bool {
        primerTokenS != nil || decodeTokS != nil || tokensSalida != nil
    }
}

/// Votación de una columna en la comparación.
enum VotoColumnaComparacion: String, Codable, Sendable, Equatable {
    case ninguno
    case positiva
    case negativa

    var etiqueta: String {
        switch self {
        case .ninguno: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.007")
        case .positiva: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.015")
        case .negativa: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.016")
        }
    }
}

/// Estado de ejecución de una columna individual.
enum EstadoColumnaComparacion: Equatable, Sendable {
    case inactivo
    case esperandoConfirmacion
    case transmitiendo
    case completado
    case detenido
    case error(String)

    var enCurso: Bool { self == .transmitiendo }

    var etiqueta: String {
        switch self {
        case .inactivo: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.002")
        case .esperandoConfirmacion: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.010")
        case .transmitiendo: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.017")
        case .completado: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.018")
        case .detenido: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.019")
        case .error: TextosZona02a.t("zona02a.compararmodeloscomparacionswift.003")
        }
    }
}

/// Modelo anunciado por el gateway local `/v1/models` o cargado en el inventario.
struct ModeloGatewayComparacion: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let nombre: String
    let servidoPorGateway: Bool

    init(id: String, nombre: String? = nil, servidoPorGateway: Bool = true) {
        self.id = id
        self.nombre = nombre ?? NombreModelo.presentable(id)
        self.servidoPorGateway = servidoPorGateway
    }
}

/// Estado observable en memoria de una columna de comparación.
struct ColumnaComparacion: Identifiable, Equatable, Sendable {
    let id: UUID
    var modeloId: String
    var perfil: PerfilColumnaComparacion
    var estado: EstadoColumnaComparacion
    var texto: String
    var razonamiento: String
    var truncado: Bool
    var metricas: MetricasRespuestaVLM?
    var voto: VotoColumnaComparacion
    var nota: String

    init(id: UUID = UUID(), modeloId: String, perfil: PerfilColumnaComparacion = .activo,
         estado: EstadoColumnaComparacion = .inactivo, texto: String = "",
         razonamiento: String = "", truncado: Bool = false,
         metricas: MetricasRespuestaVLM? = nil,
         voto: VotoColumnaComparacion = .ninguno, nota: String = "") {
        self.id = id
        self.modeloId = modeloId
        self.perfil = perfil
        self.estado = estado
        self.texto = texto
        self.razonamiento = razonamiento
        self.truncado = truncado
        self.metricas = metricas
        self.voto = voto
        self.nota = nota
    }
}

/// Registro persistible de una comparación dentro de `ConversacionVLM`.
struct RegistroColumnaComparacionVLM: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let modeloId: String
    let perfilClave: String
    let perfilTitulo: String
    let texto: String
    let razonamiento: String?
    let detenida: Bool
    let truncada: Bool
    let error: String?
    let metricas: MetricasRespuestaVLM?
    let voto: VotoColumnaComparacion
    let nota: String
}

struct RegistroComparacionVLM: Codable, Sendable, Equatable {
    let prompt: String
    let columnas: [RegistroColumnaComparacionVLM]
}
