//
//  SelectorZona.swift — marcar con el ratón una zona de cualquier pantalla
//
//  Una ventana transparente por pantalla, sin activar Brida, para que la app de antes siga delante. Al soltar, las
//  ventanas se apartan y la zona se devuelve en coordenadas globales de Core Graphics, que sirven en varios monitores.
//

import AppKit
import CoreGraphics
import SwiftUI

@MainActor
protocol SelectorZona: AnyObject {
    /// Muestra el selector. `alTerminar` recibe la zona marcada, o `nil` si se cancela.
    func elegir(instruccion: String, alTerminar: @escaping @MainActor (CGRect?) -> Void)
    /// Aparta el selector sin avisar. Se usa al apagar la utilidad o cerrar la barra.
    func cancelar()
}

enum GeometriaZona {
    /// Lado mínimo, en puntos, para que un clic suelto no cuente como zona.
    static let ladoMinimo: CGFloat = 6

    static func seleccion(desde inicio: CGPoint, hasta fin: CGPoint, en tamano: CGSize) -> CGRect {
        let x0 = max(0, min(tamano.width, inicio.x)), x1 = max(0, min(tamano.width, fin.x))
        let y0 = max(0, min(tamano.height, inicio.y)), y1 = max(0, min(tamano.height, fin.y))
        return CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    }

    /// De la ventana de una pantalla (origen arriba a la izquierda) a las coordenadas globales que pide Core Graphics.
    static func enPantalla(local: CGRect, tamanoPantalla: CGSize, marcoCG: CGRect) -> CGRect {
        let escalaX = tamanoPantalla.width > 0 ? marcoCG.width / tamanoPantalla.width : 1
        let escalaY = tamanoPantalla.height > 0 ? marcoCG.height / tamanoPantalla.height : 1
        return CGRect(x: marcoCG.minX + local.minX * escalaX, y: marcoCG.minY + local.minY * escalaY,
                      width: local.width * escalaX, height: local.height * escalaY)
    }

    static func marcoCG(_ pantalla: NSScreen) -> CGRect {
        if let numero = pantalla.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return CGDisplayBounds(CGDirectDisplayID(numero.uint32Value))
        }
        return pantalla.frame
    }
}

private final class VentanaSeleccionZona: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class VistaSeleccionZona: NSView {
    let instruccion: String
    let marcoCG: CGRect
    var alTerminar: @MainActor (CGRect?) -> Void
    private var inicio: CGPoint?
    private var fin: CGPoint = .zero
    private var cerrada = false

