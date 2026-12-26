//
//  AppEntry.swift — entry point con el almacén compartido inyectado
//
//  El refresco al volver a la ventana es un cambio de `scenePhase`, no un
//  temporizador. La app no consulta nada mientras está en segundo plano.
//

import AppKit
import BarraBrida
import CoreSpotlight
import GestorModelosCore
import SwiftUI

@main
struct AppEntry: App {
    /// Delegate del evento «open» (soltado de documentos sobre el Dock, «Abrir
    /// con»): enruta los documentos declarados en Info.plist al asistente.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @State private var estado: EstadoSecciones
    @State private var almacen: AlmacenApp
    @State private var primeraEjecucion: EstadoPrimeraEjecucion
    @State private var descargas: AlmacenDescargas
    @State private var preferencias: PreferenciasApp
    @State private var panel = PanelGlobal()
    @State private var favoritos: AlmacenFavoritos
    @State private var comparador: ComparadorModelosAlmacen
    @State private var gestorFichas = GestorVentanasFicha()
    @State private var explorador = AlmacenExplorador()
    @State private var superposiciones = SuperposicionesBrida()
    @State private var idioma: IdiomaApp
    @State private var atajosAbiertos = false
    @State private var menu = EstadoVivoDelMenu()
    /// Una sola pila para toda la app; el menú y los almacenes comparten esta
    /// instancia, así que los nombres del menú corresponden al estado real.
    private let deshacer = PilaDeshacer.compartida
    @Environment(\.scenePhase) private var faseEscena
    /// Consumo único de las acciones de avisos; también sobrevive al arranque
    /// desde una notificación.
    private let accionesAvisos: CoordinadorAccionesAvisos

