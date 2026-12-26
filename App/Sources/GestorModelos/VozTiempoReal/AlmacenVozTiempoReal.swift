//
//  AlmacenVozTiempoReal.swift — dictado y conversación en vivo
//
//  El permiso del micrófono se pide SOLO al pulsar Iniciar. El token del
//  servicio vive en memoria mientras dura la conexión y se descarta al parar.
//  Al salir de la pestaña se paran el canal y el servicio: nunca se queda
//  escuchando en segundo plano. Nivel de entrada/salida y fase son el punto de
//  enganche para el Voice Pixel.
//

import AVFoundation
import AppKit
import Foundation
import GestorModelosCore
import Observation
import Synchronization

/// Punto de enganche para el Voice Pixel. La voz solo publica los valores; no
/// dibuja ni decide cómo se muestran.
public protocol IndicadorVozTiempoReal: AnyObject, Sendable {
    func actualizar(nivelEntrada: Float, nivelSalida: Float, fase: String)
}

@Observable
@MainActor
final class AlmacenVozTiempoReal {
    static let compartido = AlmacenVozTiempoReal()

    enum Modo: String, Sendable { case dictado, conversacion, manosLibres }
    enum Fase: String, Sendable {
        case parado, iniciando, escuchando, procesando, hablando, aplazado, error

        /// Hay una conversación abierta, también mientras nadie habla.
        var conversando: Bool { ![.parado, .aplazado, .error].contains(self) }

        var texto: String {
            switch self {
            case .parado: TextosZona02d.t("voz.tiempo-real.parado")
            case .iniciando: TextosZona02d.t("voz.tiempo-real.preparando-el-servicio-local")
            case .escuchando: TextosZona02d.t("voz.tiempo-real.escuchando")
            case .procesando: TextosZona02d.t("voz.tiempo-real.procesando")
            case .hablando: TextosZona02d.t("voz.tiempo-real.hablando")
            case .aplazado: TextosZona02d.t("voz.tiempo-real.aplazado-por-memoria")
            case .error: TextosZona02d.t("comun.error")
            }
        }
    }

    struct Turno: Identifiable, Equatable, Sendable {
        let id = UUID()
        let origen: String
        let texto: String
    }

    let cliente: BackendCliente
    var canal: any CanalRealtimeVoz
    weak var enganche: (any IndicadorVozTiempoReal)?

    /// Crea la fuente de audio al iniciar. La app usa `MotorAudioVoz`; las
    /// pruebas inyectan una fuente que entrega tramas por el mismo cierre.
    typealias FabricaFuenteAudio = (AjustesCapturaVoz, FormatoEnvioVoz,
                                    @escaping @Sendable (TramaCapturadaVoz) -> Void) throws -> any FuenteAudioVoz

    private let fabricaFuente: FabricaFuenteAudio

    init(cliente: BackendCliente = BackendCliente(),
         canal: any CanalRealtimeVoz = ClienteWebSocketRealtimeVoz(),
         fabricaFuente: @escaping FabricaFuenteAudio = { ajustes, formato, entrega in
            MotorAudioVoz(ajustes: ajustes, formatoEnvio: formato, entrega: entrega)
         },
         salidaConversacion: any SalidaVoz = SalidaContinuaVoz(), pausaPreparacion: Duration = .seconds(2)) {
        self.cliente = cliente
        self.canal = canal
        self.fabricaFuente = fabricaFuente
        self.salidaConversacion = salidaConversacion
        self.pausaPreparacion = pausaPreparacion
        self.reproductor = ReproductorSalidaVoz()
        let respuesta = ReproductorRespuestaBrida()
        respuesta.observar(control: controlBargeIn)
        self.reproductorRespuesta = respuesta
    }

    var modo: Modo = .dictado
    var fase: Fase = .parado
    var servicio: EstadoServicioVoz?
    var nivelEntrada: Float = 0
    var nivelSalida: Float = 0
    var textoParcial = ""
    var turnos: [Turno] = []
    var aviso: String?
    var consentimiento: ConsentimientoVoz?
    var sistema = ""
    var referencia: ArchivoAudioVozState?
    /// Con quién se habla en «Conversación». Manos libres sigue con Haru: su respuesta la dice la voz elegida.
    var conversador: ConversadorVoz = ConversadorVoz.disponibles().first ?? .haru
    var vozSherry: VozSherry = .mateo
    /// SherryOmni crea sus archivos la primera vez, de 0 a 1. Se puede dejar: sigue solo en segundo plano.
    private(set) var preparando: Double?
    /// Cambia al dejarlo: lo que llegue de una espera anterior ya no arranca nada.
    private var espera = 0
    /// Lo que se dice en la grabación de referencia; solo lo necesita Fish.
    var textoReferencia = ""
    private var interlocutor: ConversadorVoz { modo == .conversacion ? conversador : .haru }
    var grabando = false
    var transcripcion: String { turnos.map(\.texto).joined(separator: "\n") }

    // MARK: Manos libres

