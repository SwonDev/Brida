//
//  ColorBarra.swift — un color de la pantalla y sus formatos de texto
//
//  Se guarda en sRGB extendido, sin recortar: un color de una pantalla cae fuera de 0 a 1 y así no se pierde. Los
//  formatos son los de CSS: hexadecimal, rgb(), hsl() y oklch().
//

import AppKit
import Foundation

struct ColorBarra: Codable, Equatable, Hashable, Sendable {
    let rojo: Double
    let verde: Double
    let azul: Double

    /// Con seis decimales: de sobra para no cambiar lo que se copia, y dos muestras del mismo color son iguales.
    init(rojo: Double, verde: Double, azul: Double) {
        func redondo(_ valor: Double) -> Double { (valor * 1_000_000).rounded() / 1_000_000 }
        self.rojo = redondo(rojo)
        self.verde = redondo(verde)
        self.azul = redondo(azul)
    }

    init?(desde color: NSColor) {
        guard let srgb = color.usingColorSpace(.extendedSRGB) else { return nil }
        self.init(rojo: srgb.redComponent, verde: srgb.greenComponent, azul: srgb.blueComponent)
    }

    /// Los tres canales de 0 a 255. Lo que no cabe en sRGB se queda en el borde.
    var bytes: (rojo: UInt8, verde: UInt8, azul: UInt8) {
        func byte(_ valor: Double) -> UInt8 { UInt8((min(1, max(0, valor)) * 255).rounded()) }
        return (byte(rojo), byte(verde), byte(azul))
    }

    /// Si HEX, RGB y HSL no pueden decirlo exacto. Medio escalón de 8 bits es redondeo, no otro color.
    var fueraDeSRGB: Bool {
        let margen = 0.5 / 255
        return [rojo, verde, azul].contains { !(-margen...1 + margen).contains($0) }
    }

    /// Lo que se escribe en HEX, RGB y HSL.
    private static func rgb(_ color: ColorBarra) -> (r: Double, g: Double, b: Double) {
        let bytes = color.bytes
        return (Double(bytes.rojo) / 255, Double(bytes.verde) / 255, Double(bytes.azul) / 255)
    }

    static func hsl(_ color: ColorBarra) -> (h: Double, s: Double, l: Double) {
        let (r, g, b) = rgb(color)
        let maximo = max(r, g, b), minimo = min(r, g, b)
        let diferencia = maximo - minimo
        let luz = (maximo + minimo) / 2
        guard diferencia > 0 else { return (0, 0, luz * 100) }
        let saturacion = diferencia / (1 - abs(2 * luz - 1))
        let matiz: Double
        switch maximo {
        case r: matiz = ((g - b) / diferencia).truncatingRemainder(dividingBy: 6)
        case g: matiz = (b - r) / diferencia + 2
        default: matiz = (r - g) / diferencia + 4
        }
        var grados = matiz * 60
        if grados < 0 { grados += 360 }
        return (grados, saturacion * 100, luz * 100)
    }

    /// Con las matrices de CSS Color 4, que son las de los navegadores.
    static func oklch(_ color: ColorBarra) -> (l: Double, c: Double, h: Double) {
        func lineal(_ valor: Double) -> Double {
            let tamano = abs(valor)
            return tamano <= 0.04045 ? valor / 12.92 : copysign(pow((tamano + 0.055) / 1.055, 2.4), valor)
        }
        let rojo = lineal(color.rojo), verde = lineal(color.verde), azul = lineal(color.azul)
        let l = 0.4122214695 * rojo + 0.5363325373 * verde + 0.0514459933 * azul
        let m = 0.2119034958 * rojo + 0.6806995506 * verde + 0.1073969535 * azul
        let s = 0.0883024592 * rojo + 0.2817188391 * verde + 0.6299787017 * azul
        let l1 = cbrt(l), m1 = cbrt(m), s1 = cbrt(s)
        let luz = 0.2104542683 * l1 + 0.7936177747 * m1 - 0.0040720430 * s1
        let a = 1.9779985324 * l1 - 2.4285922420 * m1 + 0.4505937096 * s1
        let b = 0.0259040425 * l1 + 0.7827717125 * m1 - 0.8086757549 * s1
        let croma = hypot(a, b)
        guard croma >= 0.0005 else { return (luz, 0, 0) }
        var grados = atan2(b, a) * 180 / .pi
        if grados < 0 { grados += 360 }
        return (luz, croma, grados)
    }
}

enum FormatoColor: String, CaseIterable, Codable, Sendable {
    case hex, rgb, hsl, oklch

    var titulo: String { TextosCuentagotas.t("color.formato.\(rawValue)") }

    /// Si vale también para los colores que no caben en sRGB.
    var esExacto: Bool { self == .oklch }

    func texto(_ color: ColorBarra) -> String {
        let bytes = color.bytes
        switch self {
        case .hex:
            return String(format: "#%02X%02X%02X", bytes.rojo, bytes.verde, bytes.azul)
        case .rgb:
            return "rgb(\(bytes.rojo), \(bytes.verde), \(bytes.azul))"
        case .hsl:
            let (h, s, l) = ColorBarra.hsl(color)
            return "hsl(\(Self.decimal(h)), \(Self.decimal(s))%, \(Self.decimal(l))%)"
        case .oklch:
            let (l, c, h) = ColorBarra.oklch(color)
            return String(format: "oklch(%.4f %.4f %.2f)", locale: Self.posix, l, c, h)
        }
    }

    private static let posix = Locale(identifier: "en_US_POSIX")

    /// Con un decimal, y solo si hace falta. Sin él, HSL devuelve otro color casi siempre.
    private static func decimal(_ valor: Double) -> String {
        let texto = String(format: "%.1f", locale: posix, valor)
        return texto.hasSuffix(".0") ? String(texto.dropLast(2)) : texto
    }
}
