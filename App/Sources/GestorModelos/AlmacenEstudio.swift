//
//  AlmacenEstudio.swift — estado del Estudio de generación
//
//  Una sola instancia compartida: el borrador y el trabajo en curso sobreviven
//  al cambiar de sección mientras Brida siga abierta, y la ficha de Civitai
//  puede rellenarlo. Nada se escribe a disco por abrir la sección: solo se leen
//  `generar-recursos` y la galería de la biblioteca. El trabajo se consulta
//  mientras está activo y la consulta termina con él.
//
//  Troceo estructural: aquí viven la declaración de la clase, sus propiedades
//  almacenadas y su init. El resto se reparte en las extensiones
//  AlmacenEstudio+Tipos / +Logica / +Imagen / +Video / +Musica / +Ejecucion /
//  +Capturas. Sin cambios de comportamiento: mismo código, mismo orden interno
//  y misma documentación.

import AppKit
import Foundation
import GestorModelosCore
import Observation

// MARK: - Almacén

@Observable
@MainActor
final class AlmacenEstudio {
    static let compartido = AlmacenEstudio()

    enum Carga: Equatable { case sinLeer, cargando, listo, error(String) }

    let cliente: BackendCliente
    @ObservationIgnored @RutaDeBrida var raizGaleria: URL
    let estilos: AlmacenEstilosEstudio
    let glosarioPrompt: AlmacenGlosarioPrompt

    var mostrandoGestionEstilos = false
    var recomendado: RecomendadoEstudio?
    var mostrandoHistorialEstudio = false
    var mostrandoGlosarioPrompt = false

    // Estado de traducción al inglés y mejora de prompt con glosario fijado.
    var operacionPromptEnCurso: OperacionPromptEstudio?
    var avisoPromptGlosario: String?
    var errorPromptGlosario: String?
    @ObservationIgnored var tareaOperacionPrompt: Task<Void, Never>?
    /// Identidad de la operación vigente: cada una limpia el estado solo si sigue siendo la suya.
    @ObservationIgnored var idOperacionPrompt: UUID?

    // Vista previa antes de reemplazar el prompt, deshacer por modalidad y
    // «traducir al inglés al generar» respetando el glosario de términos fijados.
    var previaPrompt: PreviaPromptEstudio?
    var pilasDeshacerPrompt: [ModalidadMejoraPrompt: [String]] = [:]
    var traducirAlGenerarImagen: Bool
    var traducirAlGenerarVideo: Bool
    /// Texto ya traducido para enviar: solo vale mientras el prompt siga siendo el original.
    @ObservationIgnored var promptPreparado: [ModalidadMejoraPrompt: PromptPreparadoGenerar] = [:]
    @ObservationIgnored let preferenciasPrompt: any PreferenciasPromptEstudioProtocolo

    // Instantánea de recuperación (borrador + trabajo) en disco.
    @ObservationIgnored var almacenRecuperacion: AlmacenRecuperacionEstudio
    @ObservationIgnored var recuperacionIniciada = false
    @ObservationIgnored var numeradorSnapshot = 0
    @ObservationIgnored var tareaSnapshot: Task<Void, Never>?
    /// Modo seguro: fijado por la aplicación (argumento o preferencia).
    var modoSeguroActivo = false
    /// Lo escrito en las modalidades que no guarda la cola: Texto, Voz y las piezas de 3D.
    @ObservationIgnored private(set) lazy var borradores = AlmacenBorradoresMensaje(registro: almacenRecuperacion)
    /// Mientras se restaura la instantánea, ningún cambio programa un autosave.
    @ObservationIgnored var suprimirSnapshot = false

