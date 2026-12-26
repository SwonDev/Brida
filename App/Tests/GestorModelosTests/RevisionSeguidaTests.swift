//
//  RevisionSeguidaTests.swift — todos los archivos que cambian, uno detrás de otro en una sola lectura
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Revisar cambios: todos los archivos seguidos", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RevisionSeguidaTests {
    private let carpeta = FileManager.default.temporaryDirectory.appending(path: "revision-\(UUID().uuidString)")

    /// `a.ts` con 40 líneas, una imagen, `c.ts` con 60 y `d.ts` con dos.
    private nonisolated static func archivos(ultimo: [String] = ["uno", "dos"], huella: String = "d1") -> Data {
        func con(_ huella: String, _ archivo: String) -> String { String(archivo.dropLast()) + #","huella":"\#(huella)"}"# }
        func codigo(_ ruta: String, _ lineas: [String]) -> String { MuestraRevision.archivo(ruta, mas: lineas.count, trozos: MuestraRevision.trozo(lineas)) }
        let imagen = MuestraRevision.archivo("b.png", mas: 0).replacingOccurrences(of: "\"texto\"", with: "\"binario\"")
        let cuarenta: [String] = (1...40).map { "let a = \($0)" }, sesenta: [String] = (1...60).map { "let c = \($0)" }
        let todos: [String] = [con("a1", codigo("a.ts", cuarenta)), con("b1", imagen), con("c1", codigo("c.ts", sesenta)), con(huella, codigo("d.ts", ultimo))]
        return MuestraRevision.sobre(#""foto":"f-\#(huella)","archivos":[\#(todos.joined(separator: ","))]"#)
    }

    private nonisolated static let imagen = MuestraRevision.sobre(#""ruta":"b.png","antes":null,"tipo":"cambiado","clase":"binario","mas":0,"menos":0,"huella":"b1","antes_tamano":10,"ahora_tamano":20"#)

    private func ejecutor(_ lista: @escaping @Sendable () -> Data = { Self.archivos() }) -> EjecutorAgentesDoble {
        EjecutorAgentesDoble { orden in if case .verCarpeta(_, .archivo) = orden { Self.imagen } else { lista() } }
    }

    private func almacen(_ doble: EjecutorAgentesDoble? = nil, defaults: UserDefaults = DefaultsDePrueba.nuevo()) async -> AlmacenRevision {
        let almacen = AlmacenRevision(origen: .carpeta("/w"), cliente: AgentesCliente(ejecutor: doble ?? ejecutor()),
                                      registro: RegistroComentarios(clave: "/w", directorio: carpeta, deshacer: PilaDeshacer()), defaults: defaults)
        await almacen.cargar()
        return almacen
    }

    private func abrir(_ almacen: AlmacenRevision, alto: CGFloat = 700) async throws -> (ventana: VentanaFoco, tabla: TablaRevision) {
        _ = FuentesBrida.registrar()
        let ventana = VentanaFoco(VistaRevision(almacen: almacen, volverA: "Web") {}.sinFocoInicialEnControles(), ancho: 1_190, alto: alto)
        try await ventana.asentar()
        func buscar(_ vista: NSView) -> TablaRevision? { (vista as? TablaRevision) ?? vista.subviews.lazy.compactMap(buscar).first }
        let tabla = try #require(ventana.window.contentView.flatMap(buscar), "no hay tabla")
        ventana.window.makeFirstResponder(tabla)
        return (ventana, tabla)
    }

    /// Como la manda la ventana, no a la tabla directamente.
    private func teclear(_ letra: String, en ventana: VentanaFoco, _ modificadores: NSEvent.ModifierFlags = []) async throws {
        ventana.window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modificadores, timestamp: 0, windowNumber: ventana.window.windowNumber, context: nil,
            characters: letra, charactersIgnoringModifiers: letra, isARepeat: false, keyCode: 0)))
        try await ventana.asentar()
    }

    private func esperar(_ que: String, _ condicion: () -> Bool) async throws {
        for _ in 0..<500 where !condicion() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condicion(), "\(que)")
    }

    private func seccion(_ ruta: String, de almacen: AlmacenRevision) throws -> Range<Int> { try #require(almacen.secciones.de(ruta: ruta)).filas }

    @Test("Van todos en su orden, cada uno con su cabecera menos el primero, y lo que no es texto también tiene su sitio")
    func enUnaLectura() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen()
        #expect(almacen.todosSeguidos && almacen.elegido == "a.ts" && almacen.arriba == "a.ts")
        #expect(almacen.secciones.map(\.ruta) == ["a.ts", "b.png", "c.ts", "d.ts"])
        #expect(almacen.filas.count == 106)
        #expect(almacen.filas[40...41] == [.archivo("b.png"), .aparte("b.png")])
        #expect(almacen.secciones.de(fila: 39)?.ruta == "a.ts" && almacen.secciones.de(fila: 42)?.ruta == "c.ts")
        #expect(almacen.secciones.de(fila: almacen.filas.count) == nil)
    }

    @Test("N y P saltan de archivo en archivo, también a los del final, que no llegan arriba, y J sigue desde ahí")
    func saltar() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen()
        let (ventana, tabla) = try await abrir(almacen)
        defer { ventana.cerrar() }
        for esperado in ["b.png", "c.ts", "d.ts", "d.ts"] {
            try await teclear("n", en: ventana)
            #expect(almacen.elegido == esperado)
            #expect(tabla.rows(in: tabla.visibleRect).intersection(NSRange(try seccion(esperado, de: almacen))) != nil)
        }
        #expect(almacen.arriba != "d.ts", "el último es corto: arriba se sigue leyendo otro")
        try await teclear("j", en: ventana)
        #expect(almacen.elegido == "d.ts" && almacen.senaladas == [SitioLinea(lado: .ahora, numero: 1)])
        try await teclear("p", en: ventana)
        #expect(almacen.elegido == "c.ts" && almacen.arriba == "c.ts" && almacen.senaladas.isEmpty)
        // Subir desde la primera línea pasa a la última del anterior que tenga líneas.
        try await teclear("k", en: ventana)
        #expect(almacen.elegido == "a.ts" && almacen.senaladas.first?.numero == 40)
    }

    @Test("Al desplazarse, el elegido es el que se lee arriba, y lo señalado en otro que ya no se ve se suelta")
    func seguirLaLectura() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen()
        let (ventana, tabla) = try await abrir(almacen, alto: 400)
        defer { ventana.cerrar() }
        try await teclear("j", en: ventana)
        #expect(almacen.senaladas.count == 1)
        let c = try seccion("c.ts", de: almacen)
        // Con su cabecera asomando sigue arriba el anterior: si no, saldrían dos iguales.
        tabla.scroll(NSPoint(x: 0, y: tabla.rect(ofRow: c.lowerBound).midY))
        try await ventana.asentar()
        #expect(almacen.arriba == "b.png" && almacen.elegido == "b.png" && almacen.senaladas.isEmpty)
        tabla.scroll(NSPoint(x: 0, y: tabla.rect(ofRow: c.lowerBound + 10).minY))
        try await ventana.asentar()
        #expect(almacen.arriba == "c.ts" && almacen.elegido == "c.ts" && almacen.llegadoLeyendo)
        // Y V marca ese.
        try await teclear("v", en: ventana)
        #expect(almacen.registro.vistos == ["c.ts": "c1"])
    }

    @Test("Se comenta igual: la línea señalada de cualquier archivo, o un archivo entero desde su cabecera")
    func comentar() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen()
        let (ventana, _) = try await abrir(almacen)
        defer { ventana.cerrar() }
        for tecla in ["n", "n", "j", "j", "c"] { try await teclear(tecla, en: ventana) }
        let ancla = try #require(almacen.borrador?.comentario)
        #expect(ancla.archivo == "c.ts" && ancla.ancla?.desde == 2)
        let c = try seccion("c.ts", de: almacen)
        #expect(almacen.filas[c.lowerBound + 3] == .redactando)
        almacen.escribir("Mejor así")
        almacen.guardarBorrador()
        let id = try #require(almacen.registro.comentarios.first?.id)
        #expect(almacen.filas[c.lowerBound + 3] == .comentario(id))
        almacen.comentar(archivo: "d.ts")
        #expect(almacen.borrador?.comentario.archivo == "d.ts" && almacen.borrador?.comentario.ancla == nil)
        #expect(almacen.filas[try seccion("d.ts", de: almacen).lowerBound + 1] == .redactando)
    }

    @Test("Lo señalado no pasa de un archivo a otro: un comentario habla de uno")
    func unSoloArchivo() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen()
        let (ventana, tabla) = try await abrir(almacen)
        defer { ventana.cerrar() }
        let d = try seccion("d.ts", de: almacen), c = try seccion("c.ts", de: almacen)
        for tecla in ["n", "n", "n", "j"] { try await teclear(tecla, en: ventana) }
        try await teclear("J", en: ventana, .shift)
        #expect(almacen.senaladas.map(\.numero) == [1, 2])
        for _ in 0..<3 { try await teclear("K", en: ventana, .shift) }
        #expect(almacen.elegido == "d.ts" && tabla.selectedRowIndexes.allSatisfy(d.contains))
        let propuestas = IndexSet(integersIn: c.lowerBound..<d.upperBound)
        let dejadas = try #require(tabla.delegate?.tableView?(tabla, selectionIndexesForProposedSelection: propuestas))
        #expect(!dejadas.isEmpty && dejadas.allSatisfy(d.contains))
    }

    @Test("La imagen se lee al llegar a ella, y no antes")
    func alLlegar() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let doble = ejecutor(), almacen = await almacen(doble)
        let (ventana, _) = try await abrir(almacen, alto: 300)
        defer { ventana.cerrar() }
        func pedidos() async -> Int { await doble.ordenes.count { if case .verCarpeta(_, .archivo) = $0 { true } else { false } } }
        #expect(await pedidos() == 0)
        try await teclear("n", en: ventana)
        try await esperar("se lee") { if case .binario(let b) = almacen.detalle(de: "b.png") { b.ahoraTamano == 20 } else { false } }
        #expect(await pedidos() == 1)
    }

    @Test("Si cambia un archivo mientras se lee otro, lo que se lee no se mueve")
    func noSeMueve() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        nonisolated(unsafe) var version = 0
        let almacen = await almacen(ejecutor { version == 0 ? Self.archivos() : Self.archivos(ultimo: ["uno", "dos", "tres"], huella: "d2") })
        let (ventana, tabla) = try await abrir(almacen, alto: 400)
        defer { ventana.cerrar() }
        let c = try seccion("c.ts", de: almacen)
        tabla.scroll(NSPoint(x: 0, y: tabla.rect(ofRow: c.lowerBound + 10).minY))
        try await ventana.asentar()
        let antes = tabla.visibleRect.minY
        version = 1
        await almacen.cargar()
        try await ventana.asentar()
        #expect(almacen.filas.count == 107 && tabla.visibleRect.minY == antes && almacen.elegido == "c.ts")
        // Y si lo que crece está por encima, tampoco: se ve la misma línea.
        almacen.comentar(archivo: "a.ts")
        almacen.escribir("Arriba del todo")
        almacen.guardarBorrador()
        almacen.ir(a: "c.ts", SitioLinea(lado: .ahora, numero: 30))
        try await ventana.asentar()
        let fila = tabla.row(at: NSPoint(x: 1, y: tabla.visibleRect.minY + 1)), dice = almacen.filas[fila].sitio
        almacen.registro.borrar(try #require(almacen.registro.comentarios.first?.id))
        try await ventana.asentar()
        #expect(almacen.filas[tabla.row(at: NSPoint(x: 1, y: tabla.visibleRect.minY + 1))].sitio == dice)
    }

    @Test("Con T se ve uno a uno, sin perder el que se leía, y se recuerda")
    func alternar() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let defaults = DefaultsDePrueba.nuevo(), almacen = await almacen(defaults: defaults)
        let (ventana, tabla) = try await abrir(almacen)
        defer { ventana.cerrar() }
        for tecla in ["n", "n", "t"] { try await teclear(tecla, en: ventana) }
        #expect(!almacen.todosSeguidos && almacen.elegido == "c.ts" && almacen.filas.count == 60 && tabla.numberOfRows == 60)
        try await teclear("t", en: ventana)
        #expect(almacen.todosSeguidos && almacen.elegido == "c.ts" && almacen.arriba == "c.ts" && tabla.numberOfRows == 106)
        almacen.ponerTodosSeguidos(false)
        #expect(await !self.almacen(defaults: defaults).todosSeguidos)
    }

    @Test("Un archivo que no se puede leer lo dice en su sitio y deja leer los demás")
    func fallo() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let doble = EjecutorAgentesDoble { orden in
            if case .verCarpeta(_, .archivo) = orden { throw RunnerError.procesoNoDisponible }
            return Self.archivos()
        }
        let almacen = await almacen(doble)
        let (ventana, _) = try await abrir(almacen)
        defer { ventana.cerrar() }
        almacen.haceFalta("b.png")
        try await esperar("lo dice") { if case .fallo = almacen.detalle(de: "b.png") { true } else { false } }
        #expect(almacen.filas.count == 106 && almacen.sePuedeComentar("c.ts") && !almacen.sePuedeComentar("b.png"))
    }

    /// Lo que se mide es la app de pruebas, sin optimizar: la de verdad va más suelta.
    @Test("Doscientos archivos y veinte mil líneas se recorren sin parones")
    func muchos() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivos = (0..<200).map { n in
            let lineas = (1...100).map { i in
                LineaCambio(tipo: i % 5 == 0 ? .menos : i % 2 == 0 ? .mas : .igual, antes: i, despues: i % 5 == 0 ? nil : i,
                            texto: "    let dato\(i) = valor(\(n), \"texto \(i)\") // línea \(i) de \(n)")
            }
            return ArchivoCambiado(ruta: String(format: "src/zona-%02d/modulo-%03d.swift", n / 20, n), mas: 40, menos: 20,
                                   trozos: [TrozoCambio(lineas: lineas)], huella: "h\(n)")
        }
        let almacen = AlmacenRevision(origen: .carpeta("/w"), cliente: AgentesCliente(ejecutor: EjecutorAgentesDoble { _ in Data() }),
                                      registro: RegistroComentarios(clave: "/w", directorio: carpeta, deshacer: PilaDeshacer()), defaults: DefaultsDePrueba.nuevo())
        let reloj = ContinuousClock(), inicio = reloj.now
        almacen.recibir(CambiosAgentes(archivos: archivos))
        let enElHilo = reloj.now - inicio
        try await esperar("están todos") { almacen.filas.count == 20_199 }
        let entero = reloj.now - inicio
        let (ventana, tabla) = try await abrir(almacen, alto: 900)
        defer { ventana.cerrar() }

        func medir(_ veces: Int, _ paso: (Int) -> Void) async throws -> (tipico: Double, peor: Double) {
            var tiempos: [Double] = []
            for n in 0..<veces {
                let antes = reloj.now
                paso(n)
                ventana.window.contentView?.layoutSubtreeIfNeeded()
                ventana.window.displayIfNeeded()
                tiempos.append((reloj.now - antes) / .milliseconds(1))
                // El hilo queda libre entre medias, como con el ratón: ahí llegan los colores y se sigue por dónde se va.
                try await Task.sleep(for: .milliseconds(4))
            }
            tiempos.sort()
            return (tiempos[Int(Double(tiempos.count) * 0.95)], tiempos.last ?? 0)
        }
        let alto = tabla.bounds.height
        let rueda = try await medir(300) { n in tabla.scroll(NSPoint(x: 0, y: CGFloat(n) * 60)) }
        let barra = try await medir(120) { n in tabla.scroll(NSPoint(x: 0, y: (alto - 900) * CGFloat(n) / 119)) }
        almacen.elegir(archivos[0].ruta)
        try await ventana.asentar()
        let saltos = try await medir(199) { _ in almacen.mover(1) }
        try await ventana.asentar()
        #expect(almacen.elegido == archivos[199].ruta)
        let visto = try await medir(20) { _ in almacen.alternarVisto() }
        func ms(_ duracion: Duration) -> String { String(format: "%.0f", duracion / .milliseconds(1)) }
        func par(_ medida: (tipico: Double, peor: Double)) -> String { String(format: "%.1f/%.1f", medida.tipico, medida.peor) }
        print("REVISION-SEGUIDA hilo=\(ms(enElHilo)) entero=\(ms(entero)) rueda=\(par(rueda)) barra=\(par(barra)) saltos=\(par(saltos)) visto=\(par(visto)) ms (95 %/peor)")
        #expect(rueda.tipico < 50 && barra.tipico < 100 && saltos.tipico < 100, "un parón se nota desde 100 ms")
    }
}