    init() {
        ConexionesHeredadas.soltar()
        // Lo que el Asistente pide a la app: responde y sale sin crear ventana.
        OrdenesApp.ejecutarSiSePide()
#if BRIDA_TERMINAL_INTERNO
        TerminalInterno.ejecutarSiSePide()
#endif
        // La barra, con la app cerrada, y la versión anterior mientras se abre la nueva. Salen sin crear ventana.
        ActualizacionSinVentana.ejecutarSiSePide()
        RelevoBrida.ejecutarSiSePide()
        MedicionArranque.iniciar()
        let defaults = CapturaAisladaIdiomas.defaultsAislados() ?? .standard
        // Antes de que nadie las lea: lo guardado por una versión con otros nombres pasa a los de ahora.
        NombresAnteriores.deEstaApp.mudarPreferencias(defaults, dominio: Bundle.main.bundleIdentifier)
        _idioma = State(initialValue: CapturaAisladaIdiomas.idiomaApp())
        _primeraEjecucion = State(initialValue: EstadoPrimeraEjecucion(defaults: defaults))
        _comparador = State(initialValue: ComparadorModelosAlmacen(defaults: defaults))
        // E2E de ventana: un ejecutable lanzado desde una terminal puede nacer sin
        // política de activación y no crear escena. Solo con el argumento de prueba.
        if ArgumentosCaptura.valor("ventana-pruebas") != nil {
            NSApplication.shared.setActivationPolicy(.regular)
        }
        // La firma del ejecutable se lee en segundo plano antes de que el hilo
        // principal necesite el modo de almacén (vistas y modos de arranque).
        SeleccionAlmacenFirmaBrida.precalentarIdentidadCodigo()
        // Captura fuera de pantalla (sin ventana visible); sale antes de crear la app.
        RenderSinPantalla.ejecutarSiSePide()
        // instalar.sh valida el acceso al llavero antes de cerrar la instalación.
        VerificacionLlaveroBridaPreinstalacion.ejecutarSiSePide()
        // El backend consulta y avanza el ancla de la firma; sale sin crear ventana.
        ModoAnclaBrida.ejecutarSiSePide()
        // Exporta exclusivamente la parte pública desde una app de pruebas.
        ExportarClaveBridaPruebas.ejecutarSiSePide()
        // Solo se activa con la orden exacta desde Brida instalada estable.
        RegistroClaveBridaPruebas.ejecutarSiSePide()
        // `empaquetar.sh` genera el libro de Ayuda con el propio binario antes
        // de firmar. Este modo sale sin crear ninguna ventana.
        GeneradorAyudaBrida.ejecutarSiSePide()
        // `instalar.sh` valida el bundle recién colocado con este modo. Sale
        // antes de crear ninguna ventana; no toca red ni preferencias.
        AutocomprobacionInstalacion.ejecutarSiSePide()
        // La primera vez que se abre una versión recién instalada, la anterior vigila que funcione.
        EstrenoBrida.comprobar()
        // Registra el Help Book para que el menú Ayuda de macOS muestre su
        // buscador y encuentre las secciones del manual.
        if !CapturaAisladaIdiomas.activa {
            _ = NSHelpManager.shared.registerBooks(in: .main)
        }
#if DEBUG
        if ArgumentosCaptura.escenarioDeshacerFallido() {
            RegistroEnviosA.compartido.registrar(
                TextosZona02a.t("zona02a.appentryswift.003"),
                error: true
            )
        }
#endif
        // Antes de crear la ventana: macOS lee su sitio al ponerle nombre.
        if !CapturaAisladaIdiomas.activa {
            LimpiezaPreferencias.mudarMarcos()
            PreferenciasCivitai.conservarLoQueSeVeia(en: defaults)
        }
        _atajosAbiertos = State(initialValue: ArgumentosCaptura.atajosAbiertos())
        // Los mismos objetos que inyecta el entorno, accesibles al coordinador
        // de avisos sin capturar `self` (que aún se está inicializando).
        let preferencias = PreferenciasApp(defaults: defaults)
        _preferencias = State(initialValue: preferencias)
        let panel = PanelGlobal()
        _panel = State(initialValue: panel)
        let gestorFichas = GestorVentanasFicha()
        _gestorFichas = State(initialValue: gestorFichas)
        // Se conserva la restauración nativa del marco; con `.presented` la principal
        // siempre se muestra, aunque no hubiera ventanas. Los iconos SVG se leen y
        // rasterizan en segundo plano una sola vez, para que ningún cuerpo de vista
        // (Galería, Civitai) decodifique al desplazarse.
        IconoRaster.precargarEnSegundoPlano(estilo: .pixel)
        FuentesBrida.registrar()
        let estado = EstadoSecciones(defaults: defaults)
        // En X, `--barra=plegada` solo pliega la barra de filtros (VistaX); la lateral se queda.
        if ArgumentosCaptura.barraPlegada(), ArgumentosCaptura.valor("seccion") != "x" {
            // Solo para esta ejecución: no se persiste la preferencia.
            estado.columnas = .detailOnly
        }
        if let id = ArgumentosCaptura.valor("seccion"),
           let elegida = Seccion.todasPorId[id] {
            estado.seccion = elegida
        } else if let inicio = Seccion.todasPorId["inicio"],
                  ArgumentosCaptura.valor("puesta-en-marcha") != nil
                  || (!ArgumentosCaptura.esCaptura
                      && ReglasAsistentePrimeraEjecucion.quedaPendiente(RepositorioProgresoAsistente().cargar())) {
            // La puesta en marcha se presenta en Inicio: si la sesión anterior
            // quedó en otra sección, no se puede quedar sin mostrarse.
            estado.seccion = inicio
        }
        if let archivo = ArchivoVistaAbierta.deEstaApp() { estado.anotarVista = archivo.anotar }
        _estado = State(initialValue: estado)
        let directorioFavoritos = PruebaKeychain.activa
            ? FileManager.default.temporaryDirectory.appendingPathComponent("brida-smoke-\(UUID().uuidString)", isDirectory: true)
            : nil
        let favoritos = AlmacenFavoritos(directorio: directorioFavoritos)
        _favoritos = State(initialValue: favoritos)
        // El Asistente cambia favoritos, proyectos, memoria… desde otro proceso, también con la ventana cerrada.
        AvisoPersonal.escuchar { AvisoPersonal.releer(favoritos: favoritos) }
#if DEBUG
        let lectorActividad: any LectorArchivosLocales = ModoE2EAsistente.directorioDatos
            .flatMap { LectorArchivosLocalesSistema.paraE2E(rutaDirectorio: $0) }
            ?? LectorArchivosLocalesSistema()
        let almacen = AlmacenApp(lector: lectorActividad)
#else
        let almacen = AlmacenApp()
#endif
        let descargas = AlmacenDescargas(
            cliente: almacen.clienteDescargas, firmador: almacen.firmador)
        // Una descarga terminada instala el modelo en Recomendados; el uso en
        // Estudio, Voz, 3D y Chat se registra en el mismo almacén (y persiste).
        CableadoRecomendados.conectar(
            app: almacen, descargas: descargas, estudio: .compartido,
            voz: .compartido, tresD: .compartido)
        // Las intenciones consultan los mismos almacenes, sin retenerlos.
        EntornoIntentsBrida.registrar(almacen: almacen, descargas: descargas)
        _almacen = State(initialValue: almacen)
        _descargas = State(initialValue: descargas)
        accionesAvisos = CoordinadorAccionesAvisos(
            descargas: descargas,
            cliente: almacen.cliente,
            abrir: { accion in
                guard let enlace = accion.enlace
                        ?? NotificacionesBridaMapa.enlace(tipo: accion.tipo, accion: .abrir, id: accion.id) else {
                    return
                }
                NSApp.activate(ignoringOtherApps: true)
                EnlaceBridaEnrutador.enrutar(enlace, estado: estado, panel: panel,
                                             gestor: gestorFichas, preferencias: preferencias,
                                             arreglar: { almacen.abrirReparacion(instancia: $0) })
            },
            repetir: { accion in
                await AccionesRepetirAviso.ejecutar(accion, cliente: almacen.cliente, estado: estado)
            },
            seleccionarDescargas: {
                if let seccion = Seccion.todasPorId["descargas"] {
                    estado.seleccionar(seccion)
                }
            },
            refrescarActividad: {
                await almacen.cargarActividad()
                await almacen.cargarInicio()
            },
            retirar: { identificador in
                guard AvisosSistemaBrida.disponible else { return }
                NotificacionesBrida.compartidas.retirar(identificador: identificador)
            })
    }

