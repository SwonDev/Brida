//
//  EscalaAcento.swift — «cuánto hay» en el color del estilo
//
//  Un mapa o una rejilla que dice cuánto usa un solo color: de la caja al acento. Así cada estilo tiene la suya y
//  nadie confunde una cantidad con un estado, que lleva verde, ámbar o rojo.
//

import SwiftUI

enum EscalaAcento {
    /// Opaco: el rótulo que va encima se mide contra este color, no contra lo que haya detrás del cristal.
    static func color(_ fraccion: Double) -> Color {
        Estilo.superficieOpaca.mix(with: Estilo.acento, by: min(1, max(0, fraccion)), in: .device)
    }

    /// La tinta que se lee encima: la del estilo si llega a 4,5:1 y, si no, blanco o negro, que siempre llegan.
    static func rotulo(sobre relleno: Color, en entorno: EnvironmentValues) -> Color {
        let fondo = luminancia(relleno, entorno)
        func contraste(_ color: Color) -> Float {
            let tinta = luminancia(color, entorno)
            return (max(tinta, fondo) + 0.05) / (min(tinta, fondo) + 0.05)
        }
        func mejor(_ uno: Color, _ otro: Color) -> Color { contraste(uno) >= contraste(otro) ? uno : otro }
        let propia = mejor(Estilo.texto, Estilo.superficieOpaca)
        return contraste(propia) >= 4.5 ? propia : mejor(.black, .white)
    }

    private static func luminancia(_ color: Color, _ entorno: EnvironmentValues) -> Float {
        let c = color.resolve(in: entorno)
        return 0.2126 * c.linearRed + 0.7152 * c.linearGreen + 0.0722 * c.linearBlue
    }
}
