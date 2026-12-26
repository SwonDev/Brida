//
//  DoblesManosLibresVoz.swift · dobles compartidos de voz manos libres
//
//  Ningún doble abre micrófono, red ni el backend vivo. La fuente de audio
//  entrega tramas por el MISMO cierre que instala el tap en producción, y el
//  motor de salida es un `AVAudioEngine` real en render manual: el corte se
//  comprueba en las muestras que produce el bloque de render.
//

import AVFoundation
import Foundation
import Synchronization
@testable import GestorModelosCore
@testable import GestorModelos
import Testing

actor CanalVozManosLibresFalso: CanalRealtimeVoz, Sendable {
    private(set) var audios: [Data] = []
    func conectar(url: URL, token: String, cabecera: String) async {}
    func enviar(texto: String) async {}
    func enviar(audio: Data) async { audios.append(audio) }
    func siguienteEvento() async -> EventoRealtimeVoz? { nil }
    func cerrar() async {}
}

/// Tono sintético de `duracionS` a 24 kHz. No representa a Kokoro.
nonisolated func tonoSintetico(duracionS: Double = 1, amplitud: Float = 0.4) -> AudioRespuestaVoz {
    let frecuencia = 24_000.0
    let muestras = (0..<Int(frecuencia * duracionS)).map { i in
        amplitud * Float(sin(2 * Double.pi * 440 * Double(i) / frecuencia))
    }
    return AudioRespuestaVoz(muestras: muestras, frecuencia: frecuencia)
}

/// Sintetizador determinista declarado como tal: devuelve un tono en memoria
/// tras un retardo fijo.
nonisolated final class SintetizadorTonoFalso: SintetizadorRespuestaVoz, Sendable {
    private struct Estado: Sendable {
        var textos: [String] = []
        var inicios: [UInt64] = []
        var cancelaciones = 0
        var purgas = 0
    }

    let modelo = "Tono sintético"
    private let estado = Mutex(Estado())
    private let retardoMs: Int
    private let duracionS: Double

    init(retardoMs: Int = 0, duracionS: Double = 1) {
        self.retardoMs = retardoMs
        self.duracionS = duracionS
    }

    func sintetizar(texto: String) async throws -> AudioRespuestaVoz {
        estado.withLock {
            $0.textos.append(texto)
            $0.inicios.append(RelojHost.ahoraNs())
        }
        if retardoMs > 0 { try await Task.sleep(for: .milliseconds(retardoMs)) }
        return tonoSintetico(duracionS: duracionS)
    }

    func cancelar() async { estado.withLock { $0.cancelaciones += 1 } }
    func purgar() async { estado.withLock { $0.purgas += 1 } }

    var textos: [String] { estado.withLock { $0.textos } }
    var inicios: [UInt64] { estado.withLock { $0.inicios } }
    var cancelaciones: Int { estado.withLock { $0.cancelaciones } }
}

nonisolated final class CajaInstanteVoz: Sendable {
    private let estado = Mutex<UInt64?>(nil)
    func anotar(_ valor: UInt64) { estado.withLock { $0 = valor } }
    var valor: UInt64? { estado.withLock { $0 } }
}

/// Reproductor falso que, como el real, registra su parada en el
/// controlador mientras suena.
final class ReproductorRegistradoFalso: ReproductorRespuestaVoz {
    private(set) var hablando = false
    private(set) var reproducidos: [AudioRespuestaVoz] = []
    private(set) var detenciones = 0
    private(set) var silenciadoPorTap = false
    private var alTerminar: (@MainActor () -> Void)?
    private let control: ControladorBargeIn
    private let silencioNs = CajaInstanteVoz()

    init(control: ControladorBargeIn) { self.control = control }

    func reproducir(audio: AudioRespuestaVoz, alTerminar: @escaping @MainActor () -> Void) async {
        reproducidos.append(audio)
        self.alTerminar = alTerminar
        hablando = true
        let silencio = silencioNs
        control.registrarParada { silencio.anotar(RelojHost.ahoraNs()) }
    }

    func finalizar() {
        guard hablando else { return }
        hablando = false
        control.retirarParada()
        let cierre = alTerminar
        alTerminar = nil
        cierre?()
    }

    func detener() {
        control.retirarParada()
        hablando = false
        alTerminar = nil
        detenciones += 1
    }

    func instanteSilencioNs() async -> UInt64? { silencioNs.valor }
}

