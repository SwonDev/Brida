//
//  LimpiezaPreferencias.swift — el sitio de la ventana principal, con un nombre que no cambia
//
//  macOS guarda el marco de cada ventana en `UserDefaults` con la clave «NSWindow Frame <nombre>». Sin un
//  identificador propio, SwiftUI pone en ese nombre el tipo de la vista y la dirección de su contexto, que
//  cambian en cada compilación: la ventana perdía su sitio al actualizar y las claves se acumulaban hasta que
//  macOS dejó de escribir preferencias. La ventana principal lleva `ventanaPrincipal` como identificador y su
//  marco lo guarda y lo restaura macOS.
//

import Foundation

public enum LimpiezaPreferencias {
    public static let ventanaPrincipal = "principal"
    /// La que escribe macOS para la primera ventana de ese grupo.
    public static let claveMarcoPrincipal = "NSWindow Frame \(ventanaPrincipal)-AppWindow-1"

    /// Clave de una ventana sin identificador propio. Todas las de Brida lo llevan: es de una versión anterior.
    public static func esMarcoSinNombre(_ clave: String) -> Bool {
        clave.hasPrefix("NSWindow Frame SwiftUI.")
    }

    /// Pasa el último sitio conocido a la clave fija, si aún no tiene, y borra las antiguas. Devuelve cuántas quitó.
    /// Solo toca el dominio de la app (no el global ni el de registro).
    @discardableResult
    public static func mudarMarcos(_ defaults: UserDefaults = .standard) -> Int {
        let claves = defaults.dictionaryRepresentation().keys.filter(esMarcoSinNombre).sorted()
        if defaults.string(forKey: claveMarcoPrincipal) == nil,
           let marco = claves.lazy.compactMap({ defaults.string(forKey: $0) }).last {
            defaults.set(marco, forKey: claveMarcoPrincipal)
        }
        claves.forEach(defaults.removeObject)
        return claves.count
    }
}
