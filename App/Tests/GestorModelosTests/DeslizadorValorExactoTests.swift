// portabilidad: fixture sintético — valores inventados para el deslizador
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Deslizador con valor exacto", .estadoCompartidoEnSerie)
struct DeslizadorValorExactoTests {
    @Test("Acepta fracción con punto o coma, porcentaje y los extremos", arguments: [
        ("0.35", 0.35), ("0,35", 0.35), ("35 %", 0.35), ("35%", 0.35),
        ("1", 1.0), ("1,0", 1.0), ("100 %", 1.0), ("0", 0.0), ("0 %", 0.0),
        ("0,5", 0.5), (" 1 ", 1.0), (",5", 0.5), ("1,5 %", 0.015), ("０．３５", 0.35), ("35％", 0.35),
    ])
    func interpreta(texto: String, esperado: Double) {
        let valor = try! #require(ValorExactoDeslizadorBrida.interpretar(texto))
        #expect(abs(valor - esperado) < 0.0001)
    }

    @Test("Rechaza lo que no es un valor entre 0 y 1 o 0 y 100 %", arguments: [
        "", "  ", "abc", "-1", "150", "150 %", "0,35x", "NaN", "1,5", "35", "3 5", "35%%", "%", "1.5.2", "0,",
    ])
    func rechaza(texto: String) {
        #expect(ValorExactoDeslizadorBrida.interpretar(texto) == nil)
    }

    @Test("El texto usa el separador decimal del idioma")
    func formatoSegunIdioma() {
        #expect(ValorExactoDeslizadorBrida.texto(0.35, locale: Locale(identifier: "es_ES")) == "0,35")
        #expect(ValorExactoDeslizadorBrida.texto(0.35, locale: Locale(identifier: "en_US")) == "0.35")
    }

    @MainActor
    @Test("El campo exacto dice de qué deslizador es, avisa de lo inválido y Escape descarta")
    func campoExactoComprobaciones() throws {
        let montaje = MontajeDeslizadorPrueba()
        defer { montaje.cerrar() }
        let campo = try #require(montaje.campo())
        // VoiceOver anuncia el campo por el nodo accesible del árbol, no por la vista AppKit interna.
        let etiqueta = "Opacidad, \(TextosZona02d.t("control.valor-exacto"))"
        #expect(montaje.esperar { montaje.textos().contains(etiqueta) },
                "la etiqueta accesible debe nombrar el deslizador: \(montaje.textos())")

        montaje.ventana.makeFirstResponder(campo)
        #expect(montaje.esperar { campo.currentEditor() != nil }, "el campo debe tomar el foco")
        let editor = try #require(campo.currentEditor() as? NSTextView)

