//
//  TerminalInterno.swift — una ventana con el terminal, para probar el motor dentro de la app firmada
//
//  Brida --terminal-interno[=SESIÓN] [--guion-terminal=ARCHIVO] -- PROGRAMA [ARGUMENTOS…]
//
//  No crea la app ni toca nada de la persona: solo la ventana y la sesión. Si el programa es `omp`, dibuja su interfaz nativa.
//

#if BRIDA_TERMINAL_INTERNO
import AppKit
import GestorModelosCore
import MotorTerminal
import SwiftUI

@MainActor
final class TerminalInterno: NSObject, NSApplicationDelegate, NSWindowDelegate, TerminalDelegado {
    private let nombre: String
    private let orden: [String]
    private let archivoGuion: URL?
    private(set) var ventana: NSWindow?
    private(set) var terminal: VistaTerminal?
    private(set) var lista = false
    private var guion: GuionTerminal?
    private var buscador: NSView?

    /// Punto de entrada del modo. Sin el argumento no hace nada.
    static func ejecutarSiSePide(_ argumentos: [String] = CommandLine.arguments) {
        guard let pedido = argumentos.first(where: { $0 == "--terminal-interno" || $0.hasPrefix("--terminal-interno=") }) else { return }
        let modo = TerminalInterno(pedido, argumentos)
        FuentesBrida.registrar()
        let app = NSApplication.shared
        app.delegate = modo
        app.mainMenu = menu()
        // Con guion no pasa al frente: mide sin quitarle el teclado a nadie.
        app.setActivationPolicy(modo.archivoGuion == nil ? .regular : .accessory)
        withExtendedLifetime(modo) { app.run() }
        exit(0)
    }

    private init(_ pedido: String, _ argumentos: [String]) {
        nombre = pedido.split(separator: "=", maxSplits: 1).dropFirst().first.map(String.init) ?? "interno"
        orden = argumentos.firstIndex(of: "--").map { Array(argumentos[($0 + 1)...]) } ?? []
        archivoGuion = argumentos.first { $0.hasPrefix("--guion-terminal=") }
            .map { URL(filePath: String($0.dropFirst("--guion-terminal=".count))) }
    }

    func applicationDidFinishLaunching(_: Notification) { Task { await abrir() } }
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
    func windowWillClose(_: Notification) { terminal?.cerrar() }

    private func abrir() async {
        let marco = NSRect(x: 0, y: 0, width: 1100, height: 720)
        let ventana = NSWindow(contentRect: marco, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                               backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.title = TextosZona02c.t("motor-terminal.titulo")
        ventana.delegate = self
        self.ventana = ventana
        do {
            ventana.contentView = try await contenido(marco)
        } catch {
            ventana.contentView = NSHostingView(rootView: TerminalNoDisponibleVista(motivo: TextosTerminal.fallo(error), abrirFuera: abrirFuera))
        }
        ventana.setContentSize(marco.size)
        ventana.center()
        if let archivoGuion {
            ventana.orderFrontRegardless()
            ventana.makeFirstResponder(terminal)
            do {
                let guion = try GuionTerminal(archivoGuion, self)
                self.guion = guion
                Task { await guion.ejecutar() }
            } catch {
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                exit(1)
            }
            return
        }
        ventana.makeKeyAndOrderFront(nil)
        ventana.makeFirstResponder(terminal)
        NSApp.activate()
    }

    private func contenido(_ marco: NSRect) async throws -> NSView {
        guard let piezas = PiezasTerminal.deEstaApp else {
            return NSHostingView(rootView: TerminalNoDisponibleVista(motivo: nil, abrirFuera: abrirFuera))
        }
        let sesion = SesionTerminal(nombre: nombre, en: SesionesTerminal.carpeta)
        let orden = orden.isEmpty ? ["/bin/zsh", "-l"] : orden, ejecutable = URL(filePath: orden[0])
        let programa = SesionTerminal.Programa(
            orden: orden, carpeta: URL.homeDirectory,
            entorno: EntornoTerminal.construir(ruta: EntornoTerminal.rutaDeRespaldo, ejecutable: ejecutable),
            nativo: ejecutable.lastPathComponent == "omp")
        try await sesion.arrancar(programa, historial: 100_000, aspecto: .brida(NSApp.effectiveAppearance), con: piezas.ayudante)
        let vista = try VistaTerminal(
            sesion: sesion, piezas: piezas, historial: 100_000, idioma: IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva),
            textos: .deBrida, aspecto: AspectoMotor.brida, marco: marco, escala: NSScreen.main?.backingScaleFactor ?? 2, letra: Estilo.escalaLetra)
        vista.delegado = self
        vista.pideBuscar = { [weak self] in self?.abrirBuscar() }
        terminal = vista
        let caja = NSView(frame: marco)
        vista.autoresizingMask = [.width, .height]
        caja.addSubview(vista)
        return caja
    }

