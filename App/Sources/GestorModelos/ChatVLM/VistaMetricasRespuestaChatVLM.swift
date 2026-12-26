//
//  VistaMetricasRespuestaChatVLM.swift — qué modelo ha respondido y cómo de rápido
//
//  Una línea con el modelo y la velocidad; al abrirla, todas las cifras que dio el motor. Las que no da se
//  nombran juntas al final, sin una fila de «sin dato» para cada una.
//

import GestorModelosCore
import SwiftUI

struct VistaMetricasRespuestaChatVLM: View {
    let modelo: String
    let metricas: MetricasRespuestaVLM?

    private static let anchoColumna: CGFloat = 230

    /// «Qwen3.5 9B · 38,2 tok/s», o solo el modelo si el motor no mide.
    static func resumen(modelo: String, metricas: MetricasRespuestaVLM?) -> String {
        [modelo.isEmpty ? nil : modelo, metricas?.decodeTokS.map(FormatoNumeros.tokS)]
            .compactMap(\.self).joined(separator: " · ")
    }

    var body: some View {
        let medidas = FilasMetricasChatVLM.medidas(metricas)
        let resumen = Self.resumen(modelo: modelo, metricas: metricas)
        if medidas.isEmpty {
            if !resumen.isEmpty {
                Text(verbatim: resumen).font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
            }
        } else {
            DesplegableBrida(resumen, secundario: true,
                             etiquetaAccesible: "\(resumen). \(TextosZona02a.t("chat.metricas.accesible"))") {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.anchoColumna), alignment: .leading)],
                              alignment: .leading, spacing: Estilo.espacioMicro) {
                        ForEach(medidas, id: \.etiqueta) { fila in
                            HStack(spacing: Estilo.espacioControl) {
                                Text(fila.etiqueta).foregroundStyle(Estilo.textoSecundario)
                                Text(fila.valor).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                            }
                            .font(Estilo.mono(12))
                        }
                    }
                    let faltan = FilasMetricasChatVLM.sinMedir(metricas)
                    if !faltan.isEmpty {
                        Text(TextosZona02a.t("chat.metricas.faltan", faltan.joined(separator: ", ")))
                            .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(FilasMetricasChatVLM.descripcionAccesible(medidas))
            }
        }
    }
}
