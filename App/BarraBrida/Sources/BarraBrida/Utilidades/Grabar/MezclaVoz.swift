//
//  MezclaVoz.swift — el sonido del Mac y la voz en una sola pista
//
//  Con dos pistas, muchos reproductores solo hacen sonar la primera. Las dos se pasan a 48 kHz estéreo, se colocan por su hora y
//  se suman. La voz llega un poco más tarde que el resto, así que se espera un cuarto de segundo antes de dar cada trozo por hecho.
//

import AVFoundation
import CoreMedia

final class MezclaVoz {
    enum Origen: CaseIterable { case mac, voz }

    static let frecuencia = 48_000.0
    static let espera = 12_000
    /// Muestras por trozo entregado.
    static let trozo = 1024
    private let formato = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: frecuencia, channels: 2, interleaved: true)!
    private let origenes: Set<Origen>
    private var conversores: [Origen: AVAudioConverter] = [:]
    /// Lo que falta por entregar, intercalado. La primera muestra es la número `desde`.
    private var suma: [Float] = []
    private var desde: Int64?
    private var hasta: [Origen: Int64] = [:]

    init(origenes: Set<Origen>) { self.origenes = origenes }

    /// Mete un trozo y devuelve los que ya están completos.
    func meter(_ muestras: CMSampleBuffer, de origen: Origen) -> [CMSampleBuffer] {
        guard let audio = convertir(muestras, de: origen), audio.frameLength > 0, let datos = audio.floatChannelData?[0] else { return [] }
        let cuando = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(muestras), timescale: CMTimeScale(Self.frecuencia), method: .default).value
        return meter(Array(UnsafeBufferPointer(start: datos, count: Int(audio.frameLength) * 2)), cuando: cuando, de: origen)
    }

    func meter(_ muestras: [Float], cuando: Int64, de origen: Origen) -> [CMSampleBuffer] {
        if desde == nil { desde = cuando }
        guard let desde else { return [] }
        // Una diferencia de menos de 10 ms con lo anterior es redondeo de la hora: se pega para que no haya chasquidos.
        var lugar = cuando
        if let anterior = hasta[origen], abs(anterior - cuando) < 480 { lugar = anterior }
        let cuantas = muestras.count / 2, sobra = max(0, desde - lugar)
        hasta[origen] = lugar + Int64(cuantas)
        guard sobra < cuantas else { return [] }
        let primera = Int(lugar + sobra - desde) * 2
        let ultima = primera + (cuantas - Int(sobra)) * 2
        if suma.count < ultima { suma.append(contentsOf: repeatElement(0, count: ultima - suma.count)) }
        for (indice, valor) in muestras[(Int(sobra) * 2)...].enumerated() { suma[primera + indice] += valor }
        return sacar(todo: false)
    }

    /// Lo que queda al acabar.
    func vaciar() -> [CMSampleBuffer] { sacar(todo: true) }

    private func sacar(todo: Bool) -> [CMSampleBuffer] {
        guard let primera = desde else { return [] }
        // Hasta donde han llegado todos; si uno calla, se le espera solo lo justo.
        let maximo = hasta.values.max() ?? primera
        let comun = origenes.allSatisfy { hasta[$0] != nil } ? hasta.values.min() ?? primera : primera
        let listo = todo ? maximo : max(comun, maximo - Int64(Self.espera))
        var salida: [CMSampleBuffer] = [], donde = primera
        while donde < listo, todo || listo - donde >= Int64(Self.trozo) {
            let cuantas = min(Self.trozo, Int(listo - donde)), inicio = Int(donde - primera) * 2
            if let muestra = muestra(suma[inicio..<inicio + cuantas * 2].map(Self.limitar), cuando: donde) { salida.append(muestra) }
            donde += Int64(cuantas)
        }
        suma.removeFirst(min(suma.count, Int(donde - primera) * 2))
        desde = donde
        return salida
    }

    /// Dos sonidos fuertes juntos se redondean en vez de cortarse.
    static func limitar(_ valor: Float) -> Float {
        let fuerte = abs(valor)
        guard fuerte > 0.8 else { return valor }
        return (valor < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((fuerte - 0.8) / 0.2))
    }

    private func convertir(_ muestras: CMSampleBuffer, de origen: Origen) -> AVAudioPCMBuffer? {
        let cuantas = AVAudioFrameCount(CMSampleBufferGetNumSamples(muestras))
        guard let entrada = CMSampleBufferGetFormatDescription(muestras).flatMap(AVAudioFormat.init(formatDescription:)), cuantas > 0, let original = AVAudioPCMBuffer(pcmFormat: entrada, frameCapacity: cuantas) else { return nil }
        original.frameLength = cuantas
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(muestras, at: 0, frameCount: Int32(cuantas), into: original.mutableAudioBufferList) == noErr else { return nil }
        // Al cambiar de micrófono cambia su formato.
        if conversores[origen]?.inputFormat != entrada { conversores[origen] = AVAudioConverter(from: entrada, to: formato) }
        guard let conversor = conversores[origen] else { return nil }
        let capacidad = AVAudioFrameCount(Double(cuantas) * Self.frecuencia / entrada.sampleRate) + 64
        guard let salida = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: capacidad) else { return nil }
        var dado = false
        conversor.convert(to: salida, error: nil) { _, estado in
            estado.pointee = dado ? .noDataNow : .haveData
            defer { dado = true }
            return dado ? nil : original
        }
        return salida
    }

    private func muestra(_ valores: [Float], cuando: Int64) -> CMSampleBuffer? {
        var bloque: CMBlockBuffer?
        let bytes = valores.count * MemoryLayout<Float>.size
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bloque) == noErr, let bloque,
              valores.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bloque, offsetIntoDestination: 0, dataLength: bytes) }) == noErr
        else { return nil }
        var salida: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bloque, formatDescription: formato.formatDescription, sampleCount: valores.count / 2,
                                                             presentationTimeStamp: CMTime(value: cuando, timescale: CMTimeScale(Self.frecuencia)), packetDescriptions: nil,
                                                             sampleBufferOut: &salida)
        return salida
    }
}
