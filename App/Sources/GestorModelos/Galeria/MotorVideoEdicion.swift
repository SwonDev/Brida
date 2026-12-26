//
//  MotorVideoEdicion.swift — transporte de AVPlayer para el editor
//
//  Un solo estado manda sobre uno o dos jugadores: reproducción, velocidad,
//  fotograma a fotograma, bucle A-B y comparación sincronizada. La vista no
//  toca AVPlayer: llama a este motor y dibuja lo que publica.
//

import AVFoundation
import Foundation
import GestorModelosCore
import Observation

@Observable
final class MotorVideoEdicion {
    let jugador = AVPlayer()
    let jugadorB = AVPlayer()
    let jugadorAudio = AVPlayer()
    var audioSilenciado = false
    private(set) var urlAudio: URL?
    private(set) var errorAudio: String?
    private(set) var cargandoAudio = false
    private var audioAccesoIniciado = false
    private var generacionAudio = 0

    private(set) var duracion: Double = 0
    private(set) var fps: Double = VideoEdicionNucleo.fpsRespaldo
    private(set) var cargando = false
    private(set) var error: String?
    private(set) var urlA: URL?
    private(set) var urlB: URL?
    var tiempo: Double = 0
    var reproduciendo = false
    var velocidad: Double = 1
    var bucleActivo = false
    var puntoA: Double = 0
    var puntoB: Double = 0
    var comparando = false

    private var observador: Any?
    private var assetA: AVURLAsset?
    private var assetB: AVURLAsset?

