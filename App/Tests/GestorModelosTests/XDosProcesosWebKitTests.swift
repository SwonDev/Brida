//
//  XDosProcesosWebKitTests.swift — dos procesos WebKit a la vez no chocan en el almacén
//
//  WebKit ignora `HOME` y guarda los almacenes persistentes (`WKWebsiteDataStore(forIdentifier:)`)
//  en `~/Library/WebKit` del usuario. Por eso esta prueba está desactivada por defecto y solo corre
//  cuando se activa explícitamente `BRIDA_PRUEBAS_WEBKIT_REAL=1`. Cuando se habilita, compila una
//  sonda WebKit mínima con `swiftc` (con un `HOME` temporal para `swiftc` y para los dos procesos
//  de la sonda, no para WebKit), lanza dos procesos a la vez con dos identificadores de prueba
//  distintos que escriben en `~/Library/WebKit` del usuario, comprueba que ambos terminan sin
//  «in use» y se solapan, y limpia los almacenes que crea mediante
//  `AlmacenesWebKitPruebas.conAlmacenes`.
//

import Foundation
import Testing

/// Código de la sonda. Se escribe en la carpeta temporal de la prueba y se compila con `swiftc`.
private let codigoSonda = #"""
import AppKit
import Foundation
import WebKit

// Uso: sonda <rol> <carpeta-barrera> <carpeta-resultado> <identificador>
let argumentos = CommandLine.arguments
guard argumentos.count == 5, let identificador = UUID(uuidString: argumentos[4]) else {
    fputs("uso: sonda <rol> <barrera> <resultado> <identificador>\n", stderr)
    exit(2)
}
let rol = argumentos[1]
let otro = rol == "a" ? "b" : "a"
let barrera = URL(fileURLWithPath: argumentos[2], isDirectory: true)
let resultado = URL(fileURLWithPath: argumentos[3], isDirectory: true)

func marca(_ r: String) -> URL { barrera.appendingPathComponent("\(r).listo") }

func escribirResultado(inicio: Double, ok: Bool, identificador: String = "") {
    let datos: [String: Any] = ["inicio": inicio, "fin": Date().timeIntervalSince1970, "ok": ok, "identificador": identificador]
    if let json = try? JSONSerialization.data(withJSONObject: datos) {
        try? json.write(to: resultado.appendingPathComponent("resultado-\(rol).json"))
    }
}

let inicio = Date().timeIntervalSince1970
try? Data().write(to: marca(rol))
let limiteBarrera = Date().addingTimeInterval(120)
while !FileManager.default.fileExists(atPath: marca(otro).path) {
    if Date() > limiteBarrera {
        fputs("barrera agotada\n", stderr)
        escribirResultado(inicio: inicio, ok: false)
        exit(3)
    }
    Thread.sleep(forTimeInterval: 0.02)
}

