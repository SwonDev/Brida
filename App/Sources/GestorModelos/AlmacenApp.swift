//
//  AlmacenApp.swift — estado compartido de las secciones con datos reales
//
//  @Observable y @MainActor: las vistas solo expresan este estado. El refresco
//  es bajo demanda (botón) y al volver a la ventana (cambio de scenePhase). El
//  estado de los modelos se pone al día solo mientras la ventana se ve
//  (`AlmacenApp+EnMarcha`). Sin ventana a la vista no hay sondeo: consumo ~0 %.
//

import Foundation
import GestorModelosCore
import Observation

/// Fase de una sección. `obsoleto` conserva los datos y avisa de su antigüedad.
public enum FaseSeccion: Sendable, Equatable {
    case cargando
    case listo
    case vacio
    case error(String)
    case obsoleto

    /// Hay una lista leída, y por tanto algo que contar. Mientras se lee o si falló, un «0» sería mentira.
    var sePuedeContar: Bool {
        switch self {
        case .listo, .vacio, .obsoleto: true
        case .cargando, .error: false
        }
    }
}

/// Estado de una sección: fase, valor opcional, procedencia y causa del error.
public struct EstadoSeccionDatos<Valor: Sendable>: Sendable {
    public var fase: FaseSeccion = .cargando
    public var valor: Valor?
    public var marca: MarcaFrescura?
    public var detalle: String?
    /// Una lectura en curso sobre un valor ya pintado. Solo alimenta el indicador sutil.
    public var refrescando = false
    /// `valor` viene de la instantánea local y el backend aún no lo ha confirmado.
    /// Permanece en `true` mientras la instantánea siga siendo lo que se está pintando,
    /// también después de un fallo o de una cancelación de la lectura viva.
    public var desdeInstantanea = false
    /// Motivo visible cuando la lectura viva falló y se siguen mostrando datos guardados.
    public var errorInstantanea: String?
    /// Hora de captura de la instantánea que se está mostrando.
    public var horaInstantanea: Date?

    public init() {}
}

@Observable
@MainActor
public final class AlmacenApp {
    let cliente: BackendCliente
    let lector: any LectorArchivosLocales
    let firmador: any FirmadorConfirmacionesBrida
    /// Reloj inyectable para probar obsolescencia sin esperas.
    let ahora: @Sendable () -> Date
    /// Gestión de disco compartida por Inventario y todas las ventanas de ficha.
    @ObservationIgnored var almacenGestion: AlmacenGestion?
    /// Señales propias de la app (red y volumen); las del backend se deducen
    /// abajo.
    let condiciones: CondicionesGlobales
    /// Pila compartida con el menú para las acciones de esta app.
    @ObservationIgnored let deshacer: PilaDeshacer

    /// Pasos y progreso de la puesta en marcha, creados una sola vez por proceso.
    @ObservationIgnored private var almacenAsistentePuestaEnMarcha: AlmacenAsistentePrimeraEjecucion?
    var asistentePuestaEnMarcha: AlmacenAsistentePrimeraEjecucion {
        get {
            if let almacenAsistentePuestaEnMarcha { return almacenAsistentePuestaEnMarcha }
            let forzado = ArgumentosCaptura.valor("asistente-paso")
            let sesion = AlmacenAsistentePrimeraEjecucion(
                pasoInicial: forzado.flatMap(PasoAsistentePrimeraEjecucion.init(rawValue:)))
            if forzado == "resumen" { sesion.verResumen() }
            almacenAsistentePuestaEnMarcha = sesion
            return sesion
        }
        /// Las capturas traen la suya, con los permisos de macOS simulados.
        set { almacenAsistentePuestaEnMarcha = newValue }
    }

    @ObservationIgnored private var almacenPuestaEnMarcha: AlmacenPuestaEnMarcha?
    /// La instalación de lo que la persona aceptó, la misma para todas las pantallas.
    var puestaEnMarcha: AlmacenPuestaEnMarcha {
        if let almacenPuestaEnMarcha { return almacenPuestaEnMarcha }
        let almacen = AlmacenPuestaEnMarcha(cliente: cliente, firmador: firmador, alQuedarListas: { [weak self] in
            self?.refrescarTrasInstalar($0)
        })
        almacenPuestaEnMarcha = almacen
        return almacen
    }

    /// Lo que se ha pedido desde una pantalla que no tiene con qué hacerlo; abre la hoja de instalación.
    var instalacionPedida: PeticionInstalacion?

