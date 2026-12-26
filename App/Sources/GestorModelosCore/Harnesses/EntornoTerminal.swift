//
//  EntornoTerminal.swift — con qué variables se abre un programa dentro de Brida
//
//  Se construye entero: ni claves de la sesión, ni variables de Brida, ni las que Tern deja en sus paneles. Lo único que se
//  toma de la persona es su PATH, el que tendría en su terminal: sin él, el programa no encontraría su `git` ni su `node`.
//

import Foundation

public enum EntornoTerminal {
    public static let rutaDeRespaldo = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    /// `ejecutable` va delante: se abre el que encontró Brida aunque la persona tenga otro.
    public static func construir(ruta: String, ejecutable: URL, cuenta: CuentaSistema = .actual,
                                 locale: Locale = IdiomaApp.localeActiva,
                                 temporales: URL = FileManager.default.temporaryDirectory) -> [String: String] {
        let idioma = switch IdiomaApp.codigoCatalogo(for: locale) {
        case "en": "en_US"
        case "zh-Hans": "zh_CN"
        default: "es_ES"
        }
        return [
            "PATH": limpia([ejecutable.deletingLastPathComponent().path, ruta, rutaDeRespaldo].joined(separator: ":")),
            "HOME": cuenta.carpetaPersonal, "USER": cuenta.usuario, "SHELL": cuenta.shell,
            "LANG": "\(idioma).UTF-8", "TMPDIR": temporales.path, "TERM": "xterm-256color",
        ]
    }

    /// Solo carpetas absolutas y una vez cada una: con `.` o un hueco, un archivo de la carpeta de trabajo pasaría por una orden.
    public static func limpia(_ ruta: String) -> String {
        var vistas: Set<String> = []
        return ruta.split(separator: ":").map(String.init)
            .filter { $0.hasPrefix("/") && !$0.unicodeScalars.contains { $0.value < 0x20 } && vistas.insert($0).inserted }
            .joined(separator: ":")
    }
}

/// El PATH de la sesión de la persona, y dónde tiene la configuración de los programas que usan su cuenta. Lo da su shell de inicio, que se
/// abre una vez y con plazo; lo leído sirve hasta salir.
public actor RutaDeLaPersona {
    public static let compartida = RutaDeLaPersona()

    private let shell: String
    private let plazo: Duration
    private let entorno: [String: String]
    private var lectura: Task<Sesion?, Never>?

    public init(cuenta: CuentaSistema = .actual, plazo: Duration = .seconds(5)) {
        shell = cuenta.shell
        self.plazo = plazo
        entorno = ["HOME": cuenta.carpetaPersonal, "USER": cuenta.usuario, "SHELL": cuenta.shell, "TERM": "dumb",
                   "PATH": EntornoProceso.rutaFija]
    }

    public func leer() async -> String { await sesion().camino }

    /// Dónde tienen su configuración los programas con cuenta, si la persona la ha cambiado de sitio. Solo carpetas: nada más se lee.
    public static let deCuentas = ["CLAUDE_CONFIG_DIR", "CODEX_HOME"]

    public struct Sesion: Sendable, Equatable {
        public var camino: String
        public var cuentas: [String: String] = [:]
    }

    public func sesion() async -> Sesion {
        let tarea = lectura ?? Task { [shell, plazo, entorno] in await Self.preguntar(shell, plazo, entorno) }
        lectura = tarea
        return await tarea.value ?? Sesion(camino: EntornoTerminal.rutaDeRespaldo)
    }

    private static let marca = "__brida_ruta__"

    /// De inicio e interactivo: hay quien pone su PATH en un archivo y quien lo pone en el otro. Lo que escriban esos archivos
    /// queda fuera de las marcas.
    private static func preguntar(_ shell: String, _ plazo: Duration, _ entorno: [String: String]) async -> Sesion? {
        let proceso = Process(), tubo = Pipe()
        proceso.executableURL = URL(filePath: shell)
        let pide = (["PATH"] + deCuentas).map { "/usr/bin/printenv \($0); /bin/echo \(marca)" }.joined(separator: "; ")
        proceso.arguments = ["-l", "-i", "-c", "/bin/echo \(marca); \(pide)"]
        proceso.environment = entorno
        proceso.standardInput = FileHandle.nullDevice
        proceso.standardOutput = tubo
        proceso.standardError = FileHandle.nullDevice
        let salida = AsyncStream<Data> { continuacion in
            // Vacío es el final. Un programa que arranque con el shell puede dejar el tubo abierto: basta con la última marca.
            tubo.fileHandleForReading.readabilityHandler = { tubo in
                let datos = tubo.availableData
                if datos.isEmpty { continuacion.finish() } else { continuacion.yield(datos) }
            }
        }
        defer {
            tubo.fileHandleForReading.readabilityHandler = nil
            if proceso.isRunning { kill(proceso.processIdentifier, SIGKILL) }
        }
        do { try proceso.run() } catch { return nil }
        return await withTaskGroup(of: Sesion?.self) { grupo in
            grupo.addTask {
                var todo = Data()
                for await datos in salida {
                    todo.append(datos)
                    let partes = String(decoding: todo, as: UTF8.self).components(separatedBy: marca)
                    if partes.count >= deCuentas.count + 3 { return Sesion(partes.dropFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }) }
                    if todo.count > 1_000_000 { return nil }
                }
                return nil
            }
            grupo.addTask {
                do { try await Task.sleep(for: plazo) } catch { return nil }
                return nil
            }
            let ruta = await grupo.next() ?? nil
            grupo.cancelAll()
            return ruta.flatMap { $0.camino.contains("/") ? $0 : nil }
        }
    }
}

private extension RutaDeLaPersona.Sesion {
    /// Lo que ha escrito el shell, por orden.
    init(_ partes: [String]) {
        camino = partes[0]
        for (nombre, valor) in zip(RutaDeLaPersona.deCuentas, partes.dropFirst()) where valor.hasPrefix("/") { cuentas[nombre] = valor }
    }
}
