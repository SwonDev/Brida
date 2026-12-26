//
//  PlacaIconoBrida.swift — un icono con el color de su familia, y las teclas de un atajo dibujadas como teclas
//

import GestorModelosCore
import SwiftUI

/// Un icono sobre una placa con el color de su familia. Solo donde se mezclan cosas distintas: ahí el color dice de qué
/// clase es cada una antes de leerla. En una lista de cosas iguales no distinguiría nada.
struct PlacaIconoBrida: View {
    static let lado: CGFloat = 26

    let icono: IconoBrida
    let familia: FamiliaColor
    /// La fila va marcada con un color macizo: la placa se aparta de él.
    var sobreMarca = false
    var ladoPropio = Self.lado

    var body: some View {
        let tinta = TemaActivo.compartido.colores.tintas[familia]
        let aparte = sobreMarca && [.bloque, .invertida].contains(Estilo.ficha.seleccion)
        IconoPixel(icono)
            .foregroundStyle(aparte ? Estilo.texto : tinta?.icono ?? Estilo.texto)
            .frame(width: ladoPropio, height: ladoPropio)
            .background(aparte ? Estilo.superficieOpaca : tinta?.placa ?? Estilo.relleno, in: Estilo.formaMenuda)
            .accessibilityHidden(true)
    }
}

extension Estilo {
    /// La forma del estilo en una pieza de unos 20 puntos: con la esquina entera de un control saldría redonda.
    static var formaMenuda: FormaTemaPieza {
        var pequena = ficha
        pequena.forma.radioControl = min(7, pequena.forma.radioControl)
        return FormaTemaPieza(.control, ficha: pequena)
    }
}

/// Un atajo dibujado como lo que hay que pulsar: una tecla por símbolo. Decorativo: quien lo lleva dice el atajo.
struct TeclasBrida: View {
    let teclas: [String]

    init(_ atajo: String) { teclas = Self.separar(atajo) }

    /// «⌘⇧F» → ⌘, ⇧, F. Una tecla con nombre va entera. Función pura (pruebas).
    static func separar(_ atajo: String) -> [String] {
        let modificadores: Set<Character> = ["⌘", "⌃", "⌥", "⇧"]
        let limpio = atajo.trimmingCharacters(in: .whitespaces)
        let delante = limpio.prefix { modificadores.contains($0) }
        let resto = limpio.dropFirst(delante.count).trimmingCharacters(in: .whitespaces)
        return delante.map(String.init) + (resto.isEmpty ? [] : [resto])
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(teclas.enumerated()), id: \.offset) { _, tecla in
                Text(tecla)
                    .font(Estilo.mono(11))
                    .foregroundStyle(Estilo.textoEnfasis)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, tecla.count > 1 ? 6 : 0)
                    .frame(minWidth: Estilo.escalado(19), minHeight: Estilo.escalado(18))
                    .background {
                        // El canto de abajo, más grueso, es lo que la hace tecla.
                        ZStack {
                            Estilo.formaMenuda.fill(Estilo.lineaFuerte).offset(y: 1)
                            Estilo.formaMenuda.fill(Estilo.superficieOpaca)
                            Estilo.formaMenuda.strokeBorder(Estilo.lineaFuerte, lineWidth: 1)
                        }
                    }
            }
        }
        .accessibilityHidden(true)
    }
}
