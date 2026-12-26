//
//  CuentasContratos.swift — con qué programa se trabaja, y lo que contesta `brida agentes cuentas`
//
//  Los de cuenta son los que la persona ya tiene. Brida los abre como están: no entra en su cuenta ni sabe de quién es.
//

import Foundation

/// Quien hace el trabajo.
public enum ProgramaTrabajo: String, Codable, Sendable, CaseIterable {
    /// Con un modelo de este Mac.
    case omp
    case claude, codex

    /// Los que trabajan con una cuenta de la persona: lo que hacen sale a internet y gasta su plan.
    public static let deCuenta: [ProgramaTrabajo] = [.claude, .codex]
    public var esDeCuenta: Bool { self != .omp }

    /// Es un nombre propio: igual en todos los idiomas.
    public var nombre: String {
        switch self {
        case .omp: "OMP"
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }
}

/// Uno de los que trabajan con la cuenta de la persona, en este Mac.
public struct ProgramaConCuenta: Decodable, Sendable, Equatable, Identifiable {
    public let programa: ProgramaTrabajo
    public let instalado: Bool
    public let version: String?
    /// Si tiene la sesión abierta, según él. Nil si no contesta.
    public let sesion: Bool?
    /// Desde cuándo puede empezar y seguir solo con la cuenta. Nil: solo cuando lo pide la persona.
    public let permitidoDesde: Date?
    /// La tarea en la que se vio que la cuenta no da para más o que hay que entrar.
    public let paradaEn: UUID?

    public var id: ProgramaTrabajo { programa }
    /// Se puede elegir para trabajar.
    public var disponible: Bool { instalado && sesion == true }

    enum CodingKeys: String, CodingKey {
        case programa, instalado, version, sesion
        case permitidoDesde = "permitido_desde"
        case paradaEn = "parada_en"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        programa = try c.decode(ProgramaTrabajo.self, forKey: .programa)
        instalado = try c.decode(Bool.self, forKey: .instalado)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        sesion = try c.decodeIfPresent(Bool.self, forKey: .sesion)
        permitidoDesde = try c.decodeIfPresent(Double.self, forKey: .permitidoDesde).map { Date(timeIntervalSince1970: $0) }
        paradaEn = try c.decodeIfPresent(UUID.self, forKey: .paradaEn)
    }
}

public struct ProgramasConCuenta: Decodable, Sendable, Equatable {
    public let programas: [ProgramaConCuenta]
}

/// Lo que cuentan por sus avisos los que están abiertos en una carpeta, sin ser de ninguna tarea.
public struct SenalesDeCuenta: Decodable, Sendable, Equatable {
    public struct Senal: Decodable, Sendable, Equatable {
        public enum EnQue: String, Decodable, Sendable {
            case abriendo, libre, trabajando, terminado, interrumpido, error
            case esperaPermiso = "espera_permiso"
            case esperaPregunta = "espera_pregunta"
            case esperaCuenta = "espera_cuenta"
            case sinCupo = "sin_cupo"
        }

        /// Nil si es uno de una versión más nueva: entonces no se sabe qué hace.
        public let en: EnQue?
        /// Lo que pide, o lo que dice su servicio, con sus palabras.
        public let frase: String?

        private enum CodingKeys: String, CodingKey { case en, frase }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            en = EnQue(rawValue: try c.decode(String.self, forKey: .en))
            frase = try c.decodeIfPresent(String.self, forKey: .frase)
        }
    }

    public let sesiones: [UUID: Senal]

    private enum CodingKeys: String, CodingKey { case sesiones }

    public init(from decoder: Decoder) throws {
        let todas = try decoder.container(keyedBy: CodingKeys.self).decode([String: Senal].self, forKey: .sesiones)
        sesiones = Dictionary(todas.compactMap { clave, senal in UUID(uuidString: clave).map { ($0, senal) } }) { primera, _ in primera }
    }
}

/// Cómo propone un modelo partir un encargo. No es nada hasta que la persona lo acepta.
public struct PlanReparto: Codable, Sendable, Equatable {
    public struct Parte: Codable, Sendable, Equatable {
        public var titulo: String
        public var encargo: String
        /// Las que van antes, por su sitio en el plan, desde 0.
        public var tras: [Int]
        /// Los archivos que se espera que cambie.
        public var archivos: [String]
        public var programa: ProgramaTrabajo?

        public init(titulo: String, encargo: String, tras: [Int] = [], archivos: [String] = [], programa: ProgramaTrabajo? = nil) {
            (self.titulo, self.encargo, self.tras, self.archivos, self.programa) = (titulo, encargo, tras, archivos, programa)
        }
    }

    public var tareas: [Parte]

    public init(tareas: [Parte]) { self.tareas = tareas }
}