    /// La respuesta de Haru se dice con el TTS local en vez de reproducir el
    /// audio en vivo del full-duplex. Así la voz elegida en Estudio › Voz se
    /// aplica también al Asistente y no se oyen dos respuestas a la vez.
    var hablarRespuestas = true
    /// Interrupción por voz: dos subbloques seguidos por encima del umbral
    /// (adaptativo mientras suena) cortan la respuesta. Escape hace lo mismo.
    var bargeInActivo = true {
        didSet { controlBargeIn.configurar(activo: bargeInActivo && modo == .manosLibres) }
    }
    /// Desactivada por defecto: el micrófono no reacciona a cualquier frase.
    var palabraActivacion = PalabraActivacionVoz()
    /// El detector vive fuera del actor: el tap decide el corte en su hilo.
    let controlBargeIn = ControladorBargeIn()
    /// Cierre del turno de la persona, marcado desde el hilo del tap.
    let marcadorTurno = MarcadorTurnoVoz()
    /// Se crea al iniciar manos libres con el servicio TTS caliente; las
    /// pruebas lo inyectan.
    var sintetizador: (any SintetizadorRespuestaVoz)?
    /// Estado del servicio TTS caliente (`voz-servicio iniciar-tts`). Su
    /// token vive solo aquí, en memoria, y se descarta al parar.
    private(set) var servicioTTS: EstadoServicioVoz?
    var reproductorRespuesta: (any ReproductorRespuestaVoz)? {
        didSet {
            if let real = reproductorRespuesta as? ReproductorRespuestaBrida {
                real.observar(control: controlBargeIn)
            }
        }
    }

    /// Una medida por respuesta: primer audio desde el cierre del turno y
    /// corte desde la voz detectada hasta el silencio en la salida.
    private(set) var metricas = MetricasRespuestaHablada()
    var latenciasRespuestaHabladaMs: [Double] { metricas.primerAudioMs }
    var ultimaInterrupcionMs: Double? { metricas.corteMs.last }
    var metricaRespuesta: String { metricas.texto }
    /// La última respuesta la cortó la persona. Se muestra arriba, junto a
    /// la fase, hasta que empieza la siguiente respuesta.
    var respuestaInterrumpida = false
    /// Respuestas que llegaron mientras otra sonaba.
    private(set) var cola = ColaRespuestasVoz()

    var indicadorAccesible: IndicadorAccesibleVoz {
        IndicadorAccesibleVoz(fase: fase.rawValue, nivelEntrada: nivelEntrada,
                              nivelSalida: nivelSalida, bargeIn: bargeInActivo,
                              palabraActivacion: palabraActivacion.activa,
                              interrumpida: respuestaInterrumpida && fase == .escuchando)
    }

    /// Latencias reales de la conversación, del fin del turno de la persona a
    /// la primera respuesta de Haru. Sin muestras no hay cifra.
    var latenciasConversacionMs: [Double] = []
    var metricaConversacion: String { MetricasConversacionVoz.texto(latenciasMs: latenciasConversacionMs) }

    /// Silencio que cierra un turno del dictado: más corto partiría las frases
    /// en cada respiración.
    nonisolated static let silencioCierreNs: UInt64 = 1_200_000_000
    /// Lo que se espera el texto final al detener el dictado.
    nonisolated static let esperaTextoFinal: Duration = .seconds(5)
    /// Hay audio enviado que el servicio aún no ha dado por cerrado.
    private var turnoAbierto = false

    /// Marca del fin del turno de la persona, para medir la respuesta de Haru
    /// en Conversación.
    var inicioRespuesta: Date?
    /// Productora: sintetiza las frases en orden y las entrega al reproductor.
    private var tareaProductora: Task<Void, Never>?
    /// Consumidora: reproduce cada frase y espera a que termine.
    private var tareaRespuesta: Task<Void, Never>?
    private var finReproduccion: CheckedContinuation<Void, Never>?

    private var fuente: (any FuenteAudioVoz)?
    private var lector: Task<Void, Never>?
    private var salida: [Data] = []
    private var reproductor: ReproductorSalidaVoz?
    /// La voz de la conversación en vivo, seguida y por el mismo motor que el micrófono, que así no se oye a sí misma.
    private let salidaConversacion: any SalidaVoz
    private let pausaPreparacion: Duration
    private var token: String?

    /// Peor caso del corte con la cadena en marcha (ver `CorteMaximoTeorico`).
    var corteTeorico: CorteMaximoTeorico? {
        let medidor = (reproductorRespuesta as? ReproductorRespuestaBrida)?.medidor ?? MedidorRenderVoz()
        return fuente?.corteTeorico(confirmaciones: controlBargeIn.confirmaciones, medidor: medidor)
    }

    // MARK: - Ciclo de vida