/// Fuente de audio de prueba: guarda el cierre de entrega que el almacén le
/// da (el mismo que usaría el tap) y expone un motor de salida en render
/// manual para el reproductor real.
final class FuenteAudioFalsa: FuenteAudioVoz {
    private(set) var entrega: (@Sendable (TramaCapturadaVoz) -> Void)?
    private(set) var ajustes: AjustesCapturaVoz?
    private(set) var formato: FormatoEnvioVoz?
    private(set) var iniciada = false
    private(set) var paradas = 0
    /// Lo primero que entrega al abrirse, como el micrófono de verdad.
    var alIniciar: [Float]?
    var falla = false
    let motor: AVAudioEngine?

    init(motor: AVAudioEngine? = nil) { self.motor = motor }

    func preparar(ajustes: AjustesCapturaVoz, formato: FormatoEnvioVoz,
                  entrega: @escaping @Sendable (TramaCapturadaVoz) -> Void) {
        self.ajustes = ajustes
        self.formato = formato
        self.entrega = entrega
    }

    func iniciar() throws {
        if falla { throw ErrorVozTiempoReal.formatoEntrada }
        iniciada = true
        if let alIniciar { emitir(niveles: alIniciar) }
    }
    func parar() { paradas += 1; iniciada = false }
    var motorSalida: AVAudioEngine? { motor }
    var latenciaSalidaS: Double { 0 }
    func corteTeorico(confirmaciones: Int, medidor: MedidorRenderVoz) -> CorteMaximoTeorico? {
        CorteMaximoTeorico(latenciaEntradaS: 0, periodoTapS: 0.1, subbloqueS: 0.01,
                           confirmaciones: confirmaciones, periodoRenderS: medidor.periodoS ?? 0.0107,
                           latenciaSalidaS: 0)
    }

    /// Entrega una trama de subbloques de 10 ms con estos niveles; el último
    /// termina ahora.
    func emitir(niveles: [Float], finNs: UInt64 = RelojHost.ahoraNs()) {
        let paso: UInt64 = 10_000_000
        let fines = niveles.indices.map { finNs &- UInt64(niveles.count - 1 - $0) * paso }
        entrega?(TramaCapturadaVoz(niveles: niveles, finesNs: fines, pcm: Data(count: 4 * 240 * niveles.count)))
    }
}

/// Motor de salida real en render manual (sin dispositivo, sin micrófono).
func motorRenderManual() throws -> (AVAudioEngine, AVAudioFormat) {
    let motor = AVAudioEngine()
    let formato = try #require(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
    try motor.enableManualRenderingMode(.offline, format: formato, maximumFrameCount: 4096)
    _ = motor.mainMixerNode
    try motor.start()
    return (motor, formato)
}

/// Renderiza `fotogramas` y devuelve el pico absoluto del bloque.
func renderizarPico(_ motor: AVAudioEngine, _ formato: AVAudioFormat, fotogramas: AVAudioFrameCount = 512) throws -> Float {
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: motor.manualRenderingFormat, frameCapacity: fotogramas))
    let estado = try motor.renderOffline(fotogramas, to: buffer)
    #expect(estado == .success)
    guard let datos = buffer.floatChannelData else { return 0 }
    var pico: Float = 0
    for i in 0..<Int(buffer.frameLength) { pico = max(pico, abs(datos[0][i])) }
    return pico
}

@MainActor
func esperarCondicion(_ condicion: @MainActor () -> Bool, _ mensaje: String = "condición no alcanzada",
                      intentos: Int = 300) async {
    for _ in 0..<intentos {
        if condicion() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record(Comment(rawValue: mensaje))
}

/// Almacén de manos libres con la fuente falsa ya «capturando».
@MainActor
func almacenManosLibres(sintetizador: any SintetizadorRespuestaVoz,
                        reproductor: (any ReproductorRespuestaVoz)? = nil,
                        motor: AVAudioEngine? = nil) throws -> (AlmacenVozTiempoReal, FuenteAudioFalsa) {
    let fuente = FuenteAudioFalsa(motor: motor)
    let almacen = AlmacenVozTiempoReal(
        cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
        canal: CanalVozManosLibresFalso(),
        fabricaFuente: { ajustes, formato, entrega in
            fuente.preparar(ajustes: ajustes, formato: formato, entrega: entrega)
            return fuente
        })
    almacen.modo = .manosLibres
    almacen.sintetizador = sintetizador
    if let reproductor { almacen.reproductorRespuesta = reproductor }
    almacen.servicio = try Fixture.decodificar(EstadoServicioVoz.self, "haru_servicio_activo_sintetico")
    almacen.controlBargeIn.configurar(activo: true)
    try almacen.iniciarCaptura()
    almacen.grabando = true
    almacen.fase = .escuchando
    return (almacen, fuente)
}