    private func abrirBuscar() {
        guard buscador == nil, let terminal else { return }
        let barra = NSHostingView(rootView: BarraBuscarTerminal(buscar: { terminal.buscar($0, paso: $1) }, cerrar: { [weak self] in
            self?.buscador?.removeFromSuperview()
            self?.buscador = nil
            terminal.window?.makeFirstResponder(terminal)
        }))
        barra.frame.size = barra.fittingSize
        barra.frame.origin = NSPoint(x: terminal.frame.maxX - barra.frame.width - 16, y: terminal.frame.maxY - barra.frame.height - 16)
        barra.autoresizingMask = [.minXMargin, .minYMargin]
        terminal.superview?.addSubview(barra)
        buscador = barra
    }

    private func abrirFuera() {
        let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "so.stencil.tern")
            ?? URL(filePath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.openApplication(at: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Terminal

    func terminalLista(_: VistaTerminal) { lista = true }
    func terminal(_: VistaTerminal, titulo: String) { ventana?.title = titulo.isEmpty ? TextosZona02c.t("motor-terminal.titulo") : titulo }
    func terminal(_: VistaTerminal, estado: EstadoDelMotor?, novedad: Bool) {
        guion?.anotar("estado \(estado.map { "\($0.fase) \($0.frase ?? "")" } ?? "nada") novedad=\(novedad)")
    }

    func terminal(_: VistaTerminal, terminoCon codigo: Int32) {
        ventana?.subtitle = TextosZona02c.t("motor-terminal.terminado", String(codigo))
    }

    func terminalCortada(_: VistaTerminal, por motivo: CorteTerminal) {
        guion?.anotar("cortada \(motivo)")
        ventana?.subtitle = TextosTerminal.corte(motivo)
    }

    func terminal(_: VistaTerminal, noAbre destino: String) {
        guion?.anotar("no-abre \(destino)")
    }

    func terminal(_ vista: VistaTerminal, programaQuiereCopiar texto: String) {
        guion?.anotar("programa-quiere-copiar \(texto.count) caracteres")
        guard let ventana else { return }
        let hoja = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        hoja.contentViewController = NSHostingController(rootView: PermisoPortapapelesTerminal(texto) { permitido in
            ventana.endSheet(hoja)
            if let permitido { vista.copiarAlPortapapeles(permitido) }
        })
        ventana.beginSheet(hoja)
    }

    private static func menu() -> NSMenu {
        let barra = NSMenu()
        func submenu(_ titulo: String, _ filas: [(String, Selector, String)]) {
            let menu = NSMenu(title: titulo)
            filas.forEach { menu.addItem(withTitle: $0.0, action: $0.1, keyEquivalent: $0.2) }
            barra.addItem(withTitle: titulo, action: nil, keyEquivalent: "").submenu = menu
        }
        submenu("Brida", [(TextosZona02c.t("motor-terminal.salir"), #selector(NSApplication.terminate(_:)), "q"),
                          (TextosZona02c.t("motor-terminal.cerrar"), #selector(NSWindow.performClose(_:)), "w")])
        submenu(TextosZona02c.t("motor-terminal.edicion"),
                [(TextosZona02c.t("motor-terminal.copiar"), #selector(VistaTerminal.copy(_:)), "c"),
                 (TextosZona02c.t("motor-terminal.pegar"), #selector(VistaTerminal.paste(_:)), "v"),
                 (TextosZona02c.t("motor-terminal.seleccionar-todo"), #selector(NSResponder.selectAll(_:)), "a"),
                 (TextosZona02c.t("motor-terminal.limpiar"), #selector(VistaTerminal.limpiar(_:)), "k")])
        return barra
    }
}
#endif
