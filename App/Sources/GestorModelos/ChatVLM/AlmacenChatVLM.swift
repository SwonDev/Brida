//
//  AlmacenChatVLM.swift — estado del chat: conversaciones, envío, regeneración y métricas
//
//  Habla con el modelo solo a través de `TransporteChat`: la vista no sabe de dónde
//  llega la respuesta, y las métricas salen de los eventos de ese transporte.
//

import Foundation
import Observation
import GestorModelosCore

extension Notification.Name {
    /// Una ventana de Chat escribió, renombró o borró en el historial compartido (misma carpeta
    /// de conversaciones). Las demás ventanas releen el historial al recibirla.
    static let historialConversacionesVLM = Notification.Name("brida.chat.historial.conversaciones")
}

enum FiltroCarpetaConversacionesVLM: Equatable {
    case todas
    case sinCarpeta
    case carpeta(UUID)
}

/// Con qué modo se abre una conversación guardada.
enum ModoAlAbrirChatVLM: Equatable {
    case elSuyo
    case este(HarnessChat?)
}

enum EstadoInteraccionChatVLM: Equatable {
    case inicial
    case cargando
    case listo
    case iniciando
    case enviando
    case detenido
    case aplazado(TextoVivo)
    case ocupado
    case truncado
    /// Brida ha denegado una herramienta (permisos, objetivo prohibido). No es un fallo de red ni del modelo.
    case denegado(TextoVivo)
    case error(TextoVivo)

    var hazActivo: Bool { self == .iniciando || self == .enviando }

    var hazAplazado: Bool {
        if case .aplazado = self { return true }
        return false
    }
}

typealias BuscadorSemanticoHistorialChatVLM = @Sendable (String, String) async throws -> RespuestaBusquedaSemantica
struct ConfirmacionCargaServicioChatVLM: Equatable, Sendable {
    let modeloDestino: String
    let nombreModeloDestino: String
    let modeloADescargar: String?
    let nombreModeloADescargar: String?
    let servicioActivo: Bool
    let estimacionMemoriaGib: Double?

    var mensaje: String {
        let descarga: String
        if let modeloADescargar {
            let nombre = nombreModeloADescargar ?? modeloADescargar
            descarga = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.002", String(describing: (nombre)), String(describing: (modeloADescargar)))
        } else if servicioActivo {
            descarga = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.003")
        } else {
            descarga = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.004")
        }
        let memoria = estimacionMemoriaGib.map(FormatoNumeros.gib) ?? TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.005")
        return TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.006", String(describing: (nombreModeloDestino)), String(describing: (modeloDestino)), String(describing: (descarga)), String(describing: (memoria)))
    }
}

typealias RecuperadorContextoProyectoChatVLM = @Sendable (ContextoChatProyecto, String) async throws -> String?

enum EstadoFuentesProyectoChatVLM: Equatable, Sendable {
    case inactivo
    case recuperadas(Int)
    case sinFuentes(String)
    case error(String)

    var aviso: String? {
        switch self {
        case .inactivo, .recuperadas: nil
        case .sinFuentes(let mensaje), .error(let mensaje): mensaje
        }
    }
}

@Observable
@MainActor
final class AlmacenChatVLM {
    /// Gancho compartido para registrar el uso de un modelo en Recomendados. Lo
    /// fija la app; cada instancia lo usa si no tiene el suyo propio.
    static var alInstalarUsoPorDefecto: ((String?, String) -> Void)?

    /// Llamado al arrancar un turno, con el id del modelo elegido y la clave de
    /// la modalidad. Recomendados solo empareja ids con repo fiable de Hugging
    /// Face; un id de servicio local cuenta solo para la modalidad. Lo inyecta
    /// la app; el almacén no conoce Recomendados.
    var alRegistrarUso: ((String?, String) -> Void)?

    /// Modelo que la puesta en marcha deja elegido para el primer chat. Se
    /// consume al montar el Asistente; nunca se usa en uso normal.
    @MainActor static var modeloInicialPendiente: String?

    private(set) var conversaciones: [ConversacionVLM] = []
    private(set) var carpetas: [CarpetaConversacionesVLM] = []
    private(set) var conversacionActivaID: UUID?
    private(set) var estado: EstadoInteraccionChatVLM = .inicial {
        didSet {
            guard estado != oldValue else { return }
            if case .error = estado {
                erroresConsecutivosHaz += 1
                ultimaSenalHaz = Date.timeIntervalSinceReferenceDate
            } else if estado == .listo, oldValue.hazActivo {
                erroresConsecutivosHaz = 0
                reintentosConsecutivosHaz = 0
                cancelacionesMismaSolicitudHaz = 0
                ultimaSenalHaz = nil
            }
        }
    }
    private(set) var erroresConsecutivosHaz = 0
    private(set) var reintentosConsecutivosHaz = 0
    private(set) var cancelacionesMismaSolicitudHaz = 0
    private(set) var ultimaSenalHaz: TimeInterval?
    var senalesHazBorde: SenalesEstadoHaz {
        SenalesEstadoHaz(reintentosConsecutivos: reintentosConsecutivosHaz,
                         erroresConsecutivos: erroresConsecutivosHaz,
                         cancelacionesMismaSolicitud: cancelacionesMismaSolicitudHaz,
                         aplazado: estado.hazAplazado,
                         ocupado: estado == .ocupado,
                         truncado: estado == .truncado,
                         ultimaSenal: ultimaSenalHaz)
    }
    private var avisoHistorial: TextoVivo?
    /// Lo que se dice una sola vez va a la franja de avisos: `avisoHistorial` se borra con el siguiente cambio.
    @ObservationIgnored private let anunciar: @MainActor (String) -> Void
    var mensajeHistorial: String? { avisoHistorial?.texto }
    private(set) var estadoFuentesProyecto: EstadoFuentesProyectoChatVLM = .inactivo
    var avisoFuentesProyecto: String? { estadoFuentesProyecto.aviso }
    private(set) var servicio: EstadoServicioVLM?
    private(set) var permiteDetenerServicio = false
    private(set) var confirmacionServicioPendiente: ConfirmacionCargaServicioChatVLM?
    private(set) var capturaSimulada = false
    /// Solo para capturas de evidencia del bloque «Razonamiento» desplegado.
    private(set) var desplegarRazonamientoEnCaptura = false
    private(set) var streaming = false
    private(set) var respuestaEnCurso = ""
    private(set) var razonamientoEnCurso = ""
    let biblioteca: BibliotecaPromptsChat
    var bibliotecaPrompts: [PresetChatVLM] { biblioteca.presets }
    var errorBibliotecaPrompts: String? { biblioteca.error }

    var texto = ""
    var adjuntos: [ReferenciaImagenConversacionVLM] = []
    var documentosAdjuntos: [AdjuntoDocumentoConversacionVLM] = []
    private(set) var mensajeEnEdicion: UUID?
    /// La búsqueda en Internet está encendida. Lo decide y lo guarda el servicio, que sin ella no sale a la red.
    private(set) var internetActivo = false
    /// La persona ya ha leído qué se envía y a quién.
    private var internetAvisado = false
    /// Enseña ese aviso antes de encenderla por primera vez.
    var mostrandoAvisoInternet = false
    /// Una búsqueda que espera permiso porque la conversación tiene algo de la persona.
    private(set) var preguntaInternet: PreguntaInternetChatVLM?
    /// Lo que decidió, y para qué texto: con otro texto se vuelve a preguntar.
    private var permisoInternet: (consulta: String, buscar: Bool)?
    /// Lo que se está buscando ahora mismo.
    private(set) var buscandoEnInternet: String?
    /// Lo encontrado para la respuesta en curso.
    private(set) var busquedaEnCurso: BusquedaRespuesta?
    private(set) var errorInternet: String?
    /// Lo que impide enviar los adjuntos tal como están; se dice junto al cuadro y no vacía lo escrito.
    private(set) var avisoAdjunto: String?
    @ObservationIgnored private var preparacionImagenes: (ids: [UUID], uris: [String])?
    @ObservationIgnored private var preparacionLecturas: (ids: [UUID], leidas: [AdjuntoDocumentoConversacionVLM])?
    /// Quien busca; sin él, el chat no ofrece Internet.
    private let buscadorInternet: (any BuscadorInternet)?
    private var textoAntesEdicion: String?
    private var adjuntosAntesEdicion: [ReferenciaImagenConversacionVLM] = []
    private var documentosAntesEdicion: [AdjuntoDocumentoConversacionVLM] = []
    private var ajustesChatNueva: AjustesConversacionChatVLM?
    var modelo: String?
    /// Perfil activo del modelo elegido; la vista lo actualiza desde AlmacenApp.
    var perfilActivo: ParametrosChatPerfil?
    /// Ampliación temporal del límite de tokens tras pulsar «Subir el límite».
    private(set) var limiteTokensSesion: Int?
    var razonamiento: RazonamientoVLM
    var busquedaConversaciones = ""
    private(set) var busquedaPorSignificadoActiva = false
    private(set) var buscandoPorSignificado = false
    private(set) var busquedaPorSignificadoNoDisponible = false
    private var ordenResultadosPorSignificado: [UUID] = []
    var idsResultadosPorSignificadoParaPruebas: [UUID] { ordenResultadosPorSignificado }
    private var consultaBusquedaSemantica: String?
    private var solicitudBusquedaSemantica: UUID?
    var filtroCarpeta: FiltroCarpetaConversacionesVLM = .todas
    /// La hoja del historial se abre desde las pestañas del Asistente, fuera del chat.
    var mostrandoHistorial = false
    var conversacionParaBorrar: UUID?
    var conversacionParaRenombrar: UUID?
    var tituloEdicion = ""
    var carpetaParaBorrar: UUID?
    var carpetaParaRenombrar: UUID?
    var nombreCarpetaEdicion = ""

    /// Lo que ha elegido la persona en esta conversación: `.omp`, con las herramientas de Brida; `nil`, solo conversar. No
    /// cambia porque un turno se conteste sin ellas.
    private(set) var harness: HarnessChat?
    /// La sesión con las herramientas: si está lista, qué modelos sirve y por qué no, si no lo está.
    let herramientas: SesionHerramientasChatVLM
    /// Los programas que las pueden usar en este Mac.
    var harnessesAptos: [HarnessChat] { herramientas.aptos }
    /// Con qué empieza una conversación nueva. Se lee cada vez: se cambia en Ajustes.
    private let modoDeSerie: () -> HarnessChat?
    /// Si el turno en curso, o el último, va con herramientas.
    private(set) var turnoConHerramientas = false
    /// La identidad de la próxima conversación: así su sesión puede estar lista antes de que exista.
    private var proximaConversacion = UUID()
    /// El chat está a la vista: solo entonces se prepara la sesión.
    private var aLaVista = false
    @ObservationIgnored let presencia = PresenciaDeVista()
    /// Hablar con el Asistente de viva voz. Mientras dura, la sesión sigue abierta aunque se vea otra sección.
    @ObservationIgnored private(set) lazy var voz: VozAsistente = {
        let voz = VozAsistente(chat: self)
        // También desde la barra de menús o desde otra sección: al volver al chat está el cuadro de escribir.
        voz.alTerminar = { [weak self] in self?.mostrandoVoz = false }
        return voz
    }()
    /// La persona ha pedido hablar: el cuadro de escribir deja su sitio a la banda de voz.
    var mostrandoVoz = false
    @ObservationIgnored var enVozAlta = false
    /// Lo último que se pidió de viva voz. Puede enviarse cuando ya no se habla: al pulsar «Terminar», o tras contestar a una pregunta.
    @ObservationIgnored var loDicho: String?
    @ObservationIgnored var trasInterrumpir = false
    /// Mientras se habla, contesta Sherry en lugar del modelo elegido.
    @ObservationIgnored var modeloDeVoz: ModeloDeVoz?
    /// Dejó de verse a mitad de una respuesta: la sesión se cierra al terminar.
    private var cierreAplazado = false
    /// Un envío que espera a que las herramientas estén listas.
    private(set) var esperandoHerramientas = false
    /// Los modelos que están ahora en la memoria del Mac; lo mantiene al día la vista.
    var modelosCargados: Set<String> = [] {
        didSet { if modelosCargados != oldValue { calentarHerramientas() } }
    }
    /// Herramientas del turno en curso, en orden. Se vacían al empezar cada respuesta.
    private(set) var herramientasEnCurso: [TrazaHerramientaChat] = []
    @ObservationIgnored private var esperaServidor: Task<Void, Never>?
    @ObservationIgnored private let lectura = LecturaCompartida()
    @ObservationIgnored private var comienzoTurno: TimeInterval = 0
    /// Lo que ha decidido la persona en este turno, por el id de cada petición.
    @ObservationIgnored private var decididas: [String: Bool] = [:]
    /// Lo que se hizo en un turno que se acaba de detener: se guarda con él aunque sus tarjetas ya no valgan.
    @ObservationIgnored private var pasosAlDetener: PasosRespuesta?
    /// Cuál es el turno en curso. Uno que se deja atrás al cambiar de conversación ya no toca lo que se ve.
    @ObservationIgnored private var turno = UUID()
    /// Confirmaciones que el turno ha pedido; la persona decide cada una con su tarjeta.
    private(set) var confirmaciones: [ConfirmacionPendienteAsistente] = []
    /// Mientras se registra lo decidido, su tarjeta no admite otra decisión.
    let decidiendo = AccionesEnVuelo()

    private let transporteDirecto: any TransporteChat
    /// Transporte del turno en curso: `detener()` lo usa sin depender del harness elegido.
    private var transporteEnTurno: (any TransporteChat)?
    private let gestorServicio: (any ServicioModeloVLM)?
    private let repositorio: any RepositorioConversacionesVLM
    /// Personas y memoria. En la app es el almacén compartido; las pruebas inyectan uno temporal.
    let memoriaPersonas: AlmacenMemoriaPersonas
    /// Termina la sesión en la que el Asistente maneja otra app, si hay una.
    private let pararControlMac: @MainActor () async -> Void
    private let buscadorSemanticoHistorial: BuscadorSemanticoHistorialChatVLM
    private let recuperadorContextoProyecto: RecuperadorContextoProyectoChatVLM
    /// Índice de Spotlight que recibe el historial. Se inyecta para probar que
    /// cargar, guardar y borrar lo mantienen al día.
    private let indexadorSpotlight: IndexadorSpotlightBrida
    /// Centro de avisos del historial compartido; se inyecta para probar altas y bajas.
    private let centro: NotificationCenter
    @ObservationIgnored private var proyectos: AlmacenProyectos?
    private var cargado = false
    /// Ya se sabe qué chats hay: hasta entonces, uno que no aparece no es uno que falte.
    var historialLeido: Bool { cargado }
    /// Refresco forzado pedido con un turno en curso: no reemplaza la lista en
    /// ese momento; se aplica al terminar y guardar, cuando el disco ya tiene el
    /// turno final y no se pierde nada.
    private var refrescoForzadoPendiente = false
    /// Aviso de otra ventana que escribe en el mismo historial. El token vive en una caja
    /// `Sendable` para leerlo desde el `deinit` y la notificación sin sacar estado observable
    /// del hilo principal; solo se escribe en el hilo principal.
    @ObservationIgnored private let cajaObservador = CajaObservadorHistorial()
    /// Solo para pruebas: confirma que un aviso recibido con un turno en curso quedó aplazado.
    var refrescoPendienteParaPruebas: Bool { refrescoForzadoPendiente }

