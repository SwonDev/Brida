//
//  SintaxisTema.swift — los colores del código en cada estilo
//
//  Salen de una rueda de matices fríos, sin el verde y el rojo de lo que se pone y se quita ni el ámbar de los avisos: en
//  el código, el ámbar siempre es un aviso. Las palabras del lenguaje van con el acento del estilo si también es frío.
//  Todos se acercan al texto lo justo para leerse en AA sobre lo peor que pueden tener detrás.
//

public struct SintaxisTema: Hashable, Sendable {
    /// Cuánto tiñe a una línea ser nueva o quitada, y cuánto más a lo que cambia dentro de ella.
    public static let suave = 0.09, fuerte = 0.17

    public let clave, funcion, tipo, cadena, numero, comentario: ColorTema
    public let texto, renglon, aviso: ColorTema
    /// Los signos de lo que se pone y de lo que se quita.
    public let mas, menos: ColorTema
    /// Lo encontrado: el marco de cada coincidencia, que es un trazo, y el relleno de la que se mira con su texto encima.
    public let marco, hallado, sobreHallado: ColorTema
    /// Todo lo que puede quedar detrás del código.
    public let fondos: [ColorTema]

    /// `superficies` son los fondos de la tabla, con lo que asome por el cristal ya mezclado.
    public init(_ paleta: PaletaTema, sobre superficies: [ColorTema], oscuro: Bool, minimo: Double = PaletaTema.minimoLetra) {
        let fondos = superficies.flatMap { base in
            [base] + [paleta.activo, paleta.error].flatMap { tinte in
                let linea = base.mezclado(con: tinte, peso: Self.suave)
                return [linea, linea.mezclado(con: tinte, peso: Self.fuerte)]
            }
        }
        self.fondos = fondos
        let extremo = ColorTema(oscuro ? 0xFFFFFF : 0x000000)
        func letra(_ color: ColorTema) -> ColorTema { color.legible(sobre: fondos, minimo: minimo, hacia: extremo) }
        texto = letra(paleta.texto)
        renglon = letra(paleta.secundario)
        let ambar = letra(paleta.trabajando)
        aviso = ambar
        // En un estilo de papel, el secundario tira a ámbar: se acerca al texto lo justo para no parecer un aviso.
        comentario = (0...10).lazy.map { letra(paleta.secundario.mezclado(con: paleta.texto, peso: Double($0) / 10)) }
            .first { $0.distancia(a: ambar) >= Self.distinto } ?? letra(paleta.texto)
        mas = letra(paleta.activo)
        menos = letra(paleta.error)
        func matiz(_ grados: Double) -> ColorTema {
            letra(ColorTema(luz: oscuro ? 0.82 : 0.48, viveza: oscuro ? 0.11 : 0.14, grados: grados))
        }
        let acento = paleta.acento.matiz
        // Con un acento ámbar, o que quede a un paso de él, lo encontrado parecería un aviso: va en negativo.
        if acento.viveza >= Self.vivezaMinima, Self.ambares.contains(acento.grados) || paleta.acento.distancia(a: ambar) < Self.distinto {
            (marco, hallado, sobreHallado) = (texto, texto, paleta.superficie)
        } else {
            marco = paleta.acento.legible(sobre: fondos, minimo: PaletaTema.minimoTrazo, hacia: extremo)
            (hallado, sobreHallado) = (paleta.acento, paleta.sobreAcento)
        }
        if acento.viveza >= Self.vivezaMinima, Self.frios.contains(acento.grados) {
            // Los demás, por orden, los que más se apartan de él.
            let rueda = Self.matices.sorted { Self.separacion($0, acento.grados) > Self.separacion($1, acento.grados) }
            clave = letra(paleta.acento)
            (funcion, cadena, tipo, numero) = (matiz(rueda[0]), matiz(rueda[1]), matiz(rueda[2]), matiz(rueda[3]))
        } else {
            (cadena, funcion, numero, tipo, clave) = (matiz(Self.matices[0]), matiz(Self.matices[1]), matiz(Self.matices[2]),
                                                      matiz(Self.matices[3]), matiz(Self.matices[4]))
        }
    }

    /// Turquesa, azul, añil, violeta y rosa, igual de separados.
    private static let matices: [Double] = [190, 227, 264, 301, 338]
    private static let frios = 165.0...355.0
    private static let ambares = 35.0...110.0
    /// Lo que se tienen que apartar dos colores para no tomar uno por otro.
    private static let distinto = 0.12
    /// Por debajo es un gris, y no se distinguiría del texto.
    private static let vivezaMinima = 0.045

    private static func separacion(_ a: Double, _ b: Double) -> Double {
        let resta = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(resta, 360 - resta)
    }
}
