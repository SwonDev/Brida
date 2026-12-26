//
//  MotorAudioVoz.swift · un solo AVAudioEngine para escuchar y hablar
//
//  El procesado de voz del sistema resta de la entrada lo que sale por SU
//  salida (`AVAudioIONode.h`: «taking out any of the audio that is played from
//  the device»; exige los dos nodos de E/S en modo de procesado de voz). Por
//  eso la respuesta hablada suena en este mismo motor, con un
//  `AVAudioSourceNode` conectado al mezclador principal, y no con un
//  `AVAudioPlayer` aparte, cuyo audio no tendría referencia de eco.
//
//  El corte no llama a ninguna API de AVFoundation desde el hilo del tap:
//  cambia un atómico que el bloque de render lee en el siguiente ciclo y,
//  desde entonces, entrega ceros. Desconectar el nodo se hace después, en el
//  actor principal.
//
//  Los bloques de tap y de render son `NS_SWIFT_NONSENDABLE` y este target
//  aísla por defecto en el actor principal: se construyen en funciones
//  `nonisolated` para que no hereden ese aislamiento y Swift no compruebe el
//  actor principal dentro del hilo de audio.
//

import AVFoundation
import Darwin
import GestorModelosCore
import Synchronization

// MARK: - Reloj del host

nonisolated enum RelojHost {
    private static let base: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(info.numer), UInt64(max(1, info.denom)))
    }()

    static func ns(_ host: UInt64) -> UInt64 { host &* base.numer / base.denom }
    static func ahoraNs() -> UInt64 { ns(mach_absolute_time()) }
}

// MARK: - Trama capturada

/// Lo que entrega el tap cada ~100 ms: el nivel y el final (reloj del host)
/// de cada subbloque de 10 ms, y el audio a 24 kHz mono para el servicio.
nonisolated struct TramaCapturadaVoz: Sendable {
    let niveles: [Float]
    let finesNs: [UInt64]
    let pcm: Data
}

/// Formato del audio que se envía por el canal. Haru lee float32 little-endian
/// (`haru_servicio_ejecutor.py`: `np.frombuffer(..., dtype="<f4")`); el
/// dictado usa PCM16 en `input_audio_buffer.append`.
nonisolated enum FormatoEnvioVoz: Sendable, Equatable {
    case float32, pcm16

    static func para(_ modo: AlmacenVozTiempoReal.Modo) -> FormatoEnvioVoz {
        modo == .dictado ? .pcm16 : .float32
    }
}

// MARK: - Frase en reproducción

/// Una frase lista para sonar. `@unchecked Sendable` justificado: `muestras`
/// se escribe una sola vez en `init`, antes de compartir el objeto, y después
/// solo se lee desde el bloque de render; todo lo demás que cruza hilos son
/// atómicos. El buffer se libera en `deinit`, cuando el nodo de render que lo
/// usaba ya se desconectó y soltó su referencia.
nonisolated final class ClipVoz: @unchecked Sendable {
    let muestras: UnsafeMutableBufferPointer<Float>
    let frecuencia: Double
    private let posicion = Atomic<Int>(0)
    private let cortado = Atomic<Bool>(false)
    private let terminado = Atomic<Bool>(false)
    /// Reloj del host del primer ciclo de render en silencio tras el corte.
    private let silencioHost = Atomic<UInt64>(0)

    init(_ audio: AudioRespuestaVoz) {
        muestras = .allocate(capacity: max(1, audio.muestras.count))
        _ = muestras.initialize(from: audio.muestras)
        if audio.muestras.isEmpty { muestras[0] = 0 }
        frecuencia = audio.frecuencia
        if audio.muestras.isEmpty { terminado.store(true, ordering: .releasing) }
    }

    deinit { muestras.deallocate() }

    var cuenta: Int { muestras.count }
    var duracionS: Double { frecuencia > 0 ? Double(cuenta) / frecuencia : 0 }
    var haTerminado: Bool { terminado.load(ordering: .acquiring) }
    var estaCortado: Bool { cortado.load(ordering: .acquiring) }
    var instanteSilencioHost: UInt64? {
        let valor = silencioHost.load(ordering: .acquiring)
        return valor == 0 ? nil : valor
    }

    /// Lo llama el hilo del tap al detectar la voz: sin bloqueos ni
    /// asignaciones, solo un atómico.
    func silenciar() { cortado.store(true, ordering: .releasing) }

    /// Bloque de render: copia muestras o, si se cortó o acabó, entrega ceros.
    /// Devuelve `true` si el ciclo fue silencio.
    func render(frames: Int, destino: UnsafeMutablePointer<Float>, host: UInt64) -> Bool {
        if cortado.load(ordering: .acquiring) {
            destino.update(repeating: 0, count: frames)
            if silencioHost.load(ordering: .relaxed) == 0 {
                silencioHost.store(host == 0 ? 1 : host, ordering: .releasing)
            }
            terminado.store(true, ordering: .releasing)
            return true
        }
        let inicio = posicion.load(ordering: .relaxed)
        let quedan = max(0, cuenta - inicio)
        let copiar = min(frames, quedan)
        if copiar > 0 {
            destino.update(from: muestras.baseAddress! + inicio, count: copiar)
        }
        if copiar < frames {
            (destino + copiar).update(repeating: 0, count: frames - copiar)
        }
        posicion.store(inicio + copiar, ordering: .relaxed)
        if inicio + copiar >= cuenta { terminado.store(true, ordering: .releasing) }
        return copiar == 0
    }
}

