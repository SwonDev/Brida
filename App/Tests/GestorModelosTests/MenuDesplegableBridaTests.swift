//
//  MenuDesplegableBridaTests — lista desplegable y menús contextuales propios
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Menú desplegable Brida", .serialized, .estadoCompartidoEnSerie)
struct MenuDesplegableBridaTests {
    // MARK: Navegación por teclado

    @Test("Las flechas saltan las opciones deshabilitadas y dan la vuelta")
    func flechas() {
        var nav = NavegacionMenuBrida(titulos: ["A", "B", "C", "D"], habilitadas: [true, false, true, true])
        #expect(nav.resaltada == nil)
        _ = nav.aplicar(.abajo)
        #expect(nav.resaltada == 0)
        _ = nav.aplicar(.abajo)
        #expect(nav.resaltada == 2, "B está deshabilitada")
        _ = nav.aplicar(.abajo)
        _ = nav.aplicar(.abajo)
        #expect(nav.resaltada == 0, "de la última vuelve a la primera")
        _ = nav.aplicar(.arriba)
        #expect(nav.resaltada == 3)
        _ = nav.aplicar(.primera)
        #expect(nav.resaltada == 0)
        _ = nav.aplicar(.ultima)
        #expect(nav.resaltada == 3)
        #expect(nav.aplicar(.activar) == .activar(3))
        #expect(nav.aplicar(.cerrar) == .cerrar)
        // Sin ninguna resaltada, Retorno no hace nada.
        var vacia = NavegacionMenuBrida(titulos: ["A"], habilitadas: [true])
        #expect(vacia.aplicar(.activar) == .nada)
        // Una resaltada inicial deshabilitada no cuenta.
        #expect(NavegacionMenuBrida(titulos: ["A", "B"], habilitadas: [true, false], resaltada: 1).resaltada == nil)
    }

    @Test("La búsqueda por letra ignora tildes y mayúsculas, y repetir la letra recorre")
    func busquedaPorLetra() {
        let inicio = Date(timeIntervalSince1970: 1000)
        var nav = NavegacionMenuBrida(titulos: ["Nombre", "Tamaño", "Última actualización", "Tipo", "Uso"],
                                      habilitadas: [true, true, true, true, false])
        _ = nav.aplicar(.letra("u"), ahora: inicio)
        #expect(nav.resaltada == 2, "«u» encuentra «Última» sin tilde")
        _ = nav.aplicar(.letra("T"), ahora: inicio.addingTimeInterval(2))
        #expect(nav.resaltada == 3, "tras la pausa empieza de nuevo y busca desde la siguiente")
        _ = nav.aplicar(.letra("t"), ahora: inicio.addingTimeInterval(2.2))
        #expect(nav.resaltada == 1, "«tt» recorre a la siguiente que empieza por t")
        _ = nav.aplicar(.letra("n"), ahora: inicio.addingTimeInterval(5))
        _ = nav.aplicar(.letra("x"), ahora: inicio.addingTimeInterval(5.1))
        #expect(nav.resaltada == 0, "un prefijo sin coincidencias no mueve el resaltado")
        _ = nav.aplicar(.letra("t"), ahora: inicio.addingTimeInterval(9))
        _ = nav.aplicar(.letra("i"), ahora: inicio.addingTimeInterval(9.1))
        #expect(nav.resaltada == 3, "«ti» amplía el prefijo hasta «Tipo»")
    }

