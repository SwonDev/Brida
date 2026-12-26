//
//  FilasRecicladasTests.swift — una lista larga con pocas vistas enseña siempre el dato que toca
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Filas recicladas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct FilasRecicladasTests {
    // MARK: Medidas

    @Test("Lo que falta por medir cuenta con el alto medio, y lo medido con el suyo")
    func medidas() {
        let medidas = MedidasFilas(estimado: 50)
        medidas.empezar(filas: 10, espacio: 10)
        #expect(medidas.total == 590)
        medidas.poner(30, fila: 0)
        #expect(medidas.total == 390, "la primera medida sustituye a la suposición")
        medidas.poner(130, fila: 1)
        #expect(medidas.inicio(2) == 180)
        #expect(medidas.filas(desde: 0, hasta: 39) == 0..<1)
        #expect(medidas.filas(desde: 45, hasta: 190) == 1..<3)
        #expect(medidas.filas(desde: 10_000, hasta: 10_400) == 9..<10)
        // La fila 1 va de 40 a 170: con menos de la mitad a la vista, la primera es la siguiente.
        #expect(medidas.primeraALaVista(desde: 100, hasta: 500) == 1)
        #expect(medidas.primeraALaVista(desde: 110, hasta: 500) == 2)
        medidas.empezar(filas: 0, espacio: 10)
        #expect(medidas.total == 0)
        #expect(medidas.filas(desde: 0, hasta: 100).isEmpty)
    }

    // MARK: Reparto

    private static func reparto(_ cuantos: Int, columnas: Int = 1) async -> RepartoHuecos {
        let reparto = RepartoHuecos(altoEstimado: 50, calma: .milliseconds(20)) { await Task.yield() }
        reparto.poner(ids: (0..<cuantos).map { "d\($0)" }, columnas: columnas, espacio: 0)
        reparto.mostrar(filas: 0..<8)
        await asentar(reparto)
        return reparto
    }

    /// Hasta que, ya quieta, tiene puestas también las filas de los lados.
    private static func asentar(_ reparto: RepartoHuecos) async {
        #expect(await esperarConPlazo(cada: .milliseconds(2)) { await reparto.asentado }, "no termina de poner filas")
    }

    /// En marcha, los huecos no se ordenan hasta que la lista para.
    private static func coherente(_ reparto: RepartoHuecos, enMarcha: Bool = false) -> Bool {
        reparto.huecos.allSatisfy { reparto.ids[$0.indice] == $0.dato }
            && (enMarcha || reparto.huecos.map(\.indice) == reparto.huecos.map(\.indice).sorted())
            && Set(reparto.huecos.map(\.indice)).count == reparto.huecos.count
    }

    @Test("Al desplazar no se crean huecos: los que salen llevan lo que entra", arguments: [1, 4])
    func recicla(columnas: Int) async {
        let reparto = await Self.reparto(2_000, columnas: columnas)
        // Se llega a la mitad para tener ya filas de más por los dos lados.
        reparto.mostrar(filas: 100..<108)
        await Self.asentar(reparto)
        let puestos = Set(reparto.huecos.map(\.id))
        for fila in stride(from: 100, to: 300, by: 3) {
            reparto.mostrar(filas: fila..<fila + 8)
            let indices = Set(reparto.huecos.map(\.indice))
            #expect((fila * columnas..<(fila + 8) * columnas).allSatisfy(indices.contains), "lo que se ve está puesto ya")
            #expect(Self.coherente(reparto, enMarcha: true))
        }
        await Self.asentar(reparto)
        #expect(Self.coherente(reparto))
        #expect(Set(reparto.huecos.map(\.id)) == puestos)
    }

    @Test("Quieta, tiene filas de más por los dos lados; en marcha, solo por donde avanza")
    func filasDeMas() async {
        let reparto = await Self.reparto(500)
        reparto.mostrar(filas: 100..<108)
        await Self.asentar(reparto)
        #expect(Set(98..<110).isSubset(of: reparto.huecos.map(\.indice)))
        #expect(reparto.huecos.allSatisfy { !$0.aMedias }, "parada, ninguna se queda a medias")
        let cuantas = reparto.huecos.count
        reparto.mostrar(filas: 104..<112)
        await Self.asentar(reparto)
        #expect(Set(102..<114).isSubset(of: reparto.huecos.map(\.indice)))
        #expect(reparto.huecos.count == cuantas)
    }

    @Test("En marcha, la fila siguiente está puesta antes de verse, y sus controles la siguen en el fotograma de después")
    func seAdelanta() async throws {
        let reparto = await Self.reparto(500)
        reparto.mostrar(filas: 50..<58)
        await Self.asentar(reparto)
        for fila in 51..<70 {
            #expect(reparto.huecos.contains { $0.indice == fila + 7 && !$0.aMedias }, "la fila \(fila + 7) tenía que estar ya")
            reparto.mostrar(filas: fila..<fila + 8)
            // Una fila cada pocos fotogramas es un desplazamiento muy rápido.
            for _ in 0..<12 { await Task.yield() }
        }
    }

    @Test("La fila que tiene el teclado no cambia de dato aunque salga de la vista")
    func respetaElFoco() async throws {
        let reparto = await Self.reparto(500)
        let enfocado = try #require(reparto.huecos.first { $0.dato == "d3" })
        enfocado.conFoco = true
        reparto.mostrar(filas: 300..<308)
        await Self.asentar(reparto)
        #expect(enfocado.dato == "d3")
        #expect(reparto.huecos.contains { $0 === enfocado })
        #expect(Self.coherente(reparto))
        enfocado.conFoco = false
        reparto.mostrar(filas: 400..<410)
        #expect(enfocado.dato != "d3", "al soltar el teclado vuelve a servir")
    }

    @Test("Ordenar o filtrar conserva el hueco de lo que sigue y no deja ninguno sin dato")
    func otroOrden() async throws {
        let reparto = await Self.reparto(100)
        let quinto = try #require(reparto.huecos.first { $0.dato == "d5" })
        reparto.poner(ids: (0..<100).reversed().map { "d\($0)" }, columnas: 1, espacio: 0)
        #expect(Self.coherente(reparto))
        #expect((0..<8).allSatisfy { fila in reparto.huecos.contains { $0.indice == fila } })
        reparto.poner(ids: ["d5", "d9"], columnas: 1, espacio: 0)
        #expect(Self.coherente(reparto))
        #expect(reparto.huecos.count == 2)
        #expect(reparto.huecos.first { $0.dato == "d5" } === quinto || quinto.dato != "d5")
        reparto.poner(ids: [], columnas: 1, espacio: 0)
        #expect(reparto.huecos.isEmpty)
        reparto.poner(ids: (0..<50).map { "n\($0)" }, columnas: 1, espacio: 0)
        reparto.mostrar(filas: 0..<8)
        await Self.asentar(reparto)
        #expect(Self.coherente(reparto))
        #expect(reparto.huecos.count >= 8)
    }

    @Test("Otra página al final no olvida lo medido")
    func masPaginas() async {
        let reparto = await Self.reparto(30)
        reparto.medidas.poner(80, fila: 0)
        reparto.medidas.poner(20, fila: 1)
        reparto.poner(ids: (0..<60).map { "d\($0)" }, columnas: 1, espacio: 0)
        #expect(reparto.medidas.inicio(2) == 100)
        #expect(reparto.medidas.filas == 60)
        #expect(Self.coherente(reparto))
    }

    // MARK: En pantalla

    private struct Fila: Identifiable { let id: String; let alto: CGFloat }

    @MainActor private final class Vistas { var marcos: [String: CGRect] = [:] }

    private struct Lista: View {
        let filas: [Fila]
        let vistas: Vistas
        let desplazador: DesplazadorFocoFilasBrida
        var body: some View {
            DesplazableBrida {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 90)
                    FilasRecicladas(filas, id: \.id) { fila, _ in
                        Text(verbatim: fila.id).frame(width: 200, height: fila.alto)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { vistas.marcos[fila.id] = $0 }
                            .alCambiarDeDato(fila.id, poner: { _ in }, quitar: { vistas.marcos[$0] = nil })
                    }
                }
            }
            .environment(\.desplazadorFocoFilas, desplazador)
            .frame(width: 200, height: 400)
        }
    }

    @Test("Se puede ir a una fila que nunca se ha puesto, y queda donde se pide")
    func irAUnaFila() async throws {
        let filas = (0..<400).map { Fila(id: "f\($0)", alto: $0.isMultiple(of: 7) ? 70 : 40) }
        let vistas = Vistas(), desplazador = DesplazadorFocoFilasBrida()
        let vista = NSHostingView(rootView: Lista(filas: filas, vistas: vistas, desplazador: desplazador))
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 400), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = vista
        defer { ventana.contentView = nil }
        func esperar(_ condicion: () -> Bool) async {
            for _ in 0..<600 where !condicion() {
                vista.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        await esperar { vistas.marcos["f6"] != nil }
        #expect(vistas.marcos["f0"]?.minY == 90)
        #expect(vistas.marcos["f1"]?.minY == 160, "detrás de una de 70")
        await esperar { !desplazador.movimiento.activo }
        let arranques = desplazador.movimiento.arranques

        desplazador.desplazar("f250", a: .center)
        await esperar { vistas.marcos["f250"].map { $0.minY >= 0 && $0.maxY <= 400 } == true }
        let marco = try #require(vistas.marcos["f250"])
        #expect(marco.minY >= 0 && marco.maxY <= 400)
        // Las de alrededor van seguidas, sin huecos ni solapes, y llenan la ventana.
        func aLaVista() -> [CGRect] { vistas.marcos.values.filter { $0.maxY > 0 && $0.minY < 400 }.sorted { $0.minY < $1.minY } }
        await esperar { aLaVista().first.map { $0.minY <= 0 } == true && aLaVista().last.map { $0.maxY >= 400 } == true }
        let puestas = aLaVista()
        #expect(puestas.count >= 8)
        #expect(zip(puestas, puestas.dropFirst()).allSatisfy { abs($0.maxY - $1.minY) < 0.6 })
        #expect(vistas.marcos.count < 40, "nunca están puestas todas")
        #expect(desplazador.movimiento.arranques > arranques, "la lista sabe que se ha movido")
        await esperar { !desplazador.movimiento.activo }
        #expect(!desplazador.movimiento.activo, "y que se ha parado")
    }
}

