//
//  FocoSinSaltosTests.swift — la app solo se desplaza por el foco cuando la persona lo mueve con el teclado
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

/// Una lista con foco propio, a la que le llegan datos como a las de la app.
@Observable
@MainActor
private final class DatosLista {
    var filas: [String]
    /// Cambiarla obliga a crear otra vez todos los controles, como al sustituir una instantánea por la lectura viva.
    var version = 0
    init(_ total: Int) { filas = (0..<total).map { "fila-\($0)" } }
}

private struct ListaConFoco: View {
    let datos: DatosLista
    var perezosa = false
    @FocusState private var foco: String?

    var body: some View {
        ScrollView(.vertical) {
            if perezosa {
                LazyVStack(alignment: .leading, spacing: 0) { filas }
            } else {
                VStack(alignment: .leading, spacing: 0) { filas }
            }
        }
        .barrasBrida()
    }

    private var filas: some View {
        ForEach(datos.filas, id: \.self) { fila in
            Button(fila) {}
                .buttonStyle(EstiloBotonPlanoBrida())
                .focused($foco, equals: fila)
                .frame(height: 30)
                .id("\(fila)-\(datos.version)")
        }
    }
}

/// Una ventana con la lista y el último evento que la app «ha recibido».
@MainActor
private final class EscenaLista {
    let ventana: NSWindow
    let host: NSHostingView<AnyView>
    var evento: NSEvent?

    init(_ vista: some View, alto: CGFloat = 300) {
        _ = NSApplication.shared
        host = NSHostingView(rootView: AnyView(vista.frame(width: 400, height: alto)))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: alto)
        // Se declara siempre principal: otra prueba que active su ventana no le quita el foco.
        ventana = VentanaArmazon(contentRect: NSRect(x: -30_000, y: -30_000, width: 400, height: alto),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        FocoALaVista.vigilar(ventana) { [weak self] in self?.evento }
        ventana.contentView = host
        ventana.orderBack(nil)
    }

    func cerrar() {
        ventana.contentView = nil
        ventana.close()
    }