    @Test("Las teclas del teclado se traducen a la navegación del menú")
    func teclas() throws {
        func tecla(_ codigo: UInt16, _ caracter: String = "") throws -> NavegacionMenuBrida.Tecla {
            let evento = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: caracter, charactersIgnoringModifiers: caracter, isARepeat: false, keyCode: codigo))
            return PresentadorMenuBrida.tecla(de: evento)
        }
        #expect(try tecla(125) == .abajo)
        #expect(try tecla(126) == .arriba)
        #expect(try tecla(36, "\r") == .activar)
        #expect(try tecla(49, " ") == .activar)
        #expect(try tecla(53) == .cerrar)
        #expect(try tecla(0, "a") == .letra("a"))
        #expect(try tecla(48, "\t") == .ignorar)
    }

    // MARK: Colocación

    @Test("Debajo del ancla; encima si no cabe; nunca fuera de la pantalla", arguments: [
        CGRect(x: 0, y: 0, width: 1440, height: 875),
        CGRect(x: -1920, y: -200, width: 1920, height: 1080), // monitor secundario a la izquierda y más abajo
    ])
    func colocacion(pantalla: CGRect) {
        let tamano = CGSize(width: 200, height: 120)
        let dentro = pantalla.insetBy(dx: ColocacionMenuBrida.margen - 0.5, dy: ColocacionMenuBrida.margen - 0.5)
        // Ancla en el centro: debajo, alineado a la izquierda.
        let centro = CGRect(x: pantalla.midX, y: pantalla.midY, width: 120, height: 28)
        let normal = ColocacionMenuBrida.marco(tamano: tamano, ancla: centro, pantalla: pantalla)
        #expect(normal.maxY <= centro.minY)
        #expect(normal.minX == centro.minX)
        #expect(normal.size == tamano)
        // Ancla pegada abajo: se abre hacia arriba.
        let abajo = CGRect(x: pantalla.midX, y: pantalla.minY + 10, width: 120, height: 28)
        let arriba = ColocacionMenuBrida.marco(tamano: tamano, ancla: abajo, pantalla: pantalla)
        #expect(arriba.minY >= abajo.maxY)
        // Ancla en el borde derecho: se desplaza a la izquierda.
        let derecha = CGRect(x: pantalla.maxX - 40, y: pantalla.midY, width: 30, height: 28)
        let desplazado = ColocacionMenuBrida.marco(tamano: tamano, ancla: derecha, pantalla: pantalla)
        // Menú más alto que la pantalla y ancla fuera de ella: recortado y dentro.
        let enorme = ColocacionMenuBrida.marco(tamano: CGSize(width: 5000, height: 5000),
                                               ancla: CGRect(x: pantalla.maxX + 300, y: pantalla.maxY + 50,
                                                             width: 10, height: 10),
                                               pantalla: pantalla)
        for marco in [normal, arriba, desplazado, enorme] {
            #expect(dentro.contains(marco), "\(marco) se sale de \(pantalla)")
        }
        #expect(enorme.height > 0)
    }

    @Test("El menú de acciones alineado a la derecha se abre hacia dentro del ancla")
    func colocacionAlineadaDerecha() {
        let pantalla = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let ancla = CGRect(x: 1390, y: 420, width: 32, height: 28)
        let marco = ColocacionMenuBrida.marco(tamano: CGSize(width: 220, height: 180), ancla: ancla,
                                               pantalla: pantalla, alinearDerecha: true)

        #expect(marco.maxX == ancla.maxX)
        #expect(pantalla.insetBy(dx: ColocacionMenuBrida.margen, dy: ColocacionMenuBrida.margen).contains(marco))
    }

    @Test("El menú mide lo que su opción más larga y no se queda en el ancho del botón")
    @MainActor
    func anchoSegunContenido() throws {
        _ = FuentesBrida.registrar()
        let presentador = PresentadorMenuBrida.compartido
        presentador.mostrarEnPantalla = false
        defer { presentador.cerrar(animar: false); presentador.mostrarEnPantalla = true }
        let acciones = [AccionMenuBrida(titulo: "Abrir ficha en ventana") {}, AccionMenuBrida(titulo: "Usar") {}]
        presentador.abrir(dueno: UUID(), titulo: "Más", acciones: acciones,
                          ancla: CGRect(x: 100, y: 400, width: 60, height: 28), ventana: ventanaDePrueba(),
                          anchoMinimo: 60)
        let ancho = try #require(presentador.panel?.frame.width)
        #expect(ancho >= 180, "el menú mide \(ancho) pt y recorta «Abrir ficha en ventana»")
    }

    // MARK: Presentador, VoiceOver y teclado

    @MainActor
    private func ventanaDePrueba() -> NSWindow {
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = NSView()
        return ventana
    }

    @Test("VoiceOver ve un menú con elementos de menú que se pueden pulsar")
    @MainActor
    func accesibilidad() throws {
        let presentador = PresentadorMenuBrida.compartido
        presentador.mostrarEnPantalla = false
        defer { presentador.cerrar(animar: false); presentador.mostrarEnPantalla = true }
        var elegida: String?
        let acciones = [
            AccionMenuBrida(titulo: "Nombre", marcada: true) { elegida = "Nombre" },
            AccionMenuBrida(titulo: "Tamaño", habilitada: false) { elegida = "Tamaño" },
            AccionMenuBrida(titulo: "Uso") { elegida = "Uso" },
        ]
        let ventana = ventanaDePrueba()
        presentador.abrir(dueno: UUID(), titulo: "Orden", acciones: acciones,
                          ancla: CGRect(x: 100, y: 400, width: 120, height: 28), ventana: ventana, resaltar: 0)
        let menu = try #require(presentador.contenedorAccesible)
        #expect(menu.accessibilityRole() == .menu)
        #expect(menu.accessibilityLabel() == "Orden")
        let hijos = try #require(menu.accessibilityChildren() as? [ElementoMenuAccesible])
        #expect(hijos.count == 3)
        #expect(hijos.allSatisfy { $0.accessibilityRole() == .menuItem })
        #expect(hijos.map { $0.accessibilityLabel() } == ["Nombre", "Tamaño", "Uso"])
        #expect(hijos[0].accessibilityValue() as? String == "marcado")
        #expect(hijos[0].isAccessibilitySelected())
        #expect(!hijos[1].isAccessibilityEnabled())
        #expect(hijos[2].accessibilityFrame().height == PresentadorMenuBrida.altoFila)
        #expect(!hijos[1].accessibilityPerformPress(), "una opción deshabilitada no se pulsa")
        #expect(hijos[2].accessibilityPerformPress())
        #expect(elegida == "Uso")
        #expect(!presentador.estaAbierto, "pulsar una opción cierra el menú")
    }

    @Test("Flecha abajo y Retorno eligen; Esc cierra sin elegir")
    @MainActor
    func teclado() throws {
        let presentador = PresentadorMenuBrida.compartido
        presentador.mostrarEnPantalla = false
        defer { presentador.cerrar(animar: false); presentador.mostrarEnPantalla = true }
        func pulsar(_ codigo: UInt16, _ caracter: String = "") throws -> Bool {
            let evento = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: caracter, charactersIgnoringModifiers: caracter, isARepeat: false, keyCode: codigo))
            return presentador.manejarTecla(evento)
        }
        var elegida: String?
        let acciones = ["Nombre", "Tamaño", "Uso"].map { titulo in AccionMenuBrida(titulo: titulo) { elegida = titulo } }
        let ventana = ventanaDePrueba()
        presentador.abrir(dueno: UUID(), titulo: "Orden", acciones: acciones,
                          ancla: CGRect(x: 100, y: 400, width: 120, height: 28), ventana: ventana, resaltar: 0)
        #expect(try !pulsar(125), "el menú consume la tecla")
        #expect(try !pulsar(36, "\r"))
        #expect(elegida == "Tamaño")
        #expect(!presentador.estaAbierto)

        elegida = nil
        presentador.abrir(dueno: UUID(), titulo: "Orden", acciones: acciones,
                          ancla: CGRect(x: 100, y: 400, width: 120, height: 28), ventana: ventana)
        #expect(try !pulsar(53))
        #expect(elegida == nil)
        #expect(!presentador.estaAbierto, "Esc cierra solo el menú")
    }

    @Test("Con más opciones de las que caben, el resaltado arrastra la ventana visible")
    @MainActor
    func recorte() throws {
        let presentador = PresentadorMenuBrida.compartido
        presentador.mostrarEnPantalla = false
        defer { presentador.cerrar(animar: false); presentador.mostrarEnPantalla = true }
        let acciones = (0..<200).map { AccionMenuBrida(titulo: "Opción \($0)") {} }
        presentador.abrir(dueno: UUID(), titulo: "Largo", acciones: acciones,
                          ancla: CGRect(x: 100, y: 400, width: 120, height: 28), ventana: ventanaDePrueba())
        #expect(presentador.visibles < 200)
        #expect(presentador.visibles >= 1)
        let evento = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 119))
        _ = presentador.manejarTecla(evento)
        #expect(presentador.navegacion.resaltada == 199)
        #expect(presentador.inicio + presentador.visibles == 200)
        #expect(presentador.fila(en: CGPoint(x: 10, y: PresentadorMenuBrida.relleno + 1)) == presentador.inicio)
    }

    // MARK: Texto seleccionable

    /// La selección de SwiftUI la dibuja una vista privada de AppKit; si una
    /// versión de macOS la cambia, esta prueba avisa antes que el usuario.
    @Test("Menú del texto seleccionable: Copiar solo con selección y Seleccionar todo")
    @MainActor
    func menuSeleccion() async throws {
        let vista = NSHostingView(rootView: Text("Ruta de prueba seleccionable").seleccionBrida()
            .frame(width: 300, height: 60))
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = vista
        let zona = vista.convert(vista.bounds, to: nil)
        // Barrera: se espera a que AppKit construya la vista de texto y el
        // detector; el objetivo del clic es la señal observable, no un plazo.
        var objetivoEncontrado: NSView?
        let limite = Date.now.addingTimeInterval(10)
        while Date.now < limite {
            vista.layoutSubtreeIfNeeded()
            objetivoEncontrado = MenuSeleccionBrida.objetivo(
                en: ventana, punto: CGPoint(x: zona.midX, y: zona.midY), zona: zona)
            let detector = Self.buscar(en: vista) { $0 is DetectorClicDerecho.Vista }
            if objetivoEncontrado != nil, detector != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let objetivo = try #require(objetivoEncontrado)
        // El detector del clic derecho queda por encima del texto y lo cubre:
        // el clic derecho llega a Brida y no al menú del sistema.
        let detector = try #require(Self.buscar(en: vista) { $0 is DetectorClicDerecho.Vista })
        #expect(detector.convert(detector.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5)
            .contains(objetivo.convert(objetivo.bounds, to: nil)))
        #expect(Self.estaEncima(detector, de: objetivo), "el detector debe ir por encima del texto")
        let antes = MenuSeleccionBrida.acciones(objetivo: objetivo)
        #expect(antes.map(\.titulo) == ["Copiar", "Seleccionar todo"])
        #expect(antes.map(\.habilitada) == [false, true], "sin selección, Copiar está atenuado")
        antes[1].accion()
        let despues = MenuSeleccionBrida.acciones(objetivo: objetivo)
        #expect(despues[0].habilitada, "tras Seleccionar todo, Copiar se habilita")
        #expect(objetivo.accessibilitySelectedText() == "Ruta de prueba seleccionable")
        // Sin vista de texto bajo el clic no se ofrece nada que actuar.
        #expect(MenuSeleccionBrida.acciones(objetivo: nil).map(\.habilitada) == [false, false])
        ventana.contentView = nil
    }

    private static func buscar(en vista: NSView, _ condicion: (NSView) -> Bool) -> NSView? {
        if condicion(vista) { return vista }
        for hija in vista.subviews { if let v = buscar(en: hija, condicion) { return v } }
        return nil
    }

    /// `a` está por encima de `b` si, en su antecesor común, la rama de `a`
    /// es una subvista posterior (AppKit prueba primero las últimas).
    private static func estaEncima(_ a: NSView, de b: NSView) -> Bool {
        func cadena(_ v: NSView) -> [NSView] { var r = [v]; while let s = r.last?.superview { r.append(s) }; return r }
        let ca = cadena(a), cb = cadena(b)
        guard let comun = ca.first(where: { x in cb.contains { $0 === x } }),
              let ia = ca.firstIndex(where: { $0 === comun }), let ib = cb.firstIndex(where: { $0 === comun }),
              ia > 0, ib > 0 else { return false }
        let ramaA = ca[ia - 1], ramaB = cb[ib - 1]
        guard let posA = comun.subviews.firstIndex(where: { $0 === ramaA }),
              let posB = comun.subviews.firstIndex(where: { $0 === ramaB }) else { return false }
        return posA > posB
    }
}
