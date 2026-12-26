//
//  DelegadoBarra.swift — ciclo de vida del ayudante de la barra
//
//  Un `NSStatusItem` con la marca y un `NSPanel` con SwiftUI. El panel se abre
//  con el clic, se cierra al pulsar fuera o con Esc y admite ⌘R y ⌘O. No vive
//  dentro de Brida: así el consumo en reposo no arrastra la app completa.
//

import AppKit
import BarraBrida
import GestorModelosCore
import os
import SwiftUI

struct ArgumentosBarra {
    var captura = false
    var simulacion: String?
    var subpanel: SubpanelBarra = .principal
    var marco: URL?
    var apariencia: NSAppearance.Name?
    var avisosFixture: URL?
    var desplegar: Set<String> = []
    /// Solo captura: pliega las secciones indicadas (clave separada por comas).
    var plegar: Set<String> = []
    /// Solo captura: deja un mensaje del panel a la vista. Es la única forma de
    /// fotografiar la fila que se cierra, que en la app normal aparece y se va
    /// sola a los 9 s según lo que responda el backend.
    var mensaje: String?
    /// Solo captura: abre el menú de ajustes indicado (`contexto`, `motor` o
    /// `razonamiento`) para fotografiarlo desplegado. Se pulsa el mismo
    /// disparador que pulsaría una persona; no se dibuja nada aparte.
    var menuCaptura: String?
    /// Solo captura, apagado por defecto: fuerza el aviso con un motor de prueba para
    /// fotografiarlo sin esperar la consulta a `motores-descubrir` (`--depuracion-s120`).
    var depuracionS120 = false

    static func leer(_ argumentos: [String]) -> ArgumentosBarra {
        var resultado = ArgumentosBarra()
        for argumento in argumentos {
            if argumento.hasPrefix("--captura=") {
                resultado.captura = true
                let valor = String(argumento.dropFirst("--captura=".count))
                if valor == "claro" { resultado.apariencia = .aqua }
                if valor == "oscuro" { resultado.apariencia = .darkAqua }
            } else if argumento == "--captura" {
                resultado.captura = true
            } else if argumento.hasPrefix("--apariencia=") {
                let valor = String(argumento.dropFirst("--apariencia=".count))
                resultado.apariencia = valor == "oscuro" ? .darkAqua : .aqua
            } else if argumento.hasPrefix("--simular=") {
                resultado.simulacion = String(argumento.dropFirst("--simular=".count))
            } else if argumento.hasPrefix("--subpanel=") {
                resultado.subpanel = SubpanelBarra(rawValue: String(argumento.dropFirst("--subpanel=".count)))
                    ?? .principal
            } else if argumento.hasPrefix("--marco=") {
                resultado.marco = URL(fileURLWithPath: String(argumento.dropFirst("--marco=".count)))
            } else if argumento.hasPrefix("--avisos-fixture=") {
                resultado.avisosFixture = URL(fileURLWithPath: String(argumento.dropFirst("--avisos-fixture=".count)))
            } else if argumento.hasPrefix("--desplegar=") {
                let claves = String(argumento.dropFirst("--desplegar=".count)).split(separator: ",")
                resultado.desplegar = Set(claves.map { $0.trimmingCharacters(in: .whitespaces) })
            } else if argumento.hasPrefix("--plegar=") {
                let claves = String(argumento.dropFirst("--plegar=".count)).split(separator: ",")
                resultado.plegar = Set(claves.map { $0.trimmingCharacters(in: .whitespaces) })
            } else if argumento.hasPrefix("--mensaje=") {
                resultado.mensaje = String(argumento.dropFirst("--mensaje=".count))
            } else if argumento == "--depuracion-s120" {
                resultado.depuracionS120 = true
            } else if argumento.hasPrefix("--menu=") {
                resultado.menuCaptura = String(argumento.dropFirst("--menu=".count))
            }
        }
        return resultado
    }
}

