//
//  FilasRecicladasEnPantallaTests.swift — lo que una lista reciclada enseña de verdad, fotograma a fotograma
//
//  Cada fila lleva dos marcas, una en su contenido y otra en sus controles (`EnDosTiempos`). Tras cada fotograma entregado
//  se lee dónde está cada una y se compara con lo que la lista tendría que enseñar en ese sitio.
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Filas recicladas: lo que se ve", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct FilasRecicladasEnPantallaTests {
    struct Fila: Identifiable, Equatable { let id: String; var alto: CGFloat = 40 }

    @Observable @MainActor final class Datos {
        var filas: [Fila]
        var columnas = 1
        var ancho: CGFloat = 400
        var conFiltros = false
        @ObservationIgnored let desplazador = DesplazadorFocoFilasBrida()
        /// Lo que cada fila deja apuntado con el nombre de su dato, como el marco de arrastre o el origen de la ficha.
        @ObservationIgnored var apuntadas: [String: Int] = [:]
        @ObservationIgnored var foco: FocusState<String?>.Binding?
        @ObservationIgnored var focos: [String?] = []
        @ObservationIgnored var marcos: [String: () -> CGRect] = [:]
        @ObservationIgnored var pulsadas: [String] = []
        /// Las filas que creen tener el puntero encima.
        @ObservationIgnored var encima: Set<String> = []
        init(_ filas: [Fila]) { self.filas = filas }
        convenience init(_ cuantas: Int) { self.init((0..<cuantas).map { Fila(id: "d\($0)") }) }
    }

    final class Marca: NSView {
        var valor = ""
        override var isFlipped: Bool { true }
    }

    struct PintaMarca: NSViewRepresentable {
        let valor: String
        func makeNSView(context: Context) -> Marca { Marca() }
        func updateNSView(_ vista: Marca, context: Context) { vista.valor = valor }
    }

    struct Lista: View {
        let datos: Datos
        @FocusState private var foco: String?
        var body: some View {
            DesplazableBrida {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 60)
                        .overlay {
                            if datos.conFiltros {
                                ScrollView(.horizontal) { Color.clear.frame(width: 900, height: 20) }.barrasBrida()
                            }
                        }
                    FilasRecicladas(datos.filas, id: \.id, columnas: datos.columnas) { fila, _ in
                        HStack(spacing: 0) {
                            PintaMarca(valor: "c:\(fila.id)").frame(width: 20)
                            Button { datos.pulsadas.append(fila.id) } label: {
                                Text(verbatim: fila.id).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                                .buttonStyle(EstiloBotonPlanoBrida())
                                .focused($foco, equals: fila.id)
                            EnDosTiempos { PintaMarca(valor: "m:\(fila.id)").frame(width: 20) }
                        }
                        .frame(height: fila.alto)
                        .marcoArrastreBrida(fila.id) { datos.marcos[$0] = $1 } olvidar: { datos.marcos[$0] = nil }
                        .alCambiarDeDato(fila.id, poner: { datos.apuntadas[$0, default: 0] += 1 },
                                         quitar: { datos.apuntadas[$0] = nil })
                        .menuContextualBrida([AccionMenuBrida(titulo: fila.id) {}])
                        .onHover { if $0 { datos.encima.insert(fila.id) } else { datos.encima = [] } }
                    }
                    .zonaDeMenusBrida()
                    Color.clear.frame(height: 30)
                }
            }
            .environment(\.desplazadorFocoFilas, datos.desplazador)
            .frame(width: datos.ancho, height: 400)
            .onAppear { datos.foco = $foco }
            .onChange(of: foco) { _, nuevo in datos.focos.append(nuevo) }
        }
    }

    @MainActor final class Escena {
        let datos: Datos
        let host: NSHostingView<Lista>
        let ventana: VentanaArmazon

        init(_ datos: Datos) {
            _ = NSApplication.shared
            self.datos = datos
            host = NSHostingView(rootView: Lista(datos: datos))
            host.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
            ventana = VentanaArmazon(contentRect: NSRect(x: -30_000, y: -30_000, width: 500, height: 400), styleMask: [.borderless],
                                     backing: .buffered, defer: false)
            ventana.isReleasedWhenClosed = false
            ventana.contentView = host
            ventana.orderBack(nil)
        }

        func cerrar() {
            ventana.orderOut(nil)
            ventana.contentView = nil
        }

        var scroll: NSScrollView { Self.todas(NSScrollView.self, en: host).first! }

        static func todas<T: NSView>(_ tipo: T.Type, en vista: NSView) -> [T] {
            ((vista as? T).map { [$0] } ?? []) + vista.subviews.flatMap { todas(tipo, en: $0) }
        }

        func fotograma() async { await FotogramaPintado.esperar() }

        func asentar(_ veces: Int = 40) async {
            for _ in 0..<veces { await fotograma(); try? await Task.sleep(for: .milliseconds(4)) }
        }

        func ir(a y: CGFloat) {
            let tope = max(0, scroll.documentView!.frame.height - 400)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), tope)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        /// Las marcas de un tipo que tocan la ventana, de arriba abajo y de izquierda a derecha.
        func marcas(_ tipo: String) -> [(id: String, marco: CGRect)] {
            Self.todas(Marca.self, en: host).filter { $0.valor.hasPrefix(tipo) && !$0.isHiddenOrHasHiddenAncestor }
                .map { (String($0.valor.dropFirst(2)), $0.convert($0.bounds, to: scroll.contentView).offsetBy(dx: 0, dy: -scroll.contentView.bounds.minY)) }
                .filter { $0.1.maxY > 0.5 && $0.1.minY < 399.5 && $0.1.height > 0 }
                .sorted { abs($0.1.minY - $1.1.minY) > 1 ? $0.1.minY < $1.1.minY : $0.1.minX < $1.1.minX }
        }

        /// Qué está mal en lo que se ve ahora mismo; vacío si nada.
        func fallos(_ cuando: String) -> [String] {
            let contenido = marcas("c:"), controles = marcas("m:"), ids = datos.filas.map(\.id)
            var fallos: [String] = []
            if contenido.map(\.id) != controles.map(\.id) {
                fallos.append("\(cuando): controles de otra fila: \(contenido.map(\.id)) frente a \(controles.map(\.id))")
            }
            guard let primera = contenido.first else {
                if !ids.isEmpty, scroll.contentView.bounds.minY < scroll.documentView!.frame.height - 30 { fallos.append("\(cuando): no se ve ninguna fila") }
                return fallos
            }
            guard let desde = ids.firstIndex(of: primera.id) else { return fallos + ["\(cuando): enseña \(primera.id), que ya no está"] }
            if contenido.map(\.id) != Array(ids[desde...].prefix(contenido.count)) {
                fallos.append("\(cuando): fuera de orden desde \(desde): \(contenido.map(\.id))")
            }
            if desde > 0, primera.marco.minY > 1 { fallos.append("\(cuando): hueco de \(primera.marco.minY) por arriba") }
            let ultima = contenido.last!
            if ids.last != ultima.id, ultima.marco.maxY < 399 { fallos.append("\(cuando): hueco por abajo desde \(ultima.marco.maxY)") }
            return fallos
        }
    }

    // MARK: Nunca el dato de otra

    @Test("Ningún fotograma enseña una fila de menos, fuera de sitio o con los controles de otra", arguments: [(0, 1), (1, 1), (7, 1), (500, 1), (5_000, 1), (500, 4)])
    func cadaFotograma(cuantas: Int, columnas: Int) async {
        let datos = Datos(cuantas)
        datos.columnas = columnas
        let escena = Escena(datos)
        defer { escena.cerrar() }
        await escena.asentar()
        var fallos = escena.fallos("al abrir")
        // Despacio, deprisa y a saltos, hacia abajo y hacia arriba.
        for paso in [CGFloat(6), 33, 170, 900, -33, -170, 33] {
            for vez in 0..<25 {
                escena.ir(a: escena.scroll.contentView.bounds.minY + paso)
                await escena.fotograma()
                fallos += escena.fallos("paso de \(paso), \(vez)")
            }
        }
        for destino in [CGFloat.greatestFiniteMagnitude, 0, 9_000, 200, .greatestFiniteMagnitude, 3_000] {
            escena.ir(a: destino)
            for vez in 0..<4 {
                await escena.fotograma()
                fallos += escena.fallos("salto a \(destino), \(vez)")
            }
        }
        #expect(fallos.isEmpty, "\(fallos.count): \(fallos.prefix(4))")
    }

    @Test("Con la lista a media altura, cambiar los datos no deja ni un fotograma con otra fila", arguments: [1, 3])
    func cambiosAMediaAltura(columnas: Int) async {
        let datos = Datos(900)
        datos.columnas = columnas
        let escena = Escena(datos)
        defer { escena.cerrar() }
        await escena.asentar()
        var fallos: [String] = []
        func cambio(_ nombre: String, _ cambiar: () -> Void) async {
            cambiar()
            for vez in 0..<8 {
                await escena.fotograma()
                fallos += escena.fallos("\(nombre), \(vez)")
            }
            await escena.asentar(25)
            fallos += escena.fallos("\(nombre), quieta")
            let puestas = Set(EscenaIds.puestas(escena.host))
            let olvidadas = puestas.filter { datos.apuntadas[$0] == nil || datos.marcos[$0] == nil }
            if !olvidadas.isEmpty { fallos.append("\(nombre): puestas sin apuntar \(olvidadas.sorted().prefix(6))") }
            let sobran = Set(datos.marcos.keys).subtracting(puestas)
            if !sobran.isEmpty { fallos.append("\(nombre): apuntadas sin estar puestas \(sobran.sorted().prefix(6))") }
        }
        let todas = datos.filas
        escena.ir(a: 5_000)
        await escena.asentar(25)
        await cambio("del revés") { datos.filas.reverse() }
        await cambio("entran tres por arriba") { datos.filas.insert(contentsOf: (0..<3).map { Fila(id: "n\($0)") }, at: 0) }
        await cambio("se borra lo que se ve") {
            let vistas = Set(escena.marcas("c:").map(\.id))
            datos.filas.removeAll { vistas.contains($0.id) }
        }
        await cambio("se borra una") { datos.filas.remove(at: 140) }
        await cambio("filtrar a las pares") { datos.filas = datos.filas.filter { $0.id.hasSuffix("0") || $0.id.hasSuffix("4") } }
        let vista = escena.marcas("c:").first?.id
        await cambio("filtrar a tres, una ya puesta") { datos.filas = datos.filas.filter { $0.id == vista || $0.id == "d4" || $0.id == "d880" } }
        await cambio("a ninguna") { datos.filas = [] }
        await cambio("todas otra vez") { datos.filas = todas }
        escena.ir(a: 4_000)
        await escena.asentar(25)
        await cambio("otras columnas") { datos.columnas = columnas == 1 ? 4 : 1 }
        await cambio("otro ancho") { datos.ancho = 300 }
        // Con la lista en marcha.
        for vez in 0..<30 {
            escena.ir(a: escena.scroll.contentView.bounds.minY + 33)
            if vez.isMultiple(of: 5) { datos.filas.insert(Fila(id: "llega\(vez)"), at: vez * 7) }
            await escena.fotograma()
            fallos += escena.fallos("llegan datos en marcha, \(vez)")
        }
        #expect(fallos.isEmpty, "\(fallos.count): \(fallos.prefix(8))")
    }

    enum EscenaIds {
        static func puestas(_ vista: NSView) -> [String] {
            Escena.todas(Marca.self, en: vista).filter { $0.valor.hasPrefix("c:") }.map { String($0.valor.dropFirst(2)) }
        }
    }

    // MARK: Ratón

    @Test("Con la lista en marcha, el clic, el clic derecho y el arrastre van a la fila que hay bajo el puntero")
    func punteroEnMarcha() async throws {
        let datos = Datos(2_000)
        let escena = Escena(datos)
        defer { escena.cerrar() }
        await escena.asentar()
        let menu = PresentadorMenuBrida.compartido
        menu.mostrarEnPantalla = false
        defer { menu.cerrar(animar: false); menu.mostrarEnPantalla = true }
        // El centro de la lista; la ventana cuenta desde abajo.
        let punto = CGPoint(x: 150, y: 200)
        func evento(_ tipo: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: tipo, location: punto, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: escena.ventana.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let detector = try #require(Escena.todas(DetectorClicDerecho.Vista.self, en: escena.host).first)
        for vez in 0..<8 {
            for _ in 0..<9 {
                escena.ir(a: escena.scroll.contentView.bounds.minY + 41)
                await escena.fotograma()
            }
            #expect(datos.desplazador.movimiento.activo)
            let debajo = try #require(escena.marcas("c:").first { $0.marco.minY <= 200 && $0.marco.maxY > 200 }).id
            #expect(datos.marcos.first { $0.value().contains(CGPoint(x: 150, y: 200)) }?.key == debajo)
            if vez.isMultiple(of: 2) {
                datos.pulsadas = []
                NSApp.sendEvent(try evento(.leftMouseDown))
                NSApp.sendEvent(try evento(.leftMouseUp))
                #expect(await esperarConPlazo(plazo: .seconds(10)) { await !datos.pulsadas.isEmpty })
                #expect(datos.pulsadas == [debajo])
            } else {
                #expect(detector.acepta?(detector.convert(punto, from: nil)) == true)
                detector.rightMouseDown(with: try evento(.rightMouseDown))
                #expect(await esperarConPlazo(plazo: .seconds(10)) { await menu.acciones.first?.titulo == debajo },
                        "ofrece \(menu.acciones.first?.titulo ?? "nada") y debajo está \(debajo)")
                menu.cerrar(animar: false)
            }
        }
    }

    @Test("Con el puntero quieto, la fila señalada es la que hay debajo tras desplazar y tras cambiar los datos")
    func punteroQuieto() async throws {
        let datos = Datos(600)
        let escena = Escena(datos)
        defer { escena.cerrar() }
        await escena.asentar()
        func debajo() -> String? { escena.marcas("c:").first { $0.marco.minY <= 200 && $0.marco.maxY > 200 }?.id }
        func senalada() async -> Bool { await esperarConPlazo(plazo: .seconds(4)) { await datos.encima == Set([debajo()].compactMap(\.self)) } }
        // Fuera de la pantalla nadie manda estos avisos: se le dan a la vista como los daría la ventana.
        for x in [140.0, 150] {
            escena.host.mouseMoved(with: try #require(NSEvent.mouseEvent(
                with: .mouseMoved, location: NSPoint(x: x, y: 200), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: escena.ventana.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
            await escena.asentar(5)
        }
        escena.ir(a: 3_000)
        #expect(await senalada(), "al desplazar: \(datos.encima) y debajo \(debajo() ?? "")")
        let quitadas = Set(escena.marcas("c:").map(\.id))
        datos.filas.removeAll { quitadas.contains($0.id) }
        #expect(await senalada(), "al borrar: \(datos.encima) y debajo \(debajo() ?? "")")
    }

    // MARK: Teclado

    @Test("El teclado sigue en su fila aunque la lista cambie de orden, le entren datos o se aleje")
    func elFocoNoCambiaDeFila() async throws {
        let datos = Datos(300)
        let escena = Escena(datos)
        defer { escena.cerrar() }
        await escena.asentar()
        let foco = try #require(datos.foco)
        foco.wrappedValue = "d4"
        #expect(await esperarConPlazo(plazo: .seconds(20)) { await datos.focos.last == "d4" })
        datos.focos = []
        datos.filas.insert(Fila(id: "nueva"), at: 0)
        await escena.asentar()
        datos.filas.shuffle()
        await escena.asentar()
        escena.ir(a: 6_000)
        await escena.asentar()
        #expect(datos.focos.isEmpty, "el foco pasó por \(datos.focos)")
        #expect(foco.wrappedValue == "d4")
    }

    @Test("Con una flecha mantenida, la fila del teclado se ve siempre")
    func flechaMantenida() async throws {
        let datos = Datos(400)
        let escena = Escena(datos)
        defer { escena.cerrar() }
        await escena.asentar()
        let foco = try #require(datos.foco), ids = datos.filas.map(\.id)
        var activa: String?, escondidas: [String] = []
        for direccion in [DireccionNavegacionFilas.abajo, .arriba] {
            for _ in 0..<70 {
                NavegacionFilasBrida.mover(direccion, desde: activa, ids: ids, columnas: 1, foco: foco, activa: &activa,
                                           desplazador: datos.desplazador)
                // Una tecla mantenida repite unas treinta veces por segundo.
                try? await Task.sleep(for: .milliseconds(33))
                await escena.fotograma()
                let entera = escena.marcas("c:").contains { $0.id == activa && $0.marco.minY > -1 && $0.marco.maxY < 401 }
                if !entera { escondidas.append(activa ?? "ninguna") }
            }
        }
        #expect(activa == "d0" || activa == "d1", "\(activa ?? "nada")")
        #expect(escondidas.isEmpty, "\(escondidas.count) de 140: \(escondidas.prefix(12))")
    }

    @Test("Parada, las filas puestas van seguidas: ninguna se queda a miles de puntos en el camino de Tab y de VoiceOver", arguments: [1, 3])
    func seguidas(columnas: Int) async {
        let datos = Datos(1_500)
        datos.columnas = columnas
        let escena = Escena(datos)
        defer { escena.cerrar() }
        await escena.asentar()
        let ids = datos.filas.map(\.id)
        for destino in [CGFloat(2_000), 9_000, .greatestFiniteMagnitude, 500, 0] {
            escena.ir(a: destino)
            #expect(await esperarConPlazo(plazo: .seconds(20)) {
                await MainActor.run {
                    let puestos = EscenaIds.puestas(escena.host).compactMap(ids.firstIndex).sorted()
                    return puestos == Array(puestos[0]...puestos[puestos.count - 1])
                }
            }, "en \(destino): \(EscenaIds.puestas(escena.host).compactMap(ids.firstIndex).sorted())")
        }
    }

    // MARK: Sitio

    @Test("Al subir por filas aún sin medir, lo que se ve se mueve lo que se pide y no a saltos")
    func subirSinSaltos() async throws {
        let filas = (0..<600).map { Fila(id: "d\($0)", alto: $0.isMultiple(of: 5) ? 120 : ($0.isMultiple(of: 3) ? 64 : 40)) }
        let datos = Datos(filas)
        let escena = Escena(datos)
        defer { escena.cerrar() }
        await escena.asentar()
        escena.ir(a: 12_000)
        await escena.asentar()
        var saltos: [String] = []
        for vez in 0..<150 {
            let antes = Dictionary(uniqueKeysWithValues: escena.marcas("c:").map { ($0.id, $0.marco.minY) })
            escena.ir(a: escena.scroll.contentView.bounds.minY - 20)
            await escena.fotograma()
            for marca in escena.marcas("c:") {
                if let y = antes[marca.id], abs(marca.marco.minY - y - 20) > 1.5 {
                    saltos.append("\(vez): \(marca.id) se mueve \(marca.marco.minY - y)")
                    break
                }
            }
        }
        #expect(saltos.isEmpty, "\(saltos.count): \(saltos.prefix(6))")
    }

    @Test("Un dato que llega o se va por arriba no pierde los altos ya medidos")
    func conservaLoMedido() async {
        let reparto = RepartoHuecos(altoEstimado: 50, calma: .milliseconds(20)) { await Task.yield() }
        reparto.poner(ids: (0..<30).map { "d\($0)" }, columnas: 1, espacio: 0)
        for fila in 0..<30 { reparto.medidas.poner(fila == 3 ? 300 : 50, fila: fila) }
        reparto.poner(ids: ["nueva"] + (0..<30).map { "d\($0)" }, columnas: 1, espacio: 0)
        #expect(reparto.medidas.alto(4) == 300)
        #expect(reparto.medidas.alto(5) == 50)
        reparto.poner(ids: (0..<30).filter { $0 != 1 }.map { "d\($0)" }, columnas: 1, espacio: 0)
        #expect(reparto.medidas.alto(2) == 300)
    }

    // MARK: Ventana

    @Test("Que se vaya un desplazable de dentro no impide que la lista sujete la ventana al moverse")
    func filtrosQueSeVan() async {
        let datos = Datos(500)
        datos.conFiltros = true
        let escena = Escena(datos)
        defer { escena.cerrar() }
        await escena.asentar()
        datos.conFiltros = false
        await escena.asentar()
        var sujeta = 0
        for _ in 0..<10 {
            escena.ir(a: escena.scroll.contentView.bounds.minY + 33)
            await escena.fotograma()
            if !escena.ventana.isMovable { sujeta += 1 }
        }
        #expect(sujeta >= 8, "\(sujeta) de 10")
        #expect(await esperarConPlazo(plazo: .seconds(20)) { await escena.ventana.isMovable })
    }

    @Test("Cerrar la sección con la lista en marcha no deja la ventana sujeta")
    func seVaEnMarcha() async {
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 200, height: 100), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        var movimiento: MovimientoLista? = MovimientoLista()
        movimiento?.ventana = ventana
        movimiento?.pulso()
        #expect(!ventana.isMovable)
        movimiento = nil
        #expect(await esperarConPlazo(plazo: .seconds(10)) { await ventana.isMovable }, "la ventana se queda sin poder moverse")
    }
}
