//
//  ArranqueBarraBrida.swift — alta de las tareas en segundo plano y del ayudante de la barra
//
//  El ayudante vive en `Brida.app/Contents/Library/LoginItems`. Solo la instalación canónica
//  hace que se abra al iniciar sesión (`InicioBarra`) y lo arranca si aún no está vivo. Una
//  copia no canónica (otro id, «Brida Pruebas» o una compilación suelta) no registra nada:
//  solo arranca su ayudante con la bandera explícita de las capturas.
//

import AppKit
import BarraBrida
import GestorModelosCore
import os
import ServiceManagement

enum ArranqueBarraBrida {
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "tareas")

    static var identificador: String? {
        Bundle.main.bundleIdentifier.map { "\($0).barra" }
    }

    static var urlAyudante: URL? {
        let url = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LoginItems/BridaBarra.app", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Registra el login item solo en la instalación canónica y arranca el ayudante. Una copia no
    /// canónica se da de baja de cualquier registro previo: la baja la hace la app que lo registró
    /// (un ayudante no ve su propio registro desde dentro).
    @MainActor
    static func registrarYArrancar() {
        let app = Bundle.main
        let canonica = PoliticaAyudanteBarra.esAppCanonica(identificadorApp: app.bundleIdentifier)
        if !canonica, let identificador {
            darseDeBajaNoCanonica(identificador: identificador)
        }
        // Sin la bandera explícita, una copia no canónica no arranca su ayudante.
        guard PoliticaAyudanteBarra.debeArrancarAyudante(
            canonica: canonica,
            argumentos: CommandLine.arguments,
            entorno: ProcessInfo.processInfo.environment
        ), let identificador else { return }
        guard canonica else {
            asegurarActiva(identificador: identificador)
            return
        }
        Task(priority: .utility) { await registrarTareas() }
        // Volver a abrir una ventana no puede deshacer lo que se preparó para desinstalarla.
        guard !PreparacionDesinstalacion.vigente(app: app.bundleURL) else { return }
        poner()
    }

    @MainActor private static var poniendo: Task<Void, Never>?

    /// La decisión de cómo se abre al iniciar sesión; nil si esta copia no es la instalada.
    @MainActor
    static var inicio: InicioBarra? {
        guard PoliticaAyudanteBarra.esAppCanonica(identificadorApp: Bundle.main.bundleIdentifier), let identificador,
              let urlAyudante, let ejecutable = Bundle(url: urlAyudante)?.executableURL else { return nil }
        let hogar = URL(fileURLWithPath: CuentaSistema.actual.carpetaPersonal, isDirectory: true)
        return InicioBarra(
            elemento: ElementoInicioMacOS(identificador: identificador),
            agente: AgenteBarra(carpeta: hogar.appending(path: "Library/LaunchAgents"), ejecutable: ejecutable),
            app: Bundle.main.bundleURL, preferencias: .standard,
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            carpetasDeAplicaciones: carpetasDeAplicaciones,
            barraViva: { !barraViva(identificador: identificador).isEmpty })
    }

    /// Deja preparado que se abra al iniciar sesión, si la persona quiere, y abre la barra. Solo en la instalación canónica.
    @MainActor
    static func poner() {
        guard poniendo == nil, let inicio, let identificador else { return }
        poniendo = Task { @MainActor in
            let situacion = await inicio.poner()
            registro.info("barra al iniciar sesión: \(String(describing: situacion), privacy: .public)")
            // El registro ya puede haberla abierto: solo se abre si no hay ninguna.
            asegurarActiva(identificador: identificador)
            poniendo = nil
        }
    }

    /// Lo que decide la persona en Ajustes. La barra abierta sigue abierta.
    @MainActor
    static func abrirAlIniciarSesion(_ si: Bool) async -> InicioBarra.Situacion? {
        await poniendo?.value
        guard let inicio, let identificador else { return nil }
        if si {
            inicio.querer()
            let situacion = await inicio.poner()
            asegurarActiva(identificador: identificador)
            return situacion
        }
        let quitado = inicio.quitar()
        Task { @MainActor in
            // Al dar de baja el elemento de inicio, macOS cierra la barra que abrió él, sin decir cuándo acaba.
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            asegurarActiva(identificador: identificador)
        }
        return quitado ? .apagado : .fallo("")
    }

    /// Deja registradas las tareas de launchd apuntando al código de esta app. Si no se puede, lo explica Ajustes.
    static func registrarTareas(cliente: BackendCliente = BackendCliente()) async {
        do {
            let respuesta = try await cliente.asegurarAgentes()
            registro.info("tareas en segundo plano: \(respuesta.estado, privacy: .public)")
        } catch {
            registro.error("tareas en segundo plano sin registrar: \(String(describing: error), privacy: .public)")
        }
    }

    @MainActor
    static func darseDeBajaNoCanonica(identificador: String) {
        guard PoliticaAyudanteBarra.debeDarseDeBaja(identificadorAyudante: identificador, canonica: false) else { return }
        let servicio = SMAppService.loginItem(identifier: identificador)
        guard servicio.status == .enabled || servicio.status == .requiresApproval else { return }
        do { try servicio.unregister() } catch {
            registro.error("no se pudo dar de baja la barra de esta copia: \(String(describing: error), privacy: .public)")
        }
    }

    /// Al preparar la desinstalación: quita lo que la abre al iniciar sesión y cierra la barra de esta app.
    /// Devuelve `false` si macOS no dejó quitarlo.
    @MainActor
    static func quitarAlDesinstalar() -> Bool {
        guard let inicio, let identificador else { return true }
        guard inicio.quitar(recordar: false) else { return false }
        cerrarBarraViva(identificador: identificador)
        return true
    }

    /// Espera a que la barra de esta app haya acabado, cinco segundos como mucho. `false` si sigue abierta.
    @MainActor
    static func esperarCierre() async -> Bool {
        guard let identificador else { return true }
        for _ in 0..<50 {
            if barraViva(identificador: identificador).isEmpty { return true }
            // Si se cancela la espera, no se sabe si ha acabado: cuenta como abierta.
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return false
    }

    /// Solo la barra que vive dentro de esta app, no la de otra copia con el mismo identificador.
    @MainActor
    private static func barraViva(identificador: String) -> [NSRunningApplication] {
        guard let urlAyudante = urlAyudante?.resolvingSymlinksInPath().standardizedFileURL else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: identificador).filter {
            pertenece($0.bundleURL, alAyudante: urlAyudante)
        }
    }

    /// Solo la barra que vive en este ayudante, no la de otra copia con el mismo identificador.
    static func pertenece(_ bundleURL: URL?, alAyudante urlAyudante: URL) -> Bool {
        bundleURL?.resolvingSymlinksInPath().standardizedFileURL == urlAyudante.resolvingSymlinksInPath().standardizedFileURL
    }

    @MainActor
    private static func cerrarBarraViva(identificador: String) {
        barraViva(identificador: identificador).forEach { $0.terminate() }
    }

    /// Si esta copia de Brida tiene barra que enseñar: la instalada, y no si se está preparando para quitarla.
    static var hayBarra: Bool {
        urlAyudante != nil && PoliticaAyudanteBarra.esAppCanonica(identificadorApp: Bundle.main.bundleIdentifier)
            && !PreparacionDesinstalacion.vigente(app: Bundle.main.bundleURL)
    }

    /// Abre el panel de la barra en esa utilidad o, con `nil`, en la lista para elegir. Si la barra está cerrada, la abre.
    @MainActor
    static func mostrarUtilidad(_ id: IdUtilidadBarra?) {
        guard hayBarra, let identificador, let urlAyudante else { return }
        if let viva = barraViva(identificador: identificador).first {
            // Sin cederle el turno, macOS puede dejar el panel detrás de Brida.
            NSApp.yieldActivation(to: viva)
            return PeticionUtilidad.enviar(id, aLaBarra: identificador)
        }
        let configuracion = NSWorkspace.OpenConfiguration()
        configuracion.addsToRecentItems = false
        configuracion.arguments = [PeticionUtilidad.argumento(id)]
        abrir(urlAyudante, configuracion)
    }

    /// Abre la barra si no hay ninguna o si la que hay es de antes de actualizar Brida.
    @MainActor
    static func asegurarActiva(identificador: String) {
        guard let urlAyudante, let ejecutable = Bundle(url: urlAyudante)?.executableURL else { return }
        let vivas = NSRunningApplication.runningApplications(withBundleIdentifier: identificador)
        guard PoliticaAyudanteBarra.debeAbrirBarra(vivas: vivas.map { DatosProceso.ejecutable($0.processIdentifier) },
                                                   instalado: IdentidadArchivo(ejecutable)) else { return }
        let configuracion = NSWorkspace.OpenConfiguration()
        configuracion.activates = false
        configuracion.addsToRecentItems = false
        // Con otra viva, abrir sin esto solo la trae delante.
        configuracion.createsNewApplicationInstance = !vivas.isEmpty
        abrir(urlAyudante, configuracion)
    }

    private static func abrir(_ ayudante: URL, _ configuracion: NSWorkspace.OpenConfiguration) {
        NSWorkspace.shared.openApplication(at: ayudante, configuration: configuracion) { _, error in
            if let error { registro.error("la barra no se abrió: \(String(describing: error), privacy: .public)") }
        }
    }
}
