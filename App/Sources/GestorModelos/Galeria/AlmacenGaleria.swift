//
//  AlmacenGaleria.swift — almacenamiento de la sección Galería
//
//  Fuente de verdad: `generaciones listar` (ámbitos «galeria» o «papelera»). La
//  lectura nunca muta; el borrado y la restauración son preparativos (solo
//  lectura) y la ejecución es firmada. Los filtros de modelo, LoRA, fecha y
//  orden viajan por el contrato; texto y duración se filtran en cliente sobre
//  lo ya cargado (el backend no publica prompts en el listado).
//

import Foundation
import GestorModelosCore
import Observation

/// Pestañas de la galería: un tipo por generación + la Papelera.
enum PestanaGaleria: String, CaseIterable, Identifiable, Sendable {
    case imagen = "imagen"
    case video = "video"
    case voz = "audio_voz"
    case musica = "musica"
    case audio = "audio"
    case sfx = "sfx"
    case tresD = "3d"
    case papelera = "papelera"

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .imagen: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.001")
        case .video: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.002")
        case .voz: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.003")
        case .musica: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.004")
        case .sfx: return TextosZona02b.texto("zona02b.galeriasfx.titulo")
        case .audio: return TextosBrida.texto("estudio.audio.galeria.titulo", respaldo: "Ambientes")
        case .tresD: return "3D"
        case .papelera: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.005")
        }
    }

    var icono: IconoBrida {
        switch self {
        case .imagen: return .generarImagen
        case .video: return .generarVideo
        case .voz: return .generarVoz
        case .musica: return .generarMusica
        case .audio: return .generarAudio
        case .sfx: return .generarSFX
        case .tresD: return .generar3D
        case .papelera: return .vacio
        }
    }

    var esPapelera: Bool { self == .papelera }

    /// Proyectos guarda referencias antiguas con el tipo «voz»; la pestaña de
    /// la Galería usa `audio_voz`. Se aceptan las dos al abrir.
    static func deTipoDeReferencia(_ tipo: String) -> PestanaGaleria? {
        tipo == "voz" ? .voz : PestanaGaleria(rawValue: tipo)
    }

    /// Duración solo donde hay tiempo que medir: vídeo, voz y música. Imagen y 3D no la ofrecen;
    /// la Papelera mezcla tipos y conserva todas.
    var admiteDuracion: Bool {
        switch self {
        case .imagen, .tresD: return false
        case .video, .voz, .musica, .sfx, .audio, .papelera: return true
        }
    }

    /// Pestañas a las que la persona puede traer un archivo suyo.
    var admiteImportar: Bool { self == .imagen || self == .video }

    /// LoRA solo en generaciones de difusión (imagen y vídeo): el backend solo registra LoRAs en esas.
    var admiteLoRA: Bool {
        switch self {
        case .imagen, .video, .papelera: return true
        case .voz, .musica, .sfx, .audio, .tresD: return false
        }
    }

    /// Ámbito del listado: las generaciones van a «galeria»; la Papelera lista
    /// con ámbito «papelera» (los elementos traen su `operacion_id`).
    var ambito: String { self == .papelera ? "papelera" : "galeria" }

    /// Filtro de tipo del listado; nil en la Papelera (lista todo lo borrado,
    /// no solo «imagen»).
    var tipo: String? { self == .papelera ? nil : rawValue }

    var descripcion: String {
        switch self {
        case .imagen: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.006")
        case .video: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.007")
        case .voz: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.008")
        case .musica: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.009")
        case .sfx: return TextosZona02b.texto("zona02b.galeriasfx.vacio")
        case .audio: return TextosBrida.texto("estudio.audio.galeria.vacio", respaldo: "Los ambientes y los audios transformados en este equipo.")
        case .tresD: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.010")
        case .papelera: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.011")
        }
    }
}

/// La petición de navegación de una salida concreta viaja en `consulta` con un
/// prefijo propio, para no confundirla con la consulta de texto que usan otras
/// secciones (HF, Civitai o el buscador).
enum ReferenciaControlGaleria {
    static let prefijoFicha = "ficha:"

    static func consulta(jobId: String) -> String { prefijoFicha + jobId }

