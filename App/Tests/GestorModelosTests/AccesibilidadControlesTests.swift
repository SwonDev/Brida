import AppKit
import Accessibility
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Controles y gráficas accesibles", .serialized, .estadoDePruebaPropio)
@MainActor
struct AccesibilidadControlesTests {
    /// Espera acotada a una condición observable: termina en cuanto se cumple.
    @discardableResult
    private func esperarHasta(_ segundos: Double = 2, _ condicion: () -> Bool) async -> Bool {
        let limite = Date.now.addingTimeInterval(segundos)
        while Date.now < limite {
            if condicion() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return condicion()
    }

    @Test("El selector expone un grupo de radio, selección y pulsación en el árbol AX")
    func arbolSelector() throws {
        var seleccion = "Lista"
        let vista = RepresentacionAccesibleSelector(
            etiqueta: "Vista de resultados",
            valor: seleccion,
            opciones: [
                OpcionAccesibleSelector(id: 0, etiqueta: "Rejilla", seleccionada: false,
                                         accion: { seleccion = "Rejilla" }),
                OpcionAccesibleSelector(id: 1, etiqueta: "Lista", seleccionada: true,
                                         accion: { seleccion = "Lista" }),
            ]
        ).crearVista()
        vista.setFrameSize(NSSize(width: 240, height: 32))

        let opciones = try #require(vista.accessibilityChildren() as? [ElementoAccesibleSelector])
        #expect(vista.accessibilityRole() == .radioGroup)
        #expect(vista.accessibilityLabel() == "Vista de resultados")
        #expect(vista.accessibilityValue() as? String == "Lista")
        #expect(opciones.map { $0.accessibilityRole() } == [.radioButton, .radioButton])
        #expect(opciones.map { $0.accessibilityLabel() } == ["Rejilla", "Lista"])
        #expect(opciones.map { $0.isAccessibilitySelected() } == [false, true])
        // AXEnabled y la acción AXPress son lo que VoiceOver necesita para
        // activar la opción; sin ellos el sistema devuelve «element_not_enabled».
        #expect(vista.isAccessibilityEnabled())
        #expect(opciones.allSatisfy { $0.isAccessibilityEnabled() })
        #expect(opciones.allSatisfy { $0.accessibilityActionNames().contains(.press) })
        #expect(opciones[0].accessibilityPerformPress())
        #expect(seleccion == "Rejilla")
        #expect(vista.accessibilityValue() as? String == "Rejilla")
        #expect(vista.accessibilitySelectedChildren() as? [ElementoAccesibleSelector] == [opciones[0]])

        // La misma activación por la acción AX que usa VoiceOver.
        let recien = try #require(vista.accessibilityChildren() as? [ElementoAccesibleSelector])
        recien[1].accessibilityPerformAction(.press)
        #expect(seleccion == "Lista")
    }

    @Test("La ayuda emergente expone su texto como texto estático en el árbol AX")
    func arbolTooltip() throws {
        let vista = RepresentacionAccesibleTooltip(texto: "La consulta queda preparada; no se envía.").crearVista()
        #expect(vista.isAccessibilityElement())
        #expect(vista.accessibilityRole() == .staticText)
        #expect(vista.accessibilityLabel() == "La consulta queda preparada; no se envía.")
    }

    @Test("Los descriptores conservan unidades, puntos y títulos de las gráficas")
    func descriptoresGraficas() throws {
        let grafica = DescriptorGraficaBrida(
            titulo: "Tiempo de generación",
            resumen: "La ejecución A tardó menos que la ejecución B.",
            ejeX: "Ejecución",
            ejeY: "Tiempo",
            unidadY: "s",
            series: [SerieGraficaAccesible(nombre: "A", continua: false, puntos: [
                PuntoGraficaAccesible(x: 1, y: 2.4, etiqueta: "Ejecución A: 2,4 s"),
                PuntoGraficaAccesible(x: 2, y: 3.1, etiqueta: "Ejecución B: 3,1 s"),
            ])]
        ).makeChartDescriptor()
        #expect(grafica.title == "Tiempo de generación")
        #expect(grafica.summary?.contains("menos") == true)
        let serie = try #require(grafica.series.first)
        #expect(serie.name == "A")
        #expect(serie.dataPoints.map(\.label) == ["Ejecución A: 2,4 s", "Ejecución B: 3,1 s"])

        let calor = DescriptorCalorUsoBrida(
            dias: ["lunes"],
            puntos: [PuntoCalorAccesible(hora: 9, indiceDia: 0, dia: "lunes", peticiones: 4)]
        ).makeChartDescriptor()
        #expect(calor.title == "Peticiones por día y hora")
        #expect(calor.additionalAxes.count == 2)
        #expect(calor.series.first?.dataPoints.first?.label == "lunes, 9 h, 4 peticiones")
    }

    @Test("El rotor ordena modelos por modalidad y conserva el ID del elemento")
    func entradasRotor() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "civitai_buscar")
        let entradas = EntradaRotorModalidad.desde(respuesta.items)
        #expect(entradas.count == respuesta.items.count)
        #expect(Set(entradas.map(\.id)) == Set(respuesta.items.map(\.id)))
        #expect(entradas.map(\.etiqueta) == entradas.map(\.etiqueta).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        })
        #expect(entradas.allSatisfy { !$0.etiqueta.isEmpty })
    }

    @Test("Al cerrar una hoja, el foco vuelve al control que la abrió")
    func restaurarFocoDeHoja() async throws {
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 240),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        let raiz = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        let origen = VistaFocablePrueba(frame: NSRect(x: 20, y: 20, width: 120, height: 40))
        let temporal = VistaFocablePrueba(frame: NSRect(x: 180, y: 20, width: 120, height: 40))
        raiz.addSubview(origen)
        raiz.addSubview(temporal)
        ventana.contentView = raiz
        ventana.makeKeyAndOrderFront(nil)
        #expect(ventana.makeFirstResponder(origen))

        let superposiciones = SuperposicionesBrida()
        let id = UUID()
        superposiciones.mostrar(.init(id: id, tipo: .hoja, titulo: "Prueba",
                                      contenido: AnyView(EmptyView()), cerrar: {}), en: ventana)
        #expect(ventana.makeFirstResponder(temporal))
        superposiciones.quitar(id)
        await Task.yield()

        #expect(ventana.firstResponder === origen)
        ventana.orderOut(nil)
        ventana.contentView = nil
    }

    @Test("Tras cerrar una hoja abierta sin control previo (foco en ventana raíz), se solicita devolver el foco al disparador")
    @MainActor
    func hojaCerradaDesdeRaizDevuelveFocoAlDisparador() async {
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 240),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        let raiz = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        let temporal = VistaFocablePrueba(frame: NSRect(x: 180, y: 20, width: 120, height: 40))
        raiz.addSubview(temporal)
        ventana.contentView = raiz
        ventana.makeKeyAndOrderFront(nil)
        #expect(ventana.makeFirstResponder(ventana))

        let superposiciones = SuperposicionesBrida()
        let panel = PanelGlobal()
        let id = UUID()
        superposiciones.mostrar(
            .init(id: id, tipo: .hoja, titulo: "Buscar en Brida",
                  contenido: AnyView(EmptyView()), cerrar: {},
                  alRestaurarFocoSiRaiz: { panel.devolverFocoADisparador() }),
            en: ventana)
        #expect(ventana.makeFirstResponder(temporal))
        superposiciones.quitar(id)
        // Barrera: el foco se restaura en una vuelta del ciclo de AppKit; se
        // espera a que llegue la petición, no a un plazo fijo.
        await esperarHasta { panel.solicitudesFocoDisparador == 1 }

        #expect(panel.solicitudesFocoDisparador == 1,
                "Cuando el foco anterior era la ventana raíz, debe devolverse al disparador de búsqueda")
        ventana.orderOut(nil)
        ventana.contentView = nil
    }

    @Test("Si había un control concreto enfocado antes de ⌘K, Escape vuelve a ese control")
    @MainActor
    func hojaCerradaConControlPrevioMantieneEseControl() async {
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 240),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        let raiz = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        let origen = VistaFocablePrueba(frame: NSRect(x: 20, y: 20, width: 120, height: 40))
        let temporal = VistaFocablePrueba(frame: NSRect(x: 180, y: 20, width: 120, height: 40))
        raiz.addSubview(origen)
        raiz.addSubview(temporal)
        ventana.contentView = raiz
        ventana.makeKeyAndOrderFront(nil)
        #expect(ventana.makeFirstResponder(origen))

        let superposiciones = SuperposicionesBrida()
        let panel = PanelGlobal()
        let id = UUID()
        superposiciones.mostrar(
            .init(id: id, tipo: .hoja, titulo: "Buscar en Brida",
                  contenido: AnyView(EmptyView()), cerrar: {},
                  alRestaurarFocoSiRaiz: { panel.devolverFocoADisparador() }),
            en: ventana)
        #expect(ventana.makeFirstResponder(temporal))
        superposiciones.quitar(id)
        // Barrera: se espera a que el foco vuelva al control previo.
        await esperarHasta { ventana.firstResponder === origen }

        #expect(ventana.firstResponder === origen)
        #expect(panel.solicitudesFocoDisparador == 0)
        ventana.orderOut(nil)
        ventana.contentView = nil
    }
}

@MainActor
private final class VistaFocablePrueba: NSView {
    override var acceptsFirstResponder: Bool { true }
}
