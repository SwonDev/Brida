//
//  HistorialGuardado.swift — lo que el portapapeles deja en el disco, para quien desinstala Brida
//

import Foundation

public struct HistorialGuardado: Sendable {
    private let carpeta: URL

    public init(rutas: RutasBarra = RutasBarra()) {
        carpeta = rutas.utilidades.appendingPathComponent(IdUtilidadBarra.portapapeles.rawValue, isDirectory: true)
    }

    public var hay: Bool { FileManager.default.fileExists(atPath: carpeta.path) }

    /// Lo borra del todo, con su clave: un historial privado no va a la Papelera. Solo con la barra cerrada, que si no volvería a
    /// escribirlo. `false` si sigue ahí.
    public func borrar() -> Bool {
        guard hay else { return true }
        do { try FileManager.default.removeItem(at: carpeta) } catch { return false }
        return !hay
    }
}
