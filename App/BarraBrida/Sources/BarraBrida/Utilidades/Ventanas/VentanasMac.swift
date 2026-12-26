//
//  VentanasMac.swift — la ventana de otra app, a través de Accesibilidad
//
//  Es la única vía pública para mover una ventana ajena y necesita el permiso de Accesibilidad. Una app colgada no contesta:
//  por eso cada pregunta tiene un tope corto y al primer silencio se deja.
//

import AppKit
import ApplicationServices

@MainActor
protocol VentanaMac: AnyObject {
    /// La misma ventana da la misma clave cada vez que se pide.
    var clave: AnyHashable { get }
    var marco: CGRect? { get }
    var sePuedeMover: Bool { get }
    var sePuedeCambiarDeTamano: Bool { get }
    func poner(_ marco: CGRect)
}

@MainActor
protocol VentanasMac: AnyObject {
    /// La ventana con la que se trabaja en esa app. `nil` si no tiene ninguna o no contesta.
    func activa(de pid: pid_t) -> (any VentanaMac)?
    /// Las zonas libres de cada pantalla, la principal primero.
    var pantallas: [CGRect] { get }
}

@MainActor
final class VentanasAccesibilidad: VentanasMac {
    private static let espera: Float = 0.5

    func activa(de pid: pid_t) -> (any VentanaMac)? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.espera)
        for atributo in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            let (estado, valor) = LecturaAX.leer(app, atributo)
            if let valor, CFGetTypeID(valor) == AXUIElementGetTypeID() {
                let ventana = valor as! AXUIElement
                AXUIElementSetMessagingTimeout(ventana, Self.espera)
                return VentanaAccesibilidad(ventana)
            }
            if estado == .cannotComplete { return nil }
        }
        return nil
    }

    var pantallas: [CGRect] {
        guard let principal = NSScreen.screens.first else { return [] }
        // AppKit mide desde abajo y Accesibilidad desde arriba.
        return NSScreen.screens.map { pantalla in
            let libre = pantalla.visibleFrame
            return CGRect(x: libre.minX, y: principal.frame.maxY - libre.maxY, width: libre.width, height: libre.height)
        }
    }
}

@MainActor
private final class VentanaAccesibilidad: VentanaMac {
    private let elemento: AXUIElement

    init(_ elemento: AXUIElement) { self.elemento = elemento }

    var clave: AnyHashable { AnyHashable(elemento) }

    var marco: CGRect? {
        guard let sitio: CGPoint = LecturaAX.valor(elemento, kAXPositionAttribute, .cgPoint, .zero),
              let tamano: CGSize = LecturaAX.valor(elemento, kAXSizeAttribute, .cgSize, .zero) else { return nil }
        return CGRect(origin: sitio, size: tamano)
    }

    var sePuedeMover: Bool { seCambia(kAXPositionAttribute) }
    var sePuedeCambiarDeTamano: Bool { seCambia(kAXSizeAttribute) }

    private func seCambia(_ atributo: String) -> Bool {
        var si = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(elemento, atributo as CFString, &si) == .success && si.boolValue
    }

    /// Tamaño, sitio y tamaño otra vez: al pasar de pantalla, macOS recorta el primero a lo que cabía en la de antes.
    func poner(_ marco: CGRect) {
        let conTamano = sePuedeCambiarDeTamano
        if conTamano { ponerTamano(marco.size) }
        var sitio = marco.origin
        if let valor = AXValueCreate(.cgPoint, &sitio) { AXUIElementSetAttributeValue(elemento, kAXPositionAttribute as CFString, valor) }
        if conTamano { ponerTamano(marco.size) }
    }

    private func ponerTamano(_ tamano: CGSize) {
        var tamano = tamano
        if let valor = AXValueCreate(.cgSize, &tamano) { AXUIElementSetAttributeValue(elemento, kAXSizeAttribute as CFString, valor) }
    }
}

/// Leer un atributo de Accesibilidad con su tipo.
enum LecturaAX {
    static func leer(_ elemento: AXUIElement, _ atributo: String) -> (AXError, CFTypeRef?) {
        var valor: CFTypeRef?
        let estado = AXUIElementCopyAttributeValue(elemento, atributo as CFString, &valor)
        return (estado, estado == .success ? valor : nil)
    }

    static func valor<T: BitwiseCopyable>(_ elemento: AXUIElement, _ atributo: String, _ tipo: AXValueType, _ vacio: T) -> T? {
        guard let leido = leer(elemento, atributo).1, CFGetTypeID(leido) == AXValueGetTypeID() else { return nil }
        var valor = vacio
        return AXValueGetValue(leido as! AXValue, tipo, &valor) ? valor : nil
    }
}
