//
//  CampoTextoNativoBridaTests.swift — reconciliación del campo nativo compartido.
//
//  El mismo control sirve a los buscadores y compositores de Inicio, Inventario,
//  Explorador, Galería, Chat y Ajustes. Estas pruebas fijan la decisión que evita
//  perder la última pulsación (o restaurar una letra borrada) cuando el binding
//  de SwiftUI llega una pintura por detrás.
//

import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Campo nativo compartido · reconciliación del texto", .serialized, .estadoCompartidoEnSerie)
struct CampoTextoNativoBridaTests {
    @Test("Un binding atrasado no borra la última pulsación")
    func tecleoNoSePierde() {
        #expect(decidirTextoCampoNativo(texto: "volu", textoAnterior: "volu", valorControl: "volum")
                == .publicarEnBinding("volum"))
    }

    @Test("Un binding atrasado no restaura una letra borrada")
    func borradoNoSeDeshace() {
        #expect(decidirTextoCampoNativo(texto: "volum", textoAnterior: "volum", valorControl: "volu")
                == .publicarEnBinding("volu"))
    }

    @Test("Limpiar o enviar desde la vista se aplica al campo")
    func cambioExternoSeEscribe() {
        #expect(decidirTextoCampoNativo(texto: "", textoAnterior: "hola", valorControl: "hola")
                == .escribirControl(""))
    }

    @Test("Restaurar desde la vista se aplica al campo")
    func restauracionSeEscribe() {
        #expect(decidirTextoCampoNativo(texto: "volumen", textoAnterior: "", valorControl: "volu")
                == .escribirControl("volumen"))
    }

    @Test("Sin cambios no se toca el control")
    func sinCambios() {
        #expect(decidirTextoCampoNativo(texto: "hola", textoAnterior: "hola", valorControl: "hola")
                == .sinCambios)
    }
}

// MARK: - El control real, montado como en Ajustes e Inventario

@MainActor
@Observable
private final class ModeloCampoCompartido {
    var texto = ""
    /// Se incrementa para forzar una pintura cuando la vista (no el campo) cambia el texto.
    var version = 0
}

private struct VistaCampoDeAjustes: View {
    var modelo: ModeloCampoCompartido

    var body: some View {
        // La lectura de `version` registra la dependencia: un cambio externo recompone y el
        // campo recibe el texto nuevo, como al restaurar o limpiar desde la vista.
        let _ = modelo.version
        return CampoTextoNativoBrida(
            texto: Binding(get: { modelo.texto }, set: { modelo.texto = $0 }),
            indicacion: "Buscar en Ajustes",
            identificador: "ajustes-busqueda")
    }
}

@MainActor
@Suite("Campo nativo compartido · el control montado en Ajustes/Inventario", .serialized, .estadoCompartidoEnSerie)
struct CampoCompartidoMontadoTests {
    @Test("Publica el tecleo en el binding y aplica el texto que cambia la vista")
    func tecleoYCambioExterno() throws {
        let modelo = ModeloCampoCompartido()
        let host = NSHostingView(rootView: VistaCampoDeAjustes(modelo: modelo))
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 48)
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 48),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = host
        defer {
            ventana.contentView = nil
            ventana.close()
        }
        ventana.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        let campo = try #require(campoNativo(en: host), "El campo nativo debe montarse")
        #expect(campo.identifier?.rawValue == "ajustes-busqueda")
        #expect(campo.placeholderAttributedString?.string == "Buscar en Ajustes")

        // Tecleo como lo entrega AppKit: el control cambia y avisa a su delegado.
        campo.stringValue = "vol"
        campo.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification,
                                                           object: campo))
        #expect(modelo.texto == "vol", "El tecleo debe llegar al binding")

        // Cambio desde la vista (restaurar, limpiar): updateNSView lo lleva al control.
        modelo.texto = "volumen"
        modelo.version += 1
        let limite = ContinuousClock.now + .seconds(120)
        while campo.stringValue != "volumen", ContinuousClock.now < limite {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            host.layoutSubtreeIfNeeded()
        }
        #expect(campo.stringValue == "volumen", "Un cambio de la vista debe verse en el campo")
        #expect(modelo.texto == "volumen")
    }

    private func campoNativo(en vista: NSView) -> CampoNativoBrida? {
        if let campo = vista as? CampoNativoBrida { return campo }
        for sub in vista.subviews {
            if let encontrado = campoNativo(en: sub) { return encontrado }
        }
        return nil
    }
}
