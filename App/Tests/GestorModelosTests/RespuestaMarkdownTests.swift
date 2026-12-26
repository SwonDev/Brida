//
//  RespuestaMarkdownTests.swift — cómo se leen las respuestas: bloques, tablas, código, fórmulas y lo que aún se escribe
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Respuestas con formato", .estadoDePruebaPropio)
struct RespuestaMarkdownTests {
    private func bloques(_ texto: String, enCurso: Bool = false) -> [BloqueMarkdownChatVLM] { AnalizadorMarkdownChatVLM.bloques(texto, enCurso: enCurso) }

    @Test("Una lista sigue su numeración aunque haya líneas en blanco, y empieza donde dice")
    func numeracion() {
        #expect(bloques("3. tres\n\n4. cuatro\n\n5. cinco") == [.lista(.init(inicio: 3, ["tres", "cuatro", "cinco"]))])
    }

    @Test("Lo que va dentro de un elemento se queda dentro: otra lista, un párrafo o código")
    func anidadas() {
        let leidos = bloques("1. Instala:\n   ```sh\n   brew\n   ```\n2. Elige\n  - uno\n  - dos\n\n   Y listo.")
        #expect(leidos == [.lista(.init(inicio: 1, elementos: [
            .init(marcada: nil, bloques: [.parrafo("Instala:"), .codigo(lenguaje: "sh", contenido: "brew")]),
            .init(marcada: nil, bloques: [.parrafo("Elige"), .lista(.init(["uno", "dos"])), .parrafo("Y listo.")]),
        ]))])
    }

    @Test("Casillas, reglas y citas con contenido")
    func casillasReglasCitas() {
        #expect(bloques("- [x] hecho\n- [ ] falta") == [.lista(.init(elementos: [
            .init(marcada: true, bloques: [.parrafo("hecho")]), .init(marcada: false, bloques: [.parrafo("falta")])]))])
        #expect(bloques("Antes\n\n---\n\nDespués") == [.parrafo("Antes"), .regla, .parrafo("Después")])
        #expect(bloques("> uno\n> - dos") == [.cita([.parrafo("uno"), .lista(.init(["dos"]))])])
        // Un tabulador o un espacio duro antes de «>» colgaba la app: la línea se reconocía y no se consumía.
        for hueco in ["\t", "\u{A0}", "\u{3000}"] { #expect(bloques("Antes\n\(hueco)> uno") == [.parrafo("Antes"), .cita([.parrafo("uno")])], "\(hueco.unicodeScalars.first!.value)") }
    }

    @Test("Un año al empezar una línea no es una lista, y una barra suelta no es una tabla")
    func nada() {
        #expect(bloques("Pasó en\n2024. Fue un año") == [.parrafo("Pasó en\n2024. Fue un año")])
        #expect(bloques("a | b") == [.parrafo("a | b")])
    }

    // MARK: Mientras se escribe

    @Test("Una tabla no enseña sus barras: no aparece hasta que se sabe que lo es, y crece por filas enteras")
    func tablaEnCurso() {
        let entera = "Mira:\n\n| Qué | Cuánto |\n|:--|--:|\n| Pan | 2 € |\n| Aceite | 9 € |\n\nFin"
        for n in 1...entera.count {
            for bloque in bloques(String(entera.prefix(n)), enCurso: true) {
                if case .parrafo(let texto) = bloque { #expect(!texto.contains("|"), "\(n): \(texto)") }
                if case .tabla(let columnas, _, let filas) = bloque {
                    #expect(columnas == ["Qué", "Cuánto"])
                    for fila in filas { #expect(["Pan", "Aceite"].contains(fila[0]) && fila[1].hasSuffix("€"), "\(n): \(fila)") }
                }
            }
        }
    }

    @Test("Lo mismo dentro de una lista, de una cita y de un título")
    func listaEnCurso() {
        func frases(_ bloques: [BloqueMarkdownChatVLM]) -> [String] {
            bloques.flatMap { bloque -> [String] in
                switch bloque {
                case .parrafo(let texto), .encabezado(_, let texto): [texto]
                case .lista(let lista): lista.elementos.flatMap { frases($0.bloques) }
                case .cita(let dentro): frases(dentro)
                default: []
                }
            }
        }
        let entera = "## El **plan**\n\n- **Casa**: `luz`\n- [x] **Hecho**\n\n> Es **así** y [aquí](https://ejemplo.com)"
        for n in 1...entera.count {
            for frase in frases(bloques(String(entera.prefix(n)), enCurso: true)) {
                #expect(frase.components(separatedBy: "**").count % 2 == 1 && frase.filter { $0 == "`" }.count % 2 == 0, "\(n): «\(frase)»")
                #expect(!frase.contains("[") || frase.contains(")"), "\(n): «\(frase)»")
            }
        }
        #expect(bloques(entera, enCurso: true) == bloques(entera))
    }

    @Test("Una frase a medias no enseña sus asteriscos, sus comillas de código ni la dirección de un enlace")
    @MainActor
    func fraseEnCurso() {
        let entera = "Usa **la negrita** y `codigo` en [la guía](https://ejemplo.com/a) ya."
        for n in 1...entera.count {
            for case .parrafo(let texto) in bloques(String(entera.prefix(n)), enCurso: true) {
                let visto = String(TextoInlineChatVLM.atribuido(texto).characters)
                #expect(!visto.contains("*") && !visto.contains("`") && !visto.contains("http") && !visto.contains("["), "\(n): «\(visto)»")
            }
        }
    }

    @Test("Al acabar se ve lo mismo que mientras se escribía la última letra")
    func relevo() {
        let texto = "# Plan\n\n- uno\n- dos\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```py\nprint(1)\n```\nFin."
        #expect(bloques(texto, enCurso: true) == bloques(texto))
    }

    // MARK: En la frase

    @Test("Negrita, cursiva y código cambian de letra; un enlace se ve y solo se puede abrir si es de una web")
    @MainActor
    func enLinea() throws {
        let negrita = TextoInlineChatVLM.atribuido("a **b** *c* `d`")
        #expect(String(negrita.characters) == "a b c d")
        #expect(Set(negrita.runs.compactMap(\.font)).count >= 2)
        let enlace = TextoInlineChatVLM.atribuido("[la guía](https://ejemplo.com/guia)")
        #expect(enlace.runs.first?.link == URL(string: "https://ejemplo.com/guia"))
        for peligroso in ["file:///etc/passwd", "javascript:alert(1)", "https://banco.com@otro.com/x", "x-apple.systempreferences:"] {
            #expect(!TextoInlineChatVLM.atribuido("[ver](\(peligroso))").runs.contains { $0.link != nil }, "\(peligroso)")
        }
    }

    // MARK: Fórmulas

    @Test("Las fórmulas se distinguen de los importes")
    func importes() {
        func formulas(_ t: String) -> [String] { FormulasEnLinea.separar(t).filter(\.esFormula).map(\.texto) }
        #expect(formulas("La energía es $E = mc^2$ siempre") == ["E = mc^2"])
        #expect(formulas(#"Con \(x_i\) basta"#) == ["x_i"])
        for importe in ["Cuesta $5 y $10", "de $5-$10", "son 5$ o 10$", "`$HOME/$USER`", #"\$x^2\$"#] { #expect(formulas(importe).isEmpty, "\(importe)") }
        #expect(FormulasEnLinea.separar("a `$x^2$` b").map(\.texto).joined() == "a `$x^2$` b")
    }

    @Test("Lee lo que escriben los modelos y no se inventa lo que no conoce")
    func latex() {
        for formula in [#"\frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#, #"\sum_{i=1}^{n} x_i"#, #"\int_0^\infty e^{-x}\,dx = 1"#, #"\lim_{x \to 0} \frac{\sin x}{x}"#,
                        #"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#, #"f(x) = \begin{cases} 1 & x > 0 \\ 0 & \text{si no} \end{cases}"#,
                        #"\left( \frac{a}{b} \right)^2"#, #"\hat{y} = \mathbf{W}x + b"#, #"\mathbb{R}^n"#, "a' + b''"] {
            #expect(LectorFormula.leer(formula) != nil, "\(formula)")
        }
        for raro in [#"\inventado{x}"#, #"\frac{a}"#, "{a", "a}", #"\begin{raro} a \end{raro}"#, ""] { #expect(LectorFormula.leer(raro) == nil, "\(raro)") }
        #expect(LectorFormula.leer(String(repeating: "{", count: 3_000)) == nil)
        // Sin llaves la profundidad cuenta igual: no agota la pila.
        for orden in [#"\hat"#, #"\sqrt"#, #"\bm"#, #"\frac"#] { #expect(LectorFormula.leer(String(repeating: orden, count: 700) + " x") == nil, "\(orden)") }
        #expect(LectorFormula.leer(#"\hat\bar x"#) != nil)
        #expect(bloques("$$\na^2 + b^2\n$$\nfin") == [.formula("a^2 + b^2"), .parrafo("fin")])
    }

    @Test("Una fórmula dentro de una frase se lee sin sus barras invertidas")
    @MainActor
    func formulaEnFrase() throws {
        let hecha = try #require(FormulaEnFrase.atribuida(#"\frac{a + b}{2} \leq \sqrt{x_1}"#))
        #expect(String(hecha.characters).filter { !$0.isWhitespace } == "(a+b)/2≤√x1")
        #expect(FormulaEnFrase.atribuida(#"\begin{pmatrix} a \\ b \end{pmatrix}"#) == nil, "no cabe en una línea")
    }

    // MARK: Código

    @Test("Mientras llega el código solo se analiza lo nuevo, y sale lo mismo que de una vez")
    @MainActor
    func codigoPorPartes() {
        let codigo = "def suma(a, b):\n    \"\"\"Suma\n    dos\"\"\"\n    return a + b  # fin\n"
        let porPartes = PintorCodigo(), deUna = PintorCodigo()
        var ultimo = AttributedString()
        for n in 1...codigo.count { ultimo = porPartes.pintar(String(codigo.prefix(n)), lenguaje: .python, oscuro: false) }
        #expect(ultimo == deUna.pintar(codigo, lenguaje: .python, oscuro: false))
        #expect(String(ultimo.characters) == codigo)
        #expect(porPartes.analizadas < codigo.count * 2 + 10, "\(porPartes.analizadas) análisis para \(codigo.count) letras")
        #expect(Set(ultimo.runs.compactMap(\.foregroundColor)).count >= 4, "claves, cadenas, comentarios y funciones se distinguen")
    }

    @Test("El lenguaje se dice por su nombre")
    @MainActor
    func nombres() {
        #expect(["py", "js", "ts", "sh", "c++", "json", "elixir"].map(NombreLenguaje.visible) == ["Python", "JavaScript", "TypeScript", "Bash", "C++", "JSON", "elixir"])
    }

    // MARK: Tablas

    @Test("Una tabla que cabe mide lo suyo; si no, parten su texto las columnas largas y no las cortas")
    func reparto() {
        #expect(RepartoTabla.repartir(ideales: [80, 90], disponible: 600) == [80, 90])
        let estrecha = RepartoTabla.repartir(ideales: [80, 400, 400], disponible: 500)
        #expect(estrecha[0] == 80 && estrecha.reduce(0, +) <= 500 && estrecha[1] == estrecha[2])
        // Sin sitio ni para leer cada columna, pide lo mínimo y se desplaza.
        #expect(RepartoTabla.repartir(ideales: [400, 400, 400, 400, 400], disponible: 300).reduce(0, +) == RepartoTabla.minimo * 5)
    }
}

@Suite("Cabecera que se recoge al conversar", .estadoDePruebaPropio)
struct PlegadoCabeceraTests {
    private func m(_ bajado: CGFloat, _ contenido: CGFloat = 3_000, _ visible: CGFloat = 500) -> PlegadoCabecera.Medida { .init(bajado: bajado, contenido: contenido, visible: visible) }

    @Test("Se recoge al bajar y vuelve al subir del todo, si lo hace la persona")
    func reglas() {
        #expect(PlegadoCabecera.siguiente(false, de: m(60), a: m(90), aMano: true))
        #expect(!PlegadoCabecera.siguiente(false, de: m(0), a: m(40), aMano: true))
        #expect(!PlegadoCabecera.siguiente(true, de: m(30), a: m(0), aMano: true))
        #expect(PlegadoCabecera.siguiente(true, de: m(30), a: m(0), aMano: false), "cambiar de conversación no la abre")
        #expect(PlegadoCabecera.siguiente(true, de: m(300), a: m(200), aMano: true))
    }

    @Test("Nunca entra y sale sola: con poco que desplazar se queda como está")
    func sinVaiven() {
        // Al recogerla caben 130 puntos más: lo que quedaba por bajar desaparece y el hilo vuelve arriba.
        #expect(!PlegadoCabecera.siguiente(false, de: m(60, 620), a: m(90, 620), aMano: true))
        #expect(PlegadoCabecera.siguiente(true, de: m(90, 620, 630), a: m(0, 620, 630), aMano: true))
    }
}

@Suite("La letra de las respuestas en cada estilo", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct LetraDeRespuestaTests {
    @Test("La cursiva mide lo mismo que la recta: con la letra a un punto, «no todo» era una raya")
    func cursiva() {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        for tema in TemaBrida.allCases {
            TemaActivo.compartido.aspecto = AspectoBrida(base: BaseEstilo(tema))
            let anchos = [false, true].map { NSAttributedString(string: "no todo", attributes: [.font: Estilo.nsConversacion(cursiva: $0)]).size().width }
            #expect(abs(anchos[1] - anchos[0]) < 4 && anchos[0] > 30, "\(tema): \(anchos)")
        }
    }
}
