//
//  ObjetoAudio.swift — leer, cambiar y escuchar las propiedades de Core Audio
//

import CoreAudio
import Foundation

struct ObjetoAudio: Hashable, Sendable {
    let id: AudioObjectID
    static let sistema = ObjetoAudio(id: AudioObjectID(kAudioObjectSystemObject))

    typealias Propiedad = AudioObjectPropertySelector
    typealias Ambito = AudioObjectPropertyScope

    private static func direccion(_ propiedad: Propiedad, _ ambito: Ambito) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: propiedad, mScope: ambito, mElement: kAudioObjectPropertyElementMain)
    }

    /// `nil` si el objeto no la tiene o ya no existe.
    func numero(_ propiedad: Propiedad, _ ambito: Ambito = kAudioObjectPropertyScopeGlobal) -> UInt32? { valor(propiedad, ambito, UInt32(0)) }
    func decimal(_ propiedad: Propiedad, _ ambito: Ambito = kAudioObjectPropertyScopeGlobal) -> Float32? { valor(propiedad, ambito, Float32(0)) }
    func pid(_ propiedad: Propiedad) -> pid_t? { valor(propiedad, kAudioObjectPropertyScopeGlobal, pid_t(0)) }

    private func valor<T: BitwiseCopyable>(_ propiedad: Propiedad, _ ambito: Ambito, _ vacio: T) -> T? {
        var direccion = Self.direccion(propiedad, ambito)
        var valor = vacio
        var tamano = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &direccion, 0, nil, &tamano, &valor) == noErr ? valor : nil
    }

    func texto(_ propiedad: Propiedad) -> String? {
        var direccion = Self.direccion(propiedad, kAudioObjectPropertyScopeGlobal)
        var valor: Unmanaged<CFString>?
        var tamano = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &direccion, 0, nil, &tamano, &valor) == noErr else { return nil }
        return valor?.takeRetainedValue() as String?
    }

    func objetos(_ propiedad: Propiedad, _ ambito: Ambito = kAudioObjectPropertyScopeGlobal) -> [ObjetoAudio] {
        var direccion = Self.direccion(propiedad, ambito)
        var tamano: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &direccion, 0, nil, &tamano) == noErr, tamano > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(tamano) / MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyData(id, &direccion, 0, nil, &tamano, &ids) == noErr else { return [] }
        return ids.prefix(Int(tamano) / MemoryLayout<AudioObjectID>.stride).map(ObjetoAudio.init)
    }

    @discardableResult
    func poner<T: BitwiseCopyable>(_ valor: T, _ propiedad: Propiedad, _ ambito: Ambito = kAudioObjectPropertyScopeGlobal) -> Bool {
        var direccion = Self.direccion(propiedad, ambito)
        var valor = valor
        return AudioObjectSetPropertyData(id, &direccion, 0, nil, UInt32(MemoryLayout<T>.size), &valor) == noErr
    }

    /// Avisa en el hilo principal cuando cambia, hasta que se suelta lo que devuelve.
    func escuchar(_ propiedad: Propiedad, _ ambito: Ambito = kAudioObjectPropertyScopeGlobal, _ alCambiar: @escaping @MainActor () -> Void) -> EscuchaAudio? {
        EscuchaAudio(id, Self.direccion(propiedad, ambito), alCambiar)
    }
}

/// Un aviso puesto en Core Audio. Se retira al soltarlo.
final class EscuchaAudio {
    private let id: AudioObjectID
    private var direccion: AudioObjectPropertyAddress
    private let bloque: AudioObjectPropertyListenerBlock

    fileprivate init?(_ id: AudioObjectID, _ direccion: AudioObjectPropertyAddress, _ alCambiar: @escaping @MainActor () -> Void) {
        self.id = id
        self.direccion = direccion
        bloque = { _, _ in MainActor.assumeIsolated { alCambiar() } }
        guard AudioObjectAddPropertyListenerBlock(id, &self.direccion, .main, bloque) == noErr else { return nil }
    }

    deinit { AudioObjectRemovePropertyListenerBlock(id, &direccion, .main, bloque) }
}
