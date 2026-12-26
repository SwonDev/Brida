//
//  MezclaApp.swift — el volumen de una sola app
//
//  macOS deja quedarse con lo que suena de una app (un «tap») y volver a ponerlo en la salida con otro volumen. Mientras dura, la
//  app no suena por su cuenta: por eso lo primero es no dejar nunca a nadie en silencio. Hasta oír algo de verdad por el tap no se
//  calla a la app, porque sin el permiso macOS lo entrega vacío y sin decirlo. Y si Brida se cierra, macOS deshace el tap solo.
//

import CoreAudio
import Foundation
import Synchronization

/// Lo que comparten el hilo del audio y el principal. En el del audio no se puede esperar a nadie ni pedir memoria.
final class EstadoMezcla: Sendable {
    /// La ganancia pedida, como bits de un `Float`.
    private let bits: Atomic<UInt32>
    /// Se ha oído algo: el permiso está dado.
    let oida = Atomic(false)
    /// La app ya está callada y le toca sonar a la mezcla.
    let alMando = Atomic(false)

    init(_ ganancia: Float) { bits = Atomic(ganancia.bitPattern) }

    var ganancia: Float {
        get { Float(bitPattern: bits.load(ordering: .relaxed)) }
        set { bits.store(newValue.bitPattern, ordering: .relaxed) }
    }
}

enum CuentaMezcla {
    /// Copia `entrada` en `salida` con la ganancia, que va de `desde` a `hasta` a lo largo del trozo para que no chasquee.
    /// Lo que no cabe se redondea en vez de cortarse.
    static func mezclar(_ entrada: UnsafePointer<Float>, canales: Int, en salida: UnsafeMutablePointer<Float>, canales canalesSalida: Int,
                        muestras: Int, desde: Float, hasta: Float) {
        let paso = muestras > 0 ? (hasta - desde) / Float(muestras) : 0
        var ganancia = desde
        for muestra in 0..<muestras {
            ganancia += paso
            for canal in 0..<canalesSalida where canal < 2 {
                salida[muestra * canalesSalida + canal] = limitar(entrada[muestra * canales + min(canal, canales - 1)] * ganancia)
            }
        }
    }

    /// Hasta 0,8 pasa igual; a partir de ahí se acerca a 1 sin llegar.
    static func limitar(_ valor: Float) -> Float {
        let tamano = abs(valor)
        guard tamano > 0.8 else { return valor }
        return (valor < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((tamano - 0.8) / 0.2))
    }

    static func hayAlgo(_ entrada: UnsafePointer<Float>, _ cuantos: Int) -> Bool {
        for indice in 0..<cuantos where entrada[indice] != 0 { return true }
        return false
    }
}

/// En qué punto está la mezcla de una app.
enum FaseMezcla: Sendable, Equatable {
    /// Aún no ha llegado sonido por el tap: la app suena por su cuenta, a su volumen de siempre.
    case esperando
    /// La app está callada y suena por aquí, con su volumen.
    case alMando
    /// macOS no ha dejado montarla. La app suena por su cuenta.
    case fallo
}

@MainActor
protocol MezclaAudio: AnyObject {
    var ganancia: Float { get set }
    /// Los procesos de la app cambian: un navegador abre y cierra los suyos.
    func seguir(_ procesos: [ObjetoAudio])
    /// La app ha empezado o ha dejado de sonar. Sin sonido no se tiene la salida abierta: no dejaría dormir el Mac.
    func sonando(_ si: Bool)
    /// Lo deshace todo: la app vuelve a sonar por su cuenta.
    func parar()
}

@MainActor
final class MezclaApp: MezclaAudio {
    private let estado: EstadoMezcla
    private let montaje: MontajeMezcla

