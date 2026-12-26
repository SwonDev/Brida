//
//  AjusteMovimiento.swift — cuánto se mueve Brida, en un solo sitio
//
//  La persona elige en Ajustes: como diga macOS, todo o lo justo. La app y la barra de menús leen la
//  respuesta de aquí y de ningún otro sitio; una prueba falla si una vista vuelve a preguntar a macOS.
//

import AppKit
import Observation
import os
import SwiftUI

/// Lo que se guarda. De fábrica, lo que tenga puesto macOS.
public enum AjusteMovimiento: String, CaseIterable, Sendable {
    case sistema, completo, reducido

    public static let clavePreferencia = "movimiento"

    public static func guardado(en defaults: UserDefaults) -> AjusteMovimiento {
        AjusteMovimiento(rawValue: defaults.string(forKey: clavePreferencia) ?? "") ?? .sistema
    }

    /// Si hay que moverse menos, sabiendo lo que pide macOS.
    public func reduce(sistema: Bool) -> Bool {
        switch self {
        case .sistema: sistema
        case .completo: false
        case .reducido: true
        }
    }
}

/// La respuesta vigente. Sigue los cambios de macOS sin reiniciar nada.
@Observable
@MainActor
public final class MovimientoActivo {
    public static var compartido: MovimientoActivo { dePrueba ?? base }
    private static let base = MovimientoActivo()
    /// El de una prueba, ligado a su tarea: cambiar el ajuste en ella no mueve a las que corren a la vez.
    @TaskLocal nonisolated static var dePrueba: MovimientoActivo?

    /// La elección de la persona. La pone quien guarda las preferencias.
    public var ajuste: AjusteMovimiento = .sistema { didSet { publicar() } }
    /// Lo que pide macOS en Accesibilidad.
    public private(set) var sistemaReduce: Bool
    /// Solo capturas y pruebas: manda sobre lo demás.
    public var forzado: Bool? { didSet { publicar() } }

    public var reducir: Bool { forzado ?? ajuste.reduce(sistema: sistemaReduce) }

    /// Para código sin vista: paneles, avisos e iconos.
    public nonisolated static var reducirAhora: Bool {
        if let valor = (dePrueba?.vigente ?? vigenteBase).withLock({ $0 }) { return valor }
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Copia de la respuesta que se puede leer desde cualquier hilo.
    private nonisolated static let vigenteBase = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    private nonisolated let vigente = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    @ObservationIgnored private var observador: NSObjectProtocol?

    init(sistemaReduce: Bool? = nil) {
        self.sistemaReduce = sistemaReduce ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard sistemaReduce == nil else { return }
        observador = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let ahora = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                if self.sistemaReduce != ahora { self.sistemaReduce = ahora }
                self.publicar()
            }
        }
    }

    /// Vuelve a leer lo guardado: la barra lo hace al abrir su panel.
    public func recargar(de defaults: UserDefaults) {
        let guardado = AjusteMovimiento.guardado(en: defaults)
        if guardado != ajuste { ajuste = guardado }
    }

    private func publicar() {
        let valor = reducir
        vigente.withLock { $0 = valor }
        if self === Self.base { Self.vigenteBase.withLock { $0 = valor } }
    }
}

private struct ClaveReducirMovimiento: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    /// `true` si hay que moverse menos. Es la única pregunta que hace una vista de Brida.
    public var reducirMovimientoBrida: Bool {
        get { self[ClaveReducirMovimiento.self] ?? MovimientoActivo.reducirAhora }
        set { self[ClaveReducirMovimiento.self] = newValue }
    }

    fileprivate var reducirMovimientoFijado: Bool? { self[ClaveReducirMovimiento.self] }
}

private struct RaizMovimiento: ViewModifier {
    @Environment(\.reducirMovimientoFijado) private var fijado

    func body(content: Content) -> some View {
        content.environment(\.reducirMovimientoBrida, fijado ?? MovimientoActivo.compartido.reducir)
    }
}

extension View {
    /// En la raíz de cada ventana o panel: lo que cuelga de ella sigue el ajuste al momento.
    public func movimientoBrida() -> some View { modifier(RaizMovimiento()) }
}
