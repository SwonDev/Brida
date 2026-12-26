//
//  AperturaPrograma.swift — abre un programa con lo que le preparó Brida, en el terminal que eligió la persona
//
//  La orden va en un guion temporal. Con Tern se ejecuta en una pestaña suya; si no está o no contesta, se le da a macOS, que
//  lo abre con su terminal. Un perfil aparte necesita ese guion: sin la orden que lo nombra, el programa arranca con su
//  configuración de siempre. OMP no lleva perfil: usa la suya, donde Brida ya puso los modelos.
//  La app y la barra de menús abren por aquí, así que trabajar con un modelo es lo mismo desde cualquiera de las dos.
//

import AppKit

@MainActor
public struct AperturaPrograma {
    /// Dónde se ha abierto y, si no es donde se quería, por qué.
    public enum Sitio: Sendable, Equatable {
        case brida, tern, macOS, sinTern, ternNoContesta
    }

    public enum Fallo: LocalizedError, Equatable {
        case sinPrograma(String), sinTerminal, sinBrida, sinPreparar(String)

        public var errorDescription: String? {
            switch self {
            case let .sinPrograma(nombre): TextosZona02e.t("harness.abrir-sin-programa", nombre)
            case .sinTerminal: TextosZona02e.t("harness.abrir-sin-terminal")
            case .sinBrida: TextosZona02e.t("barra.error.app-no-encontrada")
            case let .sinPreparar(motivo): motivo
            }
        }
    }

    /// El programa principal: el primero de Programas y el que abre su botón destacado.
    public nonisolated static let principal = PiezaBase.omp
    /// Dónde empieza a trabajar el programa. En la carpeta personal, Codex y Claude Code toman `~/.codex` y `~/.claude` por la
    /// configuración de un proyecto y la ponen por delante del perfil. No va dentro del perfil, que se borra al quitarlo.
    public nonisolated static let carpetaTrabajo = "Brida/Programas"

    private let localizador: LocalizadorHarness
    private let carpeta: URL
    private let terminal: TerminalElegido
    private let tern: TerminalTern
    private let lanzar: (URL) -> Bool
    private let enBrida: @MainActor (URL) async -> Bool

    /// `carpeta`, `tern`, `lanzar` y `enBrida` se inyectan en las pruebas, que no abren nada. `enBrida` recibe un enlace de Brida.
    public init(localizador: LocalizadorHarness = LocalizadorHarness(),
                carpeta: URL = FileManager.default.temporaryDirectory.appending(path: "brida-abrir", directoryHint: .isDirectory),
                terminal: TerminalElegido, tern: TerminalTern = TerminalTern(),
                lanzar: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
                enBrida: @escaping @MainActor (URL) async -> Bool = AperturaPrograma.abrirEnEstaBrida) {
        self.localizador = localizador
        self.carpeta = carpeta
        self.terminal = terminal
        self.tern = tern
        self.lanzar = lanzar
        self.enBrida = enBrida
    }

