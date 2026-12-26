//
//  Estilo+Consistencia.swift — tokens compartidos
//
//  DESIGN.md fija la escala de espacio (4 · 8 · 12 · 16 · 24 · 32), la
//  tipográfica (22 · 17 · 15 · 13 · 12 · 10) y el foco visible de 2 pt.
//  Las pantallas de Motores, Estudio, Ajustes, Asistente, Capacidad,
//  Historial y Favoritos toman de aquí los anchos de columna y los mínimos
//  que antes estaban escritos como números sueltos en cada vista.
//

import SwiftUI

extension Estilo {
    /// Foco visible de 2 pt, según «Accesibilidad» de DESIGN.md.
    static let grosorFoco: CGFloat = 2

    /// Anchos de la columna de clave en `FilaClaveValor`, de menor a mayor.
    static let anchoClaveCompacta: CGFloat = 64
    static let anchoClaveCorta: CGFloat = 104
    static let anchoClaveMedia: CGFloat = 120
    static let anchoClaveAncha: CGFloat = 136

    /// Anchos mínimos e ideales de los paneles y hojas con texto libre.
    static let anchoPanelMinimo: CGFloat = 360
    static let anchoPanelIdeal: CGFloat = 460
    static let anchoHojaMinimo: CGFloat = 400
    static let anchoHojaIdeal: CGFloat = 480
    /// Etiqueta corta alineada a la izquierda en las filas de Ajustes.
    static let anchoEtiquetaCorta: CGFloat = 72
    /// Columnas de la tabla de benchmarks de Motores.
    static var anchoColumnaNombre: CGFloat { Estilo.escalado(168) }
    static var anchoColumnaMetrica: CGFloat { Estilo.escalado(116) }
    static var anchoColumnaCifra: CGFloat { Estilo.escalado(104) }
    static var altoCompositorMinimo: CGFloat { altoControl + espacioMicro }

    /// Cifra destacada de una tarjeta: comparte el rol `tituloVista`.
    static var cifraTarjeta: Font { tituloVista }

    /// Etiqueta de una cifra secundaria: comparte el rol `ayuda`.
    static var pieCifra: TextoLectura { ayuda }
}