    /// Almacén compartido de la sección Recomendados: la vista lo lee y las
    /// acciones reales de la app (descarga, uso en Estudio/Chat) escriben en él.
    /// Se crea una sola vez por proceso; no se re-lee en reposo.
    @ObservationIgnored private var almacenRecomendados: AlmacenRecomendados?
    /// De dónde lee el almacén compartido; las pruebas lo cambian antes del primer uso.
    @ObservationIgnored var origenRecomendados = OrigenRecomendados.produccion
    var recomendados: AlmacenRecomendados {
        if let almacenRecomendados { return almacenRecomendados }
        let origen = origenRecomendados
        let almacen = AlmacenRecomendados(
            lector: origen.lector ?? Self.lectorRecomendacionesCompartido(),
            lectorSenales: origen.senales,
            directorioLocal: origen.directorio ?? AlmacenBrida.base(),
            fuentesInstalados: FuentesInstaladosRecomendados(
                inventario: { [weak self] in await self?.leerInventarioParaRecomendados() },
                recursos: { [weak self] in try? await self?.cliente.recursosGenerar().recursos }))
        almacenRecomendados = almacen
        return almacen
    }

    /// Filas del inventario real; si todavía no se han leído, las lee. Nil si no se pueden leer.
    func leerInventarioParaRecomendados() async -> [FilaModelo]? {
        if inventario.valor == nil { await leerEntera("inventario") }
        return inventario.valor
    }

    /// Lector compartido: en capturas usa los mismos datos sembrados que la
    /// vista; en uso normal, el caché del sistema.
    private static func lectorRecomendacionesCompartido() -> any LectorRecomendaciones {
        guard ArgumentosCaptura.hayDatosDemostracion(),
              let ruta = AlmacenBrida.valor(),
              let almacen = AlmacenBrida.rutaValida(ruta) else {
            return LectorRecomendacionesSistema()
        }
        let directorio = almacen.appendingPathComponent(".local/state/modelos-motores", isDirectory: true)
        return LectorRecomendacionesEnAlmacen(directorio: directorio)
    }

    public var inicio = EstadoSeccionDatos<SaludInicio>()
    /// Proyección de Inicio ya preparada fuera del hilo principal.
    private(set) var datosPanelInicio: DatosPanel?
    @ObservationIgnored private var generacionPanel = 0

    /// Con `generacion`, solo si nadie ha pedido otra composición después.
    func ponerPanelInicio(_ panel: DatosPanel?, generacion: Int? = nil) {
        if let generacion, generacion != generacionPanel { return }
        if generacion == nil { generacionPanel += 1 }
        datosPanelInicio = panel
    }

    func pedirPanelInicio() -> Int {
        generacionPanel += 1
        return generacionPanel
    }
    public var inventario = EstadoSeccionDatos<[FilaModelo]>() { didSet { nombresGuardados = nil } }
    @ObservationIgnored var nombresGuardados: (alias: EstadoAliasModelos, nombres: [String: String])?
    /// Últimas lecturas que compusieron el Inventario; las usa `--volcar-inventario`.
    public var ultimasFuentesInventario: FuentesInventario?
    /// Qué modelos están cargados, dónde, con cuánto y desde cuándo. Todas las pantallas lo cuentan desde aquí.
    public internal(set) var enMarcha: ModelosEnMarcha?
    /// La respuesta entera de la que sale `enMarcha`, para quien enseña direcciones o servicios.
    var estadoVigente: RespuestaEstadoApp?
    /// Ventanas a la vista. Con alguna, la app sigue lo que está en marcha.
    @ObservationIgnored var ventanasALaVista: Set<UUID> = []
    @ObservationIgnored var seguimientoEnMarcha: Task<Void, Never>?
    @ObservationIgnored var relecturaObsoletos: Task<Void, Never>?
    @ObservationIgnored var turnosEstado = (pedido: 0, aplicado: 0)
    @ObservationIgnored var lecturaEnMarcha: Task<Void, Never>?
    @ObservationIgnored var relecturaPendiente = false
    @ObservationIgnored var ultimasFuentesInicio: FuentesInicio?
    /// Snapshot local de RAM, límites, modelos y combinaciones.
    public var capacidad = EstadoSeccionDatos<RespuestaCapacidad>()
    @ObservationIgnored var vistasCapacidad = Set<UUID>()
    @ObservationIgnored var generacionCapacidad = 0
    @ObservationIgnored var reservaCapacidadLeida: ReservaCapacidad?
    @ObservationIgnored var tareaCapacidad: Task<Void, Never>?

