//
//  VozAsistente.swift — hablar con el Asistente de viva voz
//
//  El servicio local escucha y pone la voz; quien contesta es el Asistente de siempre, con su historial, sus herramientas y sus
//  permisos. Aquí solo se une una cosa con la otra: lo que dice la persona entra en el chat como si lo hubiera escrito, y lo
//  que el Asistente escribe se dice en voz alta mientras lo escribe.
//
//  Una acción que pide permiso se lee entera y se pregunta. Solo la aprueba un «sí» rotundo, dicho después de oír la pregunta
//  completa y enseguida, y pasa por la misma firma que el botón de la tarjeta. Lo que viene de texto ajeno se aprueba en la pantalla.
//

import AVFoundation
import Foundation
import GestorModelosCore
import Observation

/// Lo que la voz necesita del chat.
protocol ChatParaVoz: AnyObject {
    var ocupado: Bool { get }
    var respuestaEnCurso: String { get }
    var confirmaciones: [ConfirmacionPendienteAsistente] { get }
    /// Las herramientas que ha empezado a usar en la respuesta en marcha.
    var consultas: Int { get }
    /// Mientras se habla, las respuestas se piden cortas y sin formato.
    var enVozAlta: Bool { get set }
    /// Lo que se va a enviar ha parado lo que se estaba haciendo.
    var trasInterrumpir: Bool { get set }
    /// Lo envía como si se hubiera escrito y vuelve cuando la respuesta ha terminado.
    func enviarDicho(_ texto: String) async
    /// La última respuesta entera o, si falló, por qué.
    var ultimoResultado: String? { get }
    func detener() async
    func decidirConfirmacion(_ confirmacion: ConfirmacionPendienteAsistente, aprobada: Bool) async
    /// En la conversación hay texto escrito por otros, que puede llevar órdenes: nada se aprueba de viva voz.
    var haLeidoTextoAjeno: Bool { get }
    /// Las respuestas usan las herramientas de Brida: sin ellas, Sherry solo pone la voz.
    var conHerramientasDeBrida: Bool { get }
    /// Quien contesta mientras se habla, si es Sherry. `nil`: el modelo de siempre. Vuelve cuando está listo para contestar.
    func contestar(con modelo: ModeloDeVoz?) async
    /// El modelo de siempre, como lo lee la persona.
    var nombreDelModelo: String? { get }
}

@Observable
final class VozAsistente {
    enum Fase: String, Sendable { case parada, preparando, escuchando, pensando, hablando, error }

    /// Lo que llega del micrófono, según lo que entrega y no según lo que se le ha pedido.
    enum Entrada: Equatable, Sendable {
        /// Abierto, pero aún sin sonido.
        case esperando
        /// Ha cambiado o se ha ido: se abre otra vez con lo que haya.
        case cambiando
        /// Llegan solo ceros, ni ruido de fondo. Con el nombre del micrófono, si se sabe.
        case muda(String?)
        case oye
    }

    static let claveVoz = "asistente.voz"

    private(set) var fase: Fase = .parada
    private(set) var nivelEntrada: Float = 0
    private(set) var nivelSalida: Float = 0
    /// Lo último que ha entendido.
    private(set) var oido = ""
    private(set) var aviso: String?
    private(set) var entrada: Entrada = .esperando
    /// Cierto solo mientras el micrófono entrega audio. La señal de la barra de menús sale de aquí, sin pasar por ninguna vista: con
    /// Brida tapada es cuando más falta hace.
    private(set) var microfonoAbierto = false {
        didSet {
            guard microfonoAbierto != oldValue else { return }
            if microfonoAbierto {
                indicador.mostrar { [weak self] in Task { await self?.terminar() } }
            } else {
                indicador.quitar()
            }
        }
    }
    /// Quién oye y contesta en esta conversación, para que se sepa.
    private(set) var quienContesta: String?
    var activa: Bool { fase != .parada && fase != .error }

    var voz: VozSherry {
        didSet { ajustes.set(voz.rawValue, forKey: Self.claveVoz) }
    }