    /// Solo se llama desde el botón Iniciar. Antes de pedir permiso no se
    /// crea ningún capturador ni se arranca ningún servicio.
    func iniciar() async {
        guard fase == .parado || fase == .error else { return }
        aviso = nil
        fase = .iniciando
        // Cada sesión mide sus propias latencias: no se arrastran de la anterior.
        latenciasConversacionMs.removeAll()
        metricas.reiniciar()
        respuestaInterrumpida = false
        _ = cola.vaciar()
        controlBargeIn.reiniciarSesion()
        marcadorTurno.reiniciar()
        inicioRespuesta = nil
        turnoAbierto = false
        // Los descartes que fallaron en otra sesión se reintentan ahora.
        let pendientes = sintetizador
        Task { await pendientes?.purgar() }
        if modo != .dictado, interlocutor.usaGrabacion {
            guard referencia != nil, consentimiento != nil else {
                fase = .error
                aviso = TextosZona02d.t("voz.tiempo-real.la-conversacion-necesita-una-voz-de")
                return
            }
            guard interlocutor == .haru || !textoReferencia.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                fase = .error
                aviso = TextosZona02d.t("voz.tiempo-real.fish-necesita-el-texto")
                return
            }
        }
        guard MicrofonoDelMac.hay else {
            fase = .error
            aviso = MicrofonoDelMac.aviso
            return
        }
        let concedido = await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { concedido in
                continuation.resume(returning: concedido)
            }
        }
        guard concedido else {
            fase = .error
            aviso = TextosZona02d.t("voz.tiempo-real.microfono-denegado-activalo-en-ajustes-del")
            return
        }
        do {
            let estado: EstadoServicioVoz
            if modo == .dictado {
                estado = try await cliente.vozServicioIniciar()
            } else if interlocutor == .sherry {
                estado = try await iniciarSherry()
            } else {
                // Conversación y manos libres comparten el servicio full-duplex.
                guard let referencia, let consentimiento else { throw ErrorVozTiempoReal.entrada }
                estado = try await cliente.haruServicioIniciar(
                    EntradaHaruServicio(referencia: referencia.ruta,
                                        consentimiento: consentimiento.rawValue,
                                        sistema: sistema.isEmpty ? nil : sistema,
                                        conversador: interlocutor, textoReferencia: textoReferencia)
                )
            }
            try aplicar(estado)
            // Se ha salido de la pantalla mientras arrancaba: el micrófono no se abre sin nadie delante.
            guard fase == .iniciando else { throw CancellationError() }
            guard let url = servicio?.urlSegura,
                  let cabecera = servicio?.cabeceraTokenSegura,
                  let token else { throw ErrorVozTiempoReal.sinServicio }
            if modo == .manosLibres, hablarRespuestas, sintetizador == nil || sintetizador is SintetizadorTTSServicio {
                await prepararTTS()
            }
            try await canal.conectar(url: url, token: token, cabecera: cabecera)
            guard fase == .iniciando else { throw CancellationError() }
            if modo == .dictado {
                try await canal.enviar(texto: ProtocoloRealtimeVoz.eventoInicioDictado)
            }
            try iniciarCaptura()
            grabando = true
            controlBargeIn.configurar(activo: modo == .manosLibres && bargeInActivo)
            fase = .escuchando
            escuchar()
        } catch is CancellationError {
            await parar()               // se ha pulsado «Detener» mientras se preparaba
        } catch {
            fase = .error
            aviso = Self.texto(error)
            await parar(avanzarFase: false)
        }
    }

    /// Mientras se crean sus archivos se vuelve a pedir, y se ve cuánto falta. Dejarlo no los pierde.
    func iniciarSherry() async throws -> EstadoServicioVoz {
        let mia = espera
        defer { if mia == espera { preparando = nil } }
        while true {
            let estado = try await cliente.conversacionSherryIniciar(EntradaConversacionSherry(voz: vozSherry, sistema: sistema))
            guard mia == espera else {
                if estado.activo { _ = try? await cliente.haruServicioParar() }
                throw CancellationError()
            }
            guard let parte = estado.preparando else { return estado }
            preparando = parte
            try await Task.sleep(for: pausaPreparacion)
            guard mia == espera else { throw CancellationError() }
        }
    }

    /// Deja de esperar a que SherryOmni se prepare.
    func dejarDePreparar() {
        espera += 1
        preparando = nil
    }

    /// Arranca (o reutiliza) el TTS caliente. Si no está disponible, Haru
    /// responde con su propio audio en vivo y se dice por qué.
    func prepararTTS() async {
        do {
            let estado = try await cliente.vozServicioIniciarTTS()
            if let tts = SintetizadorTTSServicio(servicio: estado) {
                servicioTTS = estado
                sintetizador = tts
                return
            }
            let motivo = estado.aplazadoMotivo ?? estado.errorMensaje ?? TextosZona02d.t("voz.tiempo-real.el-servicio-tts-local-no-esta")
            aviso = TextosZona02d.t("voz.tiempo-real.tts-local-no-disponible-se-oye", "\(motivo)")
        } catch {
            aviso = TextosZona02d.t("voz.tiempo-real.tts-local-no-disponible-se-oye", "\(Self.texto(error))")
        }
        sintetizador = nil
    }

    private func aplicar(_ estado: EstadoServicioVoz) throws {
        if estado.estado == "aplazado" {
            fase = .aplazado
            aviso = estado.aplazadoMotivo ?? TextosZona02d.t("voz.tiempo-real.el-servicio-espera-memoria-libre")
            throw ErrorVozTiempoReal.aplazado
        }
        if let codigo = estado.errorCodigo {
            fase = .error
            aviso = TextosZona02d.t("voz.texto-2", "\(codigo)", "\(estado.errorMensaje ?? TextosZona02e.t("core.backend-cliente-servicios-voz.error-servicio"))")
            throw ErrorVozTiempoReal.sinServicio
        }
        servicio = estado
        token = estado.token
    }

    /// Cierra el canal, el micrófono y el servicio. Se llama también al salir
    /// de la pestaña, incluso si la fase era de error.
    func parar(avanzarFase: Bool = true) async {
        dejarDePreparar()
        tareaProductora?.cancel()
        tareaProductora = nil
        tareaRespuesta?.cancel()
        tareaRespuesta = nil
        resolverFinReproduccion()
        _ = cola.vaciar()
        // El cancelado y el descarte del TTS corren en segundo plano: parar()
        // no espera a un proceso del runner antes de soltar el micrófono.
        let sintetizador = self.sintetizador
        Task { await sintetizador?.cancelar(); await sintetizador?.purgar() }
        reproductorRespuesta?.detener()
        (reproductorRespuesta as? ReproductorRespuestaBrida)?.desconectar()
        controlBargeIn.retirarParada()
        controlBargeIn.reiniciar()
        controlBargeIn.configurar(activo: false)
        fuente?.parar()
        fuente = nil
        salidaConversacion.desconectar()
        let dictando = grabando && modo == .dictado && fase != .error
        grabando = false
        if dictando { await terminarDictado() }
        nivelEntrada = 0
        nivelSalida = 0
        lector?.cancel()
        lector = nil
        if modo != .dictado { try? await canal.enviar(texto: ProtocoloRealtimeVoz.eventoFin) }
        await canal.cerrar()
        if servicio?.activo == true || servicio?.estado == "activo" {
            do {
                let estado = modo == .dictado ? try await cliente.vozServicioParar()
                                              : try await cliente.haruServicioParar()
                servicio = estado.sinToken()
            } catch {
                aviso = Self.texto(error)
            }
        } else if let servicio {
            self.servicio = servicio.sinToken()
        }
        token = nil
        servicio = servicio?.sinToken()
        if servicioTTS != nil {
            // El TTS caliente se para con la sesión; además se descarga solo
            // tras 120 s sin uso y el servicio se apaga tras 10 min.
            _ = try? await cliente.vozServicioParar()
            servicioTTS = nil
            if self.sintetizador is SintetizadorTTSServicio { self.sintetizador = nil }
        }
        reproductor?.limpiar()  // Borra el WAV de Haru al parar
        reproductor = nil
        salida.removeAll()
        inicioRespuesta = nil
        if avanzarFase { fase = .parado }
        textoParcial = ""
        notificar()
    }

    /// Al detener, el último turno sigue abierto: se cierra y se espera su texto
    /// antes de soltar el canal, o se perdería lo que se acaba de decir.
    private func terminarDictado() async {
        guard turnoAbierto else { return }
        fase = .procesando
        notificar()
        guard (try? await canal.enviar(texto: ProtocoloRealtimeVoz.eventoCierreDictado)) != nil else { return }
        let limite = ContinuousClock.now + Self.esperaTextoFinal
        while turnoAbierto, fase != .error, ContinuousClock.now < limite {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func escuchar() {
        lector = Task { [weak self] in
            while let self, !Task.isCancelled {
                do {
                    guard let evento = try await self.canal.siguienteEvento() else { break }
                    await self.recibir(evento)
                    if case .fin = evento { break }
                } catch {
                    await MainActor.run {
                        self.fase = .error
                        self.aviso = TextosZona02d.t("voz.tiempo-real.se-perdio-la-conexion-con-el")
                    }
                    break
                }
            }
        }
    }

    func recibir(_ evento: EventoRealtimeVoz) async {
        switch evento {
        case .listo:
            if fase == .iniciando { fase = .escuchando }
        case let .textoParcial(texto):
            textoParcial += texto   // el servicio envía solo lo nuevo
            if modo != .conversacion { fase = .procesando } else if interlocutor != .sherry { fase = .hablando }
        case let .textoFinal(texto):
            turnoAbierto = false
            guard !texto.isEmpty else {
                textoParcial = ""
                break
            }
            turnos.append(Turno(origen: modo == .dictado ? TextosZona02d.t("voz.tiempo-real.tu") : interlocutor.corto, texto: texto))
            textoParcial = ""
            switch modo {
            case .dictado: fase = .escuchando
            case .manosLibres: fase = .procesando
            case .conversacion: fase = .hablando
            }
            // La respuesta de Haru empieza al cerrarse el turno de la persona.
            if modo == .conversacion, inicioRespuesta == nil { inicioRespuesta = Date() }
            if modo == .manosLibres { atender(texto) }
        case let .audio(datos):
            // Con TTS activo se dice la respuesta una sola vez. El audio
            // full-duplex se ignora para no oír dos respuestas a la vez.
            guard !(modo == .manosLibres && hablarRespuestas && sintetizador != nil) else { break }
            salida.append(datos)
            if modo == .conversacion {
                nivelSalida = salidaConversacion.encolar(datos)
                // Sherry manda también el silencio: solo habla cuando suena.
                guard interlocutor != .sherry || nivelSalida > 0.01 else { break }
            } else {
                nivelSalida = Self.nivel(datos)
                reproductor?.reproducir(datos)
            }
            fase = .hablando
            registrarLatenciaSiToca()
        case let .oido(texto, _, _):
            turnos.append(Turno(origen: TextosZona02d.t("voz.tiempo-real.tu"), texto: texto))
            inicioRespuesta = Date()
            fase = .procesando
        case .corta:
            salidaConversacion.callar()
            cerrarRespuesta()
        case .acaba:
            cerrarRespuesta()
        case .fin:
            await parar()
        case let .error(mensaje):
            fase = .error
            aviso = mensaje
        }
        notificar()
    }

    /// Lo que Sherry ha llegado a decir queda en la conversación y vuelve a escuchar.
    private func cerrarRespuesta() {
        if !textoParcial.isEmpty { turnos.append(Turno(origen: interlocutor.corto, texto: textoParcial)) }
        textoParcial = ""
        nivelSalida = 0
        fase = .escuchando
    }

    /// Añade una latencia real cuando Haru empieza a responder. Nunca inventa
    /// una cifra si no había un turno de la persona abierto.
    private func registrarLatenciaSiToca() {
        guard modo == .conversacion, let inicio = inicioRespuesta else { return }
        latenciasConversacionMs.append(Date().timeIntervalSince(inicio) * 1000)
        inicioRespuesta = nil
    }

    // MARK: - Respuesta hablada e interrupción

    /// Un `textoFinal` de Haru: se dice ahora o, si otra respuesta sigue
    /// sonando, se encola. Nunca se descarta en silencio.
    private func atender(_ texto: String) {
        // El turno se cerró con la última voz de la persona; si el detector
        // aún no la vio (sin micrófono), con la llegada del texto.
        let cierre = marcadorTurno.ultimaVozNs ?? RelojHost.ahoraNs()
        marcadorTurno.reiniciar()
        guard tareaRespuesta == nil, tareaProductora == nil else {
            if !cola.encolar(texto, cierreTurnoNs: cierre) {
                aviso = TextosZona02d.t("voz.tiempo-real.llegaron-mas-respuestas-de-las-que")
            }
            notificar()
            return
        }
        responder(texto, cierreTurnoNs: cierre)
    }

    /// Trocea la respuesta y sintetiza cada frase mientras suena la anterior.
    /// Productora y consumidora son tareas distintas: el primer audio no espera
    /// a que se generen todas las frases.
    private func responder(_ texto: String, cierreTurnoNs: UInt64) {
        guard hablarRespuestas, let sintetizador, tareaRespuesta == nil,
              tareaProductora == nil else { return }
        var destino = texto
        if palabraActivacion.activa {
            guard palabraActivacion.contienePalabra(en: texto) else { siguienteDeCola(); return }
            destino = palabraActivacion.retirar(de: texto)
        }
        let frases = SegmentadorRespuestaVoz.frases(destino)
        guard !frases.isEmpty else { siguienteDeCola(); return }
        respuestaInterrumpida = false
        fase = .procesando
        notificar()
        let (stream, continuacion) = AsyncStream<AudioRespuestaVoz>.makeStream()

        tareaProductora = Task { [weak self] in
            for frase in frases {
                if Task.isCancelled { break }
                do {
                    let audio = try await sintetizador.sintetizar(texto: frase)
                    if Task.isCancelled { break }
                    continuacion.yield(audio)
                } catch {
                    if !Task.isCancelled { await self?.fallarRespuesta(error) }
                    break
                }
            }
            continuacion.finish()
        }

        tareaRespuesta = Task { [weak self] in
            var primera = true
            for await audio in stream {
                guard let self, !Task.isCancelled else { break }
                await self.reproducir(audio, primera: primera, cierreTurnoNs: cierreTurnoNs)
                primera = false
            }
            guard let self, !Task.isCancelled else { return }
            self.tareaProductora = nil
            self.tareaRespuesta = nil
            self.siguienteDeCola()
        }
    }

    private func siguienteDeCola() {
        guard modo == .manosLibres, tareaRespuesta == nil, tareaProductora == nil,
              let siguiente = cola.siguiente() else { return }
        responder(siguiente.texto, cierreTurnoNs: siguiente.cierreTurnoNs)
    }

    private func reproducir(_ audio: AudioRespuestaVoz, primera: Bool, cierreTurnoNs: UInt64) async {
        guard let reproductorRespuesta else { return }
        if primera {
            // Una medida por respuesta, desde el cierre del turno.
            metricas.registrarPrimerAudio(desde: cierreTurnoNs, hasta: RelojHost.ahoraNs())
        }
        nivelSalida = audio.nivel
        fase = .hablando
        notificar()
        await withCheckedContinuation { continuation in
            finReproduccion = continuation
            Task { @MainActor [weak self] in
                await reproductorRespuesta.reproducir(audio: audio) { [weak self] in
                    guard let self else { return }
                    if self.fase == .hablando {
                        self.nivelSalida = 0
                        self.fase = .escuchando
                        self.notificar()
                    }
                    self.resolverFinReproduccion()
                }
            }
        }
    }

    private func resolverFinReproduccion() {
        finReproduccion?.resume()
        finReproduccion = nil
    }

    private func fallarRespuesta(_ error: Error) async {
        guard fase != .parado else { return }
        tareaProductora = nil
        fase = .escuchando
        aviso = Self.texto(error)
        notificar()
    }

    /// Cambio de modo: primero se paran el micrófono y el servicio con el modo
    /// todavía vigente; solo después se cambia el modo. Así Dictado no intenta
    /// cerrar un servicio de Haru creado al pasar a Manos libres.
    func cambiar(modo nuevo: Modo) async {
        await parar()
        modo = nuevo
        controlBargeIn.configurar(activo: nuevo == .manosLibres && bargeInActivo)
    }

    /// Interrupción por voz (desde el tap, que ya silenció la salida) o por
    /// Escape. El cancelado del backend se lanza y no se espera.
    func interrumpir(porVoz: Bool = false) async {
        guard reproductorRespuesta?.hablando == true || tareaRespuesta != nil
              || tareaProductora != nil else { return }
        let descartadas = cola.vaciar()
        tareaProductora?.cancel()
        tareaProductora = nil
        tareaRespuesta?.cancel()
        tareaRespuesta = nil
        if porVoz, let deteccion = controlBargeIn.tomarDeteccion(),
           let silencio = await reproductorRespuesta?.instanteSilencioNs(), silencio >= deteccion {
            // Medida real: del final del subbloque que confirmó la voz al
            // primer ciclo de render en silencio, más la latencia de salida.
            metricas.registrarCorte(Double(silencio - deteccion) / 1_000_000)
        }
        reproductorRespuesta?.detener()
        resolverFinReproduccion()
        controlBargeIn.reiniciar()
        let sintetizador = self.sintetizador
        Task { await sintetizador?.cancelar() }
        respuestaInterrumpida = true
        nivelSalida = 0
        fase = .escuchando
        aviso = descartadas > 0
            ? TextosZona02d.t("voz.tiempo-real.respuesta-interrumpida-tambien-se-descartaron-en", "\(FormatoNumeros.entero(descartadas))")
            : nil
        notificar()
    }

    private func notificar() {
        enganche?.actualizar(nivelEntrada: nivelEntrada, nivelSalida: nivelSalida, fase: fase.rawValue)
    }

    // MARK: - Micrófono

    /// Interno para que las pruebas recorran el mismo camino sin pedir permiso.
    func iniciarCaptura() throws {
        let ajustes: AjustesCapturaVoz = switch modo {
        case .dictado: .dictado
        case .conversacion: .conversacion
        case .manosLibres: .manosLibres
        }
        let entrega = Self.entregaTramas(control: controlBargeIn, marcador: marcadorTurno) { [weak self] pcm, nivel, corto in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if corto { await self.interrumpir(porVoz: true) }
                await self.enviarTrama(pcm, nivel: nivel)
            }
        }
        let nueva = try fabricaFuente(ajustes, FormatoEnvioVoz.para(modo), entrega)
        try nueva.iniciar()
        fuente = nueva
        if modo == .manosLibres, let motor = nueva.motorSalida,
           let real = reproductorRespuesta as? ReproductorRespuestaBrida {
            real.conectar(motor: motor, latenciaSalidaS: nueva.latenciaSalidaS)
        }
        if modo == .conversacion, let motor = nueva.motorSalida { salidaConversacion.conectar(a: motor) }
    }

    /// Único camino de decisión: corre en el hilo del tap. Cada subbloque
    /// pasa por el controlador (que silencia la salida si confirma la voz) y
    /// por el marcador de turno; después se salta al actor para la interfaz y
    /// el envío.
    nonisolated static func entregaTramas(
        control: ControladorBargeIn, marcador: MarcadorTurnoVoz,
        alActor: @escaping @Sendable (Data, Float, Bool) -> Void
    ) -> @Sendable (TramaCapturadaVoz) -> Void {
        { trama in
            var corto = false
            for (nivel, fin) in zip(trama.niveles, trama.finesNs) {
                let sonando = control.reproduciendo
                if control.evaluar(nivel: nivel, instanteNs: fin) { corto = true }
                marcador.registrar(nivel: nivel, finNs: fin, reproduciendo: sonando)
            }
            alActor(trama.pcm, trama.niveles.max() ?? 0, corto)
        }
    }

    private func enviarTrama(_ datos: Data, nivel: Float) async {
        guard grabando else { return }
        nivelEntrada = nivel
        notificar()
        do {
            if modo == .dictado {
                let base64 = datos.base64EncodedString()
                let evento = "{\"type\":\"input_audio_buffer.append\",\"audio\":\"\(base64)\"}"
                turnoAbierto = true
                try await canal.enviar(texto: evento)
                if marcadorTurno.cerrar(ahoraNs: RelojHost.ahoraNs(), silencioNs: Self.silencioCierreNs) {
                    try await canal.enviar(texto: ProtocoloRealtimeVoz.eventoCierreDictado)
                }
            } else {
                try await canal.enviar(audio: datos)
            }
        } catch {
            fase = .error
            aviso = TextosZona02d.t("voz.tiempo-real.no-se-pudo-enviar-el-audio")
        }
    }

    /// RMS 0…1 de float32 little-endian; el nivel de salida es del audio real.
    nonisolated static func nivel(_ datos: Data) -> Float {
        let cuenta = datos.count / 4
        guard cuenta > 0 else { return 0 }
        var suma: Float = 0
        for i in 0..<cuenta {
            let valor = datos.withUnsafeBytes { raw in
                raw.load(fromByteOffset: i * 4, as: Float.self)
            }
            suma += valor * valor
        }
        return min(1, (suma / Float(cuenta)).squareRoot() * 3)
    }

    // MARK: - Texto

    /// Escribe la transcripción bajo la biblioteca con permiso 0600; nunca en el
    /// estado del trabajo ni en los registros del backend.
    @discardableResult
    func exportar() -> String? {
        let texto = transcripcion
        guard !texto.isEmpty else { return nil }
        let raiz = GaleriaGeneraciones.raiz
            .appendingPathComponent("audio_voz/transcripciones", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
            let nombre = "dictado-\(Int(Date().timeIntervalSince1970)).txt"
            let url = raiz.appendingPathComponent(nombre)
            try texto.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return url.path
        } catch {
            aviso = TextosZona02d.t("voz.tiempo-real.no-se-pudo-guardar-la-transcripcion", "\(NombreAlmacenamiento.actual.en)")
            return nil
        }
    }

#if !BRIDA_SIN_CAPTURAS
    /// Solo para capturas: siembra memoria con un estado de servicio simulado.
    /// Nunca arranca un motor ni pide permiso de micrófono.
    func prepararCaptura(_ escenario: String) async {
        let escenariosManosLibres = [
            "voz-tiempo-real-manos-libres", "voz-tiempo-real-escuchando",
            "voz-tiempo-real-procesando", "voz-tiempo-real-interrumpido",
            "voz-tiempo-real-aplazado-manos-libres", "voz-tiempo-real-error-manos-libres"
        ]
        let medidas = MetricasRespuestaHablada.desdeEscenario(escenario)
        if escenariosManosLibres.contains(escenario) || medidas != nil {
            // Solo para capturas: estado real del contrato, sin motor, sin red
            // y sin permiso de micrófono. Las cifras no medidas dicen «sin dato».
            let esAplazado = escenario == "voz-tiempo-real-aplazado-manos-libres"
            let esError = escenario == "voz-tiempo-real-error-manos-libres"
            let activo = !esAplazado && !esError
            let json: String
            if activo {
                json = """
                {"version_contrato":1,"estado":"activo","url_tiempo_real":"ws://127.0.0.1:8741/v1/realtime",
                 "cabecera_token":"X-Gestor-Token","token":null,"modelo":"higurashi-ai/Haru-4B","pid":4242,
                 "reposo_s":600,"muestreo_hz":24000,"muestras_por_trama":512,"aplazado":null,"error":null}
                """
            } else if esAplazado {
                json = """
                {"version_contrato":1,"estado":"aplazado",
                 "url_tiempo_real":null,"cabecera_token":"X-Gestor-Token","token":null,
                 "modelo":"higurashi-ai/Haru-4B","pid":4242,"reposo_s":600,
                 "aplazado":{"motivo":"Esperando memoria libre: el modelo no cabe junto a los que ya están en uso."},
                 "error":null}
                """
            } else {
                json = """
                {"version_contrato":1,"estado":"error",
                 "url_tiempo_real":null,"cabecera_token":"X-Gestor-Token","token":null,
                 "modelo":"higurashi-ai/Haru-4B","pid":null,"reposo_s":600,
                 "aplazado":null,
                 "error":{"codigo":"servicio","mensaje":"No se pudo iniciar el servicio de voz en este Mac."}}
                """
            }
            servicio = try? JSONDecoder().decode(EstadoServicioVoz.self, from: Data(json.utf8))
            modo = .manosLibres
            grabando = activo
            hablarRespuestas = true
            bargeInActivo = true
            palabraActivacion = PalabraActivacionVoz()   // desactivada, es el valor real por defecto
            metricas = medidas ?? MetricasRespuestaHablada()
            respuestaInterrumpida = escenario == "voz-tiempo-real-interrumpido"
            turnos = [Turno(origen: TextosZona02d.t("voz.tiempo-real.tu"), texto: "Buenas tardes, necesito revisar el informe."),
                      Turno(origen: "Haru", texto: "Claro, lo tenemos aquí.")]
            textoParcial = ""
            aviso = nil
            switch escenario {
            case _ where medidas != nil:
                // Tras una respuesta real: escucha de nuevo con las cifras medidas.
                fase = .escuchando
                nivelEntrada = 0.12
                nivelSalida = 0
            case "voz-tiempo-real-escuchando":
                fase = .escuchando
                nivelEntrada = 0.41
                nivelSalida = 0
            case "voz-tiempo-real-procesando":
                fase = .procesando
                nivelEntrada = 0
                nivelSalida = 0
                textoParcial = "Claro, lo tenemos aquí…"
            case "voz-tiempo-real-interrumpido":
                fase = .escuchando
                nivelEntrada = 0.38
                nivelSalida = 0
            case "voz-tiempo-real-aplazado-manos-libres":
                fase = .aplazado
                aviso = servicio?.aplazadoMotivo
                nivelEntrada = 0
                nivelSalida = 0
            case "voz-tiempo-real-error-manos-libres":
                fase = .error
                aviso = TextosZona02d.t("voz.tiempo-real.no-se-pudo-iniciar-el-servicio")
                nivelEntrada = 0
                nivelSalida = 0
            default:
                fase = .hablando
                nivelEntrada = 0.32
                nivelSalida = 0.71
            }
            controlBargeIn.configurar(activo: activo)
            notificar()
            return
        }
        if escenario.hasSuffix("aplazado") {
            let aplazado = """
            {"version_contrato":1,"estado":"aplazado","url_tiempo_real":null,"cabecera_token":"X-Gestor-Token",
             "token":null,"modelo":null,"pid":null,"reposo_s":600,
             "aplazado":{"motivo":"Esperando memoria libre: el modelo no cabe junto a los que ya están en uso."},
             "error":null}
            """
            servicio = try? JSONDecoder().decode(EstadoServicioVoz.self, from: Data(aplazado.utf8))
            fase = .aplazado
            aviso = servicio?.aplazadoMotivo
            modo = .dictado
            return
        }
        if escenario.contains("conversacion-sherry") {
            modo = .conversacion
            conversador = .sherry
            if escenario.hasSuffix("descarga") {
                AlmacenLoteDescarga.compartido(LoteBrida.sherry).sembrar(SemillaCapturaVoz.loteSherry())
            } else {
                AlmacenLoteDescarga.compartido(LoteBrida.sherry).sembrar(SemillaCapturaVoz.loteCompleto())
            }
            if escenario.hasSuffix("preparando") {
                fase = .iniciando
                preparando = 0.42
            } else if escenario.hasSuffix("hablando") {
                fase = .hablando
                grabando = true
                (nivelEntrada, nivelSalida) = (0.08, 0.55)
                latenciasConversacionMs = [667]
                turnos = [Turno(origen: TextosZona02d.t("voz.tiempo-real.tu"), texto: TextosZona02d.t("voz.sherry.muestra.pregunta"))]
                textoParcial = TextosZona02d.t("voz.sherry.muestra.respuesta")
            }
            return
        }
        if escenario.hasSuffix("conversacion-fish") {
            modo = .conversacion
            conversador = .fish
            textoReferencia = "Good afternoon. This is the voice I would like to hear."
            AlmacenLoteDescarga.compartido(LoteBrida.fish).sembrar(SemillaCapturaVoz.loteFish())
            return
        }
        let esHaru = escenario.hasSuffix("conversacion")
        conversador = .haru
        let modelo = esHaru ? "higurashi-ai/Haru-4B" : "mlx-community/cohere-transcribe-2.0-8bit"
        let json = """
        {"version_contrato":1,"estado":"activo","url_tiempo_real":"ws://127.0.0.1:8741/v1/realtime",
         "cabecera_token":"X-Gestor-Token","token":null,"modelo":"\(modelo)","pid":4242,
         "reposo_s":600,"muestreo_hz":24000,"muestras_por_trama":3200,"aplazado":null,"error":null}
        """
        servicio = try? JSONDecoder().decode(EstadoServicioVoz.self, from: Data(json.utf8))
        modo = escenario.hasSuffix("conversacion") ? .conversacion : .dictado
        fase = .escuchando
        grabando = true
        nivelEntrada = 0.58
        nivelSalida = modo == .conversacion ? 0.43 : 0
        turnos = [Turno(origen: TextosZona02d.t("voz.tiempo-real.tu"), texto: "Buenas tardes, necesito revisar el informe.")]
        textoParcial = modo == .conversacion ? "Claro, lo tenemos aquí." : "necesito revisar el informe"
        if modo == .conversacion {
            consentimiento = .autorizada
            sistema = "Responde de forma breve y clara."
            if let url = Bundle.module.url(forResource: "voz_muestra", withExtension: "wav"),
               let datos = try? Data(contentsOf: url) {
                referencia = ArchivoAudioVozState(id: "captura", ruta: url.path, nombre: "muestra-sintetica.wav",
                                                  bytes: Int64(datos.count), formato: .wav,
                                                  desdeGaleria: true, temporal: false)
            }
        }
    }
#endif

    static func texto(_ error: Error) -> String {
        if case let ErrorBackend.fallo(_, mensaje) = error { return mensaje }
        if case RunnerError.tiempoAgotado = error { return TextosZona02d.t("voz.tarda-demasiado") }
        if case ErrorVozTiempoReal.formatoEntrada = error { return MicrofonoDelMac.aviso }
        return TextosZona02d.t("voz.tiempo-real.no-se-pudo-iniciar-el-servicio")
    }
}