    var body: some Scene {
        WindowGroup(id: LimpiezaPreferencias.ventanaPrincipal) {
            RaizConEntorno(almacen: almacen, primeraEjecucion: primeraEjecucion, descargas: descargas,
                           estado: estado, preferencias: preferencias, panel: panel, favoritos: favoritos,
                           comparador: comparador, gestorFichas: gestorFichas, explorador: explorador,
                           superposiciones: superposiciones, idioma: idioma, menu: menu) {
            if PruebaKeychain.activa {
                VistaPruebaKeychain()
            } else {
            ShellView(estado: estado)
                .onAppear {
                    MedicionArranque.registrar("ventana-abierta", seccion: "app")
                    ArgumentosCaptura.aplicarApariencia()
                    ArgumentosCaptura.activarParaCaptura()
                    // Contador de frames de perfil; solo con --fps-log en una ranura de pruebas.
                    _ = FPSPerfil.activarSiPiden()
#if !BRIDA_SIN_CAPTURAS
                    RecorridoFluidez.empezarSiSePide(estado: estado, panel: panel)
#endif
                    if !CapturaAisladaIdiomas.activa {
                        Task { await almacen.comprobarFirmaBrida() }
                    }
                    // La captura puede recorrer el diagnóstico y la reparación reales del
                    // sandbox; sin `--seccion` y `--reparacion=` no hace nada.
                    Task { await almacen.prepararCapturaReparacion() }
                    if !CapturaAisladaIdiomas.activa {
                        ArranqueBarraBrida.registrarYArrancar()
                    }
                    // Icono del Dock guardado (o `--icono=`), sin fundido al arrancar.
                    preferencias.aplicarIcono(animar: false)
#if !BRIDA_SIN_CAPTURAS
                    if let cantidad = ArgumentosCaptura.comparar() {
                        ComparadorCaptura.sembrar(cantidad, en: comparador)
                    }
#endif
                    // Índice de Spotlight, una vez por proceso y en segundo plano.
                    Task { await IndexadorSpotlightBrida.compartido.sincronizar(almacen: almacen) }
                    // Comprobación explícita del permiso de macOS en capturas.
                    if let tipo = ArgumentosCaptura.avisoPrueba() {
                        Task { await NotificacionesBrida.compartidas.avisar(tipo: tipo, id: "prueba-r2") }
                    }
                    // Una notificación puede haber abierto la app; la acción espera en el
                    // buzón hasta que la escena existe y se consume una vez.
                    Task { await DespachoAccionesAvisos.drenar(coordinador: accionesAvisos) }
                    Task { await almacen.sincronizarAvisosVigilante() }
                    // Cierra una actualización que quedara a medias, barre sus temporales y consulta
                    // la última publicación si hay repositorio configurado, al abrir y una vez al día.
                    // Si se actualiza sola, la descarga y la instala cuando no corta nada.
                    Task {
                        await AlmacenActualizacionBrida.compartido.arrancar()
                        await AlmacenActualizacionBrida.compartido.vigilar()
                    }
                }
                .hojaBrida(isPresented: Binding(
                    get: { comparador.abierto },
                    set: { comparador.abierto = $0 }
                ), titulo: TextosZona02a.t("zona02a.appentryswift.004")) {
                    VistaComparadorModelos()
                }
                .bloquearDeshacer(con: Binding(
                    get: { comparador.abierto },
                    set: { comparador.abierto = $0 }
                ), pila: deshacer)
                .hojaBrida(isPresented: Binding(
                    get: { panel.abierto },
                    set: { panel.abierto = $0 }
                ), titulo: TextosZona02a.t("zona02a.appentryswift.005"), animar: false,
                           alRestaurarFocoSiRaiz: { panel.devolverFocoADisparador() }, anchoMaximo: 760, pieFijo: true,
                           velo: SuperposicionesBrida.Capa.veloDePaleta) {
                    PanelBusquedaVista()
                }
                .bloquearDeshacer(con: Binding(
                    get: { panel.abierto },
                    set: { panel.abierto = $0 }
                ), pila: deshacer)
                .hojaBrida(isPresented: $atajosAbiertos, titulo: TextosZona02a.t("zona02a.appentryswift.001")) {
                    VistaAyudaBrida(atajos: preferencias.atajos)
                }
                .bloquearDeshacer(con: $atajosAbiertos, pila: deshacer)
                .hojaBrida(isPresented: Binding(
                    get: { almacen.reparacion.abierta },
                    set: { if !$0 { almacen.reparacion.solicitarCierre() } }
                ), titulo: TextosZona02a.t("zona02a.appentryswift.002"), anchoMaximo: 760) {
                    HojaReparacionAsistente(reparacion: almacen.reparacion)
                }
                .bloquearDeshacer(con: Binding(
                    get: { almacen.reparacion.abierta },
                    set: { if !$0 { almacen.reparacion.solicitarCierre() } }
                ), pila: deshacer)
                .overlay(alignment: .bottom) { AvisoDeshacerBrida(pila: deshacer) }
                .environment(deshacer)
                .modifier(AperturaManualCaptura())
                .modifier(EscenaTrabajar(almacen: .compartido))
                .onChange(of: faseEscena) { _, nueva in
                    descargas.alCambiarEscena(nueva == .active)
                    guard nueva == .active else { return }
                    Task { await almacen.alVolverAFoco() }
                }
                .modifier(PublicaEnWidget(almacen: almacen, descargas: descargas, preferencias: preferencias))
                // Enlaces brida://: se navega con la navegación existente. Otros
                // enlaces por esquema (HF/Civitai) van al asistente como
                // entrada. Los de archivo (file://) lo enruta AppDelegate a
                // través del evento «open»; aquí se ignoran para no duplicar.
                .onOpenURL { url in
                    if url.scheme?.lowercased() == "brida" {
                        EnlaceBridaEnrutador.enrutar(url.absoluteString, estado: estado, panel: panel,
                                                     gestor: gestorFichas, preferencias: preferencias,
                                                     arreglar: { almacen.abrirReparacion(instancia: $0) })
                    } else if !url.isFileURL {
                        EntradaModelosEnrutador.enrutar(url.absoluteString, almacen: almacen, estado: estado)
                    }
                }
                // Clic o acción de una notificación → mismo enrutador y mismas
                // órdenes tipadas que el panel.
                .onReceive(NotificationCenter.default.publisher(for: .bridaAccionAviso)) { nota in
                    guard let accion = nota.object as? AccionAvisoPendiente else { return }
                    Task {
                        _ = await DespachoAccionesAvisos.procesar(
                            accion, coordinador: accionesAvisos)
                    }
                }
                // El Asistente ha cambiado una preferencia desde fuera de la ventana.
                .onReceive(AvisoPreferencias.recibidos) { _ in
                    preferencias.releer()
                    PreferenciasCivitai.compartidas.releer()
                    PreferenciasContenido.compartidas.releer()
                    idioma.recargar()
                }
                // Un resultado de Spotlight trae su enlace en la actividad.
                .onContinueUserActivity(CSSearchableItemActionType) { actividad in
                    guard let identificador = actividad.userInfo?[CSSearchableItemActivityIdentifier] as? String
                    else { return }
                    NSApp.activate(ignoringOtherApps: true)
                    EnlaceBridaEnrutador.enrutar(identificador, estado: estado, panel: panel,
                                                 gestor: gestorFichas, preferencias: preferencias,
                                                 arreglar: { almacen.abrirReparacion(instancia: $0) })
                }
                .modifier(RecuerdaSeccion(estado: estado))
            }
            }
        }
        .defaultSize(width: ArgumentosCaptura.tamanoVentana().width,
                     height: ArgumentosCaptura.tamanoVentana().height)
        .windowStyle(.hiddenTitleBar)
        // Marco restaurado; la principal siempre se presenta.
        .restorationBehavior(CapturaAisladaIdiomas.activa ? .disabled : .automatic)
        .defaultLaunchBehavior(.presented)
        .commands {
            ComandosBrida(estado: estado, almacen: almacen, explorador: explorador, fichas: gestorFichas,
                          preferencias: preferencias, panel: panel, deshacer: deshacer, menu: menu,
                          ayudaAbierta: $atajosAbiertos)
            ComandosAyudaBrida(atajosAbiertos: $atajosAbiertos, atajos: preferencias.atajos) {
                estado.seleccionar(Seccion.inicio)
                primeraEjecucion.repetirDesdeAyuda()
            }
            ComandosVentanasTrabajo()
        }
        // Evidencia de consumo: segunda ventana solo con --p3-medicion=<modo>.
        // Sin el argumento queda suprimida: no se crea ventana ni cambia nada.
        WindowGroup(TextosZona02a.t("zona02a.appentryswift.006"), id: "medicion") {
            VistaMedicion()
                .environment(idioma)
                .environment(\.locale, idioma.locale)
                .movimientoBrida()
                .onAppear {
                    ArgumentosCaptura.aplicarApariencia()
                    ArgumentosCaptura.activarParaCaptura()
                }
        }
        .defaultSize(width: 560, height: 560)
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(ModoMedicion.activo ? .presented : .suppressed)
        // Es una herramienta de quien desarrolla Brida: no sale en Archivo › Nuevo.
        .commandsRemoved()

        WindowGroup(id: VentanaFichaScene.id, for: IdFichaModelo.self) { id in
            if let ficha = id.wrappedValue {
                RaizConEntorno(almacen: almacen, primeraEjecucion: primeraEjecucion, descargas: descargas,
                               estado: estado, preferencias: preferencias, panel: panel, favoritos: favoritos,
                               comparador: comparador, gestorFichas: gestorFichas, explorador: explorador,
                               superposiciones: superposiciones, idioma: idioma, menu: menu) {
                    VentanaFicha(id: ficha).respaldoVentana()
                }
            }
        }
        .defaultSize(width: 960, height: 760)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)