    func asentar(_ ms: Int = 120) async {
        for _ in 0..<max(1, ms / 10) {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    var scroll: NSScrollView? {
        func buscar(_ vista: NSView) -> NSScrollView? {
            (vista as? NSScrollView) ?? vista.subviews.lazy.compactMap(buscar).first
        }
        return buscar(host)
    }

    var altura: CGFloat { scroll?.contentView.bounds.minY ?? -1 }

    func desplazar(a y: CGFloat) {
        guard let scroll else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    static func evento(_ tipo: NSEvent.EventType, hace segundos: TimeInterval = 0) -> NSEvent? {
        let hora = ProcessInfo.processInfo.systemUptime - segundos
        switch tipo {
        case .keyDown, .keyUp, .flagsChanged:
            return NSEvent.keyEvent(with: tipo, location: .zero, modifierFlags: [], timestamp: hora, windowNumber: 0,
                                    context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)
        case .scrollWheel:
            return CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -10, wheel2: 0, wheel3: 0)
                .flatMap(NSEvent.init(cgEvent:))
        case .mouseEntered, .mouseExited:
            return NSEvent.enterExitEvent(with: tipo, location: .zero, modifierFlags: [], timestamp: hora, windowNumber: 0,
                                          context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
        case .appKitDefined, .systemDefined, .applicationDefined, .periodic:
            return NSEvent.otherEvent(with: tipo, location: .zero, modifierFlags: [], timestamp: hora, windowNumber: 0,
                                      context: nil, subtype: 0, data1: 0, data2: 0)
        default:
            return NSEvent.mouseEvent(with: tipo, location: .zero, modifierFlags: [], timestamp: hora, windowNumber: 0,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
    }
}

@Suite("Foco sin saltos", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct FocoSinSaltosTests {
    @Test("Con el teclado se enseña lo que recibe el foco",
          arguments: [NSEvent.EventType.keyDown, .keyUp, .flagsChanged])
    func conTeclado(tipo: NSEvent.EventType) async throws {
        #expect(try await salto(tipo) > 0)
    }

    @Test("Con el ratón, la rueda o sin que nadie toque nada, la lista no se mueve",
          arguments: [NSEvent.EventType.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                      .otherMouseUp, .mouseMoved, .mouseEntered, .mouseExited, .scrollWheel, .appKitDefined, .systemDefined])
    func sinTeclado(tipo: NSEvent.EventType) async throws {
        #expect(try await salto(tipo) == 0)
    }

    /// Cuánto se desplaza la lista al enfocar una fila que no se ve, si lo último que pasó fue `tipo`.
    private func salto(_ tipo: NSEvent.EventType) async throws -> CGFloat {
        let escena = EscenaLista(ListaConFoco(datos: DatosLista(60)))
        defer { escena.cerrar() }
        await escena.asentar()
        let fila = try #require(escena.host.paradasDeTab().dropFirst(40).first)
        escena.evento = try #require(EscenaLista.evento(tipo), "\(tipo.rawValue)")
        #expect(escena.ventana.makeFirstResponder(fila))
        await escena.asentar()
        return escena.altura
    }

    @Test("Llegan datos nuevos con el foco fuera de la vista: la lista se queda donde la persona la dejó",
          arguments: [NSEvent.EventType.keyDown, .scrollWheel], [false, true])
    func datosNuevos(ultimo: NSEvent.EventType, recreados: Bool) async throws {
        let datos = DatosLista(60)
        let escena = EscenaLista(ListaConFoco(datos: datos))
        defer { escena.cerrar() }
        await escena.asentar()
        escena.evento = try #require(EscenaLista.evento(.keyDown))
        #expect(escena.ventana.makeFirstResponder(try #require(escena.host.paradasDeTab().dropFirst(3).first)))
        await escena.asentar()
        escena.desplazar(a: 900)
        await escena.asentar()
        #expect(escena.altura == 900)
        // La persona no ha vuelto a tocar el teclado desde hace un rato.
        escena.evento = try #require(EscenaLista.evento(ultimo, hace: 30))
        for vuelta in 0..<4 {
            if recreados { datos.version += 1 } else { datos.filas.append("nueva-\(vuelta)") }
            await escena.asentar()
        }
        #expect(escena.altura == 900, "foco en \(String(describing: escena.ventana.firstResponder))")
    }

    @Test("Una hoja que devuelve el foco tras cerrarla con el ratón no mueve la página")
    func alCerrarUnaHoja() async throws {
        let escena = EscenaLista(ListaConFoco(datos: DatosLista(60)))
        defer { escena.cerrar() }
        await escena.asentar()
        let fila = try #require(escena.host.paradasDeTab().first)
        escena.evento = try #require(EscenaLista.evento(.keyDown))
        #expect(escena.ventana.makeFirstResponder(fila))
        escena.desplazar(a: 600)
        escena.ventana.makeFirstResponder(nil)
        await escena.asentar()
        escena.evento = try #require(EscenaLista.evento(.mouseMoved))
        #expect(escena.ventana.makeFirstResponder(fila))
        await escena.asentar()
        #expect(escena.altura == 600)
    }

    @Test("Escribir en un campo que se ve no mueve la página, aunque cambie lo de debajo")
    func alEscribir() async throws {
        let datos = DatosLista(60)
        let escena = EscenaLista(PaginaConCampo(datos: datos))
        defer { escena.cerrar() }
        await escena.asentar()
        let campo = try #require(escena.host.recorridoDeTab().compactMap { $0 as? NSTextField }.first)
        escena.evento = try #require(EscenaLista.evento(.keyDown))
        #expect(escena.ventana.makeFirstResponder(campo))
        await escena.asentar()
        escena.desplazar(a: 40)
        await escena.asentar()
        for letra in ["f", "a", "r", "o"] {
            // SwiftUI comparte un editor entre las ventanas del proceso: otra prueba puede habérselo llevado.
            if !(escena.ventana.firstResponder is NSTextView) { escena.ventana.makeFirstResponder(campo) }
            let editor = try #require(escena.ventana.firstResponder as? NSTextView)
            editor.insertText(letra, replacementRange: NSRange(location: NSNotFound, length: 0))
            datos.filas.removeLast(5)
            await escena.asentar(60)
            #expect(escena.altura == 40, "Tras escribir «\(letra)»")
        }
    }

    @Test("Una fila a ras del borde, con la fracción de punto del redondeo, ya se ve")
    func tolerancia() {
        #expect(FocoALaVista.desplazamiento(de: 380...400.3, en: 0...400, contenido: 0...900) == 0)
        #expect(FocoALaVista.desplazamiento(de: 99.7...130, en: 100...500, contenido: 0...900) == 0)
        #expect(FocoALaVista.desplazamiento(de: 380...402, en: 0...400, contenido: 0...900) == 2 + FocoALaVista.margen)
    }

    @Test("Dentro de otro desplazamiento cuenta solo lo que el de dentro deja ver")
    func anidados() {
        let fuera = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        let pagina = PaginaVolteada(frame: NSRect(x: 0, y: 0, width: 300, height: 2_000))
        fuera.documentView = pagina
        let caja = NSScrollView(frame: NSRect(x: 0, y: 450, width: 300, height: 100))
        pagina.addSubview(caja)
        // Un texto largo, desplazado por dentro: por arriba asoma detrás de lo que ya se ve de la página.
        let texto = PaginaVolteada(frame: NSRect(x: 0, y: 0, width: 300, height: 600))
        caja.documentView = texto
        caja.contentView.scroll(to: NSPoint(x: 0, y: 300))
        FocoALaVista.mostrar(texto)
        #expect(caja.contentView.bounds.minY == 300, "Lo de dentro ya ocupa toda su caja")
        #expect(fuera.contentView.bounds.minY == 166, "La caja (450…550) entra entera con su margen")
    }

    @Test("En una lista de miles de filas, enseñar la que recibe el foco cuesta lo mismo que en una corta")
    func listaLarga() async throws {
        var medias: [Int: Double] = [:]
        for total in [100, 10_000] {
            let escena = EscenaLista(ListaConFoco(datos: DatosLista(total), perezosa: true))
            defer { escena.cerrar() }
            await escena.asentar(300)
            let fila = try #require(escena.host.paradasDeTab().dropFirst(2).first)
            let reloj = ContinuousClock()
            // Lo que hace cada cambio de foco: maquetar, rehacer el recorrido y mirar si la fila se ve.
            let coste = reloj.measure {
                for _ in 0..<200 {
                    escena.ventana.layoutIfNeeded()
                    escena.ventana.recalculateKeyViewLoop()
                    FocoALaVista.mostrar(fila)
                }
            }
            medias[total] = coste / .seconds(1) / 200
        }
        // Un fotograma a 120 Hz dura 8,3 ms.
        #expect(try #require(medias[10_000]) < 0.004, "\(medias)")
    }

    @Test("Lo que tapa una franja fija del pie sube hasta verse entero")
    func bajoUnaFranja() async throws {
        let escena = EscenaLista(ListaConFoco(datos: DatosLista(60)).safeAreaInset(edge: .bottom, spacing: 0) {
            Color.black.frame(height: 90)
        })
        defer { escena.cerrar() }
        await escena.asentar()
        // Dentro de la ventana (240…270 de 300), pero detrás de la franja, que empieza en 210.
        let fila = try #require(escena.host.paradasDeTab().dropFirst(8).first)
        escena.evento = try #require(EscenaLista.evento(.keyDown))
        #expect(escena.ventana.makeFirstResponder(fila))
        await escena.asentar()
        let scroll = try #require(escena.scroll)
        let marco = fila.convert(fila.bounds, to: scroll.contentView)
        #expect(marco.maxY <= FocoALaVista.zonaVisible(de: scroll).maxY, "\(marco)")
        #expect(escena.altura > 0)
    }

    /// Ajustes es una pila perezosa de paneles muy distintos: al llegar lejos, sus alturas estimadas cambian y todo se
    /// recoloca. Un solo salto: al repetirlo ya están medidas y no pasaría nada.
    @Test("Un salto desde arriba hasta el final de Ajustes, como con Mayús+Tab, deja el control a la vista")
    func saltoLargo() async throws {
        let escena = EscenaArmazon(seccion: "ajustes")
        defer { escena.cerrar() }
        let nombre = TextosZona02b.texto("zona02b.importarexportarvistaswift.040")
        // Ajustes monta sus paneles por piezas (uno por turno): se espera a que aparezca el último sin desplazarlo.
        var inicial = escena.nodos().first { $0.texto == nombre }
        for _ in 0..<120 where inicial == nil {
            await escena.asentar(50)
            inicial = escena.nodos().first { $0.texto == nombre }
        }
        let casilla = try #require(inicial)
        #expect(casilla.visible.isEmpty, "Está lejos")
        let control = try #require(escena.host.paradasDeTab().first {
            abs($0.bounds.width - casilla.marco.width) < 1 && abs($0.bounds.height - casilla.marco.height) < 1
        })
        #expect(escena.ventana.makeFirstResponder(control))
        // Se mira por accesibilidad y sin `asentar`: rehacer aquí el recorrido de Tab le haría el trabajo al vigilante.
        var visto = casilla
        for _ in 0..<80 where visto.visible.height < visto.marco.height - 1 {
            escena.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            visto = try #require(escena.nodos().first { $0.texto == nombre })
        }
        #expect(visto.visible.height >= visto.marco.height - 1, "Se ve \(visto.visible) de \(visto.marco)")
    }

    @Test("Si la persona usa la rueda justo después de la tecla, manda ella")
    func ruedaTrasLaTecla() async throws {
        let escena = EscenaLista(ListaConFoco(datos: DatosLista(60)))
        defer { escena.cerrar() }
        await escena.asentar()
        let ultima = try #require(escena.host.paradasDeTab().last)
        escena.evento = try #require(EscenaLista.evento(.keyDown))
        #expect(escena.ventana.makeFirstResponder(ultima))
        escena.evento = try #require(EscenaLista.evento(.scrollWheel))
        await escena.asentar()
        #expect(escena.altura == 0)
    }

    @Test("Enseñar el control no cambia el orden de Tab, tampoco si una hoja desplazada crece con botones detrás")
    func ordenDeTab() async throws {
        let datos = DatosLista(0)
        let escena = EscenaLista(HojaSobrePagina(datos: datos), alto: 400)
        defer { escena.cerrar() }
        await escena.asentar(300)
        escena.evento = try #require(EscenaLista.evento(.keyDown))
        let botones = escena.host.paradasDeTab()
        // Se lee la cadena sin pulsar Tab: AppKit también la rehace al pulsarlo, y aquí se mira solo lo que hace el vigilante.
        func cadena() -> [ObjectIdentifier] {
            var vistos: Set<NSView> = []
            return sequence(first: botones[0], next: \.nextKeyView).prefix { vistos.insert($0).inserted }.map(ObjectIdentifier.init)
        }
        let orden = cadena()
        #expect(orden.count >= botones.count)
        #expect(escena.ventana.makeFirstResponder(try #require(botones.last)))
        await escena.asentar(100)
        #expect(escena.altura > 100, "La hoja está desplazada")
        // Llega un texto al final: cambia el alto de la hoja, no sus botones.
        datos.filas.append("nueva")
        await escena.asentar(100)
        #expect(escena.ventana.makeFirstResponder(botones[botones.count - 2]))
        await escena.asentar(100)
        #expect(cadena() == orden)
    }

    @Test("Al bajar con flechas hasta pasar del borde, el vigilante no añade otro salto al de la lista")
    func flechas() async throws {
        let vigilada = try await bajarConFlechas(.keyDown)
        #expect(vigilada.last ?? 0 > 0, "Las flechas pasan de la primera pantalla: \(vigilada)")
        #expect(vigilada == vigilada.sorted(), "\(vigilada)")
        // Con un evento de ratón el vigilante no actúa: es lo que hace la lista sola.
        #expect(try await bajarConFlechas(.mouseMoved) == vigilada)
    }

    /// Dónde queda la página tras cada flecha, hasta la primera fila que no estaba creada.
    private func bajarConFlechas(_ ultimo: NSEvent.EventType) async throws -> [CGFloat] {
        let sonda = SondaFoco()
        let escena = EscenaLista(ListaConFlechas(ids: (0..<2_000).map { "fila-\($0)" }, sonda: sonda))
        defer { escena.cerrar() }
        await escena.asentar(300)
        escena.evento = try #require(EscenaLista.evento(ultimo))
        #expect(escena.ventana.makeFirstResponder(try #require(escena.host.paradasDeTab().first)))
        await escena.asentar()
        let flecha = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: escena.ventana.windowNumber, context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
            isARepeat: false, keyCode: 125))
        var alturas = [escena.altura]
        for paso in 1...9 {
            escena.ventana.sendEvent(flecha)
            // Una fila sin crear recibe el foco cuando la lista la crea: se espera al hecho, no a un plazo.
            for _ in 0..<500 where sonda.foco != "fila-\(paso)" { await escena.asentar(10) }
            try #require(sonda.foco == "fila-\(paso)", "La flecha \(paso) deja el foco en \(sonda.foco ?? "nada")")
            await escena.asentar(100)
            alturas.append(escena.altura)
        }
        return alturas
    }
}

/// Lo que dice el `FocusState` de la lista: AppKit no siempre lo refleja en una fila recién creada.
@MainActor
private final class SondaFoco {
    var foco: String?
}

private struct ListaConFlechas: View {
    static let alto: CGFloat = 37.5
    let ids: [String]
    let sonda: SondaFoco
    @State private var desplazador = DesplazadorFocoFilasBrida()
    @State private var activa: String?
    @FocusState private var foco: String?

    var body: some View {
        DesplazableBrida {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(ids, id: \.self) { id in
                    Button(id) {}
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, minHeight: Self.alto, alignment: .leading)
                        .filaNavegableBrida(foco: $foco, id: id, abrir: {}, volver: {}, mover: mover, enfocable: false)
                        .id(id)
                }
            }
            .scrollTargetLayout()
        }
        .environment(\.desplazadorFocoFilas, desplazador)
        .onChange(of: foco) { _, nuevo in sonda.foco = nuevo }
    }