    /// `probado`: ya se ha oído otra app desde que se abrió la barra, así que el permiso está y se puede callar desde el principio.
    init(procesos: [ObjetoAudio], salida: String, ganancia: Float, probado: Bool, alCambiar: @escaping @MainActor (FaseMezcla) -> Void) {
        estado = EstadoMezcla(ganancia)
        montaje = MontajeMezcla(estado: estado) { fase in
            DispatchQueue.main.async { MainActor.assumeIsolated { alCambiar(fase) } }
        }
        let ids = procesos.map(\.id)
        montaje.hacer { $0.montar(ids, salida: salida, probado: probado) }
    }

    var ganancia: Float {
        get { estado.ganancia }
        set { estado.ganancia = newValue }
    }

    func seguir(_ procesos: [ObjetoAudio]) {
        let ids = procesos.map(\.id)
        montaje.hacer { $0.seguir(ids) }
    }

    func sonando(_ si: Bool) { montaje.hacer { $0.sonando(si) } }
    func parar() { montaje.hacer { $0.desmontar() } }
}

/// Lo que toca Core Audio. Va en su propia cola y nunca en el hilo principal: la primera vez, macOS deja esperando a quien monta la
/// mezcla hasta que la persona contesta al permiso, y la barra se quedaría congelada.
private final class MontajeMezcla: @unchecked Sendable {
    /// Todo lo de abajo se usa solo desde aquí.
    private static let cola = DispatchQueue(label: "brida.mezcla", qos: .userInteractive)
    private let estado: EstadoMezcla
    private let avisar: @Sendable (FaseMezcla) -> Void
    private let descripcion = CATapDescription()
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aparato = AudioObjectID(kAudioObjectUnknown)
    private var entrega: AudioDeviceIOProcID?
    private var enMarcha = false

    init(estado: EstadoMezcla, avisar: @escaping @Sendable (FaseMezcla) -> Void) {
        self.estado = estado
        self.avisar = avisar
    }

    /// Si alguien la suelta sin pararla, la app no puede quedarse callada para siempre.
    deinit { desmontar() }

    /// En orden y de una en una.
    func hacer(_ trabajo: @escaping @Sendable (MontajeMezcla) -> Void) { Self.cola.async { trabajo(self) } }

    func montar(_ procesos: [AudioObjectID], salida: String, probado: Bool) {
        descripcion.processes = procesos
        descripcion.isMixdown = true
        descripcion.isMono = false
        descripcion.isExclusive = false
        descripcion.uuid = UUID()
        descripcion.name = "Brida"
        descripcion.isPrivate = true
        descripcion.muteBehavior = probado ? .muted : .unmuted
        if probado { estado.oida.store(true, ordering: .relaxed) }
        guard AudioHardwareCreateProcessTap(descripcion, &tap) == noErr, crearAparato(salida), crearEntrega() else { return fallar() }
        if probado {
            estado.alMando.store(true, ordering: .releasing)
            avisar(.alMando)
        } else {
            avisar(.esperando)
        }
    }

    private func fallar() {
        desmontar()
        avisar(.fallo)
    }