        WindowGroup(id: VentanaFichaUniversalScene.id, for: IdFichaUniversal.self) { id in
            if let ficha = id.wrappedValue {
                RaizConEntorno(almacen: almacen, primeraEjecucion: primeraEjecucion, descargas: descargas,
                               estado: estado, preferencias: preferencias, panel: panel, favoritos: favoritos,
                               comparador: comparador, gestorFichas: gestorFichas, explorador: explorador,
                               superposiciones: superposiciones, idioma: idioma, menu: menu) {
                    VentanaFichaUniversal(id: ficha).respaldoVentana()
                }
            }
        }
        .defaultSize(width: 860, height: 700)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)

        // Chat, Galería, Comparador y Estudio en ventanas propias. Cada valor
        // es una ventana; la sesión restaura las abiertas, no SwiftUI.
        WindowGroup(id: VentanaTrabajoScene.id, for: IdVentanaTrabajo.self) { id in
            if let trabajo = id.wrappedValue {
                RaizConEntorno(almacen: almacen, primeraEjecucion: primeraEjecucion, descargas: descargas,
                               estado: estado, preferencias: preferencias, panel: panel, favoritos: favoritos,
                               comparador: comparador, gestorFichas: gestorFichas, explorador: explorador,
                               superposiciones: superposiciones, idioma: idioma, menu: menu) {
                    VentanaTrabajo(id: trabajo).respaldoVentana()
                }
            }
        }
        // En capturas con `--ventana`, las ventanas de trabajo nacen con ese ancho (el
        // alto sigue siendo el de diseño) para que la captura lo sea de verdad.
        .defaultSize(width: ArgumentosCaptura.anchoVentanaTrabajo, height: 760)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)

        // El manual integrado vive en su propia ventana para poder consultarlo
        // mientras se trabaja. No se abre al arrancar.
        Window(ManualBrida.tituloVentana, id: ManualBrida.identificadorVentana) {
            VistaManualBrida()
                .respaldoVentana()
                .environment(idioma)
                .environment(\.locale, idioma.locale)
                .movimientoBrida()
        }
        .defaultSize(width: 980, height: 780)
        .defaultLaunchBehavior(.suppressed)
        // Una ventana de consulta no debe reaparecer sola en cada arranque.
        .restorationBehavior(.disabled)
    }
}