/// Periodo del render de salida observado (fotogramas y frecuencia), para el
/// corte teórico. Atómicos: se escriben desde el hilo de render.
nonisolated final class MedidorRenderVoz: Sendable {
    private let fotogramas = Atomic<Int>(0)
    private let frecuenciaBits = Atomic<UInt64>(0)

    func anotar(fotogramas valor: Int, frecuencia: Double) {
        fotogramas.store(valor, ordering: .relaxed)
        frecuenciaBits.store(frecuencia.bitPattern, ordering: .relaxed)
    }

    var periodoS: Double? {
        let f = fotogramas.load(ordering: .relaxed)
        let hz = Double(bitPattern: frecuenciaBits.load(ordering: .relaxed))
        guard f > 0, hz > 0 else { return nil }
        return Double(f) / hz
    }
}

/// Construye el nodo de la frase fuera del actor principal.
nonisolated enum FabricaNodoVoz {
    static func nodo(clip: ClipVoz, formato: AVAudioFormat, medidor: MedidorRenderVoz) -> AVAudioSourceNode {
        let frecuencia = formato.sampleRate
        return AVAudioSourceNode(format: formato) { silencio, marca, fotogramas, lista in
            let buffers = UnsafeMutableAudioBufferListPointer(lista)
            let cuenta = Int(fotogramas)
            medidor.anotar(fotogramas: cuenta, frecuencia: frecuencia)
            let host = marca.pointee.mFlags.contains(.hostTimeValid) ? marca.pointee.mHostTime : mach_absolute_time()
            guard let primero = buffers.first, let datos = primero.mData else { return noErr }
            let destino = datos.assumingMemoryBound(to: Float.self)
            let callado = clip.render(frames: cuenta, destino: destino, host: host)
            // Mono no entrelazado: si el formato pidiera más canales, se copian.
            for indice in 1..<max(1, buffers.count) {
                if let otro = buffers[indice].mData {
                    otro.assumingMemoryBound(to: Float.self).update(from: destino, count: cuenta)
                }
            }
            silencio.pointee = ObjCBool(callado)
            return noErr
        }
    }
}

// MARK: - Fuente de audio (seam del almacén)

/// Seam de la captura: la app usa `MotorAudioVoz`; las pruebas, una fuente
/// que entrega tramas sintéticas por el mismo cierre que usa producción.
protocol FuenteAudioVoz: AnyObject {
    func iniciar() throws
    func parar()
    /// Motor en el que debe sonar la respuesta para que haya referencia de eco.
    var motorSalida: AVAudioEngine? { get }
    var latenciaSalidaS: Double { get }
    func corteTeorico(confirmaciones: Int, medidor: MedidorRenderVoz) -> CorteMaximoTeorico?
}

/// Lecturas de la entrada en marcha (frecuencia real y periodo del tap).
nonisolated struct LecturasEntradaVoz: Sendable, Equatable {
    var frecuencia: Double = 0
    var periodoTapS: Double = 0
    var canales: Int = 0
}

/// Contenedor compartido de las lecturas: el tap escribe y el actor lee.
nonisolated final class RegistroLecturasVoz: Sendable {
    private let estado = Mutex(LecturasEntradaVoz())
    func actualizar(_ cambio: (inout LecturasEntradaVoz) -> Void) { estado.withLock { cambio(&$0) } }
    var valor: LecturasEntradaVoz { estado.withLock { $0 } }
}

