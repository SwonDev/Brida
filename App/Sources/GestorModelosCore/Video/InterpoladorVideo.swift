//
//  InterpoladorVideo.swift — «Suavizar movimiento»: interpolación 2×/4× con RIFE en Metal
//
//  Lee el vídeo con AVAssetReader, interpola cada pareja de fotogramas con RifeMetal y
//  escribe un archivo nuevo con AVAssetWriter. Conserva audio, duración, orientación y
//  metadatos. El clip nunca se carga entero: se procesa por parejas y la cola de salida
//  tiene como máximo un lote de `factor` fotogramas.
//
//  Vídeo y audio se escriben intercalados por marca de tiempo: `AVAssetWriter` deja de
//  aceptar una pista cuando la otra se queda atrás, y escribirlas una detrás de otra
//  bloquearía la operación.
//

import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import OSLog
import RifeMetal

/// Conserva la mayor lectura de memoria, aunque las siguientes ya hayan bajado.
/// Es seguro llamarlo desde el muestreador y desde el actor del interpolador.
nonisolated final class AcumuladorPicoMemoria: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var maximo = 0

    func registrar(_ lectura: Int) {
        cerrojo.lock()
        maximo = max(maximo, lectura)
        cerrojo.unlock()
    }

    var valor: Int {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return maximo
    }
}

public struct AjustesInterpolacionVideo: Sendable, Equatable {
    public enum Factor: Int, Sendable, CaseIterable, Identifiable {
        case x2 = 2
        case x4 = 4

        public var id: Int { rawValue }
        public var titulo: String { "\(rawValue)×" }
    }

    public enum Calidad: String, Sendable, CaseIterable, Identifiable {
        case rapida, equilibrada, alta

        public var id: String { rawValue }

        public var titulo: String {
            switch self {
            case .rapida: TextosBrida.texto("suavizado.calidad.rapida", respaldo: "Rápida")
            case .equilibrada: TextosBrida.texto("suavizado.calidad.equilibrada", respaldo: "Equilibrada")
            case .alta: TextosBrida.texto("suavizado.calidad.alta", respaldo: "Alta")
            }
        }

        var rife: RifeQualityTier {
            switch self {
            case .rapida: return .fast
            case .equilibrada: return .balanced
            case .alta: return .hq
            }
        }
    }

    public var factor: Factor
    public var calidad: Calidad
    /// Plazo duro de la operación; al agotarse se cancela y no queda archivo.
    public var plazo: TimeInterval

    public init(factor: Factor = .x2, calidad: Calidad = .equilibrada,
                plazo: TimeInterval = 600) {
        self.factor = factor
        self.calidad = calidad
        self.plazo = plazo
    }
}

public struct ResultadoInterpolacionVideo: Sendable, Equatable {
    public internal(set) var salida: URL
    /// Tamaño con la orientación aplicada, tal como se ve.
    public let ancho: Int
    public let alto: Int
    public let fps: Double
    public let fotogramas: Int
    public let duracion: TimeInterval
    public let factor: Int
    public let audioConservado: Bool
    /// Copia del aviso de color del origen, si lo hubo.
    public let avisoColor: String?
    /// Pico de memoria del proceso muestreado durante la operación, en bytes.
    public let picoMemoriaBytes: Int
}

public enum ErrorInterpolacionVideo: LocalizedError, Equatable, Sendable {
    case entradaIlegible
    case sinPistaVideo
    case codecNoSoportado
    case metalNoDisponible
    case interpolacionFallida(String)
    case escrituraFallida(String)
    case audioNoCopiable
    case archivoEnUso
    case fueraDeGaleria
    case cancelado
    case tiempoAgotado