// Los dos observan por su cuenta: si lo hiciera la escena, cada cambio de sección volvería a evaluar la app entera, con
// una consulta al disco incluida.

/// Lleva al widget lo que cambia en la app.
private struct PublicaEnWidget: ViewModifier {
    let almacen: AlmacenApp
    let descargas: AlmacenDescargas
    let preferencias: PreferenciasApp

    func body(content: Content) -> some View {
        content.onChange(of: PublicadorWidgetBrida.clave(para: estado), initial: true) {
            PublicadorWidgetBrida.publicar(estado)
        }
    }

    private var estado: EstadoWidgetBrida {
        let ultima = ArchivosBarra.generaciones(RutasBarra()).ultima
        // El widget nunca publica datos de la instantánea como si fueran actuales.
        return PublicadorWidgetBrida.estado(
            salud: almacen.inicio.desdeInstantanea ? nil : almacen.inicio.valor,
            descarga: EstadoDescargaWidgetBrida.derivar(
                faseCola: descargas.faseCola,
                cola: descargas.cola,
                estadoEjecucion: descargas.ejecucion?.estado,
                pasoEjecucion: descargas.ejecucion?.paso),
            ultimaGeneracion: ultima?.id,
            ultimaFecha: ultima?.actualizado,
            aspecto: preferencias.aspecto, tamano: preferencias.tamanoTexto)
    }
}

/// Guarda la sección abierta para la próxima sesión.
private struct RecuerdaSeccion: ViewModifier {
    let estado: EstadoSecciones

    func body(content: Content) -> some View {
        content.onChange(of: estado.seccion) { _, nueva in RestauracionBrida.compartida.seleccionar(nueva) }
    }
}

/// Raíz de cada ventana: inyecta el entorno DENTRO del contenido de la escena.
/// SwiftUI restaura las ventanas desde su estado guardado y evalúa esta raíz; si
/// la inyección viviera fuera del contenido, la restauración volvería a
/// construir la vista sin los almacenes («No Observable object of type … found»,
/// `.ips` de Brida Pruebas).
struct RaizConEntorno<Contenido: View>: View {
    let almacen: AlmacenApp
    let primeraEjecucion: EstadoPrimeraEjecucion
    let descargas: AlmacenDescargas
    let estado: EstadoSecciones
    let preferencias: PreferenciasApp
    let panel: PanelGlobal
    let favoritos: AlmacenFavoritos
    let comparador: ComparadorModelosAlmacen
    let gestorFichas: GestorVentanasFicha
    let explorador: AlmacenExplorador
    let superposiciones: SuperposicionesBrida
    let idioma: IdiomaApp
    /// El menú de la app, que las ventanas mantienen al día. Sin él (pruebas), no hay menú que poner al día.
    let menu: EstadoVivoDelMenu?
    let contenido: Contenido
    /// Modo seguro pedido en la línea de comandos: vence a la preferencia.
    let modoSeguroArgumento: Bool

