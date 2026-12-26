import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GestorModelos

/// Una vista en una ventana que nunca llega a la pantalla, con sus botones al alcance de la prueba
/// por la etiqueta que lee VoiceOver.
@MainActor
final class VistaPulsable {
    private let ventana: NSWindow
    private let raiz: NSView

    init(_ vista: some View, ancho: CGFloat = 900, alto: CGFloat = 4_000) {
        FichaOffscreenCapturasTests.declararClienteAccesibilidad(true)
        raiz = NSHostingView(rootView: vista.frame(width: ancho, height: alto, alignment: .topLeading))
        ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: ancho, height: alto),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = raiz
        ventana.orderBack(nil)
        raiz.layoutSubtreeIfNeeded()
    }

    func cerrar() {
        ventana.contentView = nil
        ventana.close()
        FichaOffscreenCapturasTests.declararClienteAccesibilidad(false)
    }

    private var nodos: [NSObject] {
        raiz.layoutSubtreeIfNeeded()
        return FichaOffscreenCapturasTests.descendientes(raiz)
    }

    var textos: [String] {
        nodos.flatMap { nodo in
            ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap {
                FichaOffscreenCapturasTests.textoAccesible(nodo, $0)
            }
        }.filter { !$0.isEmpty }
    }

    func pulsar(_ etiqueta: String) async throws {
        var boton: NSObject?
        try await esperar("botón «\(etiqueta)»") {
            boton = self.nodos.first {
                FichaOffscreenCapturasTests.textoAccesible($0, "accessibilityLabel") == etiqueta
                    && $0.responds(to: NSSelectorFromString("accessibilityPerformPress"))
            }
            return boton != nil
        }
        _ = try #require(boton).perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    /// Los campos de texto a la vista, por lo que tienen escrito.
    private var campos: [NSTextField] {
        func buscar(_ vista: NSView) -> [NSTextField] { ((vista as? NSTextField).map { [$0] } ?? []) + vista.subviews.flatMap(buscar) }
        raiz.layoutSubtreeIfNeeded()
        return buscar(raiz).filter(\.isEditable)
    }

    func hayCampo(con texto: String) -> Bool { campos.contains { $0.stringValue == texto } }

    /// Añade letras al final de un campo, como al teclearlas.
    func escribir(_ letras: String, enCampoCon texto: String) async throws {
        try await esperar("campo con «\(texto)»") { self.hayCampo(con: texto) }
        let campo = try #require(campos.first { $0.stringValue == texto })
        ventana.makeFirstResponder(campo)
        let editor = try #require(campo.currentEditor() as? NSTextView)
        editor.insertText(letras, replacementRange: NSRange(location: (texto as NSString).length, length: 0))
    }

    func esperar(_ que: String, _ condicion: () -> Bool) async throws {
        let limite = ContinuousClock.now + .seconds(300)
        while !condicion() {
            guard ContinuousClock.now < limite else {
                Issue.record("No llega \(que); se anuncian: \(textos)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Lo que se ve, en PNG. Sirve para mirar un estado al que solo se llega pulsando.
    func fotografiar(oscuro: Bool, en destino: URL) async throws {
        ventana.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
        try await Task.sleep(for: .milliseconds(400))
        raiz.layoutSubtreeIfNeeded()
        let mapa = try #require(raiz.bitmapImageRepForCachingDisplay(in: raiz.bounds))
        raiz.cacheDisplay(in: raiz.bounds, to: mapa)
        try #require(mapa.representation(using: .png, properties: [:])).write(to: destino)
    }

    /// Hay un botón con esa etiqueta a la vista.
    func ofrece(_ etiqueta: String) -> Bool {
        nodos.contains {
            FichaOffscreenCapturasTests.textoAccesible($0, "accessibilityLabel") == etiqueta
                && $0.responds(to: NSSelectorFromString("accessibilityPerformPress"))
        }
    }
}

/// La vista con la capa de hojas y diálogos encima, como en la ventana de Brida.
@MainActor
func conCapasDePrueba(_ vista: some View) -> some View {
    ZStack {
        vista
        CapaSuperposiciones()
    }
    .environment(SuperposicionesBrida(pilaDeshacer: PilaDeshacer()))
    .environment(\.reducirMovimientoBrida, true)
}