    public var errorDescription: String? {
        switch self {
        case .entradaIlegible:
            TextosBrida.texto("suavizado.error.entrada", respaldo: "No se pudo leer el vídeo de entrada.")
        case .sinPistaVideo:
            TextosBrida.texto("suavizado.error.sinVideo", respaldo: "El archivo no tiene una pista de vídeo que se pueda interpolar.")
        case .codecNoSoportado:
            TextosBrida.texto("suavizado.error.codec", respaldo: "MP4 solo admite H.264 o HEVC; este vídeo necesita guardarse como MOV.")
        case .metalNoDisponible:
            TextosBrida.texto("suavizado.error.metal", respaldo: "Este Mac no puede interpolar con Metal en este momento.")
        case let .interpolacionFallida(detalle):
            TextosBrida.texto("suavizado.error.interpolacion", respaldo: "La interpolación falló en un fotograma: %@", causa: detalle)
        case let .escrituraFallida(detalle):
            TextosBrida.texto("suavizado.error.escritura", respaldo: "No se pudo escribir el vídeo nuevo: %@", causa: detalle)
        case .audioNoCopiable:
            TextosBrida.texto("suavizado.error.audio", respaldo: "No se pudo copiar el audio del original, así que no se guardó ningún vídeo.")
        case .archivoEnUso:
            TextosBrida.texto("suavizado.error.destino", respaldo: "Ya existe un archivo con ese nombre; elige otro destino.")
        case .fueraDeGaleria:
            TextosBrida.texto("suavizado.error.fueraDeGaleria", respaldo: "Este vídeo no pertenece a la Galería.")
        case .cancelado:
            TextosBrida.texto("suavizado.error.cancelado", respaldo: "El suavizado se canceló; no se guardó ningún archivo.")
        case .tiempoAgotado:
            TextosBrida.texto("suavizado.error.plazo", respaldo: "El suavizado superó el tiempo máximo; no se guardó ningún archivo.")
        }
    }
}