    init(almacen: AlmacenApp, primeraEjecucion: EstadoPrimeraEjecucion, descargas: AlmacenDescargas,
         estado: EstadoSecciones, preferencias: PreferenciasApp, panel: PanelGlobal,
         favoritos: AlmacenFavoritos, comparador: ComparadorModelosAlmacen,
         gestorFichas: GestorVentanasFicha, explorador: AlmacenExplorador,
         superposiciones: SuperposicionesBrida, idioma: IdiomaApp, menu: EstadoVivoDelMenu? = nil,
         @ViewBuilder contenido: () -> Contenido) {
        self.almacen = almacen
        self.primeraEjecucion = primeraEjecucion
        self.descargas = descargas
        self.estado = estado
        self.preferencias = preferencias
        self.panel = panel
        self.favoritos = favoritos
        self.comparador = comparador
        self.gestorFichas = gestorFichas
        self.explorador = explorador
        self.superposiciones = superposiciones
        self.idioma = idioma
        self.menu = menu
        self.contenido = contenido()
        modoSeguroArgumento = ModoSeguro.activoEn(argumentos: CommandLine.arguments)
        sincronizarModoSeguro()
    }

    var body: some View {
        contenido
            // Reconstruye las vistas que consultan el locale de forma indirecta.
            .id(idioma.seleccion.id)
            .sinFocoInicialEnControles()
            .onChange(of: preferencias.modoSeguro) { _, _ in sincronizarModoSeguro() }
            .modifier(VentanaQueSigueEnMarcha(almacen: almacen))
            .background {
                if let menu {
                    Color.clear.modifier(PoneAlDiaElMenu(menu: menu, estado: estado, almacen: almacen, explorador: explorador,
                                                         fichas: gestorFichas, preferencias: preferencias))
                }
            }
            .modifier(EntornoBridaCompartido(
            almacen: almacen, primeraEjecucion: primeraEjecucion, descargas: descargas,
            estado: estado, preferencias: preferencias, panel: panel, favoritos: favoritos,
            comparador: comparador, gestorFichas: gestorFichas, explorador: explorador,
            superposiciones: superposiciones))
            .environment(idioma)
            .environment(\.locale, idioma.locale)
            .movimientoBrida()
    }

    /// Fija el modo seguro en el Estudio y en la cola de descargas. El argumento
    /// de la línea de comandos siempre manda sobre la preferencia persistida.
    private func sincronizarModoSeguro() {
        let activo = ModoSeguro.activo(argumentoActivo: modoSeguroArgumento,
                                       preferencia: preferencias.modoSeguro)
        ModoSeguro.activoGlobal = activo
        AlmacenEstudio.compartido.modoSeguroActivo = activo
        descargas.modoSeguroActivo = activo
        almacen.reparacion.modoSeguroActivo = activo
    }
}

private struct EntornoBridaCompartido: ViewModifier {
    let almacen: AlmacenApp
    let primeraEjecucion: EstadoPrimeraEjecucion
    let descargas: AlmacenDescargas
    let estado: EstadoSecciones
    let preferencias: PreferenciasApp
    let panel: PanelGlobal
    let favoritos: AlmacenFavoritos
    let comparador: ComparadorModelosAlmacen
    let gestorFichas: GestorVentanasFicha
    let explorador: AlmacenExplorador
    let superposiciones: SuperposicionesBrida

    func body(content: Content) -> some View {
        content
            .environment(almacen)
            .environment(primeraEjecucion)
            .environment(descargas)
            .environment(estado)
            .environment(preferencias)
            .environment(panel)
            .environment(favoritos)
            .environment(comparador)
            .environment(gestorFichas)
            .environment(explorador)
            .environment(superposiciones)
            // Las vistas con `@AppStorage` leen el mismo almacén que `estado`:
            // el estándar en la app y uno en memoria en las pruebas.
            .defaultAppStorage(estado.defaults)
    }
}

/// Abre el manual al arrancar solo cuando una captura lo pide (`--ayuda=abierta`).
private struct AperturaManualCaptura: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @State private var abierto = false

    func body(content: Content) -> some View {
        content.onAppear {
            guard ArgumentosCaptura.ayudaAbierta(), !abierto else { return }
            abierto = true
            openWindow(id: ManualBrida.identificadorVentana)
        }
    }
}

/// Comprobación de integración explícita, exclusiva de una copia empaquetada
/// con Bundle ID privado. Nunca consulta ni registra la clave en el backend.
private enum PruebaKeychain {
    static var activa: Bool { CommandLine.arguments.contains("--firma-keychain-smoke") }
}

