//
//  RespuestaHabladaVoz.swift · TTS local y reproductor interrumpible
//
//  Opción A: la respuesta se sintetiza con el servicio TTS caliente de `voz-servicio
//  iniciar-tts` (la voz elegida, en loopback y con su token). El audio vuelve en la
//  respuesta HTTP y se decodifica en memoria: no hay trabajo efímero, ni WAV en
//  disco, ni descarte que firmar. El camino firmado de Estudio › Voz no cambia. El
//  texto nunca se registra.
//
//  El reproductor suena en el mismo `AVAudioEngine` que captura (referencia
//  de eco del procesado de voz) y se corta con un atómico desde el hilo del
//  tap; ver `MotorAudioVoz.swift`.
//

import AVFoundation
import Foundation
import GestorModelosCore
import Synchronization

// MARK: - Sintetizador TTS caliente

/// Transporte HTTP del TTS. La app usa una `URLSession` efímera (sin caché,
/// cookies ni credenciales guardadas); la prueba, un doble.
nonisolated protocol TransporteTTSVoz: Sendable {
    func pedir(_ peticion: URLRequest) async throws -> (Data, HTTPURLResponse)
    func cancelarTodo() async
}

nonisolated final class TransporteURLSessionTTS: TransporteTTSVoz {
    private let sesion: URLSession

    init() {
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.urlCache = nil
        configuracion.httpCookieStorage = nil
        configuracion.urlCredentialStorage = nil
        configuracion.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuracion.connectionProxyDictionary = [:]   // loopback directo, nunca por un proxy
        configuracion.timeoutIntervalForRequest = 30
        sesion = URLSession(configuration: configuracion)
    }

    func pedir(_ peticion: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (datos, respuesta) = try await sesion.data(for: peticion)
        guard let http = respuesta as? HTTPURLResponse else { throw ErrorRespuestaHablada.sinSalida }
        return (datos, http)
    }

    /// El barge-in corta la petición en curso: el servicio ve la desconexión
    /// y cancela la inferencia (`request.is_disconnected` en mlx-audio).
    func cancelarTodo() async {
        for tarea in await sesion.allTasks { tarea.cancel() }
    }
}

/// Texto a voz con el servicio caliente de `voz-servicio`: una
/// petición HTTP a loopback por frase, el audio vuelve en la respuesta y se
/// decodifica en memoria. Sin trabajo efímero, sin WAV en disco y, por tanto,
/// sin descarte ni firma. El token va solo en la cabecera y nunca se registra.
nonisolated final class SintetizadorTTSServicio: SintetizadorRespuestaVoz {
    let modelo: String
    private let base: URL
    private let cabecera: String
    private let token: String
    private let alias: String
    private let voz: String?
    private let idioma: String?
    private let transporte: any TransporteTTSVoz

    /// `nil` si el servicio no ofrece un TTS servible a loopback.
    init?(servicio: EstadoServicioVoz, transporte: any TransporteTTSVoz = TransporteURLSessionTTS()) {
        guard servicio.ttsDisponible, let base = servicio.urlHttpSegura, let token = servicio.token,
              let cabecera = servicio.cabeceraTokenSegura, let alias = servicio.modeloTts else { return nil }
        self.base = base
        self.token = token
        self.cabecera = cabecera
        self.alias = alias
        self.voz = servicio.tts?.voz ?? servicio.vocesTts.first
        self.idioma = servicio.tts?.idioma
        self.modelo = servicio.tts?.nombre ?? alias
        self.transporte = transporte
    }

    func sintetizar(texto: String) async throws -> AudioRespuestaVoz {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { throw ErrorRespuestaHablada.textoVacio }
        var peticion = URLRequest(url: base.appendingPathComponent("v1/audio/speech"))
        peticion.httpMethod = "POST"
        peticion.setValue("application/json", forHTTPHeaderField: "Content-Type")
        peticion.setValue(token, forHTTPHeaderField: cabecera)
        var cuerpo: [String: Any] = ["model": alias, "input": String(limpio.prefix(PlanVoz.maxTexto)),
                                     "speed": 1.0, "response_format": "wav", "stream": false]
        cuerpo["voice"] = voz
        cuerpo["lang_code"] = idioma
        peticion.httpBody = try JSONSerialization.data(withJSONObject: cuerpo)
        let (datos, respuesta) = try await transporte.pedir(peticion)
        try Task.checkCancellation()
        guard respuesta.statusCode == 200 else {
            throw ErrorBackend.fallo(codigo: "tts", mensaje: TextosZona02d.t("voz.tiempo-real.el-servicio-de-voz-respondio", "\(respuesta.statusCode)"))
        }
        return try DecodificadorWAVVoz.audio(datos)
    }

    func cancelar() async { await transporte.cancelarTodo() }
}

