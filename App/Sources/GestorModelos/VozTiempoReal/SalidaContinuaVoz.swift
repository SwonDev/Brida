//
//  SalidaContinuaVoz.swift — la voz que llega a trozos, sonando seguida
//
//  El servicio manda una trama de 133 ms por cada una del micrófono. Suenan en el mismo motor que escucha: así el procesado de
//  voz del sistema sabe qué está sonando y lo resta de la entrada, y la voz no se oye a sí misma.
//

import AVFoundation
import Synchronization

/// Cola de muestras entre el actor principal, que escribe, y el hilo de render, que lee sin bloquear. `@unchecked Sendable`: el
/// búfer solo lo escribe quien encola, por delante de `escritas`, y solo lo lee el render, por detrás; las cuentas son atómicas.
nonisolated final class ColaAudioVoz: @unchecked Sendable {
    /// Lo que se espera a tener antes de sonar: absorbe el vaivén entre trama y trama.
    static let margen = 1_440                  // 60 ms a 24 kHz
    /// Con más de esto pendiente, el silencio que llega se descarta para no ir cada vez más atrasado.
    static let atraso = 6_000                  // 250 ms
    private static let capacidad = 1 << 20     // 43 s

    private let bufer = UnsafeMutablePointer<Float>.allocate(capacity: ColaAudioVoz.capacidad)
    private let escritas = Atomic<Int>(0)
    private let leidas = Atomic<Int>(0)
    /// Lo encolado antes de aquí ya no suena.
    private let desde = Atomic<Int>(0)
    private let sonando = Atomic<Bool>(false)

    init() { bufer.initialize(repeating: 0, count: Self.capacidad) }
    deinit { bufer.deallocate() }

    var pendientes: Int {
        max(0, escritas.load(ordering: .acquiring) - max(leidas.load(ordering: .acquiring), desde.load(ordering: .acquiring)))
    }

    /// Añade una trama. Devuelve su nivel, de 0 a 1.
    @discardableResult
    func encolar(_ datos: Data) -> Float {
        let cuenta = datos.count / 4
        guard cuenta > 0 else { return 0 }
        return datos.withUnsafeBytes { crudo -> Float in
            func muestra(_ i: Int) -> Float {
                let valor = Float(bitPattern: UInt32(littleEndian: crudo.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
                return valor.isFinite ? max(-1, min(1, valor)) : 0
            }
            var suma: Float = 0
            for i in 0..<cuenta { let m = muestra(i); suma += m * m }
            let nivel = (suma / Float(cuenta)).squareRoot()
            guard pendientes + cuenta < Self.capacidad, nivel > 0.0005 || pendientes < Self.atraso else { return 0 }
            let inicio = escritas.load(ordering: .relaxed)
            for i in 0..<cuenta { bufer[(inicio + i) % Self.capacidad] = muestra(i) }
            escritas.store(inicio + cuenta, ordering: .releasing)
            return min(1, nivel * 3)
        }
    }

    /// Se calla ya: lo que quedaba por sonar se olvida.
    func vaciar() { desde.store(escritas.load(ordering: .acquiring), ordering: .releasing) }

    /// Lo llama el hilo de render. Devuelve `true` si solo hay silencio.
    func render(_ destino: UnsafeMutablePointer<Float>, cuenta: Int) -> Bool {
        let tope = escritas.load(ordering: .acquiring)
        let inicio = max(leidas.load(ordering: .relaxed), desde.load(ordering: .acquiring))
        let hay = tope - inicio
        var suena = sonando.load(ordering: .relaxed)
        if !suena, hay >= Self.margen { suena = true }
        let copiar = suena ? min(cuenta, hay) : 0
        for i in 0..<copiar { destino[i] = bufer[(inicio + i) % Self.capacidad] }
        (destino + copiar).update(repeating: 0, count: cuenta - copiar)
        leidas.store(inicio + copiar, ordering: .releasing)
        sonando.store(suena && copiar == cuenta, ordering: .relaxed)
        return copiar == 0
    }
}

/// Adónde va la voz. Las pruebas la guardan en lugar de hacerla sonar.
protocol SalidaVoz: AnyObject {
    func conectar(a motor: AVAudioEngine)
    /// Devuelve el nivel de la trama, de 0 a 1.
    func encolar(_ datos: Data) -> Float
    func callar()
    func desconectar()
}

final class SalidaContinuaVoz: SalidaVoz {
    private let cola = ColaAudioVoz()
    private weak var motor: AVAudioEngine?
    private var nodo: AVAudioSourceNode?

    func conectar(a motor: AVAudioEngine) {
        desconectar()
        guard let formato = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: RemuestreadorVoz.frecuenciaServicio,
                                          channels: 1, interleaved: false) else { return }
        let nodo = Self.nodo(cola: cola, formato: formato)
        motor.attach(nodo)
        motor.connect(nodo, to: motor.mainMixerNode, format: formato)
        self.motor = motor
        self.nodo = nodo
    }

    func encolar(_ datos: Data) -> Float { cola.encolar(datos) }
    func callar() { cola.vaciar() }

    func desconectar() {
        cola.vaciar()
        if let nodo { motor?.detach(nodo) }
        nodo = nil
        motor = nil
    }

    /// Fuera del actor principal: el bloque corre en el hilo de render.
    private nonisolated static func nodo(cola: ColaAudioVoz, formato: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: formato) { silencio, _, fotogramas, lista in
            let buferes = UnsafeMutableAudioBufferListPointer(lista)
            guard let primero = buferes.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            silencio.pointee = ObjCBool(cola.render(primero, cuenta: Int(fotogramas)))
            for otro in buferes.dropFirst() {
                otro.mData?.assumingMemoryBound(to: Float.self).update(from: primero, count: Int(fotogramas))
            }
            return noErr
        }
    }
}
