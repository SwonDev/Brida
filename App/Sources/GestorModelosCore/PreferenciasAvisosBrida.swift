//
//  PreferenciasAvisosBrida.swift — interruptores de avisos por tipo
//
//  Una sola fuente para la app y para el publicador: el interruptor general
//  (`avisosLocales`) sigue siendo el permiso de macOS; los tipos apagados se
//  guardan como lista de claves y se consultan antes de publicar nada.
//

import Foundation

public enum PreferenciasAvisosBrida {
    /// Interruptor general; su activación es la única que pide permiso al sistema.
    public static let claveActivados = "avisosLocales"
    /// Tipos apagados por la persona, por su `rawValue`.
    public static let claveTiposDesactivados = "avisos.tiposDesactivados"

    public static func activo(_ tipo: TipoAvisoBrida, defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: claveActivados) as? Bool ?? false else { return false }
        return !tiposDesactivados(defaults: defaults).contains(tipo.rawValue)
    }

    public static func tiposDesactivados(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: claveTiposDesactivados) ?? [])
    }

    public static func fijar(_ activo: Bool, tipo: TipoAvisoBrida, defaults: UserDefaults = .standard) {
        var apagados = tiposDesactivados(defaults: defaults)
        if activo {
            apagados.remove(tipo.rawValue)
        } else {
            apagados.insert(tipo.rawValue)
        }
        defaults.set(apagados.sorted(), forKey: claveTiposDesactivados)
    }

    /// Guarda el mapa de tipos que edita Ajustes. Un tipo ausente queda
    /// apagado: el mapa es la lista completa de interruptores.
    public static func guardar(activos: [String: Bool], defaults: UserDefaults = .standard) {
        let apagados = TipoAvisoBrida.allCases
            .filter { activos[$0.rawValue] != true }
            .map(\.rawValue)
        defaults.set(apagados, forKey: claveTiposDesactivados)
    }

    /// Todos los tipos vuelven a estar activos; el interruptor general no cambia.
    public static func restablecerTipos(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: claveTiposDesactivados)
    }
}
