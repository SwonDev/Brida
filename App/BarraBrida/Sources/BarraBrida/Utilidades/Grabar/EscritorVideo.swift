//
//  EscritorVideo.swift — escribir el vídeo de forma que siempre se pueda abrir
//
//  Cada dos segundos deja en el disco un trozo completo: si la barra se cierra de golpe o se va la luz, el archivo se abre y
//  solo falta el final. Todo pasa por su propia cola.
//

import AVFoundation
import CoreMedia

struct FormatoVideo: Equatable, Sendable {
    var ancho: Int
    var alto: Int
    var conSonido: Bool

    /// El codificador quiere medidas pares.
    init(ancho: Double, alto: Double, conSonido: Bool) {
        self.ancho = max(2, Int(ancho.rounded(.down)) & ~1)
        self.alto = max(2, Int(alto.rounded(.down)) & ~1)
        self.conSonido = conSonido
    }

    /// H.264 lo abre cualquiera, pero no pasa de 4096 puntos de lado.
    var codec: AVVideoCodecType { max(ancho, alto) <= 4096 ? .h264 : .hevc }
}

final class EscritorVideo: @unchecked Sendable {
    /// Todo lo de abajo se usa solo desde aquí.
    let cola = DispatchQueue(label: "brida.grabar", qos: .userInitiated)
    let url: URL
    private let escritor: AVAssetWriter
    private let video: AVAssetWriterInput.PixelBufferReceiver
    private let audio: AVAssetWriterInput.SampleBufferReceiver?
    private var principio: CMTime?
    private var ultima: (imagen: CVPixelBuffer, cuando: CMTime)?
    private var acabado = false
    /// El primer fallo. Se avisa una vez.
    var alFallar: (@Sendable (any Error) -> Void)?

    init(url: URL, formato: FormatoVideo) throws {
        self.url = url
        escritor = try AVAssetWriter(outputURL: url, fileType: .mov)
        escritor.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        escritor.initialMovieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        let imagenes = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: formato.codec, AVVideoWidthKey: formato.ancho, AVVideoHeightKey: formato.alto,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        video = escritor.inputPixelBufferReceiver(for: imagenes, pixelBufferAttributes: nil)
        if formato.conSonido {
            let pista = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: MezclaVoz.frecuencia,
                                                                               AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
            audio = escritor.inputReceiver(for: pista)
        } else {
            audio = nil
        }
        try escritor.start()
    }

    /// Desde la primera imagen: el sonido de antes no se guarda.
    func imagen(_ imagen: CVPixelBuffer, cuando: CMTime) {
        dispatchPrecondition(condition: .onQueue(cola))
        guard !acabado else { return }
        if principio == nil {
            principio = cuando
            escritor.startSession(atSourceTime: cuando)
        }
        if let ultima, cuando <= ultima.cuando { return }
        // ScreenCaptureKit no vuelve a escribir en una imagen mientras alguien la guarda.
        nonisolated(unsafe) let imagen = imagen
        // `false` es que el disco no da abasto: se pierde una imagen, no la grabación.
        if probar({ try video.appendImmediately(CVReadOnlyPixelBuffer(unsafeBuffer: imagen), with: cuando) }) { ultima = (imagen, cuando) }
    }

    func sonido(_ muestras: CMSampleBuffer) {
        dispatchPrecondition(condition: .onQueue(cola))
        guard !acabado, let principio, let audio, CMSampleBufferGetPresentationTimeStamp(muestras) >= principio else { return }
        nonisolated(unsafe) let muestras = muestras
        _ = probar { try audio.appendImmediately(CMReadySampleBuffer(unsafeBuffer: muestras)) }
    }

    private func probar(_ meter: () throws -> Bool) -> Bool {
        do { return try meter() } catch {
            acabado = true
            alFallar?(error)
            return false
        }
    }

    /// Cierra el archivo. Con la pantalla quieta no llegan imágenes: la última se repite para que el vídeo dure lo que duró.
    /// `false` si no hay nada que valga la pena guardar.
    func acabar(_ ahora: CMTime) async -> Bool {
        let hay: Bool = await withCheckedContinuation { sigue in
            cola.async { [self] in
                guard !acabado, escritor.status == .writing, principio != nil else {
                    acabado = true
                    return sigue.resume(returning: escritor.status == .failed && principio != nil)
                }
                acabado = true
                if let ultima, ahora > ultima.cuando {
                    nonisolated(unsafe) let imagen = ultima.imagen
                    _ = try? video.appendImmediately(CVReadOnlyPixelBuffer(unsafeBuffer: imagen), with: ahora)
                }
                escritor.endSession(atSourceTime: max(ahora, ultima?.cuando ?? ahora))
                video.finish()
                audio?.finish()
                sigue.resume(returning: true)
            }
        }
        if hay, escritor.status == .writing { await escritor.finishWriting() } else if !hay, escritor.status == .writing { escritor.cancelWriting() }
        return hay
    }
}
