//
//  PistaAcompanamiento.swift — la pista que se acompaña, en el único formato que lee Magenta RealTime
//

import AudioToolbox
import Foundation
import GestorModelosCore

enum PistaAcompanamientoError: LocalizedError, Sendable {
    case ilegible, vacia, larga, noEscrita

    var errorDescription: String? {
        switch self {
        case .ilegible: TextosZona02d.t("estudio.acompanamiento.pista-ilegible")
        case .vacia: TextosZona02d.t("estudio.acompanamiento.pista-vacia")
        case .larga: TextosZona02d.t("estudio.acompanamiento.pista-larga",
                                     PlanEstudio.formatear(PistaAcompanamiento.segundosMaximos / 60, decimales: 1))
        case .noEscrita: TextosZona02d.t("estudio.acompanamiento.pista-no-escrita")
        }
    }
}

nonisolated enum PistaAcompanamiento {
    static let muestreo = 48_000.0
    private static let canales: UInt32 = 2
    private static let bytesPorTrama: UInt32 = 4
    /// El backend admite 64 MB por entrada; el resto es la cabecera del WAV.
    static let segundosMaximos = Double(64 * 1024 * 1024 - 8192) / (muestreo * Double(bytesPorTrama))

    /// WAV de 48 kHz, estéreo y 16 bits a partir de cualquier audio que lea el sistema.
    static func convertir(_ origen: URL, en destino: URL) throws(PistaAcompanamientoError) {
        var entrada: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(origen as CFURL, &entrada) == noErr, let entrada else { throw .ilegible }
        defer { ExtAudioFileDispose(entrada) }

        var propio = AudioStreamBasicDescription()
        var tamano = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(entrada, kExtAudioFileProperty_FileDataFormat, &tamano, &propio) == noErr,
              propio.mSampleRate > 0, propio.mChannelsPerFrame > 0 else { throw .ilegible }
        // Una pista mono se lee mono y se duplica al escribir: así suena igual por los dos lados.
        let canalesLeidos = min(propio.mChannelsPerFrame, canales)
        var lectura = pcm(canales: canalesLeidos)
        guard ExtAudioFileSetProperty(entrada, kExtAudioFileProperty_ClientDataFormat, tamano, &lectura) == noErr
        else { throw .ilegible }

        var formato = pcm(canales: canales)
        var salida: ExtAudioFileRef?
        guard ExtAudioFileCreateWithURL(destino as CFURL, kAudioFileWAVEType, &formato, nil,
                                        AudioFileFlags.eraseFile.rawValue, &salida) == noErr, let salida
        else { throw .noEscrita }
        defer { ExtAudioFileDispose(salida) }

        let tramasPorBloque = 16_384
        var bloque = [Int16](repeating: 0, count: tramasPorBloque * Int(canales))
        var estereo = bloque
        var escritas = 0
        while true {
            var tramas = UInt32(tramasPorBloque)
            guard mover(entrada, &bloque, canales: canalesLeidos, tramas: &tramas, con: ExtAudioFileRead) == noErr
            else { throw .ilegible }
            if tramas == 0 { break }
            escritas += Int(tramas)
            guard Double(escritas) / muestreo <= segundosMaximos else { throw .larga }
            if canalesLeidos == 1 {
                for i in 0..<Int(tramas) { estereo[2 * i] = bloque[i]; estereo[2 * i + 1] = bloque[i] }
            } else {
                swap(&estereo, &bloque)
            }
            let codigo = mover(salida, &estereo, canales: canales, tramas: &tramas) { archivo, n, lista in
                ExtAudioFileWrite(archivo, n.pointee, lista)
            }
            guard codigo == noErr else { throw .noEscrita }
        }
        guard escritas > 0 else { throw .vacia }
    }

    private static func mover(_ archivo: ExtAudioFileRef, _ muestras: inout [Int16], canales: UInt32, tramas: inout UInt32,
                              con operacion: (ExtAudioFileRef, UnsafeMutablePointer<UInt32>,
                                              UnsafeMutablePointer<AudioBufferList>) -> OSStatus) -> OSStatus {
        muestras.withUnsafeMutableBytes { bytes in
            var lista = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: canales, mDataByteSize: tramas * canales * 2, mData: bytes.baseAddress))
            return operacion(archivo, &tramas, &lista)
        }
    }

    private static func pcm(canales: UInt32) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: muestreo, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: canales * 2, mFramesPerPacket: 1, mBytesPerFrame: canales * 2,
            mChannelsPerFrame: canales, mBitsPerChannel: 16, mReserved: 0)
    }
}
