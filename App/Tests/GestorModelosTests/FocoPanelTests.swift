//
//  FocoPanelTests.swift — foco de teclado en el popover de filtros y en los selectores
//
//  El panel de filtros debe poder ser ventana clave, devolver el foco al disparador con
//  Escape y anunciarse como diálogo dentro de la ventana madre. El foco de teclado de cada
//  opción del selector debe informarse en AX. El acento coral de la app es el mismo que el
//  aro coral.
//

import AppKit
import Accessibility
import SwiftUI
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Foco coherente", .serialized, .estadoDePruebaPropio)
@MainActor
struct FocoPanelTests {

    // MARK: - El panel de filtros

    @Test("El panel común sigue sin ser clave; el panel de popover sí puede recibir el teclado")
    func panelesYSuRol() {
        let comun = PanelFlotanteBrida.crear(sinCaptura: true)
        let filtros = PanelFocoFlotanteBrida.crearFoco(sinCaptura: true)
        #expect(!comun.canBecomeKey, "Los menús deben seguir escribiendo en el campo de la ventana")
        #expect(filtros.canBecomeKey, "El panel de filtros necesita foco de teclado")
        #expect(!filtros.canBecomeMain, "La ventana principal no cambia")
        #expect(filtros.accessibilityRole() == .window)
        #expect(filtros.accessibilitySubrole() == .dialog, "VoiceOver debe anunciarlo como diálogo")
    }

    @Test("Con el popover abierto por teclado, la ventana madre no se cierra al perder la clave")
    func politicaDeResignKey() {
        #expect(!MonitoresPanelBrida.debeCerrarSiPadrePierdeFoco(porTeclado: true))
        #expect(MonitoresPanelBrida.debeCerrarSiPadrePierdeFoco(porTeclado: false))
    }

    @Test("Abrir por teclado recuerda el origen; Esc cierra, consume la tecla y devuelve el foco una sola vez")
    func escDevuelveFocoAlDisparador() throws {
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = NSView()
        ventana.makeKeyAndOrderFront(nil)
        let marco = ventana.frame
        let popover = PopoverFlotanteBrida()
        popover.mostrarEnPantalla = false
        var cierres = 0
        var devoluciones = 0
        popover.alCerrarPorEntorno = { cierres += 1 }
        popover.alCerrarPorTeclado = { devoluciones += 1 }
        popover.abrir(contenido: AnyView(Text("Todas")),
                      ancla: CGRect(x: 560, y: 680, width: 80, height: 28),
                      ventana: ventana, porTeclado: true)
        #expect(popover.abridoPorTeclado)
        let hijo = try #require(ventana.childWindows?.first)
        #expect(hijo.canBecomeKey, "El panel hijo abierto con el teclado puede ser clave")

        let esc = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(!popover.alEvento(esc))
        #expect(!popover.estaAbierto)
        #expect(cierres == 1)
        #expect(devoluciones == 1, "Escape debe devolver el foco al disparador")
        #expect(ventana.frame == marco, "El frame de la ventana madre no cambia")
    }

    @Test("Un clic fuera cierra el popover abierto por teclado sin robarle el foco a la otra app")
    func clicFueraNoDevuelveFoco() throws {
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = NSView()
        let popover = PopoverFlotanteBrida()
        popover.mostrarEnPantalla = false
        var devoluciones = 0
        popover.alCerrarPorTeclado = { devoluciones += 1 }
        popover.abrir(contenido: AnyView(Text("Todas")),
                      ancla: CGRect(x: 560, y: 680, width: 80, height: 28),
                      ventana: ventana, porTeclado: true)
        let clic = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(!popover.alEvento(clic))
        #expect(!popover.estaAbierto)
        #expect(devoluciones == 0, "Solo Escape devuelve el foco; un clic fuera no")
    }

    // MARK: - Foco informado en los selectores segmentados

    @Test("La opción enfocada del selector es el elemento AX enfocado y se anuncia como tal")
    func focoDeSelectorEnAX() throws {
        let vista = RepresentacionAccesibleSelector(
            etiqueta: "Vista de motores",
            valor: "Catálogo",
            opciones: [
                OpcionAccesibleSelector(id: 0, etiqueta: "Catálogo", seleccionada: true, accion: {}),
                OpcionAccesibleSelector(id: 1, etiqueta: "Benchmarks", seleccionada: false, accion: {}),
            ],
            indiceEnfocado: 1
        ).crearVista()
        let opciones = try #require(vista.accessibilityChildren() as? [ElementoAccesibleSelector])
        #expect(!opciones[0].isAccessibilityFocused())
        #expect(opciones[1].isAccessibilityFocused())
        let enfocado = try #require(vista.accessibilityFocusedUIElement as? ElementoAccesibleSelector)
        #expect(enfocado === opciones[1])
        #expect(enfocado.accessibilityLabel() == "Benchmarks")
    }

    @Test("Sin opción enfocada, el selector no informa un foco falso")
    func sinFocoEnSelector() {
        let vista = RepresentacionAccesibleSelector(
            etiqueta: "Rango de fechas",
            valor: "7 días",
            opciones: [OpcionAccesibleSelector(id: 0, etiqueta: "7 días", seleccionada: true, accion: {})]
        ).crearVista()
        #expect(vista.accessibilityFocusedUIElement == nil)
    }

    @Test("El índice enfocado se resuelve por valor, no por posición")
    func indiceEnfocadoPorValor() {
        let opciones = [(valor: "rejilla", titulo: "Rejilla"), (valor: "lista", titulo: "Lista")]
        #expect(IndiceFocoSelectorBrida.indice(de: "lista", en: opciones) == 1)
        #expect(IndiceFocoSelectorBrida.indice(de: nil, en: opciones) == nil)
        #expect(IndiceFocoSelectorBrida.indice(de: "otro", en: opciones) == nil)
    }

