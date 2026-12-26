//
//  ModeloAccionesDTO.swift — vocabulario de las acciones explícitas de modelo
//

import Foundation

/// Operaciones que la persona puede iniciar desde el inspector.
/// `imponer` y `activar` quedan fuera de esta vista: no son ajustes del modelo.
public enum OperacionModelo: Sendable, Equatable {
    case cargar, liberar, reiniciar, probar
    case contexto(Int)
    case razonamiento(String)
    case motor(String)
    /// Valores por defecto de carga de llama.cpp; persisten y se aplican en la próxima carga.
    case flashAttention(String)
    case capasGPU(Int)

    public var titulo: String {
        switch self {
        case .cargar: return TextosZona02e.t("barra.motores.cargar")
        case .liberar: return TextosZona02e.t("core.modelo-acciones-dto.parar")
        case .reiniciar: return TextosZona02e.t("barra.motores.reiniciar")
        case .probar: return TextosZona02e.t("core.modelo-acciones-dto.probar")
        case .contexto: return TextosZona02e.t("core.modelo-acciones-dto.contexto")
        case .razonamiento: return TextosZona02e.t("core.modelo-acciones-dto.razonamiento")
        case .motor: return TextosZona02e.t("core.b21-servicios.motor")
        case .flashAttention: return "Flash Attention"
        case .capasGPU: return TextosZona02e.t("core.modelo-acciones-dto.capas-gpu")
        }
    }

    /// Las acciones de carga y los ajustes piden confirmación ligada; solo los ajustes persisten.
    public var esDeCarga: Bool {
        switch self {
        case .cargar, .liberar, .reiniciar: return true
        default: return false
        }
    }

    /// Solo los ajustes persistentes piden confirmación ligada a los datos.
    public var persiste: Bool {
        switch self {
        case .contexto, .razonamiento, .motor, .flashAttention, .capasGPU: return true
        default: return false
        }
    }
}

public enum EstadoResultadoAccion: Sendable, Equatable {
    case enCurso, aplicado, sinEfecto, fallo
}

public struct ResultadoAccionModelo: Sendable, Equatable {
    public let operacion: OperacionModelo
    public let modeloId: String
    public let estado: EstadoResultadoAccion
    public let detalle: String
    public let efectos: [String]
    public let propagacion: String?
    public let jobId: String?
    /// Código con el que el servicio explica un fallo.
    public let codigo: String?

    /// Lo usa alguien a quien la persona no ha aceptado cortar.
    public static let codigoEnUso = "en-uso"

    public init(operacion: OperacionModelo, modeloId: String, estado: EstadoResultadoAccion,
                detalle: String, efectos: [String] = [], propagacion: String? = nil,
                jobId: String? = nil, codigo: String? = nil) {
        self.operacion = operacion
        self.modeloId = modeloId
        self.estado = estado
        self.detalle = detalle
        self.efectos = efectos
        self.propagacion = propagacion
        self.jobId = jobId
        self.codigo = codigo
    }
}

/// Datos que se muestran antes de confirmar. Viajan como valor al sheet.
public struct SolicitudConfirmacion: Sendable, Equatable, Identifiable {
    public let operacion: OperacionModelo
    public let modeloId: String
    public let resumen: String
    public let efectos: [String]
    public let persistente: Bool
    public let huella: String?
    /// A quién se le corta algo, y qué pierde. Vacío si nadie lo usa.
    public let interrumpir: [CorteModelo]
    public let consecuencia: String?
    /// Lo que se pierde aparte de eso: otros modelos que se apagan para que quepa este al reiniciarlo.
    public let ademas: [String]

    /// Con la huella: si cambia lo que se pierde es otra pregunta, y la hoja la enseña.
    public var id: String { "\(operacion)-\(modeloId)-\(huella ?? "")" }

    public init(operacion: OperacionModelo, modeloId: String, resumen: String,
                efectos: [String] = [], persistente: Bool = false, huella: String? = nil,
                interrumpir: [CorteModelo] = [], consecuencia: String? = nil, ademas: [String] = []) {
        self.operacion = operacion
        self.modeloId = modeloId
        self.resumen = resumen
        self.efectos = efectos
        self.persistente = persistente
        self.huella = huella
        self.interrumpir = interrumpir
        self.consecuencia = consecuencia
        self.ademas = ademas
    }
}