/// Evita la firma y el autoinicio solo en el bundle desechable de captura.
enum CapturaAisladaIdiomas {
    static let bundleCaptura = "app.brida.idiomas.captura"
    /// Variable con la que una corrida de capturas pide su idioma. Solo se
    /// respeta en el bundle desechable; una Brida instalada nunca lo lee.
    static let claveEntornoIdioma = "BRIDA_IDIOMA_CAPTURA"

    static func habilitada(entorno: [String: String], bundleID: String?) -> Bool {
        entorno["BRIDA_CAPTURA_IDIOMAS"] == "1" && bundleID == bundleCaptura
    }

    static var activa: Bool {
        habilitada(entorno: ProcessInfo.processInfo.environment,
                   bundleID: Bundle.main.bundleIdentifier)
    }

    /// Idioma pedido para las capturas. Fuera del bundle desechable, o con un
    /// valor fuera del catálogo, devuelve «es»: la app nunca se queda sin
    /// idioma por una variable de entorno.
    static func idioma(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        bundleID: String? = Bundle.main.bundleIdentifier
    ) -> String {
        guard habilitada(entorno: entorno, bundleID: bundleID) else { return "es" }
        let pedido = entorno[claveEntornoIdioma] ?? "es"
        return ["es", "en", "zh-Hans"].contains(pedido) ? pedido : "es"
    }

    /// El `IdiomaApp` de una corrida de capturas: en memoria y en el idioma
    /// pedido, para que ninguna captura escriba preferencias ni dependa del
    /// idioma del Mac. Fuera de capturas, el idioma normal de la app.
    static func idiomaApp() -> IdiomaApp {
        guard activa else { return IdiomaApp(activar: true) }
        return IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: idioma()), activar: true)
    }

    static func defaultsAislados(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        bundleID: String? = Bundle.main.bundleIdentifier
    ) -> UserDefaults? {
        habilitada(entorno: entorno, bundleID: bundleID) ? DefaultsDePrueba.nuevo() : nil
    }
}

private struct VistaPruebaKeychain: View {
    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .task { await probar() }
    }

    @MainActor
    private func probar() async {
        defer { NSApp.terminate(nil) }
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        guard bundleID.hasPrefix("\(IdentidadBrida.aplicacion).smoke.") else {
            emitir("H30_KEYCHAIN_SMOKE_FAIL motivo=bundle_id_no_privado\n")
            return
        }

        let almacen = AlmacenClaveFirmaBridaTemporal()
        let firmador = FirmaBrida(
            almacenamiento: almacen,
            motor: MotorCriptograficoFirmaBridaTemporal()
        )
        do {
            let creada = try await firmador.asegurarClave()
            guard let leida = try await firmador.claveLocal(), leida == creada else {
                throw ErrorFirmaBrida.errorSistema(TextosZona02a.t("zona02a.appentryswift.007"))
            }
            try almacen.borrar(slot: "activa")
            emitir("H30_KEYCHAIN_SMOKE_OK bundle=\(bundleID) motor=software_temporal almacen=memoria guardar=si leer=si borrar=si backend=no_consultado\n")
        } catch {
            try? almacen.borrar(slot: "activa")
            emitir("H30_KEYCHAIN_SMOKE_FAIL error=\(String(describing: error))\n")
        }
    }

    private func emitir(_ mensaje: String) {
        FileHandle.standardOutput.write(Data(mensaje.utf8))
    }
}

// MARK: - Captura fuera de pantalla

