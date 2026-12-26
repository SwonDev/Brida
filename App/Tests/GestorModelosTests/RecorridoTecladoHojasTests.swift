//
//  RecorridoTecladoHojasTests.swift — Intro y lo destructivo, y hojas que se repintan
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Observable
@MainActor
private final class SondaDialogo {
    var abierto = false
    var hecho = 0
    var pagina = 0
}

private struct RaizDialogo: View {
    @Bindable var sonda: SondaDialogo
    let superposiciones: SuperposicionesBrida
    let destructiva: Bool

    var body: some View {
        ZStack {
            // Como en la app: la página de debajo tiene su propio botón predeterminado.
            Button("Buscar") { sonda.pagina += 1 }
                .keyboardShortcut(.defaultAction)
                .disabled(!superposiciones.capas.isEmpty)
                .dialogoBrida("Título", isPresented: $sonda.abierto, mensaje: "Mensaje",
                              confirmar: AccionDialogoBrida(titulo: "Hacerlo", destructiva: destructiva) {
                                  sonda.hecho += 1
                              })
            CapaSuperposiciones()
        }
        .environment(superposiciones)
        .environment(\.reducirMovimientoBrida, true)
    }
}

/// Abre una vista como hoja de Brida, con las capas dibujadas encima.
private struct RaizHoja<Contenido: View>: View {
    let superposiciones: SuperposicionesBrida
    @ViewBuilder let contenido: () -> Contenido

    var body: some View {
        ZStack {
            contenido()
            CapaSuperposiciones()
        }
        .environment(superposiciones)
        .environment(\.reducirMovimientoBrida, true)
    }
}

nonisolated private struct BibliotecaEnMemoria: RepositorioBibliotecaChatVLM {
    nonisolated func cargar() throws -> [PresetChatVLM] {
        [PresetChatVLM(nombre: "resumen", instruccion: "Resume el texto")]
    }
    nonisolated func guardar(_ presets: [PresetChatVLM]) throws {}
}

nonisolated private struct ConversacionesVacias: RepositorioConversacionesVLM {
    func cargar() throws -> [ConversacionVLM] { [] }
    func guardar(_ conversacion: ConversacionVLM) throws {}
    func borrar(id: UUID) throws {}
}

