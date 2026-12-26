//
//  AnchoDeLista.swift — una lista se monta con el ancho que va a tener
//
//  Las columnas de una rejilla dependen de su ancho, y el ancho solo se sabe después de colocarla. Empezando por cero, cada
//  visita creaba las tarjetas en una columna que ocupaba la sección entera, las medía y las dibujaba así, y en la misma
//  parada las rehacía en cuatro. Aquí se recuerda lo que midió la última vez y se corrige con lo que haya cambiado la zona de
//  secciones desde entonces. Si aun así no acierta, la medida de verdad llega después, como siempre.
//

import SwiftUI

@MainActor
enum AnchoDeLista {
    private static var recordados: [String: (ancho: CGFloat, sitio: CGFloat)] = [:]

    /// Lo que medirá al montarse; `siNoSeSabe`, si aún no hay de dónde sacarlo.
    static func alMontar(_ lista: String, siNoSeSabe: CGFloat = 0) -> CGFloat {
        let sitio = MedidaVariante.sitio
        guard sitio > 0 else { return siNoSeSabe }
        // La primera vez, la zona de secciones menos los márgenes que llevan todas.
        guard let ultimo = recordados[lista] else { return max(0, sitio - 2 * Estilo.espacioMargen) }
        return max(0, ultimo.ancho + sitio - ultimo.sitio)
    }

    static func anotar(_ ancho: CGFloat, de lista: String) { recordados[lista] = (ancho, MedidaVariante.sitio) }

    static func sabe(_ lista: String) -> Bool { recordados[lista] != nil }

    /// Olvida lo medido (pruebas).
    static func olvidar() { recordados = [:] }
}
