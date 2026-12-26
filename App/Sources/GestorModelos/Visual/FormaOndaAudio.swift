//
//  FormaOndaAudio.swift — forma de onda propia para Voz y Música
//
//  Lee muestras PCM del WAV local con AVAudioFile (sin red y sin controles del
//  sistema), agrupa por RMS en cubos y dibuja barras con SwiftUI. La reproduce
//  AVPlayer con controles de Brida: Reproducir/Pausa, Reiniciar y progreso.
//

import AVFoundation
import GestorModelosCore
import SwiftUI

/// Muestras agrupadas por RMS. Fuente: WAV local; nunca se descarga nada.
nonisolated struct FormaOndaAudio {
    let valores: [Double]
    let duracion: Double
    let muestreo: Int?

    nonisolated init(valores: [Double], duracion: Double, muestreo: Int? = nil) {
        self.valores = valores
        self.duracion = duracion
        self.muestreo = muestreo
    }

    /// Lee hasta `cubos` amplitudes de un archivo de audio local. Devuelve
    /// `nil` si el archivo no se puede leer; nunca rellena con ceros.
    nonisolated static func leer(_ url: URL, cubos: Int = 96) -> FormaOndaAudio? {
        guard let archivo = try? AVAudioFile(forReading: url) else { return nil }
        let formato = archivo.processingFormat
        let capacidad = AVAudioFrameCount(max(1024, formato.sampleRate / 20))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: capacidad) else { return nil }
        let canales = Int(formato.channelCount)
        var sumas = Array(repeating: 0.0, count: cubos)
        var cuentas = Array(repeating: 0, count: cubos)
        let total = archivo.length
        while true {
            guard let _ = try? archivo.read(into: buffer), buffer.frameLength > 0 else { break }
            let muestras = Int(buffer.frameLength)
            for i in 0..<muestras {
                let indice = min(cubos - 1, max(0, Int(Double(i) / Double(muestras) * Double(cubos))))
                var cuadrado = 0.0
                if let plano = buffer.floatChannelData {
                    for c in 0..<canales { cuadrado += Double(plano[c][i] * plano[c][i]) }
                } else if let plano = buffer.int16ChannelData {
                    for c in 0..<canales { cuadrado += Double(plano[c][i]) / 32768 * Double(plano[c][i]) / 32768 }
                }
                sumas[indice] += cuadrado
                cuentas[indice] += 1
            }
        }
        guard total > 0, cuentas.contains(where: { $0 > 0 }) else { return nil }
        let valores = zip(sumas, cuentas).map { suma, cuenta -> Double in
            guard cuenta > 0 else { return 0 }
            return min(1, (suma / Double(cuenta) / Double(canales)).squareRoot() * 2.5)
        }
        return FormaOndaAudio(valores: valores,
                              duracion: Double(total) / formato.sampleRate,
                              muestreo: Int(formato.sampleRate))
    }
}

/// Reproductor con forma de onda y controles propios, reutilizable por Voz y Música.
struct ReproductorOndaAudio: View {
    let url: URL
    var etiqueta = TextosZona02d.t("onda.audio")
    var onda: FormaOndaAudio? = nil

    @StateObject private var motor: MotorAudioLocal
    @State private var forma: FormaOndaAudio?
    @Environment(\.altoOndaAudio) private var altoOnda

    init(url: URL, etiqueta: String = TextosZona02d.t("onda.audio"), onda: FormaOndaAudio? = nil) {
        self.url = url
        self.etiqueta = etiqueta
        self.onda = onda
        _motor = StateObject(wrappedValue: MotorAudioLocal())
    }

