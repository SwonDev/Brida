//
//  InterpoladorVideoTests.swift — interpolación 2×/4× y su generación en la Galería
//
//  Clips sintéticos (barras que se mueven y audio senoidal), sin red ni pesos externos:
//  RifeMetal trae los suyos en `App/Vendor`.
//

import AVFoundation
import CoreMedia
import CryptoKit
import Foundation
@testable import GestorModelosCore
import Testing

private let fps = 24.0
private let tasaAudio = 48_000.0

private func carpetaTemporal() throws -> URL {
    guard let raiz = ProcessInfo.processInfo.environment["BRIDA_TMP"], !raiz.isEmpty else {
        throw ErrorClip.temporalesNoConfigurados
    }
    let carpetaRaiz = URL(fileURLWithPath: raiz, isDirectory: true).standardizedFileURL
    try FileManager.default.createDirectory(at: carpetaRaiz, withIntermediateDirectories: true)
    let url = carpetaRaiz.appendingPathComponent("brida-suavizado-\(UUID().uuidString)",
                                                  isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Fotograma de barras que se desplazan; lo que importa es que dos fotogramas
/// consecutivos difieran (si no, RIFE no tiene nada que interpolar).
private func fotograma(_ indice: Int, ancho: Int, alto: Int) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let atributos = [
        kCVPixelBufferCGImageCompatibilityKey: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey: true,
    ] as CFDictionary
    CVPixelBufferCreate(nil, ancho, alto, kCVPixelFormatType_32BGRA, atributos, &buffer)
    let imagen = buffer!
    CVPixelBufferLockBaseAddress(imagen, [])
    defer { CVPixelBufferUnlockBaseAddress(imagen, []) }
    let contexto = CGContext(
        data: CVPixelBufferGetBaseAddress(imagen),
        width: ancho, height: alto, bitsPerComponent: 8,
        bytesPerRow: CVPixelBufferGetBytesPerRow(imagen),
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue)!
    contexto.setFillColor(CGColor(red: 0.04, green: 0.04, blue: 0.08, alpha: 1))
    contexto.fill(CGRect(x: 0, y: 0, width: ancho, height: alto))
    let anchoBarra = max(8, ancho / 8)
    for barra in 0..<3 {
        let x = (indice * max(1, ancho / 24) + barra * (ancho / 3)) % max(1, ancho - anchoBarra)
        let verde = 0.3 + CGFloat(barra) * 0.2
        contexto.setFillColor(CGColor(red: 0.9, green: verde, blue: 0.2, alpha: 1))
        contexto.fill(CGRect(x: x, y: alto / 6, width: anchoBarra, height: alto * 2 / 3))
    }
    return imagen
}

/// Fotograma de un solo color: cualquier cambio de tono entre fotogramas es un fallo.
private func fotogramaLiso(ancho: Int, alto: Int) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, ancho, alto, kCVPixelFormatType_32BGRA, nil, &buffer)
    let imagen = buffer!
    CVPixelBufferLockBaseAddress(imagen, [])
    defer { CVPixelBufferUnlockBaseAddress(imagen, []) }
    let base = CVPixelBufferGetBaseAddress(imagen)!
    let bgra: [UInt8] = [50, 60, 200, 255]
    memset_pattern4(base, bgra, CVPixelBufferGetBytesPerRow(imagen) * alto)
    return imagen
}

/// El índice va delante de los datos: un archivo cortado se abre igual y falla al leerlo.
private func crearVideoSolo(_ url: URL, segundos: Double, ancho: Int, alto: Int,
                            codec: AVVideoCodecType = .h264, color: [String: Any]? = nil,
                            liso: Bool = false) async throws {
    let escritor = try AVAssetWriter(outputURL: url, fileType: .mov)
    escritor.shouldOptimizeForNetworkUse = true
    var ajustes: [String: Any] = [
        AVVideoCodecKey: codec,
        AVVideoWidthKey: ancho,
        AVVideoHeightKey: alto,
    ]
    if codec == .h264 {
        ajustes[AVVideoCompressionPropertiesKey] = [
            AVVideoAverageBitRateKey: max(2_000_000, ancho * alto * 4),
        ]
    }
    ajustes[AVVideoColorPropertiesKey] = color
    let entrada = AVAssetWriterInput(mediaType: .video, outputSettings: ajustes)
    entrada.expectsMediaDataInRealTime = false
    let adaptador = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: entrada,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: ancho,
            kCVPixelBufferHeightKey as String: alto,
        ])
    escritor.add(entrada)
    guard escritor.startWriting() else { throw escritor.error ?? ErrorClip.escritura }
    escritor.startSession(atSourceTime: .zero)
    for indice in 0..<Int((segundos * fps).rounded()) {
        guard await esperarConPlazo(cada: .milliseconds(2), { entrada.isReadyForMoreMediaData }) else {
            throw escritor.error ?? ErrorClip.escritura
        }
        let tiempo = CMTime(seconds: Double(indice) / fps, preferredTimescale: 600)
        let imagen = liso ? fotogramaLiso(ancho: ancho, alto: alto)
            : fotograma(indice, ancho: ancho, alto: alto)
        guard adaptador.append(imagen, withPresentationTime: tiempo) else {
            throw escritor.error ?? ErrorClip.escritura
        }
    }
    entrada.markAsFinished()
    await escritor.finishWriting()
    guard escritor.status == .completed else { throw escritor.error ?? ErrorClip.escritura }
}