enum ErrorVozTiempoReal: Error, Sendable {
    case entrada, sinServicio, aplazado, formatoEntrada
}

// MARK: - Marcador del turno

/// Comparte el cierre del turno entre el hilo del tap y el actor.
nonisolated final class MarcadorTurnoVoz: Sendable {
    private let estado = Mutex(CierreTurnoVoz())

    func registrar(nivel: Float, finNs: UInt64, reproduciendo: Bool) {
        estado.withLock { $0.registrar(nivel: nivel, finNs: finNs, reproduciendo: reproduciendo) }
    }

    func cerrar(ahoraNs: UInt64, silencioNs: UInt64) -> Bool {
        estado.withLock { $0.cerrar(ahoraNs: ahoraNs, silencioNs: silencioNs) }
    }

    var ultimaVozNs: UInt64? { estado.withLock { $0.ultimaVozNs } }
    func reiniciar() { estado.withLock { $0.reiniciar() } }
}

/// Reproduce las tramas de Haru; el nivel de salida alimenta el enganche.
@MainActor
final class ReproductorSalidaVoz {
    private var ultimo: AVAudioPlayer?
    /// Un único WAV por sesión, dentro de Application Support, nunca en la
    /// temporal del usuario. Se reutiliza y se borra al parar.
    private let salida = ReproductorSalidaVoz.prepararArchivo().map(RutaDeBrida.init)
    private var archivo: URL? { salida?.wrappedValue }

