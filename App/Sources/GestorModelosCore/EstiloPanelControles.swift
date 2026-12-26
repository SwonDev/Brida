//
//  EstiloPanelControles.swift — cómo se reconoce un control en cada estilo, igual en la app y en la barra de menús
//

extension EstiloPanel {
    /// Un control de este estilo se reconoce por su relleno; en los demás, por su borde.
    public var controlesSinBorde: Bool {
        switch self {
        case .cristal, .suave, .escalon, .relieve, .pliegue: true
        case .caja, .regla, .bloque, .laca, .garabato, .tinta, .cenefa: false
        }
    }

    /// La sombra difusa que la caja deja debajo. Con cristal se transparenta: cuenta para el contraste de lo de dentro.
    public func sombra(oscuro: Bool) -> (opacidad: Double, radio: Double, caida: Double)? {
        switch self {
        case .cristal: (oscuro ? 0.28 : 0.09, 14, 8)
        case .suave: (oscuro ? 0.32 : 0.12, 16, 9)
        case .laca: (oscuro ? 0.4 : 0.14, 12, 8)
        case .relieve: (oscuro ? 0.4 : 0.14, 3, 1.5)
        case .pliegue: (oscuro ? 0.34 : 0.12, 5, 3)
        case .caja, .regla, .bloque, .escalon, .garabato, .tinta, .cenefa: nil
        }
    }
}
