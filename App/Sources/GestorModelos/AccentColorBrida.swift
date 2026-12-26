//
//  AccentColorBrida.swift — acento de la app
//
//  `AccentColor` es el color de acento que AppKit aplica a los controles
//  nativos: texto seleccionado, aro de foco y controles con tinte. Es fijo, así que
//  lleva el acento del estilo de fábrica: con otro color, lo poco nativo que se ve
//  parecía un error. El catálogo `AccentColors.xcassets` y la clave
//  `NSAccentColorName` del Info.plist leen estos valores.
//

import AppKit
import SwiftUI

enum AccentColorBrida {
    /// Acento de Vidrio en claro.
    static let hexClaro: UInt32 = 0x0A6971
    /// Acento de Vidrio en oscuro.
    static let hexOscuro: UInt32 = 0x7FD8D0
    /// Nombre del color en el catálogo de recursos de la app.
    static let nombreAsset = "AccentColor"

    /// El mismo par dinámico; se usa donde SwiftUI necesita
    /// el color en código (el catálogo cubre los controles nativos de AppKit).
    static var color: Color { Paleta.dinamica(hexClaro, hexOscuro) }

    /// Color NS dinámico con el mismo nombre que el asset, para comprobar en
    /// pruebas que claro y oscuro resuelven a los valores de DESIGN.md.
    static var nsColor: NSColor {
        NSColor(name: NSColor.Name(nombreAsset)) { apariencia in
            let oscura = apariencia.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return Paleta.nsColor(oscura ? hexOscuro : hexClaro)
        }
    }
}