    /// Estado propio de la pantalla Motores, con observación del macro.
    public var motoresCatalogo = EstadoSeccionDatos<RespuestaMotores>()
    public var usoMotores = EstadoSeccionDatos<RespuestaUso>()
    public var curvasMotores: RespuestaCurvas?
    public var benchmarkMultimediaMotores: RespuestaBenchmarkMultimedia?

    /// Perfiles de inferencia por modelo; el chat y los harnesses leen de aquí.
    public var perfiles = EstadoSeccionDatos<RespuestaPerfilesBrida>()

    /// Estado propio de Harnesses y Actividad.
    public var harnesses = EstadoSeccionDatos<[InstanciaHarness]>()
    public var peticiones = EstadoSeccionDatos<[PeticionActiva]>()
    /// Las que aún no han llegado al motor, de la misma lectura.
    var esperas: [EsperaPeticion] = []
    public var actividadSistema = EstadoSeccionDatos<ActividadSistema>()
    public var trabajo = EstadoSeccionDatos<RespuestaTrabajo>()

    /// Consulta de peticiones acotada a la visibilidad de las secciones que la piden.
    @ObservationIgnored var tareaPeticiones: Task<Void, Never>?
    /// Cada cuánto pregunta. Nil, parada.
    @ObservationIgnored var pasoPeticiones: Duration?

    /// Historial leído una sola vez para los gráficos del panel de mando.
    /// No es una sección navegable y no se vuelve a leer en reposo.
    public var pruebas: [MedicionPrueba] = []

    /// Estado de la lectura de benchmarks publicados (bajo demanda, sin sondeo).
    public var estadoMedidas: EstadoMedidas = .sinLeer

    /// Último snapshot de benchmarks conocido; tras un fallo es el anterior, desactualizado.
    public var medidas: RespuestaMedidas? { estadoMedidas.snapshot }

    /// Estado propio de la pantalla Cuentas.
    public var cuentas = EstadoSeccionDatos<RespuestaCuentas>()
    /// Proveedor en vinculación o desvinculación (etiqueta, nunca el token).
    public var proveedorEnVinculacion: String?
    /// Mensaje fijo de la última acción de Cuentas (éxito o fallo).
    public var mensajeAccion: String?
    /// Distingue un fallo (rojo) de una confirmación neutra en la pantalla Cuentas.
    public var mensajeAccionEsError: Bool = false
    /// Proveedor bajo desvinculación confirmada.
    public var proveedorEnDesvinculacion: String?
    /// Último resultado de «Comprobar» por proveedor (estado y alcance; nunca la clave).
    public var comprobacionesCuenta: [Proveedor: ResultadoComprobacionCuenta] = [:]
    /// Proveedor cuya clave se está comprobando ahora mismo.
    public var comprobandoCuenta: Proveedor?
    /// Versión de la clave guardada por proveedor. Vincular, cambiar o desvincular la suben al empezar y
    /// al terminar; un «Comprobar» en vuelo solo guarda su resultado si la versión no cambió.
    var versionesClave: [Proveedor: Int] = [:]

    /// Estado propio de la pantalla Almacenamiento: verbo real del backend.
    public var almacenamiento = EstadoSeccionDatos<RespuestaAlmacenamiento>()
    /// Almacenamientos conectados con su espacio (Inicio y la sección de almacenamiento).
    public var almacenamientos: LecturaAlmacenamientos = .cargando
    /// Nombre visible del almacenamiento principal, reactivo ante cambios del troncal.
    public private(set) var nombreAlmacenamiento: NombreAlmacenamiento

