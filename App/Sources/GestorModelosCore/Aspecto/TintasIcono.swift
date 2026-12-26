//
//  TintasIcono.swift — el color que ayuda a encontrar una cosa de un vistazo
//
//  Donde se mezclan cosas distintas (la paleta ⌘K), cada familia lleva su color y siempre el mismo. Los colores son los
//  seis acentos de Brida, ajustados a la superficie de cada estilo; lo que ofrece el estilo con su propio acento son los
//  modelos. Los estilos de una sola tinta no los usan: un libro electrónico de colores dejaría de serlo.
//

/// De qué trata una fila cuando se mezclan varias cosas.
public enum FamiliaColor: String, CaseIterable, Sendable {
    case inicio, crear, modelos, sistema, cuenta, buscar, accion

    /// `nil`: el acento del estilo.
    var acento: AcentoBrida? {
        switch self {
        case .inicio, .modelos: nil
        case .crear: .violeta
        case .sistema: .grafito
        case .cuenta: .ambar
        case .buscar: .bosque
        case .accion: .coral
        }
    }
}

/// Una placa con su icono: los dos colores, ya legibles.
public struct TintaIcono: Hashable, Sendable {
    public let placa: ColorTema
    public let icono: ColorTema
}

extension TemaBrida {
    /// Papel de periódico, tubo de fósforo y tinta electrónica: su gracia es tener un color.
    public var esDeUnaTinta: Bool { [.rotativa, .fosforo, .tinta].contains(self) }
}

extension BaseEstilo {
    /// Cuánto tiñe la placa en los estilos que marcan con un tinte.
    static let tinteDePlaca = 0.16

    /// Los colores de una familia sobre la superficie del estilo. En los estilos rotundos la placa va maciza, como lo
    /// elegido; en los demás, teñida.
    public func tinta(_ familia: FamiliaColor, oscuro: Bool) -> TintaIcono {
        let ficha = ficha, paleta = ficha.paletas[oscuro: oscuro]
        let extremo = ColorTema(oscuro ? 0xFFFFFF : 0x000000)
        let color = tema.esDeUnaTinta ? paleta.acento : familia.acento?.paletas[oscuro: oscuro].acento ?? paleta.acento
        if ficha.seleccion == .bloque {
            let placa = color.legible(sobre: [paleta.superficie], minimo: PaletaTema.minimoTrazo, hacia: extremo)
            let contrario = ColorTema(placa.contraste(con: ColorTema(0xFFFFFF)) >= PaletaTema.minimoTrazo ? 0xFFFFFF : 0x000000)
            return TintaIcono(placa: placa, icono: contrario)
        }
        let placa = paleta.superficie.mezclado(con: color, peso: Self.tinteDePlaca)
        return TintaIcono(placa: placa, icono: color.legible(sobre: [placa, paleta.superficie], minimo: PaletaTema.minimoTrazo, hacia: extremo))
    }
}