    /// En la app que lleva este ejecutable, no en la que macOS tenga registrada para `brida://`: puede ser otra copia.
    @discardableResult
    public static func abrirEnEstaBrida(_ enlace: URL) async -> Bool {
        guard let app = PiezasTerminal.contenedoras(de: Bundle.main.bundleURL).last else { return NSWorkspace.shared.open(enlace) }
        do {
            _ = try await NSWorkspace.shared.open([enlace], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            return true
        } catch {
            return false
        }
    }

    /// OMP dentro de Brida: la pantalla lo prepara, y lo instala si falta. Empezar es cosa de la persona.
    public func abrirEnBrida(_ enlace: URL?) async throws -> Sitio {
        guard let enlace, await enBrida(enlace) else { throw Fallo.sinBrida }
        return .brida
    }

    public var principalInstalado: Bool {
        CatalogoHarnesses.buscar(id: Self.principal).flatMap(localizador.ejecutable) != nil
    }

    public func abrir(_ estado: EstadoConexionPersona) async throws -> Sitio {
        guard let inicio = estado.inicio, inicio.conversa, let harness = CatalogoHarnesses.buscar(id: estado.harness),
              let ejecutable = localizador.ejecutable(de: harness) else { throw Fallo.sinPrograma(estado.nombre) }
        // Tern convertiría a Claude Code y a Codex en un chat suyo, que no lleva el perfil.
        return try await abrir(estado.harness, "export TERN_TSP=0\n" + Self.guion(inicio.ordenAlAbrir, ejecutable: ejecutable))
    }

    /// OMP con el modelo elegido. Antes, Brida pone en marcha su gestor y le pasa los modelos que hay ahora.
    public func abrirPrincipal(modelo: String, cliente: BackendCliente) async throws -> Sitio {
        if terminal == .brida { return try await abrirEnBrida(EnlaceTrabajar.url(modelo: modelo)) }
        return try await abrirPrincipal(modelo: modelo, preparado: cliente.prepararPieza(Self.principal))
    }

    /// Lo mismo con lo que ya ha contestado `base preparar omp`.
    public func abrirPrincipal(modelo: String, preparado: RespuestaInstalarPieza) async throws -> Sitio {
        if case let .fallo(_, mensaje) = preparado.error { throw Fallo.sinPreparar(mensaje) }
        guard let ejecutable = preparado.ejecutable else { throw Fallo.sinPrograma("OMP") }
        // Prepararlo lleva unos segundos: si entretanto la persona lo canceló, no se abre.
        try Task.checkCancellation()
        // Solo para esta vez y sin tocar la configuración de la persona: si cerró a medias su asistente inicial, OMP volvería a
        // pedirle una cuenta en vez de conversar.
        let ajustes = try carpetaDeGuiones().appending(path: "omp.yml")
        try Data("startup:\n  setupWizard: false\n".utf8).write(to: ajustes, options: .atomic)
        let orden = "omp --config=\(Self.entreComillas(ajustes.path)) --model=\(Self.entreComillas("local-mcode/\(modelo)"))"
        return try await abrir(Self.principal, Self.guion(orden, ejecutable: URL(filePath: ejecutable)))
    }

    private func abrir(_ id: String, _ orden: String) async throws -> Sitio {
        let gestor = FileManager.default
        let archivo = try carpetaDeGuiones().appending(path: "\(id).command")
        try Data("#!/bin/zsh\n\(orden)".utf8).write(to: archivo, options: .atomic)
        try gestor.setAttributes([.posixPermissions: 0o700], ofItemAtPath: archivo.path)
        var sitio = Sitio.macOS
        // Con «En Brida» elegido, los programas que no son OMP van a Tern si está, y si no al de macOS, sin decir que falte.
        if terminal != .macos {
            if let app = await tern.localizar() {
                let trabajo = localizador.hogar.appending(path: Self.carpetaTrabajo, directoryHint: .isDirectory)
                try gestor.createDirectory(at: trabajo, withIntermediateDirectories: true)
                if await tern.abrir(archivo, en: trabajo, app: app) { return .tern }
                sitio = .ternNoContesta
            } else if terminal == .tern {
                sitio = .sinTern
            }
        }
        guard lanzar(archivo) else { throw Fallo.sinTerminal }
        return sitio
    }

    private func carpetaDeGuiones() throws -> URL {
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return carpeta
    }

    /// Abre en su carpeta de trabajo, o no abre, y con el mismo ejecutable que encontró Brida, aunque el terminal tenga otro delante.
    private static func guion(_ orden: String, ejecutable: URL) -> String {
        """
        export PATH=\(entreComillas(ejecutable.deletingLastPathComponent().path)):"$PATH"
        mkdir -p "$HOME/\(carpetaTrabajo)" && cd "$HOME/\(carpetaTrabajo)" || exit 1
        clear
        \(orden)

        """
    }

    private static func entreComillas(_ texto: String) -> String {
        "'" + texto.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

extension AperturaPrograma.Sitio {
    /// Lo que se le dice a la persona cuando el programa ya se está abriendo.
    public func texto(_ programa: String) -> String {
        let carpeta = "~/\(AperturaPrograma.carpetaTrabajo)"
        return switch self {
        case .brida: TextosZona02e.t("harness.abierto-en-brida", programa)
        case .tern: TextosZona02e.t("harness.abierto-en-tern", programa, carpeta)
        case .macOS: TextosZona02e.t("harness.abierto-en", programa, carpeta)
        case .sinTern: TextosZona02e.t("harness.abierto-sin-tern", programa, carpeta)
        case .ternNoContesta: TextosZona02e.t("harness.abierto-tern-no-contesta", programa, carpeta)
        }
    }
}