// MARK: - Reproductor

/// Reproductor de la respuesta hablada sobre el motor compartido con la
/// captura. `detener()` es síncrono; el barge-in ni siquiera pasa por aquí:
/// el hilo del tap cambia el atómico del `ClipVoz` registrado.
final class ReproductorRespuestaBrida: ReproductorRespuestaVoz {
    private var motor: AVAudioEngine?
    private var latenciaSalidaNs: UInt64 = 0
    private var clip: ClipVoz?
    private var nodo: AVAudioSourceNode?
    private var ultimoCortado: ClipVoz?
    private var vigilancia: Task<Void, Never>?
    private var alTerminar: (@MainActor () -> Void)?
    private var controlBargeIn: ControladorBargeIn?
    let medidor = MedidorRenderVoz()
    private(set) var hablando = false

    /// El almacén entrega el control de corte para que el hilo del tap pueda
    /// silenciar sin pasar por el actor principal.
    func observar(control: ControladorBargeIn) { controlBargeIn = control }

    /// La respuesta suena en el motor que captura: así el procesado de voz
    /// tiene la referencia de eco.
    func conectar(motor: AVAudioEngine, latenciaSalidaS: Double) {
        self.motor = motor
        latenciaSalidaNs = UInt64(max(0, latenciaSalidaS) * 1e9)
    }

    func desconectar() {
        detener()
        motor = nil
    }

    func reproducir(audio: AudioRespuestaVoz, alTerminar: @escaping @MainActor () -> Void) async {
        detener()
        guard let motor, audio.frecuencia > 0, !audio.muestras.isEmpty,
              let formato = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: audio.frecuencia,
                                          channels: 1, interleaved: false) else {
            alTerminar()
            return
        }
        let clip = ClipVoz(audio)
        let nodo = FabricaNodoVoz.nodo(clip: clip, formato: formato, medidor: medidor)
        // Conexión dinámica aguas arriba del mezclador: la admite el motor en
        // marcha (`AVAudioEngine.h`).
        motor.attach(nodo)
        do {
            try motor.connectNode(nodo, to: motor.mainMixerNode, format: formato)
        } catch {
            motor.detach(nodo)
            alTerminar()
            return
        }
        self.clip = clip
        self.nodo = nodo
        self.alTerminar = alTerminar
        hablando = true
        controlBargeIn?.registrarParada { clip.silenciar() }
        vigilancia = Task { [weak self] in
            // Sin sondeo del backend: se espera la duración de la frase y se
            // confirma el final con lo que ya consumió el render.
            try? await Task.sleep(for: .seconds(clip.duracionS))
            var pasos = 0
            while !clip.haTerminado, !Task.isCancelled, pasos < 200 {
                try? await Task.sleep(for: .milliseconds(10))
                pasos += 1
            }
            guard !Task.isCancelled else { return }
            self?.terminar(clip)
        }
    }

    func detener() {
        controlBargeIn?.retirarParada()
        vigilancia?.cancel()
        vigilancia = nil
        if let clip {
            clip.silenciar()
            ultimoCortado = clip
        }
        soltarNodo()
        alTerminar = nil
    }

    /// Instante en que la salida quedó en silencio tras el último corte, más
    /// la latencia de presentación del dispositivo. Espera como mucho 100 ms
    /// a que pase un ciclo de render.
    func instanteSilencioNs() async -> UInt64? {
        guard let objetivo = clip ?? ultimoCortado else { return nil }
        for _ in 0..<50 {
            if let host = objetivo.instanteSilencioHost {
                return RelojHost.ns(host) &+ latenciaSalidaNs
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return nil
    }

    private func terminar(_ terminado: ClipVoz) {
        guard clip === terminado else { return }
        controlBargeIn?.retirarParada()
        vigilancia = nil
        soltarNodo()
        let cierre = alTerminar
        alTerminar = nil
        cierre?()
    }

    private func soltarNodo() {
        if let nodo, let motor, nodo.engine === motor {
            motor.detach(nodo)
        }
        nodo = nil
        clip = nil
        hablando = false
    }
}