/// Motor real: captura con procesado de voz y reproduce en el mismo motor.
final class MotorAudioVoz: FuenteAudioVoz {
    private let motor = AVAudioEngine()
    private let ajustes: AjustesCapturaVoz
    private let formatoEnvio: FormatoEnvioVoz
    private let entrega: @Sendable (TramaCapturadaVoz) -> Void
    private let lecturas = RegistroLecturasVoz()
    private let aplicarVoiceProcessing: (AVAudioInputNode) throws -> Void
    private let instalarTap: (AVAudioInputNode, AVAudioFrameCount, AVAudioFormat?,
                              @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) throws -> Void
    private let iniciarMotor: (AVAudioEngine) throws -> Void
    private let retirarTap: (AVAudioInputNode) -> Void

    init(ajustes: AjustesCapturaVoz, formatoEnvio: FormatoEnvioVoz,
         entrega: @escaping @Sendable (TramaCapturadaVoz) -> Void,
         aplicarVoiceProcessing: @escaping (AVAudioInputNode) throws -> Void = { nodo in
            try nodo.setVoiceProcessingEnabled(true)
         },
         instalarTap: @escaping (AVAudioInputNode, AVAudioFrameCount, AVAudioFormat?,
                                 @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) throws -> Void = { nodo, tamano, formato, bloque in
            // macOS 27: la variante con error sustituye a la obsoleta.
            try nodo.__installTap(onBus: 0, bufferSize: tamano, format: formato, error: (), block: bloque)
         },
         iniciarMotor: @escaping (AVAudioEngine) throws -> Void = { try $0.start() },
         retirarTap: @escaping (AVAudioInputNode) -> Void = { $0.removeTap(onBus: 0) }) {
        self.ajustes = ajustes
        self.formatoEnvio = formatoEnvio
        self.entrega = entrega
        self.aplicarVoiceProcessing = aplicarVoiceProcessing
        self.instalarTap = instalarTap
        self.iniciarMotor = iniciarMotor
        self.retirarTap = retirarTap
    }

    var motorSalida: AVAudioEngine? { motor }
    var latenciaSalidaS: Double { motor.outputNode.presentationLatency }
    var lecturasEntrada: LecturasEntradaVoz { lecturas.valor }

    /// Activa el procesado de voz con el motor parado (lo exige
    /// `AVAudioIONode.h`). Separado para probar la llamada sin micrófono.
    func activarVoiceProcessing() throws {
        guard ajustes.voiceProcessing else { return }
        try aplicarVoiceProcessing(motor.inputNode)
    }

    func iniciar() throws {
        let entrada = motor.inputNode
        do {
            try activarVoiceProcessing()
            // El formato cambia al activar el procesado de voz: se vuelve a
            // leer ahora, nunca se fija a 24 kHz.
            let formato = entrada.outputFormat(forBus: 0)
            guard formato.sampleRate > 0, formato.channelCount > 0 else {
                throw ErrorVozTiempoReal.formatoEntrada
            }
            lecturas.actualizar {
                $0.frecuencia = formato.sampleRate
                $0.canales = Int(formato.channelCount)
            }
            // El mezclador principal se crea y se conecta a la salida antes de
            // arrancar, para que las frases puedan engancharse en marcha.
            _ = motor.mainMixerNode
            let tamano = AVAudioFrameCount(ajustes.fotogramasTap(frecuencia: formato.sampleRate))
            let bloque = try Self.bloqueTap(ajustes: ajustes, formatoEnvio: formatoEnvio,
                                            entrega: entrega, lecturas: lecturas)
            try instalarTap(entrada, tamano, formato, bloque)
            motor.prepare()
            try iniciarMotor(motor)
        } catch {
            // Si `start()` falla, el tap quedaría instalado y seguiría
            // entregando tramas de un motor parado. Se retira antes de salir.
            retirarTap(entrada)
            if motor.isRunning { motor.stop() }
            throw error
        }
    }

    func parar() {
        retirarTap(motor.inputNode)
        if motor.isRunning { motor.stop() }
    }

    func corteTeorico(confirmaciones: Int, medidor: MedidorRenderVoz) -> CorteMaximoTeorico? {
        let lectura = lecturasEntrada
        guard lectura.periodoTapS > 0 else { return nil }
        return CorteMaximoTeorico(
            latenciaEntradaS: motor.inputNode.presentationLatency,
            periodoTapS: lectura.periodoTapS,
            subbloqueS: ajustes.subbloqueS,
            confirmaciones: confirmaciones,
            periodoRenderS: medidor.periodoS ?? motor.outputNode.presentationLatency,
            latenciaSalidaS: motor.outputNode.presentationLatency)
    }

