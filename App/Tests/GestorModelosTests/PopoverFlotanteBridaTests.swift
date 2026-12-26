//
//  PopoverFlotanteBridaTests.swift — popover propio de los filtros: colocación y ciclo abrir/cerrar
//
//  El popover es un panel flotante hijo de la ventana (como los menús). Estas pruebas
//  cubren la colocación pura bajo el disparador y el ciclo abrir/cerrar sin ponerlo en
//  pantalla. La verificación visual del panel se hace en la app real.
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Popover propio · colocación y ciclo abrir/cerrar", .serialized, .estadoCompartidoEnSerie)
struct PopoverFlotanteBridaTests {
    /// Área útil de una pantalla de 1440 × 900 (sin menú ni Dock).
    private static let pantalla = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @MainActor
    private func ventanaDePrueba() -> NSWindow {
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = NSView()
        return ventana
    }

    // MARK: Colocación (función pura)

    @Test("Debajo del disparador, con 4 pt de separación y alineado a su borde izquierdo")
    func debajoDelDisparador() {
        let ancla = CGRect(x: 100, y: 500, width: 200, height: 40)
        let marco = ColocacionPopoverBrida.marco(tamano: CGSize(width: 280, height: 300),
                                                 ancla: ancla, pantalla: Self.pantalla)
        #expect(marco.maxY == ancla.minY - 4, "El borde superior del popover debe quedar 4 pt bajo el disparador")
        #expect(marco.minX == ancla.minX)
        #expect(marco.size == CGSize(width: 280, height: 300))
    }

    @Test("Si no cabe debajo, se voltea encima del disparador con 4 pt de separación")
    func volteoArriba() {
        // Disparador pegado al borde inferior: debajo no cabe un popover de 300 pt.
        let ancla = CGRect(x: 100, y: 30, width: 200, height: 40)
        let marco = ColocacionPopoverBrida.marco(tamano: CGSize(width: 280, height: 300),
                                                 ancla: ancla, pantalla: Self.pantalla)
        #expect(marco.minY == ancla.maxY + 4, "Volteado, el popover debe empezar 4 pt sobre el disparador")
        #expect(marco.size == CGSize(width: 280, height: 300))
    }

    @Test("Nunca se sale de la pantalla por la derecha")
    func topeDerecho() {
        let ancla = CGRect(x: 1300, y: 500, width: 200, height: 40)
        let marco = ColocacionPopoverBrida.marco(tamano: CGSize(width: 280, height: 300),
                                                 ancla: ancla, pantalla: Self.pantalla)
        #expect(marco.maxX <= Self.pantalla.maxX - 4)
        #expect(marco.maxY == ancla.minY - 4)
    }

    // MARK: Ciclo abrir/cerrar

    @Test("Abrir deja el popover abierto; cerrar lo deja cerrado")
    @MainActor
    func abrirCerrar() {
        let ventana = ventanaDePrueba()
        let popover = PopoverFlotanteBrida()
        popover.mostrarEnPantalla = false
        #expect(!popover.estaAbierto)
        popover.abrir(contenido: AnyView(Text("Todas")), ancla: CGRect(x: 100, y: 400, width: 120, height: 28),
                      ventana: ventana)
        #expect(popover.estaAbierto)
        popover.cerrar(animar: false)
        #expect(!popover.estaAbierto)
    }

    @Test("Un segundo popover abierto cierra el primero y avisa al disparador")
    @MainActor
    func unoSoloAbierto() {
        let ventana = ventanaDePrueba()
        let ancla = CGRect(x: 100, y: 400, width: 120, height: 28)
        let primero = PopoverFlotanteBrida()
        let segundo = PopoverFlotanteBrida()
        primero.mostrarEnPantalla = false
        segundo.mostrarEnPantalla = false
        var avisos = 0
        primero.alCerrarPorEntorno = { avisos += 1 }
        primero.abrir(contenido: AnyView(Text("A")), ancla: ancla, ventana: ventana)
        segundo.abrir(contenido: AnyView(Text("B")), ancla: ancla, ventana: ventana)
        #expect(!primero.estaAbierto)
        #expect(segundo.estaAbierto)
        #expect(avisos == 1, "El popover cerrado por otro debe avisar a su disparador")
        segundo.cerrar(animar: false)
    }

