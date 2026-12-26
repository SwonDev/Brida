//
//  AnfitrionEfectos.swift — un único protagonista animado
//
//  Voice Pixel, el reveal de imagen y Thinking Orbs son piezas separadas,
//  pero comparten este anfitrión: solo una puede animarse a la vez. El
//  arrendamiento se libera al detenerse o al desaparecer la vista, incluso si
//  nadie llama a `liberar()` (deinit), para no retener trabajo ni bloquear a
//  la siguiente pieza.
//

import Observation
import SwiftUI

@Observable
@MainActor
final class AnfitrionEfectos {
    static let compartido = AnfitrionEfectos()

    private(set) var identificadorProtagonista: UUID?

    @ObservationIgnored private var esperando: [UUID: @MainActor () -> Void] = [:]

    var hayProtagonista: Bool { identificadorProtagonista != nil }

    /// Devuelve nil si ya hay otra pieza animándose. El llamador conserva el
    /// arrendamiento mientras dibuje; al soltarlo puede animar la siguiente.
    func solicitarProtagonismo() -> ArrendamientoEfecto? {
        guard identificadorProtagonista == nil else { return nil }
        let identificador = UUID()
        identificadorProtagonista = identificador
        return ArrendamientoEfecto(anfitrion: self, identificador: identificador)
    }

    /// Una pieza que no puede animarse se apunta para recalcular cuando el
    /// protagonista actual suelte el hueco, sin sondeo ni temporizador.
    @discardableResult
    func registrarEspera(_ reintento: @escaping @MainActor () -> Void) -> UUID {
        let identificador = UUID()
        esperando[identificador] = reintento
        return identificador
    }

    func cancelarEspera(_ identificador: UUID?) {
        guard let identificador else { return }
        esperando[identificador] = nil
    }

    fileprivate func liberar(_ identificador: UUID) {
        guard identificadorProtagonista == identificador else { return }
        identificadorProtagonista = nil
        let reintentos = Array(esperando.values)
        esperando.removeAll()
        for reintento in reintentos { reintento() }
    }
}

/// Derecho a ser la única pieza animada. No es `Sendable`: vive en MainActor
/// y se suelta de forma sincrónica al cambiar de estado.
@MainActor
final class ArrendamientoEfecto {
    private let anfitrion: AnfitrionEfectos
    private let identificador: UUID

    fileprivate init(anfitrion: AnfitrionEfectos, identificador: UUID) {
        self.anfitrion = anfitrion
        self.identificador = identificador
    }

    func liberar() {
        anfitrion.liberar(identificador)
    }

    isolated deinit {
        anfitrion.liberar(identificador)
    }
}