/// `--render-sin-pantalla=<png>`: renderiza la app completa (barra lateral y
/// sección) con sus datos reales dentro de una ventana colocada fuera de cualquier
/// pantalla, y guarda un PNG. No abre ventana visible, no envía teclas ni clics y
/// sale al terminar. Sirve cuando el escritorio no está disponible para capturar.
/// `--ventana`, `--apariencia`, `--seccion` y `--espera=<segundos>` aplican igual que
/// en la app normal.
@MainActor
enum RenderSinPantalla {
    static func ejecutarSiSePide() {
        guard let ruta = ArgumentosCaptura.valor("render-sin-pantalla") else { return }
        _ = NSApplication.shared
        // Este modo sale antes del arranque normal: sin esto, la imagen usaría la letra del sistema.
        FuentesBrida.registrar()
        ArgumentosCaptura.aplicarApariencia()
        let capturaNavegador = ArgumentosCaptura.flujoCaptura() == "navegador-licencia"
        var almacen: AlmacenApp?
        let raiz: AnyView
        if capturaNavegador {
            // Fixture offline del panel real: evita crear AlmacenApp, consultar el backend real o cargar una URL.
            let sesion = SesionNavegadorLicencias(capturaLocal: ())
#if !BRIDA_SIN_CAPTURAS
            // Solo en capturas: un enlace externo sembrado abre el diálogo propio sobre el panel.
            if ArgumentosCaptura.avisoLicencia() == "externo",
               let demo = URL(string: "https://ejemplo.invalid/") {
                sesion.navegar(demo)
            }
            if ArgumentosCaptura.avisoLicencia() == "listas" {
                sesion.sembrarAvisoListasCaptura()
            }
#endif
            let superposiciones = SuperposicionesBrida()
            raiz = AnyView(
                NavegadorLicenciasVista(sesion: sesion, direccion: TextosZona02a.t("zona02a.appentryswift.008"))
                    .environment(superposiciones)
                    // El presentador dibuja hojas y diálogos sobre el panel, como en la ventana real.
                    // La inyección va fuera del overlay: la capa lee el entorno de quien la envuelve.
                    .overlay { CapaSuperposiciones() }
                    .environment(superposiciones)
            )
        } else {
            let estado = EstadoSecciones()
            if let id = ArgumentosCaptura.valor("seccion"), let elegida = Seccion.todasPorId[id] {
                estado.seccion = elegida
            }
            let app = AlmacenApp()
            almacen = app
            let descargas = AlmacenDescargas(cliente: app.clienteDescargas, firmador: app.firmador)
            raiz = AnyView(RaizConEntorno(
                almacen: app, primeraEjecucion: EstadoPrimeraEjecucion(), descargas: descargas,
                estado: estado, preferencias: PreferenciasApp(), panel: PanelGlobal(),
                favoritos: AlmacenFavoritos(directorio: nil), comparador: ComparadorModelosAlmacen(),
                gestorFichas: GestorVentanasFicha(), explorador: AlmacenExplorador(),
                superposiciones: SuperposicionesBrida(), idioma: CapturaAisladaIdiomas.idiomaApp()
            ) {
                ShellView(estado: estado)
            })
        }
        let anchoTamano = ArgumentosCaptura.tamanoVentana()
        // `--alto=<pt>`: altura completa del contenido (sin desplazar), para capturar
        // secciones que quedan al final del scroll.
        let alto = ArgumentosCaptura.valor("alto").flatMap { Double($0) }.map { CGFloat(min(max($0, 600), 8000)) }
        let tamano = CGSize(width: anchoTamano.width, height: alto ?? anchoTamano.height)
        let anfitrion = NSHostingView(rootView: raiz)
        anfitrion.frame = NSRect(origin: .zero, size: tamano)
        let ventana = NSWindow(contentRect: NSRect(origin: .zero, size: tamano),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = anfitrion
        // WebKit solo pinta su contenido en una ventana visible. Las demás
        // capturas siguen fuera de pantalla; esta vista local necesita una ventana propia.
        if capturaNavegador {
            ventana.setFrameOrigin(NSPoint(x: 0, y: 0))
            ventana.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            ventana.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            ventana.orderBack(nil)
        }
        let espera = Double(ArgumentosCaptura.valor("espera") ?? "") ?? 6
        RunLoop.main.run(until: Date().addingTimeInterval(espera))
        // `--volcar-inventario=<ruta>`: escribe las lecturas del Inventario en esa ruta,
        // que debe ser absoluta y estar dentro del temporal del sistema. Si el volcado
        // falla, la app sale con código 5. No toca el almacén de Brida.
        var fallaVolcado = false
        if let pedido = ArgumentosCaptura.valor("volcar-inventario") {
            if let destino = VolcadoInventario.destinoValido(pedido),
               let fuentes = almacen?.ultimasFuentesInventario {
                do { try VolcadoInventario.escribir(VolcadoInventario(fuentes), en: destino) } catch { fallaVolcado = true }
            } else {
                fallaVolcado = true
            }
        }
        anfitrion.layoutSubtreeIfNeeded()
        guard let representacion = anfitrion.bitmapImageRepForCachingDisplay(in: anfitrion.bounds) else { exit(3) }
        anfitrion.cacheDisplay(in: anfitrion.bounds, to: representacion)
        // `--recorte-y=<pt>` y `--recorte-alto=<pt>`: recorte vertical de la captura (servicios).
        var salida = representacion
        if let y = ArgumentosCaptura.valor("recorte-y").flatMap(Double.init),
           let alto = ArgumentosCaptura.valor("recorte-alto").flatMap(Double.init),
           let cg = representacion.cgImage, anfitrion.bounds.width > 0 {
            let escala = CGFloat(cg.width) / anfitrion.bounds.width
            let inicio = min(CGFloat(y) * escala, CGFloat(cg.height))
            let rect = CGRect(x: 0, y: inicio, width: CGFloat(cg.width),
                              height: min(CGFloat(alto) * escala, CGFloat(cg.height) - inicio))
            if let recorte = cg.cropping(to: rect) { salida = NSBitmapImageRep(cgImage: recorte) }
        }
        let escrito = salida.representation(using: .png, properties: [:])
            .map { (try? $0.write(to: URL(fileURLWithPath: ruta))) != nil } ?? false
        // Se borra solo el temporal propio de este PID: nunca el almacén de --almacen ni el
        // temporal compartido de un bundle de pruebas. Un fallo de borrado queda visible.
        RenderSinPantallaSalida.limpiarTemporal(
            AlmacenBrida.rutaTemporalDeRender(
                proceso: ProcessInfo.processInfo.processIdentifier,
                entorno: ProcessInfo.processInfo.environment))
        exit(RenderSinPantallaSalida.codigo(pngEscrito: escrito, volcadoFallido: fallaVolcado))
    }
}