    @Test("Esc cierra el popover, no deja pasar la tecla y avisa al disparador")
    @MainActor
    func escapeCierra() throws {
        let ventana = ventanaDePrueba()
        let popover = PopoverFlotanteBrida()
        popover.mostrarEnPantalla = false
        var avisos = 0
        popover.alCerrarPorEntorno = { avisos += 1 }
        popover.abrir(contenido: AnyView(Text("Todas")), ancla: CGRect(x: 100, y: 400, width: 120, height: 28),
                      ventana: ventana)
        let esc = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(!popover.alEvento(esc), "Esc se consume")
        #expect(!popover.estaAbierto)
        #expect(avisos == 1)
    }

    @Test("Otra tecla no cierra el popover")
    @MainActor
    func otraTeclaNoCierra() throws {
        let ventana = ventanaDePrueba()
        let popover = PopoverFlotanteBrida()
        popover.mostrarEnPantalla = false
        popover.abrir(contenido: AnyView(Text("Todas")), ancla: CGRect(x: 100, y: 400, width: 120, height: 28),
                      ventana: ventana)
        let letra = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "t", charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17))
        #expect(popover.alEvento(letra), "La tecla sigue su camino")
        #expect(popover.estaAbierto)
        popover.cerrar(animar: false)
    }

    @Test("Un clic fuera cierra el popover y no llega a la ventana")
    @MainActor
    func clicFueraCierra() throws {
        let ventana = ventanaDePrueba()
        let popover = PopoverFlotanteBrida()
        popover.mostrarEnPantalla = false
        var avisos = 0
        popover.alCerrarPorEntorno = { avisos += 1 }
        popover.abrir(contenido: AnyView(Text("Todas")), ancla: CGRect(x: 100, y: 400, width: 120, height: 28),
                      ventana: ventana)
        let clic = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(!popover.alEvento(clic), "El clic fuera se consume, como en el menú del sistema")
        #expect(!popover.estaAbierto)
        #expect(avisos == 1)
    }

    // MARK: Ancla fuera de pantalla (función pura)

    private static let anclaPrueba = CGRect(x: 100, y: 400, width: 200, height: 40)

    @Test("Disparador visible: un popover cerrado se abre y uno abierto se mantiene")
    func visibleAbreOMantiene() {
        #expect(VisibilidadAnclaBrida.decidir(ancla: Self.anclaPrueba, visible: Self.pantalla,
                                              estaAbierto: false) == .abrir)
        #expect(VisibilidadAnclaBrida.decidir(ancla: Self.anclaPrueba, visible: Self.pantalla,
                                              estaAbierto: true) == .mantener)
    }

    @Test("Disparador fuera del área visible: no se abre y, si estaba abierto, se cierra")
    func fueraNoAbreYCierra() {
        // El área termina en y = 300; el ancla está en y 400…440.
        let arriba = CGRect(x: 0, y: 0, width: 1440, height: 300)
        #expect(VisibilidadAnclaBrida.decidir(ancla: Self.anclaPrueba, visible: arriba, estaAbierto: false) == .mantener)
        #expect(VisibilidadAnclaBrida.decidir(ancla: Self.anclaPrueba, visible: arriba, estaAbierto: true) == .cerrar)
    }

    @Test("Recortado: cuenta como visible desde la mitad del ancla, no por debajo")
    func umbralDeLaMitad() {
        // El ancla va de y = 400 a y = 440: la mitad (20 pt) está a partir de y = 420.
        let veintiunoDentro = CGRect(x: 0, y: 419, width: 1440, height: 800)
        let diecinueveDentro = CGRect(x: 0, y: 421, width: 1440, height: 800)
        #expect(VisibilidadAnclaBrida.decidir(ancla: Self.anclaPrueba, visible: veintiunoDentro,
                                              estaAbierto: false) == .abrir)
        #expect(VisibilidadAnclaBrida.decidir(ancla: Self.anclaPrueba, visible: diecinueveDentro,
                                              estaAbierto: false) == .mantener)
        #expect(VisibilidadAnclaBrida.decidir(ancla: Self.anclaPrueba, visible: diecinueveDentro,
                                              estaAbierto: true) == .cerrar)
    }

    @Test("Un ancla que solo toca el borde del área visible no cuenta como visible")
    func soloTocaElBorde() {
        let desdeElBorde = CGRect(x: 0, y: 440, width: 1440, height: 800)
        #expect(VisibilidadAnclaBrida.decidir(ancla: Self.anclaPrueba, visible: desdeElBorde,
                                              estaAbierto: false) == .mantener)
    }

    @Test("Sin área visible (ventana minimizada) o sin marco: no se abre y un popover abierto se cierra")
    func sinAreaOSinMarco() {
        #expect(VisibilidadAnclaBrida.decidir(ancla: Self.anclaPrueba, visible: nil, estaAbierto: false) == .mantener)
        #expect(VisibilidadAnclaBrida.decidir(ancla: Self.anclaPrueba, visible: nil, estaAbierto: true) == .cerrar)
        #expect(VisibilidadAnclaBrida.decidir(ancla: nil, visible: Self.pantalla, estaAbierto: false) == .mantener)
        #expect(VisibilidadAnclaBrida.decidir(ancla: nil, visible: Self.pantalla, estaAbierto: true) == .cerrar)
    }

    // MARK: Ancla fuera de pantalla (adaptador y controlador)

    @Test("El área visible del disparador sigue el desplazamiento de su scroll")
    @MainActor
    func areaVisibleSigueElScroll() {
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let documento = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 1000))
        // Sin voltear: el disparador está arriba del documento, en y 900…928.
        let disparador = NSView(frame: NSRect(x: 10, y: 900, width: 120, height: 28))
        documento.addSubview(disparador)
        scroll.documentView = documento
        ventana.contentView = scroll
        let referencia = ReferenciaAncla()
        referencia.vista = disparador

        // Arriba del todo, el disparador queda fuera del clip del scroll.
        let fuera = VisibilidadAnclaBrida.decidir(ancla: referencia.marcoPantalla,
                                                  visible: referencia.areaVisiblePantalla, estaAbierto: false)
        #expect(fuera == .mantener, "Con el disparador fuera del clip no se abre")

        scroll.contentView.scroll(to: NSPoint(x: 0, y: 700))
        let dentro = VisibilidadAnclaBrida.decidir(ancla: referencia.marcoPantalla,
                                                   visible: referencia.areaVisiblePantalla, estaAbierto: false)
        #expect(dentro == .abrir, "Desplazado hasta el disparador, sí se abre")
    }

    @Test("Si el disparador sale de la vista con el popover abierto, revisarAncla lo cierra y avisa")
    @MainActor
    func revisarCierraSiSale() {
        let ventana = ventanaDePrueba()
        let popover = PopoverFlotanteBrida()
        popover.mostrarEnPantalla = false
        var avisos = 0
        popover.alCerrarPorEntorno = { avisos += 1 }
        var areaActual: CGRect? = Self.pantalla
        popover.estadoAncla = { (marco: Self.anclaPrueba, area: areaActual) }
        popover.abrir(contenido: AnyView(Text("Todas")), ancla: Self.anclaPrueba, ventana: ventana)
        popover.revisarAncla()
        #expect(popover.estaAbierto, "Con el disparador visible, el popover se mantiene")
        areaActual = CGRect(x: 0, y: 0, width: 1440, height: 300)
        popover.revisarAncla()
        #expect(!popover.estaAbierto)
        #expect(avisos == 1)
    }

    // MARK: El panel hijo nunca agranda la ventana padre

    @Test("Abrir y cerrar el popover en una ventana de 1100 pt nunca cambia su frame y desactiva sizingOptions del panel hijo")
    @MainActor
    func panelHijoNoCambiaFrameDeVentanaPadre() throws {
        let ventana = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1100, height: 800),
                               styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        ventana.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800))
        let marcoInicial = ventana.frame
        let popover = PopoverFlotanteBrida()
        popover.mostrarEnPantalla = false

        popover.abrir(
            contenido: AnyView(Color.clear.frame(width: 280, height: 320)),
            ancla: CGRect(x: 560, y: 680, width: 80, height: 28),
            ventana: ventana)

        #expect(ventana.frame == marcoInicial, "El panel hijo no puede modificar el frame de la ventana padre")
        let panelHijo = try #require(ventana.childWindows?.first)
        let anfitrion = try #require(panelHijo.contentView as? NSHostingView<AnyView>)
        #expect(anfitrion.sizingOptions.isEmpty,
                "NSHostingView del panel flotante no debe propagar sizingOptions a la ventana")

        popover.actualizarContenido(AnyView(Color.clear.frame(width: 1600, height: 1200)))
        #expect(ventana.frame == marcoInicial, "Actualizar el contenido del popover no puede agrandar la ventana padre")

        popover.cerrar(animar: false)
        #expect(ventana.frame == marcoInicial, "Cerrar el popover debe dejar intacto el frame de la ventana padre")
    }

    @Test("Un contenido más grande que la pantalla se acota al área visible sin desbordar")
    func tamanoAcotadoNoDesbordaPantalla() {
        let tamano = ColocacionPopoverBrida.tamanoAcotado(
            CGSize(width: 1800, height: 1200),
            pantalla: Self.pantalla)
        #expect(tamano.width <= Self.pantalla.width)
        #expect(tamano.height <= Self.pantalla.height)
        #expect(tamano.width > 0 && tamano.height > 0)
    }
}
