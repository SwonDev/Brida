//
//  CromoBrida.swift — barra superior propia y semáforos centrados en ella
//
//  La ventana no tiene barra de título ni barra de herramientas del sistema:
//  esta barra lleva el wordmark de Brida (una sola vez en toda la app), el
//  plegado de la navegación, la búsqueda global y el único «Actualizar».
//  Se arrastra para mover la ventana.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct BarraSuperiorBrida: View {
    let seccion: Seccion
    let barraPlegada: Bool
    /// Progreso animado del plegado (1 desplegada, 0 plegada), el mismo que
    /// mueve el ancho de la barra: el icono cambia de fotograma con él.
    let progresoBarra: CGFloat
    let actualizando: Bool
    let alternarBarra: () -> Void
    let buscar: () -> Void
    let actualizar: () -> Void
    /// Atajos vigentes (registro de atajos): lo que muestran los textos y tooltips.
    let atajoNavegacion: String
    let atajoBuscar: String
    var solicitudesFocoBuscar: Int = 0
    @FocusState private var focoBuscar: Bool
    @AccessibilityFocusState private var focoAccesibilidadBuscar: Bool
    @Environment(\.colorScheme) private var esquema
    @Environment(\.disposicionBrida) private var disposicion

    var body: some View {
        HStack(spacing: Estilo.espacioGrupo) {
            // Hueco de los semáforos (cerrar, minimizar, zoom).
            Color.clear.frame(width: 64, height: 1)
            Button(action: alternarBarra) {
                IconoPlegarNavegacion(progreso: progresoBarra)
                    .foregroundStyle(Estilo.textoSecundario)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(EstiloPulsacionBrida())
            .tooltipBrida(barraPlegada
                          ? TextosZona02d.t("cromo.mostrar-la-navegacion", "\(atajoNavegacion)")
                          : TextosZona02d.t("cromo.ocultar-la-navegacion", "\(atajoNavegacion)"))
            .accessibilityLabel(barraPlegada ? TextosZona02d.t("cromo.mostrar-la-navegacion-2") : TextosZona02d.t("cromo.ocultar-la-navegacion-2"))
            wordmark
            Spacer(minLength: Estilo.espacioGrupo)
            Button(action: buscar) {
                HStack(spacing: 8) {
                    Text(TextosZona02d.t("comun.buscar"))
                    if !disposicion.cabeceraCorta {
                        TeclasBrida(atajoBuscar)
                    }
                }
            }
            .buttonStyle(.bridaSecundario)
            .focused($focoBuscar)
            .accessibilityFocused($focoAccesibilidadBuscar)
            .layoutPriority(1)
            .tooltipBrida(TextosZona02d.t("cromo.buscar-en-brida", "\(atajoBuscar)"))
            .onChange(of: solicitudesFocoBuscar) { _, _ in
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(80))
                    focoBuscar = true
                    focoAccesibilidadBuscar = true
                }
            }
            if SeccionesVistas.puedeActualizar(seccion) {
                Button(actualizando ? TextosZona02d.t("cromo.actualizando") : TextosZona02d.t("comun.actualizar"), action: actualizar)
                    .buttonStyle(.bridaSecundario)
                    .layoutPriority(2)
                    .disabled(actualizando)
                    .keyboardShortcut("r", modifiers: .command)
                    .tooltipBrida(TextosZona02d.t("cromo.volver-a-leer-r", "\(seccion.titulo)"))
                    .accessibilityLabel(TextosZona02d.t("cromo.actualizar", "\(seccion.titulo)"))
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, Estilo.espacioMargen)
        .frame(height: Estilo.altoBarraSuperior)
        .focusSection()
        .background {
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
        }
        .background(AjusteSemaforos(altoBarra: Estilo.altoBarraSuperior))
    }

    /// Los estilos que llevan el color de la marca.
    private var deLaMarca: Bool {
        let tema = TemaActivo.compartido.pintado.tema
        return tema == .brida || tema == .vidrio
    }

    @ViewBuilder
    private var wordmark: some View {
        if let imagen = MarcaBrida.wordmarkMono() {
            // Siempre en un color del estilo, que ya está reforzado para lo que asoma por el cristal; el del archivo es
            // fijo y sobre un escritorio oscuro se apagaba.
            Image(nsImage: imagen)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 92, height: 22, alignment: .leading)
                .foregroundStyle(deLaMarca && esquema == .light ? Estilo.acento : Estilo.texto)
                .accessibilityLabel("Brida")
        } else {
            Text("Brida").font(Estilo.mono(15)).foregroundStyle(Estilo.acento)
        }
    }
}

