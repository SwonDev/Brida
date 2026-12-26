//
//  PanelGlobal.swift — panel tipo Spotlight con Ctrl+⌘K
//
//  Un único destino para el atajo: abre resultados por significado con modo
//  y procedencia visibles. El estado vive en la escena; no hay sondeo ni
//  consulta al abrir, solo cuando la persona escribe y pulsa «Buscar».
//

import Observation
import SwiftUI

@Observable
@MainActor
final class PanelGlobal {
    var abierto = false
    var consulta = ""
    /// Incrementado al cerrar la búsqueda cuando no había otro control enfocado:
    /// el disparador «Buscar» recupera el foco de teclado y de VoiceOver.
    private(set) var solicitudesFocoDisparador = 0

    func abrir() {
        abierto = true
    }

    /// ⌘K alterna: abre el panel cerrado y lo cierra abierto, como Spotlight.
    /// Al abrir con el atajo se parte de una caja limpia; una consulta puesta
    /// por un enlace (`brida://buscar?q=…`) se conserva.
    func alternar() {
        if !abierto { consulta = "" }
        abierto.toggle()
    }

    func devolverFocoADisparador() {
        solicitudesFocoDisparador += 1
    }
}
