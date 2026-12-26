//
//  TerminalTern.swift — Tern: dónde está y cómo se le pide una pestaña
//
//  Brida solo le pide que abra algo. Nunca lo cierra, lo reinicia, lo actualiza ni cambia sus ajustes.
//

import AppKit
import Security

/// En qué terminal abre Brida los programas.
public enum TerminalElegido: String, CaseIterable, Sendable {
    /// La sección «Trabajar». Solo OMP; los demás programas se abren fuera.
    case brida
    case tern
    /// El que macOS usa para los guiones, normalmente Terminal.
    case macos

    public static let clavePreferencia = "terminal"

    /// Los que se pueden elegir en esta copia de Brida.
    public static let disponibles = conjunto(conTerminal: PiezasTerminal.deEstaApp != nil)

    public static func conjunto(conTerminal: Bool) -> [TerminalElegido] { conTerminal ? allCases : allCases.filter { $0 != .brida } }

    /// El que eligió la persona. Si no ha elegido, o esta copia no tiene el que eligió, el primero que haya.
    public static func guardado(en defaults: UserDefaults, disponibles: [TerminalElegido] = disponibles) -> TerminalElegido {
        TerminalElegido(rawValue: defaults.string(forKey: clavePreferencia) ?? "").flatMap { disponibles.contains($0) ? $0 : nil }
            ?? disponibles[0]
    }
}

@MainActor
public struct TerminalTern {
    public nonisolated static let identificador = "so.stencil.tern"
    private nonisolated static let equipo = "VTLHGQC72S"

    public var localizar: @MainActor () async -> URL? = Self.enEsteMac
    public var enMarcha: @MainActor () -> Bool = {
        // El servicio que mantiene sus pestañas sigue vivo sin ventanas: solo cuenta la app.
        NSRunningApplication.runningApplications(withBundleIdentifier: identificador).contains { $0.activationPolicy == .regular }
    }
    /// Ejecuta `tern …` y dice si ha hecho lo que se le pide.
    public var ordenar: @Sendable (URL, [String]) async -> Bool = Self.ejecutar
    /// Abre la app, o la trae delante si ya lo está. Los argumentos solo cuentan en el primer caso.
    public var mostrar: @MainActor (URL, [String]) async -> Bool = Self.abrirApp

    public init() {}

    /// Una pestaña que ejecuta `guion`: en la ventana que ya tenga la persona o, con Tern cerrado, en una nueva.
    func abrir(_ guion: URL, en carpeta: URL, app: URL) async -> Bool {
        let programa = ["/bin/zsh", guion.path]
        guard enMarcha() else { return await mostrar(app, ["-e"] + programa) }
        let lanzamiento = ["--cwd", carpeta.path, "--"] + programa
        // Sin ninguna sesión abierta no hay dónde poner una pestaña: se empieza una.
        guard await (ordenar(app, ["new", "tab"] + lanzamiento) ? true : ordenar(app, ["new", "session", "Brida"] + lanzamiento))
        else { return false }
        // El programa ya está en su pestaña: aunque Tern no pase al frente, no se abre otra vez en el otro terminal.
        _ = await mostrar(app, [])
        return true
    }

    /// En Aplicaciones la puso la persona. En cualquier otra carpeta vale solo si la firma su autor: una `Tern.app` puede venir
    /// dentro de algo descargado, y el nombre y el identificador los elige quien la hace.
    private static func enEsteMac() async -> URL? {
        let carpetas = [URL(filePath: "/Applications", directoryHint: .isDirectory),
                        URL(filePath: CuentaSistema.actual.carpetaPersonal, directoryHint: .isDirectory).appending(path: "Applications")]
        let habituales = carpetas.map { $0.appending(path: "Tern.app", directoryHint: .isDirectory) }
        if let app = habituales.first(where: { Bundle(url: $0)?.bundleIdentifier == identificador }) { return app }
        // Todas las que conoce macOS: una falsa que saliera primero no tapa la buena.
        for otra in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identificador) where !otra.path.contains("/.Trash") {
            if await firmadaPorSuAutor(otra) { return otra }
        }
        return nil
    }

    /// Lo mismo que exige el servicio (`pieza_publicada.firmada`): su firma, sin cambios, y que Apple la haya notarizado. Comprueba
    /// la app entera, que ocupa cientos de megas: fuera del hilo de la interfaz.
    @concurrent
    nonisolated static func firmadaPorSuAutor(_ app: URL) async -> Bool {
        var codigo: SecStaticCode?
        var requisito: SecRequirement?
        let regla = "identifier \"\(identificador)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(equipo)\" and notarized"
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &codigo) == errSecSuccess, let codigo,
              SecRequirementCreateWithString(regla as CFString, [], &requisito) == errSecSuccess, let requisito
        else { return false }
        let todo = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(codigo, todo, requisito) == errSecSuccess
    }

    private static func abrirApp(_ app: URL, _ argumentos: [String]) async -> Bool {
        let configuracion = NSWorkspace.OpenConfiguration()
        configuracion.arguments = argumentos
        do {
            _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuracion)
            return true
        } catch {
            return false
        }
    }

    private nonisolated static func ejecutar(_ app: URL, _ argumentos: [String]) async -> Bool {
        let proceso = Process()
        proceso.executableURL = app.appending(path: "Contents/MacOS/tern")
        proceso.arguments = argumentos
        // Sin lo que Tern deja en sus paneles: abierta desde uno, Brida lo heredaría y la pestaña iría a esa ventana.
        proceso.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("TERN_") }
        proceso.standardInput = FileHandle.nullDevice
        proceso.standardOutput = FileHandle.nullDevice
        proceso.standardError = FileHandle.nullDevice
        return await withCheckedContinuation { continuacion in
            proceso.terminationHandler = { continuacion.resume(returning: $0.terminationStatus == 0) }
            do {
                try proceso.run()
            } catch {
                proceso.terminationHandler = nil
                continuacion.resume(returning: false)
                return
            }
            // Un Tern que no contesta no deja a la persona esperando: se abre en el otro terminal.
            Task.detached {
                try? await Task.sleep(for: .seconds(10))
                if proceso.isRunning { proceso.terminate() }
            }
        }
    }
}