/// Centra los tres semáforos en la barra superior propia. AppKit rehace la barra de título cuando quiere (al cambiar de
/// tamaño o de foco, y también cuando una sección cambia el título o trae una vista de AppKit), así que no se espera a
/// un aviso concreto: se vigilan los propios botones y lo que los contiene, y se corrigen en el mismo fotograma.
struct AjusteSemaforos: NSViewRepresentable {
    let altoBarra: CGFloat

    func makeNSView(context: Context) -> Vista {
        let vista = Vista()
        vista.altoBarra = altoBarra
        return vista
    }

    func updateNSView(_ nsView: Vista, context: Context) {
        nsView.altoBarra = altoBarra
        nsView.aplicar()
    }

    /// Sitio de un semáforo: el primero a 14 pt del borde, uno cada 20 y centrados en la barra. Función pura (pruebas).
    nonisolated static func origen(indice: Int, alto: CGFloat, altoBarra: CGFloat, altoContenedor: CGFloat,
                                   volteado: Bool) -> NSPoint {
        let arriba = (altoBarra - alto) / 2
        return NSPoint(x: 14 + CGFloat(indice) * 20, y: max(0, volteado ? arriba : altoContenedor - arriba - alto))
    }

    final class Vista: NSView {
        var altoBarra: CGFloat = 40
        private var deVentana: [NSObjectProtocol] = []
        private var deMarco: [NSObjectProtocol] = []
        /// Los botones y contenedores que se vigilan ahora: AppKit puede cambiarlos por otros.
        private var vigiladas: [ObjectIdentifier] = []
        private var colocando = false
        private var repasoPendiente = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            deVentana.forEach(NotificationCenter.default.removeObserver)
            deVentana = []
            soltarMarcos()
            guard let window else { return }
            for nombre in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                           NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
                           NSWindow.didResignKeyNotification, NSWindow.didUpdateNotification] {
                deVentana.append(NotificationCenter.default.addObserver(forName: nombre, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.aplicarYRepasar() }
                })
            }
            // La primera vez, la ventana todavía está montando su barra de título.
            aplicarYRepasar()
        }

        /// AppKit coloca los tres botones uno detrás de otro y el de zoom no siempre avisa. Cuando ha acabado, y antes de
        /// que se pinte nada, se vuelve a mirar.
        private func aplicarYRepasar() {
            aplicar()
            guard !repasoPendiente else { return }
            repasoPendiente = true
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated {
                    self?.repasoPendiente = false
                    self?.aplicar()
                }
            }
        }

        private static let tipos: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

        func aplicar() {
            guard !colocando, let window, !window.styleMask.contains(.fullScreen) else { return }
            colocando = true
            defer { colocando = false }
            let botones = Self.tipos.compactMap { window.standardWindowButton($0) }
            for (indice, boton) in botones.enumerated() {
                guard let contenedor = boton.superview else { continue }
                let destino = AjusteSemaforos.origen(indice: indice, alto: boton.frame.height, altoBarra: altoBarra,
                                                     altoContenedor: contenedor.bounds.height, volteado: contenedor.isFlipped)
                if boton.frame.origin != destino { boton.setFrameOrigin(destino) }
            }
            vigilar(botones)
        }

        private func vigilar(_ botones: [NSButton]) {
            var vistas: [NSView] = botones
            // La barra de título y su contenedor: si cambian de alto, los botones se quedan donde no toca sin moverse.
            var padre = botones.first?.superview
            for _ in 0..<2 { if let vista = padre { vistas.append(vista); padre = vista.superview } }
            guard vistas.map(ObjectIdentifier.init) != vigiladas else { return }
            soltarMarcos()
            vigiladas = vistas.map(ObjectIdentifier.init)
            for vista in vistas {
                vista.postsFrameChangedNotifications = true
                deMarco.append(NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification, object: vista, queue: nil
                ) { [weak self] _ in MainActor.assumeIsolated { self?.aplicarYRepasar() } })
            }
        }

        private func soltarMarcos() {
            deMarco.forEach(NotificationCenter.default.removeObserver)
            deMarco = []
            vigiladas = []
        }

        isolated deinit {
            deVentana.forEach(NotificationCenter.default.removeObserver)
            soltarMarcos()
        }
    }
}
