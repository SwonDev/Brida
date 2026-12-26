//
//  PiezasTerminal.swift — dónde están el motor y el proceso de las sesiones, si esta copia de Brida los lleva
//

import Foundation

/// Lo que `empaquetar.sh` mete en la app desde `backend/terminal`. Una Brida compilada sin ello arranca igual, sin terminal propio:
/// no enseña «Trabajar» ni lo ofrece en Ajustes.
public struct PiezasTerminal: Sendable, Equatable {
    public let biblioteca: URL
    public let ayudante: URL

    /// Las dos piezas de `app`, o nada si falta alguna.
    public init?(app: URL) {
        let contenido = app.appending(path: "Contents", directoryHint: .isDirectory)
        biblioteca = contenido.appending(path: "Frameworks/libbrida_terminal.dylib")
        ayudante = contenido.appending(path: "Helpers/brida-terminal-sesion")
        let gestor = FileManager.default
        guard gestor.isReadableFile(atPath: biblioteca.path), gestor.isExecutableFile(atPath: ayudante.path) else { return nil }
    }

    /// Las de la app en marcha. La barra de menús es otra app metida dentro de Brida, así que se mira en todas las que la contienen.
    public static let deEstaApp: PiezasTerminal? = contenedoras(de: Bundle.main.bundleURL).lazy.compactMap(PiezasTerminal.init(app:)).first

    static func contenedoras(de bundle: URL) -> [URL] {
        var apps: [URL] = [], carpeta = bundle.standardizedFileURL
        while carpeta.pathComponents.count > 1 {
            if carpeta.pathExtension == "app" { apps.append(carpeta) }
            carpeta.deleteLastPathComponent()
        }
        return apps
    }
}
