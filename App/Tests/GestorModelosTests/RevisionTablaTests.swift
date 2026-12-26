//
//  RevisionTablaTests.swift — la tabla de líneas en una ventana: teclado, comentarios y archivos enormes
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Revisar cambios: la tabla de líneas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RevisionTablaTests {
    private let carpeta = FileManager.default.temporaryDirectory.appending(path: "revision-\(UUID().uuidString)")

    private func almacen(_ respuesta: Data) async -> AlmacenRevision {
        let almacen = AlmacenRevision(origen: .carpeta("/w"), cliente: AgentesCliente(ejecutor: EjecutorAgentesDoble { _ in respuesta }),
                                      registro: RegistroComentarios(clave: "/w", directorio: carpeta, deshacer: PilaDeshacer()),
                                      defaults: DefaultsDePrueba.nuevo()).unoAUno()
        await almacen.cargar()
        return almacen
    }

    private func abrir(_ almacen: AlmacenRevision, alVolver: @escaping () -> Void = {}) async throws -> (VentanaFoco, TablaRevision) {
        _ = FuentesBrida.registrar()
        let ventana = VentanaFoco(VistaRevision(almacen: almacen, volverA: "Web", alVolver: alVolver), ancho: 1_190, alto: 700)
        try await ventana.asentar()
        func buscar(_ vista: NSView) -> TablaRevision? {
            (vista as? TablaRevision) ?? vista.subviews.lazy.compactMap(buscar).first
        }
        return (ventana, try #require(ventana.window.contentView.flatMap(buscar), "no hay tabla"))
    }

    private func tecla(_ letras: String, codigo: UInt16 = 0, en tabla: TablaRevision, _ modificadores: NSEvent.ModifierFlags = []) throws {
        tabla.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modificadores, timestamp: 0, windowNumber: tabla.window?.windowNumber ?? 0,
            context: nil, characters: letras, charactersIgnoringModifiers: letras, isARepeat: false, keyCode: codigo)))
    }

    @Test("J y K van de línea en línea, con mayúsculas señalan varias, C comenta, N y P cambian de archivo y Escape sale")
    func teclado() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen(try Fixture.datos("revision_cambios"))
        almacen.elegir("src/textos/idioma.ts")
        var salidas = 0
        let (ventana, tabla) = try await abrir(almacen) { salidas += 1 }
        defer { ventana.cerrar() }
        ventana.window.makeFirstResponder(tabla)
        try tecla("j", en: tabla)
        #expect(almacen.senaladas == [SitioLinea(lado: .ahora, numero: 1)])
        // De la 9 se pasa a la 11: el hueco no es una línea, pero el teclado se para en él para poder abrirlo.
        for _ in 0..<10 { try tecla("j", en: tabla) }
        #expect(almacen.senaladas.isEmpty)
        try tecla("j", en: tabla)
        #expect(almacen.senaladas.first?.numero == 11)
        for _ in 0..<2 { try tecla("k", en: tabla) }
        #expect(almacen.senaladas.first?.numero == 9)
        try tecla("J", en: tabla, .shift)
        #expect(almacen.senaladas.map(\.numero) == [9, 11])
        try await ventana.asentar()
        if let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_REVISION"] {
            try FileManager.default.createDirectory(atPath: ruta, withIntermediateDirectories: true)
            try #require(ventana.foto().imagen.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: ruta).appending(path: "teclado.png"))
        }
        // Escape suelta lo señalado y, la segunda vez, sale.
        try tecla("\u{1B}", codigo: 53, en: tabla)
        #expect(almacen.senaladas.isEmpty && salidas == 0)
        try tecla("\u{1B}", codigo: 53, en: tabla)
        #expect(salidas == 1)

        try tecla("j", en: tabla)
        try tecla("c", en: tabla)
        #expect(almacen.borrador?.comentario.ancla != nil)
        almacen.dejarDeEscribir()
        try tecla("p", en: tabla)
        #expect(almacen.elegido == "src/textos/en.json" && almacen.senaladas.isEmpty)
        try tecla("n", en: tabla)
        #expect(almacen.elegido == "src/textos/idioma.ts")
    }

    @Test("Al abrir, las teclas ya van al código; en el buscador se escriben, y Escape no cierra nada")
    func reparto() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        _ = FuentesBrida.registrar()
        let almacen = await almacen(try Fixture.datos("revision_cambios"))
        var salidas = 0
        // Como en la ventana de Brida, donde el primer foco es de una vista que no se ve.
        let ventana = VentanaFoco(VistaRevision(almacen: almacen, volverA: "Web") { salidas += 1 }.sinFocoInicialEnControles(),
                                  ancho: 1_190, alto: 700)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        #expect(ventana.window.firstResponder is TablaRevision)
        let elegido = almacen.elegido

        func buscador(_ vista: NSView) -> NSTextField? {
            (vista as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? vista.subviews.lazy.compactMap(buscador).first
        }
        ventana.window.makeFirstResponder(try #require(ventana.window.contentView.flatMap(buscador)))
        try await ventana.asentar()
        func teclear(_ letra: String, _ codigo: UInt16) async throws {
            ventana.window.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: ventana.window.windowNumber, context: nil,
                characters: letra, charactersIgnoringModifiers: letra, isARepeat: false, keyCode: codigo)))
            try await ventana.asentar()
        }
        for (letra, codigo) in [("n", UInt16(45)), ("p", 35), ("c", 8)] { try await teclear(letra, codigo) }
        #expect(almacen.filtro == "npc")
        try await teclear("\u{1B}", 53)
        #expect(almacen.elegido == elegido && almacen.borrador == nil && salidas == 0)

        // Lo mismo al comentar: las letras se escriben, y Escape no tira lo escrito ni sale de la revisión.
        almacen.filtro = ""
        almacen.comentar()
        try await ventana.asentar()
        for (letra, codigo) in [("n", UInt16(45)), ("c", 8)] { try await teclear(letra, codigo) }
        #expect(almacen.borrador?.comentario.texto == "nc" && almacen.elegido == elegido)
        try await teclear("\u{1B}", 53)
        #expect(almacen.borrador?.comentario.texto == "nc" && salidas == 0)
        #expect(!(ventana.window.firstResponder is NSTextView), "suelta el teclado")
        almacen.dejarDeEscribir()
        almacen.comentar()
        try await ventana.asentar()
        try await teclear("\u{1B}", 53)
        #expect(almacen.borrador == nil && salidas == 0, "sin nada escrito, se cierra")
    }

    @Test("Escribir un comentario le da el teclado, y guardarlo lo deja bajo su línea sin perder el sitio")
    func comentar() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let textos = (1...400).map { "línea \($0)" }
        let almacen = await almacen(MuestraRevision.sobre(
            #""archivos":[\#(MuestraRevision.archivo("a.ts", mas: 400, trozos: MuestraRevision.trozo(textos)))]"#))
        let (ventana, tabla) = try await abrir(almacen)
        defer { ventana.cerrar() }
        almacen.ir(a: "a.ts", SitioLinea(lado: .ahora, numero: 300))
        try await ventana.asentar()
        let antes = tabla.visibleRect.origin.y
        #expect(antes > 1_000 && almacen.senaladas.first?.numero == 300)
        almacen.comentar()
        try await ventana.asentar()
        #expect(ventana.window.firstResponder is NSTextView, "se puede escribir sin tocar nada más")
        #expect(tabla.rect(ofRow: 300).height > 80)
        almacen.escribir("Un comentario")
        almacen.guardarBorrador()
        try await ventana.asentar()
        #expect(tabla.numberOfRows == 401 && abs(tabla.visibleRect.origin.y - antes) < 1)
        #expect(tabla.rect(ofRow: 300).height > 40)
        almacen.corregir(try #require(almacen.registro.comentarios.first?.id))
        try await ventana.asentar()
        let editor = try #require(ventana.window.firstResponder as? NSTextView)
        #expect(editor.string == "Un comentario" && editor.selectedRange() == NSRange(location: 13, length: 0),
                "la primera letra no puede borrar lo escrito")
    }

    @Test("Mirar los cambios y volver no toca lo que se estaba editando en el proyecto")
    func idaYVuelta() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        _ = FuentesBrida.registrar()
        let proyectos = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: carpeta.appending(path: "p.json")), deshacer: PilaDeshacer())
        let web = try proyectos.crear(nombre: "Web")
        try proyectos.ponerCarpeta(URL(fileURLWithPath: "/tmp/tienda"), a: web.id)
        let cambios = try Fixture.datos("revision_cambios"), copias = try Fixture.datos("revision_copias")
        let agentes = AgentesCliente(ejecutor: EjecutorAgentesDoble { if case .listarCopias = $0 { copias } else { cambios } })
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta)
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let vista = VistaPulsable(entorno.raiz { VistaProyectos(proyectos: proyectos, agentes: agentes) }, ancho: 1_190, alto: 2_600)
        defer { vista.cerrar() }
        // El nombre se cambia en los ajustes del proyecto, que empiezan plegados.
        try await vista.pulsar(TextosZona02b.texto("zona02b.proyectos.ajustes.abrir"))
        try await vista.escribir(" nueva", enCampoCon: "Web")
        try await vista.esperar("lo escrito") { vista.hayCampo(con: "Web nueva") }
        try await vista.pulsar("Ver los cambios")
        try await vista.esperar("la revisión") { vista.ofrece("Volver a Web") }
        try await vista.esperar("que se vaya el proyecto") { !vista.hayCampo(con: "Web nueva") }
        try await vista.pulsar("Volver a Web")
        try await vista.esperar("el proyecto") { vista.ofrece("Ver los cambios") }
        try await Task.sleep(for: .milliseconds(500))
        #expect(vista.hayCampo(con: "Web nueva"), "lo que se estaba escribiendo sigue ahí")
        #expect(proyectos.proyecto(id: web.id)?.nombre == "Web", "y no se ha guardado solo")
    }

    @Test("Cien mil líneas: solo existen las filas a la vista, y se llega al final igual que al principio")
    func enorme() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let lineas = (1...130_000).map {
            LineaCambio(tipo: $0 % 3 == 0 ? .mas : $0 % 3 == 1 ? .menos : .igual, antes: $0, despues: $0,
                        texto: "  const valor\($0) = await precio(idioma, carrito) // nota \($0)")
        }
        let almacen = await almacen(try Fixture.datos("revision_cambios"))
        let reloj = ContinuousClock()
        let preparar = reloj.measure {
            almacen.recibir(CambiosAgentes(archivos: [ArchivoCambiado(ruta: "grande.txt", mas: 130_000, trozos: [TrozoCambio(lineas: lineas)])]))
        }
        let (ventana, tabla) = try await abrir(almacen)
        defer { ventana.cerrar() }
        for _ in 0..<200 where tabla.numberOfRows < 100_000 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(tabla.numberOfRows == 130_000)
        var peor = Duration.zero
        let recorrido = reloj.measure {
            for paso in 0..<300 {
                peor = max(peor, reloj.measure {
                    tabla.scroll(NSPoint(x: 0, y: CGFloat(paso) * tabla.bounds.height / 300))
                    tabla.layoutSubtreeIfNeeded()
                    tabla.displayIfNeeded()
                })
            }
        }
        print("REVISION-ENORME preparar=\(preparar) media=\(recorrido / 300) peor=\(peor)")
        var vivas = 0
        tabla.enumerateAvailableRowViews { _, _ in vivas += 1 }
        #expect(vivas < 400, "hay \(vivas) filas vivas")
        tabla.scrollRowToVisible(129_999)
        #expect(tabla.rows(in: tabla.visibleRect).upperBound == 130_000)
    }
}