    /// El bloque del tap. Corre en el hilo de audio del tap (no el de render):
    /// mide los subbloques del canal 0 a su frecuencia real y remuestrea a
    /// 24 kHz mono solo para el canal.
    nonisolated static func bloqueTap(
        ajustes: AjustesCapturaVoz, formatoEnvio: FormatoEnvioVoz,
        entrega: @escaping @Sendable (TramaCapturadaVoz) -> Void,
        lecturas: RegistroLecturasVoz
    ) throws -> (AVAudioPCMBuffer, AVAudioTime) -> Void {
        let conversor = RemuestreadorVoz()
        return { buffer, cuando in
            guard let canales = buffer.floatChannelData, buffer.frameLength > 0 else { return }
            let frecuencia = buffer.format.sampleRate
            let cuenta = Int(buffer.frameLength)
            lecturas.actualizar { $0.periodoTapS = Double(cuenta) / frecuencia }
            let canal0 = UnsafeBufferPointer(start: canales[0], count: cuenta)
            let tamano = ajustes.fotogramasSubbloque(frecuencia: frecuencia)
            let niveles = SubbloquesVoz.niveles(canal0, tamano: tamano)
            let inicioNs = cuando.isHostTimeValid ? RelojHost.ns(cuando.hostTime)
                                                  : RelojHost.ahoraNs() &- UInt64(Double(cuenta) / frecuencia * 1e9)
            let finesNs = niveles.indices.map { indice -> UInt64 in
                let fin = min(cuenta, (indice + 1) * tamano)
                return inicioNs &+ UInt64(Double(fin) / frecuencia * 1e9)
            }
            let remuestreado = conversor.a24k(canal0, frecuencia: frecuencia)
            entrega(TramaCapturadaVoz(niveles: niveles, finesNs: finesNs,
                                      pcm: Self.empaquetar(remuestreado, formato: formatoEnvio)))
        }
    }

    nonisolated static func empaquetar(_ muestras: [Float], formato: FormatoEnvioVoz) -> Data {
        switch formato {
        case .float32:
            var datos = Data(count: muestras.count * 4)
            datos.withUnsafeMutableBytes { destino in
                for (i, valor) in muestras.enumerated() {
                    destino.storeBytes(of: max(-1, min(1, valor)).bitPattern.littleEndian,
                                       toByteOffset: i * 4, as: UInt32.self)
                }
            }
            return datos
        case .pcm16:
            var datos = Data(count: muestras.count * 2)
            datos.withUnsafeMutableBytes { destino in
                for (i, valor) in muestras.enumerated() {
                    let entero = Int16((max(-1, min(1, valor)) * 32767).rounded())
                    destino.storeBytes(of: UInt16(bitPattern: entero).littleEndian,
                                       toByteOffset: i * 2, as: UInt16.self)
                }
            }
            return datos
        }
    }
}

/// Remuestreo a 24 kHz mono con `AVAudioConverter`. Solo lo usa el hilo del
/// tap (un único hilo), así que su estado no se comparte.
nonisolated final class RemuestreadorVoz {
    static let frecuenciaServicio: Double = 24_000
    private var conversor: AVAudioConverter?
    private var frecuenciaOrigen: Double = 0
    private let destino = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000,
                                        channels: 1, interleaved: false)

    func a24k(_ muestras: UnsafeBufferPointer<Float>, frecuencia: Double) -> [Float] {
        guard !muestras.isEmpty else { return [] }
        if frecuencia == Self.frecuenciaServicio { return Array(muestras) }
        guard let destino,
              let origen = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: frecuencia,
                                         channels: 1, interleaved: false) else { return [] }
        if conversor == nil || frecuenciaOrigen != frecuencia {
            conversor = AVAudioConverter(from: origen, to: destino)
            frecuenciaOrigen = frecuencia
        }
        guard let conversor,
              let entrada = AVAudioPCMBuffer(pcmFormat: origen, frameCapacity: AVAudioFrameCount(muestras.count)),
              let salida = AVAudioPCMBuffer(pcmFormat: destino, frameCapacity: AVAudioFrameCount(
                  (Double(muestras.count) * Self.frecuenciaServicio / frecuencia).rounded(.up) + 64)),
              let datosEntrada = entrada.floatChannelData else { return [] }
        datosEntrada[0].update(from: muestras.baseAddress!, count: muestras.count)
        entrada.frameLength = AVAudioFrameCount(muestras.count)
        var entregado = false
        var error: NSError?
        let estado = conversor.convert(to: salida, error: &error) { _, estadoEntrada in
            if entregado {
                estadoEntrada.pointee = .noDataNow
                return nil
            }
            entregado = true
            estadoEntrada.pointee = .haveData
            return entrada
        }
        guard estado != .error, let datosSalida = salida.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: datosSalida[0], count: Int(salida.frameLength)))
    }
}