    var modalidad: ModalidadEstudio = .imagen {
        didSet {
            if oldValue != modalidad { cambiarBorradorCola(de: oldValue, a: modalidad) }
            programarSnapshotRecuperacion()
            programarGuardadoBorradorCola()
        }
    }
    /// Submodo de Imagen, limitado a los modos que publican las plantillas.
    var modoImagen: ModoGeneracion = .txt2img { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    /// Borrador de Vídeo, separado del de Imagen.
    var modoVideo: ModoGeneracion = .txt2vid { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var modeloVideoId: String = "" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var parametrosVideo = ParametrosFormulario(ancho: 832, alto: 480, pasos: 20) { didSet { avisoAjusteMemoria = nil; programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var entradaVideo: EntradaImagenEstudio? { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    /// Último fotograma del modo `flf2vid`, separado del primero.
    var entradaVideoFinal: EntradaImagenEstudio? { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    /// Ranura a la que va el archivo elegido o soltado.
    var rolArchivoPorConfirmar: RolFotogramaVideo = .inicial
    var componentesElegidos: [String: String] = [:] { didSet { programarGuardadoBorradorCola() } }
    var lorasVideo: [LoRAEnPila] = [] { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var ajusteAceleradoraVideo: AjusteAceleradora?
    var videos: [EntradaVideoGaleria] = []
    var videoSeleccionado: String? { didSet { if videoSeleccionado != nil { olvidarFallo(de: .video) } } }
    /// Motivo de aplazamiento comunicado por el backend (espera de memoria).
    var motivoAplazadoVideo: String?
    /// Solo capturas: muestra de mp4 inyectada, nunca una salida de Brida.
    var videoFixtureRuta: String?
    /// Borrador de Música.
    var modoMusica: ModoGeneracion = .txt2music { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var modeloMusicaId: String = "" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var letra: String = "" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var duracionMusica: Double = 30 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var pasosMusica: Int = 30 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var bpmMusica: Int = 120 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var compasMusica: String = "4" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var idiomaMusica: String = "es" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    /// ACE Music: «no» pide letra; «sí» genera la canción entera sin letra.
    var instrumentalMusica: String = "no" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var tonalidadMusica: String = TextosZona02a.t("zona02a.almacenestudioswift.001") { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var semillaMusica: Int = 0 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var semillaMusicaFija = false { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var entradaAudioMusica: EntradaImagenEstudio? { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var acompanamiento = AjustesAcompanamiento() { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    /// La pista elegida se está convirtiendo.
    var preparandoPista = false
    @ObservationIgnored var pesosAcompanamiento: AlmacenLoteDescarga = .compartido(LoteBrida.magenta)
    @ObservationIgnored var loteDePlantilla: @MainActor (String) -> AlmacenLoteDescarga = AlmacenLoteDescarga.compartido
    var musicaFixtureRuta: String?
    /// Borrador de Audio general (Stable Audio por ComfyUI): texto a audio y transformación.
    var modoAudio: ModoGeneracion = .txt2audio { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var modeloAudioId: String = "" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var duracionAudio: Double = 8 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var pasosAudio: Int = 8 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var denoiseAudio: Double = 0.6 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var semillaAudio: Int = 0 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var semillaAudioFija = false { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var entradaAudioAudio: EntradaImagenEstudio? { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    /// Borrador de Efectos de sonido (Stable Audio SFX por ComfyUI).
    var modoSFX: ModoGeneracion = .txt2sfx { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var modeloSFXId: String = "" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var duracionSFX: Double = 6 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var pasosSFX: Int = 8 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var semillaSFX: Int = 0 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var semillaSFXFija = false { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var carga: Carga = .sinLeer
    var recursos: RespuestaRecursosGenerar? { didSet { modelosHechos = nil } }
    /// Los de imagen, ya filtrados y en orden. Abrir el Estudio los pide una docena de veces.
    @ObservationIgnored var modelosHechos: (modo: ModoGeneracion, lista: [RecursoGenerar])?

    // Estado preparado y descargas de `plan ejecutar` por componente, imagen y
    // vídeo por separado. El contenedor conserva la revisión y la tarea
    // vigentes.
    struct ContextoComponentes {
        var respuesta: RespuestaComponentes?
        var resolviendo = false
        var error: String?
        var trabajos: [SeguimientoComponenteEstudio] = []
        var mostrandoConfirmacion = false
        var revision = 0
        var tarea: Task<Void, Never>?
    }

    var estadoComponentesImagen = ContextoComponentes()
    var estadoComponentesVideo = ContextoComponentes()
    @ObservationIgnored var sembrandoCapturaComponentes = false
    #if !BRIDA_SIN_CAPTURAS
    /// Inventario de dos fotogramas sembrado por una captura: `cargar` y la
    /// lectura de memoria no lo sustituyen por el inventario real.
    @ObservationIgnored var inventarioCapturaSembrado = false
    #endif

    // Accesos con los nombres históricos de Imagen (pruebas y vistas).
    var respuestaComponentes: RespuestaComponentes? {
        get { estadoComponentesImagen.respuesta }
        set { estadoComponentesImagen.respuesta = newValue }
    }
    var resolviendoComponentes: Bool {
        get { estadoComponentesImagen.resolviendo }
        set { estadoComponentesImagen.resolviendo = newValue }
    }
    var errorComponentes: String? {
        get { estadoComponentesImagen.error }
        set { estadoComponentesImagen.error = newValue }
    }
    var trabajosComponentes: [SeguimientoComponenteEstudio] {
        get { estadoComponentesImagen.trabajos }
        set { estadoComponentesImagen.trabajos = newValue }
    }
    var mostrandoConfirmacionComponentes: Bool {
        get { estadoComponentesImagen.mostrandoConfirmacion }
        set { estadoComponentesImagen.mostrandoConfirmacion = newValue }
    }
    var tareaComponentes: Task<Void, Never>? {
        get { estadoComponentesImagen.tarea }
        set { estadoComponentesImagen.tarea = newValue }
    }
    var revisionComponentes: Int {
        get { estadoComponentesImagen.revision }
        set { estadoComponentesImagen.revision = newValue }
    }

    // Borrador de Imagen (solo en memoria).
    /// Los controles arrancan con los `defecto` de la plantilla; el perfil de
    /// Brida se aplica solo si la persona lo pide y se etiqueta como tal.
    var usandoPerfilBrida = false
    var modeloId: String = "" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var prompt: String = "" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var negativo: String = "" { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var parametros = ParametrosFormulario(ancho: 1024, alto: 1024, pasos: 20) { didSet { avisoAjusteMemoria = nil; programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var semillaFija = false { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var semilla: Int = 0 { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var loras: [LoRAEnPila] = [] { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    var ajusteAceleradoraImagen: AjusteAceleradora?
    /// Entrada de img2img / inpaint / upscale, ya validada.
    var entradaImagen: EntradaImagenEstudio? { didSet { programarSnapshotRecuperacion(); programarGuardadoBorradorCola() } }
    /// Máscara de inpaint: pincel y goma sobre la vista previa.
    var mascara = MascaraEstudio() { didSet { programarGuardadoBorradorCola() } }
    @ObservationIgnored let archivoMascara = ArchivoMascara()
    var errorEntrada: String?
    /// Confirmación pendiente de un archivo soltado antes de copiarlo.
    var archivoPorConfirmar: URL?
    /// Aviso de lo que se copió de una receta externa y lo que no se reconoció.
    var avisoReceta: String? {
        didSet {
            modalidadAviso = modalidad
            if avisoReceta == nil { vueltaFormulario = nil }
        }
    }
    var modalidadAviso: ModalidadEstudio = .imagen
    /// Lo que había antes de cargar la receta; se va cuando se cierra el aviso, no cuando cambia.
    var vueltaFormulario: VueltaFormularioEstudio?
    /// Receta de un flujo de ComfyUI que la vista tiene que abrir en su ficha.
    var recetaDeFlujo: RecetaDeFlujo?

    // Trabajo y resultado.
    var trabajo: TrabajoEstudio? {
        didSet {
            programarSnapshotRecuperacion()
            if let trabajo, trabajo.jobId != oldValue?.jobId {
                // Lo elegido antes no puede tapar lo que se acaba de pedir, ni el error de otra creación salir en esta.
                seleccionar(nil, de: trabajo.modalidad)
                fallos[trabajo.modalidad] = nil
                errorGestionEfimera = nil
            }
            guard oldValue?.estado != trabajo?.estado, let estado = trabajo?.estado else { return }
            switch estado {
            case .fallido, .error:
                erroresConsecutivosHaz += 1
                ultimaSenalHaz = Date.timeIntervalSinceReferenceDate
            case .aceptado:
                cancelacionesMismaSolicitudHaz = 0
            case .completado:
                Task { await leerMedidas() }
                erroresConsecutivosHaz = 0
                reintentosConsecutivosHaz = 0
                cancelacionesMismaSolicitudHaz = 0
                ultimaSenalHaz = nil
            case .ejecutando, .cancelando, .cancelado:
                break
            }
        }
    }
    var enviando = false
    var trabajoEnCurso: Bool { enviando || trabajo?.estado.hazBordeActivo == true }
    /// De qué modalidad es lo que está en marcha, también mientras se envía y aún no hay trabajo; `nil` si no hay nada.
    var modalidadEnMarcha: ModalidadEstudio? {
        guard trabajoEnCurso else { return nil }
        if let id = idElementoActivoCola, let elemento = colaEstudio.elemento(id) { return ModalidadEstudio(rawValue: elemento.contenido.modalidad.rawValue) }
        return trabajo?.estado.hazBordeActivo == true ? trabajo?.modalidad : nil
    }
    private(set) var erroresConsecutivosHaz = 0
    private(set) var reintentosConsecutivosHaz = 0
    var cancelacionesMismaSolicitudHaz = 0
    var ultimaSenalHaz: TimeInterval?
    var senalesHazBorde: SenalesEstadoHaz {
        SenalesEstadoHaz(reintentosConsecutivos: reintentosConsecutivosHaz,
                         erroresConsecutivos: erroresConsecutivosHaz,
                         cancelacionesMismaSolicitud: cancelacionesMismaSolicitudHaz,
                         ultimaSenal: ultimaSenalHaz)
    }
    /// Lo que impidió la última petición, y de qué modalidad era: en las demás no se cuenta.
    var errorEnvio: String? { didSet { modalidadErrorEnvio = modalidad } }
    private(set) var modalidadErrorEnvio: ModalidadEstudio = .imagen
    /// La última creación que no salió, por modalidad, hasta que se pide otra o se mira algo ya hecho.
    var fallos: [ModalidadEstudio: FalloCreacion] = [:]
    /// Aviso visible cuando el veredicto «no cabe» se respondió aligerando la
    /// receta (qué cambió y qué pulsar ahora).
    var avisoAjusteMemoria: String?
    var errorGestionEfimera: String?
    var gestionEfimeraId: String?
    /// Preferencia local sincronizada por `VistaEstudio`; verdadero conserva las salidas directamente.
    var guardarSiempreAutomaticamente = false
    var galeria: [EntradaGaleria] = []
    var galeriaLeida = false
    let medidas = MedidasEstudio()
    /// Salida mostrada en grande: la del trabajo o una de la galería.
    var seleccionGaleria: String? { didSet { if seleccionGaleria != nil { olvidarFallo(de: .imagen) } } }

    // Estado, persistencia y resultados conservados por elemento. La extensión de cola mantiene el
    // despacho `generar` y `trabajo` serializado; estas propiedades pertenecen al almacén
    // compartido.
    var colaEstudio = ColaEstudio.vacia()
    var avisoCargaColaEstudio: AvisoCargaCola?
    var errorColaEstudio: String?
    var resultadosColaEstudio: [UUID: TrabajoEstudio] = [:]
    @ObservationIgnored var repositorioColaEstudio: any RepositorioColaEstudioProtocolo
    @ObservationIgnored var colaEstudioCargada = false
    @ObservationIgnored var aplicandoBorradorCola = false
    @ObservationIgnored var idElementoActivoCola: UUID?
    /// Pendiente señalado con «Hacer esta ahora»: se despacha aunque la cola siga en pausa.
    @ObservationIgnored var elementoUrgenteCola: UUID?
    @ObservationIgnored var tareaGuardadoCola: Task<Void, Never>?
    /// Aparte del borrador: el avance de un trabajo no debe cancelar la máscara que se está dibujando.
    @ObservationIgnored var tareaGuardadoEstadoCola: Task<Void, Never>?
    @ObservationIgnored var tareaMascaraCola: Task<Void, Never>?
    @ObservationIgnored var tareaDespachoCola: Task<Void, Never>?

    /// Compatibilidad legada con las pruebas y vistas de la etapa 1: el valor
    /// real viene de `motores.*.aplica_lora` en `generar-recursos`.
    static let motorAplicaLoRA = false

    var observador: Task<Void, Never>?
    @ObservationIgnored let presencia = PresenciaDeVista()
    @ObservationIgnored let lectura = LecturaCompartida()
    let firmador: any FirmadorConfirmacionesBrida
    /// Pila compartida para los cambios de LoRA del borrador de Imagen.
    @ObservationIgnored let deshacer: PilaDeshacer

    /// Llamado al arrancar un trabajo de generación, con el repo del modelo
    /// (nil si no lo tiene) y la clave de la modalidad. Lo inyecta la app; el
    /// almacén no conoce Recomendados.
    var alRegistrarUso: ((String?, String) -> Void)?

    init(cliente: BackendCliente = BackendCliente(),
         raizGaleria: URL = GaleriaGeneraciones.raiz,
         firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida,
         deshacer: PilaDeshacer = .compartida,
         estilos: AlmacenEstilosEstudio = .compartido,
         glosarioPrompt: AlmacenGlosarioPrompt = .compartido,
         repositorioColaEstudio: any RepositorioColaEstudioProtocolo = RepositorioColaEstudio(),
         almacenRecuperacion: AlmacenRecuperacionEstudio = .compartido,
         preferenciasPrompt: any PreferenciasPromptEstudioProtocolo = PreferenciasPromptEstudioUserDefaults()) {
        self.cliente = cliente
        _raizGaleria = RutaDeBrida(raizGaleria)
        self.firmador = firmador
        self.deshacer = deshacer
        self.estilos = estilos
        self.glosarioPrompt = glosarioPrompt
        self.repositorioColaEstudio = repositorioColaEstudio
        self.almacenRecuperacion = almacenRecuperacion
        self.preferenciasPrompt = preferenciasPrompt
        self.traducirAlGenerarImagen = preferenciasPrompt.leer(PreferenciasPromptEstudio.claveImagen)
        self.traducirAlGenerarVideo = preferenciasPrompt.leer(PreferenciasPromptEstudio.claveVideo)
    }
}
