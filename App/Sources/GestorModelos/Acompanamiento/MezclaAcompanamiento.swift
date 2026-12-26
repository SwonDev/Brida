//
//  MezclaAcompanamiento.swift — la pista y su acompañamiento sonando a la vez
//

import AVFoundation
import GestorModelosCore
import Observation
import SwiftUI

/// Los dos audios arrancan en el mismo instante del reloj de salida: con dos
/// reproductores independientes se oirían desplazados.
@Observable
@MainActor
final class MotorMezclaAcompanamiento {
    private(set) var reproduciendo = false
    private(set) var tiempo: Double = 0
    private(set) var duracion: Double = 0
    private(set) var ilegible = false
    private var pistas: [AVAudioPlayer] = []
    private var reloj: Task<Void, Never>?

    init() { OcupacionBrida.compartida.registrar(self) { $0.reproduciendo ? .reproduccion : nil } }

    func cargar(_ urls: [URL]) {
        soltar()
        pistas = urls.compactMap { try? AVAudioPlayer(contentsOf: $0) }
        ilegible = pistas.count != urls.count
        if ilegible { pistas = [] }
        // Dos señales a plena escala saturan al sumarse.
        for pista in pistas { pista.volume = 0.7; pista.prepareToPlay() }
        duracion = pistas.map(\.duration).max() ?? 0
    }

    func alternar() { reproduciendo ? pausar() : reproducir(desde: tiempo) }

    func reiniciar() {
        pausar()
        reproducir(desde: 0)
    }

    func soltar() {
        pausar()
        pistas = []
        tiempo = 0
        duracion = 0
        ilegible = false
    }

    private func reproducir(desde inicio: Double) {
        guard let referencia = pistas.first else { return }
        let instante = referencia.deviceCurrentTime + 0.08
        for pista in pistas where inicio < pista.duration {
            pista.currentTime = inicio
            pista.play(atTime: instante)
        }
        reproduciendo = true
        reloj = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self else { return }
                self.actualizar()
            }
        }
    }

    private func actualizar() {
        guard pistas.contains(where: \.isPlaying) else {
            pausar()
            tiempo = 0
            return
        }
        tiempo = pistas.filter(\.isPlaying).map(\.currentTime).max() ?? tiempo
    }

    private func pausar() {
        reloj?.cancel()
        reloj = nil
        for pista in pistas { pista.pause() }
        reproduciendo = false
    }
}

struct ReproductorMezclaAcompanamiento: View {
    let pista: URL
    let acompanamiento: URL
    @State private var motor = MotorMezclaAcompanamiento()
    @State private var ondas: [FormaOndaAudio] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if motor.ilegible {
                Text(TextosZona02d.t("estudio.acompanamiento.mezcla-ilegible"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .padding(Estilo.espacioControl)
            } else {
                VStack(spacing: Estilo.espacioMicro) {
                    ForEach(Array(ondas.enumerated()), id: \.offset) { indice, onda in
                        GraphOnda(valores: onda.valores).frame(height: 46)
                            .foregroundStyle(indice == 0 ? Estilo.textoSecundario : Estilo.acento)
                    }
                }
                .frame(minHeight: 96)
                HStack(spacing: Estilo.espacioControl) {
                    Button { motor.alternar() } label: {
                        IconoPixel(motor.reproduciendo ? .pausa : .reproducirVideo)
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t(motor.reproduciendo ? "estudio.video.pausar"
                                                                            : "estudio.acompanamiento.escuchar-mezcla"))
                    Button(TextosZona02d.t("estudio.video.reiniciar")) { motor.reiniciar() }
                        .buttonStyle(.bridaSecundario)
                    Spacer(minLength: 0)
                    Text(TextosZona02d.t("comun.par-barra", VideoMuestraCivitai.formato(motor.tiempo),
                                         VideoMuestraCivitai.formato(motor.duracion)))
                        .font(Estilo.mono(11)).monospacedDigit().foregroundStyle(Estilo.texto)
                }
                .padding(Estilo.espacioControl)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        .task(id: [pista, acompanamiento]) {
            motor.cargar([pista, acompanamiento])
            ondas = [pista, acompanamiento].compactMap { FormaOndaAudio.leer($0) }
        }
        .onDisappear { motor.soltar() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("estudio.acompanamiento.mezcla"))
    }
}

/// Resultado de un acompañamiento: solo, junto a la pista, o la pista sola.
struct ResultadoAcompanamiento: View {
    enum Escucha: Hashable { case acompanamiento, mezcla, pista }

    let pista: URL
    let acompanamiento: URL
    @State private var escucha: Escucha = .mezcla

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            SelectorBrida(
                opciones: [(.mezcla, TextosZona02d.t("estudio.acompanamiento.mezcla")),
                           (.acompanamiento, TextosZona02d.t("estudio.acompanamiento.solo")),
                           (.pista, TextosZona02d.t("estudio.acompanamiento.pista"))],
                seleccion: $escucha,
                etiquetaAccesible: TextosZona02d.t("estudio.acompanamiento.que-escuchar"))
            switch escucha {
            case .mezcla:
                ReproductorMezclaAcompanamiento(pista: pista, acompanamiento: acompanamiento)
            case .acompanamiento:
                ReproductorOndaAudio(url: acompanamiento, etiqueta: TextosZona02d.t("estudio.acompanamiento.solo"))
                    .id(escucha)
            case .pista:
                ReproductorOndaAudio(url: pista, etiqueta: TextosZona02d.t("estudio.acompanamiento.pista"))
                    .id(escucha)
            }
        }
    }
}
