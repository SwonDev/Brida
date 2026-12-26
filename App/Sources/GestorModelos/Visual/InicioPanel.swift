//
//  InicioPanel.swift — composición de Inicio (pantalla de referencia)
//

import SwiftUI

struct InicioPanel: View {
    let datos: DatosPanel
    let liberacionRAM: EstadoLiberacionRAM
    var elegirPrimerModelo: (() -> Void)?
    let solicitarLiberacionRAM: () -> Void

    var body: some View {
        InicioGaleria(
            datos: datos,
            liberacionRAM: liberacionRAM,
            elegirPrimerModelo: elegirPrimerModelo,
            solicitarLiberacionRAM: solicitarLiberacionRAM)
    }
}