    /// Directorio permitido para la salida de Haru. Consulta limpia para
    /// comprobar en pruebas que no se usa `itemReplacementDirectory`.
    nonisolated static func directorioSalida() -> URL? {
        AlmacenBrida.base().appendingPathComponent("voz-tiempo-real", isDirectory: true)
    }

    private nonisolated static func prepararArchivo() -> URL? {
        guard let directorio = directorioSalida(),
              (try? FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)) != nil
        else { return nil }
        return directorio.appendingPathComponent("haru-\(UUID().uuidString).wav")
    }

    /// Libera el reproductor y borra el WAV al salir o al parar la voz.
    func limpiar() {
        ultimo?.stop()
        ultimo = nil
        if let archivo { try? FileManager.default.removeItem(at: archivo) }
    }

    func reproducir(_ datos: Data) {
        guard datos.count >= 4, let archivo else { return }
        let muestra = datos.withUnsafeBytes { $0.load(fromByteOffset: 0, as: Float.self) }
        guard muestra.isFinite else { return }
        var conversiones = [Int16]()
        for i in 0..<(datos.count / 4) {
            let valor = datos.withUnsafeBytes { raw in raw.load(fromByteOffset: i * 4, as: Float.self) }
            conversiones.append(Int16((max(-1, min(1, valor)) * 32767).rounded()))
        }
        var wav = Data("RIFF".utf8)
        let bytes = conversiones.count * 2
        wav.append(contentsOf: [UInt32(36 + bytes).littleEndian].flatMap { withUnsafeBytes(of: $0) { Array($0) } })
        wav.append(contentsOf: "WAVEfmt ".utf8)
        wav.append(contentsOf: [UInt32(16).littleEndian].flatMap { withUnsafeBytes(of: $0) { Array($0) } })
        wav.append(contentsOf: [UInt16(1).littleEndian, UInt16(1).littleEndian].flatMap { withUnsafeBytes(of: $0) { Array($0) } })
        wav.append(contentsOf: [UInt32(24_000).littleEndian].flatMap { withUnsafeBytes(of: $0) { Array($0) } })
        wav.append(contentsOf: [UInt32(48_000).littleEndian].flatMap { withUnsafeBytes(of: $0) { Array($0) } })
        wav.append(contentsOf: [UInt16(2).littleEndian, UInt16(16).littleEndian].flatMap { withUnsafeBytes(of: $0) { Array($0) } })
        wav.append(contentsOf: "data".utf8)
        wav.append(contentsOf: [UInt32(bytes).littleEndian].flatMap { withUnsafeBytes(of: $0) { Array($0) } })
        for muestra in conversiones {
            wav.append(UInt8(truncatingIfNeeded: muestra))
            wav.append(UInt8(truncatingIfNeeded: UInt16(bitPattern: muestra) >> 8))
        }
        do {
            try wav.write(to: archivo, options: .atomic)
            ultimo = try AVAudioPlayer(contentsOf: archivo)
            ultimo?.play()
        } catch {
            ultimo = nil
        }
    }
}
