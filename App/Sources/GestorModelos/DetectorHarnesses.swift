//
//  DetectorHarnesses.swift — detección local bajo demanda
//

import Foundation
import GestorModelosCore

enum EstadoDeteccionHarness: Sendable, Equatable {
    case instalado(version: String, ruta: String)
    case sinVersion(ruta: String)
    case noInstalado

    var estaInstalado: Bool {
        switch self {
        case .instalado, .sinVersion: true
        case .noInstalado: false
        }
    }

    var versionVisible: String {
        switch self {
        case let .instalado(version, _): version
        case .sinVersion: TextosZona02a.t("zona02a.detectorharnessesswift.002")
        case .noInstalado: TextosZona02a.t("zona02a.detectorharnessesswift.003")
        }
    }
}

struct DeteccionHarness: Identifiable, Sendable, Equatable {
    let harness: HarnessDefinicion
    let estado: EstadoDeteccionHarness

    var id: String { harness.id }
}

enum DetectorHarnesses {
    nonisolated private final class AcumuladorSalida: @unchecked Sendable {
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

    /// Localiza cada harness y pregunta su versión con `--version`. No abre
    /// shells ni ejecuta órdenes recibidas de la UI.
    nonisolated static func detectar(
        catalogo: [HarnessDefinicion] = CatalogoHarnesses.todos,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        hogar: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    ) async -> [DeteccionHarness] {
        await Task.detached(name: TextosZona02e.t("app.detector-harnesses.o10-deteccion-harnesses"), priority: .utility) {
            let localizador = LocalizadorHarness(hogar: hogar, entorno: entorno)
            let extensiones = [
                hogar.appending(path: ".vscode/extensions"),
                hogar.appending(path: ".vscode-insiders/extensions")
            ]

            return catalogo.map { harness in
                if let ejecutable = localizador.ejecutable(de: harness) {
                    let version = leerVersion(ejecutable, argumentos: harness.argumentosVersion,
                                              hogar: hogar, entorno: entorno)
                    if harness.id == "pi-puro",
                       LocalizadorHarness.esPiDeGentleShell(ejecutable) || version?.localizedCaseInsensitiveContains("gentle shell") == true {
                        return DeteccionHarness(harness: harness, estado: .noInstalado)
                    }
                    let rutaVisible = nombreRutaPortable(ejecutable, hogar: hogar)
                    if let version, esVersion(version) {
                        return DeteccionHarness(harness: harness, estado: .instalado(version: version, ruta: rutaVisible))
                    }
                    return DeteccionHarness(harness: harness, estado: .sinVersion(ruta: rutaVisible))
                }

                if let version = versionExtension(harness, directorios: extensiones) {
                    return DeteccionHarness(harness: harness,
                                            estado: .instalado(version: version.etiqueta, ruta: version.ruta))
                }

                if let version = versionAplicacion(harness, localizador: localizador) {
                    return DeteccionHarness(harness: harness,
                                            estado: .instalado(version: version.etiqueta, ruta: version.ruta))
                }
                return DeteccionHarness(harness: harness, estado: .noInstalado)
            }
        }.value
    }

    /// «Hermes Agent 0.0.0» es el hueco de un paquete sin versionar: no es la versión de nadie.
    nonisolated static func esVersion(_ texto: String) -> Bool {
        !texto.isEmpty && texto.firstMatch(of: #/(?:^|[^\d.])0\.0\.0(?![\d.])/#) == nil
    }

    nonisolated private static func leerVersion(
        _ ejecutable: URL,
        argumentos: [String],
        hogar: URL,
        entorno entornoHeredado: [String: String]
    ) -> String? {
        let proceso = Process()
        let salida = Pipe()
        proceso.executableURL = ejecutable
        proceso.arguments = argumentos
        proceso.currentDirectoryURL = hogar
        proceso.standardOutput = salida
        proceso.standardError = salida
        proceso.environment = [
            "HOME": hogar.path,
            "PATH": entornoHeredado["PATH"] ?? "/usr/bin:/bin:/opt/homebrew/bin",
            "TMPDIR": entornoHeredado["TMPDIR"] ?? FileManager.default.temporaryDirectory.path,
            "LANG": entornoHeredado["LANG"] ?? "en_US.UTF-8",
        ]

        // Se drena la tubería mientras corre el subproceso y solo se conserva
        // una muestra acotada; así un --version defectuoso no puede bloquear
        // la interfaz ni hacer crecer la memoria.
        let captura = AcumuladorSalida(limite: 2048)
        let lectorFinalizado = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            defer { lectorFinalizado.signal() }
            let manejador = salida.fileHandleForReading
            while true {
                let fragmento = manejador.readData(ofLength: 1024)
                guard !fragmento.isEmpty else { break }
                captura.anadir(fragmento)
            }
        }
        let finalizacion = DispatchSemaphore(value: 0)
        proceso.terminationHandler = { _ in finalizacion.signal() }
        do {
            try proceso.run()
            guard finalizacion.wait(timeout: .now() + .seconds(3)) == .success else {
                if proceso.isRunning { proceso.terminate() }
                _ = finalizacion.wait(timeout: .now() + .seconds(1))
                _ = lectorFinalizado.wait(timeout: .now() + .seconds(1))
                return nil
            }
            guard proceso.terminationStatus == 0 else { return nil }
            _ = lectorFinalizado.wait(timeout: .now() + .seconds(1))
            let datos = captura.valor()
            return String(decoding: datos.prefix(2048), as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .first.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            if proceso.isRunning { proceso.terminate() }
            _ = lectorFinalizado.wait(timeout: .now() + .seconds(1))
            return nil
        }
    }

    nonisolated private static func versionExtension(
        _ harness: HarnessDefinicion, directorios: [URL]
    ) -> (etiqueta: String, ruta: String)? {
        guard !harness.candidatosExtension.isEmpty else { return nil }
        let manager = FileManager.default
        for directorio in directorios where manager.fileExists(atPath: directorio.path) {
            guard let contenidos = try? manager.contentsOfDirectory(atPath: directorio.path) else { continue }
            for candidato in harness.candidatosExtension {
                let prefijo = candidato.lowercased() + "-"
                if let nombre = contenidos.first(where: { $0.lowercased().hasPrefix(prefijo) }) {
                    let version = String(nombre.dropFirst(prefijo.count))
                    return (version.isEmpty ? TextosZona02a.t("zona02a.detectorharnessesswift.001") : version,
                            TextosZona02a.t("zona02a.detectorharnessesswift.004"))
                }
            }
        }
        return nil
    }

    nonisolated private static func versionAplicacion(
        _ harness: HarnessDefinicion, localizador: LocalizadorHarness
    ) -> (etiqueta: String, ruta: String)? {
        guard let url = localizador.aplicacion(de: harness),
              let version = Bundle(url: url)?.infoDictionary?["CFBundleShortVersionString"] as? String else { return nil }
        return (version, TextosZona02a.t("zona02a.detectorharnessesswift.005"))
    }

    nonisolated private static func nombreRutaPortable(_ url: URL, hogar: URL) -> String {
        let ruta = url.path
        let prefijo = hogar.path + "/"
        return ruta.hasPrefix(prefijo) ? "~/" + String(ruta.dropFirst(prefijo.count)) : ruta
    }
}
