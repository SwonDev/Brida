//
//  FichaTema.swift — todo lo que un tema decide: color, forma, letra, iconos, fondo, aire y movimiento
//
//  Los colores están en `PaletasTemas.swift`. Qué quiere contar cada tema, en DESIGN.md («Temas»).
//

/// Radios y grosores de un tema, en puntos.
public struct FormaTema: Hashable, Sendable {
    public var radioPanel: Double
    public var radioControl: Double
    /// Insignias y recuentos.
    public var radioInsignia: Double
    public var grosorPanel: Double
    public var grosorControl: Double

    public init(panel: Double = 0, control: Double = 0, insignia: Double? = nil,
                grosorPanel: Double = 1, grosorControl: Double = 1) {
        radioPanel = panel
        radioControl = control
        radioInsignia = insignia ?? control
        self.grosorPanel = grosorPanel
        self.grosorControl = grosorControl
    }
}

public struct FichaTema: Hashable, Sendable {
    public var paletas: ParPaletas
    public var panel: EstiloPanel = .caja
    public var forma = FormaTema()
    public var seleccion: MarcaSeleccion = .invertida
    public var letra: LetraBrida = .brida
    public var titulo: TituloBrida = .pixel
    public var iconos: EstiloIconos = .pixel
    public var dibujo: DibujoFondo = .ondas
    public var densidad: DensidadBrida = .normal
    public var movimiento: CaracterMovimiento = .sereno
    /// Cuánto deja ver el escritorio, de 0 (opaco) a 1.
    public var cristal: Double = 0
    public var voces: Set<VozEstilo> = [.tecnica]
}

extension TemaBrida {
    public var ficha: FichaTema { Self.fichas[self] ?? FichaTema(paletas: AcentoBrida.turquesa.paletas) }

    private static let fichas = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.crear()) })

    private func crear() -> FichaTema {
        switch self {
        case .brida: FichaTema(paletas: AcentoBrida.turquesa.paletas)
        case .vidrio:
            FichaTema(paletas: .vidrio, panel: .cristal, forma: FormaTema(panel: 16, control: 9, insignia: 10),
                      seleccion: .tinte, letra: .hanken, titulo: .grotesca, iconos: .linea, dibujo: .corriente,
                      movimiento: .fluido, cristal: 0.75, voces: [.serena])
        case .rotativa:
            FichaTema(paletas: .rotativa, panel: .regla, seleccion: .subrayado, letra: .prensa, titulo: .editorial,
                      iconos: .linea, dibujo: .trama, densidad: .amplia, movimiento: .papel, voces: [.editorial])
        case .hormigon:
            FichaTema(paletas: .hormigon, panel: .bloque, forma: FormaTema(grosorPanel: 2, grosorControl: 2),
                      seleccion: .bloque, letra: .archivo, titulo: .cartel, iconos: .solido, dibujo: .encofrado,
                      movimiento: .seco, voces: [.rotunda])
        case .fosforo:
            FichaTema(paletas: .fosforo, seleccion: .bloque, letra: .consola, titulo: .terminal, iconos: .pixel,
                      dibujo: .barrido, densidad: .compacta, movimiento: .pixel, voces: [.tecnica])
        case .carta:
            FichaTema(paletas: .carta, forma: FormaTema(panel: 3, control: 3), seleccion: .tinte, letra: .schibsted,
                      titulo: .cursiva, iconos: .linea, dibujo: .isobatas, movimiento: .papel,
                      voces: [.editorial, .serena])
        case .cuaderno:
            FichaTema(paletas: .cuaderno, panel: .garabato,
                      forma: FormaTema(panel: 14, control: 11, grosorPanel: 1.5, grosorControl: 1.5),
                      seleccion: .rotulador, letra: .cuaderno, titulo: .mano, iconos: .mano, dibujo: .grafito,
                      densidad: .amplia, movimiento: .papel, voces: [.cercana])
        case .laca:
            FichaTema(paletas: .laca, panel: .laca, forma: FormaTema(panel: 14, control: 14),
                      seleccion: .bloque, letra: .figtree, titulo: .laca, iconos: .linea, dibujo: .polvo,
                      movimiento: .mecanico, voces: [.editorial, .serena])
        case .invernadero:
            FichaTema(paletas: .invernadero, panel: .suave, forma: FormaTema(panel: 22, control: 14),
                      seleccion: .bloque, letra: .rubik, titulo: .redonda, iconos: .duotono, dibujo: .hojas,
                      densidad: .amplia, movimiento: .organico, voces: [.cercana])
        case .cielo:
            FichaTema(paletas: .cielo, panel: .suave, forma: FormaTema(panel: 18, control: 14),
                      seleccion: .tinte, letra: .figtree, titulo: .grotesca, iconos: .solido, dibujo: .horizonte,
                      movimiento: .fluido, voces: [.serena, .cercana])
        case .sintonia:
            FichaTema(paletas: .sintonia, panel: .relieve, forma: FormaTema(panel: 9, control: 6),
                      seleccion: .piloto, letra: .host, titulo: .fina, iconos: .linea, dibujo: .altavoz,
                      movimiento: .mecanico, voces: [.serena, .tecnica])
        case .tinta:
            FichaTema(paletas: .tinta, panel: .tinta, seleccion: .bloque, letra: .literata, titulo: .libro,
                      iconos: .solido, dibujo: .tramado, densidad: .amplia, movimiento: .seco,
                      voces: [.editorial])
        case .cartucho:
            FichaTema(paletas: .cartucho, panel: .escalon, forma: FormaTema(panel: 8, control: 4),
                      seleccion: .bloque, dibujo: .pixeles, movimiento: .pixel, voces: [.tecnica])
        case .azulejo:
            FichaTema(paletas: .azulejo, panel: .cenefa, forma: FormaTema(panel: 11, control: 5, insignia: 4, grosorPanel: 1.5),
                      seleccion: .bloque, letra: .atkinson, titulo: .laca, iconos: .duotono, dibujo: .azulejos,
                      movimiento: .organico, voces: [.editorial, .cercana])
        case .papiroflexia:
            FichaTema(paletas: .papiroflexia, panel: .pliegue, forma: FormaTema(panel: 15, control: 4),
                      seleccion: .tinte, letra: .figtree, titulo: .fina, iconos: .linea, dibujo: .pliegues,
                      densidad: .amplia, movimiento: .papel, voces: [.serena, .cercana])
        }
    }
}
