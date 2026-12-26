//
//  ManualBridaTests.swift — manual integrado y libro de Ayuda
//
//  Cubre el comportamiento que ve una persona: secciones del manual, búsqueda
//  sin tildes y páginas del Help Book que el Visor de Ayuda y su buscador
//  consumen. No lanza la app ni lee el MANUAL.md del proyecto.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Manual integrado y libro de Ayuda", .estadoDePruebaPropio)
struct ManualBridaTests {
    private static let manual = """
        # Manual de prueba

        Introducción del manual.

        ## Galería

        **Papelera** y filtros.

        - Uno
        - Dos

        ## Soltar y pegar

        | Acción | Atajo |
        |---|---|
        | Pegar | ⌘V |

        ## Ayuda integrada

        Se abre desde Ayuda › Ayuda de Brida.
        """

    @Test("El manual se trocea por títulos y conserva la introducción")
    func seccionesDelManual() {
        let secciones = ManualBrida.secciones(Self.manual)
        #expect(secciones.map(\.titulo) == ["Introducción", "Galería", "Soltar y pegar", "Ayuda integrada"])
        #expect(secciones.first?.id == "inicio")
        #expect(secciones[1].id == "galeria")
        #expect(!secciones[1].markdown.contains("## Galería"))
        #expect(secciones[1].markdown.contains("Papelera"))
    }

    @Test("Los títulos repetidos producen identificadores únicos")
    func identificadoresUnicos() {
        let secciones = ManualBrida.secciones("## Repetida\nA\n\n## Repetida\nB\n")
        #expect(secciones.map(\.id) == ["repetida", "repetida-2"])
    }

    @Test("Buscar sin tildes encuentra la sección y su cuerpo")
    func busquedaSinTildes() {
        let secciones = ManualBrida.secciones(Self.manual)
        #expect(ManualBrida.filtrar("galeria", en: secciones).map(\.id) == ["galeria"])
        #expect(ManualBrida.filtrar("GALERÍA", en: secciones).map(\.id) == ["galeria"])
        #expect(ManualBrida.filtrar("papeleta", en: secciones).isEmpty)
        #expect(ManualBrida.filtrar("  ", en: secciones).count == secciones.count)
    }

    @Test("El texto del manual se lee del archivo indicado y falta con un mensaje explícito")
    func lecturaDelArchivo() throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-manual-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("MANUAL.md")
        try Data("# Hola\n\nTexto.\n".utf8).write(to: archivo)
        #expect(ManualBrida.texto(desde: archivo)?.contains("# Hola") == true)
        #expect(ManualBrida.texto(desde: nil) == nil)
        #expect(ManualBrida.texto(desde: carpeta.appendingPathComponent("no-existe.md")) == nil)
    }

    @Test("El libro de Ayuda declara el índice y una página por sección")
    func libroDeAyuda() throws {
        let destino = FileManager.default.temporaryDirectory
            .appendingPathComponent("Brida.help-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: destino) }
        let publicadas = try GeneradorAyudaBrida.generar(manual: Self.manual, en: destino)
        #expect(publicadas == 3)

        let plistURL = destino.appendingPathComponent("Contents/Info.plist")
        let datos = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(from: datos, format: nil) as? [String: Any]
        #expect(plist?["HPDBookTitle"] as? String == "Ayuda de Brida")
        #expect(plist?["HPDBookAccessPath"] as? String == "index.html")
        #expect(plist?["HPDBookIndexPath"] as? String == "search.helpindex")
        #expect(plist?["CFBundlePackageType"] as? String == "BNDL")

        let recursos = destino.appendingPathComponent("Contents/Resources/es.lproj")
        let indice = try String(contentsOf: recursos.appendingPathComponent("index.html"), encoding: .utf8)
        #expect(indice.contains("href=\"galeria.html\""))
        #expect(indice.contains("Introducción del manual."))

        let galeria = try String(contentsOf: recursos.appendingPathComponent("galeria.html"), encoding: .utf8)
        #expect(galeria.contains("name=\"AppleTitle\" content=\"Galería\""))
        #expect(galeria.contains("<a name=\"galeria\"></a>"))
        #expect(galeria.contains("<strong>Papelera</strong>"))
        #expect(galeria.contains("<li>Uno</li>"))
        #expect(indice.contains("<a name=\"inicio\"></a>"))

        let pegar = try String(contentsOf: recursos.appendingPathComponent("soltar-y-pegar.html"), encoding: .utf8)
        #expect(pegar.contains("Acción · Atajo"))
        #expect(pegar.contains("Pegar · ⌘V"))
    }

    @Test("El HTML escapa el contenido del manual")
    func htmlEscapado() {
        let html = GeneradorAyudaBrida.convertirAMarkdownAHtml("## <script>alert(1)</script>\n\nTexto & más")
        #expect(!html.contains("<script>"))
        #expect(html.contains("&lt;script&gt;"))
        #expect(html.contains("&amp;"))
    }

    @Test("El aviso de que falta el manual y el título de su ventana siguen el idioma de la app")
    func avisoEnCadaIdioma() {
        let vistos = [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado].map { idioma in
            let registro = RegistroIdiomaActivo()
            registro.poner(idioma)
            return RegistroIdiomaActivo.$compartido.withValue(registro) { [ManualBrida.tituloVentana, ManualBrida.mensajeAusente] }
        }
        #expect(vistos == [["Manual de Brida", "No se encontró el manual de Brida en la app. Vuelve a instalar Brida."],
                           ["Brida Manual", "The Brida manual wasn’t found in the app. Reinstall Brida."],
                           ["Brida 手册", "应用中未找到 Brida 手册。请重新安装 Brida。"]])
    }
}
