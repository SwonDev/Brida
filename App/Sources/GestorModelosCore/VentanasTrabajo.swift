//
//  VentanasTrabajo.swift — identidad de las superficies abiertas en ventana propia
//
//  Tipo plano y cerrado: viaja como valor de `WindowGroup(for:)`, se guarda en la
//  restauración de la sesión y se valida al leerlo. La identidad es la superficie
//  más una instancia: dos chats distintos son dos valores distintos.
//

import Foundation

public struct IdVentanaTrabajo: Hashable, Codable, Sendable {
    public enum Superficie: String, Codable, Sendable, CaseIterable {
        case chat, galeria, comparador, estudio, trabajar

        /// Las que se pueden abrir en esta copia de Brida.
        public static let disponibles = allCases.filter { $0 != .trabajar || PiezasTerminal.deEstaApp != nil }

        public var titulo: String {
            switch self {
            case .chat: return "Chat"
            case .galeria: return TextosZona02e.t("core.ventanas-trabajo.galeria")
            case .comparador: return TextosZona02e.t("core.ventanas-trabajo.comparador")
            case .estudio: return TextosZona02e.t("core.ventanas-trabajo.estudio")
            case .trabajar: return TextosZona02e.t("core.ventanas-trabajo.trabajar")
            }
        }
    }

    public let superficie: Superficie
    /// `principal` para una superficie única; un UUID en minúsculas para cada ventana de Chat o de Trabajar.
    public let instancia: String

    /// Máximo de ventanas de trabajo abiertas a la vez. Una más no se registra ni se restaura.
    public static let maximo = 8

    public init(superficie: Superficie, instancia: String = "principal") {
        self.superficie = superficie
        self.instancia = instancia
    }

    /// Ventana nueva de la superficie. Cada una de Chat o de Trabajar recibe su propia instancia.
    public static func nueva(_ superficie: Superficie) -> IdVentanaTrabajo {
        switch superficie {
        case .chat, .trabajar: return IdVentanaTrabajo(superficie: superficie, instancia: UUID().uuidString.lowercased())
        case .galeria, .comparador, .estudio: return IdVentanaTrabajo(superficie: superficie)
        }
    }

    public var titulo: String { superficie.titulo }

    /// Formato cerrado: 1 a 64 caracteres ASCII en minúsculas, dígitos o guiones.
    public var valido: Bool {
        (1...64).contains(instancia.count)
            && instancia.allSatisfy { caracter in
                caracter.isASCII && (caracter.isNumber || caracter == "-"
                    || (caracter.isLetter && caracter.lowercased() == String(caracter)))
            }
    }

    /// Descarta valores no válidos y duplicados, y conserva como máximo ocho ventanas.
    public static func saneadas(_ lista: [IdVentanaTrabajo]) -> [IdVentanaTrabajo] {
        var vistas: Set<IdVentanaTrabajo> = []
        return lista.compactMap { id in
            guard id.valido, Superficie.disponibles.contains(id.superficie), !vistas.contains(id) else { return nil }
            vistas.insert(id)
            return id
        }.prefix(IdVentanaTrabajo.maximo).map { $0 }
    }
}