    init(frame: NSRect, instruccion: String, marcoCG: CGRect, alTerminar: @escaping @MainActor (CGRect?) -> Void) {
        self.instruccion = instruccion
        self.marcoCG = marcoCG
        self.alTerminar = alTerminar
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var seleccion: CGRect? {
        guard let inicio else { return nil }
        let rect = GeometriaZona.seleccion(desde: inicio, hasta: fin, en: bounds.size)
        return rect.width > 0 || rect.height > 0 ? rect : nil
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let punto = convert(event.locationInWindow, from: nil)
        inicio = punto
        fin = punto
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard inicio != nil else { return }
        fin = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let inicio else { return }
        fin = convert(event.locationInWindow, from: nil)
        let rect = GeometriaZona.seleccion(desde: inicio, hasta: fin, en: bounds.size)
        if rect.width >= GeometriaZona.ladoMinimo, rect.height >= GeometriaZona.ladoMinimo {
            terminar(GeometriaZona.enPantalla(local: rect, tamanoPantalla: bounds.size, marcoCG: marcoCG))
        } else {
            terminar(nil)
        }
    }

    override func rightMouseDown(with event: NSEvent) { terminar(nil) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { terminar(nil) } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { terminar(nil) }

    private func terminar(_ rect: CGRect?) {
        guard !cerrada else { return }
        cerrada = true
        alTerminar(rect)
    }

    override func draw(_ rect: NSRect) {
        NSColor.black.withAlphaComponent(0.36).setFill()
        if let seleccion, seleccion.width > 0, seleccion.height > 0 {
            NSRect(x: 0, y: 0, width: bounds.width, height: seleccion.minY).fill()
            NSRect(x: 0, y: seleccion.maxY, width: bounds.width, height: max(0, bounds.height - seleccion.maxY)).fill()
            NSRect(x: 0, y: seleccion.minY, width: seleccion.minX, height: seleccion.height).fill()
            NSRect(x: seleccion.maxX, y: seleccion.minY, width: max(0, bounds.width - seleccion.maxX), height: seleccion.height).fill()
            let borde = NSBezierPath(rect: seleccion.insetBy(dx: 1, dy: 1))
            borde.lineWidth = 2
            NSColor.barra(DisenoBarra.acento, en: effectiveAppearance).setStroke()
            borde.stroke()
        } else {
            bounds.fill()
        }
        let atributos: [NSAttributedString.Key: Any] = [.font: fuente(13), .foregroundColor: NSColor.white]
        let texto = NSAttributedString(string: instruccion, attributes: atributos)
        let medida = texto.size()
        let relleno = NSSize(width: 14, height: 9)
        let franja = NSRect(x: (bounds.width - medida.width) / 2 - relleno.width, y: 28,
                              width: medida.width + relleno.width * 2, height: medida.height + relleno.height * 2)
        NSColor(white: 0.08, alpha: 0.9).setFill()
        franja.fill()
        texto.draw(at: NSPoint(x: franja.minX + relleno.width, y: franja.minY + relleno.height))
    }

    private func fuente(_ tamano: CGFloat) -> NSFont {
        let puntos = AspectoBarra.compartido.tamano.puntos(base: tamano)
        return NSFont(name: "Inter-Regular", size: puntos) ?? NSFont.systemFont(ofSize: puntos)
    }
}

private extension NSColor {
    static func barra(_ color: Color, en apariencia: NSAppearance) -> NSColor {
        var resuelto = NSColor.white
        apariencia.performAsCurrentDrawingAppearance { resuelto = NSColor(color) }
        return resuelto
    }
}

@MainActor
final class SelectorZonaSistema: SelectorZona {
    private var ventanas: [NSPanel] = []
    private var alTerminar: (@MainActor (CGRect?) -> Void)?
    private var pendiente: Task<Void, Never>?
    private var observadores: [NSObjectProtocol] = []

    func elegir(instruccion: String, alTerminar: @escaping @MainActor (CGRect?) -> Void) {
        cancelar()
        self.alTerminar = alTerminar
        let pantallas = NSScreen.screens
        guard !pantallas.isEmpty else { return avisar(nil) }
        for pantalla in pantallas {
            let ventana = VentanaSeleccionZona(contentRect: pantalla.frame, styleMask: [.borderless, .nonactivatingPanel],
                                               backing: .buffered, defer: false)
            ventana.level = .screenSaver
            ventana.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            ventana.isOpaque = false
            ventana.backgroundColor = .clear
            ventana.hasShadow = false
            ventana.hidesOnDeactivate = false
            ventana.isReleasedWhenClosed = false
            ventana.animationBehavior = .none
            ventana.becomesKeyOnlyIfNeeded = false
            let vista = VistaSeleccionZona(frame: NSRect(origin: .zero, size: pantalla.frame.size), instruccion: instruccion,
                                           marcoCG: GeometriaZona.marcoCG(pantalla)) { [weak self] rect in
                self?.avisar(rect)
            }
            ventana.contentView = vista
            ventana.initialFirstResponder = vista
            ventana.setFrame(pantalla.frame, display: true)
            ventanas.append(ventana)
        }
        let raton = NSEvent.mouseLocation
        let bajoRaton = pantallas.first { NSMouseInRect(raton, $0.frame, false) } ?? NSScreen.main
        for ventana in ventanas { ventana.orderFrontRegardless() }
        let clave = ventanas.first { $0.screen === bajoRaton } ?? ventanas.first
        clave?.makeKey()
        vigilar(clave)
    }

    /// El panel de Brida devuelve el foco a la app de antes justo al empezar, y macOS le da el teclado: sin recuperarlo,
    /// Escape sería para ella. Y si cambian las pantallas, las ventanas ya no las tapan bien.
    private func vigilar(_ clave: NSPanel?) {
        let centro = NotificationCenter.default
        observadores = [
            centro.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self, weak clave] _ in
                Task { @MainActor in
                    guard let self, let clave, self.ventanas.contains(clave), !self.ventanas.contains(where: \.isKeyWindow) else { return }
                    clave.makeKey()
                }
            },
            centro.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.avisar(nil) }
            },
        ]
    }

    func cancelar() {
        pendiente?.cancel()
        pendiente = nil
        alTerminar = nil
        cerrarVentanas()
    }

    private func avisar(_ rect: CGRect?) {
        guard let aviso = alTerminar else { return }
        alTerminar = nil
        cerrarVentanas()
        guard rect != nil else { return aviso(nil) }
        // La ventana tiene que desaparecer del compositor antes de capturar: si no, saldría en la imagen.
        pendiente = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            aviso(rect)
        }
    }

    private func cerrarVentanas() {
        observadores.forEach(NotificationCenter.default.removeObserver)
        observadores = []
        let cerradas = ventanas
        ventanas = []
        for ventana in cerradas { ventana.orderOut(nil) }
    }
}