    // MARK: - Acento de los controles nativos

    @Test("El acento de los controles nativos es el del estilo de fábrica, también en el catálogo de la app")
    func acentoNativo() throws {
        let deFabrica = AspectoBrida(tema: .vidrio).ficha.paletas
        #expect(deFabrica.claro.acento.hex == AccentColorBrida.hexClaro)
        #expect(deFabrica.oscuro.acento.hex == AccentColorBrida.hexOscuro)
        let ruta = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/Resources/AccentColors.xcassets/AccentColor.colorset/Contents.json")
        let json = try Data(contentsOf: ruta)
        let objeto = try JSONSerialization.jsonObject(with: json)
        let asset = try #require(objeto as? [String: Any])
        let colores = try #require(asset["colors"] as? [[String: Any]])
        #expect(colores.count == 2)
        let claro = try #require(colores.first { ($0["appearances"] as? [Any])?.isEmpty ?? true })
        let oscuro = try #require(colores.first { (($0["appearances"] as? [Any])?.isEmpty ?? true) == false })
        #expect(hex(de: claro) == AccentColorBrida.hexClaro)
        #expect(hex(de: oscuro) == AccentColorBrida.hexOscuro)
    }

    @Test("Solo Espacio y Retorno cuentan como apertura por teclado")
    func origenPorTeclado() throws {
        let espacio = try #require(NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        let retorno = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        let raton = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(OrigemAberturaPopoverBrida.esTeclado(espacio))
        #expect(OrigemAberturaPopoverBrida.esTeclado(retorno))
        #expect(!OrigemAberturaPopoverBrida.esTeclado(raton))
        #expect(!OrigemAberturaPopoverBrida.esTeclado(nil))
    }

    @Test("Tab y Mayúsculas+Tab recorren las opciones del panel de forma cíclica")
    func navegacionCiclicaOpcionesFiltro() {
        let a = UUID(), b = UUID(), c = UUID()
        let opciones = [a, b, c]
        #expect(NavegacionFocoPanelBrida.siguiente(actual: nil, en: opciones, retroceder: false) == a)
        #expect(NavegacionFocoPanelBrida.siguiente(actual: nil, en: opciones, retroceder: true) == c)
        #expect(NavegacionFocoPanelBrida.siguiente(actual: a, en: opciones, retroceder: false) == b)
        #expect(NavegacionFocoPanelBrida.siguiente(actual: c, en: opciones, retroceder: false) == a)
        #expect(NavegacionFocoPanelBrida.siguiente(actual: a, en: opciones, retroceder: true) == c)
        #expect(NavegacionFocoPanelBrida.siguiente(actual: b, en: opciones, retroceder: true) == a)
        #expect(NavegacionFocoPanelBrida.siguiente(actual: a, en: [UUID](), retroceder: false) == nil)
    }

    @Test("El coordinador enfoca la primera opción al abrir con teclado y cicla con Tab")
    func coordinadorFocoPopover() {
        let coordinador = CoordinadorFocoPopoverBrida()
        let a = UUID(), b = UUID(), c = UUID()

        // Apertura con ratón: no roba foco.
        coordinador.prepararApertura(porTeclado: false)
        coordinador.actualizarOpciones([a, b, c])
        #expect(coordinador.opcionEnfocada == nil)

        // Apertura con teclado: enfoca la primera opción automáticamente.
        coordinador.prepararApertura(porTeclado: true)
        coordinador.actualizarOpciones([a, b, c])
        #expect(coordinador.opcionEnfocada == a)

        // Tab cicla a -> b -> c -> a; Shift+Tab retrocede a -> c.
        #expect(coordinador.moverFoco(retroceder: false))
        #expect(coordinador.opcionEnfocada == b)
        #expect(coordinador.moverFoco(retroceder: false))
        #expect(coordinador.opcionEnfocada == c)
        #expect(coordinador.moverFoco(retroceder: false))
        #expect(coordinador.opcionEnfocada == a)
        #expect(coordinador.moverFoco(retroceder: true))
        #expect(coordinador.opcionEnfocada == c)

        coordinador.reiniciar()
        #expect(coordinador.opcionEnfocada == nil)
        #expect(!coordinador.moverFoco(retroceder: false))
    }

    @Test("Tab en un popover abierto con teclado sigue hacia el bucle de foco nativo del panel")
    func tabPasaAlBucleNativoDelPanel() throws {
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = NSView()
        let popover = PopoverFlotanteBrida()
        popover.mostrarEnPantalla = false
        popover.abrir(contenido: AnyView(Text("Todas")),
                      ancla: CGRect(x: 560, y: 680, width: 80, height: 28),
                      ventana: ventana, porTeclado: true)
        let hijo = try #require(ventana.childWindows?.first)
        #expect(hijo.autorecalculatesKeyViewLoop, "El panel debe recalcular su bucle de foco para ciclar Tab")
        let tab = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        #expect(popover.alEvento(tab), "Tab debe llegar al bucle de foco del panel en lugar de bloquearse")
    }
}

/// Convierte un color del catálogo a hex sRGB de 24 bits para compararlo con DESIGN.md.
private func hex(de entrada: [String: Any]) -> UInt32 {
    guard let color = entrada["color"] as? [String: Any],
          let componentes = color["components"] as? [String: String],
          let r = Double(componentes["red"] ?? ""),
          let g = Double(componentes["green"] ?? ""),
          let b = Double(componentes["blue"] ?? "") else { return 0 }
    return (UInt32(round(r * 255)) << 16) | (UInt32(round(g * 255)) << 8) | UInt32(round(b * 255))
}