    /// Estado propio de Asistente, Búsqueda semántica y Uso. Cada acción llega
    /// por el Runner; nada se ejecuta al entrar en una pantalla.
    public var asistente = EstadoAsistente()
    /// Diagnóstico, plan firmado y vuelta atrás del Asistente. Compartido por la
    /// hoja «Arreglar con el Asistente» y la sección de diagnóstico.
    let reparacion: AlmacenReparacionAsistente
    /// Sube cuando cambian los avisos del servicio: las listas que los leen por su cuenta vuelven a leer.
    var cambiosDeAvisos = 0
    /// Identificación e importación de archivos locales.
    let identificar: AlmacenIdentificar
    public var busqueda = EstadoBusqueda()
    public var uso = EstadoSeccionDatos<RespuestaUso>()
    /// Última lectura de Uso de cada rango, para volver a uno ya visto sin esperar.
    @ObservationIgnored var usoPorRango: [Int: RespuestaUso] = [:]
    // Rango y filtros de Uso: solo estado de sesión. La persistencia entre
    // reinicios vive en la vista (`@AppStorage`), junto a modalidad y plegado.
    public var rangoUso: Int = 7
    public var filtroModeloUso: String = ""
    public var filtroMotorUso: String = ""
    public var retencion = EstadoSeccionDatos<RespuestaRetencion>()
    public var prometheus = EstadoSeccionDatos<RespuestaPrometheus>()
    /// Estado de la clave pública de confirmación y discrepancias con el backend.
    public var estadoFirmaBrida: EstadoFirmaAplicacion = .sinVerificar
    /// Acciones publicadas por el backend que esta versión aún no describe.
    public var advertenciaAccionesFirmaBrida: String?
    /// Estado público de la clave de operador mostrado en Privacidad.
    public var estadoOperadorFirmaBrida: EstadoOperadorFirmaBrida?
    /// Resultado de la última operación explícita sobre la clave de operador.
    public var mensajeFirmaOperador: String?
    @ObservationIgnored var comprobandoFirmaBrida = false
    public var revocandoFirmaOperador = false

    /// Estado vivo de las cargas por modelo (`modelo estado`): cargando, error y su paso.
    /// Solo se refresca mientras hay una carga en marcha; en reposo queda vacío.
    public var cargas: [String: EstadoCargaDTO] = [:]
    /// Modelos con un trabajo de carga en curso; el observador vive mientras no esté vacío.
    @ObservationIgnored var observadorCargas: Task<Void, Never>?
    @ObservationIgnored var escenaCargasActiva = true
    @ObservationIgnored var inventarioCargasVisible = false
    @ObservationIgnored let presenciaInventario = PresenciaDeVista()
    @ObservationIgnored let presenciaActividad = PresenciaDeVista()
    @ObservationIgnored let presenciaTrabajar = PresenciaDeVista()
    /// Motivos por los que se consultan las peticiones: Actividad y Trabajar.
    @ObservationIgnored var consultaPeticionesActividad = false
    @ObservationIgnored var consultaPeticionesTrabajar = false
    /// Primera vez que se vio cada carga en curso: así se cuenta lo que lleva aunque el gestor no publique su inicio.
    @ObservationIgnored var iniciosDeCarga: [String: Date] = [:]
    /// El modelo que se está encendiendo por adelantado y desde cuándo.
    var precalentando: [String: Date] = [:]
    /// Espera entre lecturas del estado de cargas (solo con trabajo en curso).
    @ObservationIgnored var intervaloCargas: Duration = .seconds(2)

    /// RAM total que publicó la última lectura de estado. La usa el Inventario para
    /// la barra de memoria prevista aunque Inicio no se haya abierto.
    public var ramTotalGib: Double?

    /// Número de lecturas: la prueba comprueba que no se emiten en reposo.
    /// Setter interno para el extension de carga; lectura pública para pruebas.
    var lecturas: Int = 0

    public var numeroLecturas: Int { lecturas }

    /// Generación de cada carga: solo la última lanzada escribe su resultado. Sin
    /// esto, una respuesta lenta anterior pisaba otra más reciente.
    @ObservationIgnored var generacionInicio = 0
    @ObservationIgnored var generacionInventario = 0
    @ObservationIgnored var generacionAlmacenamiento = 0
    /// Espera a que el servicio acabe de medir el disco. La guarda el almacén para que la prueba pueda aguardarla.
    @ObservationIgnored var seguimientoAlmacenamiento: Task<Void, Never>?
    @ObservationIgnored var pausaRecalculoAlmacenamiento: Duration = .seconds(2)
    /// Lectura de benchmarks compartida por las cargas que coinciden en el tiempo.
    @ObservationIgnored var lecturaMedidasEnCurso: Task<Void, Never>?
    @ObservationIgnored var medidasLeidas: ContinuousClock.Instant?
    @ObservationIgnored let capacidadReciente = LecturaReciente<RespuestaCapacidad>()
    @ObservationIgnored let motoresRecientes = LecturaReciente<RespuestaMotores>()
    /// La lectura del estado que alguien ya ha pedido y todavía no se ha publicado.
    @ObservationIgnored var estadoEnCurso: Task<RespuestaEstadoApp, any Error>?

