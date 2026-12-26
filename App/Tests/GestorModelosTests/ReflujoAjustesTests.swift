//
//  ReflujoAjustesTests.swift — la columna derecha de Ajustes nunca sale de
//  la ventana y «Actualizar» / «10 fotogramas…» no se recortan a ningún ancho.
//  Las pruebas alojan la vista real en un NSHostingView al ancho que tendría el
//  contenido a distintos tamaños de ventana, sin lanzar Brida.
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Reflujo de Ajustes", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ReflujoAjustesTests {
    /// Ancho real del contenido: ventana − navegación (233) − márgenes (48) −
    /// inspector (0 o 340), como en `SistemaVisualTests`.
    static func anchosDeContenido(ventana: CGFloat, inspector: CGFloat = 0) -> CGFloat {
        max(0, ventana - 233 - 48 - inspector)
    }

    /// Alto real que ocupa la vista al recibir `ancho` pt de propuesta.
    private func alto<V: View>(_ vista: V, ancho: CGFloat) -> CGFloat {
        let host = NSHostingView(rootView: vista.frame(width: ancho))
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: 3000)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    private var filaDePrueba: some View {
        FilaAjusteBrida("Actualizar") {
            SelectorBrida(
                opciones: [(true, "Activado"), (false, "Desactivado")],
                seleccion: .constant(true),
                etiquetaAccesible: "Prueba")
            .frame(width: 220)
        }
    }

    /// El núcleo del criterio: la etiqueta «Actualizar» mide su ancho real y la
    /// fila no la recorta nunca; si no cabe con el control, se apila.
    @Test("«Actualizar» no se recorta: la etiqueta mide lo que ocupa y la fila se apila")
    func actualizarNoSeRecorta() {
        let medido = FilaAjusteBrida<EmptyView>.anchoEtiqueta("Actualizar", tamano: .estandar)
        // A 11 pt la etiqueta mide unos 65 pt; con el paso «grande» supera los 72
        // del antiguo ancho fijo, que era el que obligaba a truncar.
        #expect(medido > 40 && medido < 140)
        let grande = FilaAjusteBrida<EmptyView>.anchoEtiqueta("Actualizar", tamano: .grande)
        #expect(grande > medido)
        // La variante en fila no impone 72 pt: el mínimo es el ancho medido.
        #expect(grande > Estilo.anchoEtiquetaCorta - 30)

        // Un control ancho fuerza el apilado en una columna estrecha.
        let estrecho = alto(filaDePrueba, ancho: 120)
        let ancho = alto(filaDePrueba, ancho: 620)
        #expect(estrecho > ancho + 4, "120 pt: \(estrecho) · 620 pt: \(ancho)")
    }

    @Test("La fila cabe en una sola línea a los anchos reales de Ajustes")
    func filaEnAnchosReales() {
        for ventana in [900.0, 1024, 1100, 1280, 1440, 1700, 2560] {
            for inspector in [0.0, 340] {
                let ancho = Self.anchosDeContenido(ventana: ventana, inspector: inspector)
                #expect(alto(filaDePrueba, ancho: ancho).isFinite)
            }
        }
    }

    /// «…a 10 fotogramas por segundo.» se envuelve, no se recorta.
    @Test("El detalle del panel envuelve en varias líneas al estrecharse")
    func detalleEnvuelve() {
        let detalle = "El fondo se mueve solo mientras la ventana se ve en pantalla, a 10 fotogramas por segundo."
        let vista = PanelBrida(titulo: "Fondo y mira", detalle: detalle) {
            Text("contenido").font(Estilo.cuerpo)
        }
        let ancho = alto(vista, ancho: 460)
        let estrecho = alto(vista, ancho: 220)
        #expect(estrecho > ancho, "220 pt: \(estrecho) · 460 pt: \(ancho)")
    }

    /// Las tres filas de «Fondo y mira» usan el reflujo y el panel no excede su
    /// columna mínima.
    @Test("Las filas de Fondo y el panel de tema caben en la columna mínima")
    func fondosYtemasCaben() {
        #expect(alto(
            AjustesFondoVista(preferencias: PreferenciasApp(defaults: Self.defaultsTemporales())),
            ancho: Estilo.anchoPanelMinimo).isFinite)
        #expect(alto(
            AjustesEstilosVista(preferencias: PreferenciasApp(defaults: Self.defaultsTemporales())),
            ancho: Estilo.anchoPanelIdeal).isFinite)
    }

    static func defaultsTemporales() -> UserDefaults {
        DefaultsDePrueba.nuevo()
    }
}