    static func jobId(_ consulta: String?) -> String? {
        guard let consulta, consulta.hasPrefix(prefijoFicha) else { return nil }
        let jobId = String(consulta.dropFirst(prefijoFicha.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return jobId.isEmpty ? nil : jobId
    }
}

/// Fases de la lectura del listado.
enum FaseListadoGaleria: Sendable, Equatable {
    case inicial
    case cargando
    case listo
    case vacio
    case fallo(String)
}

/// Fases del flujo de borrado/restauración (preparar → confirmar → ejecutar).
enum FaseBorradoGaleria: Sendable, Equatable {
    case inactivo
    case preparando
    case listo(huella: String, bytes: Int?, efectos: [String], bloqueados: [ElementoBorradoGeneracion])
    case ejecutando
    case fallo(String)
}

/// Modo de la operación pendiente (borrar vs restaurar).
enum ModoOperacionGaleria: String, Sendable, Equatable {
    case borrar = "borrar"
    case restaurar = "restaurar"
}

/// Preparación pendiente de confirmación humana.
struct SolicitudBorradoGaleria: Sendable, Equatable {
    let modo: ModoOperacionGaleria
    let jobIds: [String]
    let huella: String
    let bytes: Int?
    let efectos: [String]
    let bloqueados: [ElementoBorradoGeneracion]
    /// Fiable al restaurar: el backend devuelve el `operacion_id` del lote.
    let operacionId: String?
    let restaurable: Bool?
}

/// Entradas que determinan `elementosVisibles` además de `elementos`, que invalida aparte.
/// La organización entra por su revisión, no por su contenido: así la comparación es O(1).
private struct ClaveVisibles: Equatable {
    let texto: String
    let duracionMinima: Double?
    let organizacion: FiltroOrganizacionGaleria
    let revisionOrganizacion: Int
}

@Observable
@MainActor
final class AlmacenGaleria {
    /// Backend inyectable para las pruebas (dobles).
    let cliente: BackendCliente
    /// Firma inyectable (el doble del test no firma).
    let firmador: any FirmadorConfirmacionesBrida
    /// Tableros y etiquetas de la Galería, con persistencia local.
    let organizacion: AlmacenOrganizacionGaleria
    /// Filtro por tablero o etiqueta sobre lo ya cargado.
    var filtroOrganizacion: FiltroOrganizacionGaleria = .todas
    /// Tablero que espera la confirmación de borrado: solo puede haber uno a la vez.
    var tableroPendienteBorrar: String?

    /// Pide confirmación para borrar un tablero. Un segundo clic no encola otra pregunta.
    func pedirBorrarTablero(_ id: String) {
        tableroPendienteBorrar = id
    }

    func cancelarBorradoTablero() {
        tableroPendienteBorrar = nil
    }

    /// Borra el tablero confirmado y quita su filtro si era el activo. Sin pedido previo no hace nada.
    func confirmarBorradoTablero() {
        guard let id = tableroPendienteBorrar else { return }
        tableroPendienteBorrar = nil
        organizacion.borrarTablero(id)
        if filtroOrganizacion == .tablero(id) { filtroOrganizacion = .todas }
    }
    /// Índice inyectable para comprobar qué se publica y qué no.
    @ObservationIgnored private let indexadorSpotlight: any IndexadorSpotlightGaleriaBrida

    // MARK: Estado del listado

    var pestana: PestanaGaleria = PestanaGaleria.capturaInicial {
        didSet {
            guard pestana != oldValue else { return }
            // Un filtro que la pestaña nueva no ofrece seguiría filtrando sin control visible.
            if !pestana.admiteDuracion { filtroDuracionMinima = nil }
            if !pestana.admiteLoRA, filtroLoRa != nil { filtroLoRa = nil }
            limpiarEstado()
            // Una pestaña pedida desde Proyectos no lanza dos lecturas.
            guard !suspenderRecarga else { return }
            Task { await recargar() }
        }
    }
    private(set) var fase: FaseListadoGaleria = .inicial
    private(set) var elementos: [ElementoGaleria] = [] {
        didSet { visiblesMemo = nil }
    }
    private(set) var facetas: FacetasGeneraciones? = nil
    private(set) var total = 0
    private(set) var siguienteCursor: String? = nil
    /// Se está leyendo la página siguiente. La rejilla sigue a la vista: quitarla devolvía a la persona al principio.
    private(set) var cargandoMas = false
    private(set) var errorTexto: String? = nil
    /// `elementos` viene de la instantánea local; la lectura viva lo sustituye sin parpadeo.
    private(set) var desdeInstantanea = false
    /// Lectura viva en curso sobre elementos ya pintados (señal sutil, sin esqueleto).
    private(set) var refrescando = false
    /// Marca del último listado vivo terminado correctamente. Sobrevive a los
    /// fallos y a una reentrada en la sección; no representa la hora de render.
    private(set) var horaLecturaCompletada: Date?
    /// Motivo visible cuando la lectura viva falló y se sigue mostrando la rejilla guardada.
    private(set) var errorInstantanea: String?
    private(set) var horaInstantanea: Date?
    @ObservationIgnored private let instantanea: AlmacenInstantaneaSeccion<InstantaneaGaleria>
    @ObservationIgnored private var generacionInstantanea = 0
    @ObservationIgnored private var instantaneaBorrada = false
    @ObservationIgnored private var observadorBorrado: NSObjectProtocol?
    /// Memoria de `elementosVisibles`: se descarta al cambiar `elementos` y se valida con la clave de filtros.
    @ObservationIgnored private var visiblesMemo: (clave: ClaveVisibles, valor: [ElementoGaleria])?
    /// Centro del aviso de borrado; el mismo que usa `AlmacenApp` (ver `avisos`).
    @ObservationIgnored private let avisos: NotificationCenter
    @ObservationIgnored private let reloj: @MainActor () -> Date

    // MARK: Filtros
    //
    // modelo/LoRA/fecha/orden son filtros del contrato; texto y duración son
    // del cliente (el backend no publica prompts en el listado).

    var filtroModelo: String? = nil { didSet { recargarFiltros() } }
    var filtroLoRa: String? = nil { didSet { recargarFiltros() } }
    var filtroFechaDesde: String? = nil { didSet { recargarFiltros() } }
    var filtroFechaHasta: String? = nil { didSet { recargarFiltros() } }
    var orden = "reciente" { didSet { recargarFiltros() } }
    var filtroTexto = ""
    var filtroDuracionMinima: Double? = nil

    /// Hay algún filtro aplicado, del servidor o del cliente. Sin elementos, la barra
    /// y «Limpiar filtros» siguen visibles mientras esto sea verdadero.
    var hayFiltrosActivos: Bool {
        filtroModelo != nil || filtroLoRa != nil || filtroFechaDesde != nil || filtroFechaHasta != nil
            || orden != "reciente" || !filtroTexto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || filtroDuracionMinima != nil || filtroOrganizacion != .todas
    }

    /// Vuelve todos los filtros a su valor inicial con una sola lectura del listado.
    func limpiarFiltros() {
        guard hayFiltrosActivos else { return }
        suspenderRecarga = true
        filtroModelo = nil
        filtroLoRa = nil
        filtroFechaDesde = nil
        filtroFechaHasta = nil
        orden = "reciente"
        filtroTexto = ""
        filtroDuracionMinima = nil
        filtroOrganizacion = .todas
        suspenderRecarga = false
        recargarFiltros()
    }

    // MARK: Selección y detalle

    var seleccion: Set<String> = []
    var elegidoId: String? = nil
    /// Ficha pedida desde Proyectos que no estaba en la página cargada.
    private(set) var elementoForaneo: ElementoGaleria? = nil
    private(set) var textosDetalle: TextosGeneracion? = nil
    private(set) var jobIdDetalle: String? = nil
    private(set) var detalleCargando = false
    private(set) var detalleErrorTexto: String? = nil

    // MARK: Favoritos (job_id, persistidos localmente)

    private(set) var favoritos: Set<String> = []

    // MARK: Borrado / restauración

    private(set) var solicitudBorrado: SolicitudBorradoGaleria? = nil
    private(set) var faseBorrado: FaseBorradoGaleria = .inactivo
    private(set) var ejecucionErrorTexto: String? = nil
    private(set) var resultado: String? = nil

    // MARK: Invalidación

    private var cargaGeneracion = 0
    /// Lo que se borra o se restaura con una lectura en curso: esa lectura aún lo trae y no debe devolverlo a la rejilla.
    @ObservationIgnored private var retiradosDuranteLectura: Set<String> = []
    private var solicitudGeneracion = 0
    @ObservationIgnored private var detalleGeneracion = 0
    /// Agrupa cambios de filtro (p. ej. «Limpiar filtros») en una sola lectura.
    @ObservationIgnored private var suspenderRecarga = false
    /// Ficha que debe abrirse al terminar la lectura pedida desde Proyectos.
    @ObservationIgnored private var abrirPendiente: String?

    private static let limitePagina = 80
    private static let claveFavoritos = "galeria.favoritos.v1"

    init(cliente: BackendCliente = BackendCliente(),
         firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida,
         instantanea: AlmacenInstantaneaSeccion<InstantaneaGaleria> = .porOmision(seccion: "galeria"),
         organizacion: AlmacenOrganizacionGaleria = AlmacenOrganizacionGaleria(),
         indexadorSpotlight: any IndexadorSpotlightGaleriaBrida = IndexadorSpotlightBrida.compartido,
         avisos: NotificationCenter = .default,
         reloj: @escaping @MainActor () -> Date = { ArgumentosCaptura.ahora() }) {
        self.avisos = avisos
        self.cliente = cliente
        self.firmador = firmador
        self.indexadorSpotlight = indexadorSpotlight
        self.organizacion = organizacion
        self.reloj = reloj
        // Sin lecturas de disco en el init de la vista: favoritos e instantánea
        // se cargan en `preparar()`, llamado desde el `.task` de la vista.
        self.instantanea = instantanea
    }

    /// Prepara la vista fuera del init: lee la instantánea y los favoritos.
    func preparar() async {
        RegistroArrastreGaleria.compartido.registrar(self)
        guard observadorBorrado == nil else { return }
        observadorBorrado = avisos.addObserver(
            forName: .bridaInstantaneaBorrada, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.borrarInstantanea() }
        }
        favoritos = Self.cargarFavoritos()
        let almacen = instantanea
        let lectura = cargaGeneracion
        let leida = await Task.detached(priority: .userInitiated) {
            almacen.leer()
        }.value
        await hidratarDesdeInstantanea(leida, lectura: lectura)
    }

    func borrarInstantanea() {
        instantaneaBorrada = true
        generacionInstantanea += 1
        desdeInstantanea = false
        refrescando = false
        errorInstantanea = nil
        horaInstantanea = nil
        elementos = []
        total = 0
        fase = .inicial
    }

    /// Pinta la rejilla con la última lectura por omisión. Solo toca el disco local.
    /// Si mientras se leía o se preparaban las fotos se pidió una lectura de verdad, manda esa.
    private func hidratarDesdeInstantanea(_ leida: (InstantaneaGaleria, Date)?, lectura: Int) async {
        guard !instantaneaBorrada, let leida else { return }
        let guardados = leida.0.elementos.map { $0.elemento() }
        await PrecargaGaleria.preparar(guardados)
        guard !instantaneaBorrada, lectura == cargaGeneracion else { return }
        elementos = guardados
        total = leida.0.total
        horaInstantanea = leida.1
        fase = elementos.isEmpty ? .vacio : .listo
        desdeInstantanea = true
        MedicionArranque.registrar("instantanea-aplicada", seccion: "galeria", origen: "instantanea")
    }

    /// Valor de `sinFiltrosPorOmision` en el instante en que se pidió la lectura.
    @ObservationIgnored private var constaVistaPorOmision = false

    /// Solo la vista por omisión (sin filtros, búsqueda ni papelera) se guarda como instantánea.
    private var sinFiltrosPorOmision: Bool {
        !esPapelera && pestana == PestanaGaleria.capturaInicial && filtroModelo == nil && filtroLoRa == nil
            && filtroFechaDesde == nil && filtroFechaHasta == nil && orden == "reciente"
            && filtroTexto.isEmpty && filtroDuracionMinima == nil
    }

    /// Escribe la rejilla fuera del hilo principal a través del actor, con
    /// generación creciente para que una lectura atrasada no pise la última.
    private func guardarInstantanea() {
        guard !instantaneaBorrada else { return }
        let almacen = instantanea
        let snap = InstantaneaGaleria(elementos: elementos.map(InstantaneaGaleria.Fila.init), total: total)
        generacionInstantanea += 1
        let generacion = generacionInstantanea
        let ahora = Date()
        Task.detached(priority: .utility) {
            try? await almacen.escribir(snap, ahora: ahora, generacion: generacion)
        }
    }

    var esPapelera: Bool { pestana.esPapelera }

    // MARK: - Lectura

    func recargar(argumentos: [String] = CommandLine.arguments) async {
        cargaGeneracion += 1
        let generacion = cargaGeneracion
        retiradosDuranteLectura = []
        // Se evalúa al pedir la lectura: un filtro aplicado después no puede
        // guardarse como si fuera la vista por omisión.
        constaVistaPorOmision = sinFiltrosPorOmision
        if desdeInstantanea { refrescando = true } else { fase = .cargando }
        errorTexto = nil
        seleccion = []
        elegidoId = nil
        elementoForaneo = nil
        textosDetalle = nil
        detalleErrorTexto = nil
#if !BRIDA_SIN_CAPTURAS
        if !esPapelera, let semilla = SemillaCapturaVolumen.elementosGaleriaSolicitados(en: argumentos) {
            elementos = semilla
            facetas = nil
            total = semilla.count
            siguienteCursor = nil
            // La semilla de captura no es una lectura real: sin hora sellada la
            // cabecera nunca la presenta como «Actualizado».
            horaLecturaCompletada = nil
            fase = semilla.isEmpty ? .vacio : .listo
            refrescando = false
            desdeInstantanea = false
            if ArgumentosCaptura.valor("galeria-elegida", en: argumentos) == "primera" {
                elegir(elementos.first?.jobId)
            }
            if let pendiente = abrirPendiente {
                abrirPendiente = nil
                await abrirFichaForanea(pendiente)
            }
            return
        }
#endif
        do {
            let respuesta = try await cliente.generacionesListar(
                ambito: pestana.ambito,
                tipo: pestana.tipo,
                modelo: filtroModelo,
                lora: filtroLoRa,
                desde: filtroFechaDesde,
                hasta: filtroFechaHasta,
                orden: orden,
                limite: Self.limitePagina)
            if generacion != cargaGeneracion { return }
            if elementos.isEmpty || desdeInstantanea { await PrecargaGaleria.preparar(respuesta.elementos) }
            if generacion != cargaGeneracion { return }
            horaLecturaCompletada = reloj()
            let vigentes = sinRetirados(respuesta.elementos)
            elementos = vigentes
            // Lo leído se publica en Spotlight; el desindexado por borrado y la
            // reconciliación completa van por su propio camino. La Papelera no
            // se publica: son generaciones ya borradas que volverían a aparecer
            // en la búsqueda.
            if !esPapelera {
                indexadorSpotlight.indexarGeneraciones(vigentes)
            }
            facetas = Self.facetasConservadas(nuevas: respuesta.facetas, anteriores: facetas)
            total = max(0, respuesta.total - (respuesta.elementos.count - vigentes.count))
            siguienteCursor = respuesta.siguienteCursor
            fase = elementos.isEmpty ? .vacio : .listo
            refrescando = false
            desdeInstantanea = false
            errorInstantanea = nil
            horaInstantanea = nil
            MedicionArranque.registrar("datos-listos", seccion: "galeria", origen: "vivo")
            if constaVistaPorOmision { guardarInstantanea() }
            // Captura: `--galeria-elegida=primera` abre la ficha de la primera generación, sin clic.
            if ArgumentosCaptura.valor("galeria-elegida", en: argumentos) == "primera" { elegir(elementos.first?.jobId) }
            if let error = respuesta.error, !elementos.isEmpty {
                errorTexto = error.mensaje
            }
            if let pendiente = abrirPendiente {
                abrirPendiente = nil
                await abrirFichaForanea(pendiente)
            }
        } catch {
            if generacion != cargaGeneracion { return }
            refrescando = false
            if desdeInstantanea {
                // La rejilla guardada sigue visible y claramente marcada como no actual.
                // Una cancelación no es un fallo: al volver se vuelve a leer.
                errorInstantanea = AlmacenApp.esCancelacion(error) ? nil : Self.textoError(error)
                errorTexto = errorInstantanea
                if let pendiente = abrirPendiente {
                    abrirPendiente = nil
                    await abrirFichaForanea(pendiente)
                }
                return
            }
            elementos = []
            facetas = nil
            total = 0
            siguienteCursor = nil
            errorTexto = Self.textoError(error)
            fase = .fallo(errorTexto ?? TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.012"))
            if let pendiente = abrirPendiente {
                abrirPendiente = nil
                await abrirFichaForanea(pendiente)
            }
        }
    }

    private func sinRetirados(_ leidos: [ElementoGaleria]) -> [ElementoGaleria] {
        let retirados = retiradosDuranteLectura
        return retirados.isEmpty ? leidos : leidos.filter { !retirados.contains($0.jobId) }
    }

    /// Relee lo que ya se ve cuando algo cambia fuera de la Galería. Conserva la pestaña, los filtros, las páginas
    /// abiertas, la selección y la ficha, sin pasar por el estado de carga. Si la lectura falla, se queda lo que había.
    func refrescar() async {
        guard fase != .inicial else { return }
        while fase == .cargando || refrescando {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        cargaGeneracion += 1
        let generacion = cargaGeneracion
        retiradosDuranteLectura = []
        let porOmision = sinFiltrosPorOmision
        let abiertos = elementos.count
        var leidos: [ElementoGaleria] = []
        var cursor: String?
        var ultima: RespuestaListarGeneraciones
        repeat {
            let respuesta: RespuestaListarGeneraciones
            do {
                respuesta = try await cliente.generacionesListar(
                    ambito: pestana.ambito, tipo: pestana.tipo, modelo: filtroModelo, lora: filtroLoRa,
                    desde: filtroFechaDesde, hasta: filtroFechaHasta, orden: orden,
                    limite: Self.limitePagina, cursor: cursor)
            } catch { return }
            guard generacion == cargaGeneracion else { return }
            leidos += respuesta.elementos
            cursor = respuesta.siguienteCursor
            ultima = respuesta
        } while cursor != nil && leidos.count < abiertos
        let recibidos = leidos.count
        leidos = sinRetirados(leidos)
        if !esPapelera { indexadorSpotlight.indexarGeneraciones(leidos) }
        elementos = leidos
        facetas = Self.facetasConservadas(nuevas: ultima.facetas, anteriores: facetas)
        total = max(0, ultima.total - (recibidos - leidos.count))
        siguienteCursor = cursor
        horaLecturaCompletada = reloj()
        errorTexto = ultima.error?.mensaje
        fase = leidos.isEmpty ? .vacio : .listo
        if cursor == nil {
            let presentes = Set(leidos.map(\.jobId))
            seleccion.formIntersection(presentes)
            if let elegidoId, elegidoId != elementoForaneo?.jobId, !presentes.contains(elegidoId) { elegir(nil) }
        }
        if porOmision { guardarInstantanea() }
    }

    func cargarMas() async {
        guard siguienteCursor != nil, !cargandoMas, fase == .listo else { return }
        cargaGeneracion += 1
        let generacion = cargaGeneracion
        retiradosDuranteLectura = []
        let abiertos = Set(elementos.map(\.jobId))
        cargandoMas = true
        defer { cargandoMas = false }
        do {
            let respuesta = try await cliente.generacionesListar(
                ambito: pestana.ambito,
                tipo: pestana.tipo,
                modelo: filtroModelo,
                lora: filtroLoRa,
                desde: filtroFechaDesde,
                hasta: filtroFechaHasta,
                orden: orden,
                limite: Self.limitePagina,
                cursor: siguienteCursor)
            if generacion != cargaGeneracion { return }
            let conocidos = Set(elementos.map(\.jobId))
            let nuevas = sinRetirados(respuesta.elementos).filter { !conocidos.contains($0.jobId) }
            elementos.append(contentsOf: nuevas)
            if !esPapelera {
                indexadorSpotlight.indexarGeneraciones(nuevas)
            }
            facetas = respuesta.facetas ?? facetas
            total = max(0, respuesta.total - abiertos.intersection(retiradosDuranteLectura).count)
            siguienteCursor = respuesta.siguienteCursor
            fase = elementos.isEmpty ? .vacio : .listo
        } catch {
            if generacion != cargaGeneracion { return }
            errorTexto = Self.textoError(error)
        }
    }

    /// Al entrar en la Galería: la primera vez lee; después pinta lo que ya había y lo pone al día sin quitarlo.
    func alEntrar() async {
        await preparar()
        if fase == .inicial || desdeInstantanea || !hayLecturaViva { await recargar() } else { await refrescar() }
    }

    private var hayLecturaViva: Bool {
        if case .fallo = fase { return false }
        return horaLecturaCompletada != nil
    }

    /// Un listado filtrado a cero no trae modelos ni LoRAs: el menú «Filtros» conserva
    /// las últimas facetas con datos para poder cambiar o quitar el filtro.
    nonisolated static func facetasConservadas(nuevas: FacetasGeneraciones?,
                                               anteriores: FacetasGeneraciones?) -> FacetasGeneraciones? {
        guard let nuevas else { return anteriores }
        let vacias = nuevas.modelos.isEmpty && nuevas.loras.isEmpty
        return vacias && anteriores != nil ? anteriores : nuevas
    }

    private static func textoError(_ error: Error) -> String {
        switch error {
        case let e as ErrorBackend:
            switch e {
            case .fallo(_, let mensaje): return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.013", [String(describing: (mensaje))])
            case .datosNoValidos: return ErrorLegible.causaSalida
            case .confirmacionInvalida: return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.015")
            }
        default:
            return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.016")
        }
    }

    // MARK: - Filtros

    private func recargarFiltros() {
        guard !suspenderRecarga else { return }
        limpiarEstado()
        Task { await recargar() }
    }

    private func limpiarEstado() {
        seleccion = []
        elegidoId = nil
        elementoForaneo = nil
        textosDetalle = nil
        detalleErrorTexto = nil
        solicitudBorrado = nil
        faseBorrado = .inactivo
        ejecucionErrorTexto = nil
        resultado = nil
    }

    /// Elementos ya filtrados para mostrar (solo texto y duración,
    /// client-side; modelo/LoRA/fecha/orden van por el contrato).
    /// Se memoriza: la rejilla lo lee en cada pintado y recorrer miles de generaciones
    /// uniendo sus campos en cada pintado no cabe en 60 fps. Se recalcula solo si cambian
    /// los elementos, el texto, la duración o la organización.
    var elementosVisibles: [ElementoGaleria] {
        // Lectura observada de `elementos` aunque la memoria acierte: así la rejilla se entera de sus cambios.
        let base = elementos
        let clave = ClaveVisibles(texto: filtroTexto, duracionMinima: filtroDuracionMinima,
                                  organizacion: filtroOrganizacion, revisionOrganizacion: organizacion.revision)
        if let memo = visiblesMemo, memo.clave == clave { return memo.valor }
        let texto = filtroTexto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let valor = calcularVisibles(base, texto: texto)
        visiblesMemo = (clave, valor)
        return valor
    }

    private func calcularVisibles(_ base: [ElementoGaleria], texto: String) -> [ElementoGaleria] {
        var resultado = base
        if !texto.isEmpty {
            resultado = resultado.filter { e in
                let textoCompleto = [e.jobId, e.tipo, e.modo, e.motorId, e.modelo?.id, e.modelo?.familia,
                                     e.terminada, e.fecha, e.papelera?.operacionId,
                                     e.papelera?.motivo].compactMap { $0 }.joined(separator: " ").lowercased()
                return textoCompleto.contains(texto)
            }
        }
        if let min = filtroDuracionMinima {
            resultado = resultado.filter { ($0.duracionS ?? $0.metricas?.duracionS ?? 0) >= min }
        }
        switch filtroOrganizacion {
        case .todas:
            break
        case .tablero(let id):
            let ids = organizacion.estado.jobIds(delTablero: id)
            resultado = resultado.filter { ids.contains($0.jobId) }
        case .etiqueta(let etiqueta):
            let ids = organizacion.estado.jobIds(conEtiqueta: etiqueta)
            resultado = resultado.filter { ids.contains($0.jobId) }
        }
        return resultado
    }

    /// Modelos y LoRAs con datos en el último listado (para los desplegables).
    var facetasModelos: [FacetasTipo] { facetas?.modelos ?? [] }
    var facetasLoras: [FacetasLoRa] { facetas?.loras ?? [] }

    // MARK: - Selección y detalle

    func alternarSeleccion(_ jobId: String) {
        if seleccion.contains(jobId) { seleccion.remove(jobId) } else { seleccion.insert(jobId) }
    }

    func limpiarSeleccion() { seleccion = [] }

    /// Lo que la sesión guarda de la pestaña, los filtros y la selección.
    var estadoGuardado: EstadoGaleriaGuardado {
        EstadoGaleriaGuardado(
            pestana: pestana.rawValue, filtroTexto: filtroTexto, filtroModelo: filtroModelo,
            filtroLoRa: filtroLoRa, orden: orden, seleccion: seleccion.sorted(), elegidoId: elegidoId)
    }

    /// Aplica la pestaña y los filtros guardados. No lee: el llamador lee después, una sola vez.
    func aplicarFiltrosGuardados(_ guardado: EstadoGaleriaGuardado) {
        suspenderRecarga = true
        if let guardada = guardado.pestana.flatMap(PestanaGaleria.init(rawValue:)) { pestana = guardada }
        filtroModelo = guardado.filtroModelo
        filtroLoRa = guardado.filtroLoRa
        orden = guardado.orden
        filtroTexto = guardado.filtroTexto
        suspenderRecarga = false
    }

    /// Tras la lectura: restaura la selección y el elegido por identidad. Lo que la lectura completa
    /// ya no trae cae sin error; con páginas pendientes no poda, porque el elemento puede estar en la siguiente.
    func restaurarSeleccion(_ guardado: EstadoGaleriaGuardado) {
        let presentes = Set(elementos.map(\.jobId))
        let completa = (siguienteCursor ?? "").isEmpty
        seleccion = Set(guardado.seleccion).filter { !completa || presentes.contains($0) }
        elegidoId = guardado.elegidoId.flatMap { !completa || presentes.contains($0) ? $0 : nil }
    }

    /// Ficha elegida, esté en la página cargada o se haya pedido por identificador.
    var elementoElegido: ElementoGaleria? {
        guard let elegidoId else { return nil }
        return elementos.first(where: { $0.jobId == elegidoId }) ?? elementoForaneo
    }

    /// Abre una salida concreta pedida desde otra sección. Cambia la pestaña
    /// una sola vez, relee la página y, si la ficha no entra en ella, la pide
    /// por identificador sin tocar el total ni los filtros.
    func abrirDesdeFuera(jobId: String, en destino: PestanaGaleria) async {
        abrirPendiente = jobId
        suspenderRecarga = true
        if pestana != destino { pestana = destino }
        suspenderRecarga = false
        await recargar()
    }

    private func abrirFichaForanea(_ jobId: String) async {
        if let motivo = await abrirFicha(jobId) { errorTexto = motivo }
    }

    /// Abre la ficha de una generación, esté o no en la página. Devuelve el motivo si no se puede.
    func abrirFicha(_ jobId: String) async -> String? {
        if elementos.contains(where: { $0.jobId == jobId }) {
            elementoForaneo = nil
            elegir(jobId)
            return nil
        }
        do {
            let respuesta = try await cliente.generacionesListar(
                ambito: "galeria", jobId: jobId, limite: 1)
            guard let elemento = respuesta.elementos.first(where: { $0.jobId == jobId }) else {
                return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.017")
            }
            elementoForaneo = elemento
            elegir(jobId)
            return nil
        } catch {
            return TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.018")
        }
    }

    func elegir(_ jobId: String?) {
        if jobId != elementoForaneo?.jobId { elementoForaneo = nil }
        guard elegidoId == jobId else {
            elegidoId = jobId
            textosDetalle = nil
            detalleErrorTexto = nil
            if let jobId { Task { await detalle(jobId) } }
            return
        }
        elegidoId = nil
        textosDetalle = nil
        detalleErrorTexto = nil
    }

    func favorito(_ jobId: String) -> Bool { favoritos.contains(jobId) }

    func alternarFavorito(_ jobId: String) {
        if favoritos.contains(jobId) {
            favoritos.remove(jobId)
        } else {
            favoritos.insert(jobId)
        }
        Self.guardarFavoritos(favoritos)
    }

    // MARK: - Detalle (prompt/negativo con textos: true)

    /// Ficha con `textos: true` (prompt/negativo); solo la ficha lo pide.
    func detalle(_ jobId: String) async {
        let generacion = cargaGeneracion
        detalleGeneracion += 1
        let solicitud = detalleGeneracion
        jobIdDetalle = jobId
        textosDetalle = nil
        detalleCargando = true
        detalleErrorTexto = nil
        #if !BRIDA_SIN_CAPTURAS
        // Una generación sembrada por una captura no existe en el servicio local.
        if SemillaCapturaVolumen.elementosGaleriaSolicitados(en: CommandLine.arguments) != nil {
            detalleCargando = false
            return
        }
        #endif
        do {
            let respuesta = try await cliente.generacionesListar(
                ambito: pestana.ambito,
                jobId: jobId,
                limite: 1,
                textos: true)
            if generacion != cargaGeneracion || solicitud != detalleGeneracion { return }
            textosDetalle = respuesta.elementos.first(where: { $0.jobId == jobId })?.textos
        } catch {
            if generacion != cargaGeneracion || solicitud != detalleGeneracion { return }
            textosDetalle = nil
            detalleErrorTexto = Self.textoError(error)
        }
        guard generacion == cargaGeneracion, solicitud == detalleGeneracion else { return }
        detalleCargando = false
    }

    // MARK: - Favoritos

    private static func cargarFavoritos() -> Set<String> {
        let datos = UserDefaults.standard.array(forKey: claveFavoritos) as? [String]
        return Set(datos ?? [])
    }

    private static func guardarFavoritos(_ favoritos: Set<String>) {
        UserDefaults.standard.set(favoritos.sorted(), forKey: claveFavoritos)
    }

    // MARK: - Borrado

    /// Preparación (solo lectura) de los job_ids seleccionados.
    func prepararBorrado() async {
        let ids = Array(seleccion).sorted()
        await prepararBorrado(ids: ids)
    }

    /// Preparación (solo lectura) de una lista concreta de job_ids.
    func prepararBorrado(ids: [String]) async {
        guard !ids.isEmpty else { return }
        solicitudGeneracion += 1
        let generacion = solicitudGeneracion
        faseBorrado = .preparando
        solicitudBorrado = nil
        ejecucionErrorTexto = nil
        resultado = nil
        do {
            let r = try await cliente.generacionesBorrarPreparar(jobIds: ids)
            if generacion != solicitudGeneracion { return }
            guard let confirmacion = r.confirmacion, !confirmacion.huella.isEmpty,
                  confirmacion.confirmado != true else {
                fallarPreparacion(TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.019"))
                return
            }
            let bloqueados = r.bloqueados ?? []
            let operacionId = r.operacionId
            solicitudBorrado = SolicitudBorradoGaleria(
                modo: .borrar, jobIds: ids, huella: confirmacion.huella, bytes: r.bytes,
                efectos: r.efectos ?? [], bloqueados: bloqueados,
                operacionId: operacionId, restaurable: r.restaurable)
            faseBorrado = .listo(huella: confirmacion.huella, bytes: r.bytes,
                                 efectos: r.efectos ?? [], bloqueados: bloqueados)
        } catch {
            if generacion != solicitudGeneracion { return }
            fallarPreparacion(Self.textoError(error))
        }
    }

    func ejecutarBorrado(_ confirmacion: ConfirmacionHumana) async {
        guard faseBorrado != .ejecutando, let solicitud = solicitudBorrado else { return }
        faseBorrado = .ejecutando
        ejecucionErrorTexto = nil
        let accion = AccionFirmableBrida.generacionesBorrar.rawValue
        do {
            let firma = try await firmador.firmar(accion: accion, huella: solicitud.huella,
                                                  confirmacion: confirmacion)
            let r = try await cliente.generacionesBorrarEjecutar(
                jobIds: solicitud.jobIds, huella: solicitud.huella, firma: firma)
            let ids = Set(r.borrados ?? [])
            guard !ids.isEmpty else {
                resultado = TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.020")
                faseBorrado = .inactivo
                solicitudBorrado = nil
                return
            }
            // La ficha pedida desde un enlace o Spotlight no está en
            // `elementos`: también se desindexa si es una de las borradas.
            let candidatos = elementos + [elementoForaneo].compactMap { $0 }
            let borrados = candidatos.filter { ids.contains($0.jobId) }
            let quitados = Set(borrados.map(\.jobId)).count
            retiradosDuranteLectura.formUnion(ids)
            elementos.removeAll { ids.contains($0.jobId) }
            if let foraneo = elementoForaneo, ids.contains(foraneo.jobId) {
                elementoForaneo = nil
            }
            // Lo borrado deja de existir también en Spotlight.
            indexadorSpotlight.desindexarGeneraciones(borrados)
            seleccion.subtract(ids)
            elegidoId = nil
            textosDetalle = nil
            resultado = ids.count == 1 ? TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.021") : TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.022", [String(describing: (ids.count))])
            faseBorrado = .inactivo
            solicitudBorrado = nil
            total = max(0, total - quitados)
            if elementos.isEmpty && siguienteCursor == nil { fase = .vacio }
        } catch {
            ejecucionErrorTexto = Self.textoError(error)
            faseBorrado = .fallo(ejecucionErrorTexto ?? TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.023"))
            solicitudBorrado = nil
        }
    }

    func cancelarPreparacion() {
        guard faseBorrado != .ejecutando else { return }
        solicitudGeneracion += 1
        solicitudBorrado = nil
        faseBorrado = .inactivo
        ejecucionErrorTexto = nil
    }

    /// Sin hoja que abrir, la causa sale en el aviso de la pantalla.
    private func fallarPreparacion(_ causa: String) {
        ejecucionErrorTexto = causa
        faseBorrado = .fallo(causa)
    }

    func limpiarAvisoBorrado() {
        resultado = nil
        ejecucionErrorTexto = nil
        if case .fallo = faseBorrado { faseBorrado = .inactivo }
    }

    // MARK: - Restauración (Papelera)

    /// Preparación (solo lectura) de la restauración por `operacion_id`.
    func prepararRestauracion(operacionId: String) async {
        solicitudGeneracion += 1
        let generacion = solicitudGeneracion
        faseBorrado = .preparando
        solicitudBorrado = nil
        ejecucionErrorTexto = nil
        resultado = nil
        do {
            let r = try await cliente.generacionesRestaurarPreparar(operacionId: operacionId)
            if generacion != solicitudGeneracion { return }
            guard let confirmacion = r.confirmacion, !confirmacion.huella.isEmpty,
                  confirmacion.confirmado != true else {
                fallarPreparacion(TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.019"))
                return
            }
            let bloqueados = r.bloqueados ?? []
            let operacionIdResuelto = r.operacionId ?? operacionId
            solicitudBorrado = SolicitudBorradoGaleria(
                modo: .restaurar, jobIds: r.elementos.compactMap { $0.jobId },
                huella: confirmacion.huella, bytes: r.bytes,
                efectos: r.efectos ?? [], bloqueados: bloqueados,
                operacionId: operacionIdResuelto, restaurable: r.restaurable)
            faseBorrado = .listo(huella: confirmacion.huella, bytes: r.bytes,
                                 efectos: r.efectos ?? [], bloqueados: bloqueados)
        } catch {
            if generacion != solicitudGeneracion { return }
            fallarPreparacion(Self.textoError(error))
        }
    }

    func ejecutar(_ confirmacion: ConfirmacionHumana) async {
        guard faseBorrado != .ejecutando else { return }
        if solicitudBorrado?.modo == .restaurar { await ejecutarRestauracion(confirmacion) }
        else { await ejecutarBorrado(confirmacion) }
    }

    func ejecutarRestauracion(_ confirmacion: ConfirmacionHumana) async {
        guard faseBorrado != .ejecutando, let solicitud = solicitudBorrado, let operacionId = solicitud.operacionId else { return }
        faseBorrado = .ejecutando
        ejecucionErrorTexto = nil
        let accion = AccionFirmableBrida.generacionesRestaurar.rawValue
        do {
            let firma = try await firmador.firmar(accion: accion, huella: solicitud.huella,
                                                  confirmacion: confirmacion)
            let r = try await cliente.generacionesRestaurarEjecutar(
                operacionId: operacionId, huella: solicitud.huella, firma: firma)
            let restaurados = Set(r.restaurados ?? [])
            guard !restaurados.isEmpty else {
                resultado = TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.024")
                faseBorrado = .inactivo
                solicitudBorrado = nil
                return
            }
            let quitados = elementos.filter { restaurados.contains($0.jobId) }.count
            retiradosDuranteLectura.formUnion(restaurados)
            elementos.removeAll { restaurados.contains($0.jobId) }
            seleccion.subtract(restaurados)
            elegidoId = nil
            textosDetalle = nil
            resultado = restaurados.count == 1 ? TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.025") : TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.026", [String(describing: (restaurados.count))])
            faseBorrado = .inactivo
            solicitudBorrado = nil
            total = max(0, total - quitados)
            // Lo restaurado vuelve a existir y se publica de nuevo. La
            // preparación solo devuelve identificadores; se lee la ficha
            // completa para publicar el mismo ítem que el listado normal.
            var recuperados: [ElementoGaleria] = []
            for jobId in restaurados.sorted() {
                if let respuesta = try? await cliente.generacionesListar(
                    ambito: "galeria", jobId: jobId, limite: 1),
                   let elemento = respuesta.elementos.first(where: { $0.jobId == jobId }) {
                    recuperados.append(elemento)
                }
            }
            indexadorSpotlight.indexarGeneraciones(recuperados)
            if elementos.isEmpty && siguienteCursor == nil { fase = .vacio }
        } catch {
            ejecucionErrorTexto = Self.textoError(error)
            faseBorrado = .fallo(ejecucionErrorTexto ?? TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.027"))
            solicitudBorrado = nil
        }
    }

    // MARK: - Formato

    static func textoDuracion(_ segundos: Double) -> String {
        if segundos < 60 { return String(format: "%.0f s", segundos) }
        guard let total = Int(plazo: segundos.rounded(.down)) else { return "–" }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func textoBytes(_ bytes: Int?) -> String? {
        bytes.map(FormatoNumeros.bytes)
    }
}


extension PestanaGaleria {
    /// Conteo de la fila de pestañas con plural real: «1 generación», «2 generaciones».
    nonisolated static func textoTotal(_ total: Int, papelera: Bool) -> String {
        papelera
            ? TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.028", [String(describing: (FormatoNumeros.entero(max(0, total))))])
            : FormatoNumeros.plural(total, TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.029"), TextosZona02b.texto("zona02b.galeriaalmacengaleriaswift.030"))
    }

    /// Pestaña que pide la puerta visual (`--galeria=`). Sin argumento, Imágenes.
    static var capturaInicial: PestanaGaleria {
        guard let valor = ArgumentosCaptura.valor("galeria"),
              let pestana = PestanaGaleria(rawValue: valor) else { return .imagen }
        return pestana
    }
}
