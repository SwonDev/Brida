//
//  CitaYVozAltaChatTests.swift — citar lo seleccionado en el cuadro y leer una respuesta en voz alta
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Selección del chat: citar y leer en voz alta", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CitaYVozAltaChatTests {
    @Test func laCitaPrefijaCadaLineaYSeSeparaDelBorrador() {
        #expect(CitaChatVLM.cita("  Hola\n\nmundo  ") == "> Hola\n>\n> mundo")
        #expect(CitaChatVLM.cita("   \n ") == "")
        #expect(CitaChatVLM.insertar("> Hola", en: "") == "> Hola")
        #expect(CitaChatVLM.insertar("> Hola", en: "Pregunta\n") == "Pregunta\n\n> Hola")
        #expect(CitaChatVLM.insertar("", en: "Pregunta") == "Pregunta")
    }

    @Test("El menú del texto seleccionable ofrece Citar y Leer en voz alta solo con selección")
    func menuSeleccionConCitarYLeer() async throws {
        let vista = NSHostingView(rootView: Text("Ruta de prueba seleccionable").seleccionBrida()
            .frame(width: 300, height: 60))
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.contentView = vista
        let zona = vista.convert(vista.bounds, to: nil)
        var objetivoEncontrado: NSView?
        let limite = Date.now.addingTimeInterval(10)
        while Date.now < limite {
            vista.layoutSubtreeIfNeeded()
            objetivoEncontrado = MenuSeleccionBrida.objetivo(
                en: ventana, punto: CGPoint(x: zona.midX, y: zona.midY), zona: zona)
            if objetivoEncontrado != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let objetivo = try #require(objetivoEncontrado)
        let sinSeleccion = MenuSeleccionBrida.acciones(objetivo: objetivo, extras: AccionesSeleccionBrida(citar: { _ in }))
        #expect(sinSeleccion.map(\.titulo).suffix(1) == ["Citar en el chat"])
        #expect(sinSeleccion.last?.habilitada == false)
        #expect(sinSeleccion.map(\.titulo) == ["Copiar", "Seleccionar todo", "Citar en el chat"],
                "sin leer en voz alta configurado, esa acción no aparece")
        vista.window?.makeFirstResponder(objetivo)
        NSApp.sendAction(#selector(NSText.selectAll(_:)), to: objetivo, from: nil)

        var citado: String?
        var leido: String?
        var detenido = false
        let extras = AccionesSeleccionBrida(citar: { citado = $0 }, leerEnVozAlta: { leido = $0 },
                                            detenerLectura: { detenido = true }, leyendo: false)
        let acciones = MenuSeleccionBrida.acciones(objetivo: objetivo, extras: extras)
        #expect(acciones.map(\.titulo) == ["Copiar", "Seleccionar todo", "Citar en el chat", "Leer en voz alta"])
        let todasHabilitadas = acciones.allSatisfy(\.habilitada)
        #expect(todasHabilitadas)
        acciones[2].accion()
        acciones[3].accion()
        #expect(citado == "Ruta de prueba seleccionable")
        #expect(leido == "Ruta de prueba seleccionable")

        let durante = MenuSeleccionBrida.acciones(objetivo: objetivo, extras: AccionesSeleccionBrida(
            leerEnVozAlta: { _ in }, detenerLectura: { detenido = true }, leyendo: true))
        #expect(durante.map(\.titulo) == ["Copiar", "Seleccionar todo", "Leer en voz alta", "Dejar de leer"],
                "mientras se lee otra cosa, lo elegido también se puede leer")
        durante.last?.accion()
        #expect(detenido)
        ventana.contentView = nil
    }

    @Test("La lectura en voz alta quita el Markdown y lee solo lo que se diría")
    func textoPlanoSinMarkdown() {
        let markdown = """
        # Título

        **Hola** y *mundo* con `código` y [enlace](https://ejemplo.test) y ![imagen](foto.png).

        - uno
        2. dos
        > cita

        | a | b |
        |---|---|
        | 1 | 2 |

        ```swift
        let x = 1
        ```

        _cursiva_ y snake_case quedan legibles. Si x < 3 y z > 2, entonces 2 * 3 * 4 = 24.

        3. tres
        4. cuatro
        """
        let plano = TextoVozAltaBrida.plano(markdown)
        #expect(!plano.contains("**") && !plano.contains("`") && !plano.contains("#") && !plano.contains("]("))
        #expect(!plano.contains("|---") && !plano.contains("!["))
        #expect(plano.contains("Hola y mundo con código y enlace y imagen"))
        #expect(plano.contains("Título"))
        #expect(plano.contains("uno") && plano.contains("dos") && plano.contains("cita"))
        #expect(plano.contains("let x = 1"), "lo que hay dentro de un bloque de código se lee, sin las vallas")
        #expect(plano.contains("cursiva y snake_case quedan legibles"))
        #expect(plano.contains("Si x < 3 y z > 2, entonces 2 * 3 * 4 = 24."), "lo que no son marcas se dice entero")
        #expect(plano.contains("3. tres\n4. cuatro"), "una lista numerada conserva sus números")
        #expect(plano.contains("a, b\n1, 2"))
    }

    @Test("El lector sabe qué mensaje está leyendo, corta el anterior al cambiar y se limpia al terminar")
    func lectorSabeQueMensajeLee() {
        let sintetizador = SintetizadorVozAltaFalso()
        let lector = LectorVozAltaBrida(fabrica: { sintetizador })
        let uno = UUID(), dos = UUID()

        lector.leer("**Primero** mensaje", id: uno)
        #expect(lector.leyendo && lector.leyendoID == uno && lector.estaLeyendo(uno))
        #expect(!lector.estaLeyendo(dos))
        #expect(sintetizador.dichos.last?.texto == "Primero mensaje")

        lector.leer("*Segundo* mensaje", id: dos)
        #expect(sintetizador.vecesCallar == 1, "lo anterior se calla antes de leer lo nuevo")
        #expect(lector.estaLeyendo(dos) && !lector.estaLeyendo(uno))
        #expect(sintetizador.dichos.last?.texto == "Segundo mensaje")
        #expect(!sintetizador.dichos.last!.idioma.isEmpty)

        sintetizador.terminar()
        #expect(!lector.leyendo && lector.leyendoID == nil)

        lector.leer("Otro", id: uno)
        lector.leer("   \n  ", id: dos)
        #expect(lector.estaLeyendo(uno), "un texto vacío no corta lo que ya se lee")
        lector.detener()
        #expect(!lector.leyendo && lector.leyendoID == nil)
        #expect(sintetizador.vecesCallar == 2)
    }

    @Test("Leer en voz alta anuncia el inicio y la parada, y pulsar otro mensaje pasa a leerlo")
    func controlAnunciaInicioYParada() {
        let sintetizador = SintetizadorVozAltaFalso()
        var anuncios: [String] = []
        let control = ControlLecturaVozAltaChat(lector: LectorVozAltaBrida(fabrica: { sintetizador }),
                                                anunciar: { anuncios.append($0) })
        let uno = UUID(), dos = UUID()
        let inicio = TextosZona02a.t("chat.leer.anuncio")
        let parada = TextosZona02a.t("chat.leer.parada")

        control.alternar("**Uno**", mensaje: uno)
        #expect(control.leyendo && control.estaLeyendo(mensaje: uno))
        #expect(!control.estaLeyendo(mensaje: dos), "solo el mensaje que se lee dice que se está leyendo")
        #expect(anuncios == [inicio])

        control.alternar("Dos", mensaje: dos)
        #expect(control.estaLeyendo(mensaje: dos) && !control.estaLeyendo(mensaje: uno))
        #expect(anuncios == [inicio, inicio], "pasar a otro mensaje anuncia el nuevo inicio, no una parada")
        #expect(sintetizador.dichos.last?.texto == "Dos")

        control.alternar("Dos", mensaje: dos)
        #expect(!control.leyendo)
        #expect(anuncios.last == parada, "parar lo dice VoiceOver")

        let antes = anuncios.count
        control.detener()
        #expect(anuncios.count == antes, "detener sin lectura no anuncia nada")
    }

    @Test("⌃Retorno abre el menú sobre lo elegido, y sin nada elegido la tecla sigue su camino")
    func menuDeSeleccionConTeclado() async throws {
        let menu = PresentadorMenuBrida.compartido
        menu.mostrarEnPantalla = false
        defer { menu.cerrar(animar: false); menu.mostrarEnPantalla = true }
        let anfitrion = NSHostingView(rootView: Text("Solo esta frase").seleccionBrida().frame(width: 300, height: 60))
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 300, height: 60),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = anfitrion
        let monitor = VistaMonitorMenuSeleccion()
        anfitrion.addSubview(monitor)
        defer { monitor.removeFromSuperview(); ventana.contentView = nil }
        var citado: String?
        monitor.extras = AccionesSeleccionBrida(citar: { citado = $0 })
        let tecla = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
                                                  windowNumber: ventana.windowNumber, context: nil, characters: "\r",
                                                  charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        let zona = anfitrion.convert(anfitrion.bounds, to: nil)
        var hallado: NSView?
        let limite = Date.now.addingTimeInterval(10)
        while hallado == nil, Date.now < limite {
            anfitrion.layoutSubtreeIfNeeded()
            hallado = MenuSeleccionBrida.objetivo(en: ventana, punto: CGPoint(x: zona.midX, y: zona.midY), zona: zona)
            try await Task.sleep(for: .milliseconds(10))
        }
        let objetivo = try #require(hallado)
        #expect(!monitor.atender(tecla), "sin nada elegido no hay menú")
        ventana.makeFirstResponder(objetivo)
        NSApp.sendAction(#selector(NSText.selectAll(_:)), to: objetivo, from: nil)
        #expect(monitor.atender(tecla))
        #expect(menu.estaAbierto(en: ventana))
        let citar = try #require(menu.acciones.firstIndex { $0.titulo == TextosZona02a.t("chat.seleccion.citar") })
        menu.activar(citar)
        #expect(citado == "Solo esta frase")
    }

    @Test("Cambiar de conversación cierra el visor y las sugerencias, y para la lectura diciéndolo")
    func interfazLimpiaAlCambiarConversacion() {
        let sintetizador = SintetizadorVozAltaFalso()
        var anuncios: [String] = []
        let control = ControlLecturaVozAltaChat(lector: LectorVozAltaBrida(fabrica: { sintetizador }),
                                                anunciar: { anuncios.append($0) })
        let interfaz = InterfazChatVLM(lectura: control, leerGaleria: { [] })
        interfaz.visorImagenes = VisorImagenesChatVLM(imagenes: [], indice: 0)
        control.leer("Mensaje uno", mensaje: UUID())
        #expect(control.leyendo)
        interfaz.alCambiarConversacion(texto: "@inf")
        #expect(interfaz.visorImagenes == nil)
        #expect(interfaz.sugerenciasOcultasPara == "@inf")
        #expect(!control.leyendo && sintetizador.vecesCallar == 1)
        #expect(anuncios.last == TextosZona02a.t("chat.leer.parada"))
    }
}

@MainActor
private final class SintetizadorVozAltaFalso: SintetizadorVozAltaBrida {
    var alTerminar: (() -> Void)?
    private(set) var dichos: [(texto: String, idioma: String)] = []
    private(set) var vecesCallar = 0

    func decir(_ texto: String, idioma: String) {
        dichos.append((texto, idioma))
    }

    func callar() {
        vecesCallar += 1
    }

    func terminar() {
        alTerminar?()
    }
}