    /// Contador interno de lecturas, usado por las cargas y las pruebas.
    func registrarLectura() { lecturas += 1 }

    /// Caché local de la última lectura y copia en memoria para no releer el disco.
    @ObservationIgnored let cacheLayout: InstantaneaLayoutAlmacen
    /// Almacenamiento conserva una proyección separada para no inflar el layout de arranque.
    @ObservationIgnored let cacheAlmacenamiento: AlmacenInstantaneaSeccion<InstantaneaAlmacenamiento>
    @ObservationIgnored var ultimaInstantanea: InstantaneaLayout?
    /// Generación monotonic de escrituras: la pasa al actor para que descarte las atrasadas.
    @ObservationIgnored var generacionInstantanea = 0
    @ObservationIgnored var invalidacionEnCurso = false
    @ObservationIgnored var invalidacionPendiente = false
    @ObservationIgnored var esperaInvalidacion: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored var timeoutsInvalidacion: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored let escritorInstantaneaDePrueba: (@Sendable (InstantaneaLayout, Int) async -> Void)?
    @ObservationIgnored let esperarPlazoInvalidacionDePrueba: (@Sendable () async -> Void)?
    /// Fallos al guardar o borrar la instantánea: por omisión van al log del
    /// sistema; las pruebas inyectan un recogedor para comprobar que no se tragan.
    @ObservationIgnored var registrarErrorDeEscritura: (@Sendable (String) -> Void)?
    /// Lecturas vivas propiedad del almacén: cambiar de sección no las cancela.
    @ObservationIgnored var tareasVivas: [String: Task<Void, Never>] = [:]
    /// Tras borrar los datos, ninguna lectura anterior puede recrear la instantánea.
    @ObservationIgnored var instantaneaBorrada = false
    /// Aviso global de mutación del catálogo mientras viva este almacén.
    @ObservationIgnored var testigoCatalogo: NSObjectProtocol?
    /// Aviso global de cambio en la configuración del volumen troncal.
    @ObservationIgnored var testigoAlmacenamiento: NSObjectProtocol?
    /// Centro por el que llegan y salen los avisos de catálogo y de borrado. En la
    /// app es el del sistema; una prueba inyecta uno propio para que los avisos de
    /// otras pruebas en paralelo no la alcancen.
    @ObservationIgnored let avisos: NotificationCenter
    @ObservationIgnored let cajaCatalogo = AvisoCatalogoBrida()

    public convenience init(
        cliente: BackendCliente = BackendCliente(),
        lector: any LectorArchivosLocales = LectorArchivosLocalesSistema(),
        ahora: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(cliente: cliente, lector: lector, ahora: ahora, firmador: FirmaBrida.compartida)
    }