    init(url: URL, etiqueta: String = TextosZona02d.t("onda.audio"), onda: FormaOndaAudio? = nil, motor: MotorAudioLocal) {
        self.url = url
        self.etiqueta = etiqueta
        self.onda = onda
        _motor = StateObject(wrappedValue: motor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GraphOnda(valores: (forma ?? onda)?.valores ?? [])
                .frame(height: altoOnda)
                .foregroundStyle(Estilo.acento)
            // Controles en su propia franja: nunca sobre las barras de la onda,
            // para que el rótulo conserve su contraste sobre el relleno opaco
            // de la tarjeta (DESIGN.md: texto ≥ 4,5:1).
            HStack(spacing: Estilo.espacioControl) {
                Button { motor.alternar() } label: {
                    IconoPixel(motor.reproduciendo ? .pausa : .reproducirVideo)
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(motor.reproduciendo ? TextosZona02d.t("estudio.video.pausar") : TextosZona02d.t("onda.reproducir", "\(etiqueta.lowercased())"))
                Button(TextosZona02d.t("estudio.video.reiniciar")) { motor.reiniciar() }
                    .buttonStyle(.bridaSecundario)
                Spacer(minLength: 0)
                Text(tiempo).font(Estilo.mono(11)).monospacedDigit()
                    .foregroundStyle(Estilo.texto)
            }
            .padding(Estilo.espacioControl)
        }
        .background(Estilo.relleno, in: Estilo.forma(.panel))
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
        .task(id: url) {
            motor.cargar(url)
            if forma == nil { forma = FormaOndaAudio.leer(url) }
        }
        .onDisappear { motor.soltar() }
        // Un grupo con nombre: sin él, la etiqueta pasa a cada botón y tapa el suyo.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("onda.reproductor-de-con-forma-de-onda", "\(etiqueta.lowercased())"))
    }

    private var tiempo: String {
        let total = motor.duracion > 0 ? motor.duracion : (forma?.duracion ?? 0)
        return TextosZona02d.t("comun.par-barra", "\(VideoMuestraCivitai.formato(motor.tiempo))", "\(VideoMuestraCivitai.formato(total))")
    }
}

@MainActor
final class MotorAudioLocal: ObservableObject {
    @Published var reproduciendo = false
    @Published var tiempo: Double = 0
    @Published var duracion: Double = 0
    private let jugador = AVPlayer()
    private var observador: Any?

    init() { OcupacionBrida.compartida.registrar(self) { $0.jugador.timeControlStatus == .paused ? nil : .reproduccion } }

    func cargar(_ url: URL) {
        soltar()
        let item = AVPlayerItem(url: url)
        jugador.replaceCurrentItem(with: item)
        observador = jugador.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4), queue: .main
        ) { [weak self] tiempo in
            Task { @MainActor in self?.tiempo = tiempo.seconds }
        }
        Task {
            guard let d = try? await item.asset.load(.duration), d.isNumeric else { return }
            self.duracion = d.seconds
        }
    }

    func alternar() {
        if reproduciendo { jugador.pause() } else if jugador.currentItem != nil { jugador.play() }
        reproduciendo = jugador.timeControlStatus == .playing
    }

    func reiniciar() {
        jugador.seek(to: .zero)
        tiempo = 0
        jugador.play()
        reproduciendo = true
    }

    static func tiempoDeBusqueda(_ segundos: Double) -> CMTime {
        CMTime(seconds: segundos, preferredTimescale: 600)
    }

    /// Salta al tiempo indicado (segundos) sin iniciar ningún trabajo: solo
    /// posiciona el reproductor (usado al elegir un segmento de la transcripción).
    func buscar(_ segundos: Double) {
        guard jugador.currentItem != nil else { return }
        jugador.seek(to: Self.tiempoDeBusqueda(segundos))
        tiempo = segundos
    }

    func soltar() {
        if let observador { jugador.removeTimeObserver(observador) }
        self.observador = nil
        jugador.pause()
        jugador.replaceCurrentItem(with: nil)
        reproduciendo = false
        tiempo = 0
        duracion = 0
    }
}

struct DistribucionFormaOndaAudio: Equatable {
    let cantidad: Int
    let anchoBarra: CGFloat
    let separacion: CGFloat

    var anchoTotal: CGFloat {
        anchoBarra * CGFloat(cantidad) + separacion * CGFloat(max(0, cantidad - 1))
    }

    static func calcular(ancho: CGFloat, cantidad: Int, separacionPreferida: CGFloat = 1) -> Self {
        let cantidad = max(0, cantidad)
        let ancho = ancho.isFinite ? max(0, ancho) : 0
        guard cantidad > 0, ancho > 0 else {
            return Self(cantidad: cantidad, anchoBarra: 0, separacion: 0)
        }

        let separacion = cantidad > 1
            ? min(max(0, separacionPreferida), ancho / CGFloat(cantidad - 1))
            : 0
        let huecos = separacion * CGFloat(max(0, cantidad - 1))
        let anchoBarra = max(0, (ancho - huecos) / CGFloat(cantidad))
        return Self(cantidad: cantidad, anchoBarra: anchoBarra, separacion: separacion)
    }
}

struct GraphOnda: View {
    let valores: [Double]

    var body: some View {
        GeometryReader { geo in
            let distribucion = DistribucionFormaOndaAudio.calcular(
                ancho: geo.size.width, cantidad: valores.count)
            HStack(alignment: .center, spacing: distribucion.separacion) {
                ForEach(Array(valores.enumerated()), id: \.offset) { _, valor in
                    Rectangle()
                        .frame(width: distribucion.anchoBarra,
                               height: max(2, CGFloat(valor) * geo.size.height * 0.8))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .clipped()
        }
        .accessibilityHidden(true)
    }
}