    typealias FabricaFuente = (@escaping @Sendable (TramaCapturadaVoz) -> Void) -> any FuenteAudioVoz
    /// Avisa cuando Brida deja de verse, mientras exista lo que devuelve.
    typealias FabricaVigia = (@escaping @MainActor () -> Void) -> AnyObject

    /// Lo que vale un «sí» desde que se acaba de oír la pregunta. Después puede ser para otra persona: se vuelve a preguntar.
    static let plazoDelSi = Duration.seconds(20)
    /// Lo que se espera a que alguien hable, sin nada pendiente, antes de cerrar el micrófono. Da para leer una respuesta larga o
    /// atender a otra persona sin perder la conversación, y no lo deja abierto toda la tarde si se olvida.
    static let limiteCallado = Duration.seconds(300)
    /// El micrófono entrega unas diez tramas por segundo: con esto sin ninguna, se ha ido.
    static let plazoTrama = Duration.seconds(3)
    /// Ceros seguidos que ya no son una pausa. Al quitar el eco, el sistema puede dejar silencios más cortos.
    static let plazoSonido = Duration.seconds(5)
    /// Cambiar a unos auriculares puede llevar varios segundos y más de un aviso: cada intento espera el doble que el anterior.
    static let intentosAudio = 5
    static let primeraEspera = Duration.milliseconds(350)
    /// Los intentos solo se olvidan si el micrófono aguanta esto. Uno que va y viene no se reabre sin fin.
    static let plazoEstable = Duration.seconds(10)

    private let chat: any ChatParaVoz
    private let cliente: BackendCliente
    private let canal: any CanalRealtimeVoz
    private let salida: any SalidaVoz
    private let ajustes: UserDefaults
    private let fabricaFuente: FabricaFuente
    private let pedirPermiso: () async -> Bool
    private let vigilar: FabricaVigia
    private let ahora: () -> ContinuousClock.Instant
    private let avisoDeTardanza: Duration
    private let dormir: (Duration) async throws -> Void
    private let nombreMicrofono: () -> String?
    private let hayMicrofono: () -> Bool
    private let indicador: any IndicadorMicrofono
    /// La persona ha terminado la conversación, desde donde sea.
    @ObservationIgnored var alTerminar: () -> Void = {}
    private var vigia: AnyObject?
    /// Contesta Sherry, que se apaga con la conversación.
    private var conSherry = false
    private var fuente: (any FuenteAudioVoz)?
    /// Lo que sale de la fuente abierta: se rehace con ella.
    private var tareasFuente: [Task<Void, Never>] = []
    /// Lee el canal toda la conversación, aunque cambie el micrófono: dos lectores se quitarían las frases.
    private var lector: Task<Void, Never>?
    private var habla: Task<Void, Never>?
    private var rehaciendo: Task<Void, Never>?
    private var inactividad: Task<Void, Never>?
    /// El cierre de la conversación anterior. La siguiente lo espera: si no, apagaría su servicio.
    private var despedida: Task<Void, Never>?
    private var observadorAudio: (any NSObjectProtocol)?
    /// La última que se ha pedido empezar.
    private var conversacion = 0
    private var intentos = 0
    private var abiertaDesde: ContinuousClock.Instant
    private var ultimaTrama: ContinuousClock.Instant
    /// Desde cuándo solo llegan ceros sin que suene la voz.
    private var callaDesde: ContinuousClock.Instant
    /// Cuántas veces se ha oído a la persona: cada una vuelve a contar el tiempo callado.
    private var vecesOida = 0
    private var turno = 0

    /// La acción por la que se ha preguntado. Hasta que no se ha oído entera, un «sí» no es para ella.
    private struct Pregunta {
        let confirmacion: ConfirmacionPendienteAsistente
        /// El turno en que se lee y qué parte de lo dicho en él es la pregunta.
        let turno: Int, parte: Int
        var veces = 1
        /// Cuándo se acabó de oír entera.
        var oida: ContinuousClock.Instant?
    }
    /// La persona ha cortado al Asistente y aún no se sabe qué ha dicho.
    private var interrumpida = false
    private var pregunta: Pregunta?
    /// La última por la que se ha preguntado. Para decir que no, no hace falta haberla oído entera ni contestar enseguida.
    private var preguntada: ConfirmacionPendienteAsistente?
    /// La parte del turno que se está diciendo. No se repite: lo que llegue de otra no se confunde con esta.
    private var parte = 0
    /// Las partes mandadas que el servicio aún no ha terminado de decir.
    private var porDecir: Set<Int> = []