    init(
        cliente: BackendCliente,
        lector: any LectorArchivosLocales,
        ahora: @escaping @Sendable () -> Date,
        firmador: any FirmadorConfirmacionesBrida,
        cacheLayout: InstantaneaLayoutAlmacen = .porOmision(),
        deshacer: PilaDeshacer = .compartida,
        escritorInstantaneaDePrueba: (@Sendable (InstantaneaLayout, Int) async -> Void)? = nil,
        esperarPlazoInvalidacionDePrueba: (@Sendable () async -> Void)? = nil,
        programarHidratacionInicial: Bool = true,
        avisos: NotificationCenter = .default
    ) {
        defer {
            OcupacionBrida.compartida.registrar(self) {
                let trabaja = $0.asistente.fase == .consultando || $0.asistente.fase == .proponiendo
                    || [.diagnosticando, .preparando, .aplicando].contains($0.asistente.faseAutopiloto)
                return trabaja ? .respuesta : $0.asistente.entrada.isEmpty ? nil : .textoSinEnviar
            }
        }
        self.avisos = avisos
        self.deshacer = deshacer
        self.cliente = cliente
        self.lector = lector
        self.firmador = firmador
        self.ahora = ahora
        self.cacheLayout = cacheLayout
        self.escritorInstantaneaDePrueba = escritorInstantaneaDePrueba
        self.esperarPlazoInvalidacionDePrueba = esperarPlazoInvalidacionDePrueba
        self.cacheAlmacenamiento = AlmacenInstantaneaSeccion(
            url: cacheLayout.url.deletingLastPathComponent().appendingPathComponent("almacenamiento-v1.json"),
            nombreAnterior: NombresAnteriores.deEstaApp.almacenamiento.map { "\($0)-v1.json" },
            activa: cacheLayout.activa,
            escritor: cacheLayout.escritor
        )
        self.condiciones = CondicionesGlobales()
        self.nombreAlmacenamiento = NombreAlmacenamiento.actual
        self.identificar = AlmacenIdentificar(cliente: cliente, firmador: firmador)
        self.reparacion = AlmacenReparacionAsistente(cliente: cliente, firmador: firmador)
        self.reparacion.alCambiar = { [weak self] in await self?.releerAvisos() }
        aplicarEstadoDeCaptura()
        // Si una orden de la app cambia modelos o motores, la
        // instantánea deja de valer al instante, también si la app se cierra
        // antes de refrescar la sección.
        cajaCatalogo.almacen = self
        testigoCatalogo = avisos.addObserver(
            forName: .bridaCatalogoDeModelosCambiado, object: nil, queue: .main
        ) { [caja = cajaCatalogo] _ in
            Task { @MainActor in await caja.almacen?.invalidarInstantaneaDeCatalogo() }
        }
        testigoAlmacenamiento = avisos.addObserver(
            forName: BaseSegunTroncal.configuracionCambio, object: nil, queue: .main
        ) { [caja = cajaCatalogo] _ in
            Task { @MainActor in caja.almacen?.actualizarNombreAlmacenamiento() }
        }
        // Ni decodificar ni ensamblar en el hilo principal. La preparación
        // (JSON → contratos → modelos de vista) corre fuera del main y solo las
        // asignaciones finales vuelven al actor principal.
        if programarHidratacionInicial { programarHidratacion() }
    }

    isolated deinit {
        if let testigoCatalogo {
            avisos.removeObserver(testigoCatalogo)
        }
        if let testigoAlmacenamiento {
            avisos.removeObserver(testigoAlmacenamiento)
        }
    }

    /// Relee una sola vez el nombre visible del almacenamiento tras un cambio de troncal.
    func actualizarNombreAlmacenamiento() {
        let actual = NombreAlmacenamiento.recargar()
        if actual != nombreAlmacenamiento {
            nombreAlmacenamiento = actual
        }
    }

    /// Programa la hidratación sin bloquear `init`. El trabajo pesado lo hace
    /// `hidratarDesdeInstantanea` en segundo plano.
    private func programarHidratacion() {
        Task { @MainActor in await self.hidratarDesdeInstantanea() }
    }

    /// Borra la instantánea y deja de mostrar datos de la sesión anterior.
    /// Las escrituras con generación anterior son rechazadas por el actor.
    public func borrarInstantanea() async {
        instantaneaBorrada = true
        generacionInstantanea += 1
        let generacion = generacionInstantanea
        do {
            try await cacheLayout.borrarTodo(generacion: generacion)
        } catch {
            avisarFalloDeEscritura("borrar", AlmacenApp.firmaDeFallo(error))
        }
        generacionAlmacenamiento += 1
        ultimaInstantanea = nil
        ponerPanelInicio(nil)
        ultimasFuentesInventario = nil
        ultimasFuentesInicio = nil
        enMarcha = nil
        estadoVigente = nil
        avisos.post(name: .bridaInstantaneaBorrada, object: nil)
        olvidar(&inicio)
        olvidar(&inventario)
        olvidar(&motoresCatalogo)
        olvidar(&harnesses)
        olvidar(&perfiles)
        olvidar(&almacenamiento)
        usoPorRango = [:]
        motoresRecientes.olvidar()
        medidasLeidas = nil
        capacidadReciente.olvidar()
        olvidar(&uso)
        olvidar(&actividadSistema)
    }

    /// Deja una sección como recién abierta: sin valor, sin marca y sin
    /// procedencia. La fase vuelve a cargando para que la vista muestre su
    /// esqueleto en vez de datos viejos sin indicador.
    private func olvidar<V>(_ estado: inout EstadoSeccionDatos<V>) {
        estado.valor = nil
        estado.marca = nil
        estado.detalle = nil
        estado.fase = .cargando
        estado.refrescando = false
        estado.desdeInstantanea = false
        estado.errorInstantanea = nil
        estado.horaInstantanea = nil
    }