@Suite("Mientras la lista se mueve", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct MovimientoListaTests {
    private static func ventana() -> NSWindow {
        // Fuera de la pantalla, pero puesta: una ventana sin ordenar no atiende clics.
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 200, height: 100), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        return ventana
    }

    @Test("La ventana se sujeta mientras se mueve y al pararse queda como estaba")
    func sujetaYSuelta() async {
        let ventana = Self.ventana(), una = MovimientoLista(), otra = MovimientoLista()
        (una.ventana, otra.ventana) = (ventana, ventana)
        una.pulso()
        otra.pulso()
        #expect(una.activo && !ventana.isMovable)
        una.parar()
        #expect(!ventana.isMovable, "la otra lista sigue en marcha")
        #expect(await esperarConPlazo(plazo: .seconds(30)) { await !otra.activo }, "se para sola")
        #expect(ventana.isMovable)

        ventana.isMovable = false
        una.pulso()
        una.parar()
        #expect(!ventana.isMovable, "un panel que no se movía sigue sin moverse")
    }

    @Test("Un clic que llega con la lista en marcha acierta en su botón")
    func clicEnMarcha() async throws {
        @MainActor final class Cuenta { var pulsado = 0 }
        let cuenta = Cuenta(), movimiento = MovimientoLista(), ventana = Self.ventana()
        let vista = NSHostingView(rootView: Button { cuenta.pulsado += 1 } label: {
            Color.red.frame(width: 200, height: 100)
        }.buttonStyle(.plain).modifier(QuietaAlDesplazar(movimiento: movimiento)))
        ventana.contentView = vista
        movimiento.ventana = ventana
        ventana.orderBack(nil)
        defer { ventana.orderOut(nil) }
        vista.layoutSubtreeIfNeeded()
        func pulsar() throws {
            for tipo in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                ventana.sendEvent(try #require(NSEvent.mouseEvent(
                    with: tipo, location: NSPoint(x: 100, y: 50), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: ventana.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: tipo == .leftMouseDown ? 1 : 0)))
            }
        }
        try pulsar()
        #expect(await esperarConPlazo(plazo: .seconds(20)) { await cuenta.pulsado == 1 })
        movimiento.pulso()
        vista.layoutSubtreeIfNeeded()
        // Lo que hace el vigilante de clics antes de dejar pasar el evento.
        movimiento.parar()
        vista.layoutSubtreeIfNeeded()
        try pulsar()
        #expect(await esperarConPlazo(plazo: .seconds(20)) { await cuenta.pulsado == 2 })
        ventana.contentView = nil
    }
}
