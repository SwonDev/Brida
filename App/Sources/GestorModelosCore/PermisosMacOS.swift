//
//  PermisosMacOS.swift — cómo llama macOS a los permisos que piden otras apps, y dónde se dan
//
//  macOS 27.3 partió «Control de dispositivos y acceso a datos» en dos apartados. El de Accesibilidad es para lectores de
//  pantalla y ayudas parecidas; el que necesita Brida para manejar otras apps es el otro, y ahí se añade la app a mano.
//  Los permisos dados antes de esa versión siguen valiendo.
//

import Foundation

public enum PermisosMacOS {
    /// macOS 27.3 o posterior.
    public static func separados(_ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        (version.majorVersion, version.minorVersion) >= (27, 3)
    }

    /// El apartado de Privacidad y seguridad. Desde 27.3 no hay enlace a estos dos: el de disco lo retiró Apple y el otro
    /// llevaría al que no es, así que se abre la lista entera.
    public static func ajustes(_ ancla: String, version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> URL? {
        separados(version) && ["Privacy_Accessibility", "Privacy_AllFiles"].contains(ancla)
            ? URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")
            : URL(string: "x-apple.systempreferences:com.apple.preference.security?\(ancla)")
    }
}
