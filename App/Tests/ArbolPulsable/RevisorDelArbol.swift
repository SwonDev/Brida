//
//  RevisorDelArbol.swift — si VoiceOver encuentra y nombra todo lo que se puede pulsar
//
//  Lo que se pulsa se cuenta por dos caminos: el recorrido de Tab y el árbol de accesibilidad. Un botón que su
//  contenedor se ha tragado no está en el árbol, así que mirar solo el árbol no lo echaría en falta: queda una parada de
//  Tab sin nadie que la anuncie. Lo usan las pruebas de la app y las de la barra de menús.
//

import AppKit
import SwiftUI

@MainActor
public final class RevisorDelArbol {
    private final class VentanaActiva: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    public struct Nodo {
        public let rol: String
        public let nombre: String
        public let marco: CGRect
        public let activo: Bool
        public let esDesplazamiento: Bool
    }

    private let ventana: NSWindow
    private let raiz: NSView
    private let declararCliente: @MainActor (Bool) -> Void
    private let argumentosPrevios: [String: Any]

    /// `declararCliente` avisa a la app de que hay un lector de pantalla: sin él, SwiftUI no construye el árbol.
    public init(_ vista: some View, ancho: CGFloat, alto: CGFloat, declararCliente: @escaping @MainActor (Bool) -> Void) {
        self.declararCliente = declararCliente
        _ = NSApplication.shared
        // Tab recorre también los botones, sea cual sea el ajuste de este Mac. Solo para este proceso.
        argumentosPrevios = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(argumentosPrevios.merging(["AppleKeyboardUIMode": 2]) { $1 },
                                                forName: UserDefaults.argumentDomain)
        declararCliente(true)
        raiz = NSHostingView(rootView: vista.frame(width: ancho, height: alto, alignment: .topLeading))
        raiz.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        ventana = VentanaActiva(contentRect: NSRect(x: -30_000, y: -30_000, width: ancho, height: alto),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = raiz
        ventana.orderBack(nil)
    }

    public func cerrar() {
        ventana.contentView = nil
        ventana.close()
        declararCliente(false)
        UserDefaults.standard.setVolatileDomain(argumentosPrevios, forName: UserDefaults.argumentDomain)
    }

    public func asentar(_ ms: Int = 300) async {
        for _ in 0..<max(1, ms / 50) {
            raiz.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
        }
        ventana.recalculateKeyViewLoop()
    }

    // MARK: - Los dos caminos

    /// Lo que se ofrece a VoiceOver y se puede pulsar, escribir o mover.
    public static let roles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXLink", "AXSlider", "AXTextField",
        "AXTextArea", "AXComboBox", "AXDisclosureTriangle", "AXIncrementor", "AXSwitch",
    ]

    public func nodos() -> [Nodo] {
        var salida: [Nodo] = []
        var vistos: Set<ObjectIdentifier> = []
        func recorrer(_ nodo: NSObject, _ hondo: Int, _ enBarraDesplazamiento: Bool) {
            guard hondo < 60, vistos.insert(ObjectIdentifier(nodo)).inserted else { return }
            let rol = Self.texto(nodo, "accessibilityRole") ?? ""
            let barra = enBarraDesplazamiento || rol == "AXScrollBar"
            if let marco = marco(nodo) {
                let nombre = ["accessibilityLabel", "accessibilityTitle", "accessibilityPlaceholderValue"]
                    .lazy.compactMap { Self.texto(nodo, $0) }.first { !$0.isEmpty } ?? ""
                salida.append(Nodo(rol: rol, nombre: nombre, marco: marco,
                                   activo: Self.valor(nodo, "accessibilityEnabled") as? Bool ?? true,
                                   esDesplazamiento: barra))
            }
            (Self.valor(nodo, "accessibilityChildren") as? [NSObject] ?? []).forEach { recorrer($0, hondo + 1, barra) }
        }
        recorrer(raiz, 0, false)
        return salida
    }

    /// Las paradas de Tab, con su sitio en la ventana.
    public func paradas() -> [CGRect] {
        var salida: [CGRect] = []
        var vistas: Set<ObjectIdentifier> = []
        var cursor = raiz.nextKeyView
        while let vista = cursor, vistas.count < 2_000, vistas.insert(ObjectIdentifier(vista)).inserted {
            let marco = vista.convert(vista.bounds, to: raiz)
            // El contenedor entero también está en el recorrido; no es un control.
            if vista.acceptsFirstResponder, !vista.isHiddenOrHasHiddenAncestor, marco.width > 1, marco.height > 1,
               marco.width < raiz.bounds.width - 1 || marco.height < raiz.bounds.height - 1 {
                salida.append(marco)
            }
            cursor = vista.nextKeyView
        }
        return salida
    }

    /// Qué se puede pulsar y VoiceOver no nombra o no encuentra.
    public func fallos() -> [String] {
        // Recorrer el árbol de accesibilidad fuerza a LazyVStack a actualizar su alto y sus filas;
        // si cambian las paradas de Tab, se vuelven a leer los nodos AX tras recolocar para comparar el mismo estado.
        let paradasAntes = paradas()
        let nodosIniciales = nodos()
        raiz.layoutSubtreeIfNeeded()
        ventana.recalculateKeyViewLoop()
        let paradasActuales = paradas()
        let nodos = paradasActuales == paradasAntes ? nodosIniciales : nodos()
        // Las flechas o la pista de una barra de desplazamiento de macOS (AXScrollBar) no son botones propios sin nombre.
        var salida = nodos.filter { !$0.esDesplazamiento && Self.roles.contains($0.rol) && $0.nombre.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { "sin nombre [\($0.rol)] \($0.marco.integral)" }
        let conNombre = nodos.filter { !$0.nombre.isEmpty }
        for parada in paradasActuales where !conNombre.contains(where: { Self.coinciden($0.marco, parada) }) {
            let cerca = conNombre.filter { $0.marco.intersects(parada) }.min { $0.marco.width * $0.marco.height < $1.marco.width * $1.marco.height }
            salida.append("no se alcanza \(parada.integral), dentro de «\(cerca?.nombre.prefix(80) ?? "nada con nombre")»")
        }
        return salida
    }

    /// El mismo control visto por los dos caminos: sus marcos se solapan casi del todo.
    static func coinciden(_ a: CGRect, _ b: CGRect) -> Bool {
        let cruce = a.intersection(b)
        guard !cruce.isNull else { return false }
        let comun = cruce.width * cruce.height
        return comun >= 0.6 * (a.width * a.height + b.width * b.height - comun)
    }

    // MARK: - AppKit

    private static func valor(_ nodo: NSObject, _ clave: String) -> Any? {
        nodo.responds(to: NSSelectorFromString(clave)) ? nodo.value(forKey: clave) : nil
    }

    private static func texto(_ nodo: NSObject, _ clave: String) -> String? {
        guard let crudo = valor(nodo, clave) else { return nil }
        if let texto = crudo as? String { return texto }
        return (crudo as? NSAttributedString)?.string
    }

    private func marco(_ nodo: NSObject) -> CGRect? {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard nodo.responds(to: selector), let metodo = class_getInstanceMethod(type(of: nodo), selector) else { return nil }
        typealias Funcion = @convention(c) (AnyObject, Selector) -> NSRect
        let enPantalla = unsafeBitCast(method_getImplementation(metodo), to: Funcion.self)(nodo, selector)
        guard enPantalla.width > 0, enPantalla.height > 0, enPantalla.origin.x.isFinite, enPantalla.origin.y.isFinite else { return nil }
        return raiz.convert(ventana.convertFromScreen(enPantalla), from: nil)
    }
}