    /// Capturas (`--estado=…` con `--seccion=inventario`): fija la fase del
    /// inventario sin leer el backend. Con `valor` presente `cargarSiHaceFalta`
    /// no la pisa; «Actualizar» sí vuelve a leer. Sin el argumento no hace nada.
    private func aplicarEstadoDeCaptura() {
        let faseInventario = ArgumentosEstados.fase(.listo, seccion: "inventario")
        if faseInventario != .listo {
            inventario.valor = []
            inventario.fase = faseInventario
        }
        // Los estados vacío, carga y error de Perfiles se fotograían con el mismo
        // argumento de captura que ya usa Inventario, sin tocar el backend.
        let fasePerfiles = ArgumentosEstados.fase(.listo, seccion: "perfiles")
        if fasePerfiles != .listo {
            perfiles.valor = nil
            perfiles.fase = fasePerfiles
            perfiles.detalle = nil
        }
    }

    // MARK: - Condiciones globales

    /// Condiciones que revelan los errores ya guardados por las secciones. Se
    /// recalcula al leer: cuando una lectura vuelve a funcionar, desaparece sola.
    var condicionesDeBackend: Set<CondicionGlobal> {
        var activas: Set<CondicionGlobal> = []
        func sumar<V>(_ estado: EstadoSeccionDatos<V>) {
            guard case .error = estado.fase, let condicion = CondicionGlobal.desde(
                detalle: estado.detalle, almacenamiento: nombreAlmacenamiento) else { return }
            activas.insert(condicion)
        }
        sumar(inicio); sumar(inventario); sumar(motoresCatalogo); sumar(usoMotores)
        sumar(harnesses); sumar(peticiones); sumar(actividadSistema); sumar(trabajo)
        sumar(cuentas); sumar(almacenamiento); sumar(uso); sumar(retencion); sumar(prometheus)
        return activas
    }

    /// Condiciones activas ahora mismo y la única banda que corresponde mostrar.
    var estadoCondiciones: EstadoCondiciones {
        condiciones.estado(backend: condicionesDeBackend)
    }

    /// Motivo por el que una acción está deshabilitada, o `nil` si puede usarse.
    func motivoBloqueo(para accion: AccionAfectable) -> String? {
        estadoCondiciones.motivoBloqueo(para: accion)
    }

    /// Carga inicial de una sección. Con instantánea visible, la confirmación
    /// viva se lanza como tarea propiedad del almacén: cambiar de sección no la
    /// cancela y, si se cancela por otra causa, al volver se reintenta.
    public func cargarSiHaceFalta(_ seccion: Seccion) async {
        if datosEnMemoria(seccion.id) {
            MedicionArranque.registrar("datos-listos", seccion: seccion.id, origen: "memoria")
            if ["inicio", "inventario", "harnesses"].contains(seccion.id) { await ponerseAlDia() }
        }
        switch seccion.id {
        case "inicio":
            if inicio.valor == nil { await leerEntera("inicio") }
            else if inicio.desdeInstantanea || inicio.marca?.esObsoleta(ahora: ahora(), plazo: ModelosEnMarcha.vigencia) == true {
                iniciarRefrescoVivo("inicio")
            }
        case "inventario":
            if inventario.valor == nil { await leerEntera("inventario") }
            else if inventario.desdeInstantanea { iniciarRefrescoVivo("inventario") }
        case "harnesses":
            if harnesses.valor == nil { await leerEntera("harnesses") }
            else if harnesses.desdeInstantanea { iniciarRefrescoVivo("harnesses") }
        case "perfiles":
            if perfiles.valor == nil { await leerEntera("perfiles") }
            else if perfiles.desdeInstantanea { iniciarRefrescoVivo("perfiles") }
        case "motores":
            if motoresCatalogo.valor == nil { await leerEntera("motores") }
            else if motoresCatalogo.desdeInstantanea { iniciarRefrescoVivo("motores") }
        case "actividad" where actividadSistema.valor == nil: await cargarActividad()
        case "almacenamiento":
            if almacenamiento.valor == nil || almacenamiento.desdeInstantanea { await cargarAlmacenamiento() }
        default: break
        }
    }

