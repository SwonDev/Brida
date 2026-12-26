//
//  TemaBrida.swift — los temas de Brida, compartidos por la app, la barra de menús y el widget
//
//  Un tema es completo: superficies, forma, letra, iconos, fondo y movimiento propios. Un cambio de color no es
//  otro tema: por eso «Brida», el de siempre, es uno solo con seis acentos.
//

public enum TemaBrida: String, CaseIterable, Identifiable, Codable, Sendable {
    case vidrio, brida, rotativa, hormigon, fosforo, carta, cuaderno
    case laca, invernadero, cielo, sintonia, tinta, cartucho, azulejo, papiroflexia

    public var id: String { rawValue }

    /// Con el que sale Brida si la persona no ha elegido otro.
    public static let deFabrica: TemaBrida = .vidrio
}

/// El color del tema «Brida». Cada uno trae el acento y el tono del fondo; todo lo demás es común.
public enum AcentoBrida: String, CaseIterable, Identifiable, Codable, Sendable {
    case turquesa, grafito, ambar, coral, violeta, bosque

    public var id: String { rawValue }

    /// El tono es el 58 % del salto entre el fondo y el color de su tabla en DESIGN.md.
    var paletas: ParPaletas {
        switch self {
        case .turquesa: .clasica(acento: (0x0B6E77, 0x7FD8D0), tono: (0xF3F3F3, 0x1A1A1A))
        case .grafito: .clasica(acento: (0x434D57, 0xADB7C1), tono: (0xF6F6F7, 0x191B1D))
        case .ambar: .clasica(acento: (0x8C4A00, 0xFFBE55), tono: (0xF8F4ED, 0x1B170F))
        case .coral: .clasica(acento: (0xA5342A, 0xFF978E), tono: (0xF8F2F1, 0x1B1314))
        case .violeta: .clasica(acento: (0x6741A5, 0xC5ACFF), tono: (0xF6F3F9, 0x1A1521))
        case .bosque: .clasica(acento: (0x24643C, 0x7BCB91), tono: (0xF3F8F5, 0x121B14))
        }
    }
}

/// Un tema con su acento, escrito con un solo nombre. Los acentos fueron temas: «coral» sigue queriendo decir
/// «Brida con acento coral» en las preferencias, los estilos guardados, el icono del Dock y las órdenes.
public struct BaseEstilo: RawRepresentable, CaseIterable, Identifiable, Hashable, Sendable {
    public let tema: TemaBrida
    /// Solo en «Brida», y solo si no es el turquesa de la marca.
    public let acento: AcentoBrida?

    public init(_ tema: TemaBrida, acento: AcentoBrida? = nil) {
        self.tema = tema
        self.acento = tema == .brida && acento != .turquesa ? acento : nil
    }

    public init?(rawValue: String) {
        if let tema = TemaBrida(rawValue: rawValue) {
            self.init(tema)
        } else if let acento = AcentoBrida(rawValue: rawValue) {
            self.init(.brida, acento: acento)
        } else {
            return nil
        }
    }

    public var rawValue: String { acento?.rawValue ?? tema.rawValue }
    public var id: String { rawValue }

    public static let brida = BaseEstilo(.brida)
    /// Los temas y, detrás, «Brida» con cada uno de sus otros acentos.
    public static let allCases = TemaBrida.allCases.map { BaseEstilo($0) }
        + AcentoBrida.allCases.filter { $0 != .turquesa }.map { BaseEstilo(.brida, acento: $0) }

    public var ficha: FichaTema { AspectoBrida(base: self).ficha }
}