private func crearAudioSolo(_ url: URL, segundos: Double) throws {
    let formato = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: tasaAudio,
                               channels: 1, interleaved: false)!
    let archivo = try AVAudioFile(forWriting: url, settings: formato.settings)
    let total = AVAudioFrameCount(tasaAudio * segundos)
    let buffer = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: total)!
    buffer.frameLength = total
    for i in 0..<Int(total) {
        let fase = 2.0 * Double.pi * 440.0 * Double(i) / tasaAudio
        buffer.floatChannelData![0][i] = Float(0.2 * sin(fase))
    }
    try archivo.write(from: buffer)
}

/// Clip real: vídeo H.264 y audio AAC en un `.mov`, compuestos y exportados.
/// Es la forma que produce un archivo con las dos pistas intercaladas, como
/// una grabación de verdad.
private func crearClip(_ url: URL, segundos: Double, ancho: Int, alto: Int,
                       conAudio: Bool, segundosAudio: Double? = nil) async throws {
    if !conAudio {
        try await crearVideoSolo(url, segundos: segundos, ancho: ancho, alto: alto)
        return
    }
    let carpeta = url.deletingLastPathComponent()
    let base = url.deletingPathExtension().lastPathComponent
    let video = carpeta.appendingPathComponent("\(base)-video.mov")
    let audio = carpeta.appendingPathComponent("\(base)-audio.wav")
    try await crearVideoSolo(video, segundos: segundos, ancho: ancho, alto: alto)
    try crearAudioSolo(audio, segundos: segundosAudio ?? segundos)

    let composicion = AVMutableComposition()
    let assetVideo = AVURLAsset(url: video)
    let assetAudio = AVURLAsset(url: audio)
    let pistaVideo = try await assetVideo.loadTracks(withMediaType: .video).first!
    let pistaAudio = try await assetAudio.loadTracks(withMediaType: .audio).first!
    let duracionVideo = try await assetVideo.load(.duration)
    let duracionAudio = try await assetAudio.load(.duration)
    let destinoVideo = composicion.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
    try destinoVideo.insertTimeRange(
        CMTimeRange(start: .zero, duration: duracionVideo), of: pistaVideo, at: .zero)
    let destinoAudio = composicion.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
    try destinoAudio.insertTimeRange(
        CMTimeRange(start: .zero, duration: segundosAudio == nil
            ? CMTimeMinimum(duracionAudio, duracionVideo) : duracionAudio),
        of: pistaAudio, at: .zero)
    let exportador = AVAssetExportSession(
        asset: composicion, presetName: AVAssetExportPresetHighestQuality)!
    exportador.shouldOptimizeForNetworkUse = true
    try await exportador.export(to: url, as: .mov)
}

private enum ErrorClip: Error { case escritura, temporalesNoConfigurados }

/// Guarda el progreso máximo visto. Sirve para comprobar que el plazo corta el
/// trabajo y no solo la publicación del resultado.
private nonisolated final class CajaProgreso: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var maximo: Double = 0

    func anotar(_ valor: Double) {
        cerrojo.lock()
        maximo = max(maximo, valor)
        cerrojo.unlock()
    }

    var valor: Double {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return maximo
    }
}

/// Cancela la tarea una sola vez desde su primer progreso. La prueba así no
/// depende de la velocidad de la máquina: si la interpolación es muy rápida, un
/// retardo fijo podía llegar después de terminar.
private nonisolated final class AvisoCancelacion: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var tarea: Task<ResultadoInterpolacionVideo, Error>?
    private(set) var cancelo = false

    /// Si el progreso llegó antes de poder registrar la tarea, la cancela aquí.
    func registrar(_ tarea: Task<ResultadoInterpolacionVideo, Error>) {
        cerrojo.lock()
        self.tarea = tarea
        let yaPedida = cancelo
        cerrojo.unlock()
        if yaPedida { tarea.cancel() }
    }

    func cancelarUnaVez() {
        cerrojo.lock()
        let pendiente = tarea
        let yaHecho = cancelo
        if !yaHecho { cancelo = true }
        cerrojo.unlock()
        if !yaHecho { pendiente?.cancel() }
    }
}

