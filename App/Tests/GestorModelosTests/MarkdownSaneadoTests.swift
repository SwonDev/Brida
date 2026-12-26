//
//  MarkdownSaneadoTests.swift — README legible y sin restos
//
//  Casos reales del README de unsloth/Qwen3-8B-GGUF: al quitar enlaces y
//  etiquetas quedaban espacios dobles, puntuación suelta y barras de tabla en
//  crudo. El texto de los enlaces se conserva; nunca la URL.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("README saneado", .estadoDePruebaPropio)
struct MarkdownSaneadoTests {
    private func textos(_ markdown: String) -> [String] {
        MarkdownSaneado.lineas(markdown).map(\.texto)
    }

    @Test("Los restos del borrado de enlaces desaparecen sin perder el texto")
    func restosDeEnlaces() {
        #expect(textos("     See  our collection  for all versions of Qwen3 including GGUF, 4-bit & 16-bit formats. ")
            == ["See our collection for all versions of Qwen3 including GGUF, 4-bit & 16-bit formats."])
        #expect(textos("     Learn to run Qwen3 correctly -  Read our Guide . ")
            == ["Learn to run Qwen3 correctly - Read our Guide."])
        #expect(textos(#"- Fine-tune Qwen3 \(14B\) for free using our Google  \!"#)
            == ["Fine-tune Qwen3 (14B) for free using our Google!"])
        #expect(textos("- View the rest of our notebooks in our  .") == ["View the rest of our notebooks in our."])
        #expect(textos("please refer to our  ,  , and  .") == ["please refer to our."])
        #expect(textos("Context Length: 32,768 natively and  . ") == ["Context Length: 32,768 natively and."])
    }

    @Test("Un enlace conserva su texto y nunca su URL")
    func textoDelEnlace() {
        let lineas = textos("See [our collection](https://huggingface.co/collections/unsloth) for all versions.")
        #expect(lineas == ["See our collection for all versions."])
        #expect(textos("Visit <a href=\"https://unsloth.ai\">our docs</a> now.") == ["Visit our docs now."])
        #expect(!textos("Read https://example.com/guide today").joined().contains("http"))
    }

    @Test("Negrita, cursiva y código en línea pierden sus marcas")
    func enfasis() {
        #expect(textos(#"\*\*Qwen3-8B\*\* has the following features:"#) == ["Qwen3-8B has the following features:"])
        #expect(textos("Use *thinking* mode and `/no_think` with snake_case names.")
            == ["Use thinking mode and /no_think with snake_case names."])
    }

    @Test("Una tabla Markdown se devuelve fila a fila con su cabecera, sin barras")
    func tabla() {
        let markdown = """
        \\| Unsloth supports          \\|    Free Notebooks    \\| Performance \\| Memory use \\|
        \\|-----------------\\|----------------\\|-------------\\|----------\\|
        \\| \\*\\*Qwen3 \\(14B\\)\\*\\*      \\|                 \\| 3x faster \\| 70% less \\|
        \\| \\*\\*Llama-3.2 \\(3B\\)\\*\\*      \\|  -Conversational.ipynb\\)               \\| 2.4x faster \\| 58% less \\|
        """
        let lineas = MarkdownSaneado.lineas(markdown)
        #expect(lineas.count == 2)
        #expect(lineas.allSatisfy { $0.esFilaTabla })
        #expect(lineas[0].cabecera == ["Unsloth supports", "Free Notebooks", "Performance", "Memory use"])
        #expect(lineas[0].celdas == ["Qwen3 (14B)", "", "3x faster", "70% less"])
        #expect(lineas[1].celdas == ["Llama-3.2 (3B)", "", "2.4x faster", "58% less"])
        #expect(lineas[0].texto == "Qwen3 (14B) · Performance: 3x faster · Memory use: 70% less")
        #expect(lineas.allSatisfy { !$0.texto.contains("|") })
    }

    @Test("Los bloques de código escapados se omiten y los títulos se reconocen")
    func codigoYTitulos() {
        let markdown = """
        Here is an example:
        \\`\\`\\`
          Who are you /no\\_think
        \\`\\`\\`
        \\#\\# Qwen3 Highlights
        #### Best Practices
        """
        let lineas = MarkdownSaneado.lineas(markdown)
        #expect(lineas.map(\.texto) == ["Here is an example:", "Qwen3 Highlights", "Best Practices"])
        #expect(lineas.map(\.nivel) == [0, 2, 3])
    }

    @Test("El código sin valla se reconoce y la prosa se conserva")
    func codigoSinValla() {
        #expect(MarkdownSaneado.pareceCodigo("thinking_content = tokenizer.decode(output_ids)"))
        #expect(MarkdownSaneado.pareceCodigo("except ValueError:"))
        #expect(MarkdownSaneado.pareceCodigo("vllm serve Qwen/Qwen3-8B --enable-reasoning"))
        #expect(!MarkdownSaneado.pareceCodigo("Type: Causal Language Models"))
        #expect(!MarkdownSaneado.pareceCodigo("Qwen3 is the latest generation of large language models."))
        #expect(!MarkdownSaneado.pareceCodigo("Ollama, llama.cpp or HF are supported."))
    }

    @Test("El README real de la fixture no deja restos visibles")
    func readmeReal() throws {
        let url = try #require(Bundle.module.url(forResource: "hf-ficha-qwen3-8b-gguf", withExtension: "json",
                                                 subdirectory: "ContratosReales")
            ?? Bundle.module.url(forResource: "hf-ficha-qwen3-8b-gguf", withExtension: "json"))
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: Data(contentsOf: url))
        let lineas = MarkdownSaneado.lineas(try #require(respuesta.items.first?.modelCardMarkdown))
        #expect(!lineas.isEmpty)
        #expect(lineas.contains { $0.esFilaTabla })
        for linea in lineas {
            for resto in ["  ", " .", " ,", " !", "|", "**", "\\", "http", "```"] {
                #expect(!linea.texto.contains(resto), "«\(resto)» en: \(linea.texto)")
            }
        }
    }
}
