import AppKit
import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import BarraBrida

/// Las pruebas que tocan la pantalla de verdad: solo con BRIDA_BRILLO_REAL=1.
@Suite("Brillo real", .estadoDePruebaPropio, .serialized)
@MainActor
struct BrilloRealTests {
    nonisolated private static let activo = ProcessInfo.processInfo.environment["BRIDA_BRILLO_REAL"] == "1"

    private let tablas = TablasGammaMac()

    @Test("Con macOS de verdad, si otro reescribe la tabla, la pantalla se vuelve a atenuar y al soltar queda como estaba", .enabled(if: Self.activo))
    func reescrituraReal() throws {
        let sistema = BrilloSistema()
        let id = try #require(sistema.pantallas.first).id
        let original = try #require(tablas.leer(id))
        defer { sistema.soltarTodas() }
        for motivo in [MotivoRepaso.disposicion, .color] {
            #expect(sistema.atenuar(id, a: 0.95))
            #expect(tablas.escribir(id, original))
            #expect(sistema.repasar(motivo).isEmpty)
            #expect(tablas.leer(id)?.esCasi(original.por(0.95)) == true)
        }
        sistema.soltarTodas()
        #expect(tablas.leer(id) == original)
    }

    /// El hijo mínimo: usa BrilloSistema de verdad, atenúa y espera a que lo maten.
    private static let hijo = #"""
import AppKit
import CoreGraphics
import Foundation

@main
struct HijoBrillo {
    static func main() async {
        await MainActor.run {
            let brillo = BrilloSistema()
            guard let pantalla = brillo.pantallas.first else {
                FileHandle.standardError.write(Data("no displays\n".utf8))
                exit(2)
            }
            let ok = brillo.atenuar(pantalla.id, a: 0.9)
            print(ok ? "ready \(pantalla.id)" : "failed")
            fflush(stdout)
            Thread.sleep(forTimeInterval: 60)
        }
    }
}
"""#

    private static let shim = #"""
enum TextosBrillo {
    static func t(_ clave: String, _ argumentos: Any...) -> String { clave }
}
"""#

    private static func swiftc() throws -> String {
        let xcrun = Process()
        xcrun.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        xcrun.arguments = ["--find", "swiftc"]
        let salida = Pipe()
        xcrun.standardOutput = salida
        xcrun.standardError = FileHandle.nullDevice
        try xcrun.run()
        let datos = salida.fileHandleForReading.readDataToEndOfFile()
        xcrun.waitUntilExit()
        let ruta = String(decoding: datos, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if xcrun.terminationStatus == 0, !ruta.isEmpty, FileManager.default.isExecutableFile(atPath: ruta) { return ruta }
        throw CocoaError(.fileNoSuchFile)
    }

    @Test("Con macOS de verdad, si el proceso que atenúa muere de golpe, macOS devuelve la pantalla a su tabla", .enabled(if: Self.activo))
    func caidaDeProceso() async throws {
        let sistema = BrilloSistema()
        let pantalla = try #require(sistema.pantallas.first)
        let original = try #require(tablas.leer(pantalla.id))
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("brillo-hijo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporal) }

        let carpeta = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("BarraBrida/Sources/BarraBrida/Utilidades/Brillo", isDirectory: true)
        let fuentes = ["BrilloMac.swift", "TablasGamma.swift"].map { carpeta.appendingPathComponent($0).path }
        let shim = temporal.appendingPathComponent("TextosFalso.swift")
        let main = temporal.appendingPathComponent("Hijo.swift")
        try Self.shim.write(to: shim, atomically: true, encoding: .utf8)
        try Self.hijo.write(to: main, atomically: true, encoding: .utf8)
        let binario = temporal.appendingPathComponent("hijo")

        let compilar = Process()
        compilar.executableURL = URL(fileURLWithPath: try Self.swiftc())
        compilar.arguments = ["-swift-version", "6", "-O", "-o", binario.path, shim.path, main.path] + fuentes
        let errores = Pipe()
        compilar.standardError = errores
        compilar.standardOutput = FileHandle.nullDevice
        try compilar.run()
        let textoErrores = String(decoding: errores.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        compilar.waitUntilExit()
        try #require(compilar.terminationStatus == 0, "swiftc: \(textoErrores)")

        let hijo = Process()
        hijo.executableURL = binario
        hijo.standardOutput = FileHandle.nullDevice
        hijo.standardError = FileHandle.nullDevice
        try hijo.run()

        var atenuada = false
        for _ in 0..<60 {
            if tablas.leer(pantalla.id)?.esCasi(original.por(0.9)) == true {
                atenuada = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        if !atenuada {
            if hijo.isRunning { hijo.terminate(); hijo.waitUntilExit() }
            _ = tablas.escribir(pantalla.id, original)
        }
        #expect(atenuada, "el hijo lanzado atenúa la pantalla")

        kill(hijo.processIdentifier, SIGKILL)
        hijo.waitUntilExit()
        #expect(hijo.terminationReason == .uncaughtSignal && hijo.terminationStatus == SIGKILL)

        var restaurada = false
        var espera = 0.0
        for _ in 0..<120 {
            if tablas.leer(pantalla.id)?.esCasi(original) == true {
                restaurada = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
            espera += 0.1
        }
        if !restaurada { _ = tablas.escribir(pantalla.id, original) }
        #expect(restaurada, "macOS restaura la tabla en \(espera) s")
        print("Brillo: tabla restaurada tras SIGKILL en \(String(format: "%.1f", espera)) s")
    }

    @Test("Con macOS de verdad, la tecla de brillo del sistema se puede mandar", .enabled(if: Self.activo))
    func teclaReal() {
        let sistema = BrilloSistema()
        #expect(!sistema.pantallas.isEmpty)
        #expect(sistema.teclaDeBrillo(.subir))
        #expect(sistema.teclaDeBrillo(.bajar))
    }
}
