//
//  RegistroAvisosBrida.swift — deduplicación persistente de avisos
//

import Foundation

/// Conserva los identificadores ya publicados para evitar repetir avisos al
/// relanzar Brida. El límite mantiene acotado el valor guardado en preferencias.
@MainActor
public final class RegistroAvisosBrida {
    public static let clave = "brida.avisos.entregados.v1"

    private let defaults: UserDefaults
    private let limite: Int

    public init(defaults: UserDefaults = .standard, limite: Int = 4_096) {
        self.defaults = defaults
        self.limite = max(1, limite)
    }

    /// Reclama el identificador antes de publicar. Solo quien lo reclama puede
    /// crear la notificación con ese identificador.
    @discardableResult
    public func registrar(tipo: TipoAvisoBrida, id: String) -> Bool {
        let identificador = NotificacionesBridaMapa.identificador(tipo: tipo, id: id)
        var registrados = defaults.stringArray(forKey: Self.clave) ?? []
        guard !registrados.contains(identificador) else { return false }

        registrados.append(identificador)
        if registrados.count > limite {
            registrados.removeFirst(registrados.count - limite)
        }
        defaults.set(registrados, forKey: Self.clave)
        return true
    }

    /// Libera el identificador si el centro del sistema rechazó la petición o
    /// si la causa desapareció, para que vuelva a avisar cuando reaparezca.
    public func olvidar(tipo: TipoAvisoBrida, id: String) {
        let identificador = NotificacionesBridaMapa.identificador(tipo: tipo, id: id)
        let registrados = defaults.stringArray(forKey: Self.clave) ?? []
        defaults.set(registrados.filter { $0 != identificador }, forKey: Self.clave)
    }

    /// Libera todos los avisos de un tipo (los resúmenes usan ids de huella).
    public func olvidarTodos(tipo: TipoAvisoBrida) {
        let prefijo = NotificacionesBridaMapa.hilo(tipo: tipo) + "."
        let registrados = defaults.stringArray(forKey: Self.clave) ?? []
        defaults.set(registrados.filter { !$0.hasPrefix(prefijo) }, forKey: Self.clave)
    }
}
