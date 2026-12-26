//
//  DominioRealTemporal.swift
//
//  Un `UserDefaults` real para comparar contra `PreferenciasEnMemoria`, sin tocar
//  ~/Library/Preferences: el dominio se identifica con una RUTA ABSOLUTA dentro
//  del directorio temporal de la prueba, así que CFPreferences escribe allí su
//  plist (`<ruta>.plist`) y no en las preferencias del usuario. Se elimina por
//  completo al terminar.
//
//  Es la única excepción de las pruebas a `UserDefaults(suiteName:)`: la guardia
//  exige que aparezca una sola vez en este archivo y precedida de la
//  comprobación de ruta absoluta.
//

import Foundation

final class DominioRealTemporal {
    /// Variable que fija `scripts/guardia-preferencias.sh`: prefijo en el que debe
    /// vivir el temporal (el volumen del proyecto, nunca el disco del Mac).
    static let variablePrefijo = "BRIDA_PRUEBAS_TMP_PREFIJO"

    enum Error: Swift.Error, CustomStringConvertible {
        case temporalFueraDeSitio(String)
        case noSePudoCrear

        var description: String {
            switch self {
            case .temporalFueraDeSitio(let detalle): "Temporal fuera de sitio: \(detalle)"
            case .noSePudoCrear: "No se pudo crear el dominio temporal."
            }
        }
    }

    let ruta: String
    nonisolated(unsafe) let defaults: UserDefaults
    private let carpeta: URL

    init() throws {
        // `temporaryDirectory` ignora TMPDIR en macOS: se lee la variable a mano.
        let tmpdir = ProcessInfo.processInfo.environment["TMPDIR"].flatMap { $0.isEmpty ? nil : $0 }
        let base = (tmpdir.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory).standardizedFileURL
        let preferencias = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true).standardizedFileURL.path
        guard !base.path.hasPrefix(preferencias) else {
            throw Error.temporalFueraDeSitio("\(base.path) está bajo ~/Library")
        }
        if let prefijo = ProcessInfo.processInfo.environment[Self.variablePrefijo], !prefijo.isEmpty {
            let exigido = URL(fileURLWithPath: prefijo).standardizedFileURL.path
            let real = base.resolvingSymlinksInPath().path
            guard real.hasPrefix(URL(fileURLWithPath: exigido).resolvingSymlinksInPath().path) else {
                throw Error.temporalFueraDeSitio("\(real) no está bajo \(exigido)")
            }
        }
        carpeta = base.appendingPathComponent("dominio-real-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        ruta = carpeta.appendingPathComponent("dominio").path
        precondition(ruta.hasPrefix("/"), "El dominio real de prueba debe ser una ruta absoluta")
        guard let real = UserDefaults(suiteName: ruta) else { throw Error.noSePudoCrear }
        defaults = real
    }

    deinit {
        defaults.removePersistentDomain(forName: ruta)
        try? FileManager.default.removeItem(at: carpeta)
    }
}