    /// Decide las confirmaciones firmadas. Nil si Brida no tiene instalado su servidor de herramientas.
    private let confirmador: ConfirmadorAccionAsistente?
    /// Último motivo por el que no se pudo registrar una decisión de confirmación.
    private(set) var errorConfirmacion: String?
    /// Aviso neutro de una decisión que espera al final de la respuesta en curso.
    private(set) var avisoConfirmacion: String?
    /// Seguimiento de una aprobación que llegó mientras el asistente respondía.
    private var seguimientoPendiente: (mensaje: String, confirmacion: ConfirmacionPendienteAsistente)?
    private enum ContinuacionConfirmacionServicio {
        case enviar
        case seguimiento(String)
        case responder(ConversacionVLM)
    }
    private var continuacionConfirmacionServicio: ContinuacionConfirmacionServicio?
    init(transporte: any TransporteChat = TransporteModeloDirectoVLM(),
         repositorio: any RepositorioConversacionesVLM = DirectorioConversacionesVLM(),
         harnessesAptos: @autoclosure @escaping () -> [HarnessChat] = [],
         modoDeSerie: @escaping () -> HarnessChat? = { nil },
         endpointOpenAIOmp: @autoclosure @escaping () -> String? = nil,
         fichaOmp: @escaping (String) -> ModeloSesionOmp = { ModeloSesionOmp(id: $0) },
         confirmador: ConfirmadorAccionAsistente? = nil,
         servidorMCP: ServidorMCPBrida? = nil,
         servidorDeModelos: SesionHerramientasChatVLM.ServidorDeModelos = .init(),
         transporteHarness: (any TransporteChat)? = nil,
         modelosHarness: [String] = [],
         marcasHarness: Set<MarcaSesionAsistente> = [],
         repositorioBiblioteca: any RepositorioBibliotecaChatVLM = DirectorioBibliotecaChatVLM(),
         buscadorSemanticoHistorial: BuscadorSemanticoHistorialChatVLM? = nil,
         proyectos: AlmacenProyectos? = nil,
         recuperadorContextoProyecto: RecuperadorContextoProyectoChatVLM? = nil,
         indexadorSpotlight: IndexadorSpotlightBrida = .compartido,
         memoriaPersonas: AlmacenMemoriaPersonas = .compartido,
         buscadorInternet: (any BuscadorInternet)? = nil,
         pararControlMac: @escaping @MainActor () async -> Void = { await AlmacenControlMac.compartido.parar() },
         centro: NotificationCenter = .default,
         anunciar: @escaping @MainActor (String) -> Void = { PilaDeshacer.compartida.mostrarAviso($0) }) {
        self.anunciar = anunciar
        self.transporteDirecto = transporte
        defer { OcupacionBrida.compartida.registrar(self) { $0.ocupado ? .respuesta : $0.texto.isEmpty ? nil : .textoSinEnviar } }
        self.gestorServicio = transporte as? any ServicioModeloVLM
        self.repositorio = repositorio
        self.biblioteca = BibliotecaPromptsChat(repositorio: repositorioBiblioteca)
        self.modoDeSerie = modoDeSerie
        let modo = modoDeSerie()
        self.harness = modo
        self.razonamiento = Self.razonamientoDeSerie(modo)
        self.herramientas = SesionHerramientasChatVLM(.init(
            aptos: harnessesAptos, endpoint: endpointOpenAIOmp, servidorDeModelos: servidorDeModelos, ficha: fichaOmp, servidor: servidorMCP,
            inyectado: transporteHarness, modelosInyectados: modelosHarness, marcasInyectadas: marcasHarness))
        self.confirmador = confirmador
        self.buscadorSemanticoHistorial = buscadorSemanticoHistorial ?? { consulta, directorio in
            try await BackendCliente().buscarSemantico(
                consulta: consulta,
                ambitos: ["conversaciones"],
                limite: 50,
                directorioConversaciones: directorio
            )
        }
        self.proyectos = proyectos
        self.recuperadorContextoProyecto = recuperadorContextoProyecto ?? Self.recuperarContextoProyecto
        self.indexadorSpotlight = indexadorSpotlight
        self.memoriaPersonas = memoriaPersonas
        self.pararControlMac = pararControlMac
        self.buscadorInternet = buscadorInternet
        self.centro = centro
        cajaObservador.tokens = [
            centro.addObserver(forName: .historialConversacionesVLM, object: nil, queue: .main) { [weak self] aviso in
                guard let self, (aviso.object as AnyObject?) !== self else { return }
                MainActor.assumeIsolated { self.recibirCambioDeHistorial() }
            },
            // El Asistente ha cambiado los prompts guardados desde fuera de la ventana.
            centro.addObserver(forName: AvisoPersonal.releido, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.cargado else { return }
                    Task { await self.biblioteca.cargar() }
                }
            },
        ]
    }

    deinit {
        cajaObservador.tokens.forEach(centro.removeObserver)
    }

    func vincularProyectos(_ proyectos: AlmacenProyectos) {
        self.proyectos = proyectos
    }

    /// Semilla en memoria para capturas de Proyectos; nunca escribe conversaciones en disco.
    func aplicarConversacionesCapturaProyectos(_ muestra: [ConversacionVLM], modeloActivo: String) {
        conversaciones = muestra
        modelo = modeloActivo
        cargado = true
    }

    func limpiarAvisoFuentesProyecto() {
        estadoFuentesProyecto = .inactivo
    }

    /// Solo devuelve contexto cuando el almacén del proyecto autoriza esta conversación
    /// y la persona ha adjuntado al menos una colección de forma explícita.
    func contextoProyectoParaEnviar(conversacion id: UUID, pregunta: String) async -> String? {
        guard let contexto = proyectos?.contextoAdjuntoParaChat(id),
              !contexto.coleccionesID.isEmpty else {
            estadoFuentesProyecto = .inactivo
            return nil
        }
        do {
            guard let recuperado = try await recuperadorContextoProyecto(contexto, pregunta),
                  !recuperado.isEmpty else {
                estadoFuentesProyecto = .sinFuentes(
                    TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.007", String(describing: (contexto.proyecto)))
                )
                return nil
            }
            estadoFuentesProyecto = .recuperadas(contexto.coleccionesID.count)
            return recuperado
        } catch {
            estadoFuentesProyecto = .error(
                TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.008", String(describing: (contexto.proyecto)))
            )
            return nil
        }
    }

    // MARK: - Con las herramientas de Brida

    /// Lo que piensa el modelo si la persona no elige: con herramientas, lo que traiga de fábrica, que es con lo que mejor
    /// acierta entre ellas; al conversar, nada.
    private static func razonamientoDeSerie(_ modo: HarnessChat?) -> RazonamientoVLM { modo == .omp ? .auto : .off }

    /// Cambia el modo de esta conversación y lo recuerda en ella. La sesión en marcha se cierra: el siguiente turno abre otra.
    func elegirHarness(_ nuevo: HarnessChat?) async {
        guard nuevo != harness else { return }
        cancelarConfirmacionServicio()
        descartarPreguntaInternet()
        dejarDeEsperarAlServidor()
        herramientas.soltar()
        limpiarTurno()
        if razonamiento == Self.razonamientoDeSerie(harness) || nuevo == nil { razonamiento = nuevo == nil ? razonamiento.paraConversar : .auto }
        harness = nuevo
        if var conversacion = conversacionActiva {
            conversacion.harness = nuevo?.rawValue
            conversacion.razonamiento = razonamiento
            _ = guardar(conversacion)
        }
        if nuevo == .omp { await prepararHerramientas(yaMismo: true) }
    }

    /// Los modelos con los que se puede conversar: los que usan herramientas y, detrás, los que solo conversan.
    func modelosValidos() -> [String] {
        let deServicio = servicio?.modelos.map(\.id) ?? []
        guard harness == .omp else { return deServicio }
        return herramientas.modelos + deServicio.filter { !herramientas.modelos.contains($0) }
    }

    /// Las pruebas lo cambian: en una compilación bien hecha siempre se entiende.
    var catalogoSeEntiende = CatalogoHerramientasBrida.seEntiende

    /// Por qué esta conversación contesta ahora sin las herramientas que tiene elegidas. Nada si las usa o si solo conversa.
    var sinHerramientas: MotivoSinHerramientas? {
        guard harness == .omp else { return nil }
        if !catalogoSeEntiende { return .catalogo }
        if let motivo = herramientas.motivo { return motivo }
        if let modelo, !herramientas.modelos.isEmpty, !herramientas.modelos.contains(modelo) { return .modelo }
        return herramientas.estado == .preparando ? .preparando : nil
    }

    /// Las herramientas que la conversación usaría si se enviara algo ahora.
    var usaHerramientas: Bool { harness == .omp && (sinHerramientas == nil || sinHerramientas == .preparando) }

    /// El modelo elegido no ve: de las imágenes solo le llega el texto que se lee en ellas.
    var soloLeeImagenes: Bool { usaHerramientas && modelo.map { !herramientas.ve($0) } ?? false }

    /// La vista del chat se abre: deja la sesión lista. No carga el modelo.
    func abrirHerramientas() async {
        aLaVista = true
        cierreAplazado = false
        await prepararHerramientas()
    }

    /// `yaMismo` la prepara aunque el chat no esté a la vista: la persona lo ha pedido.
    func prepararHerramientas(yaMismo: Bool = false) async {
        guard harness == .omp, aLaVista || yaMismo, !capturaSimulada, !ModoSeguro.activoGlobal else { return }
        await herramientas.preparar { [weak self] in self?.peticionHerramientas() }
        calentarHerramientas()
        recuperarHerramientas()
    }

    /// El servidor de modelos no contesta. Volverá solo —se está reiniciando o actualizando—, y el Asistente con él: sin que nadie
    /// pulse nada, y lo que se esté escribiendo se queda como está.
    private func recuperarHerramientas() {
        guard herramientas.motivo == .sinModelos, aLaVista, esperaServidor == nil else { return }
        esperaServidor = Task { [weak self, herramientas] in
            let vuelve = await herramientas.vuelveElServidor()
            guard let self, !Task.isCancelled else { return }
            esperaServidor = nil
            if vuelve { await prepararHerramientas() }
        }
    }

    private func dejarDeEsperarAlServidor() {
        esperaServidor?.cancel()
        esperaServidor = nil
    }

    /// Empezó a escribir con la sesión cerrada por falta de uso: que esté lista cuando envíe.
    func alEscribir() {
        guard harness == .omp, aLaVista, !ocupado, herramientas.estado == .sinPreparar else { return }
        Task { await prepararHerramientas() }
    }

    private func calentarHerramientas() {
        guard harness == .omp, !ocupado, let modelo, modelosCargados.contains(modelo) else { return }
        Task { await herramientas.calentar(modelo: modelo, razonamiento: razonamiento) }
    }

    func peticionHerramientas(_ conversacion: ConversacionVLM? = nil) -> PeticionSesionHerramientas? {
        guard let modelo = conversacion?.modelo ?? modelo ?? herramientas.modelos.first else { return nil }
        let actual = conversacion ?? conversacionActiva
        let id = actual?.id ?? proximaConversacion
        let propios = actual?.ajustesChat ?? ajustesChatActuales
        let instrucciones = actual.map { ajustesParaEnvio($0).systemPrompt } ?? ajustesChatActuales.systemPrompt
        // A Sherry se le dice una vez, al principio: detrás de cada mensaje obligaría a releerlo antes de contestar.
        let hablada = modeloDeVoz.map { _ in TextosZona02a.t("voz.asistente.indicacion.sherry") }
        return PeticionSesionHerramientas(
            conversacion: id, modelo: modeloDeVoz?.id ?? modelo, herramientas: herramientasPersonaParaSesion(id),
            ajustes: AjustesSesionOmp(instrucciones: [instrucciones, hablada].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n\n"),
                                      maxTokens: limiteTokensSesion ?? propios.maxTokens, muestreo: muestreoPropio(propios)),
            marcas: actual.map(marcas) ?? [], empezada: (actual?.mensajes.count ?? 0) > 1, hablada: modeloDeVoz)
    }

    /// Deja leídas las indicaciones y las herramientas antes de escuchar, para que la primera respuesta no espere a eso.
    func herramientasDeVozListas(_ modelo: ModeloDeVoz) async {
        guard harness == .omp, !ocupado else { return }
        await herramientas.calentar(modelo: modelo.id, razonamiento: .auto)
    }

    private func marcas(_ conversacion: ConversacionVLM) -> Set<MarcaSesionAsistente> {
        var marcas: Set<MarcaSesionAsistente> = []
        if haLeidoDeFuera(conversacion) { marcas.insert(.deFuera) }
        // Manda cómo se pidió, no si aún se está hablando. Lo que envía el chat por su cuenta sigue a lo que pidió la persona.
        if enVozAlta || conversacion.mensajes.last(where: { $0.rol == .usuario && $0.visibleEnChat })?.dicho == true { marcas.insert(.vivaVoz) }
        if hayAlgoPrivado(en: conversacion) { marcas.insert(.privado) }
        return marcas
    }

    /// La temperatura y el top-p, si la persona los ha tocado en el chat o en el perfil del modelo.
    private func muestreoPropio(_ ajustes: AjustesConversacionChatVLM) -> MuestreoSesionOmp? {
        let deSerie = AjustesConversacionChatVLM(perfil: perfilActivo)
        // Lo recomendado y lo medido lo pone Brida.
        let deLaPersona = perfilActivo.map { !["recomendado", "medido"].contains($0.origen) } ?? false
        guard deLaPersona || ajustes.temperature != deSerie.temperature || ajustes.topP != deSerie.topP else { return nil }
        return MuestreoSesionOmp(temperatura: ajustes.temperature, topP: ajustes.topP)
    }

    /// Decide si el turno va con herramientas. Si aún se están preparando, las espera un momento: suele bastar, y contestar
    /// sin ellas a quien pregunta por su Mac no le sirve.
    /// Falso si mientras tanto se pasó a otra conversación: lo que se iba a enviar no es de esa.
    private func decidirHerramientas() async -> Bool {
        turnoConHerramientas = false
        guard harness == .omp else { return true }
        let conversacion = conversacionActivaID, nueva = proximaConversacion
        esperandoHerramientas = true
        defer { esperandoHerramientas = false }
        if herramientas.estado != .listas, !capturaSimulada {
            await herramientas.prepararConPaciencia { [weak self] in self?.peticionHerramientas() }
        }
        // El modo también pudo cambiar durante la espera: manda el de ahora.
        turnoConHerramientas = harness == .omp && herramientas.estado == .listas && sinHerramientas == nil
        return conversacionActivaID == conversacion && proximaConversacion == nueva
    }

    /// Transporte del turno. Para pasar de conversar a las herramientas se suelta antes el modelo que cargó el otro servicio:
    /// los dos a la vez podrían no caber.
    private func transporteParaTurno(_ conversacion: ConversacionVLM) async throws -> any TransporteChat {
        guard turnoConHerramientas, let peticion = peticionHerramientas(conversacion) else { return transporteDirecto }
        if permiteDetenerServicio, !capturaSimulada, let gestorServicio {
            permiteDetenerServicio = false
            servicio = try? await gestorServicio.pararServicio()
        }
        return try await herramientas.transporte(peticion)
    }

    /// Herramientas de la persona asignada a la conversación, en orden de catálogo. `nil`
    /// si la conversación no tiene persona: la sesión conserva el catálogo completo.
    func herramientasPersonaParaSesion(_ conversacion: UUID) -> [String]? {
        guard let personaID = conversaciones.first(where: { $0.id == conversacion })?.personaID,
              let persona = memoriaPersonas.persona(id: personaID) else { return nil }
        return CatalogoHerramientasBrida.nombres.filter { persona.herramientas.contains($0) }
    }

    /// Vacía lo que pertenece al turno o a la conversación actual: tarjetas, herramientas, avisos y seguimiento.
    private func limpiarTurno() {
        // Sin su tarjeta ya no se pueden aprobar, y en el servidor ocuparían minutos el sitio de la siguiente petición.
        if let confirmador, !confirmaciones.isEmpty {
            let retiradas = confirmaciones
            Task { for una in retiradas { _ = try? await confirmador.decidir(una, aprobada: false) } }
        }
        herramientasEnCurso = []
        confirmaciones = []
        errorConfirmacion = nil
        avisoConfirmacion = nil
        seguimientoPendiente = nil
    }

    var conversacionActiva: ConversacionVLM? {
        guard let conversacionActivaID else { return nil }
        return conversaciones.first { $0.id == conversacionActivaID }
    }

    /// Ajustes que se muestran y se envían. Con una conversación activa mandan sus propios ajustes:
    /// nunca los de otra conversación que estuviera abierta antes (`ajustesChatNueva` solo aplica sin chat).
    var ajustesChatActuales: AjustesConversacionChatVLM {
        let base: AjustesConversacionChatVLM
        if let conversacion = conversacionActiva {
            base = conversacion.ajustesChat ?? AjustesConversacionChatVLM(perfil: perfilActivo)
        } else {
            base = ajustesChatNueva ?? AjustesConversacionChatVLM(perfil: perfilActivo)
        }
        return base.normalizados
    }

    func actualizarAjustesChat(_ nuevos: AjustesConversacionChatVLM) {
        let validados = AjustesConversacionChatVLM(systemPrompt: nuevos.systemPrompt,
                                                    temperature: nuevos.temperature,
                                                    topP: nuevos.topP, maxTokens: nuevos.maxTokens)
        guard var conversacion = conversacionActiva else {
            ajustesChatNueva = validados
            return
        }
        conversacion.ajustesChat = validados
        conversacion.actualizada = .now
        _ = guardar(conversacion)
    }

    /// Aplica una persona al chat activo. Si la persona fija un modelo, lo elige; si no está
    /// instalado, no cambia nada y lo dice.
    @discardableResult
    func aplicarPersona(_ id: UUID?, modelosDisponibles: [String]) -> Bool {
        guard var conversacion = conversacionActiva else { return false }
        let memoria = memoriaPersonas
        if let persona = memoria.persona(id: id), let modeloPersona = persona.modelo {
            guard modelosDisponibles.contains(modeloPersona) else {
                estado = .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.012", String(describing: (persona.nombre)), String(describing: (modeloPersona)))))
                return false
            }
            modelo = modeloPersona
            // Sin esto el modelo solo vive en memoria: al cambiar de chat o reabrir la app, `abrir`
            // restauraría el de la conversación y la persona quedaría sin su modelo.
            conversacion.modelo = modeloPersona
        }
        conversacion.personaID = memoria.persona(id: id)?.id
        conversacion.actualizada = .now
        return guardar(conversacion)
    }

    /// Activa o desactiva la memoria explícita en el chat activo.
    func actualizarMemoriaActiva(_ activa: Bool) {
        guard var conversacion = conversacionActiva else { return }
        conversacion.memoriaActiva = activa
        conversacion.actualizada = .now
        _ = guardar(conversacion)
    }

    /// Guarda el texto de un mensaje como dato de la memoria. Solo lo llama el botón «Recordar».
    @discardableResult
    func recordarMensaje(_ mensajeID: UUID) -> Bool {
        guard let conversacion = conversacionActiva,
              let mensaje = conversacion.mensajes.first(where: { $0.id == mensajeID }) else { return false }
        let origen = OrigenHechoChat.desde(conversacion: conversacion, mensaje: mensaje)
        let memoria = memoriaPersonas
        do {
            if haLeidoDeFuera(conversacion) { try ProcedenciaTextos.vigente?.anotar([mensaje.texto]) }
        } catch {
            estado = .error(TextoVivo(Self.texto(error)))
            return false
        }
        guard memoria.recordar(mensaje.texto, origen: origen) else {
            let motivo = memoria.error
            estado = .error(TextoVivo(motivo ?? TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.013")))
            return false
        }
        return true
    }

    /// Ajustes que viajan en la solicitud. El mensaje de sistema lleva la persona del chat y, si su
    /// memoria está activa, los datos guardados.
    private func ajustesParaEnvio(_ conversacion: ConversacionVLM) -> AjustesConversacionChatVLM {
        var ajustes = (conversacion.ajustesChat ?? AjustesConversacionChatVLM(perfil: perfilActivo)).normalizados
        let memoria = memoriaPersonas
        ajustes.systemPrompt = ComponerSistemaAsistente.componer(
            instrucciones: ajustes.systemPrompt,
            persona: memoria.persona(id: conversacion.personaID),
            hechos: memoria.hechos,
            memoriaActiva: conversacion.memoriaActiva
        )
        return ajustes
    }

    func guardarPresetChat(nombre: String, instruccion: String, ajustes: AjustesConversacionChatVLM) -> Bool {
        biblioteca.guardar(nombre: nombre, instruccion: instruccion, ajustes: ajustes)
    }

    func borrarPresetChat(_ id: UUID) {
        biblioteca.borrar(id)
    }

    func aplicarPresetChat(_ preset: PresetChatVLM) {
        // «/nombre» se sustituye; lo que ya se había escrito se queda delante.
        texto = texto.hasPrefix("/") || texto.allSatisfy(\.isWhitespace) ? preset.instruccion : "\(texto)\n\n\(preset.instruccion)"
        actualizarAjustesChat(preset.ajustes)
        biblioteca.limpiarError()
    }

    func limpiarErrorBibliotecaPrompts() {
        biblioteca.limpiarError()
    }

    var conversacionesFiltradas: [ConversacionVLM] {
        let enCarpeta = conversaciones.filter { conversacion in
            switch filtroCarpeta {
            case .todas: return true
            case .sinCarpeta: return conversacion.carpetaID == nil
            case .carpeta(let id): return conversacion.carpetaID == id
            }
        }
        let consulta = busquedaConversaciones.trimmingCharacters(in: .whitespacesAndNewlines)
        if busquedaPorSignificadoActiva && !busquedaPorSignificadoNoDisponible {
            let porID = Dictionary(uniqueKeysWithValues: enCarpeta.map { ($0.id, $0) })
            return ordenResultadosPorSignificado.compactMap { porID[$0] }
        }
        guard !consulta.isEmpty else { return enCarpeta }
        return enCarpeta.filter { conversacion in
            conversacion.titulo.localizedStandardContains(consulta)
                || conversacion.etiquetas.contains { $0.localizedStandardContains(consulta) }
                || conversacion.mensajes.contains { mensaje in
                    guard mensaje.visibleEnChat else { return false }
                    return mensaje.texto.localizedStandardContains(consulta)
                        || (mensaje.razonamiento?.localizedStandardContains(consulta) ?? false)
                        || mensaje.imagenes.contains { $0.nombre.localizedStandardContains(consulta) }
                        || mensaje.documentos.contains {
                            $0.nombre.localizedStandardContains(consulta)
                                || $0.contenido.localizedStandardContains(consulta)
                        }
                }
        }
    }

    func cambiarConsultaHistorial() {
        let consultaActual = busquedaConversaciones.trimmingCharacters(in: .whitespacesAndNewlines)
        guard consultaBusquedaSemantica != consultaActual else { return }
        solicitudBusquedaSemantica = nil
        busquedaPorSignificadoActiva = false
        buscandoPorSignificado = false
        busquedaPorSignificadoNoDisponible = false
        ordenResultadosPorSignificado = []
        consultaBusquedaSemantica = nil
        registrarDiagnosticoCapturaSemantica(modo: "consulta modificada")
    }

    func buscarConversacionesPorSignificado() async {
        let consulta = busquedaConversaciones.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !consulta.isEmpty else { return }
        let solicitud = UUID()
        solicitudBusquedaSemantica = solicitud
        consultaBusquedaSemantica = consulta
        busquedaPorSignificadoActiva = true
        busquedaPorSignificadoNoDisponible = false
        ordenResultadosPorSignificado = []
        guard let directorio = repositorio.directorioBusquedaSemantica?.path else {
            busquedaPorSignificadoNoDisponible = true
            return
        }
        buscandoPorSignificado = true
        var modoDiagnostico = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.016")
        defer {
            if solicitudBusquedaSemantica == solicitud {
                buscandoPorSignificado = false
                registrarDiagnosticoCapturaSemantica(modo: modoDiagnostico)
            }
        }
        do {
            let respuesta = try await buscadorSemanticoHistorial(consulta, directorio)
            guard solicitudBusquedaSemantica == solicitud,
                  consulta == busquedaConversaciones.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            modoDiagnostico = respuesta.modo
            guard respuesta.error == .ninguno, respuesta.modo == "semantico" else {
                busquedaPorSignificadoNoDisponible = true
                return
            }
            let idsVigentes = Set(conversaciones.map(\.id))
            var vistos = Set<UUID>()
            ordenResultadosPorSignificado = respuesta.resultados.compactMap { UUID(uuidString: $0.id) }
                .filter { idsVigentes.contains($0) && vistos.insert($0).inserted }
        } catch {
            guard solicitudBusquedaSemantica == solicitud,
                  consulta == busquedaConversaciones.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            modoDiagnostico = "error"
            busquedaPorSignificadoNoDisponible = true
        }
    }

    /// Evidencia privada de la captura semántica; nunca guarda la consulta ni los mensajes.
    private func registrarDiagnosticoCapturaSemantica(modo: String) {
        guard ArgumentosCaptura.historialChat() == "resultados-semanticos",
              let directorio = repositorio.directorioBusquedaSemantica?.path else { return }
        let idsLocales = Set(conversaciones.map(\.id))
        let datos: [String: Any] = [
            "modo": modo,
            "busqueda_activa": busquedaPorSignificadoActiva,
            "consulta_caracteres": busquedaConversaciones.count,
            "buscando": buscandoPorSignificado,
            "resultados_backend": ordenResultadosPorSignificado.count,
            "coincidencias_locales": ordenResultadosPorSignificado.filter { idsLocales.contains($0) }.count,
            "resultados_visibles": conversacionesFiltradas.count,
            "no_disponible": busquedaPorSignificadoNoDisponible,
        ]
        guard JSONSerialization.isValidJSONObject(datos),
              let json = try? JSONSerialization.data(withJSONObject: datos, options: [.sortedKeys]) else { return }
        let url = URL(fileURLWithPath: directorio, isDirectory: true)
            .appendingPathComponent(".g3-captura-semantica.json")
        try? json.write(to: url, options: .atomic)
    }

    var ocupado: Bool {
        estado == .cargando || estado == .iniciando || estado == .enviando || esperandoHerramientas
    }

    /// Cuántas pantallas esperan ahora mismo a la lectura inicial en marcha. Lo miran las pruebas.
    var lecturasEsperando: Int { lectura.esperando }

    /// `forzar` vuelve a leer el disco aunque el historial ya esté cargado: lo
    /// necesitan las acciones que escriben conversaciones desde fuera del chat,
    /// como duplicar un proyecto con sus chats.
    func cargar(forzar: Bool = false) async {
        if forzar, estado == .enviando {
            refrescoForzadoPendiente = true
            return
        }
        guard forzar || !cargado else { return await lectura.esperar() }
        cargado = true
        estado = .cargando
        recargarHistorialDesdeDisco()
        estrenarProcedencia()
        Task { await biblioteca.cargar() }
        await lectura.lanzar { [self] in
            await leerInternet()
            await actualizarServicio()
        }
        if refrescoForzadoPendiente, !ocupado {
            refrescoForzadoPendiente = false
            recargarHistorialDesdeDisco()
        }
    }

    /// Otra ventana de Chat escribió, renombró o borró una conversación en el mismo historial.
    /// Mientras hay un turno en curso no se reemplaza la lista: se aplaza al terminar y guardar,
    /// cuando el disco ya tiene la conversación final.
    private func recibirCambioDeHistorial() {
        guard cargado else { return }
        if ocupado {
            refrescoForzadoPendiente = true
            return
        }
        recargarHistorialDesdeDisco()
        // Si la conversación abierta la borró otra ventana, no queda un fantasma activo.
        if let activa = conversacionActivaID,
           !conversaciones.contains(where: { $0.id == activa }) {
            conversacionActivaID = nil
        }
    }

    /// Avisa a las demás ventanas después de escribir en el historial compartido.
    private func anunciarCambioDeHistorial() {
        centro.post(name: .historialConversacionesVLM, object: self)
    }

    /// Lee historial y carpetas del disco y republica el historial en
    /// Spotlight. No toca el estado del turno ni del servicio.
    private func recargarHistorialDesdeDisco() {
        var copias: [URL] = []
        /// Si algo está dañado, lo guarda aparte y lee el resto.
        func leyendo<Valor>(_ leer: () throws -> Valor) throws -> Valor {
            do { return try leer() } catch let error as ErrorRepositorioConversacionesVLM {
                let apartadas = try repositorio.apartarIlegibles(deOtraVersion: false)
                guard !apartadas.isEmpty else { throw error }
                copias += apartadas
                return try leer()
            }
        }
        do {
            let anotadas = Set(conversaciones.filter(\.leyoDeFuera).map(\.id))
            var leidas = try leyendo(repositorio.cargar)
            for indice in leidas.indices where anotadas.contains(leidas[indice].id) { leidas[indice].leyoDeFuera = true }
            conversaciones = OrdenConversacionesChatVLM.ordenadas(leidas)
            avisoHistorial = nil
            let conversacionesSpotlight = conversaciones
            Task {
                await indexadorSpotlight.actualizarChats(conversacionesSpotlight)
            }
        } catch {
            conversaciones = []
            avisoHistorial = TextoVivo(Self.texto(error))
        }
        do {
            carpetas = try leyendo(repositorio.cargarCarpetas)
        } catch {
            carpetas = []
            avisoHistorial = avisoHistorial ?? TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.018", String(describing: (Self.texto(error)))))
        }
        if !copias.isEmpty { anunciar(ArchivoApartado.aviso(copias)) }
    }

    /// Vuelve a leer el estado real del servicio. La insignia nunca queda
    /// bloqueada en «activo» si el backend se ha parado mientras la app seguía
    /// abierta: al enviar se carga otra vez bajo demanda.
    func actualizarServicio() async {
        guard let gestorServicio else {
            servicio = nil
            permiteDetenerServicio = false
            if estado == .cargando { estado = .listo }
            return
        }
        do {
            let actual = try await gestorServicio.estadoServicio()
            servicio = actual
            permiteDetenerServicio = actual.estado == "activo"
            // `cargar()` llega con estado .cargando: esa lectura también debe
            // fijar el servicio. Solo se respeta una operación ya en curso.
            // Un resultado terminal del turno (cancelado, denegado, truncado) no se borra al releer el servicio.
            switch estado {
            case .enviando, .iniciando, .detenido, .denegado, .truncado: return
            default: break
            }
            if actual.estado == "aplazado" {
                estado = .aplazado(TextoVivo(actual.aplazadoMotivo ?? TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.019")))
            } else {
                estado = .listo
            }
            // El servicio solo dice con cuál se conversa sin herramientas; con ellas, el modelo elegido no se toca.
            if let modeloActivo = actual.modelo, actual.estado == "activo", harness == nil || modelo == nil { modelo = modeloActivo }
            // Con un solo modelo instalado no hay nada que elegir.
            if modelo == nil, actual.modelos.count == 1 { modelo = actual.modelos[0].id }
        } catch {
            estado = .error(TextoVivo(Self.texto(error)))
        }
    }

    /// Deja elegido un modelo útil al entrar a conversar. La persona puede cambiarlo.
    func elegirModeloSiFalta(cargados: Set<String>) {
        guard modelo == nil, let servicio else { return }
        // Con las herramientas elegidas, antes uno que las pueda usar.
        let conHerramientas = harness == .omp ? herramientas.modelos : []
        modelo = EleccionModelo.preferido(conHerramientas.isEmpty ? servicio.modelos.map(\.id) : conHerramientas, cargados: cargados,
                                          ultimo: conversaciones.compactMap(\.modelo).first,
                                          predeterminado: servicio.defecto)
    }

    /// Carga el modelo elegido desde «Chatear». Si no hay otro modelo activo que descargar, la propia acción de
    /// Chatear autoriza la carga. Si habría que sustituir el activo, no se carga aquí: el primer envío pide la
    /// confirmación de siempre. Devuelve `true` solo si el servicio sirve ya el modelo pedido; así quien llama
    /// no dice «cargado» en vano.
    @discardableResult
    func cargarModeloElegido(_ id: String) async -> Bool {
        if harness == .omp {
            await prepararHerramientas(yaMismo: true)
            if usaHerramientas, herramientas.estado == .listas {
                // Con otro encendido, el servidor lo apagaría para hacer sitio: eso lo decide la persona al enviar.
                guard modelosCargados.subtracting([id]).isEmpty else { return false }
                return await herramientas.calentar(modelo: id, razonamiento: razonamiento)
            }
        }
        guard gestorServicio != nil else { return false }
        do {
            // El servicio ya sirve el modelo pedido: no hay nada que cargar, aunque quede una confirmación vieja.
            if try await prepararServicio(modelo: id) { return true }
            guard let pendiente = confirmacionServicioPendiente else { return false }
            guard pendiente.modeloADescargar == nil else {
                cancelarConfirmacionServicio()
                return false
            }
            // La segunda preparación puede volver a pedir confirmación si la solicitud ha cambiado: ese
            // resultado es el real, y quien llama lo muestra en vez de decir «listo».
            return try await prepararServicio(modelo: id, autorizacion: pendiente)
        } catch let error as ErrorChatVLM {
            estado = Self.estado(error)
            return false
        } catch {
            estado = .error(TextoVivo(Self.texto(error)))
            return false
        }
    }

    func nuevaConversacion() {
        dejarTurno()
        cancelarConfirmacionServicio()
        descartarPreguntaInternet()
        cancelarEdicion()
        estadoFuentesProyecto = .inactivo
        conversacionActivaID = nil
        texto = ""
        adjuntos = []
        documentosAdjuntos = []
        ajustesChatNueva = nil
        harness = modoDeSerie()
        razonamiento = Self.razonamientoDeSerie(harness)
        proximaConversacion = UUID()
        estado = .listo
        limpiarProgreso()
        limpiarTurno()
        cambiarDeSesion()
    }

    /// La conversación es otra: la sesión anterior se cierra y se prepara la suya.
    private func cambiarDeSesion() {
        herramientas.soltar()
        Task { await prepararHerramientas() }
    }

    func limpiarMensajeHistorial() {
        avisoHistorial = nil
    }

    private func limpiarProgreso() {
        streaming = false
        busquedaEnCurso = nil
        respuestaEnCurso = ""
        razonamientoEnCurso = ""
    }

    /// Vuelve con el modo con el que se quedó, salvo que quien la abre pida otro.
    func abrir(_ id: UUID, mantenerModeloActivo: Bool = false, modo: ModoAlAbrirChatVLM = .elSuyo) {
        guard conversaciones.contains(where: { $0.id == id }) else { return }
        // Abrir la que se está contestando es volver a ella, no cortarla.
        if id == conversacionActivaID, tareaEnvio != nil { return }
        dejarTurno()
        guard let conversacion = conversaciones.first(where: { $0.id == id }) else { return }
        cancelarConfirmacionServicio()
        descartarPreguntaInternet()
        cancelarEdicion()
        estadoFuentesProyecto = .inactivo
        let modeloAnterior = modelo
        conversacionActivaID = id
        harness = switch modo {
        case .elSuyo: conversacion.harness.flatMap(HarnessChat.init(rawValue:))
        case let .este(pedido): pedido
        }
        modelo = mantenerModeloActivo ? modeloAnterior ?? conversacion.modelo : conversacion.modelo
        razonamiento = conversacion.razonamiento
        ajustesChatNueva = conversacion.ajustesChat
        texto = ""
        adjuntos = []
        documentosAdjuntos = []
        estado = .listo
        limpiarProgreso()
        limpiarTurno()
        cambiarDeSesion()
    }

    @discardableResult
    func crearCarpeta(_ valor: String) -> Bool {
        guard let nombre = CarpetaConversacionesVLM.nombreNormalizado(valor) else {
            avisoHistorial = TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.020"))
            return false
        }
        guard !carpetas.contains(where: { Self.claveNombre($0.nombre) == Self.claveNombre(nombre) }) else {
            avisoHistorial = TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.021"))
            return false
        }
        return persistirCarpetas(carpetas + [CarpetaConversacionesVLM(nombre: nombre)])
    }

    func pedirRenombradoCarpeta(_ id: UUID) {
        guard let carpeta = carpetas.first(where: { $0.id == id }) else { return }
        carpetaParaRenombrar = id
        nombreCarpetaEdicion = carpeta.nombre
    }

    @discardableResult
    func renombrarCarpetaConfirmado() -> Bool {
        guard let id = carpetaParaRenombrar,
              let indice = carpetas.firstIndex(where: { $0.id == id }),
              let nombre = CarpetaConversacionesVLM.nombreNormalizado(nombreCarpetaEdicion) else {
            avisoHistorial = TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.022"))
            return false
        }
        guard !carpetas.contains(where: { $0.id != id && Self.claveNombre($0.nombre) == Self.claveNombre(nombre) }) else {
            avisoHistorial = TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.099"))
            return false
        }
        var actualizadas = carpetas
        actualizadas[indice].nombre = nombre
        actualizadas[indice].actualizada = .now
        guard persistirCarpetas(actualizadas) else { return false }
        carpetaParaRenombrar = nil
        nombreCarpetaEdicion = ""
        return true
    }

    func pedirBorradoCarpeta(_ id: UUID) {
        guard carpetas.contains(where: { $0.id == id }) else { return }
        carpetaParaBorrar = id
    }

    /// Quita solo la carpeta. Sus conversaciones se conservan en «Sin carpeta».
    func borrarCarpetaConfirmado(_ id: UUID? = nil) {
        guard let id = id ?? carpetaParaBorrar,
              carpetas.contains(where: { $0.id == id }) else { return }
        for var conversacion in conversaciones where conversacion.carpetaID == id {
            conversacion.carpetaID = nil
            guard guardar(conversacion) else { return }
        }
        guard persistirCarpetas(carpetas.filter { $0.id != id }) else { return }
        if filtroCarpeta == .carpeta(id) { filtroCarpeta = .todas }
        carpetaParaBorrar = nil
    }

    func moverConversacion(id: UUID, a carpetaID: UUID?) {
        guard let indice = conversaciones.firstIndex(where: { $0.id == id }) else { return }
        if let carpetaID, !carpetas.contains(where: { $0.id == carpetaID }) {
            avisoHistorial = TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.023"))
            return
        }
        guard conversaciones[indice].carpetaID != carpetaID else { return }
        var conversacion = conversaciones[indice]
        conversacion.carpetaID = carpetaID
        _ = guardar(conversacion)
    }

    /// Importa un paquete validado como nuevas conversaciones. Los identificadores se regeneran
    /// para no sustituir datos locales y las imágenes quedan como referencias no disponibles.
    @discardableResult
    func importarJSON(_ datos: Data) -> Bool {
        do {
            let documento = try ExportadorHistorialChatVLM.decodificar(datos)
            let carpetasPrevias = carpetas
            var carpetasDestino = carpetasPrevias
            var carpetaID: UUID?
            if let nombre = documento.carpetaNombre {
                if let existente = carpetasDestino.first(where: { Self.claveNombre($0.nombre) == Self.claveNombre(nombre) }) {
                    carpetaID = existente.id
                } else {
                    let nueva = CarpetaConversacionesVLM(nombre: nombre)
                    carpetasDestino.append(nueva)
                    carpetaID = nueva.id
                }
            }

            let nuevas = ExportadorHistorialChatVLM.conversacionesImportadas(desde: documento, carpetaID: carpetaID)
            var escritos: [UUID] = []
            do {
                if carpetasDestino != carpetasPrevias {
                    try repositorio.guardarCarpetas(carpetasDestino)
                }
                for conversacion in nuevas {
                    try repositorio.guardar(conversacion)
                    escritos.append(conversacion.id)
                }
            } catch {
                for id in escritos { try? repositorio.borrar(id: id) }
                if carpetasDestino != carpetasPrevias { try? repositorio.guardarCarpetas(carpetasPrevias) }
                avisoHistorial = TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.024", String(describing: (Self.texto(error)))))
                return false
            }

            carpetas = carpetasDestino
            conversaciones = OrdenConversacionesChatVLM.ordenadas(conversaciones + nuevas)
            filtroCarpeta = carpetaID.map(FiltroCarpetaConversacionesVLM.carpeta) ?? .sinCarpeta
            busquedaConversaciones = ""
            let cuantas = nuevas.count
            avisoHistorial = TextoVivo(cuantas == 0
                ? TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.025")
                : TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.026", String(describing: cuantas)))
            anunciarCambioDeHistorial()
            return true
        } catch let error as ErrorExportacionHistorialVLM {
            avisoHistorial = TextoVivo(Self.textoExportacion(error))
            return false
        } catch {
            avisoHistorial = TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.100", String(describing: (Self.texto(error)))))
            return false
        }
    }

    private static func textoExportacion(_ error: ErrorExportacionHistorialVLM) -> String {
        switch error {
        case .documentoDemasiadoGrande: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.001", FormatoNumeros.bytes(ExportadorHistorialChatVLM.limiteDocumento))
        case .tipoNoCompatible: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.027")
        case .versionNoCompatible: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.028")
        case .camposPrivadosNoPermitidos: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.029")
        case .documentoInvalido: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.030")
        }
    }

    private func persistirCarpetas(_ nuevas: [CarpetaConversacionesVLM]) -> Bool {
        do {
            try repositorio.guardarCarpetas(nuevas)
            carpetas = nuevas
            avisoHistorial = nil
            anunciarCambioDeHistorial()
            return true
        } catch {
            avisoHistorial = TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.031", String(describing: (Self.texto(error)))))
            return false
        }
    }

    private static func claveNombre(_ nombre: String) -> String {
        nombre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    func alternarFijacion(_ id: UUID) {
        guard var conversacion = conversaciones.first(where: { $0.id == id }) else { return }
        conversacion.alternarFijacion()
        _ = guardar(conversacion)
    }

    func pedirRenombrado(_ id: UUID) {
        guard let conversacion = conversaciones.first(where: { $0.id == id }) else { return }
        conversacionParaRenombrar = id
        tituloEdicion = conversacion.titulo
    }

    func renombrarConfirmado() {
        guard let id = conversacionParaRenombrar,
              let indice = conversaciones.firstIndex(where: { $0.id == id }) else { return }
        var conversacion = conversaciones[indice]
        guard conversacion.renombrar(tituloEdicion), guardar(conversacion) else { return }
        conversacionParaRenombrar = nil
        tituloEdicion = ""
    }

    func borrarConfirmado() {
        guard let id = conversacionParaBorrar else { return }
        do {
            try repositorio.borrar(id: id)
            conversaciones.removeAll { $0.id == id }
            indexadorSpotlight.desindexarChat(id)
            ordenResultadosPorSignificado.removeAll { $0 == id }
            if conversacionActivaID == id { nuevaConversacion() }
            avisoHistorial = nil
            anunciarCambioDeHistorial()
        } catch {
            avisoHistorial = TextoVivo(Self.texto(error))
        }
        conversacionParaBorrar = nil
    }

    func agregarAdjuntos(_ nuevos: [ReferenciaImagenConversacionVLM]) {
        let espacios = max(0, 4 - adjuntos.count - documentosAdjuntos.count)
        adjuntos.append(contentsOf: nuevos.prefix(espacios))
    }

    func agregarDocumentos(_ nuevos: [AdjuntoDocumentoConversacionVLM]) {
        let espacios = max(0, 4 - adjuntos.count - documentosAdjuntos.count)
        documentosAdjuntos.append(contentsOf: nuevos.prefix(espacios))
    }

    func quitarAdjunto(_ id: UUID) {
        adjuntos.removeAll { $0.id == id }
        avisoAdjunto = nil
    }

    func quitarDocumento(_ id: UUID) {
        documentosAdjuntos.removeAll { $0.id == id }
        avisoAdjunto = nil
    }

    func limpiarAvisoAdjunto() {
        avisoAdjunto = nil
    }

    /// Admite los archivos soltados o elegidos. Devuelve el aviso con todo lo que no se ha podido añadir y
    /// por qué, o nil si entró todo. Los buenos entran aunque otros fallen; lo que sobra por el tope de
    /// cuatro se dice con su nombre, nunca se descarta en silencio.
    func admitirAdjuntos(_ urls: [URL], soloGeneraciones: Bool = false) async -> String? {
        avisoAdjunto = nil
        guard !urls.isEmpty else { return nil }
        var libres = max(0, 4 - adjuntos.count - documentosAdjuntos.count)
        var aceptadas: [ReferenciaImagenConversacionVLM] = []
        var documentos: [AdjuntoDocumentoConversacionVLM] = []
        var errores: [String] = []
        var sobrantes: [String] = []
        var vistos = Set(adjuntos.map(\.ruta))
        for origen in urls {
            let nombre = origen.lastPathComponent
            do {
                let inspeccion = try ArchivoAdjuntoChatVLM.inspeccionar(origen, soloGeneraciones: soloGeneraciones,
                                                                        maximo: ArchivoAdjuntoChatVLM.maximoBytes)
                if !soloGeneraciones, ExtractorAdjuntoChatVLM.tipo(para: origen) != nil {
                    let documento = try await ExtractorAdjuntoChatVLM.extraer(origen)
                    if libres > 0 {
                        documentos.append(documento)
                        libres -= 1
                    } else {
                        sobrantes.append(nombre)
                    }
                    continue
                }
                let extensionImagen = ArchivoAdjuntoChatVLM.extensionesImagen.contains(origen.pathExtension.lowercased())
                let mime = FirmaImagenChatVLM.mime(inspeccion.cabecera)
                guard soloGeneraciones || extensionImagen || mime != nil else {
                    throw ErrorAdjuntoChatVLM.tipoNoAdmitido(nombre)
                }
                let referencia = try ValidadorImagenChatVLM.referencia(origen, soloGeneraciones: soloGeneraciones)
                guard !vistos.contains(referencia.ruta) else {
                    errores.append(ErrorAdjuntoChatVLM.duplicado(nombre).mensaje)
                    continue
                }
                if libres > 0 {
                    vistos.insert(referencia.ruta)
                    aceptadas.append(referencia)
                    libres -= 1
                } else {
                    sobrantes.append(nombre)
                }
            } catch let error as ErrorExtractorAdjuntoChatVLM {
                switch error {
                case .tipoNoAdmitido: errores.append(ErrorAdjuntoChatVLM.tipoNoAdmitido(nombre).mensaje)
                case .lectura(let motivo): errores.append(motivo.mensaje(nombre))
                }
            } catch let error as ErrorAdjuntoChatVLM {
                errores.append(error.mensaje)
            } catch {
                errores.append(ErrorAdjuntoChatVLM.lectura(.ilegible, nombre).mensaje)
            }
        }
        if !aceptadas.isEmpty { adjuntos.append(contentsOf: aceptadas) }
        if !documentos.isEmpty { documentosAdjuntos.append(contentsOf: documentos) }
        if !sobrantes.isEmpty {
            let lista = sobrantes.map { TextosZona02a.t("chat.adjunto.nombre", $0) }.joined(separator: ", ")
            errores.append(TextosZona02a.t("chat.adjunto.sobran", lista))
        }
        return errores.isEmpty ? nil : errores.joined(separator: "\n")
    }

    @discardableResult
    func ramificar(desde mensajeID: UUID) -> Bool {
        guard !ocupado, confirmaciones.isEmpty, let origen = conversacionActiva,
              let rama = origen.ramificar(desde: mensajeID) else { return false }
        guard guardar(rama) else { return false }
        // Una edición en curso apunta a un mensaje de la conversación de origen: no puede seguir
        // abierta en la rama, donde ese mensaje puede no existir.
        cancelarEdicion()
        conversacionActivaID = rama.id
        harness = rama.harness.flatMap(HarnessChat.init(rawValue:))
        modelo = rama.modelo
        razonamiento = rama.razonamiento
        ajustesChatNueva = rama.ajustesChat
        limiteTokensSesion = nil
        texto = ""
        adjuntos = []
        documentosAdjuntos = []
        estado = .listo
        limpiarProgreso()
        limpiarTurno()
        cambiarDeSesion()
        return true
    }

    func iniciarEdicion(_ id: UUID) {
        guard !ocupado, confirmaciones.isEmpty, mensajeEnEdicion == nil,
              let conversacionInicial = conversacionActiva,
              let seleccionado = conversacionInicial.mensajes.first(where: { $0.id == id }),
              seleccionado.rol == .usuario, seleccionado.visibleEnChat else { return }
        let ultimoUsuario = conversacionInicial.mensajes.last(where: { $0.rol == .usuario && $0.visibleEnChat })
        if ultimoUsuario?.id != id {
            guard ramificar(desde: id) else { return }
        }
        guard let conversacion = conversacionActiva,
              let ultimo = conversacion.mensajes.first(where: { $0.id == id }) else { return }
        textoAntesEdicion = texto
        adjuntosAntesEdicion = adjuntos
        documentosAntesEdicion = documentosAdjuntos
        mensajeEnEdicion = id
        texto = ultimo.texto
        adjuntos = ultimo.imagenes
        documentosAdjuntos = ultimo.documentos
        estado = .listo
    }

    func cancelarEdicion() {
        guard mensajeEnEdicion != nil else { return }
        mensajeEnEdicion = nil
        texto = textoAntesEdicion ?? ""
        adjuntos = adjuntosAntesEdicion
        documentosAdjuntos = documentosAntesEdicion
        textoAntesEdicion = nil
        adjuntosAntesEdicion = []
        documentosAntesEdicion = []
    }

    /// Tarea de la respuesta en curso: `detener()` la cancela, también mientras el servicio carga.
    private var tareaEnvio: Task<Void, Never>?
    /// Verdadero desde que Detener corta el turno. El texto ya recibido se conserva, pero las herramientas
    /// y tarjetas que lleguen después (también las que ya estaban en búfer) no se registran.
    private var cancelandoTurno = false

    func enviar() async {
        await enviarBorrador()
        if cierreAplazado { await cerrarSesion() }
    }

    private func enviarBorrador() async {
        guard !ModoSeguro.activoGlobal else {
            estado = .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.032")))
            return
        }
        avisoAdjunto = nil
        preparacionImagenes = nil
        preparacionLecturas = nil
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ocupado, !limpio.isEmpty || !adjuntos.isEmpty || !documentosAdjuntos.isEmpty else { return }
        guard limpio.count <= 8_000 else {
            estado = .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.033")))
            return
        }
        guard adjuntos.count + documentosAdjuntos.count <= 4 else {
            estado = .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.034")))
            return
        }
        guard let modeloElegido = modelo else {
            estado = .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.035")))
            return
        }
        // El primer prompt nunca se pierde ni exige un paso manual. Con el servicio parado y
        // sin nada que sustituir, el envío mismo autoriza la autocarga: el mensaje se registra
        // primero y la carga es visible en el propio hilo. Si hay otro modelo activo, rige la
        // confirmación de siempre antes de registrar nada.
        guard decidirInternetParaEnvio(limpio) else { return }
        guard await decidirHerramientas() else { return }
        guard await prepararAdjuntosParaEnvio(modelo: modeloElegido) else { return }
        switch await decidirServicioParaEnvio(modelo: modeloElegido) {
        case .confirmar, .fallo:
            preparacionImagenes = nil
            preparacionLecturas = nil
            return
        case .servido:
            reiniciarContadoresDeSolicitudHaz()
            guard let conversacion = registrarMensajePendiente(modelo: modeloElegido, texto: limpio) else {
                preparacionImagenes = nil
                preparacionLecturas = nil
                return
            }
            await responderEnTarea(conversacion)
        case .autocarga(let solicitud):
            cancelarConfirmacionServicio()
            reiniciarContadoresDeSolicitudHaz()
            guard let conversacion = registrarMensajePendiente(modelo: modeloElegido, texto: limpio) else {
                preparacionImagenes = nil
                preparacionLecturas = nil
                return
            }
            iniciarCargaModelo()
            let este = turno
            let tarea = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { if self.turno == este { self.tareaEnvio = nil } }
                do {
                    guard try await self.prepararServicio(modelo: modeloElegido, autorizacion: solicitud) else {
                        // La solicitud cambió entre medias (p. ej. otro modelo quedó activo): la
                        // confirmación nueva es la real. Al confirmarla, la respuesta se sirve a
                        // este mensaje ya registrado con el modelo que de verdad se carga.
                        if let nueva = self.confirmacionServicioPendiente {
                            var actualizada = conversacion
                            actualizada.modelo = nueva.modeloDestino
                            self.continuacionConfirmacionServicio = .responder(actualizada)
                        }
                        self.estado = .listo
                        return
                    }
                    guard self.turno == este else { return }
                    await self.responderEnTarea(conversacion)
                } catch where self.turno != este {
                    return
                } catch is CancellationError {
                    self.limpiarProgreso()
                    self.estado = .detenido
                } catch let error as ErrorChatVLM {
                    self.estado = Self.estado(error)
                    self.streaming = false
                } catch {
                    self.estado = .error(TextoVivo(Self.texto(error)))
                    self.streaming = false
                }
            }
            tareaEnvio = tarea
            await tarea.value
        }
    }

    /// Comprueba los adjuntos antes de registrar el mensaje: si no se pueden enviar, lo dice con su
    /// nombre y qué hacer, no vacía el cuadro y no envía nada sin el adjunto.
    private func prepararAdjuntosParaEnvio(modelo: String) async -> Bool {
        preparacionImagenes = nil
        preparacionLecturas = nil
        guard !adjuntos.isEmpty else { return true }
        let ve = !turnoConHerramientas || herramientas.ve(modelo)
        let ids = adjuntos.map(\.id)
        if ve {
            do {
                let uris = try await Self.prepararDataURIs(adjuntos)
                let total = uris.reduce(0) { $0 + $1.utf8.count }
                    + texto.utf8.count
                    + documentosAdjuntos.reduce(0) { $0 + $1.contenido.utf8.count }
                    + 16 * 1024
                guard total <= ErrorChatVLM.maximoCuerpo else {
                    avisoAdjunto = ErrorAdjuntoChatVLM.demasiadoTotal(total, ErrorChatVLM.maximoCuerpo).mensaje
                    return false
                }
                preparacionImagenes = (ids, uris)
                return true
            } catch let error as ErrorAdjuntoChatVLM {
                avisoAdjunto = error.mensaje
                return false
            } catch {
                avisoAdjunto = ErrorAdjuntoChatVLM.lectura(.ilegible, adjuntos.first?.nombre ?? "").mensaje
                return false
            }
        }
        switch await Self.leerTextoParaEnvio(adjuntos) {
        case .ok(let leidas):
            preparacionLecturas = (ids, leidas)
            return true
        case .fallo(let mensajes):
            avisoAdjunto = mensajes.joined(separator: "\n")
            return false
        }
    }

    /// Registra el mensaje borrador en la conversación activa (o crea una) y lo guarda. Lo usan el
    /// envío directo y el envío con autocarga: el mensaje nunca se pierde, porque queda en el hilo
    /// aunque la carga del modelo falle después.
    @discardableResult
    private func registrarMensajePendiente(modelo: String, texto limpio: String) -> ConversacionVLM? {
        var conversacion = conversacionActiva ?? ConversacionVLM(id: proximaConversacion, modelo: modelo, razonamiento: razonamiento,
                                                                  harness: harness?.rawValue)
        conversacion.ajustesChat = ajustesChatActuales
        conversacion.modelo = modelo
        conversacion.razonamiento = razonamiento
        conversacion.harness = harness?.rawValue
        conversacion.actualizada = .now
        let dicho: Bool? = enVozAlta || limpio == loDicho ? true : nil
        loDicho = nil
        if let id = mensajeEnEdicion,
           let indice = conversacion.mensajes.firstIndex(where: { $0.id == id }),
           conversacion.mensajes[indice].rol == .usuario {
            let anterior = conversacion.mensajes[indice]
            let reemplazo = MensajeConversacionVLM(id: anterior.id, rol: .usuario, texto: limpio,
                                                    creado: anterior.creado, imagenes: adjuntos,
                                                    documentos: documentosAdjuntos,
                                                    consultaInternet: consumirConsultaInternet(limpio), dicho: dicho)
            conversacion.mensajes.replaceSubrange(indice..<conversacion.mensajes.count, with: [reemplazo])
            conversacionActivaID = conversacion.id
            guard guardar(conversacion) else { return nil }
            mensajeEnEdicion = nil
            textoAntesEdicion = nil
            adjuntosAntesEdicion = []
            documentosAntesEdicion = []
            texto = ""
            adjuntos = []
            documentosAdjuntos = []
            return conversacion
        }
        if conversacion.mensajes.isEmpty {
            conversacion.actualizarTituloAutomatico(conTexto: limpio, contieneImagen: !adjuntos.isEmpty,
                                                    contieneDocumento: !documentosAdjuntos.isEmpty)
        }
        conversacion.mensajes.append(MensajeConversacionVLM(rol: .usuario, texto: limpio,
                                                             imagenes: adjuntos, documentos: documentosAdjuntos,
                                                             consultaInternet: consumirConsultaInternet(limpio), dicho: dicho))
        conversacionActivaID = conversacion.id
        guard guardar(conversacion) else { return nil }
        // Con el servidor aún sin contestar pasan segundos desde Enviar: lo que se haya escrito después se queda en el cuadro.
        let escrito = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        texto = escrito.hasPrefix(limpio) ? String(escrito.dropFirst(limpio.count)).trimmingCharacters(in: .whitespacesAndNewlines) : escrito
        adjuntos = []
        documentosAdjuntos = []
        return conversacion
    }

    /// Mensaje automático tras aprobar una acción: mismo camino que `enviar()`, sin adjuntos ni texto del campo.
    func enviarSeguimiento(_ mensaje: String) async {
        guard !ocupado, let modeloElegido = modelo else { return }
        guard await decidirHerramientas(),
              await prepararServicioParaContinuar(modelo: modeloElegido,
                                                  continuacion: .seguimiento(mensaje)) else { return }
        reiniciarContadoresDeSolicitudHaz()
        var conversacion = conversacionActiva ?? ConversacionVLM(modelo: modeloElegido, razonamiento: razonamiento,
                                                                  harness: harness?.rawValue)
        conversacion.modelo = modeloElegido
        conversacion.razonamiento = razonamiento
        conversacion.harness = harness?.rawValue
        conversacion.actualizada = .now
        conversacion.mensajes.append(MensajeConversacionVLM(rol: .usuario, texto: mensaje, imagenes: [],
                                                             interno: true))
        conversacionActivaID = conversacion.id
        guard guardar(conversacion) else { return }
        await responderEnTarea(conversacion)
    }

    /// Vuelve a pedir la respuesta al último mensaje del usuario, que sigue guardado si falla.
    func reintentar() async {
        guard !ocupado, let conversacion = conversacionActiva,
              let ultimo = conversacion.mensajes.last, ultimo.rol == .usuario else { return }
        guard await decidirHerramientas(),
              await prepararServicioParaContinuar(modelo: conversacion.modelo,
                                                  continuacion: .responder(conversacion)) else { return }
        reintentosConsecutivosHaz += 1
        ultimaSenalHaz = Date.timeIntervalSinceReferenceDate
        await responderEnTarea(conversacion)
    }

    /// Sustituye la última respuesta del modelo. La anterior sigue guardada y visible hasta que llega la nueva:
    /// si la nueva falla o se detiene sin texto, no se pierde.
    func regenerar() async {
        guard !ocupado, var conversacion = conversacionActiva,
              let ultimo = conversacion.mensajes.last, ultimo.rol == .modelo else { return }
        conversacion.mensajes.removeLast()
        guard await decidirHerramientas(),
              await prepararServicioParaContinuar(modelo: conversacion.modelo,
                                                  continuacion: .responder(conversacion)) else { return }
        reintentosConsecutivosHaz += 1
        ultimaSenalHaz = Date.timeIntervalSinceReferenceDate
        await responderEnTarea(conversacion)
    }

    /// Corta la respuesta en curso o la espera de carga del servicio. Lo ya escrito y las cifras medidas se conservan.
    func detener() async {
        if confirmacionServicioPendiente != nil {
            cancelarConfirmacionServicio()
            return
        }
        guard estado == .enviando || estado == .iniciando else { return }
        cancelacionesMismaSolicitudHaz += 1
        ultimaSenalHaz = Date.timeIntervalSinceReferenceDate
        cancelandoTurno = true
        pasosAlDetener = pasosDelTurno()
        tareaEnvio?.cancel()
        limpiarTurno()
        await pararControlMac()   // antes que el transporte: lo que esté haciendo en otra app se corta ya
        if estado == .enviando { await transporteEnTurno?.detener() }
    }

    /// Se pasa a otra conversación con esta a medio contestar: se corta y lo que llevaba se queda en ella, salvo que se haya
    /// borrado. Lo que aún llegue de ese turno no toca la que se abre.
    private func dejarTurno() {
        guard let tareaEnvio else { return }
        if estado == .enviando, var conversacion = conversacionActiva {
            anotarDetenido(en: &conversacion, metricas: nil, pasos: pasosDelTurno())
            _ = guardar(conversacion)
        }
        turno = UUID()
        cancelandoTurno = true
        self.tareaEnvio = nil
        // Al cancelarla, el transporte corta lo suyo: pedírselo aparte llegaría tarde y pararía la respuesta siguiente.
        tareaEnvio.cancel()
        transporteEnTurno = nil
        Task { [pararControlMac] in await pararControlMac() }
    }

    private func reiniciarContadoresDeSolicitudHaz() {
        reintentosConsecutivosHaz = 0
        cancelacionesMismaSolicitudHaz = 0
        ultimaSenalHaz = nil
    }

    private func responderEnTarea(_ base: ConversacionVLM) async {
        (alRegistrarUso ?? Self.alInstalarUsoPorDefecto)?(base.modelo, ModalidadBrida.texto.rawValue)
        let tarea = Task { await responder(base) }, este = turno
        tareaEnvio = tarea
        await tarea.value
        guard turno == este else { return }
        tareaEnvio = nil
        // El turno ya se guardó: ahora sí el refresco forzado no pierde nada.
        if refrescoForzadoPendiente {
            refrescoForzadoPendiente = false
            recargarHistorialDesdeDisco()
        }
        if let pendiente = seguimientoPendiente {
            seguimientoPendiente = nil
            // El aviso de «se retomará» ya se cumple: deja de decir que está pendiente.
            avisoConfirmacion = nil
            if !yaSeResolvio(pendiente.confirmacion) { await enviarSeguimiento(pendiente.mensaje) }
        }
        if cierreAplazado { await cerrarSesion() }
    }

    /// Pide la respuesta de `base`, la consume por eventos y la guarda al terminar.
    private func responder(_ base: ConversacionVLM) async {
        let este = turno
        var conversacion = base
        var medidor = MedidorRespuestaChatVLM(comienzo: ProcessInfo.processInfo.systemUptime)
        defer {
            preparacionImagenes = nil
            preparacionLecturas = nil
        }
        do {
            // El servicio de conversar solo se arranca si el turno va por él: con herramientas, el modelo lo sirve el
            // servidor común.
            if !turnoConHerramientas {
                guard try await prepararServicio(modelo: conversacion.modelo) else {
                    continuacionConfirmacionServicio = .responder(conversacion)
                    return
                }
            }
            try Task.checkCancellation()
            let pregunta = conversacion.mensajes.last(where: { $0.rol == .usuario })?.texto ?? ""
            iniciarFlujo()
            let busqueda = try await buscarEnInternet(conversacion)
            let contextoProyecto = await contextoProyectoParaEnviar(conversacion: conversacion.id,
                                                                     pregunta: pregunta)
            // Las fuentes de un proyecto son documentos y páginas.
            // Y lo que lleva este mensaje sigue en la conversación aunque luego se quite la persona o la memoria.
            if contextoProyecto?.isEmpty == false || haLeidoDeFuera(conversacion) { anotarTextoDeFuera(en: conversacion.id) }
            let contexto = [contextoProyecto, busqueda, enVozAlta && modeloDeVoz == nil ? TextosZona02a.t("voz.asistente.indicacion") : nil,
                            enVozAlta && modeloDeVoz == nil && trasInterrumpir ? TextosZona02a.t("voz.asistente.indicacion.interrumpe") : nil]
                .compactMap(\.self).joined(separator: "\n\n")
            var ajustes = ajustesParaEnvio(conversacion)
            if !turnoConHerramientas { ajustes.systemPrompt = instruccionesSinHerramientas(ajustes.systemPrompt) }
            let solicitud = try await Self.solicitud(conversacion: conversacion,
                                                       razonamiento: conversacion.razonamiento,
                                                       perfil: perfilActivo,
                                                       ajustes: ajustes,
                                                       maxTokens: limiteTokensActual,
                                                       contextoAdicional: contexto,
                                                       conHerramientas: turnoConHerramientas,
                                                       ve: !turnoConHerramientas || (modeloDeVoz == nil && herramientas.ve(conversacion.modelo)),
                                                       imagenesPreparadas: preparacionImagenes?.uris,
                                                       imagenesLeidas: preparacionLecturas?.leidas)
            try Task.checkCancellation()
            medidor = MedidorRespuestaChatVLM(comienzo: ProcessInfo.processInfo.systemUptime)
            var fin: FinRespuestaChatVLM?
            let transporteTurno = try await transporteParaTurno(conversacion)
            // La subida de «Continuar» o «Subir límite» vale solo para esta petición: el turno
            // siguiente vuelve al límite de Ajustes del chat.
            limiteTokensSesion = nil
            transporteEnTurno = transporteTurno
            defer { if turno == este { transporteEnTurno = nil } }
            for try await evento in transporteTurno.responder(solicitud) {
                // Lo que ya había llegado se entrega aunque la respuesta se haya dejado: no es de la conversación de ahora.
                guard turno == este else { return }
                medidor.registrar(evento, en: ProcessInfo.processInfo.systemUptime)
                switch evento {
                case let .razonamiento(trozo): razonamientoEnCurso += trozo
                case let .texto(trozo): respuestaEnCurso += trozo
                case let .fin(cierre): fin = cierre
                case let .error(mensaje): throw ErrorChatVLM.detalle(mensaje)
                case .metricas: break
                case let .llamadaHerramienta(nombre, argumentos, id):
                    // Al llamarla y no al volver: si se detiene entre medias, el resultado puede quedar igualmente en la sesión.
                    if ConfirmadorAccionAsistente.traeTextoDeFuera(nombre) { anotarTextoDeFuera(en: conversacion.id) }
                    guard !cancelandoTurno else { continue }
                    herramientasEnCurso.append(TrazaHerramientaChat(nombre: nombre, argumentos: argumentos, llamada: id))
                case let .resultadoHerramienta(nombre, resultado, id):
                    // El servidor reconoce lo que se guardó desde otra conversación así, esté donde esté.
                    if herramientas.tiene(.deFuera) { anotarTextoDeFuera(en: conversacion.id) }
                    guard !cancelandoTurno else { continue }
                    registrarResultadoHerramienta(nombre: nombre, llamada: id, texto: resultado, en: conversacion.id)
                }
            }
            try Task.checkCancellation()
            guard let fin else { throw ErrorChatVLM.respuestaNoValida }
            finalizar(fin: fin, metricas: medidor.metricas, conversacion: &conversacion)
            if let ultimaHerramienta = herramientasEnCurso.last,
               ultimaHerramienta.resultado?.estado == .denegada, ultimaHerramienta.resultado?.hayQueElegir != true {
                estado = .denegado(TextoVivo(ultimaHerramienta.resultado?.motivo ?? PresentacionAsistente.mensajeDenegacion))
            }
        } catch where turno != este {
            return
        } catch is CancellationError {
            medidor.registrar(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil)),
                              en: ProcessInfo.processInfo.systemUptime)
            finalizarDetenido(conversacion: &conversacion, metricas: medidor.metricas)
        } catch let error as ErrorAdjuntoChatVLM {
            guardarLoHecho(&conversacion)
            estado = .error(TextoVivo(error.mensaje))
            streaming = false
        } catch let error as ErrorChatVLM {
            guardarLoHecho(&conversacion)
            estado = Self.estado(error)
            streaming = false
        } catch is ErrorSesionHarness where sinNadaHecho {
            await responderSinHerramientas(conversacion)
        } catch {
            guardarLoHecho(&conversacion)
            estado = .error(TextoVivo(Self.texto(error)))
            streaming = false
        }
    }

    /// Un fallo a mitad no borra lo que ya se cambió: queda en la conversación. Así «Reintentar» no lo hace otra vez.
    private func guardarLoHecho(_ conversacion: inout ConversacionVLM) {
        guard let pasos = pasosDelTurno(), pasos.pasos.contains(where: { $0.estado == .hecho && ResumenPasosAsistente.cambia($0) }) else { return }
        anotarDetenido(en: &conversacion, metricas: nil, pasos: pasos)
        guard guardar(conversacion) else { return }
        herramientasEnCurso = []
        limpiarProgreso()
    }

    /// En este turno no se ha dicho ni hecho nada todavía: repetirlo de otra manera no puede duplicar una acción.
    private var sinNadaHecho: Bool {
        turnoConHerramientas && herramientasEnCurso.isEmpty && respuestaEnCurso.isEmpty && !cancelandoTurno
    }

    /// Las herramientas fallaron antes de empezar: contesta el modelo solo, y el chat dice qué ha pasado.
    private func responderSinHerramientas(_ conversacion: ConversacionVLM) async {
        herramientas.anotarFallo()
        turnoConHerramientas = false
        limpiarProgreso()
        estado = .listo
        guard await prepararServicioParaContinuar(modelo: conversacion.modelo,
                                                  continuacion: .responder(conversacion)) else { return }
        await responder(conversacion)
    }

    /// Lo que sabe de dónde está un modelo que contesta sin herramientas: que está en Brida, qué ofrece y cómo se consigue.
    /// Se añade al enviar; la persona no lo ve entre sus instrucciones.
    private func instruccionesSinHerramientas(_ suyas: String) -> String {
        let situacion = sinHerramientas.map { TextosZona02a.t("chat.sistema.sin-herramientas", $0.paraElModelo) }
            ?? TextosZona02a.t("chat.sistema.solo-conversar")
        return [suyas, "\(TextosZona02a.t("chat.sistema.brida")) \(situacion)"].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    // MARK: - Internet

    /// El interruptor hace lo mismo en los dos modos: Brida busca antes de responder. Con herramientas, el Asistente puede
    /// además buscar por su cuenta, y pide permiso cada vez.
    var ofreceInternet: Bool { buscadorInternet != nil }

    /// Si Brida busca con las palabras de la persona antes de cada respuesta.
    var buscaAntesDeResponder: Bool { ofreceInternet && internetActivo }

    private func leerInternet() async {
        guard let buscadorInternet else { return }
        do {
            let estado = try await buscadorInternet.busquedaWeb(.estado)
            internetActivo = estado.activa
            internetAvisado = estado.avisado
        } catch {
            // Sin lectura se queda como estaba: apagada de fábrica, y encenderla vuelve a avisar.
        }
    }

    /// Enciende o apaga la búsqueda. La primera vez, antes se dice qué se envía y a quién.
    func pedirInternet(_ activo: Bool) {
        if activo, !internetAvisado { mostrandoAvisoInternet = true } else { Task { await ajustarInternet(activo) } }
    }

    func ajustarInternet(_ activo: Bool, avisado: Bool = false) async {
        guard let buscadorInternet else { return }
        errorInternet = nil
        // Al apagarla deja de buscarse ya, aunque el servicio tarde en contestar.
        if !activo { internetActivo = false; descartarPreguntaInternet() }
        do {
            let estado = try await buscadorInternet.busquedaWeb(.ajustar(activa: activo, avisado: avisado))
            internetActivo = estado.activa
            internetAvisado = estado.avisado
            errorInternet = estado.error?.mensaje
        } catch {
            errorInternet = Self.texto(error)
        }
    }

    /// Con lo que hay escrito ahora, la pregunta anterior iría también a buscar.
    var enviaTambienLaAnterior: Bool {
        guard let sola = ConsultaInternet.texto(texto, anterior: nil) else { return false }
        return consultaPara(texto).map { $0 != sola } ?? false
    }

    private func consultaPara(_ limpio: String) -> String? {
        guard buscaAntesDeResponder else { return nil }
        let anteriores = conversacionActiva?.mensajes.prefix { $0.id != mensajeEnEdicion } ?? []
        // La anterior acompaña a una pregunta corta solo si también se buscó: lo escrito con Internet apagado
        // o respondido sin buscar no sale después.
        let previa = anteriores.last { $0.rol == .usuario && $0.visibleEnChat && !$0.texto.isEmpty }
        return ConsultaInternet.texto(limpio, anterior: previa?.consultaInternet == nil ? nil : previa?.texto)
    }

    /// Hay algo de la persona más allá de sus preguntas: archivos, un proyecto, memoria o un texto pegado.
    private func hayAlgoPrivado(_ limpio: String) -> Bool {
        if !adjuntos.isEmpty || !documentosAdjuntos.isEmpty || ConsultaInternet.esLargo(limpio) { return true }
        return conversacionActiva.map { hayAlgoPrivado(en: $0) } ?? false
    }

    private func hayAlgoPrivado(en conversacion: ConversacionVLM) -> Bool {
        conversacion.memoriaActiva
            || conversacion.mensajes.contains {
                !$0.imagenes.isEmpty || !$0.documentos.isEmpty || ConsultaInternet.esLargo($0.texto) && $0.rol == .usuario
            }
            // Un chat de proyecto empieza con sus instrucciones en el cuadro, que la persona no escribió para buscar.
            || proyectos?.esDeUnProyecto(conversacion.id) == true
    }

    /// Falso si hay que esperar a que la persona decida; el mensaje sigue en el cuadro.
    private func decidirInternetParaEnvio(_ limpio: String) -> Bool {
        guard let consulta = consultaPara(limpio), permisoInternet?.consulta != consulta,
              hayAlgoPrivado(limpio) else { return true }
        preguntaInternet = PreguntaInternetChatVLM(consulta: consulta)
        return false
    }

    func responderPreguntaInternet(buscar: Bool) async {
        guard let pregunta = preguntaInternet else { return }
        preguntaInternet = nil
        permisoInternet = (pregunta.consulta, buscar)
        await enviar()
    }

    func descartarPreguntaInternet() {
        preguntaInternet = nil
        permisoInternet = nil
    }

    /// Lo que se va a buscar para este mensaje, con el permiso ya gastado.
    private func consumirConsultaInternet(_ limpio: String) -> String? {
        defer { descartarPreguntaInternet() }
        guard let consulta = consultaPara(limpio) else { return nil }
        if let permiso = permisoInternet, permiso.consulta == consulta { return permiso.buscar ? consulta : nil }
        // Mientras el modelo se preparaba pudo llegar un archivo: sin permiso para este texto, no se busca.
        return hayAlgoPrivado(limpio) ? nil : consulta
    }

    /// Busca lo que la persona aceptó al enviar su último mensaje. Un fallo no corta la respuesta: se dice en ella.
    /// Devuelve lo que se le da al modelo y deja en `busquedaEnCurso` lo que se enseña y se guarda.
    private func buscarEnInternet(_ conversacion: ConversacionVLM) async throws -> String? {
        guard buscaAntesDeResponder, let buscadorInternet,
              let consulta = conversacion.mensajes.last?.consultaInternet else { return nil }
        buscandoEnInternet = consulta
        defer { buscandoEnInternet = nil }
        let motivo: String
        do {
            let respuesta = try await buscadorInternet.busquedaWeb(.buscar(consulta))
            try Task.checkCancellation()
            if let error = respuesta.error {
                motivo = error.mensaje
            } else {
                let fuentes = (respuesta.resultados ?? []).filter { $0.enlace != nil }
                busquedaEnCurso = BusquedaRespuesta(consulta: consulta, fuentes: fuentes.map(\.sinFragmento))
                if !fuentes.isEmpty { anotarTextoDeFuera(en: conversacion.id) }
                return ContextoInternet.bloque(consulta: consulta, fuentes: fuentes)
            }
        } catch {
            try Task.checkCancellation()
            motivo = Self.texto(error)
        }
        busquedaEnCurso = BusquedaRespuesta(consulta: consulta, fallo: motivo)
        return TextosZona02a.t("chat.internet.contexto.fallo")
    }

    private func iniciarFlujo() {
        cancelandoTurno = false
        streaming = true
        busquedaEnCurso = nil
        respuestaEnCurso = ""
        razonamientoEnCurso = ""
        herramientasEnCurso = []
        decididas = [:]
        pasosAlDetener = nil
        comienzoTurno = ProcessInfo.processInfo.systemUptime
        estado = .enviando
    }

    /// Asocia el resultado a su llamada; sin id, a la última de esa herramienta que aún no lo tenga. Si el resultado
    /// pide confirmación, la guarda para que su tarjeta la muestre.
    private func registrarResultadoHerramienta(nombre: String, llamada: String?, texto: String, en id: UUID) {
        guard let indice = herramientasEnCurso.lastIndex(where: {
            $0.nombre == nombre && $0.resultado == nil && (llamada == nil || $0.llamada == llamada)
        }) else { return }
        herramientasEnCurso[indice].registrarResultado(texto)
        guard var confirmacion = herramientasEnCurso[indice].resultado?.confirmacion else { return }
        // La tarjeta y la auditoría nombran la herramienta que pide la acción, no una fija.
        if confirmacion.herramienta == nil { confirmacion.herramienta = nombre }
        let automatica = ConfirmadorAccionAsistente.esAutomatica(confirmacion, llamada: nombre)
        if automatica || confirmacion.porLoLeido || confirmacion.porLoOido {
            // Lo dice el servidor; por si no lo supiera, la app lo mira también antes de firmar nada sola.
            guard !automatica || confirmacion.porLoLeido || conversaciones.first(where: { $0.id == id }).map(haLeidoDeFuera) ?? true else {
                return autorizar(confirmacion)
            }
            // El servidor solo manda el título, y la persona tiene que ver sobre qué actúa.
            // Los datos son los de la petición: con dos llamadas a la vez, los de la traza podrían ser de la otra.
            guard let argumentos = confirmacion.argumentos else { return errorConfirmacion = PresentacionAsistente.mensajeDenegacion }
            confirmacion.impacto = ConfirmadorAccionAsistente.detallado(confirmacion.impacto, argumentos: argumentos)
        }
        // Una petición nueva sustituye en el servidor a la que se iba a firmar sola: su tarjeta ya no vale.
        confirmaciones.removeAll { ConfirmadorAccionAsistente.esAutomatica($0, llamada: $0.herramienta ?? "") }
        if !confirmaciones.contains(confirmacion) { confirmaciones.append(confirmacion) }
    }

    /// Ha entrado texto de fuera, que puede traer órdenes escritas para el modelo: desde ahí, cada cambio lo aprueba la
    /// persona, también los que se firman solos.
    func haLeidoDeFuera(_ conversacion: ConversacionVLM) -> Bool {
        // Y lo que se guardó desde una conversación así, o llegó en un archivo: la persona, los recuerdos, las instrucciones o un
        // prompt que se ha traído aquí.
        traeTextoDeFuera(conversacion) || ProcedenciaTextos.vigente?.reconoce(
            [ajustesParaEnvio(conversacion).systemPrompt] + conversacion.mensajes.filter { $0.rol == .usuario }.map(\.texto)) == true
    }

    private func traeTextoDeFuera(_ conversacion: ConversacionVLM) -> Bool {
        conversacion.leyoDeFuera || conversaciones.first { $0.id == conversacion.id }?.leyoDeFuera == true || conversacion.mensajes.contains {
            // Un texto largo suele ser algo pegado: un correo, un artículo.
            !$0.documentos.isEmpty || !$0.imagenes.isEmpty || $0.rol == .usuario && ConsultaInternet.esLargo($0.texto)
        }
    }

    /// De los recuerdos de antes no se sabe si salieron de una conversación así: cuentan los de una que lo sea o que ya no está.
    private func estrenarProcedencia() {
        guard let procedencia = ProcedenciaTextos.vigente, memoriaPersonas.disponible else { return }
        do {
            try procedencia.estrenar {
                memoriaPersonas.hechos.filter { hecho in
                    guard let origen = hecho.origen else { return false }
                    return conversaciones.first { $0.id == origen.conversacionID }.map(traeTextoDeFuera) ?? true
                }.map(\.texto)
            }
        } catch {
            avisoHistorial = avisoHistorial ?? TextoVivo(Self.texto(error))
        }
    }

    /// Lo que se copia de una conversación así puede acabar en un prompt o en un proyecto.
    func anotarCopiado(_ texto: String) {
        guard let conversacion = conversacionActiva, haLeidoDeFuera(conversacion) else { return }
        do { try ProcedenciaTextos.vigente?.anotar([texto], minimo: ProcedenciaTextos.minimoAlCopiar) } catch {
            avisoHistorial = TextoVivo(Self.texto(error))
        }
    }

    private func anotarTextoDeFuera(en id: UUID?) {
        guard let indice = conversaciones.firstIndex(where: { $0.id == id }), !conversaciones[indice].leyoDeFuera else { return }
        // Primero en memoria: si el disco falla, la marca no se pierde. La guarda también el final del turno.
        conversaciones[indice].leyoDeFuera = true
        if (try? repositorio.guardar(conversaciones[indice])) != nil { anunciarCambioDeHistorial() }
    }

    /// El servidor espera un momento la decisión: si llega en ese rato, la acción se hace en el mismo turno y no hay que
    /// volver a pedirla. Cuenta la misma llamada repetida, no otra de la misma herramienta.
    private func yaSeResolvio(_ confirmacion: ConfirmacionPendienteAsistente) -> Bool {
        guard let pedida = herramientasEnCurso.firstIndex(where: { $0.resultado?.confirmacion?.id == confirmacion.id }) else { return false }
        let repetida = herramientasEnCurso[(pedida + 1)...].last { $0.repite(herramientasEnCurso[pedida]) }
        return repetida?.estadoFinal.map { $0 != .pendienteConfirmacion } ?? false
    }

    /// Lo que se hizo en este turno, para guardarlo con su respuesta. Nada si no usó herramientas.
    private func pasosDelTurno() -> PasosRespuesta? {
        let pasos = ResumenPasosAsistente.pasos(herramientasEnCurso, acabada: true).map { paso in
            paso.permiso.flatMap { decididas[$0] }.map { decidido(paso, aprobada: $0) } ?? paso
        }
        return pasos.isEmpty ? nil : PasosRespuesta(pasos: pasos, segundos: ProcessInfo.processInfo.systemUptime - comienzoTurno)
    }

    /// Anota en la respuesta que pidió permiso lo que ha decidido la persona.
    private func anotarDecision(_ permiso: String, aprobada: Bool) {
        // Si la respuesta que lo pidió aún no ha acabado, se guardará ya con lo decidido.
        decididas[permiso] = aprobada
        guard var conversacion = conversacionActiva,
              let mensaje = conversacion.mensajes.lastIndex(where: { $0.pasos?.pasos.contains { $0.permiso == permiso } == true }),
              var pasos = conversacion.mensajes[mensaje].pasos else { return }
        pasos.pasos = pasos.pasos.map { $0.permiso == permiso ? decidido($0, aprobada: aprobada) : $0 }
        conversacion.mensajes[mensaje].pasos = pasos
        _ = guardar(conversacion)
    }

    private func decidido(_ paso: PasoAsistente, aprobada: Bool) -> PasoAsistente {
        PasoAsistente(herramienta: paso.herramienta, estado: aprobada ? .permitido : .rechazado)
    }

    /// Firma sin preguntar lo que no destruye nada. El servidor espera esa firma cuando el modelo repite la
    /// llamada; si no se puede dar, la acción no se ejecuta y se dice por qué.
    private func autorizar(_ confirmacion: ConfirmacionPendienteAsistente) {
        guard let confirmador else { return }
        Task {
            do {
                _ = try await confirmador.decidir(confirmacion, aprobada: true)
            } catch let ErrorDecisionAsistente.rechazada(motivo) {
                errorConfirmacion = motivo
            } catch {
                errorConfirmacion = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.040")
            }
        }
    }

    private func finalizar(fin: FinRespuestaChatVLM, metricas: MetricasRespuestaVLM,
                           conversacion: inout ConversacionVLM) {
        let textoModelo = fin.texto ?? respuestaEnCurso
        let textoRespuesta = PresentacionAsistente.respuestaFinal(
            textoModelo: textoModelo, herramientas: herramientasEnCurso)
        let pensamiento = (fin.razonamiento ?? razonamientoEnCurso)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pasos = pasosDelTurno()
        // Sin una palabra del modelo, lo que hizo se sigue viendo.
        if !textoRespuesta.isEmpty || !pensamiento.isEmpty || fin.truncado || pasos != nil {
            conversacion.mensajes.append(MensajeConversacionVLM(
                rol: .modelo, texto: textoRespuesta, razonamiento: pensamiento.isEmpty ? nil : pensamiento,
                truncado: fin.truncado, metricas: metricas, busqueda: busquedaEnCurso, pasos: pasos
            ))
        }
        busquedaEnCurso = nil
        conversacion.actualizada = .now
        conversacion.modelo = fin.modelo ?? conversacion.modelo
        conversacion.harness = harness?.rawValue
        ponerAlDia(&conversacion)
        let guardada = guardar(conversacion)
        streaming = false
        respuestaEnCurso = ""
        razonamientoEnCurso = ""
        guard guardada else { return }
        estado = fin.truncado ? .truncado : .listo
    }

    /// Lo que cambió en el historial mientras se contestaba —el nombre, la carpeta, un permiso ya decidido— manda sobre la copia con
    /// la que empezó el turno.
    private func ponerAlDia(_ conversacion: inout ConversacionVLM) {
        guard let guardada = conversaciones.first(where: { $0.id == conversacion.id }) else { return }
        conversacion.titulo = guardada.titulo
        conversacion.tituloManual = guardada.tituloManual
        conversacion.fijada = guardada.fijada
        conversacion.carpetaID = guardada.carpetaID
        conversacion.personaID = guardada.personaID
        conversacion.memoriaActiva = guardada.memoriaActiva
        conversacion.ajustesChat = guardada.ajustesChat
        for mensaje in guardada.mensajes where mensaje.pasos != nil {
            guard let indice = conversacion.mensajes.firstIndex(where: { $0.id == mensaje.id }) else { continue }
            conversacion.mensajes[indice].pasos = mensaje.pasos
        }
    }

    /// Siempre queda una marca visible del turno cancelado, aunque no llegara ningún texto. Un mensaje sin texto no se envía al
    /// modelo en el siguiente turno (ver `solicitud`).
    private func anotarDetenido(en conversacion: inout ConversacionVLM, metricas: MetricasRespuestaVLM?, pasos: PasosRespuesta?) {
        conversacion.mensajes.append(MensajeConversacionVLM(
            rol: .modelo, texto: respuestaEnCurso.trimmingCharacters(in: .whitespacesAndNewlines),
            razonamiento: razonamientoEnCurso.isEmpty ? nil : razonamientoEnCurso,
            metricas: metricas, detenido: true, busqueda: busquedaEnCurso, pasos: pasos
        ))
        conversacion.actualizada = .now
        ponerAlDia(&conversacion)
    }

    private func finalizarDetenido(conversacion: inout ConversacionVLM, metricas: MetricasRespuestaVLM) {
        anotarDetenido(en: &conversacion, metricas: metricas, pasos: pasosDelTurno() ?? pasosAlDetener)
        pasosAlDetener = nil
        busquedaEnCurso = nil
        _ = guardar(conversacion)
        limpiarTurno()
        streaming = false
        respuestaEnCurso = ""
        razonamientoEnCurso = ""
        estado = .detenido
    }

    /// Decide una confirmación de su tarjeta. Solo la quita de la lista cuando el servidor la registra;
    /// si la rechaza, la tarjeta sigue y muestra el motivo.
    func decidirConfirmacion(_ confirmacion: ConfirmacionPendienteAsistente, aprobada: Bool) async {
        var seguir: (() async -> Void)?
        await decidiendo.unaVez(confirmacion.id) { seguir = await registrarDecision(confirmacion, aprobada: aprobada) }
        await seguir?()
    }

    /// Devuelve lo que queda por hacer con la decisión ya registrada: pedir al modelo que siga.
    private func registrarDecision(_ confirmacion: ConfirmacionPendienteAsistente, aprobada: Bool) async -> (() async -> Void)? {
        guard let confirmador else {
            errorConfirmacion = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.036")
            return nil
        }
        // Solo una tarjeta vigente se decide. Una acción de un turno cancelado o de otra conversación ya no lo está.
        guard confirmaciones.contains(confirmacion) else {
            errorConfirmacion = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.037")
            return nil
        }
        do {
            _ = try await confirmador.decidir(confirmacion, aprobada: aprobada)
            confirmaciones.removeAll { $0 == confirmacion }
            errorConfirmacion = nil
            anotarDecision(confirmacion.id, aprobada: aprobada)
            // El backend solo ejecuta la acción en la siguiente llamada con confirmacion_id: el chat la pide.
            if aprobada {
                let mensaje = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.038")
                guard !yaSeResolvio(confirmacion) else { return nil }
                if ocupado {
                    seguimientoPendiente = (mensaje, confirmacion)
                    avisoConfirmacion = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.039")
                } else {
                    return { [weak self] in await self?.enviarSeguimiento(mensaje) }
                }
            }
        } catch let ErrorDecisionAsistente.rechazada(motivo) {
            errorConfirmacion = motivo
        } catch {
            errorConfirmacion = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.040")
        }
        return nil
    }

    /// El chat deja de verse. Si está contestando, termina antes: el propio Asistente abre otras secciones, y cortarlo ahí
    /// dejaría a medias lo que se le ha pedido.
    func cerrarSesion() async {
        guard !presencia.hay, !voz.activa else { return }
        cancelarConfirmacionServicio()
        await pararControlMac()
        // Ha vuelto mientras se paraba: lo que hay abierto ya es suyo.
        guard !presencia.hay else { return }
        aLaVista = false
        dejarDeEsperarAlServidor()
        guard !ocupado else { return cierreAplazado = true }
        cierreAplazado = false
        await herramientas.cerrar()
        guard !aLaVista, permiteDetenerServicio, !capturaSimulada, let gestorServicio else { return }
        permiteDetenerServicio = false
        do {
            servicio = try await gestorServicio.pararServicio()
        } catch {
            // El siguiente acceso vuelve a consultar el estado real del servicio.
        }
    }

#if !BRIDA_SIN_CAPTURAS
    func prepararCaptura(rutaImagen: String?, modelo elegido: String?) {
        capturaSimulada = true
        cargado = true
        modelo = elegido
        guard let elegido else {
            estado = .listo
            return
        }
        razonamiento = .medium
        let referencia = rutaImagen.map {
            ReferenciaImagenConversacionVLM(ruta: $0, nombre: URL(fileURLWithPath: $0).lastPathComponent,
                                            mime: "image/png")
        }
        var conversacion = ConversacionVLM(titulo: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.041"),
                                           creada: ArgumentosCaptura.ahora(), actualizada: ArgumentosCaptura.ahora(),
                                           modelo: elegido, razonamiento: razonamiento)
        conversacion.mensajes = [
            MensajeConversacionVLM(rol: .usuario, texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.042"),
                                    creado: ArgumentosCaptura.ahora(),
                                    imagenes: referencia.map { [$0] } ?? []),
            MensajeConversacionVLM(rol: .modelo,
                                    texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.043"),
                                    creado: ArgumentosCaptura.ahora(),
                                    razonamiento: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.044"))
        ]
        conversaciones = [conversacion]
        conversacionActivaID = conversacion.id
        texto = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.045")
        estado = .enviando
    }

    /// Siembra solo la hoja de historial; `captura-vlm` conserva su escena y no
    /// cambia sus contenidos ni el estado visible.
    func prepararCapturaHistorial(_ escenario: String, ahora: Date = ArgumentosCaptura.ahora()) throws {
        capturaSimulada = true
        cargado = true
        let modeloCaptura = "org/qwen3.5-0.8b"
        modelo = modeloCaptura
        razonamiento = .medium
        let carpetaDiseno = CarpetaConversacionesVLM(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000001")!,
            nombre: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.046"), creada: ahora.addingTimeInterval(-86_400 * 5)
        )
        let carpetaVision = CarpetaConversacionesVLM(
            id: UUID(uuidString: "A0000000-0000-4000-8000-000000000002")!,
            nombre: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.047"), creada: ahora.addingTimeInterval(-86_400 * 2)
        )
        carpetas = [carpetaDiseno, carpetaVision]

        var paleta = ConversacionVLM(
            id: UUID(uuidString: "B0000000-0000-4000-8000-000000000001")!,
            titulo: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.048"), tituloManual: true,
            creada: ahora.addingTimeInterval(-86_400), actualizada: ahora.addingTimeInterval(-3_600),
            modelo: modeloCaptura, razonamiento: .medium, fijada: true, carpetaID: carpetaDiseno.id
        )
        paleta.mensajes = [
            MensajeConversacionVLM(rol: .usuario, texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.101"),
                                    creado: ahora.addingTimeInterval(-3_600)),
            MensajeConversacionVLM(rol: .modelo,
                                    texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.049"),
                                    creado: ahora.addingTimeInterval(-3_500),
                                    razonamiento: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.102"))
        ]
        let consulta = ConversacionVLM(
            id: UUID(uuidString: "B0000000-0000-4000-8000-000000000002")!,
            titulo: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.050"), tituloManual: true,
            creada: ahora.addingTimeInterval(-86_400 * 2), actualizada: ahora.addingTimeInterval(-86_400 * 2),
            modelo: modeloCaptura, mensajes: [
                MensajeConversacionVLM(rol: .usuario, texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.051"),
                                        creado: ahora.addingTimeInterval(-86_400 * 2)),
                MensajeConversacionVLM(rol: .modelo,
                                        texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.052"),
                                        creado: ahora.addingTimeInterval(-86_400 * 2 + 60))
            ], carpetaID: carpetaVision.id, harness: HarnessChat.omp.rawValue
        )
        let nota = ConversacionVLM(
            id: UUID(uuidString: "B0000000-0000-4000-8000-000000000003")!,
            titulo: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.053"), tituloManual: true,
            creada: ahora.addingTimeInterval(-86_400 * 4), actualizada: ahora.addingTimeInterval(-86_400 * 4),
            modelo: modeloCaptura, mensajes: [
                MensajeConversacionVLM(rol: .usuario, texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.054"),
                                        creado: ahora.addingTimeInterval(-86_400 * 4)),
                MensajeConversacionVLM(rol: .modelo,
                                        texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.055"),
                                        creado: ahora.addingTimeInterval(-86_400 * 4 + 60))
            ]
        )
        switch escenario {
        case "vacio", "error":
            carpetas = []
            conversaciones = []
        default:
            conversaciones = OrdenConversacionesChatVLM.ordenadas([paleta, consulta, nota])
        }
        do {
            try repositorio.guardarCarpetas(carpetas)
            for conversacion in conversaciones { try repositorio.guardar(conversacion) }
        } catch {
            avisoHistorial = TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.056", String(describing: (Self.texto(error)))))
            throw error
        }
        conversacionActivaID = paleta.id
        estado = .listo
        avisoHistorial = nil
        busquedaConversaciones = ""
        busquedaPorSignificadoActiva = false
        buscandoPorSignificado = false
        busquedaPorSignificadoNoDisponible = false
        ordenResultadosPorSignificado = []
        switch escenario {
        case "vacio": break
        case "cargando":
            estado = .cargando
        case "error":
            avisoHistorial = TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.057"))
        case "aviso-semantica":
            busquedaConversaciones = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.058")
            busquedaPorSignificadoActiva = true
            busquedaPorSignificadoNoDisponible = true
        case "resultados-semanticos":
            busquedaConversaciones = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.059")
        case "nueva-carpeta":
            nombreCarpetaEdicion = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.103")
        case "confirmacion-borrado":
            conversacionParaBorrar = nil
        default: break
        }
    }
#endif

#if DEBUG && !BRIDA_SIN_CAPTURAS
    /// Chat de demostración con la memoria activa, para capturar los controles del panel de ajustes.
    func prepararCapturaPanelMemoria() {
        var demo = ConversacionVLM(titulo: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.060"), modelo: modelo ?? "modelo-demo")
        demo.memoriaActiva = true
        conversaciones = [demo]
        conversacionActivaID = demo.id
    }

    /// Una conversación dada, acabada o a medio escribir, para ver cómo se lee. Nunca consulta ni arranca un servicio.
    func prepararCapturaConversacion(_ conversacion: ConversacionVLM, enCurso respuesta: String? = nil) {
        prepararCapturaT33("metricas")
        texto = ""
        conversaciones = [conversacion]
        conversacionActivaID = conversacion.id
        guard let respuesta else { return }
        respuestaEnCurso = respuesta
        streaming = true
        estado = .enviando
    }

    /// Estados para las capturas. Usa fixtures locales y nunca consulta ni arranca un servicio.
    func prepararCapturaT33(_ escenario: String) {
        let escenarios = ["streaming", "codigo", "tabla", "parado", "error", "metricas", "herramienta-pendiente", "confirmacion",
                          "razonamiento-plegado", "razonamiento-desplegado", "limite-razonando"]
        guard escenarios.contains(escenario) else { return }
        capturaSimulada = true
        desplegarRazonamientoEnCaptura = (escenario == "razonamiento-desplegado")
        cargado = true
        permiteDetenerServicio = false
        modelo = "modelo-demo"
        texto = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.061")
        adjuntos = []
        conversacionActivaID = nil
        conversaciones = []
        respuestaEnCurso = ""
        razonamientoEnCurso = ""
        streaming = false
        limpiarTurno()
        let fixtureEstado = Data(#"{"version_contrato":1,"estado":"activo","modelo":"modelo-demo","modelos":[{"id":"modelo-demo","nombre":"Qwen 3.5 0.8B","pico_gib":null,"nota":"local"}],"guarda_contenido":false}"#.utf8)
        servicio = try? JSONDecoder().decode(EstadoServicioVLM.self, from: fixtureEstado)
        razonamiento = .off

        if escenario == "confirmacion" {
            modelo = "qwen3.5-0.8b"
            texto = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.062")
            let datosEstado = Data(#"{"version_contrato":1,"estado":"activo","modelo":"inkling-2-mini","modelos":[{"id":"inkling-2-mini","nombre":"Inkling 2 Mini","pico_gib":18.2},{"id":"qwen3.5-0.8b","nombre":"Qwen 3.5 0.8B","pico_gib":2.4}],"guarda_contenido":false}"#.utf8)
            servicio = try? JSONDecoder().decode(EstadoServicioVLM.self, from: datosEstado)
            confirmacionServicioPendiente = ConfirmacionCargaServicioChatVLM(
                modeloDestino: "qwen3.5-0.8b",
                nombreModeloDestino: "Qwen 3.5 0.8B",
                modeloADescargar: "inkling-2-mini",
                nombreModeloADescargar: "Inkling 2 Mini",
                servicioActivo: true,
                estimacionMemoriaGib: 2.4
            )
            continuacionConfirmacionServicio = .enviar
            estado = .listo
            return
        }

        let usuario = MensajeConversacionVLM(rol: .usuario, texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.063"))
        var mensajes = [usuario]
        switch escenario {
        case "streaming":
            respuestaEnCurso = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.064")
            razonamientoEnCurso = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.065")
            streaming = true
            estado = .enviando
        case "codigo":
            let cerca = String(repeating: String(UnicodeScalar(96)!), count: 3)
            mensajes.append(MensajeConversacionVLM(
                rol: .modelo,
                texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.066", String(describing: (cerca)), String(describing: (cerca)))
            ))
            estado = .listo
        case "tabla":
            mensajes.append(MensajeConversacionVLM(
                rol: .modelo,
                texto: TextosZona02a.t("zona02a.almacenchatvlm.tabla_metricas")
            ))
            estado = .listo
        case "parado":
            mensajes.append(MensajeConversacionVLM(
                rol: .modelo, texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.067"), detenido: true
            ))
            estado = .detenido
        case "error":
            respuestaEnCurso = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.068")
            estado = .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.069")))
        case "metricas":
            mensajes.append(MensajeConversacionVLM(
                rol: .modelo,
                texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.070"),
                metricas: MetricasRespuestaVLM(primerTokenS: 0.42, tokensEntrada: 1_200, tokensSalida: 312,
                                               prefillTokS: 412.7, decodeTokS: 38.2,
                                               memoriaModeloGib: 5.1, memoriaPicoGib: 6.4)
            ))
            estado = .listo
        case "herramienta-pendiente":
            mensajes.append(MensajeConversacionVLM(rol: .modelo, texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.071")))
            let id = "captura-t33-pendiente"
            let impacto = TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.072")
            let huella = "8f1d6b2a5c4e9f0a3b7d1e6c2a9f4b8d5e0c3a7f1b6d2e9c4a8f0b5d3e7c1a6b"
            var traza = TrazaHerramientaChat(nombre: "entrenamiento_lora_cancelar", argumentos: #"{"trabajo_id":"retrato"}"#)
            let expiraMs: Int64 = 1_800_000_000_000
            traza.registrarResultado(#"{"estado":"pendiente_confirmacion","confirmacion":{"id":"captura-t33-pendiente","impacto":"\#(impacto)","nivel":"potencialmente_destructiva","herramienta":"entrenamiento_lora_cancelar","huella":"\#(huella)","expira_ms":\#(expiraMs)}}"#)
            herramientasEnCurso = [traza]
            confirmaciones = [ConfirmacionPendienteAsistente(
                id: id, impacto: impacto, nivel: "potencialmente_destructiva", objetivo: nil,
                herramienta: "entrenamiento_lora_cancelar",
                huella: huella, expiraMs: expiraMs
            )]
            estado = .listo
        case "razonamiento-plegado", "razonamiento-desplegado":
            modelo = "inkling-2-mini"
            razonamiento = .medium
            mensajes = [
                MensajeConversacionVLM(rol: .usuario, texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.073")),
                MensajeConversacionVLM(
                    rol: .modelo,
                    texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.074"),
                    razonamiento: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.075"),
                    metricas: MetricasRespuestaVLM(
                        primerTokenS: 0.38,
                        tokensEntrada: 44,
                        tokensSalida: 492,
                        prefillTokS: 382.4,
                        decodeTokS: 56.8,
                        memoriaModeloGib: 18.2,
                        memoriaPicoGib: 19.1,
                        primerTokenRazonamientoS: 0.38,
                        primerTokenContenidoS: 7.42,
                        tokensRazonamiento: 418
                    )
                ),
            ]
            estado = .listo
        case "limite-razonando":
            modelo = "inkling-2-mini"
            razonamiento = .high
            aplicarLimiteTokensSesion(512)
            mensajes = [
                MensajeConversacionVLM(rol: .usuario, texto: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.076")),
                MensajeConversacionVLM(
                    rol: .modelo,
                    texto: "",
                    razonamiento: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.077"),
                    truncado: true,
                    metricas: MetricasRespuestaVLM(
                        primerTokenS: 0.41,
                        tokensEntrada: 52,
                        tokensSalida: 512,
                        prefillTokS: 364.0,
                        decodeTokS: 54.2,
                        memoriaModeloGib: 18.2,
                        memoriaPicoGib: 19.4,
                        primerTokenRazonamientoS: 0.41,
                        primerTokenContenidoS: nil,
                        tokensRazonamiento: 512
                    )
                ),
            ]
            estado = .truncado
        default:
            return
        }

        let conversacion = ConversacionVLM(
            titulo: TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.104"), modelo: modelo ?? "modelo-demo", mensajes: mensajes
        )
        conversaciones = [conversacion]
        conversacionActivaID = conversacion.id
    }
#endif

    private func prepararServicio(modelo solicitado: String,
                                  autorizacion: ConfirmacionCargaServicioChatVLM? = nil) async throws -> Bool {
        guard !ModoSeguro.activoGlobal else {
            throw ErrorChatVLM.detalle(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.078"))
        }
        guard !capturaSimulada else {
            throw ErrorChatVLM.detalle(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.079"))
        }
        guard let gestorServicio else { return true }
        var actual = try await gestorServicio.estadoServicio()
        servicio = actual
        permiteDetenerServicio = actual.estado == "activo"
        if actual.estado == "aplazado" {
            let motivo = actual.aplazadoMotivo ?? TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.080")
            estado = .aplazado(TextoVivo(motivo))
            throw ErrorChatVLM.aplazado(motivo)
        }
        if actual.estado == "activo", actual.modelo == solicitado {
            guard actual.activoYSeguro else { throw ErrorChatVLM.respuestaNoValida }
            return true
        }

        guard let destino = actual.modelos.first(where: { $0.id == solicitado }) else {
            throw ErrorChatVLM.detalle(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.081"))
        }
        let esActivo = actual.estado == "activo"
        let modeloActivo = esActivo ? actual.modelo : nil
        let nombreModeloActivo = modeloActivo.flatMap { id in
            actual.modelos.first(where: { $0.id == id })?.nombre
        }
        let solicitud = ConfirmacionCargaServicioChatVLM(
            modeloDestino: destino.id,
            nombreModeloDestino: destino.nombre,
            modeloADescargar: modeloActivo,
            nombreModeloADescargar: nombreModeloActivo,
            servicioActivo: esActivo,
            estimacionMemoriaGib: destino.picoGib
        )
        guard autorizacion == solicitud else {
            confirmacionServicioPendiente = solicitud
            estado = .listo
            return false
        }

        estado = .iniciando
        try Task.checkCancellation()
        if actual.estado == "activo", actual.modelo != solicitado {
            _ = try await gestorServicio.pararServicio()
            actual = try await gestorServicio.estadoServicio()
            servicio = actual
            permiteDetenerServicio = actual.estado == "activo"
            try Task.checkCancellation()
        }
        if actual.estado == "aplazado" {
            let motivo = actual.aplazadoMotivo ?? TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.105")
            estado = .aplazado(TextoVivo(motivo))
            throw ErrorChatVLM.aplazado(motivo)
        }
        if actual.estado != "activo" {
            try Task.checkCancellation()
            actual = try await gestorServicio.iniciarServicio(modelo: solicitado)
        }
        if actual.estado == "aplazado" {
            let motivo = actual.aplazadoMotivo ?? TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.105")
            estado = .aplazado(TextoVivo(motivo))
            throw ErrorChatVLM.aplazado(motivo)
        }
        guard actual.activoYSeguro, actual.modelo == solicitado else {
            if actual.errorCodigo == "ocupado" { throw ErrorChatVLM.ocupado }
            // El servicio informa por qué no pudo cargar; el error lleva el motivo real en vez de
            // un texto genérico, y el mensaje registrado deja «Reintentar».
            if let motivo = actual.errorMensaje, !motivo.isEmpty {
                throw ErrorChatVLM.detalle(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.082", String(describing: (destino.nombre)), String(describing: (motivo))))
            }
            throw ErrorChatVLM.respuestaNoValida
        }
        servicio = actual
        permiteDetenerServicio = true
        confirmacionServicioPendiente = nil
        estado = .listo
        return true
    }

    private func prepararServicioParaContinuar(
        modelo: String,
        continuacion: ContinuacionConfirmacionServicio
    ) async -> Bool {
        guard !turnoConHerramientas else { return true }
        do {
            guard try await prepararServicio(modelo: modelo) else {
                // La misma autocarga del primer prompt cuando la confirmación es segura (no hay
                // nada que sustituir ni descargar): «Reintentar», «Regenerar» y los seguimientos
                // continúan sin pasos manuales. Si la solicitud cambió, la confirmación nueva es
                // la real y se fija la continuación de siempre.
                if let pendiente = confirmacionServicioPendiente, pendiente.modeloADescargar == nil,
                   try await prepararServicio(modelo: modelo, autorizacion: pendiente) {
                    return true
                }
                continuacionConfirmacionServicio = continuacion
                return false
            }
            return true
        } catch let error as ErrorChatVLM {
            estado = Self.estado(error)
            return false
        } catch {
            estado = .error(TextoVivo(Self.texto(error)))
            return false
        }
    }

    /// Qué necesita el envío con el modelo elegido del servicio local. Reutiliza
    /// `prepararServicio` — el único mecanismo de carga — y aquí nunca carga: solo decide. El
    /// caso seguro (servicio parado, nada que sustituir ni descargar) se autocarga desde
    /// `enviar()`; el caso de sustitución pide la confirmación de siempre.
    private enum DecisionServicioEnvio {
        /// El servicio ya sirve el modelo, o el turno va con herramientas: enviar directo.
        case servido
        /// No hay nada que sustituir ni descargar: el envío mismo autoriza la carga.
        case autocarga(ConfirmacionCargaServicioChatVLM)
        /// Hay otro modelo activo: se pide la confirmación de antes de registrar nada.
        case confirmar
        /// El servicio no se pudo preparar (aplazado, ocupado, no disponible): `estado` ya dice por qué.
        case fallo
    }

    private func decidirServicioParaEnvio(modelo: String) async -> DecisionServicioEnvio {
        guard !turnoConHerramientas else { return .servido }
        do {
            if try await prepararServicio(modelo: modelo) { return .servido }
            guard let pendiente = confirmacionServicioPendiente, pendiente.modeloADescargar == nil else {
                continuacionConfirmacionServicio = .enviar
                return .confirmar
            }
            return .autocarga(pendiente)
        } catch let error as ErrorChatVLM {
            estado = Self.estado(error)
            return .fallo
        } catch {
            estado = .error(TextoVivo(Self.texto(error)))
            return .fallo
        }
    }

    /// Estado visible mientras se carga el modelo elegido. La burbuja en curso aparece
    /// justo debajo del mensaje ya registrado: la carga nunca es silencio.
    private func iniciarCargaModelo() {
        cancelandoTurno = false
        streaming = true
        busquedaEnCurso = nil
        respuestaEnCurso = ""
        razonamientoEnCurso = ""
        herramientasEnCurso = []
        estado = .iniciando
    }

    func cancelarConfirmacionServicio() {
        guard confirmacionServicioPendiente != nil else { return }
        confirmacionServicioPendiente = nil
        continuacionConfirmacionServicio = nil
    }

    @discardableResult
    func confirmarPreparacionServicio() -> Task<Void, Never>? {
        // «Cargar y continuar» sin continuación (carga desde Chatear) también carga: la persona ya lo ha aprobado.
        guard let solicitud = confirmacionServicioPendiente else { return nil }
        let continuacion = continuacionConfirmacionServicio
        confirmacionServicioPendiente = nil
        continuacionConfirmacionServicio = nil
        let tarea = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard try await self.prepararServicio(modelo: solicitud.modeloDestino,
                                                      autorizacion: solicitud) else {
                    self.continuacionConfirmacionServicio = continuacion
                    return
                }
                if let continuacion { await self.continuarDespuesDeConfirmar(continuacion) }
            } catch is CancellationError {
                self.estado = .detenido
            } catch let error as ErrorChatVLM {
                self.estado = Self.estado(error)
            } catch {
                self.estado = .error(TextoVivo(Self.texto(error)))
            }
            self.tareaEnvio = nil
        }
        tareaEnvio = tarea
        return tarea
    }

    private func continuarDespuesDeConfirmar(_ continuacion: ContinuacionConfirmacionServicio) async {
        switch continuacion {
        case .enviar:
            await enviar()
        case .seguimiento(let mensaje):
            await enviarSeguimiento(mensaje)
        case .responder(let conversacion):
            await responderEnTarea(conversacion)
        }
    }

    @discardableResult
    private func guardar(_ nueva: ConversacionVLM) -> Bool {
        var conversacion = nueva
        // El turno en curso trabaja con su copia, de antes de anotarlo.
        if conversaciones.first(where: { $0.id == nueva.id })?.leyoDeFuera == true { conversacion.leyoDeFuera = true }
        do {
            try repositorio.guardar(conversacion)
            if let indice = conversaciones.firstIndex(where: { $0.id == conversacion.id }) {
                conversaciones[indice] = conversacion
            } else {
                conversaciones.append(conversacion)
            }
            conversaciones = OrdenConversacionesChatVLM.ordenadas(conversaciones)
            indexadorSpotlight.indexarChats([conversacion])
            avisoHistorial = nil
            anunciarCambioDeHistorial()
            return true
        } catch {
            avisoHistorial = TextoVivo(Self.texto(error))
            estado = .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.083", String(describing: (Self.texto(error))))))
            return false
        }
    }

    func aplicarLimiteTokensSesion(_ nuevo: Int) {
        limiteTokensSesion = nuevo
    }

    private static func solicitud(conversacion: ConversacionVLM,
                                  razonamiento: RazonamientoVLM,
                                  perfil: ParametrosChatPerfil? = nil,
                                  ajustes: AjustesConversacionChatVLM,
                                  maxTokens: Int? = nil,
                                  contextoAdicional: String? = nil,
                                  conHerramientas: Bool = false,
                                  ve: Bool = true,
                                  imagenesPreparadas: [String]? = nil,
                                  imagenesLeidas: [AdjuntoDocumentoConversacionVLM]? = nil) async throws -> SolicitudChatVLM {
        guard let ultimo = conversacion.mensajes.last, ultimo.rol == .usuario else {
            throw ErrorChatVLM.respuestaNoValida
        }
        let imagenesReferencia: [ReferenciaImagenConversacionVLM]
        if !ultimo.imagenes.isEmpty {
            imagenesReferencia = ultimo.imagenes
        } else {
            imagenesReferencia = conversacion.mensajes.last(where: { $0.rol == .usuario && !$0.imagenes.isEmpty })?.imagenes ?? []
        }
        guard imagenesReferencia.count <= 4 else { throw ErrorChatVLM.respuestaNoValida }
        // A un modelo que no ve se le da el texto que se lee en las imágenes.
        let dataURIs: [String]
        let leidas: [AdjuntoDocumentoConversacionVLM]
        if ve {
            if let imagenesPreparadas, imagenesPreparadas.count == imagenesReferencia.count {
                dataURIs = imagenesPreparadas
            } else {
                dataURIs = try await prepararDataURIs(imagenesReferencia)
            }
            leidas = []
        } else {
            dataURIs = []
            if let imagenesLeidas, imagenesLeidas.count == imagenesReferencia.count {
                leidas = imagenesLeidas
            } else {
                leidas = try await leerTexto(de: imagenesReferencia)
            }
        }
        // Una respuesta agotada razonando tiene `texto` vacío pero conserva `razonamiento`.
        // No se descarta: se reenvía como turno del modelo con su pensamiento parcial para
        // que el modelo siga donde lo dejó al pedir «Continuar».
        let todos = conversacion.mensajes.dropLast()
            .filter { $0.rol == .usuario || !$0.texto.isEmpty || $0.tieneRazonamiento }
        // La sesión con herramientas guarda la conversación: tiene que verla entera para saber si es la misma.
        let anteriores = conHerramientas ? Array(todos) : Array(todos.suffix(39))
        let mensajes = anteriores.map {
            MensajeSolicitudVLM(rol: $0.rol == .usuario ? .usuario : .modelo,
                                texto: textoConDocumentos($0.texto, documentos: $0.documentos),
                                razonamiento: $0.rol == .modelo ? $0.razonamiento : nil, clave: clave($0))
        } + [MensajeSolicitudVLM(
            rol: .usuario,
            texto: Self.mensajeDeEnvio(textoConDocumentos(ultimo.texto, documentos: ultimo.documentos + leidas),
                                       contextoAdicional: contextoAdicional),
            imagenes: dataURIs,
            clave: clave(ultimo)
        )]
        return SolicitudChatVLM(mensajes: mensajes, maxTokens: maxTokens ?? ajustes.maxTokens,
                                razonamiento: razonamiento, temperatura: ajustes.temperature,
                                topP: ajustes.topP, sistema: ajustes.systemPrompt, perfil: perfil)
    }

    /// Qué mensaje es y qué dice: al editarlo conserva su identidad, pero ya no es el mismo.
    private static func clave(_ mensaje: MensajeConversacionVLM) -> String { "\(mensaje.id)\n\(mensaje.texto)" }

    private nonisolated static func textoConDocumentos(_ texto: String,
                                                       documentos: [AdjuntoDocumentoConversacionVLM]) -> String {
        guard !documentos.isEmpty else { return texto }
        let bloques = ([TextosZona02a.t("chat.documentos.son-datos")] + documentos.map { documento in
            TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.084", MarcasAjenas.quitar(documento.nombre),
                            documento.etiquetaTipo, MarcasAjenas.quitar(documento.contenido))
        }).joined(separator: "\n\n")
        return texto.isEmpty ? bloques : TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.085", String(describing: (texto)), String(describing: (bloques)))
    }

    nonisolated static func mensajeDeEnvio(_ pregunta: String, contextoAdicional: String?) -> String {
        guard let contextoAdicional, !contextoAdicional.isEmpty else { return pregunta }
        return "\(pregunta)\n\n\(contextoAdicional)"
    }

    /// Una fuente del proyecto dentro del mensaje: ni el archivo ni la colección ni el texto abren un turno.
    nonisolated static func bloqueFuenteProyecto(numero: Int, _ fragmento: FragmentoDocumento, texto: String,
                                                 coleccion: String) -> String {
        let ubicacion = fragmento.pagina.map { TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.086", String($0)) }
            ?? fragmento.linea.map { TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.087", String($0)) } ?? "fragmento"
        return TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.088", String(numero), MarcasAjenas.quitar(fragmento.archivo),
                               ubicacion, MarcasAjenas.quitar(coleccion), MarcasAjenas.quitar(texto))
    }

    private nonisolated static func recuperarContextoProyecto(
        contexto: ContextoChatProyecto,
        pregunta: String
    ) async throws -> String? {
        guard !contexto.coleccionesID.isEmpty else { return nil }
        let cliente = BackendCliente()
        let listado = try await cliente.listarDocumentos()
        guard listado.estado == "ok", listado.error == .ninguno else { return nil }

        let idsAutorizados = Set(contexto.coleccionesID)
        let colecciones = listado.colecciones.filter {
            idsAutorizados.contains($0.id) && $0.estado == "listo"
        }.prefix(6)
        guard !colecciones.isEmpty else { return nil }

        var bloques: [String] = []
        var caracteres = 0
        for coleccion in colecciones {
            let respuesta = try await cliente.consultarDocumentos(
                id: coleccion.id,
                entrada: EntradaConsultarDocumentos(consulta: String(pregunta.prefix(500)), k: 3)
            )
            guard respuesta.estado == "ok", respuesta.error == .ninguno else { continue }
            for fragmento in respuesta.resultados.prefix(3) {
                let texto = String(fragmento.fragmento.prefix(2_000))
                guard !texto.isEmpty else { continue }
                let bloque = bloqueFuenteProyecto(numero: bloques.count + 1, fragmento, texto: texto, coleccion: coleccion.nombre)
                let restante = 8_000 - caracteres
                guard restante > 0 else { break }
                let acotado = String(bloque.prefix(restante))
                bloques.append(acotado)
                caracteres += acotado.count
                if caracteres >= 8_000 { break }
            }
            if caracteres >= 8_000 { break }
        }
        guard !bloques.isEmpty else { return nil }
        return TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.089", String(describing: (contexto.proyecto)), String(describing: (bloques.joined(separator: "\n\n"))), String(describing: (pregunta)))
    }

    private static func prepararDataURIs(_ referencias: [ReferenciaImagenConversacionVLM]) async throws -> [String] {
        var resultado: [String] = []
        for referencia in referencias {
            let datos = try await Task.detached(priority: .userInitiated) {
                try leerImagen(referencia)
            }.value
            guard let mime = FirmaImagenChatVLM.mime(datos.prefix(12)), FirmaImagenChatVLM.admitidos.contains(mime) else {
                throw ErrorAdjuntoChatVLM.imagenInvalida(referencia.nombre)
            }
            var datosFinal = datos
            var mimeFinal = mime
            if FirmaImagenChatVLM.transcodificable(mime) {
                datosFinal = try ImagenChatVLM.transcodificarAJPEG(datos, nombre: referencia.nombre,
                                                                   maximo: ErrorChatVLM.maximoImagen)
                mimeFinal = "image/jpeg"
                guard let cabecera = FirmaImagenChatVLM.mime(datosFinal.prefix(12)), cabecera == "image/jpeg" else {
                    throw ErrorAdjuntoChatVLM.imagenInvalida(referencia.nombre)
                }
            }
            guard datosFinal.count <= ErrorChatVLM.maximoImagen else {
                throw ErrorAdjuntoChatVLM.demasiadoGrande(referencia.nombre, datosFinal.count)
            }
            resultado.append("data:\(mimeFinal);base64,\(datosFinal.base64EncodedString())")
        }
        return resultado
    }

    enum ResultadoLeerTexto: Sendable {
        case ok([AdjuntoDocumentoConversacionVLM])
        case fallo([String])
    }

    @concurrent
    private nonisolated static func leerTextoParaEnvio(
        _ referencias: [ReferenciaImagenConversacionVLM]
    ) async -> ResultadoLeerTexto {
        var leidas: [AdjuntoDocumentoConversacionVLM] = []
        var errores: [String] = []
        for referencia in referencias {
            do {
                let datos = try leerImagen(referencia)
                do {
                    let texto = try LectorAdjuntosAsistente.leer(.pegado(datos), tipo: .captura)
                    leidas.append(AdjuntoDocumentoConversacionVLM(nombre: referencia.nombre, tipo: .imagen, contenido: texto))
                } catch {
                    if error == .sinTexto {
                        errores.append(ErrorAdjuntoChatVLM.sinTextoNoVision(referencia.nombre).mensaje)
                    } else {
                        errores.append(error.mensaje(referencia.nombre))
                    }
                }
            } catch {
                errores.append(error.mensaje)
            }
        }
        return errores.isEmpty ? .ok(leidas) : .fallo(errores)
    }

    @concurrent
    private nonisolated static func leerTexto(
        de referencias: [ReferenciaImagenConversacionVLM]
    ) async throws -> [AdjuntoDocumentoConversacionVLM] {
        switch await leerTextoParaEnvio(referencias) {
        case .ok(let leidas): return leidas
        case .fallo(let mensajes): throw ErrorChatVLM.detalle(mensajes.joined(separator: "\n"))
        }
    }

    private nonisolated static func leerImagen(
        _ referencia: ReferenciaImagenConversacionVLM
    ) throws(ErrorAdjuntoChatVLM) -> Data {
        let rutaOriginal = URL(fileURLWithPath: referencia.ruta, isDirectory: false)
        let url: URL
        var bookmarkObsoleto = false
        if let bookmark = referencia.bookmark {
            do {
                url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope],
                              relativeTo: nil, bookmarkDataIsStale: &bookmarkObsoleto)
            } catch {
                throw .noEncontrado(referencia.nombre)
            }
        } else {
            url = rutaOriginal
        }
        let acceso = url.startAccessingSecurityScopedResource()
        defer { if acceso { url.stopAccessingSecurityScopedResource() } }
        let inspeccion = try ArchivoAdjuntoChatVLM.inspeccionar(url, maximo: ErrorChatVLM.maximoImagen)
        guard let mime = FirmaImagenChatVLM.mime(inspeccion.cabecera), FirmaImagenChatVLM.admitidos.contains(mime) else {
            throw .imagenInvalida(referencia.nombre)
        }
        let datos: Data
        do {
            datos = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw .lectura(.ilegible, referencia.nombre)
        }
        guard datos.count == inspeccion.tamano else { throw .lectura(.ilegible, referencia.nombre) }
        return datos
    }

    private static func estado(_ error: ErrorChatVLM) -> EstadoInteraccionChatVLM {
        switch error {
        case let .detalle(mensaje): .error(TextoVivo(mensaje))
        case let .aplazado(motivo): .aplazado(TextoVivo(motivo))
        case .ocupado: .ocupado
        case .cuerpoDemasiadoGrande: .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.090", FormatoNumeros.bytes(ErrorChatVLM.maximoCuerpo))))
        case let .imagenNoValida(nombre): .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.091", nombre, FormatoNumeros.bytes(ErrorChatVLM.maximoImagen))))
        case .urlNoPermitida, .cabeceraNoPermitida, .servicioNoEfimero:
            .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.092")))
        case .respuestaNoValida: .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.093")))
        case .transporte: .error(TextoVivo(TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.094")))
        }
    }

    private static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(codigo, mensaje):
                return codigo == "ocupado" ? TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.095") : mensaje
            case .datosNoValidos: return TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.096")
            case .confirmacionInvalida: return TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.097")
            }
        }
        if let runner = error as? RunnerError, case .tiempoAgotado = runner {
            return TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.098")
        }
        return TextosZona02a.t("zona02a.chatvlmalmacenchatvlmswift.106")
    }
}

/// Token del aviso de historial fuera del almacén observable. `@unchecked Sendable`
/// porque solo se lee y escribe desde el hilo principal (init, `deinit` y cola .main).
private final class CajaObservadorHistorial: @unchecked Sendable {
    nonisolated(unsafe) var tokens: [NSObjectProtocol] = []
}
