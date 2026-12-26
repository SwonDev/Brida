//
//  ArrastreFueraBrida.swift — arrastrar varios archivos reales fuera de Brida
//
//  SwiftUI entrega un solo `NSItemProvider` por gesto con `.onDrag`, y las
//  representaciones `Transferable` no llegan al Finder con el archivo en
//  sitio. Para que arrastrar una selección cree N archivos con su UTI real
//  (`public.file-url`, que el sistema resuelve por la extensión), el arrastre
//  se inicia aquí con una sesión de AppKit sobre el mismo gesto: un monitor
//  local solo consume los eventos de arrastre cuando el botón pulsado empezó
//  dentro de una tarjeta registrada. Un clic normal no se toca.
//

import AppKit
import Foundation
import SwiftUI

/// Qué tarjetas de una superficie se pueden arrastrar y qué archivos lleva
/// cada una. Lo comparten la Galería y el Inventario.
@MainActor
protocol SuperficieArrastreBrida: AnyObject {
    /// Marcos de las tarjetas en coordenadas de ventana (origen arriba a la
    /// izquierda, como SwiftUI). Se miden al pulsar: apuntarlos al moverse costaba
    /// una medida por tarjeta en cada fotograma del desplazamiento.
    var marcos: [String: () -> CGRect] { get }
    /// Archivos que viajan al arrastrar la tarjeta con este id.
    func archivos(para id: String) -> [URL]
}

/// Monitor único del gesto de arrastre. El clic sigue siendo de SwiftUI; solo
/// el movimiento con el botón pulsado, empezando sobre una tarjeta, se
/// convierte en un arrastre de archivos con todos los elementos elegidos.
@MainActor
final class ArrastreFueraBrida: NSObject, NSDraggingSource {
    static let compartido = ArrastreFueraBrida()

    private var superficieGaleria: (any SuperficieArrastreBrida)?
    private var superficieInventario: (any SuperficieArrastreBrida)?
    private var monitorBajada: Any?
    private var monitorArrastre: Any?
    private var monitorSubida: Any?
    private var origen: CGPoint?
    private var tarjetaOrigen: String?
    private var superficieOrigen: (any SuperficieArrastreBrida)?
    private var yaArrastrando = false

    func instalar(galeria: any SuperficieArrastreBrida,
                  inventario: any SuperficieArrastreBrida) {
        superficieGaleria = galeria
        superficieInventario = inventario
        guard monitorBajada == nil else { return }
        monitorBajada = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] evento in
            MainActor.assumeIsolated { self?.alBajar(evento) }
            return evento
        }
        monitorArrastre = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { evento in
            let consumido = MainActor.assumeIsolated {
                ArrastreFueraBrida.compartido.alArrastrar(evento)
            }
            return consumido ? nil : evento
        }
        monitorSubida = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] evento in
            MainActor.assumeIsolated { self?.reiniciar() }
            return evento
        }
    }

    func quitar() {
        for monitor in [monitorBajada, monitorArrastre, monitorSubida].compactMap({ $0 }) {
            NSEvent.removeMonitor(monitor)
        }
        monitorBajada = nil
        monitorArrastre = nil
        monitorSubida = nil
        reiniciar()
    }

    private func reiniciar() {
        origen = nil
        tarjetaOrigen = nil
        superficieOrigen = nil
        yaArrastrando = false
    }

    private func alBajar(_ evento: NSEvent) {
        reiniciar()
        origen = NSEvent.mouseLocation
        guard let ventana = evento.window ?? NSApp.keyWindow else { return }
        for superficie in [superficieGaleria, superficieInventario].compactMap({ $0 }) {
            if let id = tarjeta(en: NSEvent.mouseLocation, ventana: ventana, superficie: superficie) {
                tarjetaOrigen = id
                superficieOrigen = superficie
                return
            }
        }
    }

    /// Devuelve true si el evento se convierte en arrastre de archivos (y debe
    /// consumirse); false deja el gesto a SwiftUI.
    private func alArrastrar(_ evento: NSEvent) -> Bool {
        guard !yaArrastrando, let origen, let tarjeta = tarjetaOrigen,
              let superficie = superficieOrigen else { return false }
        let actual = NSEvent.mouseLocation
        let dx = actual.x - origen.x
        let dy = actual.y - origen.y
        guard dx * dx + dy * dy > 16 else { return false }
        guard let ventana = evento.window ?? NSApp.keyWindow else { return false }
        let urls = archivosDeArrastre(tarjeta: tarjeta, superficie: superficie)
        guard !urls.isEmpty, let vista = ventana.contentView else { reiniciar(); return false }
        yaArrastrando = true
        let local = vista.convert(evento.locationInWindow, from: nil)
        let items = urls.prefix(ClasificadorSoltarBrida.maximoElementos).enumerated().map { indice, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let lado: CGFloat = 48
            let desplazamiento = CGFloat(indice) * 12
            item.setDraggingFrame(
                CGRect(x: local.x - lado / 2 + desplazamiento,
                       y: local.y - lado / 2 - desplazamiento,
                       width: lado, height: lado),
                contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        vista.beginDraggingSession(with: items, event: evento, source: self)
        return true
    }

    /// Si la tarjeta pulsada está en la selección, viaja la selección; si no,
    /// solo esa tarjeta, como en Finder.
    private func archivosDeArrastre(tarjeta: String,
                                   superficie: any SuperficieArrastreBrida) -> [URL] {
        if let galeria = superficie as? RegistroArrastreGaleria {
            let ids = galeria.seleccion.contains(tarjeta) ? galeria.seleccion : [tarjeta]
            return galeria.archivos(para: ids)
        }
        return superficie.archivos(para: tarjeta)
    }

    /// Tarjeta bajo un punto de pantalla. Los marcos se guardan en coordenadas
    /// de ventana con el origen arriba a la izquierda.
    private func tarjeta(en pantalla: CGPoint, ventana: NSWindow,
                         superficie: any SuperficieArrastreBrida) -> String? {
        let local = CGPoint(x: pantalla.x - ventana.frame.minX,
                            y: ventana.frame.maxY - pantalla.y)
        for (id, marco) in superficie.marcos where marco().contains(local) {
            return id
        }
        return nil
    }

    // MARK: - NSDraggingSource

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : .generic
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
}

/// Deja a mano el marco de una tarjeta para que el monitor sepa dónde empieza el
/// arrastre. No se lee hasta que se pulsa y no añade capas visibles.
struct MarcoArrastreBrida: ViewModifier {
    let id: String
    let registrar: (String, @escaping () -> CGRect) -> Void
    let olvidar: (String) -> Void

    func body(content: Content) -> some View {
        content.background {
            GeometryReader { espacio in
                Color.clear
                    .alCambiarDeDato(id, poner: { registrar($0) { espacio.frame(in: .global) } }, quitar: olvidar)
            }
        }
    }
}

extension View {
    func marcoArrastreBrida(_ id: String,
                            registrar: @escaping (String, @escaping () -> CGRect) -> Void,
                            olvidar: @escaping (String) -> Void) -> some View {
        modifier(MarcoArrastreBrida(id: id, registrar: registrar, olvidar: olvidar))
    }
}
