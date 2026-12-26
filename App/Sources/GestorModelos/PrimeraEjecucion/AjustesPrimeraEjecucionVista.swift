//
//  AjustesPrimeraEjecucionVista.swift: reentrada del asistente desde Ajustes
//

import SwiftUI

struct AjustesPrimeraEjecucionVista: View {
    @State private var abierto = false
    @State private var puestaEnMarcha = false

    var body: some View {
        PanelBrida(titulo: TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.001"),
                   detalle: TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.002")) {
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.003")) { abierto = true }
                    .buttonStyle(.bridaSecundario)
                    .anclaAjuste("primera-ejecucion.boton")
                Button(TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.004")) { puestaEnMarcha = true }
                    .buttonStyle(.bridaSecundario)
                    .anclaAjuste("primera-ejecucion.puesta-en-marcha")
            }
        }
        .id("primera-ejecucion.panel")
        .hojaBrida(isPresented: $abierto, titulo: TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.005")) {
            VistaAsistentePrimeraEjecucion()
        }
        .hojaBrida(isPresented: $puestaEnMarcha, titulo: TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.006"),
                   anchoMaximo: 1120, pieFijo: true) {
            VistaPuestaEnMarcha()
        }
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var primeraEjecucion: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "primera-ejecucion", titulo: TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.001"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "primera-ejecucion.boton", control: TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.007"),
                    terminos: [TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.008"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.009"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.010"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.011"),
                               TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.012"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.013"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.014"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.015"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.016"), "mac"],
                    ancla: "primera-ejecucion.panel"),
                EntradaIndiceAjustes(
                    id: "primera-ejecucion.puesta-en-marcha", control: TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.017"),
                    terminos: [TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.008"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.018"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.019"), "uso",
                               TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.020"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.021"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.022"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.023"),
                               TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.024"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.025"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.026"), TextosZona02b.texto("zona02b.primeraejecucionajustesprimeraej.027")],
                    ancla: "primera-ejecucion.panel"),
            ])
    }
}
