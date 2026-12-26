//
//  RanuraPruebasBrida.swift — reconoce el bundle de una ranura de pruebas.
//
//  La ranura 1 empaqueta `IdentidadBrida.pruebas`; las demás, `…pruebas.N`.
//  Solo el modo de pruebas (BRIDA_PRUEBAS) lo consulta; la app de usuario no cambia.
//

import Foundation
import GestorModelosCore

nonisolated enum RanuraPruebasBrida {
    static func esBundle(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        let componentes = bundleID.split(separator: ".")
        guard componentes.count >= 2, let ultimo = componentes.last else { return false }
        if ultimo == "pruebas" { return true }
        return componentes[componentes.count - 2] == "pruebas" && Int(ultimo) != nil
    }

    /// Dominio de preferencias de la organización de Galería (tableros y etiquetas).
    /// En una ranura de pruebas cada ejecución usa su propio dominio, nombrado por su
    /// almacén, para que las pasadas no se acumulen; fuera de ellas es el estándar.
    static func dominioOrganizacion(bundleID: String? = Bundle.main.bundleIdentifier,
                                    almacen: String? = ProcessInfo.processInfo.environment["BRIDA_ALMACEN_RUTA"])
        -> UserDefaults {
        guard esBundle(bundleID), let almacen, !almacen.isEmpty else {
            return .standard
        }
        return DefaultsDePrueba.fijo(nombreDominioOrganizacion(almacen: almacen))
    }

    /// Nombre del dominio de la organización para un almacén de ejecución. Los tests de UI
    /// repiten este literal para borrarlo (`GaleriaUITests`); el script lo borra al terminar.
    static func nombreDominioOrganizacion(almacen: String) -> String {
        "\(IdentidadBrida.pruebas).organizacion.\((almacen as NSString).lastPathComponent)"
    }
}
