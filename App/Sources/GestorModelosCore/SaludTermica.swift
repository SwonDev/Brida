//
//  SaludTermica.swift — térmica y presión de memoria en vivo
//
//  Capa pura: convierte los estados del sistema en etiquetas, avisos y una
//  anotación para resultados de benchmark. Ningún sondeo ni efecto aquí.
//

import Dispatch
import Foundation

public enum EstadoTermico: String, Sendable, CaseIterable, Equatable {
    case nominal, moderado, serio, critico

    public init(_ estado: ProcessInfo.ThermalState) {
        switch estado {
        case .nominal: self = .nominal
        case .fair: self = .moderado
        case .serious: self = .serio
        case .critical: self = .critico
        @unknown default: self = .moderado
        }
    }

    public init(texto: String?) {
        switch texto?.lowercased() {
        case "seria", "serio", "serious": self = .serio
        case "critica", "crítica", "critical", "critico": self = .critico
        case "moderada", "moderado", "fair": self = .moderado
        default: self = .nominal
        }
    }

    public var etiqueta: String {
        switch self {
        case .nominal: return "Normal"
        case .moderado: return "Moderado"
        case .serio: return "Serio"
        case .critico: return TextosZona02e.t("core.salud-termica.critico")
        }
    }

    /// Con calor serio o crítico se sugiere pausar, pero no se bloquea nada.
    public var sugierePausarBenchmark: Bool { self == .serio || self == .critico }

    public var aviso: String? {
        switch self {
        case .nominal, .moderado: return nil
        case .serio:
            return TextosZona02e.t("core.salud-termica.equipo-esta-caliente-pausa-medicion-curso")
        case .critico:
            return TextosZona02e.t("core.salud-termica.temperatura-critica-deten-medicion-si-puedes")
        }
    }

    /// Anotación corta que viaja con cada resultado de benchmark.
    public var anotacionResultado: String? {
        switch self {
        case .serio: return TextosZona02e.t("core.salud-termica.termica-seria")
        case .critico: return TextosZona02e.t("core.salud-termica.termica-critica")
        case .nominal, .moderado: return nil
        }
    }
}

public enum PresionMemoria: String, Sendable, CaseIterable, Equatable {
    case normal, advertencia, critica

    public init(_ eventos: DispatchSource.MemoryPressureEvent) {
        if eventos.contains(.critical) { self = .critica }
        else if eventos.contains(.warning) { self = .advertencia }
        else { self = .normal }
    }

    /// El nivel del núcleo (`kern.memorystatus_vm_pressure_level`); nil si no es ninguno de los que da macOS.
    public init?(nivel: Int) {
        switch nivel {
        case 1: self = .normal
        case 2: self = .advertencia
        case 4: self = .critica
        default: return nil
        }
    }

    public var etiqueta: String {
        switch self {
        case .normal: return "Normal"
        case .advertencia: return "Advertencia"
        case .critica: return TextosZona02e.t("barra.memoria.presion.critica")
        }
    }

    public var aviso: String? {
        switch self {
        case .normal, .advertencia: return nil
        case .critica:
            return TextosZona02e.t("core.salud-termica.memoria-bajo-presion-critica-pausa-descarga")
        }
    }
}

public struct LecturaSalud: Sendable, Equatable {
    public let termica: EstadoTermico
    public let presion: PresionMemoria
    public let fecha: Date

    public init(termica: EstadoTermico, presion: PresionMemoria, fecha: Date = Date()) {
        self.termica = termica
        self.presion = presion
        self.fecha = fecha
    }

    public static let inicial = LecturaSalud(termica: .nominal, presion: .normal,
                                             fecha: Date(timeIntervalSince1970: 0))
}