@Suite("Recorrido de teclado · lo destructivo y hojas vivas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RecorridoTecladoHojasTests {
    private func campos(_ vista: NSView) -> [NSTextField] {
        ((vista as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + vista.subviews.flatMap(campos)
    }

    /// Escribe con el editor del campo, como el teclado.
    private func escribir(_ texto: String, en indice: Int, _ escena: EscenaArbol) throws {
        let lista = campos(escena.host)
        try #require(lista.indices.contains(indice), "Hay \(lista.count) campos")
        try #require(escena.ventana.makeFirstResponder(lista[indice]))
        let editor = try #require(escena.ventana.firstResponder as? NSTextView)
        editor.insertText(texto, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func habilitado(_ etiqueta: String, _ escena: EscenaArbol) -> Bool {
        escena.nodo(etiqueta: etiqueta).map(ArbolAccesible.habilitado) ?? false
    }

    @Test("Intro confirma un diálogo normal, pero nunca uno que destruye algo ni la página de debajo",
          arguments: [false, true])
    func introYLoDestructivo(destructiva: Bool) async throws {
        let sonda = SondaDialogo()
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let escena = EscenaArbol(RaizDialogo(sonda: sonda, superposiciones: superposiciones, destructiva: destructiva))
        defer { escena.cerrar() }
        escena.ventana.orderFrontRegardless()
        sonda.abierto = true
        let abierto = await escena.esperar { superposiciones.capas.count == 1 && escena.nodo(etiqueta: "Hacerlo") != nil }
        #expect(abierto)
        try await escena.asentar(6)
        #expect(escena.host.paradasDeTab().count == 2, "Tab solo recorre los dos botones del diálogo, no la página")

        TeclasRetorno.intro(en: escena.ventana)
        try await escena.asentar(10)
        #expect(sonda.hecho == (destructiva ? 0 : 1))
        #expect(superposiciones.capas.isEmpty != destructiva, "Lo destructivo sigue a la espera de que se elija")
        #expect(sonda.pagina == 0, "Con el diálogo abierto, Intro no llega a la página")

        if destructiva {
            #expect(escena.pulsar("Hacerlo"))
            let hecho = await escena.esperar { sonda.hecho == 1 && superposiciones.capas.isEmpty }
            #expect(hecho, "Elegido a propósito, se hace")
        }
    }

    @Test("En la biblioteca de prompts, «Guardar» se enciende al escribir y «Eliminar» pide confirmar")
    func bibliotecaDePromptsViva() async throws {
        let almacen = AlmacenChatVLM(repositorio: ConversacionesVacias(), repositorioBiblioteca: BibliotecaEnMemoria(),
                                     centro: NotificationCenter())
        await almacen.biblioteca.cargar()
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let escena = EscenaArbol(RaizHoja(superposiciones: superposiciones) {
            Color.clear.hojaBrida(isPresented: .constant(true)) { HojaBibliotecaPrompts(almacen: almacen) }
        })
        defer { escena.cerrar() }
        escena.ventana.orderFrontRegardless()
        let guardar = TextosZona02a.t("chat.biblioteca.guardar")
        let abierta = await escena.esperar { escena.nodo(etiqueta: guardar) != nil }
        #expect(abierta)
        #expect(!habilitado(guardar, escena))

        let eliminar = TextosZona02a.t("chat.prompt.eliminar.accesible", "resumen")
        #expect(escena.pulsar(eliminar))
        let confirmar = TextosZona02a.t("chat.prompt.confirmar-borrar.accesible", "resumen")
        let pide = await escena.esperar { escena.nodo(etiqueta: confirmar) != nil }
        #expect(pide, "La fila pasa a pedir confirmación: \(escena.textos)")

        try escribir("saludo", en: 0, escena)
        try escribir("Saluda", en: 1, escena)
        let encendido = await escena.esperar { habilitado(guardar, escena) }
        #expect(encendido, "Con nombre e instrucción escritos se puede guardar")
    }

    @Test("La vista previa de una copia enseña el modo elegido, e Intro no sustituye los datos")
    func restauracionViva() async throws {
        let defaults = DefaultsDePrueba.nuevo()
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("restauracion-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                             lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                             ahora: Date.init, firmador: FirmadorFalsoBrida())
        let restauracion = RestauracionPendiente()
        restauracion.documento = DocumentoBrida(favoritos: EstadoFavoritos.vacio)
        restauracion.nombre = "copia.json"
        restauracion.seleccion = [.favoritos]
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let escena = EscenaArbol(
            RaizHoja(superposiciones: superposiciones) { AjustesImportarExportarVista(restauracion: restauracion) }
                .environment(app)
                .environment(AlmacenDescargas(cliente: app.cliente, firmador: FirmadorFalsoBrida()))
                .environment(PreferenciasApp(defaults: defaults))
                .environment(AlmacenFavoritos(directorio: carpeta, semillaCaptura: false, deshacer: PilaDeshacer()))
                .defaultAppStorage(defaults), ancho: 1100, alto: 1000)
        defer { escena.cerrar() }
        escena.ventana.orderFrontRegardless()
        try await escena.asentar()
        restauracion.vistaPrevia = true

        let fusionar = TextosZona02b.texto("zona02b.importarexportarvistaswift.078")
        let sustituir = TextosZona02b.texto("zona02b.importarexportarvistaswift.079")
        let abierta = await escena.esperar { escena.textos.contains(fusionar) }
        #expect(abierta, "La vista previa explica «fusionar»: \(escena.textos.suffix(40))")
        let opcion = TextosZona02d.t("voz.texto-2", TextosZona02b.texto("zona02b.importarexportarvistaswift.077"),
                                     TextosZona02b.texto("zona02b.importarexportarvistaswift.076"))
        #expect(escena.pulsar(opcion))
        let cambia = await escena.esperar { escena.textos.contains(sustituir) && !escena.textos.contains(fusionar) }
        #expect(cambia, "Al elegir «Sustituir», la hoja lo dice")

        TeclasRetorno.intro(en: escena.ventana)
        try await escena.asentar(10)
        #expect(restauracion.vistaPrevia, "Intro no sustituye los datos de la persona")

        restauracion.seleccion = []
        let restaurar = TextosZona02b.texto("zona02b.importarexportarvistaswift.082", ["0"])
        let apagado = await escena.esperar { escena.nodo(etiqueta: restaurar) != nil && !habilitado(restaurar, escena) }
        #expect(apagado, "Sin secciones marcadas no se puede restaurar")
    }

    @Test("En una ventana estrecha, la hoja de fuentes deja añadir la página que se pega")
    func fuentesEnHojaVivas() async throws {
        let almacen = AlmacenDocumentos(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let escena = EscenaArbol(RaizHoja(superposiciones: superposiciones) {
            VistaDocumentos(almacen: almacen).disabled(!superposiciones.capas.isEmpty)
        }.environment(\.disposicionBrida, .estrecha), ancho: 800, alto: 800)
        defer { escena.cerrar() }
        escena.ventana.orderFrontRegardless()
        try await escena.asentar()
        let abrir = TextosZona02a.t("zona02a.documentosvistadocumentosswift.013")
        let abierta = await escena.esperar {
            if superposiciones.capas.isEmpty { escena.pulsar(abrir) }
            return superposiciones.capas.count == 1
        }
        #expect(abierta)
        let anadir = TextosZona02a.t("documentos.anadir-pagina.etiqueta")
        let visible = await escena.esperar { escena.nodo(etiqueta: anadir) != nil }
        #expect(visible)
        #expect(!habilitado(anadir, escena))
        let indice = try #require(campos(escena.host).firstIndex { $0.placeholderString?.hasPrefix("https://") == true
            || $0.placeholderAttributedString?.string.hasPrefix("https://") == true })
        try escribir("https://ejemplo.com/a", en: indice, escena)
        let encendido = await escena.esperar { habilitado(anadir, escena) }
        #expect(encendido, "Con una dirección escrita, «Añadir página» se enciende")
    }

    @Test("Con un texto escrito, Tab no llega a los ejemplos ocultos del Estudio, que lo pisarían")
    func ejemplosOcultosSinFoco() async throws {
        for (texto, esperadas) in [("", 2), ("un faro de noche", 0)] {
            let cuadro = CuadroInicialEstudio(franja: { AnyView(EmptyView()) }, texto: texto,
                                              mandosALaVista: false, alternarMandos: nil)
            let escena = EscenaArbol(VistaCuadroInicialEstudio(pregunta: "¿Qué quieres crear?", nota: nil,
                                                               ejemplos: ["uno", "dos"], cuadro: cuadro) { _ in })
            defer { escena.cerrar() }
            try await escena.asentar(6)
            #expect(escena.host.paradasDeTab().count == esperadas, "Con «\(texto)»")
        }
    }

    @Test("La hoja mide su máximo, y lo que ocupe su contenido si es más ancho", arguments: [(300.0, 680.0), (820.0, 820.0)])
    func anchoDeHoja(contenido: Double, esperado: Double) throws {
        let imagen = ImageRenderer(content: AnchoCapa(maximo: 680) { Color.red.frame(width: contenido, height: 40) })
        imagen.proposedSize = ProposedViewSize(width: 900, height: nil)
        imagen.scale = 1
        #expect(try #require(imagen.cgImage).width == Int(esperado))
    }
}