@MainActor
func usarAlmacen(_ identificador: UUID) async throws {
    let configuracion = WKWebViewConfiguration()
    configuracion.websiteDataStore = WKWebsiteDataStore(forIdentifier: identificador)
    let web = WKWebView(frame: .zero, configuration: configuracion)
    web.loadHTMLString("<p>\(rol)</p>", baseURL: URL(string: "https://example.test/"))
    let cookie = HTTPCookie(properties: [
        .domain: "example.test", .path: "/", .name: "probe-\(rol)", .value: rol,
        .expires: Date(timeIntervalSinceNow: 3600),
    ])!
    await web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
    let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
    guard cookies.contains(where: { $0.name == cookie.name }) else {
        throw NSError(domain: "sonda", code: 1, userInfo: [NSLocalizedDescriptionKey: "cookie no guardada"])
    }
    web.stopLoading()
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        try await usarAlmacen(identificador)
        escribirResultado(inicio: inicio, ok: true, identificador: identificador.uuidString)
        exit(0)
    } catch {
        fputs("error al probar el almacén WebKit: \(error.localizedDescription)\n", stderr)
        escribirResultado(inicio: inicio, ok: false)
        exit(1)
    }
}
app.run()
"""#

extension XWebKitAlmacenReal {
    @Suite("X · dos procesos WebKit a la vez", .serialized, .estadoDePruebaPropio)
    @MainActor
    struct XDosProcesosWebKitTests {
        /// Ejecuta un comando y espera su fin por el manejador de terminación (sin bloquear el hilo).
        /// Un vigilante cierra solo ese proceso, por su objeto Process, si supera el plazo.
        private static func ejecutar(
            _ ejecutable: String, _ argumentos: [String], entorno: [String: String], salida: URL
        ) async throws -> Int32 {
            FileManager.default.createFile(atPath: salida.path, contents: nil)
            let manejador = try FileHandle(forWritingTo: salida)
            defer { try? manejador.close() }
            let proceso = Process()
            proceso.executableURL = URL(fileURLWithPath: ejecutable)
            proceso.arguments = argumentos
            proceso.environment = entorno
            proceso.standardOutput = manejador
            proceso.standardError = manejador
            let vigilante = Task {
                try? await Task.sleep(for: .seconds(900))
                if proceso.isRunning { proceso.terminate() }
            }
            defer { vigilante.cancel() }
            try await withCheckedThrowingContinuation { (continuacion: CheckedContinuation<Void, Error>) in
                proceso.terminationHandler = { _ in continuacion.resume() }
                do {
                    try proceso.run()
                } catch {
                    continuacion.resume(throwing: error)
                }
            }
            return proceso.terminationStatus
        }

        private static func entornoSinCredenciales() -> [String: String] {
            var entorno = ProcessInfo.processInfo.environment
            for clave in ["GH_TOKEN", "GITHUB_TOKEN", "GITHUB_PERSONAL_ACCESS_TOKEN"] {
                entorno.removeValue(forKey: clave)
            }
            return entorno
        }

        /// Opt-in: escribe almacenes persistentes de prueba en `~/Library/WebKit` del usuario
        /// y limpia los que crea con `AlmacenesWebKitPruebas.conAlmacenes`. Apagada por defecto.
        @Test(
            "Dos procesos WebKit con almacén propio terminan sin «in use» y se solapan",
            .enabled(
                if: ProcessInfo.processInfo.environment["BRIDA_PRUEBAS_WEBKIT_REAL"] == "1",
                "Opt-in: escribe en ~/Library/WebKit del usuario y limpia lo que crea (activa con BRIDA_PRUEBAS_WEBKIT_REAL=1)"
            )
        )
        func dosProcesosNoChocan() async throws {
            try await AlmacenesWebKitPruebas.conAlmacenes(cantidad: 2) { identificadores in
                let raiz = FileManager.default.temporaryDirectory
                    .appendingPathComponent("brida-test07-\(UUID().uuidString)", isDirectory: true)
                let home = raiz.appendingPathComponent("home", isDirectory: true)
                let barrera = raiz.appendingPathComponent("barrera", isDirectory: true)
                let resultado = raiz.appendingPathComponent("resultado", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: raiz) }
                for carpeta in [home, barrera, resultado] {
                    try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
                }

                // Compilación de la sonda con swiftc: no usa el bloqueo de .build de SwiftPM.
                let fuente = raiz.appendingPathComponent("sonda.swift")
                let binario = raiz.appendingPathComponent("sonda")
                try codigoSonda.write(to: fuente, atomically: true, encoding: .utf8)
                var entorno = Self.entornoSinCredenciales()
                entorno["HOME"] = home.path
                let compilacion = try await Self.ejecutar(
                    "/usr/bin/xcrun",
                    ["swiftc", "-o", binario.path, fuente.path, "-framework", "AppKit", "-framework", "WebKit"],
                    entorno: entorno,
                    salida: raiz.appendingPathComponent("compilacion.log")
                )
                try #require(compilacion == 0, "no compila la sonda: ver compilacion.log")

                let identificadorA = identificadores[0]
                let identificadorB = identificadores[1]
                async let primera = Self.ejecutar(
                    binario.path, ["a", barrera.path, resultado.path, identificadorA.uuidString], entorno: entorno,
                    salida: raiz.appendingPathComponent("sonda-a.log")
                )
                async let segunda = Self.ejecutar(
                    binario.path, ["b", barrera.path, resultado.path, identificadorB.uuidString], entorno: entorno,
                    salida: raiz.appendingPathComponent("sonda-b.log")
                )
                let (estadoA, estadoB) = try await (primera, segunda)

                #expect(estadoA == 0, "sonda a terminó con \(estadoA)")
                #expect(estadoB == 0, "sonda b terminó con \(estadoB)")
                for log in ["sonda-a.log", "sonda-b.log"] {
                    let texto = (try? String(contentsOf: raiz.appendingPathComponent(log), encoding: .utf8)) ?? ""
                    #expect(!texto.lowercased().contains("in use"), "\(log) menciona «in use»")
                }

                let archivoResultadoA = resultado.appendingPathComponent("resultado-a.json")
                let archivoResultadoB = resultado.appendingPathComponent("resultado-b.json")
                guard FileManager.default.fileExists(atPath: archivoResultadoA.path),
                    FileManager.default.fileExists(atPath: archivoResultadoB.path)
                else {
                    Issue.record("Las sondas no guardaron ambos resultados de ejecución")
                    return
                }
                let ventanaA = try Self.ventana(archivoResultadoA)
                let ventanaB = try Self.ventana(archivoResultadoB)
                #expect(ventanaA.ok && ventanaB.ok)
                // Identificadores de almacén distintos: dos procesos de prueba no comparten almacén.
                let idA = try Self.identificador(archivoResultadoA)
                let idB = try Self.identificador(archivoResultadoB)
                #expect(idA == identificadorA.uuidString)
                #expect(idB == identificadorB.uuidString)
                #expect(idA != idB, "los dos procesos comparten identificador de almacén")
                // Solape real: cada proceso empezó antes de que el otro terminara.
                #expect(ventanaA.inicio < ventanaB.fin && ventanaB.inicio < ventanaA.fin,
                        "las ventanas no se solapan: sin concurrencia real")
            }
        }

        private static func identificador(_ archivo: URL) throws -> String {
            let datos = try Data(contentsOf: archivo)
            let json = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
            return try #require(json["identificador"] as? String)
        }

        private static func ventana(_ archivo: URL) throws -> (inicio: Double, fin: Double, ok: Bool) {
            let datos = try Data(contentsOf: archivo)
            let json = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
            return (
                try #require(json["inicio"] as? Double),
                try #require(json["fin"] as? Double),
                json["ok"] as? Bool == true
            )
        }
    }
}