        // Una entrada inválida no revierte callada: la deja escrita y enseña el aviso.
        editor.selectAll(nil)
        editor.insertText("1,5", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        montaje.asentar()
        montaje.teclear(36, "\r")
        let aviso = TextosZona02d.t("control.valor-exacto-invalido")
        #expect(montaje.esperar { montaje.textos().contains(aviso) }, "debe verse el aviso de valor inválido")
        #expect(montaje.modelo.valor == 0.35, "lo inválido no cambia el valor")
        #expect(montaje.esperar { editor.string == "1,5" || campo.stringValue == "1,5" }, "el borrador sigue a la vista para corregirlo")

        // Salir del campo y volver a corregirlo no borra lo escrito.
        montaje.ventana.makeFirstResponder(nil)
        #expect(montaje.esperar { montaje.textos().contains(aviso) && campo.stringValue == "1,5" })
        montaje.ventana.makeFirstResponder(campo)
        #expect(montaje.esperar { campo.currentEditor()?.string == "1,5" }, "lo que no valía sigue ahí para corregirlo")

        // Escape descarta el borrador y quita el aviso.
        montaje.teclear(53, "\u{1b}")
        #expect(montaje.esperar { !montaje.textos().contains(aviso) }, "Escape retira el aviso")
        #expect(montaje.esperar { campo.stringValue == ValorExactoDeslizadorBrida.texto(0.35) })
        #expect(montaje.modelo.valor == 0.35)

        // Retorno aplica un valor válido.
        montaje.ventana.makeFirstResponder(campo)
        #expect(montaje.esperar { campo.currentEditor() != nil })
        let editor2 = try #require(campo.currentEditor() as? NSTextView)
        editor2.selectAll(nil)
        editor2.insertText("1", replacementRange: NSRange(location: 0, length: (editor2.string as NSString).length))
        montaje.asentar()
        montaje.teclear(36, "\r")
        #expect(montaje.esperar { abs(montaje.modelo.valor - 1) < 0.0001 }, "«1» es la fracción 1,0")
        #expect(montaje.esperar { campo.stringValue == ValorExactoDeslizadorBrida.texto(1) })

        // Perder el foco aplica lo escrito si es válido.
        montaje.ventana.makeFirstResponder(campo)
        #expect(montaje.esperar { campo.currentEditor() != nil })
        let editor3 = try #require(campo.currentEditor() as? NSTextView)
        editor3.selectAll(nil)
        editor3.insertText("60 %", replacementRange: NSRange(location: 0, length: (editor3.string as NSString).length))
        montaje.asentar()
        montaje.ventana.makeFirstResponder(nil)
        montaje.asentar()
        #expect(montaje.esperar { abs(montaje.modelo.valor - 0.6) < 0.0001 }, "al salir del campo se aplica 60 %")

        // Mover el carril mientras se escribe deja a la vista el valor nuevo, no lo que se estaba escribiendo.
        montaje.ventana.makeFirstResponder(campo)
        #expect(montaje.esperar { campo.currentEditor() != nil })
        let editor4 = try #require(campo.currentEditor() as? NSTextView)
        editor4.insertText("9", replacementRange: NSRange(location: 0, length: (editor4.string as NSString).length))
        montaje.asentar()
        montaje.modelo.valor = 0.2
        #expect(montaje.esperar { campo.stringValue == ValorExactoDeslizadorBrida.texto(0.2) })
    }
}

@MainActor
@Observable
private final class ModeloDeslizadorPrueba {
    var valor = 0.35
}

@MainActor
private struct VistaDeslizadorPrueba: View {
    var modelo: ModeloDeslizadorPrueba
    var body: some View {
        let _ = modelo.valor
        DeslizadorBrida("Opacidad", valor: Binding(get: { modelo.valor }, set: { modelo.valor = $0 }))
            .frame(width: 340)
    }
}

@MainActor
private final class MontajeDeslizadorPrueba {
    let ventana: NSWindow
    let raiz: NSView
    let modelo = ModeloDeslizadorPrueba()

    init() {
        FichaOffscreenCapturasTests.declararClienteAccesibilidad(true)
        raiz = NSHostingView(rootView: VistaDeslizadorPrueba(modelo: modelo).frame(width: 360, height: 120))
        ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 360, height: 120),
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

    func asentar() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        raiz.layoutSubtreeIfNeeded()
    }

    func esperar(_ condicion: () -> Bool) -> Bool {
        let limite = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < limite {
            if condicion() { return true }
            asentar()
        }
        return condicion()
    }

    func campo() -> NSTextField? {
        Self.buscar(raiz)
    }

    private static func buscar(_ vista: NSView) -> NSTextField? {
        if let campo = vista as? NSTextField, campo.isEditable { return campo }
        for sub in vista.subviews {
            if let encontrado = buscar(sub) { return encontrado }
        }
        return nil
    }

    /// Pulsación real: AppKit la lleva al campo con foco y SwiftUI reparte Retorno y Escape.
    func teclear(_ codigo: UInt16, _ caracter: String) {
        guard let evento = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: ventana.windowNumber, context: nil, characters: caracter,
            charactersIgnoringModifiers: caracter, isARepeat: false, keyCode: codigo) else {
            Issue.record("No se pudo crear la tecla \(codigo)")
            return
        }
        ventana.sendEvent(evento)
        asentar()
    }

    func textos() -> [String] {
        FichaOffscreenCapturasTests.descendientes(raiz).flatMap { nodo in
            [FichaOffscreenCapturasTests.textoAccesible(nodo, "accessibilityLabel"),
             FichaOffscreenCapturasTests.textoAccesible(nodo, "accessibilityValue"),
             FichaOffscreenCapturasTests.textoAccesible(nodo, "accessibilityTitle")]
                .compactMap { $0 }
        }.filter { !$0.isEmpty }
    }
}
