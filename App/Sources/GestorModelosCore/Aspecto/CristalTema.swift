//
//  CristalTema.swift — cuánto se ve el escritorio sin que se pierda una letra
//
//  Detrás de la ventana va el material `fullScreenUI` de macOS y encima un velo con el color del tema. El velo
//  se aclara con el ajuste hasta el punto en que el texto deja de leerse sobre el peor escritorio posible; los
//  textos secundarios se refuerzan lo justo para lo que asoma.
//

public struct CristalTema: Hashable, Sendable {
    /// Lo más claro y lo más oscuro que el material deja pasar, medido en macOS 27 con el escritorio en blanco y
    /// en negro puros. En claro sobre negro no es igual en toda la ventana: vale lo de arriba, junto a la marca, que es lo
    /// más oscuro. Un color saturado cae siempre entre los dos.
    static func extremos(oscuro: Bool) -> [ColorTema] {
        oscuro ? [ColorTema(0x9F9FA1), ColorTema(0x212124)] : [ColorTema(0xF0F0F0), ColorTema(0x6E6E70)]
    }

    /// Contraste que conserva el texto principal con el cristal al máximo.
    static let contrasteMinimo = 5.2
    /// Cuánto tiñe su texto a un control de relleno mientras se pulsa: también ahí tiene que leerse.
    public static let tintePulsado = 0.12

    /// Cuánto tiñe el acento a lo elegido en los estilos que marcan con un tinte.
    public static let tinteElegido = 0.16

    /// Opacidad del velo sobre el material, de `minima` a 1.
    public let velo: Double
    /// Opacidad de las superficies con datos.
    public let superficie: Double
    /// Opacidad de la barra lateral y las cabeceras.
    public let cromo: Double
    /// La paleta, con los textos reforzados para lo que asoma.
    public let paleta: PaletaTema
    /// El fondo de la ventana sobre lo más claro y lo más oscuro que puede asomar. Vacío sin cristal.
    private let detras: [ColorTema]

    /// `cantidad` va de 0, opaco, a 1.
    public init(_ paleta: PaletaTema, oscuro: Bool, cantidad: Double) {
        let t = min(1, max(0, cantidad))
        guard t > 0 else {
            (velo, superficie, cromo, self.paleta, detras) = (1, 1, 1, paleta, [])
            return
        }
        let extremos = Self.extremos(oscuro: oscuro)
        // Una barra con tinta propia manda sobre su fondo: el velo sale del texto que peor lo tiene.
        let minimo = stride(from: 0.2, through: 1, by: 0.01).first { velo in
            extremos.allSatisfy { escritorio in
                [paleta.fondo, paleta.tono].allSatisfy {
                    let detras = escritorio.mezclado(con: $0, peso: velo)
                    let pulsado = detras.mezclado(con: paleta.texto, peso: Self.tintePulsado)
                    guard paleta.texto.contraste(con: detras) >= Self.contrasteMinimo,
                          paleta.texto.contraste(con: pulsado) >= PaletaTema.minimoLetra else { return false }
                    // Lo elegido va sobre el acento diluido, ya con el refuerzo que necesita aquí.
                    let acento = paleta.acento.legible(sobre: [detras], minimo: PaletaTema.minimoLetra,
                                                       hacia: ColorTema(oscuro ? 0xFFFFFF : 0x000000))
                    let elegido = detras.mezclado(con: acento, peso: Self.tinteElegido)
                    return paleta.texto.contraste(con: elegido) >= PaletaTema.minimoLetra
                }
            }
        } ?? 1
        let velo = 1 - t * (1 - minimo)
        self.velo = velo
        superficie = 1 - t * 0.3
        cromo = 1 - t * 0.85
        let asoma = extremos.flatMap { escritorio in
            [paleta.fondo, paleta.tono].map { escritorio.mezclado(con: $0, peso: velo) }
        }
        detras = asoma
        let superficies = asoma.flatMap { detras in
            [paleta.superficie, paleta.relleno, paleta.hover].map { detras.mezclado(con: $0, peso: 1 - t * 0.3) }
        }
        self.paleta = paleta.legible(tambienSobre: asoma + superficies, oscuro: oscuro)
    }

    /// Una superficie con datos, tal como queda sobre lo que puede asomar por el cristal.
    public var superficies: [ColorTema] {
        [paleta.superficie] + detras.map { $0.mezclado(con: paleta.superficie, peso: superficie) }
    }

    /// Lo que se separa una regla de su fondo, como mínimo, con cualquier escritorio detrás.
    static let contrasteRegla = 1.2

    /// Una regla o un borde de adorno. Con cristal, un color fijo desaparece en cuanto el escritorio se le parece:
    /// va con la tinta del texto, tan diluida que sobre el fondo del tema pesa lo mismo que el color original.
    public func regla(_ campo: KeyPath<PaletaTema, ColorTema>) -> (color: ColorTema, opacidad: Double) {
        let color = paleta[keyPath: campo]
        guard !detras.isEmpty else { return (color, 1) }
        let peso = color.contraste(con: paleta.fondo)
        let opacidad = stride(from: 0.04, to: 1, by: 0.02).first { opacidad in
            func contraste(_ fondo: ColorTema) -> Double {
                fondo.mezclado(con: paleta.texto, peso: opacidad).contraste(con: fondo)
            }
            return contraste(paleta.fondo) >= peso && detras.allSatisfy { contraste($0) >= Self.contrasteRegla }
        } ?? 1
        return (paleta.texto, opacidad)
    }
}