/// Interpolador de clips completo. El actor confina AVFoundation y RifeMetal:
/// la interfaz no toca píxeles ni espera en el hilo principal.
public actor InterpoladorVideo {
    static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "suavizado-video")

    public init() {}

    /// Aviso previo cuando el vídeo nuevo no podrá conservar el color del original: se
    /// interpola en 8 bits SDR. `nil` si no hay nada que avisar.
    public static func avisoColor(de entrada: URL) async throws -> String? {
        let pistas: [AVAssetTrack]
        let formatos: [CMFormatDescription]
        do {
            pistas = try await AVURLAsset(url: entrada).loadTracks(withMediaType: .video)
            formatos = try await pistas.first?.load(.formatDescriptions) ?? []
        } catch {
            throw ErrorInterpolacionVideo.entradaIlegible
        }
        guard !pistas.isEmpty else { throw ErrorInterpolacionVideo.sinPistaVideo }
        return color(de: formatos.first).aviso
    }

    public func interpolar(
        entrada: URL,
        salida: URL,
        ajustes: AjustesInterpolacionVideo = AjustesInterpolacionVideo(),
        progreso: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> ResultadoInterpolacionVideo {
        let inicio = Date()
        guard FileManager.default.fileExists(atPath: entrada.path) else {
            throw ErrorInterpolacionVideo.entradaIlegible
        }
        guard !FileManager.default.fileExists(atPath: salida.path) else {
            throw ErrorInterpolacionVideo.archivoEnUso
        }

        let memoria = AcumuladorPicoMemoria()
        memoria.registrar(Self.memoriaActualBytes())
        let muestreador = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        muestreador.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10))
        muestreador.setEventHandler {
            memoria.registrar(Self.memoriaActualBytes())
        }
        muestreador.resume()
        defer { muestreador.cancel() }

        let asset = AVURLAsset(url: entrada, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true,
        ])
        let pistas: [AVAssetTrack]
        do {
            pistas = try await asset.loadTracks(withMediaType: .video)
        } catch {
            throw ErrorInterpolacionVideo.entradaIlegible
        }
        guard let pista = pistas.first else {
            throw ErrorInterpolacionVideo.sinPistaVideo
        }
        let audio: AVAssetTrack?
        do {
            audio = (try await asset.loadTracks(withMediaType: .audio)).first
        } catch {
            throw ErrorInterpolacionVideo.entradaIlegible
        }

        let tamano: CGSize
        let transformacion: CGAffineTransform
        let fps: Float
        let formatos: [CMFormatDescription]
        let tasa: Float
        let escala: CMTimeScale
        let duracionAsset: CMTime
        do {
            tamano = try await pista.load(.naturalSize)
            transformacion = try await pista.load(.preferredTransform)
            fps = try await pista.load(.nominalFrameRate)
            formatos = try await pista.load(.formatDescriptions)
            tasa = try await pista.load(.estimatedDataRate)
            escala = try await pista.load(.naturalTimeScale)
            duracionAsset = try await asset.load(.duration)
        } catch {
            throw ErrorInterpolacionVideo.entradaIlegible
        }

        let ancho = max(2, Int(tamano.width.rounded()))
        let alto = max(2, Int(tamano.height.rounded()))
        let perfilColor = Self.color(de: formatos.first)
        let subtipo = formatos.first.map { CMFormatDescriptionGetMediaSubType($0) }
        let esHEVC = subtipo == kCMVideoCodecType_HEVC
        let esH264 = subtipo == kCMVideoCodecType_H264
        let extensionSalida = salida.pathExtension.lowercased()
        let tipoArchivo: AVFileType
        if extensionSalida == "mp4" {
            guard esH264 || esHEVC else {
                throw ErrorInterpolacionVideo.codecNoSoportado
            }
            tipoArchivo = .mp4
        } else {
            tipoArchivo = .mov
        }

        let temporal = salida.deletingLastPathComponent()
            .appendingPathComponent(".\(salida.lastPathComponent).\(UUID().uuidString).tmp")
        Self.borrarSiExiste(temporal)
        defer { Self.borrarSiExiste(temporal) }

        let lector: AVAssetReader
        let salidaVideo: AVAssetReaderTrackOutput
        do {
            lector = try AVAssetReader(asset: asset)
            salidaVideo = AVAssetReaderTrackOutput(track: pista, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ])
            salidaVideo.alwaysCopiesSampleData = false
            guard lector.canAdd(salidaVideo) else {
                throw ErrorInterpolacionVideo.entradaIlegible
            }
            lector.add(salidaVideo)
        } catch let error as ErrorInterpolacionVideo {
            throw error
        } catch {
            throw ErrorInterpolacionVideo.entradaIlegible
        }

        let escritor: AVAssetWriter
        let entradaVideo: AVAssetWriterInput
        let adaptador: AVAssetWriterInputPixelBufferAdaptor
        do {
            escritor = try AVAssetWriter(outputURL: temporal, fileType: tipoArchivo)
            if let metadatos = await Self.metadatos(de: asset) {
                escritor.metadata = metadatos
            }
            let codec: AVVideoCodecType = esHEVC ? .hevc : .h264
            let bitrate = max(2_000_000, min(40_000_000, Int(tasa > 0 ? tasa : 8_000_000)))
            let fpsSalida = max(1, Int((fps > 0 ? fps : 30) * Float(ajustes.factor.rawValue)))
            let compresion: [String: Any] = [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fpsSalida,
                AVVideoMaxKeyFrameIntervalKey: max(1, fpsSalida * 2),
            ]
            var ajustesVideo: [String: Any] = [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: ancho,
                AVVideoHeightKey: alto,
                AVVideoCompressionPropertiesKey: compresion,
            ]
            // Solo se etiqueta el color si el origen lo traía: un clip sin etiquetas no debe
            // salir con una colorimetría inventada. El escritor cierra la app si faltan
            // etiquetas o no conoce alguna, así que antes se le pregunta si las admite.
            if let propiedades = perfilColor.propiedades {
                let etiquetados = ajustesVideo.merging([AVVideoColorPropertiesKey: propiedades]) { $1 }
                if escritor.canApply(outputSettings: etiquetados, forMediaType: .video) {
                    ajustesVideo = etiquetados
                }
            }
            entradaVideo = AVAssetWriterInput(mediaType: .video, outputSettings: ajustesVideo)
            entradaVideo.expectsMediaDataInRealTime = false
            entradaVideo.transform = transformacion
            // Con la escala del original multiplicada por el factor, los instantes intermedios
            // son exactos; la escala por defecto los redondearía y el movimiento vibraría.
            entradaVideo.mediaTimeScale = Self.escalaExacta(escala, factor: ajustes.factor.rawValue)
            guard escritor.canAdd(entradaVideo) else {
                throw ErrorInterpolacionVideo.escrituraFallida(Self.causa(nil))
            }
            escritor.add(entradaVideo)
            adaptador = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: entradaVideo,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: ancho,
                    kCVPixelBufferHeightKey as String: alto,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                ])
        } catch let error as ErrorInterpolacionVideo {
            throw error
        } catch {
            throw ErrorInterpolacionVideo.escrituraFallida(error.localizedDescription)
        }

        var entradaAudio: AVAssetWriterInput?
        if let audio {
            let formatosAudio: [CMFormatDescription]
            do {
                formatosAudio = try await audio.load(.formatDescriptions)
            } catch {
                throw ErrorInterpolacionVideo.entradaIlegible
            }
            let entrada = AVAssetWriterInput(
                mediaType: .audio, outputSettings: nil,
                sourceFormatHint: formatosAudio.first)
            entrada.expectsMediaDataInRealTime = false
            // Si el audio no cabe en el contenedor, se falla con causa: perderlo
            // en silencio rompería «conserva el audio».
            guard escritor.canAdd(entrada) else {
                throw ErrorInterpolacionVideo.audioNoCopiable
            }
            escritor.add(entrada)
            entradaAudio = entrada
        }

        guard lector.startReading() else {
            throw ErrorInterpolacionVideo.entradaIlegible
        }
        guard escritor.startWriting() else {
            throw ErrorInterpolacionVideo.escrituraFallida(
                Self.causa(escritor.error))
        }

        let interpolador: RifeInterpolator
        do {
            interpolador = try RifeInterpolator(
                configuration: .bundled(qualityTier: ajustes.calidad.rife))
        } catch {
            lector.cancelReading()
            escritor.cancelWriting()
            throw ErrorInterpolacionVideo.metalNoDisponible
        }
        let flujo: RifeStream?
        do {
            flujo = try interpolador.makeStream(width: ancho, height: alto)
        } catch {
            // Sin flujo se sigue con el camino sin estado; no es un fallo.
            flujo = nil
        }

        let primero = salidaVideo.copyNextSampleBuffer()
        guard let primero, let primerBuffer = CMSampleBufferGetImageBuffer(primero) else {
            let ilegible = lector.status == .failed
            lector.cancelReading()
            escritor.cancelWriting()
            throw ilegible ? ErrorInterpolacionVideo.entradaIlegible : .sinPistaVideo
        }

        let primerPTS = CMSampleBufferGetPresentationTimeStamp(primero)
        escritor.startSession(atSourceTime: primerPTS)
        let factor = ajustes.factor.rawValue
        let pasos = (1..<factor).map { Float($0) / Float(factor) }
        let fpsReal = fps > 0 ? Double(fps) : 30
        let visible = tamano.applying(transformacion)
        let totalEstimado = max(1, Int((duracionAsset.seconds * fpsReal).rounded()))

        // El flujo guarda el primer fotograma como «anterior» y no devuelve nada;
        // se ceba aquí para que la primera pareja se interpole de verdad. Si el
        // cebado falla, se descarta el flujo y `reponerVideo` usa el camino sin
        // estado: la operación no depende de él para ser correcta.
        var flujoCebado = flujo
        if let flujo {
            do {
                _ = try flujo.push(primerBuffer, timesteps: [])
            } catch {
                flujoCebado = nil
            }
        }

        do {
            let resultado = try await escribirTodo(
                lector: lector, salidaVideo: salidaVideo,
                audio: audio, asset: asset,
                escritor: escritor, entradaVideo: entradaVideo, entradaAudio: entradaAudio,
                adaptador: adaptador, interpolador: interpolador, flujo: flujoCebado,
                primero: primerBuffer, primerPTS: primerPTS,
                factor: factor, pasos: pasos, fpsReal: fpsReal,
                totalEstimado: totalEstimado, inicio: inicio, plazo: ajustes.plazo,
                progreso: progreso)
            do {
                try FileManager.default.moveItem(at: temporal, to: salida)
            } catch {
                throw ErrorInterpolacionVideo.escrituraFallida(error.localizedDescription)
            }
            progreso(1)
            memoria.registrar(Self.memoriaActualBytes())
            return ResultadoInterpolacionVideo(
                salida: salida,
                ancho: Int(abs(visible.width).rounded()), alto: Int(abs(visible.height).rounded()),
                fps: fpsReal * Double(factor), fotogramas: resultado.fotogramas,
                duracion: duracionAsset.seconds, factor: factor,
                audioConservado: entradaAudio != nil && resultado.muestrasAudio > 0,
                avisoColor: perfilColor.aviso,
                picoMemoriaBytes: memoria.valor)
        } catch {
            lector.cancelReading()
            escritor.cancelWriting()
            throw error
        }
    }

    // MARK: - Planificador de escritura

    private struct CifrasEscritura {
        let fotogramas: Int
        let muestrasAudio: Int
    }

    /// Escribe las dos pistas en orden de marca de tiempo. Nunca se queda esperando a
    /// una pista mientras la otra tiene datos listos.
    private func escribirTodo(
        lector: AVAssetReader,
        salidaVideo: AVAssetReaderTrackOutput,
        audio: AVAssetTrack?,
        asset: AVURLAsset,
        escritor: AVAssetWriter,
        entradaVideo: AVAssetWriterInput,
        entradaAudio: AVAssetWriterInput?,
        adaptador: AVAssetWriterInputPixelBufferAdaptor,
        interpolador: RifeInterpolator,
        flujo: RifeStream?,
        primero: CVPixelBuffer,
        primerPTS: CMTime,
        factor: Int,
        pasos: [Float],
        fpsReal: Double,
        totalEstimado: Int,
        inicio: Date,
        plazo: TimeInterval,
        progreso: @escaping @Sendable (Double) -> Void
    ) async throws -> CifrasEscritura {
        var pendientes: [(buffer: CVPixelBuffer, tiempo: CMTime)] = [
            (primero, primerPTS),
        ]
        var anterior = primero
        var ptsAnterior = primerPTS
        let duracionNominal = CMTime(seconds: 1 / fpsReal, preferredTimescale: 90_000)
        var ultimaDuracion = duracionNominal
        var leidos = 1
        var videoAgotado = false
        var videoCerrado = false
        var fotogramasEscritos = 0

        var lectorAudio: AVAssetReader?
        var salidaAudio: AVAssetReaderTrackOutput?
        var audioPendiente: CMSampleBuffer?
        var audioAgotado = audio == nil
        var audioCerrado = false
        var muestrasAudio = 0
        if let audio {
            do {
                let lectorA = try AVAssetReader(asset: asset)
                let salidaA = AVAssetReaderTrackOutput(track: audio, outputSettings: nil)
                salidaA.alwaysCopiesSampleData = false
                guard lectorA.canAdd(salidaA) else {
                    throw ErrorInterpolacionVideo.audioNoCopiable
                }
                lectorA.add(salidaA)
                guard lectorA.startReading() else {
                    throw ErrorInterpolacionVideo.audioNoCopiable
                }
                lectorAudio = lectorA
                salidaAudio = salidaA
            } catch let error as ErrorInterpolacionVideo {
                throw error
            } catch {
                throw ErrorInterpolacionVideo.audioNoCopiable
            }
        }

        /// Cancelación y plazo, comprobados en cada paso del bucle y no solo al esperar:
        /// un clip corto puede no esperar nunca al escritor.
        func comprobarVigencia() throws {
            if Task.isCancelled { throw ErrorInterpolacionVideo.cancelado }
            if Date().timeIntervalSince(inicio) > plazo {
                throw ErrorInterpolacionVideo.tiempoAgotado
            }
        }

        func esperar() async throws {
            try comprobarVigencia()
            do {
                try await Task.sleep(for: .milliseconds(2))
            } catch {
                throw ErrorInterpolacionVideo.cancelado
            }
        }

        /// `copyNextSampleBuffer` devuelve `nil` tanto al terminar como al fallar: un archivo
        /// cortado o dañado se distingue solo por el estado del lector.
        func comprobarFinal(_ lector: AVAssetReader?) throws {
            if lector?.status == .failed { throw ErrorInterpolacionVideo.entradaIlegible }
        }

        /// Pide el siguiente lote de vídeo (interpolados + actual) cuando la cola se vacía.
        func reponerVideo() throws {
            guard pendientes.isEmpty, !videoAgotado else { return }
            guard let muestra = salidaVideo.copyNextSampleBuffer() else {
                try comprobarFinal(lector)
                videoAgotado = true
                // Cierra el clip: repite el último fotograma los pasos que faltan
                // para que el total sea exactamente factor × N.
                pendientes = (1..<factor).map { paso in
                    (anterior, CMTimeAdd(ptsAnterior, CMTimeMultiplyByRatio(
                        ultimaDuracion, multiplier: Int32(paso), divisor: Int32(factor))))
                }
                return
            }
            guard let actual = CMSampleBufferGetImageBuffer(muestra) else { return }
            let ptsActual = CMSampleBufferGetPresentationTimeStamp(muestra)
            let delta = CMTimeSubtract(ptsActual, ptsAnterior)
            ultimaDuracion = delta.isNumeric && delta > .zero ? delta : duracionNominal
            let intermedios: [CVPixelBuffer]
            do {
                if let flujo {
                    intermedios = try flujo.push(actual, timesteps: pasos)
                } else {
                    intermedios = try interpolador.interpolate(
                        previous: anterior, current: actual, timesteps: pasos)
                }
            } catch {
                throw ErrorInterpolacionVideo.interpolacionFallida(
                    (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
            var lote: [(buffer: CVPixelBuffer, tiempo: CMTime)] = []
            // El escritor convierte cada fotograma según sus etiquetas de color: sin las del
            // original, los intermedios saldrían con otro tono y el vídeo parpadearía.
            let etiquetas = CVBufferCopyAttachments(actual, .shouldPropagate)
            for (indice, intermedio) in intermedios.enumerated() {
                if let etiquetas { CVBufferSetAttachments(intermedio, etiquetas, .shouldPropagate) }
                let desplazamiento = CMTimeMultiplyByRatio(
                    ultimaDuracion, multiplier: Int32(indice + 1), divisor: Int32(factor))
                lote.append((intermedio, CMTimeAdd(ptsAnterior, desplazamiento)))
            }
            lote.append((actual, ptsActual))
            pendientes = lote
            anterior = actual
            ptsAnterior = ptsActual
            leidos += 1
        }

        /// Cierra la pista de audio en cuanto se agota: mientras siga abierta,
        /// `AVAssetWriter` espera más audio y deja de aceptar vídeo.
        func cerrarAudioSiAgotado(_ entradaAudio: AVAssetWriterInput?) {
            guard let entradaAudio, audioAgotado, !audioCerrado else { return }
            entradaAudio.markAsFinished()
            audioCerrado = true
        }

        /// Lo mismo con el vídeo: si el audio dura más, el escritor no lo admitiría.
        func cerrarVideoSiAgotado() {
            guard videoAgotado, pendientes.isEmpty, !videoCerrado else { return }
            entradaVideo.markAsFinished()
            videoCerrado = true
        }

        func reponerAudio(_ entradaAudio: AVAssetWriterInput?) throws {
            guard audioPendiente == nil, !audioAgotado, let salidaAudio else {
                cerrarAudioSiAgotado(entradaAudio)
                return
            }
            if let muestra = salidaAudio.copyNextSampleBuffer() {
                audioPendiente = muestra
            } else {
                try comprobarFinal(lectorAudio)
                audioAgotado = true
                cerrarAudioSiAgotado(entradaAudio)
            }
        }

        func appendVideo(_ elemento: (buffer: CVPixelBuffer, tiempo: CMTime)) throws {
            guard adaptador.append(elemento.buffer, withPresentationTime: elemento.tiempo) else {
                throw ErrorInterpolacionVideo.escrituraFallida(
                    Self.causa(escritor.error))
            }
            fotogramasEscritos += 1
            let fraccion = min(1, Double(leidos) / Double(totalEstimado))
            progreso(fraccion)
        }

        while true {
            try comprobarVigencia()
            if pendientes.isEmpty { try reponerVideo() }
            cerrarVideoSiAgotado()
            try reponerAudio(entradaAudio)
            if pendientes.isEmpty && audioPendiente == nil && videoAgotado && audioAgotado {
                break
            }
            // Un escritor en `.failed` deja `isReadyForMoreMediaData` en `false`
            // para siempre: sin esta comprobación la espera giraría hasta el plazo
            // y ocultaría la causa real del fallo.
            if escritor.status == .failed {
                throw ErrorInterpolacionVideo.escrituraFallida(
                    Self.causa(escritor.error))
            }

            let videoListo = !pendientes.isEmpty && entradaVideo.isReadyForMoreMediaData
            let audioListo = audioPendiente != nil && entradaAudio != nil
                && entradaAudio!.isReadyForMoreMediaData

            if videoListo || audioListo {
                let tocaVideo: Bool
                if videoListo && audioListo {
                    let ptsAudio = CMSampleBufferGetPresentationTimeStamp(audioPendiente!)
                    tocaVideo = pendientes[0].tiempo <= ptsAudio
                } else {
                    tocaVideo = videoListo
                }
                if tocaVideo {
                    let elemento = pendientes.removeFirst()
                    try appendVideo(elemento)
                } else {
                    guard let entradaAudio, let muestra = audioPendiente else { continue }
                    audioPendiente = nil
                    guard entradaAudio.append(muestra) else {
                        throw ErrorInterpolacionVideo.escrituraFallida(
                            Self.causa(escritor.error))
                    }
                    muestrasAudio += 1
                }
                continue
            }
            try await esperar()
        }
        lectorAudio?.cancelReading()
        try await terminar(escritor, restante: plazo - Date().timeIntervalSince(inicio))
        guard escritor.status == .completed else {
            throw ErrorInterpolacionVideo.escrituraFallida(
                Self.causa(escritor.error))
        }
        return CifrasEscritura(fotogramas: fotogramasEscritos, muestrasAudio: muestrasAudio)
    }

    /// `finishWriting` no admite cancelación ni plazo: se vigila el estado del escritor y,
    /// al cancelar o vencer, `cancelWriting` deja el temporal sin publicar.
    private func terminar(_ escritor: AVAssetWriter, restante: TimeInterval) async throws {
        escritor.finishWriting {}
        let limite = Date().addingTimeInterval(max(0, restante))
        while escritor.status == .writing || escritor.status == .unknown {
            if Task.isCancelled {
                escritor.cancelWriting()
                throw ErrorInterpolacionVideo.cancelado
            }
            if Date() > limite {
                escritor.cancelWriting()
                throw ErrorInterpolacionVideo.tiempoAgotado
            }
            do {
                try await Task.sleep(for: .milliseconds(5))
            } catch {
                escritor.cancelWriting()
                throw ErrorInterpolacionVideo.cancelado
            }
        }
        if escritor.status == .failed {
            throw ErrorInterpolacionVideo.escrituraFallida(
                Self.causa(escritor.error))
        }
    }

    // MARK: - Ayudantes

    /// Escala de tiempo en la que caben sin redondeo los instantes intermedios.
    static func escalaExacta(_ escala: CMTimeScale, factor: Int) -> CMTimeScale {
        let base = escala > 0 ? Int(escala) : 600
        let exacta = base * factor
        return exacta <= 1_000_000 ? CMTimeScale(exacta) : CMTimeScale(base)
    }

    private static func causa(_ error: Error?) -> String {
        error?.localizedDescription
            ?? TextosBrida.texto("suavizado.error.sinDetalle", respaldo: "el sistema no dio más detalles")
    }

    /// Borra un temporal si sigue ahí. Un fallo al borrar no cambia el resultado: el
    /// temporal va oculto y nunca se ofrece.
    private static func borrarSiExiste(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // No estaba: nada que borrar.
        } catch {
            registro.error("No se pudo retirar el temporal del suavizado: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Metadatos del origen, o `nil` si el activo no los declara. Son un extra:
    /// un fallo al leerlos no impide escribir el vídeo nuevo.
    private static func metadatos(de asset: AVURLAsset) async -> [AVMetadataItem]? {
        do {
            return try await asset.load(.metadata)
        } catch {
            return nil
        }
    }

    // MARK: - Memoria

    /// Memoria del proceso en este instante (`phys_footprint`), en bytes.
    nonisolated private static func memoriaActualBytes() -> Int {
        var informacion = task_vm_info_data_t()
        var cuenta = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let resultado = withUnsafeMutablePointer(to: &informacion) { puntero in
            puntero.withMemoryRebound(to: integer_t.self, capacity: Int(cuenta)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &cuenta)
            }
        }
        guard resultado == KERN_SUCCESS else { return 0 }
        return Int(informacion.phys_footprint)
    }

    // MARK: - Color

    private struct DatosColor {
        let bits: Int
        let esHDR: Bool
        /// Etiquetas que se escriben en el vídeo nuevo. Nunca afirman HDR sobre
        /// píxeles de 8 bits: si el origen es HDR, el resultado es SDR BT.709.
        let propiedades: [String: Any]?

        var aviso: String? { InterpoladorVideo.avisoColor(bits: bits, esHDR: esHDR) }
    }

    static func avisoColor(bits: Int, esHDR: Bool) -> String? {
        if esHDR {
            return TextosBrida.texto("suavizado.color.hdr", respaldo: "El original es HDR; el vídeo nuevo saldrá en 8 bits SDR (BT.709).")
        }
        guard bits > 8 else { return nil }
        return TextosBrida.texto("suavizado.color.bits", respaldo: "El original es de %@ bits por componente; el vídeo nuevo saldrá en 8 bits.", causa: String(bits))
    }

    private static func color(de formato: CMFormatDescription?) -> DatosColor {
        guard let formato else {
            return DatosColor(bits: 8, esHDR: false, propiedades: nil)
        }
        let extensiones = CMFormatDescriptionGetExtensions(formato) as? [String: Any] ?? [:]
        let bits = (extensiones[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int) ?? 8
        let transferencia = extensiones[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        let primarios = extensiones[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
        let matriz = extensiones[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String
        let esHDR = transferencia == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
            || transferencia == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            || primarios == (kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)

        var propiedades: [String: Any] = [:]
        if esHDR {
            // Los píxeles salen en 8 bits SDR: con la etiqueta HDR del original se verían
            // mal en cualquier reproductor.
            propiedades[AVVideoColorPrimariesKey] = AVVideoColorPrimaries_ITU_R_709_2
            propiedades[AVVideoTransferFunctionKey] = AVVideoTransferFunction_ITU_R_709_2
            propiedades[AVVideoYCbCrMatrixKey] = AVVideoYCbCrMatrix_ITU_R_709_2
        } else {
            if let primarios { propiedades[AVVideoColorPrimariesKey] = primarios }
            if let transferencia { propiedades[AVVideoTransferFunctionKey] = transferencia }
            if let matriz { propiedades[AVVideoYCbCrMatrixKey] = matriz }
        }

        return DatosColor(
            bits: bits, esHDR: esHDR,
            propiedades: propiedades.isEmpty ? nil : propiedades)
    }
}
