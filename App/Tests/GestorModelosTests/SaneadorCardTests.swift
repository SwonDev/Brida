//
//  SaneadorCardTests.swift — el model card se lee como texto, nunca como HTML
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Model card saneado", .estadoDePruebaPropio)
nonisolated struct SaneadorCardTests {
    @Test("La ficha real pierde front matter, etiquetas y escapes")
    func fichaReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_exito")
        let markdown = try #require(respuesta.items.first?.modelCardMarkdown)
        let lineas = MarkdownSaneado.lineas(markdown)
        #expect(!lineas.isEmpty)
        #expect(lineas.contains { $0.nivel == 1 })
        #expect(lineas.allSatisfy { !$0.texto.contains("<") })
        #expect(lineas.allSatisfy { !$0.texto.contains("\\#") })
        #expect(lineas.allSatisfy { !$0.texto.contains("http") })
        #expect(lineas.allSatisfy { $0.texto != "---" })
        #expect(lineas.contains { $0.texto.contains("Qwen3.8 Highlights") })
    }

    @Test("Contenido hostil y mayor de lo que se puede pintar se recorta")
    func recorte() {
        let largo = String(repeating: "A\n", count: 1_100_000)
        let hostil = "<script>algo</script>\n\\# Título\n" + largo
        let lineas = MarkdownSaneado.lineas(hostil)
        let texto = lineas.map(\.texto).joined(separator: "\n")
        #expect(lineas.count == 3_000)
        #expect(!texto.contains("<script>"))
        #expect(!texto.contains("\\#"))
    }

    @Test("Una ficha escrita en Windows se lee línea a línea, igual que la misma con saltos normales")
    func saltosDeWindows() {
        let ficha = "---\nlicense: mit\n---\n# Título\n\nUn párrafo.\n- Una viñeta\n|a|b|\n|-|-|\n|1|2|"
        let lineas = MarkdownSaneado.lineas(ficha)
        #expect(lineas.map(\.nivel) == [1, 0, -1, LineaCard.nivelFilaTabla])
        #expect(MarkdownSaneado.lineas(ficha.replacingOccurrences(of: "\n", with: "\r\n")) == lineas)
    }

    @Test("Miles de líneas sin nada que pintar tampoco paran la ficha", arguments: ["\n", "```\n", "<a>\n"])
    func lineasVacias(linea: String) {
        let hostil = String(repeating: linea, count: 512 * 1024 / linea.utf8.count) + "final"
        let tardado = ContinuousClock().measure { #expect(MarkdownSaneado.lineas(hostil).isEmpty) }
        #expect(tardado < .seconds(5), "\(tardado)")
    }

    @Test("Una fila de tabla no trae más celdas de las que caben en pantalla")
    func celdas() {
        let fila = "|" + String(repeating: "a|", count: 5_000)
        let lineas = MarkdownSaneado.lineas("\(fila)\n|" + String(repeating: "-|", count: 5_000) + "\n\(fila)")
        #expect(lineas.map(\.celdas.count) == [40])
    }

    @Test("Una cabecera enorme no se repite entera en cada fila")
    func cabeceraEnorme() {
        let tabla = "|" + String(repeating: "a", count: 100_000) + "|b|\n|-|-|\n" + String(repeating: "|1|2|\n", count: 5_000)
        let lineas = MarkdownSaneado.lineas(tabla)
        #expect(lineas.count == 3_000)
        #expect(lineas.allSatisfy { $0.texto.utf8.count + $0.cabecera.joined().utf8.count < 1_000 })
    }

    /// Una ficha la escribe cualquiera y se lee en el hilo de la interfaz: marcas sin cerrar no pueden pararla.
    @Test("Miles de marcas sin cerrar no paran la ficha", arguments: [
        "<", "[", "![", "[a](", "![a](", "\\[", "&lt;", "**a ", "__a ", "~~a ", "*a ", "_a ", "`", "( ", ", ", "\u{2003}",
    ])
    func sinCerrar(marca: String) {
        let hostil = "a" + String(repeating: marca, count: 128 * 1024 / marca.utf8.count) + "b"
        let tardado = ContinuousClock().measure { _ = MarkdownSaneado.lineas(hostil) }
        #expect(tardado < .seconds(5), "\(marca.debugDescription): \(tardado)")
    }

    @Test("Ausente y vacío no inventan líneas")
    func vacio() {
        #expect(MarkdownSaneado.lineas(nil).isEmpty)
        #expect(MarkdownSaneado.lineas("").isEmpty)
    }
}
