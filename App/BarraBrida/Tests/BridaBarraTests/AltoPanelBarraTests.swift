//
//  AltoPanelBarraTests.swift — el panel mide lo que su contenido y cambia con él
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

@Suite("El alto del panel de la barra", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AltoPanelBarraTests {
    /// La ventana de la barra como la monta su delegado: se ajusta al abrir y cada vez que el panel avisa de un cambio.
    @MainActor
    final class VentanaDePrueba {
        let panel = NSPanel(contentRect: NSRect(x: -30_000, y: -30_000, width: DisenoBarra.anchoPanel, height: DisenoBarra.altoMaximo),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        private let hosting: NSHostingController<AnyView>
        private let visible: CGFloat
        private(set) var altos: [CGFloat] = []
        private let medidor = AltoPanelBarra()

        init(_ vm: BarraVM, visible: CGFloat = 1_400) {
            self.visible = visible
            let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
            hosting = NSHostingController(rootView: AnyView(PanelBarra(vm: vm).environment(idioma).environment(\.locale, idioma.locale)))
            panel.isReleasedWhenClosed = false
            panel.contentViewController = hosting
            vm.alCambiarPanel = { [weak self] in self?.ajustar() }
        }

        func ajustar() {
            medidor.ajustar(hosting.view, visible: visible) { [weak self] alto in
                guard let self else { return }
                panel.setFrame(NSRect(x: -30_000, y: -30_000, width: DisenoBarra.anchoPanel, height: alto), display: true)
                if altos.last != alto { altos.append(alto) }
            }
        }

        func abrir() { ajustar(); panel.orderBack(nil) }
        func cerrar() { panel.contentViewController = nil; panel.close() }

        func reposar() async throws {
            for _ in 0..<12 { try await Task.sleep(for: .milliseconds(20)) }
        }

        /// Lo que pide el contenido ya asentado, en puntos enteros como lo aplica el panel.
        var pedido: CGFloat { hosting.view.layoutSubtreeIfNeeded(); return hosting.view.fittingSize.height.rounded(.up) }
    }

    @Test("Al abrir, desplegar, plegar y preguntar cambia una sola vez, y mide lo que su contenido")
    func mideSuContenido() async throws {
        LetrasDePrueba.registrar()
        // El de fábrica, y no el de la Brida de quien pasa las pruebas: cada letra tiene su alto.
        AspectoBarra.compartido.aplicar(AspectoBrida(tema: .deFabrica))
        let (vm, prueba) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        let ventana = VentanaDePrueba(vm)
        defer { ventana.cerrar() }
        ventana.abrir()
        try await ventana.reposar()
        let alAbrir = ventana.panel.frame.height
        #expect(ventana.altos == [ventana.pedido], "ni hueco ni saltos: \(ventana.altos)")
        vm.alternarSeccion("mas", todas: false)
        try await ventana.reposar()
        let desplegado = ventana.panel.frame.height
        #expect(desplegado > alAbrir + 100 && desplegado == ventana.pedido)
        vm.alternarSeccion("mas", todas: false)
        try await ventana.reposar()
        vm.solicitar(.liberarTodo)
        try await ventana.reposar()
        let pregunta = ventana.panel.frame.height
        #expect(pregunta < alAbrir / 2 && pregunta == ventana.pedido)
        vm.cancelarConfirmacion()
        try await ventana.reposar()
        #expect(ventana.altos == [alAbrir, desplegado, alAbrir, pregunta, alAbrir], "\(ventana.altos)")
    }

    @Test("En una pantalla pequeña no se sale: lo que no cabe se desplaza")
    func topeDeLaPantalla() async throws {
        LetrasDePrueba.registrar()
        AspectoBarra.compartido.aplicar(AspectoBrida(tema: .deFabrica))
        let (vm, prueba) = try await CapturasPanelBarraTests.vistaDeUnVistazo()
        defer { prueba.limpiar() }
        vm.establecerSeccion("mas", abierta: true)
        let ventana = VentanaDePrueba(vm, visible: 700)
        defer { ventana.cerrar() }
        ventana.abrir()
        try await ventana.reposar()
        #expect(ventana.altos == [700 - DisenoBarra.margenPanelPantalla])
    }
}