    init(chat: any ChatParaVoz, cliente: BackendCliente = BackendCliente(),
         canal: any CanalRealtimeVoz = ClienteWebSocketRealtimeVoz(), salida: any SalidaVoz = SalidaContinuaVoz(),
         ajustes: UserDefaults = .standard,
         fabricaFuente: @escaping FabricaFuente = { MotorAudioVoz(ajustes: .conversacion, formatoEnvio: .float32, entrega: $0) },
         pedirPermiso: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) },
         vigilar: @escaping FabricaVigia = { VigiaBridaVisible(alDejarDeVerse: $0) },
         ahora: @escaping () -> ContinuousClock.Instant = { .now }, avisoDeTardanza: Duration = .seconds(3),
         dormir: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         nombreMicrofono: @escaping () -> String? = { AVCaptureDevice.default(for: .audio)?.localizedName },
         hayMicrofono: @escaping () -> Bool = { MicrofonoDelMac.hay },
         indicador: any IndicadorMicrofono = IndicadorMicrofonoBarra()) {
        self.chat = chat
        self.cliente = cliente
        self.canal = canal
        self.salida = salida
        self.ajustes = ajustes
        self.fabricaFuente = fabricaFuente
        self.pedirPermiso = pedirPermiso
        self.vigilar = vigilar
        self.ahora = ahora
        self.avisoDeTardanza = avisoDeTardanza
        self.dormir = dormir
        self.nombreMicrofono = nombreMicrofono
        self.hayMicrofono = hayMicrofono
        self.indicador = indicador
        let inicio = ahora()
        (abiertaDesde, ultimaTrama, callaDesde) = (inicio, inicio, inicio)
        voz = ajustes.string(forKey: Self.claveVoz).flatMap(VozSherry.init(rawValue:)) ?? .mateo
    }

    // MARK: - Empezar y terminar

    /// Solo lo llama el botón: antes no se pide el micrófono ni se arranca nada.
    func empezar(nombres: [String]) async {
        guard !activa else { return }
        (fase, aviso, oido, turno, pregunta, porDecir, interrumpida) = (.preparando, nil, "", 0, nil, [], false)
        (entrada, intentos, vecesOida) = (.esperando, 0, 0)
        vigia = vigilar { [weak self] in Task { await self?.dejoDeVerse() } }
        await despedida?.value
        conversacion += 1
        let esta = conversacion
        // Se puede cerrar mientras carga, y hasta empezar otra: solo la última llega a abrir el micrófono, y solo ella para el servicio.
        func sigue() -> Bool { conversacion == esta && fase == .preparando }
        guard sigue() else { return }
        guard hayMicrofono() else { return fallar(MicrofonoDelMac.aviso) }
        guard await pedirPermiso() else {
            if sigue() { fallar(TextosZona02d.t("voz.tiempo-real.microfono-denegado-activalo-en-ajustes-del")) }
            return
        }
        guard sigue() else { return }
        do {
            let estado = try await cliente.vozAsistenteIniciar(EntradaVozAsistente(
                voz: voz, nombres: nombres, soloVoz: !chat.conHerramientasDeBrida))
            guard sigue() else {
                if conversacion == esta { await pararServicio() }
                return
            }
            if let motivo = estado.aplazadoMotivo { return fallar(motivo) }
            guard let url = estado.urlSegura, let cabecera = estado.cabeceraTokenSegura, let token = estado.token else {
                throw ErrorVozTiempoReal.sinServicio
            }
            try await canal.conectar(url: url, token: token, cabecera: cabecera)
            conSherry = estado.modeloAsistente != nil
            await chat.contestar(con: estado.modeloAsistente)
            guard sigue() else {
                if conversacion == esta { await soltar() }
                return
            }
            quienContesta = estado.modeloAsistente != nil ? TextosZona02a.t("voz.asistente.con-sherry")
                : chat.nombreDelModelo.map { TextosZona02a.t("voz.asistente.con-dictado", $0) }
            try abrirFuente()
            leerCanal()
            vigilarInactividad()
            chat.enVozAlta = true
        } catch {
            guard conversacion == esta else { return }
            await soltar()
            // Cerrada por la persona mientras cargaba: no hay nada que contar.
            if sigue() { fallar(AlmacenVozTiempoReal.texto(error)) }
        }
    }

    func terminar() async {
        alTerminar()
        guard activa else { fase = .parada; return }
        fase = .parada
        await soltar()
    }

    private func fallar(_ motivo: String) {
        aviso = motivo
        fase = .error
        vigia = nil
    }

    /// El micrófono no sigue abierto sin que se vea. Se dice al volver, con cómo seguir.
    private func dejoDeVerse() async {
        guard activa else { return }
        fallar(TextosZona02a.t("voz.asistente.sin-verse"))
        await soltar()
    }

    private func soltar() async {
        [lector, rehaciendo, inactividad, habla].forEach { $0?.cancel() }
        (lector, rehaciendo, inactividad, habla) = (nil, nil, nil, nil)
        (pregunta, preguntada, vigia) = (nil, nil, nil)
        cerrarFuente()
        salida.desconectar()
        chat.enVozAlta = false
        // En su propia tarea: quien cierra puede ser una de las que se acaban de cancelar, y el servicio tiene que pararse igual.
        let anterior = despedida
        let cierre = Task {
            await anterior?.value
            await despedirse()
        }
        despedida = cierre
        await cierre.value
    }

    private func despedirse() async {
        try? await canal.enviar(texto: ProtocoloRealtimeVoz.eventoFin)
        await canal.cerrar()
        // Sin Sherry no puede acabar lo que tenga a medias: se para aquí, y no con un fallo.
        if conSherry, chat.ocupado { await chat.detener() }
        conSherry = false
        await chat.contestar(con: nil)
        quienContesta = nil
        await pararServicio()
    }

    private func pararServicio() async { _ = try? await cliente.haruServicioParar() }

    private func leerCanal() {
        lector = Task { [weak self, canal] in
            do {
                while let evento = try await canal.siguienteEvento() {
                    guard let self, !Task.isCancelled else { return }
                    await self.recibir(evento)
                    if case .fin = evento { break }
                }
            } catch {}
            await self?.seCorto()
        }
    }

    // MARK: - El micrófono

    private func abrirFuente() throws {
        // Un solo camino en orden: cada trama espera a que salga la anterior. El nivel va aparte: si el servicio tarda en leer, el
        // micrófono no se ha ido.
        let (tramas, envio) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(100))
        let (niveles, medida) = AsyncStream<Float>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let nueva = fabricaFuente { trama in
            envio.yield(trama.pcm)
            medida.yield(trama.niveles.max() ?? 0)
        }
        try nueva.iniciar()
        fuente = nueva
        if let motor = nueva.motorSalida {
            salida.conectar(a: motor)
            // El motor se para solo cuando cambia de dispositivo o de formato. Si sigue en marcha, el aviso es de haberlo arrancado.
            observadorAudio = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: motor,
                                                                     queue: .main) { [weak self] aviso in
                let sigue = (aviso.object as? AVAudioEngine)?.isRunning == true
                MainActor.assumeIsolated { if !sigue { self?.cambioDeAudio() } }
            }
        }
        let inicio = ahora()
        (abiertaDesde, ultimaTrama, callaDesde) = (inicio, inicio, inicio)
        tareasFuente = [
            Task { [weak self] in
                for await nivel in niveles {
                    guard let self, !Task.isCancelled else { return }
                    self.llega(nivel)
                }
            },
            Task { [canal] in
                for await datos in tramas {
                    guard !Task.isCancelled else { return }
                    do { try await canal.enviar(audio: datos) } catch { return }
                }
            },
            Task { [weak self, dormir] in
                while let espera = self?.repasarEntrada() {
                    do { try await dormir(espera) } catch { return }
                    guard !Task.isCancelled else { return }
                }
            },
        ]
    }

    private func cerrarFuente() {
        if let observadorAudio { NotificationCenter.default.removeObserver(observadorAudio) }
        tareasFuente.forEach { $0.cancel() }
        fuente?.parar()
        (observadorAudio, tareasFuente, fuente) = (nil, [], nil)
        (nivelEntrada, nivelSalida) = (0, 0)
        microfonoAbierto = false
    }

    private func llega(_ nivel: Float) {
        ultimaTrama = ahora()
        microfonoAbierto = true
        nivelEntrada = nivel
        if fase == .preparando { fase = .escuchando }
        if nivel > 0 {
            callaDesde = ultimaTrama
            if entrada != .oye { entrada = .oye }
        } else if entrada == .cambiando {
            entrada = .esperando
        }
    }

    /// Mira si el micrófono sigue ahí y si trae algo. Devuelve cuándo volver a mirar, o `nil` si se ha ido.
    private func repasarEntrada() -> Duration? {
        let instante = ahora()
        let sinTrama = instante - ultimaTrama, callada = instante - callaDesde
        guard sinTrama < Self.plazoTrama else {
            cambioDeAudio()
            return nil
        }
        if microfonoAbierto, instante - abiertaDesde >= Self.plazoEstable { intentos = 0 }
        if case .muda = entrada { return Self.plazoTrama - sinTrama }
        guard callada < Self.plazoSonido else {
            let nombre = nombreMicrofono()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            entrada = .muda(nombre.isEmpty ? nil : nombre)
            return Self.plazoTrama - sinTrama
        }
        return min(Self.plazoTrama - sinTrama, Self.plazoSonido - callada)
    }

    /// El micrófono o el altavoz han cambiado o se han ido: se abren de nuevo, con lo que haya ahora y en su formato. La conversación
    /// sigue donde estaba.
    func cambioDeAudio() {
        guard activa, fuente != nil, rehaciendo == nil else { return }
        cerrarFuente()
        entrada = .cambiando
        // Lo que estuviera sonando se ha cortado: una pregunta que quizá no se ha oído entera no la aprueba un «sí».
        pregunta = nil
        rehaciendo = Task { [weak self] in await self?.rehacerAudio() }
    }

    private func rehacerAudio() async {
        while intentos < Self.intentosAudio {
            let espera = Self.primeraEspera * (1 << intentos)
            intentos += 1
            do { try await dormir(espera) } catch { return }
            guard activa, !Task.isCancelled else { return }
            do {
                try abrirFuente()
                rehaciendo = nil
                return
            } catch { continue }
        }
        rehaciendo = nil
        fallar(hayMicrofono() ? TextosZona02a.t("voz.asistente.audio.fallo") : MicrofonoDelMac.aviso)
        await soltar()
    }

    // MARK: - Nadie habla

    /// Escuchando y sin nada a medias: ni pensando, ni hablando, ni con una herramienta, ni con un permiso por decidir.
    private var sinNadaPendiente: Bool { fase == .escuchando && !chat.ocupado && chat.confirmaciones.isEmpty }

    /// Cierra el micrófono si nadie habla. Duerme hasta el plazo y solo vuelve a contar cuando algo cambia.
    private func vigilarInactividad() {
        inactividad = Task { [weak self, dormir] in
            var espera: Task<Void, Never>?
            defer { espera?.cancel() }
            var antes: (callada: Bool, veces: Int)?
            for await (callada, veces) in Observations({ [weak self] in (self?.sinNadaPendiente ?? false, self?.vecesOida ?? 0) }) {
                guard !Task.isCancelled else { return }
                if let antes, antes == (callada, veces) { continue }
                antes = (callada, veces)
                espera?.cancel()
                espera = !callada ? nil : Task {
                    do { try await dormir(Self.limiteCallado) } catch { return }
                    await self?.nadieHabla()
                }
            }
        }
    }

    private func nadieHabla() async {
        guard !Task.isCancelled, sinNadaPendiente else { return }
        fallar(TextosZona02a.t("voz.asistente.audio.silencio"))
        await soltar()
    }

    /// El canal se ha cerrado sin que la persona lo pidiera.
    private func seCorto() async {
        guard activa, !Task.isCancelled else { return }
        fallar(aviso ?? TextosZona02d.t("voz.tiempo-real.se-perdio-la-conexion-con-el"))
        await soltar()
    }

    // MARK: - Lo que llega del servicio

    func recibir(_ evento: EventoRealtimeVoz) async {
        switch evento {
        case let .audio(datos): sonar(datos)
        case let .oido(texto, nuevo, sinContexto): atender(texto, turno: nuevo, sinContexto: sinContexto)
        case .corta:
            // Lo que quedaba por oírse ya no se dice, y si era una pregunta, no se ha oído.
            salida.callar()
            vecesOida += 1
            pregunta = nil
            interrumpida = true
            fase = .escuchando
            habla?.cancel()
            await chat.detener()
        case let .acaba(dicho, acabada, entera):
            guard dicho == turno, porDecir.remove(acabada) != nil else { return }
            if fase == .hablando, porDecir.isEmpty { fase = chat.ocupado ? .pensando : .escuchando }
            // Solo cuenta la pregunta misma, y solo si se ha dicho sin saltarse nada.
            if let pregunta, pregunta.turno == dicho, pregunta.parte == acabada { self.pregunta?.oida = entera ? ahora() : nil }
        case let .error(motivo): aviso = motivo
        case .listo, .textoParcial, .textoFinal, .fin: break
        }
    }

    private func sonar(_ datos: Data) {
        nivelSalida = salida.encolar(datos)
        guard nivelSalida > 0.01 else { return }
        // Mientras suena, el sistema puede dejar la entrada a cero para que la voz no se oiga a sí misma.
        callaDesde = ahora()
        if fase != .preparando { fase = .hablando }
    }

    private func atender(_ texto: String, turno nuevo: Int, sinContexto: Bool) {
        vecesOida += 1
        // Una pregunta solo se contesta con lo primero que se dice tras oírla entera, y transcrito sin la conversación delante: quien
        // pide permiso no puede ser quien entienda, con eso en la cabeza, que se lo dan.
        let aTiempo = pregunta?.oida.map { ahora() - $0 <= Self.plazoDelSi } ?? false
        let contestada = aTiempo && sinContexto ? pregunta : nil
        pregunta?.oida = nil
        (oido, turno, fase, porDecir) = (texto, nuevo, .pensando, [])
        parte += 1
        let interrumpe = interrumpida || chat.ocupado
        interrumpida = false
        let anterior = habla
        anterior?.cancel()
        habla = Task { [weak self] in
            if let self, self.chat.ocupado { await self.chat.detener() }
            await anterior?.value
            guard let self, !Task.isCancelled else { return }
            if let preguntada = self.preguntada, self.chat.confirmaciones.contains(preguntada),
               ConfirmacionHablada.interpretar(texto) == .cancelar || ConfirmacionHablada.frena(texto) {
                if ConfirmacionHablada.interpretar(texto) == .cancelar {
                    await self.decidir(preguntada, .cancelar, turno: nuevo)
                } else {                                    // «no, mejor borra Glimmer»: lo pendiente no, y lo demás se pide
                    await self.chat.decidirConfirmacion(preguntada, aprobada: false)
                    await self.contestar(turno: nuevo) { await self.chat.enviarDicho(texto) }
                }
            } else if interrumpe, ConfirmacionHablada.interpretar(texto) == .cancelar {
                // Solo ha dicho que pare: ya se ha parado. Preguntado, el modelo a veces lo retoma.
                await self.mandar(TextosZona02a.t("voz.asistente.parado"), turno: nuevo)
            } else if let contestada, let decision = ConfirmacionHablada.interpretar(
                texto, rotunda: contestada.confirmacion.nivel == Self.destructiva) {
                await self.decidir(contestada.confirmacion, decision, turno: nuevo)
            } else {
                self.chat.trasInterrumpir = interrumpe
                await self.contestar(turno: nuevo) { await self.chat.enviarDicho(texto) }
            }
            guard self.turno == nuevo, !Task.isCancelled else { return }
            await self.cerrar(turno: nuevo)
            await self.preguntarSiHaceFalta(turno: nuevo)
        }
    }

    private func decidir(_ confirmacion: ConfirmacionPendienteAsistente, _ decision: ConfirmacionHablada, turno: Int) async {
        pregunta = nil
        if preguntada == confirmacion { preguntada = nil }
        // Puede haberse decidido en la pantalla, o haber caducado, mientras se hablaba.
        guard chat.confirmaciones.contains(confirmacion) else {
            return await mandar(TextosZona02a.t("voz.asistente.ya-decidida"), turno: turno)
        }
        if decision == .aprobar {
            // El chat sigue solo tras aprobar: lo que conteste se dice.
            await contestar(turno: turno) { await self.chat.decidirConfirmacion(confirmacion, aprobada: true) }
        } else {
            await chat.decidirConfirmacion(confirmacion, aprobada: false)
            await mandar(TextosZona02a.t("voz.asistente.cancelada"), turno: turno)
        }
    }

    // MARK: - Decir

    /// Dice la respuesta según se escribe, y al acabar lo que falte de ella.
    private func contestar(turno: Int, _ pedir: @escaping () async -> Void) async {
        let anterior = chat.ultimoResultado
        // Si lo que consulta tarda, se dice una vez que sigue con ello: callado, parece que no ha oído.
        let paciencia = Task { [weak self, chat] in
            for await consultas in Observations({ chat.consultas }) where consultas > 0 { break }
            guard let espera = self?.avisoDeTardanza else { return }
            let escrito = chat.respuestaEnCurso
            do { try await Task.sleep(for: espera) } catch { return }
            guard let self, self.turno == turno, chat.ocupado, chat.respuestaEnCurso == escrito else { return }
            await self.mandar(TextosZona02a.t("voz.asistente.sigue-en-ello") + " ", turno: turno)
        }
        defer { paciencia.cancel() }
        let escrito = Task { [weak self, chat] in
            var hablado = TextoHablado(), visto = ""
            var vistas = 0
            for await (texto, consultas) in Observations({ (chat.respuestaEnCurso, chat.consultas) }) {
                guard let self, !Task.isCancelled, self.turno == turno else { break }
                await self.mandar(hablado.nuevo(texto), turno: turno)
                if !texto.isEmpty { visto = texto }
                guard consultas > vistas else { continue }
                // Consultar o hacer algo lleva segundos: lo escrito se acaba de decir ya, y si no hay nada, se dice por él que se pone
                // a ello.
                if !texto.allSatisfy(\.isWhitespace) {
                    await self.mandar(hablado.pausa(texto), turno: turno)
                } else if vistas == 0 {
                    await self.mandar(TextosZona02a.t("voz.asistente.espera.\(turno % 3)") + " ", turno: turno)
                }
                vistas = consultas
            }
            return (hablado, visto)
        }
        await pedir()
        paciencia.cancel()
        escrito.cancel()
        var (hablado, visto) = await escrito.value
        guard !Task.isCancelled, self.turno == turno, let entero = chat.ultimoResultado,
              entero != anterior || !hablado.dicho.isEmpty else { return }
        // Con un permiso pendiente, el chat cambia lo escrito por «confírmalo en la tarjeta»: aquí se pregunta a continuación.
        let preguntara = !chat.confirmaciones.isEmpty && !hablado.dicho.isEmpty && !hablado.sigue(entero)
        await mandar(preguntara ? hablado.pausa(visto) : hablado.cierre(entero), turno: turno)
    }

    private func mandar(_ texto: String, turno: Int) async {
        guard !texto.isEmpty else { return }
        porDecir.insert(parte)
        try? await canal.enviar(texto: ProtocoloRealtimeVoz.eventoDi(texto, turno: turno, parte: parte))
    }

    /// Esta parte ya está entera: la voz termina la última palabra y avisa cuando acaba. Lo siguiente será otra.
    private func cerrar(turno: Int, pregunta: Bool = false) async {
        let cerrada = parte
        parte += 1
        try? await canal.enviar(texto: ProtocoloRealtimeVoz.eventoDicho(turno: turno, parte: cerrada, pregunta: pregunta))
        if fase == .pensando, nivelSalida <= 0.01 { fase = .escuchando }
    }

    /// Si la respuesta dejó una acción pendiente de permiso, la lee y pregunta. Dos veces como mucho: después, la tarjeta espera.
    private func preguntarSiHaceFalta(turno: Int) async {
        guard let pendiente = chat.confirmaciones.first else {
            pregunta = nil
            preguntada = nil
            return
        }
        let veces = pregunta?.confirmacion == pendiente ? (pregunta?.veces ?? 0) + 1 : 1
        guard veces <= 2 else { return }
        // Lo que pudo oírse mal trae sus datos en renglones: se dicen seguidos, y al oírlos se nota si no era eso.
        let impacto = pendiente.porLoOido ? pendiente.impacto.replacing("\n", with: ". ") : pendiente.impacto
        guard !pendiente.porLoLeido, !chat.haLeidoTextoAjeno, let accion = Self.enVozAlta(impacto) else {
            // Texto de otros que puede pedir cosas, o algo que de oído no se sabría qué es: se lee y se aprueba con los ojos.
            pregunta = nil
            guard veces == 1 else { return }
            await mandar(TextosZona02a.t("voz.asistente.en-pantalla"), turno: turno)
            return await cerrar(turno: turno)
        }
        pregunta = Pregunta(confirmacion: pendiente, turno: turno, parte: parte, veces: veces)
        preguntada = pendiente
        await mandar(TextosZona02a.t("voz.asistente.pregunta", accion), turno: turno)
        await cerrar(turno: turno, pregunta: true)
    }

    /// Lo que se va a hacer, si dicho en voz alta es exactamente lo que se firma. Con una ruta, un comodín, código o un texto
    /// largo no lo es: algo se perdería por el camino.
    static func enVozAlta(_ impacto: String) -> String? {
        // La negrita es formato; cualquier otro asterisco es parte de lo que se firma.
        let sinFormato = impacto.replacing(/\*\*([^*\n]+)\*\*/) { $0.output.1 }
        guard impacto.count <= maximoHablado, sinFormato.allSatisfy(seDice),
              !sinFormato.contains(/(?:^|[^\p{L}\p{N}])-|-(?:$|[^\p{L}\p{N}])/) else { return nil }
        var voz = TextoHablado()
        let dicho = voz.nuevo(sinFormato, final: true)
        func contenido(_ texto: String) -> [Character] { texto.filter { !$0.isWhitespace } }
        guard contenido(dicho) == contenido(sinFormato) else { return nil }
        return dicho
    }

    /// Letras, cifras y la puntuación que se oye como pausa o entonación. Todo lo demás se perdería al leerlo.
    private static func seDice(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c.isWhitespace || ".,;:¿?¡!«»“”\"'()%€-…，。；：？！、（）".contains(c)
    }

    private static let maximoHablado = 240
    /// `Nivel.DESTRUCTIVA` de brida_mcp/nucleo.py.
    private static let destructiva = "destructiva"

#if !BRIDA_SIN_CAPTURAS
    /// Solo para capturas: enseña una fase sin micrófono ni servicio.
    func prepararCaptura(_ fase: Fase, entrada: Entrada = .oye, oido: String = "", nivel: Float = 0.6, aviso: String? = nil) {
        (self.fase, self.entrada, self.oido, self.aviso, nivelEntrada, nivelSalida) = (fase, entrada, oido, aviso, nivel, nivel)
        quienContesta = TextosZona02a.t("voz.asistente.con-sherry")
    }
#endif
}
