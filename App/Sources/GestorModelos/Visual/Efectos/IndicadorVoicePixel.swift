//
//  IndicadorVoicePixel.swift — puente entre la voz y Voice Pixel
//
//  La voz publica nivel de entrada, nivel de salida y fase; el efecto decide
//  cómo se dibujan. El puente es débil en el almacén y solo vive mientras la
//  vista del indicador está montada: no retiene el servicio ni abría el
//  micrófono.
//

import SwiftUI

extension EstadoVozEfecto {
    /// Las fases son las que publica `AlmacenVozTiempoReal.Fase`.
    static func desde(fase: String) -> EstadoVozEfecto {
        switch fase.lowercased() {
        case "iniciando", "escuchando": .escuchando
        case "procesando": .pensando
        case "hablando": .hablando
        case "aplazado", "error": .error
        default: .inactivo
        }
    }
}

@Observable
@MainActor
final class IndicadorVoicePixel: IndicadorVozTiempoReal {
    private(set) var nivelEntrada: Float = 0
    private(set) var nivelSalida: Float = 0
    private(set) var fase = "parado"

    /// La voz llama desde el hilo principal, pero el protocolo no está aislado.
    nonisolated func actualizar(nivelEntrada: Float, nivelSalida: Float, fase: String) {
        MainActor.assumeIsolated {
            self.nivelEntrada = nivelEntrada
            self.nivelSalida = nivelSalida
            self.fase = fase
        }
    }
}

/// Vista del indicador alimentada por los niveles reales. En Dictado usa el
/// nivel del micrófono; en Conversación, el de la salida TTS. Sin señal o con
/// Reduce Motion, VoicePixel muestra la forma fija y el texto.
struct VoicePixelReal: View {
    @State private var indicador = IndicadorVoicePixel()

    private var estado: EstadoVozEfecto { .desde(fase: indicador.fase) }

    private func nivelEnVivo() -> Double? {
        let estadoActual = EstadoVozEfecto.desde(fase: indicador.fase)
        guard estadoActual.conSenal else { return nil }
        return Double(estadoActual == .hablando
                      ? indicador.nivelSalida : indicador.nivelEntrada)
    }

    private var causa: String? {
        indicador.fase.lowercased() == "aplazado" ? TextosZona02d.t("voz.tiempo-real.aplazado-por-memoria") : nil
    }

    var body: some View {
        VoicePixel(estado: estado, nivel: nil,
                     nivelEnVivo: { [indicador] in
                         let fase = EstadoVozEfecto.desde(fase: indicador.fase)
                         guard fase.conSenal else { return nil }
                         return Double(fase == .hablando
                                       ? indicador.nivelSalida : indicador.nivelEntrada)
                     },
                     causa: causa)
            .onAppear {
                let tiempoReal = AlmacenVozTiempoReal.compartido
                tiempoReal.enganche = indicador
#if !BRIDA_SIN_CAPTURAS
                // Solo en capturas: siembra la fase y los niveles reales del
                // escenario elegido. En uso normal no se fuerza ningún estado.
                if let escenario = ArgumentosCaptura.valor("estudio"),
                   escenario.hasPrefix("voz-tiempo-real") {
                    Task {
                        await tiempoReal.prepararCaptura(escenario)
                        // La siembra de captura no pasa por el enganche: se
                        // entregan los mismos valores que la voz ya publica.
                        indicador.actualizar(nivelEntrada: tiempoReal.nivelEntrada,
                                             nivelSalida: tiempoReal.nivelSalida,
                                             fase: tiempoReal.fase.rawValue)
                    }
                }
#endif
            }
            .onDisappear {
                let tiempoReal = AlmacenVozTiempoReal.compartido
                if tiempoReal.enganche === indicador { tiempoReal.enganche = nil }
            }
    }
}
