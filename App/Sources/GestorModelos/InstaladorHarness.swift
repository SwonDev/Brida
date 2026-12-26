import Darwin
import Foundation
import GestorModelosCore

struct ResultadoInstalacionHarness: Sendable, Equatable {
    let correcto: Bool
    let codigoSalida: Int32
    let agotado: Bool
    let salida: String
    let error: String

    var resumenVisible: String {
        if agotado { return TextosZona02b.texto("zona02b.instaladorharnessswift.001") }
        let detalle = error.isEmpty ? salida : error
        return detalle.isEmpty ? TextosZona02b.texto("zona02b.instaladorharnessswift.002") : String(detalle.suffix(360))
    }
}

enum InstaladorHarness {
    private static let tiempoMaximoPorDefecto: TimeInterval = 15 * 60

    /// Ejecuta únicamente el argv declarado por el catálogo; nunca interpola
    /// texto de la UI ni abre un shell. `hogar` y `rutasPATH` permiten que las
    /// pruebas usen un HOME desechable con ejecutables simulados.
    static func instalar(
        _ harness: HarnessDefinicion,
        hogar: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        rutasPATH: String? = nil,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        pnpmHome: String? = ProcessInfo.processInfo.environment["PNPM_HOME"],
        tiempoMaximo: TimeInterval = tiempoMaximoPorDefecto
    ) async throws -> ResultadoInstalacionHarness {
        let orden = harness.instalacion.orden
        guard !orden.ejecutable.isEmpty else { throw ErrorInstalacionHarness.guiaManual }

        let entornoActual = ProcessInfo.processInfo.environment
        let pathEfectivo = rutasPATH ?? (entornoActual["PATH"] ?? "/usr/bin:/bin:/opt/homebrew/bin")
        guard let ejecutable = buscar(orden.ejecutable, hogar: hogar, path: pathEfectivo,
                                      limitarAlPathInyectado: rutasPATH != nil) else {
            throw ErrorInstalacionHarness.herramientaGestorAusente(orden.ejecutable)
        }

        let argumentos = orden.argumentos
        let limite = max(0.1, tiempoMaximo)
        var entorno = [
            "HOME": hogar.path,
            "PATH": pathEfectivo,
            "TMPDIR": temporaryDirectory.path,
            "LANG": entornoActual["LANG"] ?? "en_US.UTF-8",
        ]
        // pnpm respeta PNPM_HOME para su directorio global. Se conserva solo
        // si el usuario lo configuró; las pruebas inyectan su propio valor.
        if let pnpmHome, !pnpmHome.isEmpty {
            entorno["PNPM_HOME"] = pnpmHome
        }

        TrabajoPropioBrida.empieza()
        defer { TrabajoPropioBrida.acaba() }
        return await Task.detached(name: "instalar \(harness.id)", priority: .utility) {
            ejecutar(ejecutable: ejecutable, argumentos: argumentos,
                    entorno: entorno, directorio: hogar, tiempoMaximo: limite)
        }.value
    }

    private nonisolated static func ejecutar(
        ejecutable: URL,
        argumentos: [String],
        entorno: [String: String],
        directorio: URL,
        tiempoMaximo: TimeInterval
    ) -> ResultadoInstalacionHarness {
        let proceso = Process()
        let salida = Pipe()
        let tuberiaError = Pipe()
        proceso.executableURL = ejecutable
        proceso.arguments = argumentos
        proceso.currentDirectoryURL = directorio
        proceso.environment = entorno
        proceso.standardOutput = salida
        proceso.standardError = tuberiaError

        let capturaSalida = CapturadorSalida(limite: 4096)
        let capturaError = CapturadorSalida(limite: 4096)
        let lectores = DispatchGroup()
        drenar(salida.fileHandleForReading, en: capturaSalida, grupo: lectores)
        drenar(tuberiaError.fileHandleForReading, en: capturaError, grupo: lectores)

        let finalizacion = DispatchSemaphore(value: 0)
        proceso.terminationHandler = { _ in finalizacion.signal() }
        do {
            try proceso.run()
        } catch {
            salida.fileHandleForReading.closeFile()
            tuberiaError.fileHandleForReading.closeFile()
            _ = lectores.wait(timeout: .now() + .seconds(1))
            return ResultadoInstalacionHarness(correcto: false, codigoSalida: -1,
                                               agotado: false, salida: "", error: TextosZona02b.texto("zona02b.instaladorharnessswift.003"))
        }

        let vencimiento = DispatchTime.now() + tiempoMaximo
        let agotado = finalizacion.wait(timeout: vencimiento) != .success
        if agotado, proceso.isRunning {
            proceso.terminate()
            if finalizacion.wait(timeout: .now() + .seconds(1)) != .success, proceso.isRunning {
                _ = Darwin.kill(proceso.processIdentifier, SIGKILL)
                _ = finalizacion.wait(timeout: .now() + .seconds(1))
            }
        }
        _ = lectores.wait(timeout: .now() + .seconds(2))
        salida.fileHandleForReading.closeFile()
        tuberiaError.fileHandleForReading.closeFile()

        let out = textoBreve(capturaSalida.valor())
        let err = textoBreve(capturaError.valor())
        let codigo = proceso.terminationStatus
        return ResultadoInstalacionHarness(correcto: !agotado && codigo == 0,
                                           codigoSalida: codigo, agotado: agotado,
                                           salida: out, error: err)
    }

    private nonisolated static func drenar(
        _ manejador: FileHandle,
        en captura: CapturadorSalida,
        grupo: DispatchGroup
    ) {
        grupo.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { grupo.leave() }
            while true {
                let fragmento = manejador.readData(ofLength: 1024)
                guard !fragmento.isEmpty else { return }
                captura.anadir(fragmento)
            }
        }
    }

    private nonisolated static func textoBreve(_ datos: Data) -> String {
        String(decoding: datos, as: UTF8.self)
            .unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\t" }
            .map(String.init)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func buscar(
        _ nombre: String,
        hogar: URL,
        path: String,
        limitarAlPathInyectado: Bool
    ) -> URL? {
        let rutasHome = [
            hogar.appending(path: ".local/bin").path,
            hogar.appending(path: "Library/pnpm/bin").path,
            hogar.appending(path: ".gentle-shell/bin").path,
        ]
        let rutasSistema = limitarAlPathInyectado ? [] : ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let rutas = rutasHome + path.split(separator: ":").map(String.init) + rutasSistema
        for ruta in rutas {
            let candidato = URL(fileURLWithPath: ruta, isDirectory: true).appending(path: nombre)
            if FileManager.default.isExecutableFile(atPath: candidato.path) { return candidato }
        }
        return nil
    }
}

nonisolated private final class CapturadorSalida: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var datos = Data()
    private let limite: Int

    init(limite: Int) { self.limite = limite }

    func anadir(_ fragmento: Data) {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        let restante = limite - datos.count
        if restante > 0 { datos.append(fragmento.prefix(restante)) }
    }

    func valor() -> Data {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return datos
    }
}

enum ErrorInstalacionHarness: Error, Sendable, Equatable, LocalizedError {
    case guiaManual
    case herramientaGestorAusente(String)

    var errorDescription: String? {
        switch self {
        case .guiaManual: TextosZona02b.texto("zona02b.instaladorharnessswift.004")
        case let .herramientaGestorAusente(nombre): TextosZona02b.texto("zona02b.instaladorharnessswift.005", [String(describing: (nombre))])
        }
    }
}
