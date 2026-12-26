//
//  VistaCicloEfectoBrida.swift — enganche SwiftUI del ciclo compartido
//
//  Envuelve una pieza visual con las condiciones. La vista recibe las
//  condiciones resueltas y entrega al controlador el cierre que dibuja un
//  fotograma. Al desaparecer se sueltan temporizador, cierre y protagonismo.
//

import GestorModelosCore
import AppKit
import SwiftUI

/// Contenedor de las piezas de catálogo: Voice Pixel, pixel reveal y
/// Thinking Orbs usarán este mismo ciclo sin reimplementar la pausa.
struct CicloEfectoBrida<Contenido: View>: View {
    let actividad: Bool
    let ritmoHz: Double
    private let paso: @MainActor () -> Void
    private let contenido: (CondicionesEfecto) -> Contenido

    @State private var controlador: ControladorCicloEfecto
    @Environment(\.reducirMovimientoBrida) private var reducir
    @Environment(\.scenePhase) private var fase

    init(actividad: Bool, ritmoHz: Double = 60, controlador: ControladorCicloEfecto = ControladorCicloEfecto(),
         paso: @escaping @MainActor () -> Void,
         @ViewBuilder contenido: @escaping (CondicionesEfecto) -> Contenido) {
        self.actividad = actividad
        _controlador = State(initialValue: controlador)
        self.ritmoHz = ritmoHz
        self.paso = paso
        self.contenido = contenido
    }

    var body: some View {
        contenido(controlador.condiciones)
            .onAppear {
                controlador.configurar(ritmoHz: ritmoHz, paso: paso)
                // `onChange` solo avisa de lo que cambia después: lo que ya vale al aparecer se entrega aquí.
                controlador.actualizar(reduceMovimiento: reducir)
                controlador.actualizar(actividad: actividad)
                controlador.aparecer()
            }
            .onDisappear { controlador.desaparecer() }
            .onChange(of: actividad) { _, nuevo in controlador.actualizar(actividad: nuevo) }
            .onChange(of: reducir) { _, nuevo in controlador.actualizar(reduceMovimiento: nuevo) }
            .onChange(of: fase) { _, nueva in
                controlador.actualizar(ventanaVisible: nueva != .background)
            }
            .background {
                ObservadorVisibilidadEfecto { visible in
                    controlador.actualizar(ventanaVisible: visible)
                }
            }
    }
}

/// Observa oclusión, minimizado, app oculta y pantalla dormida sin sondeo:
/// solo notificaciones de AppKit y del espacio de trabajo, como el fondo.
private struct ObservadorVisibilidadEfecto: NSViewRepresentable {
    let alCambiar: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> VistaObservadora {
        let vista = VistaObservadora()
        vista.alCambiar = alCambiar
        return vista
    }

    func updateNSView(_ vista: VistaObservadora, context: Context) {
        vista.alCambiar = alCambiar
    }

    final class VistaObservadora: NSView {
        var alCambiar: (@MainActor (Bool) -> Void)?
        private var observadores: [NSObjectProtocol] = []
        private var pantallaDormida = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for observador in observadores {
                NotificationCenter.default.removeObserver(observador)
                NSWorkspace.shared.notificationCenter.removeObserver(observador)
            }
            observadores = []
            guard let window else { return }
            let centro = NotificationCenter.default
            for nombre in [NSWindow.didChangeOcclusionStateNotification,
                           NSWindow.didMiniaturizeNotification,
                           NSWindow.didDeminiaturizeNotification,
                           NSWindow.didChangeScreenNotification] {
                observadores.append(centro.addObserver(forName: nombre, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.informar() }
                })
            }
            for nombre in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                observadores.append(centro.addObserver(forName: nombre, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.informar() }
                })
            }
            let pantalla: [(Notification.Name, Bool)] = [
                (NSWorkspace.screensDidSleepNotification, true),
                (NSWorkspace.screensDidWakeNotification, false)
            ]
            for (nombre, dormida) in pantalla {
                observadores.append(NSWorkspace.shared.notificationCenter.addObserver(
                    forName: nombre, object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.pantallaDormida = dormida
                        self?.informar()
                    }
                })
            }
            informar()
            // Al montarse la ventana aún no está en pantalla y la primera
            // notificación de oclusión puede llegar antes que los observadores.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                MainActor.assumeIsolated { self?.informar() }
            }
        }

        private func informar() {
            guard let window else { return }
            let visible = window.occlusionState.contains(.visible)
                && !window.isMiniaturized && !NSApp.isHidden && !pantallaDormida
            alCambiar?(visible)
        }

        isolated deinit {
            for observador in observadores {
                NotificationCenter.default.removeObserver(observador)
                NSWorkspace.shared.notificationCenter.removeObserver(observador)
            }
        }
    }
}