    /// Dato completo confirmado por una lectura viva; una instantánea aún se
    /// considera obsoleta hasta que la lectura actual la sustituya.
    private func datosEnMemoria(_ id: String) -> Bool {
        switch id {
        case "inicio": return inicio.valor != nil && !inicio.desdeInstantanea
        case "inventario": return inventario.valor != nil && !inventario.desdeInstantanea
        case "motores": return motoresCatalogo.valor != nil && !motoresCatalogo.desdeInstantanea
        case "harnesses": return harnesses.valor != nil && !harnesses.desdeInstantanea
        case "perfiles": return perfiles.valor != nil && !perfiles.desdeInstantanea
        case "almacenamiento": return almacenamiento.valor != nil && !almacenamiento.desdeInstantanea
        case "actividad": return actividadSistema.valor != nil
        default: return false
        }
    }

    /// Espera al dato vivo antes de decidir. Con instantánea visible espera la
    /// lectura en curso (o la inicia); si el dato ya es vivo, no relee.
    public func asegurarDatoVivo(_ id: String) async {
        // Quien llegue después espera a esta misma lectura en vez de empezar otra.
        let falta = switch id {
        case "inicio": inicio.desdeInstantanea || inicio.valor == nil
        case "inventario": inventario.desdeInstantanea || inventario.valor == nil
        case "harnesses": harnesses.desdeInstantanea || harnesses.valor == nil
        case "perfiles": perfiles.desdeInstantanea || perfiles.valor == nil
        case "motores": motoresCatalogo.desdeInstantanea || motoresCatalogo.valor == nil
        default: false
        }
        if falta || tareasVivas[id] != nil { await leerEntera(id) }
    }

    /// La primera lectura de una sección acaba aunque la persona se vaya antes: al volver tiene que estar.
    private func leerEntera(_ id: String) async {
        iniciarRefrescoVivo(id)
        await tareasVivas[id]?.value
    }

    /// Tarea no cancelable por la vista que la pide. `Task {}` no hereda la
    /// cancelación del `.task` de SwiftUI, así que el dato vivo llega aunque se
    /// cambie de sección mientras se lee.
    private func iniciarRefrescoVivo(_ id: String) {
        guard tareasVivas[id] == nil else { return }
        let tarea = Task { @MainActor in
            switch id {
            case "inicio": await cargarInicio()
            // La primera lectura aprovecha lo que Inicio o Motores acaban de preguntar.
            case "inventario": await cargarInventario(conLoReciente: true)
            case "harnesses": await cargarHarnesses()
            case "perfiles": await cargarPerfiles()
            case "motores": await cargarMotores()
            default: break
            }
            tareasVivas.removeValue(forKey: id)
        }
        tareasVivas[id] = tarea
    }

    /// Al volver a primer plano, reintenta toda instantánea que siga sin confirmar.
    public func reintentarInstantaneasPendientes() async {
        if inicio.desdeInstantanea { iniciarRefrescoVivo("inicio") }
        if inventario.desdeInstantanea { iniciarRefrescoVivo("inventario") }
        if motoresCatalogo.desdeInstantanea { iniciarRefrescoVivo("motores") }
        if harnesses.desdeInstantanea { iniciarRefrescoVivo("harnesses") }
        if perfiles.desdeInstantanea { iniciarRefrescoVivo("perfiles") }
    }

    /// Refresco explícito (botón «Actualizar»): vuelve a leer ambas secciones.
    public func refrescarTodo() async {
        await withTaskGroup(of: Void.self) { grupo in
            grupo.addTask { await self.cargarInicio() }
            grupo.addTask { await self.cargarInventario() }
        }
        if !vistasCapacidad.isEmpty { await cargarCapacidad(reserva: reservaCapacidadLeida) }
    }

    /// Estado resuelto de un modelo: `activo` del inventario cruzado con su último trabajo de carga.
    public func estadoDeCarga(_ modelo: ModeloSnapshot) -> EstadoCargaModelo {
        EstadoCargaModelo(activo: modelo.activo, cargadoDesde: modelo.cargadoDesde, leido: enMarcha?.capturado,
                          carga: cargas[modelo.idBackend])
    }

    /// Al volver a la ventana: refresca lo que ya se mostró y no es de ahora mismo.
    public func alVolverAFoco() async {
        actualizarNombreAlmacenamiento()
        condiciones.releerVolumen()
        await reintentarInstantaneasPendientes()
        if enMarcha != nil { await ponerseAlDia() }
        await releerObsoletos(ModelosEnMarcha.vigencia)
        // Volver a primer plano es un evento explícito; solo lee capacidad si
        // alguna vista que la presenta sigue abierta.
        if !vistasCapacidad.isEmpty { await cargarCapacidad(reserva: reservaCapacidadLeida) }
    }
}
