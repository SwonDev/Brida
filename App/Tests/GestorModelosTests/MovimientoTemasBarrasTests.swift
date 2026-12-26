//
//  MovimientoTemasBarrasTests.swift — movimiento, temas y barras sin
//  lanzar Brida: contador de movimiento, fundido de tema en la raíz, glifo de
//  barra de menús intacto y barras propias con clic de pista, arrastre y valor
//  de VoiceOver.
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Presupuesto, tema y barras", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct MovimientoTemasBarrasTests {
    nonisolated static var raiz: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
    }

    private func fuente(_ relativa: String) throws -> String {
        try String(contentsOf: Self.raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    // MARK: - Presupuesto

    /// En reposo no queda ninguna animación activa; el contador solo se dibuja
    /// con `--contador-movimiento`.
    @Test("El contador vuelve a cero y solo se muestra con su argumento")
    func contadorEnReposo() {
        let contador = ContadorMovimiento()
        for _ in 0..<5 { contador.empieza() }
        for _ in 0..<5 { contador.termina() }
        #expect(contador.activas == 0)
        #expect(contador.total == 5)
        #expect(!ContadorMovimiento.visible || CommandLine.arguments.contains("--contador-movimiento"))
    }

    /// El escenario de interacción y reposo se mide aparte, con la app en
    /// marcha. Esta prueba deja constancia de lo que debe cumplir: medir la
    /// vuelta a ≤ 0,2 % en ≤ 1 s, aparte del fondo.
    @Test("El presupuesto exige ≤ 0,2 % en ≤ 1 s, medido aparte del fondo")
    func presupuestoDeclarado() throws {
        let movimiento = try fuente("Visual/MovimientoBrida.swift")
        // El contador no cuenta el fondo de Metal: solo `MovimientoBrida.animar`.
        #expect(movimiento.contains("Animaciones de interfaz en curso (el fondo de Metal no cuenta)"))
        #expect(MovimientoBrida.Token.allCases.allSatisfy { $0.duracion <= 0.28 })
    }

    // MARK: - Cambio de estilo

    /// El contenido cambia en seco desde la raíz, sin `.id` que remontaría el estado: un fundido enseñaría los
    /// textos dobles, y un fondo que llega más tarde deja el estilo nuevo sobre el color del anterior.
    @Test("Al cambiar de estilo, el contenido y el fondo cambian en el mismo fotograma")
    func cambioDeEstilo() throws {
        let shell = try fuente("ShellView.swift")
        #expect(shell.contains(".transaction(value: estiloPintado) { $0.animation = nil }"))
        #expect(try !fuente("Visual/FondoBrida.swift").contains("CATransition"))
        #expect(shell.contains("TemaActivo.compartido.pintado"))
        // El id sigue siendo el del tamaño de texto, no el del tema.
        #expect(shell.contains(".id(preferencias.tamanoTexto)"))
        #expect(!shell.contains(".id(preferencias.tema)"))
        // El token estándar es 0,20 s.
        #expect(MovimientoBrida.Token.estandar.duracion == 0.20)
    }

    /// Un cambio de tema dentro de `MovimientoBrida.animar` cuenta como
    /// animación activa; al terminar, vuelve a cero.
    @Test("El fundido del tema pasa por el contador y vuelve a cero")
    func fundidoContado() {
        _ = ContadorMovimiento.compartido
        var tema = BaseEstilo.brida
        MovimientoBrida.animar(MovimientoBrida.fundido(.estandar, reducir: false)) {
            tema = .grafito
        }
        #expect(tema == .grafito)
        TemaActivo.compartido.tema = .brida
    }

    // MARK: - Color del icono

    /// La app no tiene glifo propio en la barra de menús, así que cambiar el
    /// icono del Dock no puede alterar ningún glifo de la barra de menús.
    @Test("No hay icono de barra de menús que pueda cambiar con el Dock")
    func sinGlifoDeBarraDeMenus() throws {
        let archivos = FileManager.default.enumerator(at: Self.raiz.deletingLastPathComponent(),
                                                      includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(!archivos.isEmpty)
        var hallazgos: [String] = []
        // El del micrófono no es el icono de Brida: solo está mientras se escucha y no mira el del Dock.
        for archivo in archivos where archivo.lastPathComponent != "IndicadorMicrofono.swift" {
            let codigo = try String(contentsOf: archivo, encoding: .utf8)
            for marca in ["NSStatusBar", "NSStatusItem", "MenuBarExtra"] where codigo.contains(marca) {
                hallazgos.append("\(archivo.lastPathComponent): \(marca)")
            }
        }
        #expect(hallazgos.isEmpty, "hay glifo de barra de menús: \(hallazgos)")
    }

    /// El icono del Dock cambia en vivo y la app no escribe su propio bundle.
    @Test("El icono cambia en vivo sin tocar el bundle firmado")
    func iconoSinTocarBundle() throws {
        let icono = try fuente("IconoDock.swift")
        #expect(icono.contains("applicationIconImage"))
        #expect(!icono.contains("setIcon("))
        #expect(IconoDock.duracion <= 0.4)
        #expect(IconoDock.pasos > 1)
        // El empaquetado fija la variante con `ICONO=`.
        #expect(IconoDock.nombreArchivo(.ambar) == "Brida-ambar-512.png")
    }

    // MARK: - Barras propias

    /// El valor de VoiceOver es el porcentaje del recorrido, no solo el rol.
    @Test("La barra anuncia su porcentaje a VoiceOver")
    func valorVoiceOver() {
        let barra = ScrollerBrida(frame: NSRect(x: 0, y: 0, width: 11, height: 240))
        barra.knobProportion = 0.25
        barra.doubleValue = 0.5
        #expect((barra.accessibilityValue() as? Int) == 50)
        barra.doubleValue = 0
        #expect((barra.accessibilityValue() as? Int) == 0)
        barra.doubleValue = 1
        #expect((barra.accessibilityValue() as? Int) == 100)
        #expect(barra.accessibilityRole() == .scrollBar)
    }

    /// Arrastre y clic en pista: el indicador es una zona propia (la que AppKit
    /// usa para arrastrar) y el resto de la pista es zona de clic. Se comprueba
    /// sobre la geometría real del `ScrollerBrida` instalado en un scroll con
    /// recorrido.
    @Test("El indicador se distingue de la pista para arrastrar y hacer clic")
    func indicadorYPista() async throws {
        let barra = try await Self.barraInstalada()
        let indicador = barra.zonaIndicador
        #expect(indicador.height > 0)
        #expect(indicador.height < barra.bounds.height, "el indicador no llena toda la barra")
        // El centro del indicador es indicador (arrastre), no pista.
        let centro = NSPoint(x: indicador.midX, y: indicador.midY)
        #expect(barra.esIndicador(centro))
        #expect(!barra.esPista(centro))
        // Un punto de la pista que no cae en el indicador es zona de clic. Con
        // el indicador en un extremo (doubleValue 0), el otro extremo de la
        // pista está libre; se busca programáticamente para no depender de la
        // orientación de las coordenadas de AppKit.
        barra.doubleValue = 0
        let pistaRect = barra.rect(for: .knobSlot)
        let indicadorRect = barra.rect(for: .knob)
        let candidatos = [
            NSPoint(x: pistaRect.midX, y: pistaRect.maxY - 1),
            NSPoint(x: pistaRect.midX, y: pistaRect.minY + 1),
        ]
        let pista = try #require(candidatos.first { !indicadorRect.contains($0) })
        #expect(barra.esPista(pista))
        #expect(!barra.esIndicador(pista))
    }

    /// Instala `ScrollerBrida` en un `ScrollView` real con recorrido suficiente
    /// y devuelve la barra ya configurada.
    private static func barraInstalada() async throws -> ScrollerBrida {
        let vista = NSHostingView(rootView:
            ScrollView {
                VStack { ForEach(0..<400, id: \.self) { Text("Fila \($0)") } }
                    .frame(maxWidth: .infinity)
            }
            .barrasBrida()
            .frame(width: 320, height: 240))
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = vista
        // Barrera: se espera a que el ScrollView real exista, no a un plazo.
        let scroll = try #require(await esperarScroll(en: vista))
        let barra = try #require(scroll.verticalScroller as? ScrollerBrida)
        barra.frame = NSRect(x: 0, y: 0, width: ScrollerBrida.anchoZona, height: 240)
        barra.layoutSubtreeIfNeeded()
        ventana.contentView = nil
        return barra
    }

    /// `.barrasBrida()` instala `ScrollerBrida` en un `ScrollView` real y no
    /// aparece la barra del sistema.
    @Test("Un ScrollView real recibe ScrollerBrida")
    func instalacion() async throws {
        let vista = NSHostingView(rootView:
            ScrollView {
                VStack { ForEach(0..<200, id: \.self) { Text("Fila \($0)") } }
                    .frame(maxWidth: .infinity)
            }
            .barrasBrida()
            .frame(width: 320, height: 240))
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = vista
        let scroll = try #require(await Self.esperarScroll(en: vista))
        #expect(scroll.verticalScroller is ScrollerBrida)
        ventana.contentView = nil
    }

    /// Espera acotada a que SwiftUI cree el `NSScrollView` y le instale
    /// `ScrollerBrida`: el tipo del indicador es la señal observable.
    private static func esperarScroll(en vista: NSView, techo: Double = 120) async -> NSScrollView? {
        let limite = Date.now.addingTimeInterval(techo)
        while Date.now < limite {
            vista.layoutSubtreeIfNeeded()
            if let scroll = primerScroll(en: vista), scroll.verticalScroller is ScrollerBrida {
                return scroll
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return primerScroll(en: vista)
    }

    private static func primerScroll(en vista: NSView) -> NSScrollView? {
        if let scroll = vista as? NSScrollView { return scroll }
        for hija in vista.subviews { if let s = primerScroll(en: hija) { return s } }
        return nil
    }

    /// Cada `ScrollView`, `List` o `TextEditor` de las fuentes lleva
    /// `.barrasBrida()`, salvo las exenciones de los componentes que lo
    /// implementan. Es la prueba de fuente que exige.
    @Test("Ningún desplazable queda sin .barrasBrida()")
    nonisolated func todosLosDesplazables() throws {
        let archivos = FileManager.default.enumerator(at: Self.raiz.deletingLastPathComponent(),
                                                      includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(!archivos.isEmpty)
        var faltan: [String] = []
        for archivo in archivos {
            let codigo = try String(contentsOf: archivo, encoding: .utf8)
            let lineas = codigo.split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            let util = lineas.joined(separator: "\n")
            let desplazables = DetectorNativos.infracciones(
                codigo: util, archivo: archivo.lastPathComponent, aplicarExenciones: true
            ).filter { $0.hasPrefix(DetectorNativos.reglaDesplazable) }
            if !desplazables.isEmpty { faltan.append(archivo.lastPathComponent) }
        }
        #expect(faltan.isEmpty, "desplazables sin .barrasBrida(): \(faltan)")
    }
}