private func contarFotogramas(_ url: URL) async throws -> Int {
    let asset = AVURLAsset(url: url)
    let pista = try await asset.loadTracks(withMediaType: .video).first!
    let lector = try AVAssetReader(asset: asset)
    let salida = AVAssetReaderTrackOutput(track: pista, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    lector.add(salida)
    lector.startReading()
    var total = 0
    while salida.copyNextSampleBuffer() != nil { total += 1 }
    return total
}

/// Huella de los bytes de audio y número de muestras. Los búferes no se cuentan: su tamaño
/// depende de cómo venga repartido el audio en el archivo, no de cuánto haya.
private func hashAudio(_ url: URL) async throws -> (String, Int) {
    let asset = AVURLAsset(url: url)
    let pista = try await asset.loadTracks(withMediaType: .audio).first!
    let lector = try AVAssetReader(asset: asset)
    let salida = AVAssetReaderTrackOutput(track: pista, outputSettings: nil)
    lector.add(salida)
    lector.startReading()
    var hasher = SHA256()
    var muestras = 0
    while let muestra = salida.copyNextSampleBuffer() {
        muestras += CMSampleBufferGetNumSamples(muestra)
        guard let bloque = CMSampleBufferGetDataBuffer(muestra) else { continue }
        var longitud = 0
        var puntero: UnsafeMutablePointer<Int8>?
        CMBlockBufferGetDataPointer(bloque, atOffset: 0, lengthAtOffsetOut: nil,
                                    totalLengthOut: &longitud, dataPointerOut: &puntero)
        if let puntero, longitud > 0 {
            hasher.update(bufferPointer: UnsafeRawBufferPointer(
                start: UnsafeRawPointer(puntero), count: longitud))
        }
    }
    return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), muestras)
}

