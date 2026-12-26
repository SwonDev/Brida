//
//  VoicePixel.swift — visualizador de voz pixelado
//
//  Consume un estado explícito y un nivel normalizado 0–1 que le entrega la
//  pestaña Voz. No abre el micrófono, no decide la sesión y no inventa voz:
//  sin nivel real la rejilla queda quieta y manda la etiqueta textual.
//  El acento aparece solo como señal semántica de actividad, acompañado
//  siempre de texto (excepción aprobada en DESIGN.md).
//

import GestorModelosCore
import SwiftUI

enum EstadoVozEfecto: String, Sendable, Equatable {
    case inactivo, escuchando, pensando, hablando, error

    var etiqueta: String {
        switch self {
        case .inactivo: TextosZona02d.t("voicepixel.inactivo")
        case .escuchando: TextosZona02d.t("voz.tiempo-real.escuchando")
        case .pensando: TextosZona02d.t("voz.tiempo-real.procesando")
        case .hablando: TextosZona02d.t("voicepixel.reproduciendo")
        case .error: TextosZona02d.t("comun.error")
        }
    }

    var conSenal: Bool { self == .escuchando || self == .hablando }
}

/// Bayer 4×4 ordenado, sin azar por fotograma.
enum RejillaVoz {
    static let bayer: [[Int]] = [
        [0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]
    ]
    static let columnas = 8
    static let filas = 6
    static let paso: CGFloat = 4

    static func umbral(_ columna: Int, _ fila: Int) -> Double {
        Double(bayer[fila % 4][columna % 4]) / 16
    }
}

@Observable
@MainActor
final class EstadoVoicePixel {
    private(set) var suavizado = 0.0
    private(set) var fase = 0.0

    /// Ataque rápido y liberación lenta; la semilla fija evita parpadeo.
    func avanzar(nivel: Double?) {
        let objetivo = min(1, max(0, nivel ?? 0))
        let factor = objetivo > suavizado ? 0.5 : 0.18
        suavizado += (objetivo - suavizado) * factor
        fase = (fase + 0.12).truncatingRemainder(dividingBy: 2 * .pi)
    }
}

struct VoicePixel: View {
    let estado: EstadoVozEfecto
    let nivel: Double?
    /// Nivel en vivo: el cierre del programador se crea una sola vez, así que
    /// debe leer la fuente real en cada fotograma, no copiar el valor inicial.
    var nivelEnVivo: (() -> Double?)? = nil
    var causa: String? = nil
    var alineacion: HorizontalAlignment = .leading
    /// Sin ella, quien lo usa ya dice el estado con palabras al lado.
    var conEtiqueta = true

    @State private var estadoDibujo = EstadoVoicePixel()
    @Environment(\.reducirMovimientoBrida) private var reducir

    private func nivelUsado() -> Double? { nivelEnVivo?() ?? nivel }
    /// Se mueve con sonido real o mientras se procesa; pensar no imita una voz, solo recorre la rejilla.
    private var activo: Bool { !reducir && (estado == .pensando || estado.conSenal && nivelUsado() != nil) }

    /// Tono de una celda, de 0 a 5; `nil` si no se pinta. Sin señal queda la rejilla en reposo, nunca un hueco. Con el micrófono
    /// abierto (`atenta`), la fila de abajo se distingue también en silencio: tiene que verse que está escuchando.
    static func tono(columna: Int, fila: Int, intensidad: Double, fase: Double, pensando: Bool, atenta: Bool = false) -> Int? {
        if pensando {
            let onda = sin(fase * 2 - Double(columna + fila) * 0.55)
            return onda > 0.5 ? 4 : (onda > -0.3 ? 3 : 2)
        }
        // La fila de abajo es la que antes se enciende: el nivel sube, como en cualquier vúmetro.
        let altura = Double(fila + 1) / Double(RejillaVoz.filas)
        let valor = intensidad * altura - RejillaVoz.umbral(columna, fila) * 0.35
        if valor > 0 { return min(5, max(2, Int(valor * 6))) }
        return fila == RejillaVoz.filas - 1 ? (atenta ? 3 : 1) : nil
    }

    var body: some View {
        let fuenteNivel = nivelEnVivo
        let nivelFijo = nivel
        VStack(alignment: alineacion, spacing: Estilo.espacioControl) {
            CicloEfectoBrida(actividad: activo, ritmoHz: 16, paso: { [estadoDibujo] in
                estadoDibujo.avanzar(nivel: fuenteNivel?() ?? nivelFijo)
            }) { _ in
                Canvas { contexto, _ in
                    let intensidad = estadoDibujo.suavizado
                    // Una trayectoria por nivel: seis rellenos en vez de una
                    // llamada por celda. La semilla del Bayer es fija.
                    var trayectorias = Array(repeating: Path(), count: 6)
                    let fase = reducir ? 0 : estadoDibujo.fase
                    for fila in 0..<RejillaVoz.filas {
                        for columna in 0..<RejillaVoz.columnas {
                            guard let nivelCelda = Self.tono(columna: columna, fila: fila, intensidad: intensidad,
                                                             fase: fase, pensando: estado == .pensando,
                                                             atenta: estado == .escuchando) else { continue }
                            let x = CGFloat(columna) * RejillaVoz.paso
                            let y = CGFloat(fila) * RejillaVoz.paso
                            trayectorias[nivelCelda].addRect(CGRect(
                                x: x, y: y,
                                width: RejillaVoz.paso - 0.5,
                                height: RejillaVoz.paso - 0.5
                            ))
                        }
                    }
                    for nivelCelda in 0..<6 {
                        let color = nivelCelda == 5 && estado == .escuchando
                            ? EscalaNeutralEfecto.actividad.color
                            : EscalaNeutralEfecto.color(nivel: nivelCelda)
                        contexto.fill(trayectorias[nivelCelda], with: .color(color))
                    }
                }
                .frame(width: RejillaVoz.paso * CGFloat(RejillaVoz.columnas),
                       height: RejillaVoz.paso * CGFloat(RejillaVoz.filas))
                .accessibilityHidden(true)
            }
            if conEtiqueta {
                Text(estado.etiqueta)
                    .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([estado.etiqueta, causa].compactMap { $0 }.joined(separator: " · "))
        .accessibilityHidden(!conEtiqueta)
    }
}