    init() {
        jugador.actionAtItemEnd = .pause
        jugadorB.actionAtItemEnd = .pause
        jugador.volume = 1
        jugadorB.volume = 1
        jugadorAudio.volume = 1
        observador = jugador.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] tiempo in
            Task { @MainActor in self?.latido(tiempo) }
        }
        OcupacionBrida.compartida.registrar(self) { $0.jugador.timeControlStatus == .paused ? nil : .reproduccion }
    }

    // MARK: - Carga

    func cargarA(_ url: URL) async {
        cargando = true
        error = nil
        soltarA()
        urlA = url
        let asset = AVURLAsset(url: url)
        do {
            let duracionAsset = try await asset.load(.duration)
            let pista = try await asset.loadTracks(withMediaType: .video).first
            let fpsPista = try? await pista?.load(.nominalFrameRate)
            assetA = asset
            jugador.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            duracion = duracionAsset.seconds.isFinite ? max(0, duracionAsset.seconds) : 0
            fps = (fpsPista ?? 0) > 0 ? Double(fpsPista ?? 0) : VideoEdicionNucleo.fpsRespaldo
            puntoA = 0
            puntoB = duracion
            tiempo = 0
            reproduciendo = false
            _ = await jugador.seek(to: .zero)
            if comparando {
                await sincronizarB()
            }
        } catch {
            asignarMensajeErrorVideo(error, en: .reproduccion) { self.error = $0 }
            duracion = 0
        }
        cargando = false
    }

    func cargarB(_ url: URL) async {
        soltarB()
        urlB = url
        let asset = AVURLAsset(url: url)
        assetB = asset
        jugadorB.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        comparando = true
        if reproduciendo {
            jugadorB.play()
            jugadorB.rate = Float(velocidad)
        } else {
            jugadorB.pause()
        }
        await sincronizarB()
    }

    func silenciarAudio(_ silenciado: Bool) {
        audioSilenciado = silenciado
        jugador.volume = silenciado || urlAudio != nil ? 0 : 1
        jugadorAudio.volume = silenciado ? 0 : 1
    }

    func sustituirAudio(_ url: URL?) async {
        generacionAudio &+= 1
        let miGeneracion = generacionAudio
        jugadorAudio.pause()
        jugadorAudio.replaceCurrentItem(with: nil)
        if audioAccesoIniciado, let urlAudio { urlAudio.stopAccessingSecurityScopedResource() }
        audioAccesoIniciado = false
        urlAudio = url
        errorAudio = nil
        cargandoAudio = false
        guard let url else {
            jugador.volume = audioSilenciado ? 0 : 1
            return
        }
        audioAccesoIniciado = url.startAccessingSecurityScopedResource()
        cargandoAudio = true
        let asset = AVURLAsset(url: url)
        do {
            _ = try await asset.load(.duration)
            guard generacionAudio == miGeneracion else { return }
            jugadorAudio.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            jugador.volume = 0
            jugadorAudio.volume = audioSilenciado ? 0 : 1
            await jugadorAudio.seek(to: CMTime(seconds: tiempo, preferredTimescale: 600))
            guard generacionAudio == miGeneracion else { return }
            cargandoAudio = false
            if reproduciendo { jugadorAudio.play(); jugadorAudio.rate = Float(velocidad) }
        } catch {
            guard generacionAudio == miGeneracion else { return }
            if audioAccesoIniciado { url.stopAccessingSecurityScopedResource() }
            audioAccesoIniciado = false
            urlAudio = nil
            cargandoAudio = false
            asignarMensajeErrorVideo(ErrorVideoUI.cargaAudioSustitucion, en: .audio) {
                errorAudio = $0
            }
        }
    }

    func quitarB() {
        soltarB()
        comparando = false
    }

    /// La línea de mensaje consume el aviso de audio una sola vez. Retirado,
    /// no tapa el mensaje que llegue después (subtítulos, captura, exportación).
    func descartarErrorAudio() {
        errorAudio = nil
    }

    private func soltarA() {
        jugador.pause()
        jugador.replaceCurrentItem(with: nil)
        assetA = nil
        reproduciendo = false
    }

    private func soltarB() {
        jugadorB.pause()
        jugadorB.replaceCurrentItem(with: nil)
        assetB = nil
        urlB = nil
    }

    /// Suelta todo al cerrar el editor; sin observadores colgando.
    func soltar() {
        generacionAudio &+= 1
        if let observador {
            jugador.removeTimeObserver(observador)
            self.observador = nil
        }
        soltarA()
        soltarB()
        if audioAccesoIniciado, let urlAudio { urlAudio.stopAccessingSecurityScopedResource() }
        audioAccesoIniciado = false
        urlAudio = nil
        cargandoAudio = false
        duracion = 0
        tiempo = 0
        comparando = false
        bucleActivo = false
    }

    // MARK: - Transporte

    func alternar() {
        reproduciendo ? pausar() : arrancar()
    }

    func arrancar() {
        guard jugador.currentItem != nil else { return }
        if duracion > 0, tiempo >= duracion - 0.02 {
            irA(0)
            if comparando { irB(0) }
        }
        jugador.play()
        jugador.rate = Float(velocidad)
        if comparando, jugadorB.currentItem != nil {
            jugadorB.play()
            jugadorB.rate = Float(velocidad)
        }
        reproduciendo = true
        if urlAudio != nil { jugadorAudio.play(); jugadorAudio.rate = Float(velocidad) }
    }

    func pausar() {
        jugador.pause()
        jugadorB.pause()
        jugadorAudio.pause()
        reproduciendo = false
    }

    func cambiarVelocidad(_ nueva: Double) {
        guard nueva.isFinite, nueva > 0 else { return }
        velocidad = nueva
        guard reproduciendo else { return }
        jugador.rate = Float(nueva)
        if comparando { jugadorB.rate = Float(nueva) }
        if urlAudio != nil { jugadorAudio.rate = Float(nueva) }
    }

    /// Salto exacto a un fotograma concreto (tolerancia cero).
    func irA(_ segundo: Double) {
        let destino = VideoEdicionNucleo.acotar(segundo, duracion: duracion)
        tiempo = destino
        jugador.seek(to: CMTime(seconds: destino, preferredTimescale: 600),
                     toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Arrastre de la pista: tolerancia pequeña para no encolar decodificaciones.
    func buscar(_ segundo: Double) {
        let destino = VideoEdicionNucleo.acotar(segundo, duracion: duracion)
        tiempo = destino
        jugador.seek(to: CMTime(seconds: destino, preferredTimescale: 600),
                     toleranceBefore: CMTime(value: 1, timescale: 20),
                     toleranceAfter: CMTime(value: 1, timescale: 20))
        if comparando { irB(destino) }
        if urlAudio != nil { jugadorAudio.seek(to: CMTime(seconds: destino, preferredTimescale: 600)) }
    }

    func irB(_ segundo: Double) {
        guard comparando, jugadorB.currentItem != nil else { return }
        jugadorB.seek(to: CMTime(seconds: segundo, preferredTimescale: 600),
                      toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func paso(_ pasos: Int) {
        guard duracion > 0 else { return }
        if reproduciendo { pausar() }
        let destino = VideoEdicionNucleo.fotograma(tiempo, fps: fps, pasos: pasos, duracion: duracion)
        irA(destino)
        if comparando { irB(destino) }
        if urlAudio != nil { jugadorAudio.seek(to: CMTime(seconds: destino, preferredTimescale: 600)) }
    }

    func alternarBucle() {
        bucleActivo.toggle()
        if bucleActivo {
            if !(puntoB - puntoA >= VideoEdicionNucleo.duracionMinimaRango) {
                puntoA = 0
                puntoB = duracion
            }
        }
    }

    func fijarInicioBucle(_ segundo: Double) {
        let inicio = VideoEdicionNucleo.acotar(segundo, duracion: duracion)
        puntoA = min(inicio, max(0, puntoB - VideoEdicionNucleo.duracionMinimaRango))
        bucleActivo = true
        irA(puntoA)
    }

    func fijarFinBucle(_ segundo: Double) {
        let fin = VideoEdicionNucleo.acotar(segundo, duracion: duracion)
        puntoB = max(fin, puntoA + VideoEdicionNucleo.duracionMinimaRango)
        puntoB = min(puntoB, duracion)
        bucleActivo = true
        irA(puntoA)
    }

    func fijarRangoBucle(_ rango: RangoVideo) {
        puntoA = VideoEdicionNucleo.acotar(rango.inicio, duracion: duracion)
        puntoB = VideoEdicionNucleo.acotar(rango.fin, duracion: duracion)
        bucleActivo = true
    }

    // MARK: - Latido

    private func latido(_ marca: CMTime) {
        guard !cargando else { return }
        let segundo = marca.seconds
        if segundo.isFinite {
            tiempo = min(max(0, segundo), max(duracion, 0))
        }
        if comparando, jugadorB.currentItem != nil {
            let tiempoB = jugadorB.currentTime().seconds
            if tiempoB.isFinite, abs(tiempoB - segundo) > 0.12 {
                irB(segundo)
            }
        }
        if urlAudio != nil, abs(jugadorAudio.currentTime().seconds - segundo) > 0.18 {
            jugadorAudio.seek(to: CMTime(seconds: segundo, preferredTimescale: 600))
        }
        if bucleActivo, reproduciendo, puntoB > puntoA, segundo >= puntoB - 0.001 {
            irA(puntoA)
            if comparando { irB(puntoA) }
            jugador.play()
            jugador.rate = Float(velocidad)
            if comparando { jugadorB.play(); jugadorB.rate = Float(velocidad) }
        }
    }

    private func sincronizarB() async {
        guard comparando else { return }
        let destino = tiempo
        await withCheckedContinuation { (continuacion: CheckedContinuation<Void, Never>) in
            jugadorB.seek(to: CMTime(seconds: destino, preferredTimescale: 600),
                          toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                continuacion.resume()
            }
        }
    }

    // MARK: - Fotograma

    /// Fotograma exacto en la posición actual, con la orientación del vídeo.
    func fotogramaActual() async throws -> (imagen: CGImage, instante: Double) {
        guard let assetA else { throw ErrorFotogramaVideo.sinVideo }
        let generador = AVAssetImageGenerator(asset: assetA)
        generador.appliesPreferredTrackTransform = true
        generador.requestedTimeToleranceBefore = .zero
        generador.requestedTimeToleranceAfter = .zero
        generador.maximumSize = .zero
        let instante = min(max(0, tiempo), max(0, duracion - 0.001))
        let (imagen, _) = try await generador.image(
            at: CMTime(seconds: instante, preferredTimescale: 600))
        return (imagen, instante)
    }
}

enum ErrorFotogramaVideo: Error, LocalizedError {
    case sinVideo

    var errorDescription: String? {
        switch self {
        case .sinVideo: return TextosZona02b.texto("zona02b.galeriamotorvideoedicionswift.003")
        }
    }
}