/// Instantes de presentación de los fotogramas, en orden.
private func instantesDeFotogramas(_ url: URL) async throws -> [Double] {
    let asset = AVURLAsset(url: url)
    let pista = try await asset.loadTracks(withMediaType: .video).first!
    let lector = try AVAssetReader(asset: asset)
    let salida = AVAssetReaderTrackOutput(track: pista, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    lector.add(salida)
    lector.startReading()
    var instantes: [Double] = []
    while let muestra = salida.copyNextSampleBuffer() {
        guard CMSampleBufferGetImageBuffer(muestra) != nil else { continue }
        instantes.append(CMSampleBufferGetPresentationTimeStamp(muestra).seconds)
    }
    return instantes.sorted()
}

/// Tono medio de cada fotograma en su centro, en orden: rojo, verde y azul.
private func tonosDeFotogramas(_ url: URL) async throws -> [[Int]] {
    let asset = AVURLAsset(url: url)
    let pista = try await asset.loadTracks(withMediaType: .video).first!
    let lector = try AVAssetReader(asset: asset)
    let salida = AVAssetReaderTrackOutput(track: pista, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    lector.add(salida)
    lector.startReading()
    var tonos: [[Int]] = []
    while let muestra = salida.copyNextSampleBuffer() {
        guard let imagen = CMSampleBufferGetImageBuffer(muestra) else { continue }
        CVPixelBufferLockBaseAddress(imagen, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(imagen, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(imagen)!
        let punto = CVPixelBufferGetBytesPerRow(imagen) * (CVPixelBufferGetHeight(imagen) / 2)
            + 4 * (CVPixelBufferGetWidth(imagen) / 2)
        tonos.append([2, 1, 0].map { Int(base.load(fromByteOffset: punto + $0, as: UInt8.self)) })
    }
    return tonos
}

/// Vuelve a guardar el audio tal cual, sin recodificar, en trozos de otra duración.
private func reempaquetarAudio(_ origen: URL, en destino: URL, trozo: Double) async throws {
    let asset = AVURLAsset(url: origen)
    let pista = try await asset.loadTracks(withMediaType: .audio).first!
    let lector = try AVAssetReader(asset: asset)
    let lectura = AVAssetReaderTrackOutput(track: pista, outputSettings: nil)
    lector.add(lectura)
    let escritor = try AVAssetWriter(outputURL: destino, fileType: .mov)
    let formato = try await pista.load(.formatDescriptions).first
    let entrada = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: formato)
    entrada.preferredMediaChunkDuration = CMTime(seconds: trozo, preferredTimescale: 48_000)
    escritor.add(entrada)
    lector.startReading()
    guard escritor.startWriting() else { throw escritor.error ?? ErrorClip.escritura }
    escritor.startSession(atSourceTime: .zero)
    while let muestra = lectura.copyNextSampleBuffer() {
        guard await esperarConPlazo(cada: .milliseconds(2), { entrada.isReadyForMoreMediaData }) else {
            throw escritor.error ?? ErrorClip.escritura
        }
        guard entrada.append(muestra) else { throw escritor.error ?? ErrorClip.escritura }
    }
    entrada.markAsFinished()
    await escritor.finishWriting()
    guard escritor.status == .completed else { throw escritor.error ?? ErrorClip.escritura }
}

@Suite("Suavizar movimiento · interpolación y generación", .serialized, .estadoDePruebaPropio)
struct InterpoladorVideoTests {
    @Test("El pico acumulado conserva el máximo de una serie que sube y baja")
    func picoMemoriaNoEsLecturaFinal() {
        let memoria = AcumuladorPicoMemoria()
        [120, 840, 310, 95].forEach(memoria.registrar)
        #expect(memoria.valor == 840,
                "la métrica debe conservar el máximo aunque la última lectura baje")
    }

    @Test("2× duplica fotogramas, conserva duración y copia el audio sin recodificar")
    func dosVeces() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente-2x.mov")
        try await crearClip(origen, segundos: 2, ancho: 320, alto: 240, conAudio: true)
        let antes = try Data(contentsOf: origen)
        let salida = carpeta.appendingPathComponent("salida-2x.mov")

        let resultado = try await InterpoladorVideo().interpolar(
            entrada: origen, salida: salida,
            ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .rapida, plazo: 300))

        let framesOrigen = try await contarFotogramas(origen)
        #expect(resultado.factor == 2)
        #expect(resultado.fotogramas == framesOrigen * 2,
                "resultado \(resultado.fotogramas), origen \(framesOrigen)")
        let contados = try await contarFotogramas(salida)
        #expect(contados == framesOrigen * 2,
                "2× contó \(contados) para \(framesOrigen) de origen")
        let duracionOrigen = try await AVURLAsset(url: origen).load(.duration).seconds
        let duracionSalida = try await AVURLAsset(url: salida).load(.duration).seconds
        #expect(abs(duracionSalida - duracionOrigen) < 0.1)
        let audioOrigen = try await hashAudio(origen)
        let audioSalida = try await hashAudio(salida)
        #expect(audioOrigen.1 > 0, "el clip de origen debía llevar audio")
        #expect(audioOrigen.0 == audioSalida.0, "el flujo AAC cambió al copiarlo")
        #expect(audioOrigen.1 == audioSalida.1)
        #expect(resultado.audioConservado)
        #expect(try Data(contentsOf: origen) == antes, "el original no se modifica")
    }

    @Test("4× cuadruplica fotogramas y conserva la duración")
    func cuatroVeces() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente-4x.mov")
        try await crearClip(origen, segundos: 2, ancho: 320, alto: 240, conAudio: true)
        let salida = carpeta.appendingPathComponent("salida-4x.mov")
        let resultado = try await InterpoladorVideo().interpolar(
            entrada: origen, salida: salida,
            ajustes: AjustesInterpolacionVideo(factor: .x4, calidad: .rapida, plazo: 300))
        let framesOrigen = try await contarFotogramas(origen)
        #expect(resultado.fotogramas == framesOrigen * 4,
                "resultado \(resultado.fotogramas), origen \(framesOrigen)")
        let contados = try await contarFotogramas(salida)
        #expect(contados == framesOrigen * 4,
                "4× contó \(contados) para \(framesOrigen) de origen")
        let duracionOrigen = try await AVURLAsset(url: origen).load(.duration).seconds
        let duracionSalida = try await AVURLAsset(url: salida).load(.duration).seconds
        #expect(abs(duracionSalida - duracionOrigen) < 0.1)
    }

    /// Con audio y una duración real el escritor deja de aceptar vídeo si las pistas no van
    /// intercaladas: 5 s, 1080p, 24 fps, AAC.
    @Test("Clip de 5 s a 1080p con audio: termina antes del plazo y conserva el audio")
    func clipLargoConAudio() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente-5s-1080p.mov")
        try await crearClip(origen, segundos: 5, ancho: 1920, alto: 1080, conAudio: true)
        let salida = carpeta.appendingPathComponent("salida-5s-1080p.mov")
        let corto = carpeta.appendingPathComponent("fuente-1s-1080p.mov")
        try await crearClip(corto, segundos: 1, ancho: 1920, alto: 1080, conAudio: true)
        let picoCorto = try await InterpoladorVideo().interpolar(
            entrada: corto, salida: carpeta.appendingPathComponent("salida-1s-1080p.mov"),
            ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .equilibrada, plazo: 600)).picoMemoriaBytes

        let inicio = Date()
        let resultado = try await InterpoladorVideo().interpolar(
            entrada: origen, salida: salida,
            ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .equilibrada, plazo: 600))
        let segundos = Date().timeIntervalSince(inicio)

        #expect(segundos < 600, "tardó \(segundos) s: el escritor se queda esperando")
        #expect(resultado.audioConservado)
        // Se procesa por parejas: cuatro segundos más de vídeo no suben el pico. Guardar
        // esos 96 fotogramas de origen ocuparía unos 760 MB en BGRA, siempre. El pico es el de todo el proceso y las
        // demás pruebas corren a la vez: su ruido no se repite, así que cuenta el menor aumento de tres intentos.
        #expect(picoCorto > 0)
        let picoCortoMB = picoCorto / 1_048_576
        var picoMB = resultado.picoMemoriaBytes / 1_048_576
        var aumentos = [picoMB - picoCortoMB]
        while aumentos.min()! >= 550, aumentos.count < 3 {
            func pico(_ entrada: URL) async throws -> UInt64 {
                let otra = carpeta.appendingPathComponent("otra-\(UUID().uuidString).mov")
                return UInt64(try await InterpoladorVideo().interpolar(
                    entrada: entrada, salida: otra,
                    ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .equilibrada, plazo: 600)).picoMemoriaBytes) / 1_048_576
            }
            let antes = try await pico(corto), despues = try await pico(origen)
            picoMB = numericCast(despues)
            aumentos.append(numericCast(despues) - numericCast(antes))
        }
        #expect(aumentos.min()! < 550, "aumentos de \(aumentos) MB: la memoria crece con la duración")
        print("MEDICIÓN 5 s 1080p 2× con audio: \(String(format: "%.2f", segundos)) s,"
              + " pico \(picoMB) MB (1 s: \(picoCortoMB) MB), \(resultado.fotogramas) fotogramas")
        let contados = try await contarFotogramas(salida)
        let framesOrigen = try await contarFotogramas(origen)
        #expect(contados == framesOrigen * 2, "2× contó \(contados) para \(framesOrigen)")
        let audioOrigen = try await hashAudio(origen)
        let audioSalida = try await hashAudio(salida)
        #expect(audioOrigen.0 == audioSalida.0)
        #expect(audioOrigen.1 == audioSalida.1)
    }

    @Test("El plazo vence con causa tipada, corta el trabajo y no deja archivo")
    func plazoVencido() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente-plazo.mov")
        try await crearClip(origen, segundos: 2, ancho: 640, alto: 360, conAudio: true)
        let salida = carpeta.appendingPathComponent("salida-plazo.mov")

        // Plazo imposible: la primera comprobación dentro del bucle ya lo supera.
        // Se registra el progreso máximo: si el plazo solo se mirase al terminar,
        // la operación escribiría el clip entero (progreso 1) antes de fallar.
        let maximo = CajaProgreso()
        await #expect(throws: ErrorInterpolacionVideo.tiempoAgotado) {
            _ = try await InterpoladorVideo().interpolar(
                entrada: origen, salida: salida,
                ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .rapida, plazo: 0.001),
                progreso: { maximo.anotar($0) })
        }
        #expect(maximo.valor < 0.5,
                "el plazo no cortó el trabajo: progreso máximo \(maximo.valor)")
        #expect(!FileManager.default.fileExists(atPath: salida.path))
        let restos = try FileManager.default.contentsOfDirectory(atPath: carpeta.path)
            .filter { $0.hasSuffix(".tmp") }
        #expect(restos.isEmpty, "quedaron temporales: \(restos)")
    }

    @Test("cancelar no deja archivo ni temporal")
    func cancelarSinRestos() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente-cancelar.mov")
        try await crearClip(origen, segundos: 3, ancho: 640, alto: 360, conAudio: true)
        let salida = carpeta.appendingPathComponent("salida-cancelada.mov")
        // Cancelar en cuanto llega el primer progreso: la interpolación es rápida
        // y con un retardo fijo podía terminar antes de la cancelación, que es
        // precisamente lo que hacía que esta prueba dependiera de la velocidad.
        let aviso = AvisoCancelacion()
        let tarea = Task {
            try await InterpoladorVideo().interpolar(
                entrada: origen, salida: salida,
                ajustes: AjustesInterpolacionVideo(factor: .x4, calidad: .alta, plazo: 300),
                progreso: { _ in aviso.cancelarUnaVez() })
        }
        aviso.registrar(tarea)
        _ = try? await tarea.value
        #expect(aviso.cancelo, "la prueba debía cancelar durante la interpolación")
        #expect(!FileManager.default.fileExists(atPath: salida.path))
        let restos = try FileManager.default.contentsOfDirectory(atPath: carpeta.path)
            .filter { $0.hasSuffix(".tmp") }
        #expect(restos.isEmpty, "quedaron temporales: \(restos)")
    }

    @Test("Cancelar después de cerrar el audio, durante el cierre del vídeo, no deja restos")
    func cancelarDuranteCierreAudio() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente-cierre-audio.mov")
        // El vídeo dura más: al 25 % de progreso, el lector de audio ya agotó
        // sus 0,4 s y el escritor ha cerrado esa pista antes de acabar el vídeo.
        try await crearClip(origen, segundos: 3, ancho: 640, alto: 360,
                            conAudio: true, segundosAudio: 0.4)
        let salida = carpeta.appendingPathComponent("salida-cierre-audio.mov")
        let aviso = AvisoCancelacion()
        let tarea = Task {
            try await InterpoladorVideo().interpolar(
                entrada: origen, salida: salida,
                ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .rapida, plazo: 60),
                progreso: { valor in
                    if valor >= 0.25 { aviso.cancelarUnaVez() }
                })
        }
        aviso.registrar(tarea)
        await #expect(throws: ErrorInterpolacionVideo.cancelado) { try await tarea.value }
        #expect(aviso.cancelo, "la cancelación debía llegar después del cierre de la pista de audio")
        #expect(!FileManager.default.fileExists(atPath: salida.path))
        let restos = try FileManager.default.contentsOfDirectory(atPath: carpeta.path)
            .filter { $0.hasSuffix(".tmp") }
        #expect(restos.isEmpty, "quedaron temporales: \(restos)")
    }

    @Test("Avisa de la profundidad y del HDR, y calla con un clip SDR de 8 bits")
    func avisoDeColor() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente-color.mov")
        try await crearClip(origen, segundos: 1, ancho: 320, alto: 240, conAudio: false)
        #expect(try await InterpoladorVideo.avisoColor(de: origen) == nil)
        #expect(InterpoladorVideo.avisoColor(bits: 10, esHDR: false)?.contains("10") == true)
        #expect(InterpoladorVideo.avisoColor(bits: 10, esHDR: true)?.contains("HDR") == true)
    }

    @Test("Los fotogramas intermedios caen a distancias iguales", arguments: [
        AjustesInterpolacionVideo.Factor.x2, .x4,
    ])
    func instantesExactos(factor: AjustesInterpolacionVideo.Factor) async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente-instantes.mov")
        try await crearClip(origen, segundos: 1, ancho: 320, alto: 240, conAudio: false)
        let salida = carpeta.appendingPathComponent("salida-instantes.mov")
        _ = try await InterpoladorVideo().interpolar(
            entrada: origen, salida: salida,
            ajustes: AjustesInterpolacionVideo(factor: factor, calidad: .rapida, plazo: 60))
        let instantes = try await instantesDeFotogramas(salida)
        let paso = 1 / (fps * Double(factor.rawValue))
        #expect(instantes.count == Int(fps) * factor.rawValue)
        for (indice, instante) in instantes.enumerated() {
            #expect(abs(instante - Double(indice) * paso) < 1e-6, "fotograma \(indice): \(instante) s")
        }
    }

    @Test("Una entrada inexistente falla con error tipado y no crea nada")
    func entradaIlegible() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let salida = carpeta.appendingPathComponent("salida-inexistente.mov")
        await #expect(throws: ErrorInterpolacionVideo.entradaIlegible) {
            _ = try await InterpoladorVideo().interpolar(
                entrada: carpeta.appendingPathComponent("no-existe.mov"),
                salida: salida,
                ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .rapida, plazo: 60))
        }
        #expect(!FileManager.default.fileExists(atPath: salida.path))
    }

    enum Dano: CaseIterable { case videoCortado, videoEstropeado, audioCortado }

    @Test("Un vídeo cortado o dañado da error y no se guarda a medias", arguments: Dano.allCases)
    func entradaDanada(_ dano: Dano) async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente.mov")
        if dano == .audioCortado {
            // El audio dura más que el vídeo: el final del archivo es solo audio.
            try await crearClip(origen, segundos: 1, ancho: 320, alto: 240,
                                conAudio: true, segundosAudio: 12)
        } else {
            try await crearVideoSolo(origen, segundos: 4, ancho: 320, alto: 240)
        }
        var datos = try Data(contentsOf: origen)
        switch dano {
        case .videoCortado: datos = datos.prefix(datos.count * 6 / 10)
        case .audioCortado: datos = datos.prefix(datos.count * 9 / 10)
        case .videoEstropeado:
            let centro = datos.count / 2
            datos.replaceSubrange(centro..<centro + 6_000, with: Data(repeating: 0xA5, count: 6_000))
        }
        try datos.write(to: origen)
        let intactos = try await contarFotogramas(origen)
        if dano == .audioCortado {
            #expect(intactos == Int(fps), "el corte debía dejar entero el vídeo")
        } else {
            #expect(intactos > 0 && intactos < Int(fps) * 4, "el daño debía cortar la lectura: \(intactos)")
        }

        let salida = carpeta.appendingPathComponent("salida.mov")
        await #expect(throws: ErrorInterpolacionVideo.entradaIlegible) {
            _ = try await InterpoladorVideo().interpolar(
                entrada: origen, salida: salida,
                ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .rapida, plazo: 60))
        }
        let restos = try FileManager.default.contentsOfDirectory(atPath: carpeta.path)
            .filter { $0.contains("salida") }
        #expect(restos.isEmpty, "quedaron restos: \(restos)")
    }

    @Test("Un audio más largo que el vídeo se conserva entero y no agota el plazo")
    func audioMasLargoQueElVideo() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente.mov")
        try await crearClip(origen, segundos: 1, ancho: 320, alto: 240,
                            conAudio: true, segundosAudio: 12)
        let salida = carpeta.appendingPathComponent("salida.mov")
        let resultado = try await InterpoladorVideo().interpolar(
            entrada: origen, salida: salida,
            ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .rapida, plazo: 20))
        #expect(resultado.fotogramas == Int(fps) * 2)
        let audioOrigen = try await hashAudio(origen)
        let audioSalida = try await hashAudio(salida)
        #expect(audioOrigen == audioSalida)
    }

    @Test("La cuenta de audio es la misma aunque el archivo lo reparta de otra forma")
    func cuentaDeAudioSinIntercalado() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente.mov")
        try await crearClip(origen, segundos: 2, ancho: 320, alto: 240, conAudio: true)
        let menudo = carpeta.appendingPathComponent("menudo.mov")
        let grueso = carpeta.appendingPathComponent("grueso.mov")
        try await reempaquetarAudio(origen, en: menudo, trozo: 0.05)
        try await reempaquetarAudio(origen, en: grueso, trozo: 1)
        let partes = try await hashAudio(menudo)
        let entero = try await hashAudio(grueso)
        #expect(partes.0 == entero.0)
        #expect(partes.1 == entero.1)
    }

    /// Primarios y transferencia tal como van en el átomo `colr` del vídeo.
    enum Etiquetas: CaseIterable {
        case noAdmitidas, incompletas

        var codigos: Data {
            switch self {
            case .noAdmitidas: Data([0, 4, 0, 4])
            case .incompletas: Data([0, 2, 0, 2])
            }
        }
    }

    @Test("Un vídeo con etiquetas de color incompletas o no admitidas se suaviza sin cerrar la app",
          arguments: Etiquetas.allCases)
    func etiquetasDeColorParciales(_ caso: Etiquetas) async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("parcial.mov")
        // ProRes lleva las etiquetas solo en el contenedor; H.264 las repite en sus datos.
        try await crearVideoSolo(origen, segundos: 1, ancho: 320, alto: 240, codec: .proRes422, color: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ])
        var datos = try Data(contentsOf: origen)
        let atomo = try #require(datos.range(of: Data("colrnclc".utf8)))
        datos.replaceSubrange(atomo.upperBound..<atomo.upperBound + 4, with: caso.codigos)
        try datos.write(to: origen)
        let leida = try await AVURLAsset(url: origen).loadTracks(withMediaType: .video).first!
        let formato = try #require(try await leida.load(.formatDescriptions).first)
        let etiquetas = try #require(CMFormatDescriptionGetExtensions(formato) as? [String: Any])
        #expect(etiquetas[kCMFormatDescriptionExtension_YCbCrMatrix as String] != nil)
        let primarios = etiquetas[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
        #expect((primarios == nil) == (caso == .incompletas), "primarios leídos: \(primarios ?? "ninguno")")

        let resultado = try await InterpoladorVideo().interpolar(
            entrada: origen, salida: carpeta.appendingPathComponent("salida.mov"),
            ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .rapida, plazo: 60))
        #expect(resultado.fotogramas == Int(fps) * 2)
    }

    @Test("Un color liso no parpadea entre los fotogramas originales y los nuevos",
          arguments: [true, false])
    func colorEstable(etiquetado: Bool) async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente-lisa.mov")
        try await crearVideoSolo(origen, segundos: 1, ancho: 640, alto: 480, color: etiquetado ? [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_SMPTE_C,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_601_4,
        ] : nil, liso: true)
        let salida = carpeta.appendingPathComponent("salida-lisa.mov")
        _ = try await InterpoladorVideo().interpolar(
            entrada: origen, salida: salida,
            ajustes: AjustesInterpolacionVideo(factor: .x4, calidad: .rapida, plazo: 60))
        let tonos = try await tonosDeFotogramas(salida)
        #expect(tonos.count == Int(fps) * 4)
        for canal in 0..<3 {
            let valores = tonos.map { $0[canal] }
            let salto = (valores.max() ?? 0) - (valores.min() ?? 0)
            #expect(salto <= 4, "el canal \(canal) salta \(salto) niveles: \(valores.prefix(8))")
        }
    }

    @Test("Un destino ya ocupado no se sobrescribe y falla con causa tipada")
    func destinoOcupado() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("fuente-ocupado.mov")
        try await crearClip(origen, segundos: 1, ancho: 320, alto: 240, conAudio: false)
        let salida = carpeta.appendingPathComponent("salida-ocupado.mov")
        try Data("ya existe".utf8).write(to: salida)
        await #expect(throws: ErrorInterpolacionVideo.archivoEnUso) {
            _ = try await InterpoladorVideo().interpolar(
                entrada: origen, salida: salida,
                ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .rapida, plazo: 60))
        }
        let contenido = try Data(contentsOf: salida)
        #expect(contenido == Data("ya existe".utf8), "el destino existente no debe tocarse")
    }

    @Test("Un clip sin pista de vídeo falla con causa tipada")
    func sinPistaVideo() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("solo-audio.wav")
        try crearAudioSolo(origen, segundos: 1)
        let salida = carpeta.appendingPathComponent("salida-sin-video.mov")
        await #expect(throws: ErrorInterpolacionVideo.sinPistaVideo) {
            _ = try await InterpoladorVideo().interpolar(
                entrada: origen, salida: salida,
                ajustes: AjustesInterpolacionVideo(factor: .x2, calidad: .rapida, plazo: 60))
        }
        #expect(!FileManager.default.fileExists(atPath: salida.path))
    }

    // MARK: - Generación en la Galería

    private struct OrigenGaleria {
        let raiz: URL
        let carpeta: URL
        let video: URL
    }

    private func origenEnGaleria(_ base: URL, segundos: Double = 1) async throws -> OrigenGaleria {
        let raiz = base.appendingPathComponent("generaciones", isDirectory: true)
        let carpeta = raiz.appendingPathComponent("video/2026-12-01/0123456789abcdef", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let video = carpeta.appendingPathComponent("salida.mov")
        try await crearClip(video, segundos: segundos, ancho: 320, alto: 240, conAudio: true)
        for auxiliar in ["salida-video.mov", "salida-audio.wav"] {
            try FileManager.default.removeItem(at: carpeta.appendingPathComponent(auxiliar))
        }
        try Data(#"{"tipo":"video","modo":"txt2vid","contenido_adultos":true}"#.utf8)
            .write(to: carpeta.appendingPathComponent("receta.json"))
        return OrigenGaleria(raiz: raiz, carpeta: carpeta, video: video)
    }

    private func carpetasDeVideo(_ raiz: URL) throws -> [String] {
        let video = raiz.appendingPathComponent("video")
        return try FileManager.default.subpathsOfDirectory(atPath: video.path)
            .filter { $0.split(separator: "/").count == 2 }.sorted()
    }

    @Test("El vídeo suavizado es una generación nueva con modelo, ajustes, entrada y miniatura")
    func generacionConProcedencia() async throws {
        let base = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: base) }
        let origen = try await origenEnGaleria(base)
        let antes = try Data(contentsOf: origen.video)

        let resultado = try await InterpoladorVideo().suavizar(
            video: origen.video, origenJobId: "0123456789abcdef", carpeta: origen.carpeta,
            ajustes: AjustesInterpolacionVideo(factor: .x4, calidad: .rapida, plazo: 60))

        let carpeta = resultado.salida.deletingLastPathComponent()
        #expect(resultado.salida.path.hasPrefix(origen.raiz.appendingPathComponent("video").path + "/"))
        #expect(carpeta != origen.carpeta)
        let previa = carpeta.appendingPathComponent("previas/primer-fotograma.jpg")
        #expect(NSData(contentsOf: previa)?.length ?? 0 > 0)

        let datos = try Data(contentsOf: carpeta.appendingPathComponent("receta.json"))
        let receta = try JSONDecoder().decode(RecetaGenerar.self, from: datos)
        #expect(receta.tipo == .video)
        #expect(receta.motorId == ModeloSuavizado.motorId)
        #expect(receta.modelo?.id == ModeloSuavizado.id)
        #expect(receta.modelo?.sha256 == ModeloSuavizado.sha256)
        #expect(receta.parametros.factor == 4)
        #expect(receta.parametros.metodo == "rapida")
        #expect(receta.metricas?.resolucion == "320x240")
        #expect(receta.metricas?.fps == 96)
        #expect(receta.contenidoAdultos == true)
        #expect(receta.entradas.map(\.ruta) == [origen.video.path])
        #expect(receta.entradas.first?.origenJobId == "0123456789abcdef")
        let salida = try #require(receta.salidas.first)
        #expect(salida.ruta == resultado.salida.path)
        let huella = SHA256.hash(data: try Data(contentsOf: resultado.salida))
            .map { String(format: "%02x", $0) }.joined()
        #expect(salida.sha256 == huella)

        #expect(try Data(contentsOf: origen.video) == antes, "el original no se modifica")
        #expect(try carpetasDeVideo(origen.raiz).count == 2, "solo el original y la generación nueva")
    }

    @Test("Cancelar no deja generación ni carpeta temporal en la Galería")
    func cancelarGeneracion() async throws {
        let base = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: base) }
        let origen = try await origenEnGaleria(base, segundos: 2)
        let aviso = AvisoCancelacion()
        let tarea = Task {
            try await InterpoladorVideo().suavizar(
                video: origen.video, origenJobId: "0123456789abcdef", carpeta: origen.carpeta,
                ajustes: AjustesInterpolacionVideo(factor: .x4, calidad: .alta, plazo: 60),
                progreso: { _ in aviso.cancelarUnaVez() })
        }
        aviso.registrar(tarea)
        await #expect(throws: ErrorInterpolacionVideo.cancelado) { try await tarea.value }
        #expect(try carpetasDeVideo(origen.raiz) == ["2026-12-01/0123456789abcdef"])
    }

    @Test("Un vídeo fuera de la Galería se rechaza sin escribir nada")
    func fueraDeGaleria() async throws {
        let base = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: base) }
        let video = base.appendingPathComponent("suelto.mov")
        try await crearClip(video, segundos: 1, ancho: 320, alto: 240, conAudio: false)
        await #expect(throws: ErrorInterpolacionVideo.fueraDeGaleria) {
            _ = try await InterpoladorVideo().suavizar(
                video: video, origenJobId: "suelto", carpeta: base, ajustes: AjustesInterpolacionVideo())
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path) == ["suelto.mov"])
    }

    @Test("La huella que guarda la receta es la de los pesos incluidos")
    func huellaDeLosPesos() throws {
        let pesos = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Vendor/RifeMetal/Sources/RifeMetal/Resources/\(ModeloSuavizado.id).rmw")
        let huella = SHA256.hash(data: try Data(contentsOf: pesos)).map { String(format: "%02x", $0) }.joined()
        #expect(huella == ModeloSuavizado.sha256)
    }
}