    /// Un aparato privado que junta la salida de verdad y el tap: así las dos cosas van con el mismo reloj.
    private func crearAparato(_ salida: String) -> Bool {
        let partes: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Brida", kAudioAggregateDeviceUIDKey: "brida.mezcla.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: salida, kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: salida]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: descripcion.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        return AudioHardwareCreateAggregateDevice(partes as CFDictionary, &aparato) == noErr
    }

    private func crearEntrega() -> Bool {
        let estado = estado
        let oir: @Sendable () -> Void = { [weak self] in self?.hacer { $0.tomarElMando() } }
        // Solo lo toca el hilo del audio, y nunca dos a la vez.
        nonisolated(unsafe) var ganancia: Float = 0
        let bloque: AudioDeviceIOBlock = { _, entrada, _, salida, _ in
            let entradas = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: entrada))
            // El tap va detrás de las entradas que ya tuviera la salida, como el micrófono de unos cascos.
            guard let toma = entradas.last, let datos = toma.mData?.assumingMemoryBound(to: Float.self), toma.mNumberChannels > 0 else { return }
            let canales = Int(toma.mNumberChannels), muestras = Int(toma.mDataByteSize) / MemoryLayout<Float>.stride / canales
            guard estado.alMando.load(ordering: .acquiring) else {
                if CuentaMezcla.hayAlgo(datos, muestras * canales), !estado.oida.exchange(true, ordering: .relaxed) { oir() }
                return
            }
            guard let destino = UnsafeMutableAudioBufferListPointer(salida).first, destino.mNumberChannels > 0,
                  let sonido = destino.mData?.assumingMemoryBound(to: Float.self) else { return }
            let canalesSalida = Int(destino.mNumberChannels), pedida = estado.ganancia
            CuentaMezcla.mezclar(datos, canales: canales, en: sonido, canales: canalesSalida,
                                 muestras: min(muestras, Int(destino.mDataByteSize) / MemoryLayout<Float>.stride / canalesSalida),
                                 desde: ganancia, hasta: pedida)
            ganancia = pedida
        }
        guard AudioDeviceCreateIOProcIDWithBlock(&entrega, aparato, nil, bloque) == noErr, let entrega else { return false }
        soloElTap(entrega)
        return true
    }

    /// Si la salida trae micrófono, no se abre: aquí solo interesa el tap.
    private func soloElTap(_ entrega: AudioDeviceIOProcID) {
        let cuantas = ObjetoAudio(id: aparato).objetos(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).count
        guard cuantas > 1 else { return }
        let tamano = MemoryLayout<AudioHardwareIOProcStreamUsage>.size + (cuantas - 1) * MemoryLayout<UInt32>.size
        let memoria = UnsafeMutableRawPointer.allocate(byteCount: tamano, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { memoria.deallocate() }
        let uso = memoria.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        uso.pointee.mIOProc = unsafeBitCast(entrega, to: UnsafeMutableRawPointer.self)
        uso.pointee.mNumberStreams = UInt32(cuantas)
        let hueco = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) ?? 12
        for indice in 0..<cuantas { memoria.storeBytes(of: indice == cuantas - 1 ? 1 : 0, toByteOffset: hueco + indice * 4, as: UInt32.self) }
        var direccion = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyIOProcStreamUsage, mScope: kAudioObjectPropertyScopeInput,
                                                   mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(aparato, &direccion, 0, nil, UInt32(tamano), memoria)
    }

    /// Ha llegado sonido: se calla a la app y desde este momento suena por aquí.
    private func tomarElMando() {
        guard tap != kAudioObjectUnknown, !estado.alMando.load(ordering: .relaxed) else { return }
        descripcion.muteBehavior = .muted
        guard ponerDescripcion() else { return fallar() }
        estado.alMando.store(true, ordering: .releasing)
        avisar(.alMando)
    }

    func seguir(_ procesos: [AudioObjectID]) {
        guard tap != kAudioObjectUnknown, procesos != descripcion.processes else { return }
        descripcion.processes = procesos
        if !ponerDescripcion() { fallar() }
    }

    private func ponerDescripcion() -> Bool {
        var direccion = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyDescription, mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
        var valor = descripcion
        return withUnsafeMutablePointer(to: &valor) {
            AudioObjectSetPropertyData(tap, &direccion, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0) == noErr
        }
    }

    func sonando(_ si: Bool) {
        guard let entrega, si != enMarcha else { return }
        if si {
            // Si no arranca, la app no puede quedarse callada.
            guard AudioDeviceStart(aparato, entrega) == noErr else { return fallar() }
        } else {
            AudioDeviceStop(aparato, entrega)
        }
        enMarcha = si
    }

    func desmontar() {
        // El tap, lo primero: desde ahí la app ya suena por su cuenta.
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        if let entrega {
            AudioDeviceStop(aparato, entrega)
            AudioDeviceDestroyIOProcID(aparato, entrega)
        }
        if aparato != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aparato) }
        tap = AudioObjectID(kAudioObjectUnknown)
        aparato = AudioObjectID(kAudioObjectUnknown)
        entrega = nil
        enMarcha = false
    }
}
