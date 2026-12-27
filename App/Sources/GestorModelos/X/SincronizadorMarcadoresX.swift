//
//  SincronizadorMarcadoresX.swift — trae solo lo nuevo de los marcadores de X, al abrir Brida y cada pocas horas
//
//  Solo mira cuando la persona ya los trajo enteros una vez y no lo ha desactivado. La página va en la ventana apartada
//  del navegador de X; si lo está usando, se deja para después.
//

import Foundation
import Observation

@MainActor
@Observable
final class SincronizadorMarcadoresX {
    static let compartido = SincronizadorMarcadoresX(
        importador: .compartido, libre: { SesionWebX.compartida.libre }, apartar: { SesionWebX.compartida.apartar() })

    static let claveActivo = "x.marcadores.automatico"
    static let cada: TimeInterval = 6 * 3_600
    private static let claveIntento = "x.marcadores.intento"

    var activo: Bool {
        didSet {
            defaults.set(activo, forKey: Self.claveActivo)
            if activo { mirar() }
        }
    }

    @ObservationIgnored private let importador: ImportadorMarcadoresX
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let libre: () -> Bool
    @ObservationIgnored private let apartar: () -> Void
    @ObservationIgnored private var ronda: Task<Void, Never>?

    init(importador: ImportadorMarcadoresX, defaults: UserDefaults = .standard,
         libre: @escaping () -> Bool, apartar: @escaping () -> Void) {
        self.importador = importador
        self.defaults = defaults
        self.libre = libre
        self.apartar = apartar
        activo = defaults.object(forKey: Self.claveActivo) as? Bool ?? true
    }

    /// Alguna vez se trajeron enteros: hasta entonces no hay nada que mantener al día.
    var estrenado: Bool { importador.ultima != nil || defaults.bool(forKey: ImportadorMarcadoresX.claveHecha) }

    func arrancar() {
        guard ronda == nil else { return }
        ronda = Task { [weak self] in
            // Al abrir Brida hay cosas más urgentes.
            var espera = Duration.seconds(60)
            while true {
                do { try await Task.sleep(for: espera) } catch { return }
                guard let self else { return }
                mirar()
                espera = .seconds(900)
            }
        }
    }

    /// Empieza si toca. Devuelve si ha empezado.
    @discardableResult
    func mirar(ahora: Date = .now) -> Bool {
        guard activo, estrenado, !importador.enMarcha, libre() else { return false }
        // Sin sesión, o con la página de X cambiada, repetirlo no sirve de nada. Lo demás se arregla volviendo a probar.
        if importador.pideAtencion { return false }
        let ultimo = max(importador.ultima ?? .distantPast, defaults.object(forKey: Self.claveIntento) as? Date ?? .distantPast)
        guard ahora.timeIntervalSince(ultimo) >= Self.cada else { return false }
        defaults.set(ahora, forKey: Self.claveIntento)
        importador.empezar(automatica: true)
        apartar()
        return true
    }
}