final class PanelNSPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DelegadoBarra: NSObject, NSApplicationDelegate {
    nonisolated private static let registro = Logger(subsystem: IdentidadBrida.ayudante, category: "tareas")
    private let argumentos = ArgumentosBarra.leer(CommandLine.arguments)
    private let idioma = IdiomaApp()
    private var vm: BarraVM!
    private var utilidades: AlmacenUtilidades?
    /// La app que estaba delante al abrir el panel: a ella vuelve el foco, y en ella se pega.
    private var appAnterior: NSRunningApplication?
    private var item: NSStatusItem!
    private var panel: PanelNSPanel?
    private var hosting: NSHostingController<AnyView>?
    private var monitorGlobal: Any?
    private var monitorTeclas: Any?
    private var observadorDesactivacion: NSObjectProtocol?
    private var observadorPrincipal: NSObjectProtocol?
    private var repasoTareas: Timer?
    private var observadorTema: NSObjectProtocol?
    private var observadorActivacion: NSObjectProtocol?
    private var observadorPeticiones: NSObjectProtocol?
    private var abiertoParaCaptura = false
    private var fondoCaptura: NSWindow?

    /// `true` si esta copia es la instalación canónica de la barra: la única que se registra
    /// como elemento de inicio y la única que no sale sola.
    private var esCanonico: Bool {
        PoliticaAyudanteBarra.esAyudanteCanonico(
            identificadorAyudante: Bundle.main.bundleIdentifier,
            rutaAyudante: Bundle.main.bundleURL
        )
    }

    /// Conecta los harnesses recién instalados. Con un hogar de pruebas trabaja dentro de él; fuera, solo la
    /// barra instalada puede escribir en la carpeta personal, y nunca mientras se hace una captura.
    private func conectorHarnesses() -> ConectorHarnesses? {
        let entorno = ProcessInfo.processInfo.environment
        guard RutasBarra.homeDePrueba(entorno: entorno) != nil || (esCanonico && !argumentos.captura) else { return nil }
        let rutas = RutasBarra(entorno: entorno)
        return ConectorHarnesses(almacen: AlmacenPerfilesHarness(hogar: rutas.home),
                                 localizador: LocalizadorHarness(hogar: rutas.home, entorno: entorno),
                                 catalogoModelos: rutas.catalogo, control: rutas.control,
                                 carpetaEstado: rutas.estadoDir)
    }

