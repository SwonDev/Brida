//
//  PaletaTema.swift — los colores de un tema en una apariencia, y el contraste que cumplen
//
//  Aquí están los valores; los nombres con los que los piden las vistas viven en `Estilo` y `DisenoBarra`.
//

import Foundation

/// Un color sRGB de 8 bits por canal, con la aritmética que hace falta para medir su contraste.
public struct ColorTema: Hashable, Sendable {
    public let hex: UInt32

    public init(_ hex: UInt32) { self.hex = hex }

    public var rojo: Double { Double((hex >> 16) & 0xFF) / 255 }
    public var verde: Double { Double((hex >> 8) & 0xFF) / 255 }
    public var azul: Double { Double(hex & 0xFF) / 255 }

    public init(rojo: Double, verde: Double, azul: Double) {
        func canal(_ v: Double) -> UInt32 { UInt32((min(1, max(0, v)) * 255).rounded()) }
        self.init(canal(rojo) << 16 | canal(verde) << 8 | canal(azul))
    }

    /// Luminancia relativa de WCAG 2.
    public var luminancia: Double {
        func lineal(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lineal(rojo) + 0.7152 * lineal(verde) + 0.0722 * lineal(azul)
    }

    /// Relación de contraste de WCAG 2, de 1 a 21.
    public func contraste(con otro: ColorTema) -> Double {
        let (a, b) = (luminancia, otro.luminancia)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Cuánto se separan sus tres canales, de 0 a √3.
    func distancia(a otro: ColorTema) -> Double {
        (pow(rojo - otro.rojo, 2) + pow(verde - otro.verde, 2) + pow(azul - otro.azul, 2)).squareRoot()
    }

    /// Este color con `peso` de `otro` encima.
    public func mezclado(con otro: ColorTema, peso: Double) -> ColorTema {
        ColorTema(rojo: rojo + (otro.rojo - rojo) * peso,
                  verde: verde + (otro.verde - verde) * peso,
                  azul: azul + (otro.azul - azul) * peso)
    }

    /// El mismo color, acercado a `extremo` lo justo para llegar a `minimo` sobre todos los `fondos`.
    /// Conserva el matiz mientras puede; si ni el extremo llega, devuelve el extremo.
    public func legible(sobre fondos: [ColorTema], minimo: Double, hacia extremo: ColorTema) -> ColorTema {
        for paso in 0...50 {
            let candidato = mezclado(con: extremo, peso: Double(paso) / 50)
            if fondos.allSatisfy({ candidato.contraste(con: $0) >= minimo }) { return candidato }
        }
        return extremo
    }

    /// Un color de OKLCH. Con la misma luz y la misma viveza, dos matices pesan lo mismo a la vista.
    public init(luz: Double, viveza: Double, grados: Double) {
        let a = viveza * cos(grados * .pi / 180), b = viveza * sin(grados * .pi / 180)
        let l = pow(luz + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(luz - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(luz - 0.0894841775 * a - 1.2914855480 * b, 3)
        func canal(_ v: Double) -> Double { v <= 0.0031308 ? max(0, v) * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        self.init(rojo: canal(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                  verde: canal(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                  azul: canal(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s))
    }

    /// Su matiz en OKLCH y cuánto se aparta del gris.
    public var matiz: (viveza: Double, grados: Double) {
        func lineal(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let (r, g, z) = (lineal(rojo), lineal(verde), lineal(azul))
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * z)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * z)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * z)
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        let grados = atan2(b, a) * 180 / .pi
        return ((a * a + b * b).squareRoot(), grados < 0 ? grados + 360 : grados)
    }
}

/// Colores de la barra lateral cuando el tema la viste distinto del resto de la ventana.
public struct PaletaBarraLateral: Hashable, Sendable {
    public let fondo, texto, secundario, hover, seleccion, sobreSeleccion: ColorTema
}

/// Los colores de un tema en claro o en oscuro.
public struct PaletaTema: Hashable, Sendable {
    public var fondo: ColorTema
    /// El color más lejano de `fondo` al que llega el dibujo animado.
    public var tono: ColorTema
    public var superficie: ColorTema
    public var relleno: ColorTema
    public var hover: ColorTema
    /// Relleno de un control secundario mientras se pulsa.
    public var pulsado: ColorTema
    public var linea: ColorTema
    public var lineaFuerte: ColorTema
    public var bordePanel: ColorTema
    public var bordeControl: ColorTema
    public var icono: ColorTema
    public var secundario: ColorTema
    public var cuerpo: ColorTema
    public var enfasis: ColorTema
    public var texto: ColorTema
    public var acento: ColorTema
    public var sobreAcento: ColorTema
    public var activo: ColorTema
    public var trabajando: ColorTema
    public var error: ColorTema
    public var sobreError: ColorTema
    public var desconocido: ColorTema
    public var barra: PaletaBarraLateral?

    /// Todo lo que puede quedar detrás de un texto.
    public var fondos: [ColorTema] { [fondo, tono, superficie, relleno, hover] }

    /// Los mínimos de WCAG AA, 4,5 y 3, con el margen que se pierde al redondear cada color a 8 bits.
    public static let minimoLetra = 4.6
    static let minimoTrazo = 3.08

    /// La misma paleta con cada texto, icono y borde legible también sobre `extras`: lo que asoma por el cristal.
    func legible(tambienSobre extras: [ColorTema], oscuro: Bool) -> PaletaTema {
        let extremo = ColorTema(oscuro ? 0xFFFFFF : 0x000000)
        let detras = fondos + extras
        func letra(_ c: ColorTema) -> ColorTema { c.legible(sobre: detras, minimo: Self.minimoLetra, hacia: extremo) }
        func trazo(_ c: ColorTema) -> ColorTema { c.legible(sobre: detras, minimo: Self.minimoTrazo, hacia: extremo) }
        var copia = self
        copia.texto = letra(texto)
        copia.enfasis = letra(enfasis)
        copia.cuerpo = letra(cuerpo)
        copia.secundario = letra(secundario)
        copia.activo = letra(activo)
        copia.trabajando = letra(trabajando)
        copia.error = letra(error)
        copia.desconocido = letra(desconocido)
        copia.acento = letra(acento)
        copia.icono = trazo(icono)
        copia.bordeControl = trazo(bordeControl)
        let opuesto = ColorTema(oscuro ? 0x000000 : 0xFFFFFF)
        copia.sobreAcento = sobreAcento.legible(sobre: [copia.acento], minimo: Self.minimoLetra, hacia: opuesto)
        copia.sobreError = sobreError.legible(sobre: [copia.error], minimo: Self.minimoLetra, hacia: opuesto)
        return copia
    }
}

extension ColorTema {
    /// Este tono de dibujo, acercado a `fondo` hasta que `letras` y `trazos` se lean encima.
    public func apartado(hacia fondo: ColorTema, letras: [ColorTema], trazos: [ColorTema]) -> ColorTema {
        for paso in 0...20 {
            let candidato = mezclado(con: fondo, peso: Double(paso) / 20)
            if letras.allSatisfy({ $0.contraste(con: candidato) >= PaletaTema.minimoLetra }),
               trazos.allSatisfy({ $0.contraste(con: candidato) >= PaletaTema.minimoTrazo }) { return candidato }
        }
        return fondo
    }
}

/// Un tema en sus dos apariencias.
public struct ParPaletas: Hashable, Sendable {
    public var claro: PaletaTema
    public var oscuro: PaletaTema

    public subscript(oscuro esOscuro: Bool) -> PaletaTema { esOscuro ? oscuro : claro }
}
