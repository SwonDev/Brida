//
//  Navegacion.swift
//  GestorModelos
//
//  Lógica pura de navegación: restauración de la sección seleccionada y
//  selección. Sin UserDefaults ni SwiftUI para poder probarse con Swift Testing.
//

import Foundation

public enum Navegacion {
    /// Clave de `UserDefaults` usada para guardar la sección elegida.
    public static let clavePersistida = "seccionSeleccionada"

    /// Restaure la sección persistida; un valor desconocido o ausente cae
    /// en la primera sección (Inicio).
    public static func restaurar(from almacenado: String?) -> Seccion {
        guard let almacenado, let seccion = Seccion.todasPorId[almacenado] else {
            return Seccion.todas[0]
        }
        return seccion
    }

    /// Restaure desde la instantánea única, con la clave histórica como
    /// respaldo para quien actualiza desde una versión anterior.
    public static func restaurarSeccion(defaults: UserDefaults = .standard) -> Seccion {
        if let datos = defaults.data(forKey: EstadoRestauracion.clave) {
            return restaurar(from: EstadoRestauracion.decodificar(datos).seccion)
        }
        return restaurar(from: defaults.string(forKey: clavePersistida))
    }

    /// Selecciona una sección y la guarda para la próxima apertura.
    public static func seleccionar(_ seccion: Seccion, defaults: UserDefaults = .standard) {
        defaults.set(seccion.id, forKey: clavePersistida)
    }
}