    /// `true` si la app que contiene este ayudante está abierta. Compara la ruta además del id:
    /// una copia con el id de la Brida del usuario no debe ver a esa Brida como su principal.
    private func principalEnMarcha() -> Bool {
        guard let principal = PoliticaAyudanteBarra.appContenedora(deAyudante: Bundle.main.bundleURL)?
            .resolvingSymlinksInPath().standardizedFileURL else { return false }
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == principal
        }
    }

    /// Termina si no es la instalación canónica y su app principal ya no corre. Devuelve `true` si sale.
    private func salirSiPrincipalCerrada() -> Bool {
        guard PoliticaAyudanteBarra.debeSalir(
            canonico: esCanonico,
            principalEnMarcha: principalEnMarcha(),
            bandera: PoliticaAyudanteBarra.banderaProbarBarra(
                argumentos: CommandLine.arguments,
                entorno: ProcessInfo.processInfo.environment
            )
        ) else { return false }
        NSApp.terminate(nil)
        return true
    }

    /// Deja una sola barra en marcha. Devuelve `false` si manda otra y esta sale.
    private func relevarALaAnterior() -> Bool {
        guard let identificador = Bundle.main.bundleIdentifier else { return true }
        let vivas = NSRunningApplication.runningApplications(withBundleIdentifier: identificador)
        func instancia(_ pid: pid_t, _ ruta: URL?) -> InstanciaAyudante {
            InstanciaAyudante(pid: pid, inicio: DatosProceso.inicio(pid), ruta: ruta)
        }
        switch relevo(propia: instancia(getpid(), Bundle.main.bundleURL),
                      instancias: vivas.map { instancia($0.processIdentifier, $0.bundleURL) }) {
        case .salir:
            NSApp.terminate(nil)
            return false
        case let .seguir(cerrando):
            let anteriores = vivas.filter { cerrando.contains($0.processIdentifier) }
            anteriores.forEach { $0.terminate() }
            if !anteriores.isEmpty {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3))
                    // La que no atiende la petición de cerrarse dejaría dos iconos.
                    anteriores.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
                }
            }
            return true
        }
    }

    func applicationDidFinishLaunching(_ notificacion: Notification) {
        if salirSiPrincipalCerrada() { return }
        if !esCanonico {
            observadorPrincipal = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    _ = self?.salirSiPrincipalCerrada()
                }
            }
        }
        if let apariencia = argumentos.apariencia {
            NSApp.appearance = NSAppearance(named: apariencia)
        }
        FuentesBarra.registrar()
        NSApp.mainMenu = Self.menuDeEdicion()
        if !argumentos.captura { AspectoBarra.compartido.seguirALaApp() }
        if !argumentos.captura, !relevarALaAnterior() { return }
        let sistema = SistemaRealBarra { [weak self] in self?.cerrarPanel() }
        if argumentos.depuracionS120 {
            let novedades = FuenteNovedadesBarra(ejecutor: EjecutorBarra(binario: RutasBarra().control),
                                                 depuracion: true)
            vm = BarraVM(lector: LectorBarra(novedades: novedades), sistema: sistema)
        } else {
            vm = BarraVM(sistema: sistema, conector: conectorHarnesses(),
                         historial: HistorialMemoriaArchivo(url: RutasBarra().historialMemoria))
        }
        utilidades = crearUtilidades()
        vm.alCambiarEstado = { [weak self] in
            self?.actualizarIcono()
            self?.utilidades?.pasada()
            self?.ajustarPanel()
        }
        vm.alCambiarPanel = { [weak self] in
            self?.ajustarPanel()
        }
        crearItem()
        if argumentos.captura { crearFondoCaptura() }
        vm.arrancar()
        utilidades?.arrancar()
        atenderPeticiones()
        if esCanonico, !argumentos.captura { mantenerTareas() }
        observadorDesactivacion = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                self?.cerrarSiFuera()
            }
        }
        observadorTema = NotificationCenter.default.addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.actualizarIcono() }
        }
        observadorActivacion = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.actualizarIcono()
                self?.utilidades?.revisarPermisos()
            }
        }
        if argumentos.captura {
            abiertoParaCaptura = true
            Task { @MainActor in
                for _ in 0..<60 {
                    if vm.instantanea != nil { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                abrirPanel(resetearSubpanel: false)
                // El fixture de avisos se injerta antes de la simulación: así «vacío» sigue
                // vacío (la simulación limpia los avisos) y «máximo» conserva avisos, techo,
                // presión, servidores y generaciones (la simulación los pasa). Al revés, el
                // fixture borraba el estado simulado (aislamiento de la prueba).
                if let fixture = argumentos.avisosFixture, let instantanea = vm.instantanea {
                    // Los avisos de un volumen que no está montado no se injertan: la
                    // captura demuestra que la barra no muestra volúmenes muertos.
                    let montados = ArchivosBarra.volumenesMontados(inventario: instantanea.almacenamientos,
                                                                   nombreDisco: instantanea.discoNombre,
                                                                   discoConectado: instantanea.discoConectado)
                    vm.inyectarEstadoParaCaptura(.viva(instantanea.reemplazarAvisos(
                        ArchivosBarra.descartarVolumenMuerto(ArchivosBarra.avisos(fixture), montados: montados),
                        historial: ArchivosBarra.descartarVolumenMuerto(ArchivosBarra.historialAvisos(fixture),
                                                                       montados: montados)
                    )))
                }
                aplicarSimulacion()
                for clave in argumentos.desplegar {
                    vm.establecerSeccion(clave, abierta: true)
                }
                for clave in argumentos.plegar {
                    vm.establecerSeccion(clave, abierta: false)
                }
                vm.subpanel = argumentos.subpanel
                if let mensaje = argumentos.mensaje {
                    vm.mostrar(mensaje, tono: .informacion)
                }
                ajustarPanel()
                try? await Task.sleep(for: .milliseconds(500))
                escribirMarco()
                if let titulo = argumentos.menuCaptura {
                    try? await Task.sleep(for: .milliseconds(800))
                    abrirMenuCaptura(titulo)
                }
            }
        }
    }

    /// No se ve, porque la barra no tiene menús. Sin él, ⌘X, ⌘C, ⌘V, ⌘A y ⌘Z no llegan a los campos de texto del panel.
    private static func menuDeEdicion() -> NSMenu {
        let edicion = NSMenu()
        for (accion, tecla) in [("undo:", "z"), ("redo:", "Z"), ("cut:", "x"), ("copy:", "c"), ("paste:", "v"), ("selectAll:", "a")] {
            edicion.addItem(withTitle: "", action: Selector(accion), keyEquivalent: tecla)
        }
        let entrada = NSMenuItem()
        entrada.submenu = edicion
        let menu = NSMenu()
        menu.addItem(entrada)
        return menu
    }

    /// Con un hogar de pruebas trabajan dentro de él; fuera, solo la barra instalada lleva utilidades: una copia guardaría
    /// dos veces lo copiado y competiría por los atajos.
    private func crearUtilidades() -> AlmacenUtilidades? {
        let entorno = ProcessInfo.processInfo.environment
        guard RutasBarra.homeDePrueba(entorno: entorno) != nil || (esCanonico && !argumentos.captura) else { return nil }
        let almacen = AlmacenUtilidades(
            rutas: RutasBarra(entorno: entorno), atajos: RegistradorAtajosCarbon(),
            acciones: AccionesUtilidades(cerrar: { [weak self] in self?.cerrarYVolver(pegando: $0) },
                                         cambioDeAlto: { [weak self] in self?.ajustarPanel() },
                                         appDelante: { [weak self] in self?.appDeTrabajo() }))
        almacen.alCambiarPanel = { [weak self] in self?.ajustarPanel() }
        almacen.alPedirPanel = { [weak self] in
            guard let self else { return }
            if panel?.isVisible == true { vm.subpanel = .utilidades } else { abrirPanel() }
        }
        return almacen
    }

    /// Brida enseña una utilidad desde su buscador o desde Ajustes.
    private func atenderPeticiones() {
        guard utilidades != nil, !argumentos.captura, let barra = Bundle.main.bundleIdentifier else { return }
        observadorPeticiones = PeticionUtilidad.recibir(enLaBarra: barra) { [weak self] in self?.utilidades?.mostrar(desdeBrida: $0) }
        if let pedida = PeticionUtilidad.leer(CommandLine.arguments) { utilidades?.mostrar(desdeBrida: pedida) }
    }

    private func appDeTrabajo() -> pid_t? {
        if panel?.isVisible == true { return appAnterior?.processIdentifier }
        let delante = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return delante == getpid() ? appAnterior?.processIdentifier : delante
    }

    /// Cierra el panel y devuelve el foco a la app de antes. Al pegar se espera a que lo tenga de verdad.
    private func cerrarYVolver(pegando: Bool) {
        let anterior = appAnterior
        cerrarPanel()
        guard let anterior, !anterior.isTerminated else { return }
        anterior.activate()
        guard pegando else { return }
        Task { @MainActor in
            for _ in 0..<40 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == anterior.processIdentifier {
                    return TecladoBarra.pegar()
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    /// Las tareas en segundo plano se aseguran al abrirse la barra y cada vez que Brida se cierra, porque macOS
    /// descarga entonces lo que Brida registró. La segunda pasada recoge lo que tardó en soltar. Además se reponen
    /// cada poco las que falten: si es la que vigila a las demás, nadie más puede hacerlo.
    private func mantenerTareas() {
        let ejecutor = EjecutorBarra()
        let actualizacion = PoliticaAyudanteBarra.appContenedora(deAyudante: Bundle.main.bundleURL)
            .map { ActualizacionDesdeBarra(app: $0) }
        let mantener = { @Sendable (ocasion: OcasionTareas) in
            Task(priority: .utility) {
                for espera in ocasion.esperas {
                    do {
                        try await Task.sleep(for: espera)
                        _ = try await ejecutor.mantenerTareas(ocasion)
                    } catch {
                        Self.registro.error("tareas en segundo plano: \(String(describing: error), privacy: .public)")
                    }
                }
            }
        }
        _ = mantener(.alAbrirse)
        repasoTareas = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            _ = mantener(.cadaPoco)
            Task { @MainActor in self?.actualizarBrida(actualizacion) }
        }
        repasoTareas?.tolerance = 60
        observadorPrincipal = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { nota in
            let cerrada = nota.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard PoliticaAyudanteBarra.esAppCanonica(identificadorApp: cerrada?.bundleIdentifier) else { return }
            if let pid = cerrada?.processIdentifier { actualizacion?.volverSiNoSeAbrio(pid) }
            _ = mantener(.alCerrarseBrida)
        }
    }

    /// Con Brida cerrada, la pone al día si toca. La barra instalada viaja con ella: si ha cambiado, se releva.
    private func actualizarBrida(_ actualizacion: ActualizacionDesdeBarra?) {
        guard let actualizacion, !principalEnMarcha(), panel?.isVisible != true else { return }
        Task(priority: .utility) {
            guard await actualizacion.ponerAlDia() else { return }
            let configuracion = NSWorkspace.OpenConfiguration()
            configuracion.activates = false
            configuracion.addsToRecentItems = false
            configuracion.createsNewApplicationInstance = true
            do {
                _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuracion)
            } catch {
                Self.registro.error("relevo de la barra: \(String(describing: error), privacy: .public)")
            }
        }
    }

    func applicationWillTerminate(_ notificacion: Notification) {
        fondoCaptura?.orderOut(nil)
        fondoCaptura = nil
        utilidades?.cerrar()
        vm?.apagar()
        if let observadorDesactivacion {
            NotificationCenter.default.removeObserver(observadorDesactivacion)
        }
        if let observadorTema {
            NotificationCenter.default.removeObserver(observadorTema)
        }
        if let observadorActivacion {
            NotificationCenter.default.removeObserver(observadorActivacion)
        }
        if let observadorPeticiones {
            DistributedNotificationCenter.default().removeObserver(observadorPeticiones)
        }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Fondo neutro solo para las capturas: cubre el escritorio con el gris de
    /// `DESIGN.md` para que la evidencia no muestre ventanas ajenas. No forma
    /// parte de la app normal y no intercepta el ratón.
    private func crearFondoCaptura() {
        guard let pantalla = NSScreen.main else { return }
        let esOscuro = NSApp.appearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let hex: UInt32 = esOscuro ? 0x242424 : 0xEDEDED
        let color = NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                            green: CGFloat((hex >> 8) & 0xFF) / 255,
                            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        let ventana = NSWindow(contentRect: pantalla.visibleFrame, styleMask: [.borderless],
                               backing: .buffered, defer: false)
        ventana.level = .floating
        ventana.backgroundColor = color
        ventana.isOpaque = true
        ventana.hasShadow = false
        ventana.ignoresMouseEvents = true
        ventana.isReleasedWhenClosed = false
        ventana.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        ventana.orderFrontRegardless()
        fondoCaptura = ventana
    }

    private func crearItem() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let boton = item.button else { return }
        boton.target = self
        boton.action = #selector(alternarPanel)
        boton.sendAction(on: [.leftMouseUp, .rightMouseUp])
        boton.imagePosition = .imageOnly
        boton.imageScaling = .scaleProportionallyDown
        actualizarIcono()
    }

    @objc private func alternarPanel() {
        if panel?.isVisible == true {
            cerrarPanel()
        } else {
            abrirPanel()
        }
    }


    private func actualizarIcono() {
        guard let boton = item?.button else { return }
        let descarga = vm?.instantanea?.descargaActiva != nil
        let indicador = vm?.indicador ?? IndicadorMemoriaBarra.resolver(instantanea: nil)
        let tono = vm?.estadoGlobal.tono ?? .desconocido
        let esOscuro = boton.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        boton.image = ImagenBarra.iconoEstado(indicador: indicador, descarga: descarga,
                                              tono: tono, esOscuro: esOscuro)
        let etiqueta = TextosZona02e.t(
            descarga ? "barra.accesible.estado-descarga" : "barra.accesible.estado",
            indicador.descripcionAccesible, tono.textoAccesible)

        boton.setAccessibilityLabel(etiqueta)
        boton.toolTip = etiqueta
    }

    private let medidor = AltoPanelBarra()

    private func crearPanel() {
        guard panel == nil else { return }
        let panel = PanelNSPanel(
            contentRect: NSRect(x: 0, y: 0, width: DisenoBarra.anchoPanel, height: DisenoBarra.altoMaximo),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.title = CatalogoAyudanteBarra.titulo(locale: idioma.locale)
        let vista = AnyView(
            PanelBarra(vm: vm, utilidades: utilidades)
                .environment(idioma)
                .environment(\.locale, idioma.locale)
                .movimientoBrida()
        )
        let hosting = NSHostingController(rootView: vista)
        hosting.view.frame = NSRect(x: 0, y: 0, width: DisenoBarra.anchoPanel,
                                    height: DisenoBarra.altoMaximo)
        panel.contentViewController = hosting
        self.hosting = hosting
        self.panel = panel
    }

    private func abrirPanel(resetearSubpanel: Bool = true) {
        idioma.recargar()
        MovimientoActivo.compartido.recargar(de: PreferenciasIdiomaUsuario.principales())
        crearPanel()
        guard let panel else { return }
        aplicarIdiomaAlPanel(panel)
        if resetearSubpanel {
            vm.subpanel = utilidades?.enUtilidades == true ? .utilidades : .principal
        }
        vm.confirmacion = nil
        let delante = NSWorkspace.shared.frontmostApplication
        appAnterior = delante?.processIdentifier == getpid() ? nil : delante
        vm.alAbrirPanel()
        utilidades?.panel(abierto: true)
        panel.alphaValue = 0   // hasta saber cuánto mide: así aparece ya con su alto
        ajustarPanel(alAbrir: true)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if argumentos.captura { panel.makeFirstResponder(nil) }
        instalarMonitores()
    }

    private func aplicarIdiomaAlPanel(_ panel: PanelNSPanel) {
        panel.title = CatalogoAyudanteBarra.titulo(locale: idioma.locale)
        hosting?.rootView = AnyView(
            PanelBarra(vm: vm, utilidades: utilidades)
                .environment(idioma)
                .environment(\.locale, idioma.locale)
                .movimientoBrida()
        )
    }

    private func cerrarPanel() {
        guard let panel else { return }
        panel.orderOut(nil)
        quitarMonitores()
        vm.alCerrarPanel()
        utilidades?.panel(abierto: false)
        vm.confirmacion = nil
        vm.cerrarMensaje()
    }

    /// Cerrado no se mide: nadie lo ve, y al abrirse se ajusta entero.
    private func ajustarPanel(alAbrir: Bool = false) {
        guard let panel, let hosting, alAbrir || panel.isVisible else { return }
        let pantalla = item?.button?.window?.screen ?? NSScreen.main
        let visible = pantalla?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        medidor.ajustar(hosting.view, visible: visible.height) { [weak self] alto in
            guard let self else { return }
            let ancho = DisenoBarra.anchoPanel
            let x = min(max((marcoDelItem()?.maxX ?? visible.maxX) - ancho, visible.minX + 8),
                        visible.maxX - ancho - 8)
            let y = visible.maxY - alto - 4
            panel.setFrame(NSRect(x: x, y: y, width: ancho, height: alto), display: true)
            panel.alphaValue = 1
            if panel.isVisible, argumentos.marco != nil {
                escribirMarco()
            }
        }
    }

    private func marcoDelItem() -> NSRect? {
        guard let boton = item?.button, let ventana = boton.window else { return nil }
        return ventana.convertToScreen(boton.convert(boton.bounds, to: nil))
    }

    private func escribirMarco() {
        guard let marco = argumentos.marco, let panel else { return }
        let pantalla = panel.screen ?? NSScreen.main
        let marcoItem = marcoDelItem()
        let objeto: [String: Any] = [
            "x": panel.frame.origin.x,
            "y": panel.frame.origin.y,
            "width": panel.frame.width,
            "height": panel.frame.height,
            "window_number": panel.windowNumber,
            "scale": pantalla?.backingScaleFactor ?? 2,
            "screen_height": pantalla?.frame.height ?? 1080,
            "screen_width": pantalla?.frame.width ?? 1920,
            "item_x": marcoItem?.origin.x ?? 0,
            "item_y": marcoItem?.origin.y ?? 0,
            "item_width": marcoItem?.width ?? 0,
            "item_height": marcoItem?.height ?? 0,
            "capturado": ISO8601DateFormatter().string(from: Date()),
        ]
        guard let datos = try? JSONSerialization.data(withJSONObject: objeto, options: [.prettyPrinted]) else {
            return
        }
        try? datos.write(to: marco, options: .atomic)
    }

    /// Solo captura: abre el desplegable del ajuste indicado pulsándolo como lo
    /// haría una persona. SwiftUI no publica estos controles en el árbol de
    /// accesibilidad; se localizan por el texto de su título (CONTEXTO, MOTOR o
    /// RAZONAMIENTO) dentro de sus subvistas. El disparador del menú de acciones
    /// del modelo es un icono sin texto y `.help` no llega al tooltip del botón,
    /// así que cuando el rótulo pide ACCIONES se reconoce como el desplegable
    /// más pequeño (el icono de 24×24).
    private func abrirMenuCaptura(_ titulo: String) {
        guard let panel, let vista = panel.contentView else { return }
        let rotulo = titulo.uppercased()
        let candidatos = Self.desplegables(en: vista)
        let desplegable = candidatos.first(where: { Self.contieneTexto($0, rotulo) })
            ?? candidatos.first(where: { ($0.toolTip ?? "").uppercased().contains(rotulo) })
            ?? (rotulo.hasPrefix("ACCIONES")
                ? candidatos.min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
                : nil)
        guard let desplegable else {
            let medida = candidatos.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: ", ")
            FileHandle.standardError.write(Data("captura: sin desplegable para \(titulo) (\(candidatos.count): \(medida))\n".utf8))
            return
        }
        desplegable.performClick(nil)
    }

    private static func desplegables(en vista: NSView) -> [NSPopUpButton] {
        var encontrados: [NSPopUpButton] = (vista as? NSPopUpButton).map { [$0] } ?? []
        for hijo in vista.subviews { encontrados += desplegables(en: hijo) }
        return encontrados
    }

    private static func contieneTexto(_ vista: NSView, _ texto: String) -> Bool {
        if let campo = vista as? NSTextField, campo.stringValue == texto { return true }
        return vista.subviews.contains { contieneTexto($0, texto) }
    }

    private func aplicarSimulacion() {
        guard let simulacion = argumentos.simulacion else { return }
        guard let instantanea = vm.instantanea else {
            if simulacion == "error" {
                vm.inyectarEstadoParaCaptura(.error(TextosZona02e.t("asistente.error.no-lectura-modelos")))
            }
            return
        }
        switch simulacion {
        case "vacio":
            vm.inyectarEstadoParaCaptura(.viva(instantanea.paraCapturaVacia()))
        case "menus":
            vm.inyectarEstadoParaCaptura(.viva(instantanea.paraCapturaMenus()))
        case "obsoleto":
            vm.inyectarEstadoParaCaptura(.obsoleta(instantanea.paraCapturaObsoleta(),
                                                   motivo: TextosZona02e.t("asistente.error.no-lectura-modelos")))
        case "pausado":
            vm.inyectarEstadoParaCaptura(.viva(instantanea.paraCapturaPausada()))
        case "descargando":
            vm.inyectarEstadoParaCaptura(.viva(instantanea.paraCapturaDescargando()))
        case "maximo":
            vm.inyectarEstadoParaCaptura(.viva(instantanea.paraCapturaCargaMaxima()))
        case "error":
            vm.inyectarEstadoParaCaptura(.error(TextosZona02e.t("asistente.error.no-lectura-modelos")))
        default:
            break
        }
    }

    private func instalarMonitores() {
        quitarMonitores()
        monitorGlobal = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            Task { @MainActor in self?.cerrarSiFuera() }
        }
        monitorTeclas = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] evento in
            guard let self else { return evento }
            // A mitad de un carácter chino, las flechas, Retorno y Escape son del teclado.
            if (self.panel?.firstResponder as? NSTextView)?.hasMarkedText() == true { return evento }
            if evento.keyCode == 53 {
                if self.utilidades?.escape() != true { self.cerrarYVolver(pegando: false) }
                return nil
            }
            if let utilidades = self.utilidades {
                if utilidades.eligiendoAtajo {
                    utilidades.atajoPulsado(AtajoGlobal(evento))
                    return nil
                }
                if utilidades.tecla(TeclaUtilidad(evento)) { return nil }
            }
            if evento.modifierFlags.contains(.command) {
                switch evento.charactersIgnoringModifiers?.lowercased() {
                case "r": self.vm.refrescarAhora(); return nil
                case "o": self.vm.abrirBrida(); return nil
                default: break
                }
            }
            return evento
        }
    }

    private func cerrarSiFuera() {
        guard let panel, panel.isVisible else { return }
        let raton = NSEvent.mouseLocation
        let pantalla = NSScreen.screens.first { $0.frame.contains(raton) }
        if let pantalla, raton.y >= pantalla.visibleFrame.maxY { return }
        if let marco = marcoDelItem(), marco.contains(raton) { return }
        if !panel.frame.contains(raton) {
            cerrarPanel()
        }
    }

    private func quitarMonitores() {
        if let monitorGlobal { NSEvent.removeMonitor(monitorGlobal) }
        if let monitorTeclas { NSEvent.removeMonitor(monitorTeclas) }
        monitorGlobal = nil
        monitorTeclas = nil
    }
}

private enum CatalogoAyudanteBarra {
    static func titulo(locale: Locale) -> String {
        TextosDeCatalogo.texto("barra-ayudante.titulo", valor: "Brida", tabla: "Localizable", en: .module, locale: locale)
    }
}
