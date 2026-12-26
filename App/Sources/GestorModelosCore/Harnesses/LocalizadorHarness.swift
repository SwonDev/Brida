//
//  LocalizadorHarness.swift — dónde está instalado un harness, sin ejecutarlo
//

import Foundation

/// Solo examina ubicaciones previsibles del usuario, `/Applications` y el PATH heredado. No abre shells ni
/// ejecuta el harness: sirve para la detección de la app y para la revisión periódica de la barra.
public struct LocalizadorHarness: Sendable {
    public let hogar: URL
    private let rutas: [String]
    private let carpetasAplicaciones: [URL]

    public init(
        hogar: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        entorno: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.hogar = hogar
        let esHogarReal = hogar.standardizedFileURL.path == NSHomeDirectory()
        let rutasUsuario = [".local/bin", "Library/pnpm/bin", ".gentle-shell/bin"].map { hogar.appending(path: $0).path }
        let rutasPATH = (entorno["PATH"] ?? "").split(separator: ":").map(String.init)
        let rutasSistema = esHogarReal ? ["/opt/homebrew/bin", "/usr/local/bin"] : []
        var vistas = Set<String>()
        rutas = (rutasUsuario + rutasPATH + rutasSistema).filter { !$0.isEmpty && vistas.insert($0).inserted }
        carpetasAplicaciones = [hogar.appending(path: "Applications", directoryHint: .isDirectory)]
            + (esHogarReal ? [URL(fileURLWithPath: "/Applications", isDirectory: true)] : [])
    }

    public func ejecutable(de harness: HarnessDefinicion) -> URL? {
        let manager = FileManager.default
        for relativo in harness.ejecutablesRelativosAlHogar {
            let url = hogar.appending(path: relativo)
            if manager.isExecutableFile(atPath: url.path) { return url }
        }
        for nombre in harness.ejecutables {
            for ruta in rutas {
                let url = URL(fileURLWithPath: ruta, isDirectory: true).appending(path: nombre)
                if manager.isExecutableFile(atPath: url.path) { return url }
            }
        }
        return nil
    }

    public func aplicacion(de harness: HarnessDefinicion) -> URL? {
        for carpeta in carpetasAplicaciones {
            for nombre in harness.aplicaciones {
                let url = carpeta.appending(path: nombre, directoryHint: .isDirectory)
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }

    /// Gentle Shell instala también una orden `pi`: esa no es una instalación de Pi puro.
    public static func esPiDeGentleShell(_ ejecutable: URL) -> Bool {
        ejecutable.resolvingSymlinksInPath().lastPathComponent == "gentle-shell"
    }
}