    private func mover(_ direccion: DireccionNavegacionFilas) -> Bool {
        NavegacionFilasBrida.mover(direccion, desde: foco ?? activa, ids: ids, columnas: 1, foco: $foco, activa: &activa,
                                     desplazador: desplazador)
    }
}

private struct HojaSobrePagina: View {
    let datos: DatosLista

    var body: some View {
        ZStack {
            VStack { ForEach(0..<5, id: \.self) { Button("Detrás \($0)") {}.buttonStyle(EstiloBotonPlanoBrida()) } }
            ScrollView(.vertical) {
                VStack(alignment: .leading) {
                    ForEach(0..<30, id: \.self) { Button("Hoja \($0)") {}.buttonStyle(.bridaSecundario) }
                    ForEach(datos.filas, id: \.self) { Text($0).frame(height: 40) }
                }
            }
            .barrasBrida()
            .frame(width: 300, height: 320)
            .background(Estilo.fondo)
        }
    }
}

private final class PaginaVolteada: NSView {
    override var isFlipped: Bool { true }
}

private struct PaginaConCampo: View {
    let datos: DatosLista
    @State private var texto = ""

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 120)
                TextField("Buscar", text: $texto).frame(height: 30)
                ForEach(datos.filas, id: \.self) { Text($0).frame(height: 30) }
            }
        }
        .barrasBrida()
    }
}
