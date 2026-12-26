//
//  RevisionCodigoTests.swift — colores de sintaxis, búsqueda dentro del código y rendimiento de la tabla
//

import AppKit
import SwiftUI
import Synchronization
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Revisar cambios: colores de sintaxis y búsqueda", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RevisionCodigoTests {
    private let carpeta = FileManager.default.temporaryDirectory.appending(path: "revision-\(UUID().uuidString)")

    // MARK: Ayudas

    private func almacen(_ respuesta: Data) async -> AlmacenRevision {
        let almacen = AlmacenRevision(origen: .carpeta("/w"), cliente: AgentesCliente(ejecutor: EjecutorAgentesDoble { _ in respuesta }),
                                      registro: RegistroComentarios(clave: "/w", directorio: carpeta, deshacer: PilaDeshacer()),
                                      defaults: DefaultsDePrueba.nuevo()).unoAUno()
        await almacen.cargar()
        return almacen
    }

    private func abrir(_ almacen: AlmacenRevision, busqueda: EstadoBusquedaRevision = EstadoBusquedaRevision()) async throws
        -> (VentanaFoco, TablaRevision) {
        _ = FuentesBrida.registrar()
        let ventana = VentanaFoco(VistaRevision(almacen: almacen, volverA: "Web", busqueda: busqueda) {},
                                  ancho: 1_190, alto: 700)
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

    private func esperar(_ que: String, intentos: Int = 300, _ condicion: () -> Bool) async throws {
        for _ in 0..<intentos {
            if condicion() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("No llega a tiempo: \(que)")
    }

    private func campoDeBusqueda(en vista: NSView) -> CampoNativoBrida? {
        if let campo = vista as? CampoNativoBrida, campo.identifier?.rawValue == "buscar.codigo" { return campo }
        for sub in vista.subviews {
            if let hallado = campoDeBusqueda(en: sub) { return hallado }
        }
        return nil
    }

    private func celdasVisibles(_ tabla: TablaRevision) -> [CeldaCodigo] {
        var celdas: [CeldaCodigo] = []
        tabla.enumerateAvailableRowViews { fila, _ in
            if let celda = fila.view(atColumn: 0) as? CeldaCodigo { celdas.append(celda) }
        }
        return celdas
    }

    private func consulta(_ texto: String, mayusculas: Bool = false, regex: Bool = false,
                          ambito: AmbitoBusqueda = .archivo) -> ConsultaBusqueda {
        ConsultaBusqueda(texto: texto, distinguirMayusculas: mayusculas, expresionRegular: regex, ambito: ambito)
    }

    // MARK: Colores de sintaxis

    private func hay(_ texto: String, _ lenguaje: LenguajeRevision, _ buscado: String, _ categoria: CategoriaSintaxis) -> Bool {
        let tramos = ResaltadoRevision.tramos(texto, lenguaje: lenguaje)
        guard let r = texto.range(of: buscado) else { return false }
        let inicio = texto.distance(from: texto.startIndex, to: r.lowerBound)
        let fin = inicio + texto.distance(from: r.lowerBound, to: r.upperBound)
        return tramos.contains { $0.categoria == categoria && $0.rango.lowerBound <= inicio && $0.rango.upperBound >= fin }
    }

    private func comprobarLimites(_ tramos: [TramoColor], _ texto: String) {
        let total = texto.count
        var anterior = 0
        for tramo in tramos {
            #expect(tramo.rango.lowerBound >= anterior && tramo.rango.lowerBound < tramo.rango.upperBound && tramo.rango.upperBound <= total,
                    "tramo \(tramo) fuera de «\(texto)»")
            anterior = tramo.rango.upperBound
        }
    }

    @Test("Cada lenguaje usado tiene palabras clave, cadenas, números y comentarios con su categoría")
    func lenguajes() {
        let casos: [(LenguajeRevision, String, [(String, CategoriaSintaxis)])] = [
            (.swift, #"func sumar(a: Int) -> Int { return a + 12 } // nota"#,
             [("func", .palabraClave), ("sumar", .funcion), ("Int", .tipo), ("12", .numero), ("nota", .comentario)]),
            (.swift, #"let saludo = "hola""#, [("let", .palabraClave), ("hola", .cadena)]),
            (.rust, #"fn sumar(a: i32) -> i32 { a + 12 } // nota"#,
             [("fn", .palabraClave), ("sumar", .funcion), ("i32", .tipo), ("12", .numero), ("nota", .comentario)]),
            (.rust, #"let s = "hola";"#, [("hola", .cadena)]),
            (.python, #"def sumar(a: int) -> int: return a + 12 # nota"#,
             [("def", .palabraClave), ("sumar", .funcion), ("int", .tipo), ("12", .numero), ("nota", .comentario)]),
            (.python, #"s = f"hola {a}""#, [("hola", .cadena)]),
            (.javascript, #"const total = calcular(12); // nota"#,
             [("const", .palabraClave), ("calcular", .funcion), ("12", .numero), ("nota", .comentario)]),
            (.javascript, #"let s = "hola";"#, [("hola", .cadena)]),
            (.typescript, #"const total: number = calcular(12); // nota"#,
             [("const", .palabraClave), ("number", .tipo), ("calcular", .funcion), ("12", .numero), ("nota", .comentario)]),
            (.json, #"{"nombre": "hola", "total": 12, "activo": true}"#,
             [("nombre", .tipo), ("hola", .cadena), ("12", .numero), ("true", .palabraClave)]),
            (.html, #"<div class="caja">Hola</div>"#,
             [("div", .palabraClave), ("class", .tipo), ("caja", .cadena)]),
            (.css, #".caja { color: #ff0000; font-size: 12px; /* nota */ }"#,
             [("caja", .tipo), ("color", .tipo), ("#ff0000", .numero), ("12", .numero), ("nota", .comentario)]),
            (.c, #"int main(void) { return 0; } // nota"#,
             [("int", .tipo), ("main", .funcion), ("0", .numero), ("nota", .comentario)]),
            (.c, #"#include <stdio.h>"#, [("#include", .palabraClave), ("stdio.h", .cadena)]),
            (.cpp, #"int main() { vector<int> v; return 0; } // nota"#,
             [("int", .tipo), ("main", .funcion), ("vector", .tipo), ("0", .numero), ("nota", .comentario)]),
            (.go, #"func sumar(a int) int { return a + 12 } // nota"#,
             [("func", .palabraClave), ("sumar", .funcion), ("int", .tipo), ("12", .numero), ("nota", .comentario)]),
            (.java, #"public class Hola { int x = 12; } // nota"#,
             [("public", .palabraClave), ("Hola", .tipo), ("int", .tipo), ("12", .numero), ("nota", .comentario)]),
            (.java, #"String s = "hola";"#, [("String", .tipo), ("hola", .cadena)]),
            (.kotlin, #"fun sumar(a: Int): Int { return a + 12 } // nota"#,
             [("fun", .palabraClave), ("sumar", .funcion), ("Int", .tipo), ("12", .numero), ("nota", .comentario)]),
            (.shell, #"if true; then echo "hola"; fi # nota"#,
             [("if", .palabraClave), ("then", .palabraClave), ("fi", .palabraClave), ("hola", .cadena), ("nota", .comentario)]),
            (.shell, #"x=12 # nota"#, [("x", .tipo), ("12", .numero), ("nota", .comentario)]),
            (.yaml, #"nombre: "hola" # nota"#, [("nombre", .tipo), ("hola", .cadena), ("nota", .comentario)]),
            (.yaml, #"total: 12"#, [("total", .tipo), ("12", .numero)]),
            (.toml, #"nombre = "hola" # nota"#, [("nombre", .tipo), ("hola", .cadena), ("nota", .comentario)]),
            (.toml, #"[seccion]"#, [("seccion", .palabraClave)]),
            (.markdown, #"# Título"#, [("Título", .palabraClave)]),
            (.markdown, #"Usa `código` aquí y [enlace](destino)"#, [("código", .cadena), ("destino", .cadena)]),
            (.markdown, #"<!-- nota -->"#, [("nota", .comentario)]),
            (.sql, #"SELECT nombre FROM usuarios WHERE id = 12 -- nota"#,
             [("SELECT", .palabraClave), ("FROM", .palabraClave), ("WHERE", .palabraClave), ("12", .numero), ("nota", .comentario)]),
            (.sql, #"CREATE TABLE t (id INTEGER);"#, [("CREATE", .palabraClave), ("INTEGER", .tipo)]),
            (.gml, #"var precio = 12; // nota"#, [("var", .palabraClave), ("12", .numero), ("nota", .comentario)]),
            (.gml, #"function sumar(a) { return a; }"#, [("function", .palabraClave), ("sumar", .funcion), ("return", .palabraClave)]),
        ]
        for (lenguaje, texto, esperas) in casos {
            let tramos = ResaltadoRevision.tramos(texto, lenguaje: lenguaje)
            #expect(!tramos.isEmpty, "sin colores en \(lenguaje.rawValue): \(texto)")
            comprobarLimites(tramos, texto)
            for (buscado, categoria) in esperas {
                #expect(hay(texto, lenguaje, buscado, categoria),
                        "esperaba \(categoria.rawValue) en «\(buscado)» de \(lenguaje.rawValue): \(texto)")
            }
        }
        // Una línea larguísima o de un lenguaje desconocido no se colorea y no falla.
        #expect(ResaltadoRevision.tramos(String(repeating: "a", count: ResaltadoRevision.topeCaracteres + 1), lenguaje: .swift).isEmpty)
        #expect(ResaltadoRevision.tramos("let x = 1", lenguaje: .desconocido).isEmpty)
        #expect(ResaltadoRevision.tramos("", lenguaje: .swift).isEmpty)
    }

    @Test("Cada ruta conoce su lenguaje por el nombre o la extensión")
    func lenguajesPorRuta() {
        let rutas: [(String, LenguajeRevision)] = [
            ("a/b.swift", .swift), ("x.rs", .rust), ("x.py", .python), ("x.js", .javascript), ("x.jsx", .javascript),
            ("x.ts", .typescript), ("x.tsx", .tsx), ("x.mjs", .javascript), ("x.json", .json), ("x.html", .html),
            ("x.xml", .html), ("x.scss", .scss), ("x.c", .c), ("x.h", .c), ("x.hpp", .cpp), ("x.cc", .cpp), ("x.go", .go),
            ("x.java", .java), ("x.kt", .kotlin), ("Makefile", .shell), ("Dockerfile", .shell), ("x.sh", .shell),
            ("x.yml", .yaml), ("x.yaml", .yaml), ("x.toml", .toml), ("README.md", .markdown), ("x.sql", .sql), ("x.gml", .gml),
            ("x.txt", .desconocido), ("sin-extension", .desconocido),
        ]
        for (ruta, esperado) in rutas {
            #expect(LenguajeRevision.de(ruta: ruta) == esperado, "\(ruta)")
        }
        #expect(LenguajeRevision.de(ruta: nil) == .desconocido)
        #expect(LenguajeRevision.de(ruta: "bin/tarea", primeraLinea: "#!/usr/bin/env python3") == .python)
        #expect(LenguajeRevision.de(ruta: "bin/tarea", primeraLinea: "#!/bin/bash -e") == .shell)
        #expect(LenguajeRevision.de(ruta: "bin/tarea", primeraLinea: "print(1)") == .desconocido)
    }

    @Test("Los avisos de letras engañosas y caracteres invisibles siguen igual con los colores puestos")
    func avisosIntactos() {
        let original = "let a = 1;\u{202E} // p\u{0430}ypal\tfin"
        let visible = LineaVisible(original)
        #expect(visible.texto.contains("‹U+202E›"), "el carácter invisible se sigue escribiendo con su código")
        #expect(visible.texto.contains("pа‹U+0430›ypal"), "la letra cirílica que imita a una latina se sigue marcando")
        #expect(visible.texto.hasSuffix("    fin"), "el tabulador sigue siendo cuatro espacios")
        #expect(visible.marcas.count == 2)
        let tramos = ResaltadoRevision.tramos(visible.texto, lenguaje: .swift)
        comprobarLimites(tramos, visible.texto)
        #expect(visible.marcas.allSatisfy { $0.upperBound <= visible.texto.count && !$0.isEmpty })
    }

    /// Líneas seguidas, cada una con lo que dejó abierto la anterior, y qué tiene que ser cada trozo. `nil`: texto corriente.
    private func comprobar(_ lenguaje: LenguajeRevision, _ codigo: String, _ esperas: [(linea: Int, String, CategoriaSintaxis?)],
                           origen: SourceLocation = #_sourceLocation) {
        var estado = EstadoCodigo.inicio, hechas: [(String, [TramoColor])] = []
        for texto in codigo.components(separatedBy: "\n") {
            let tramos = ResaltadoRevision.tramos(texto, lenguaje: lenguaje, estado: estado)
            comprobarLimites(tramos, texto)
            hechas.append((texto, tramos))
            ResaltadoRevision.seguir(&estado, tras: texto, lenguaje: lenguaje)
        }
        for (linea, buscado, categoria) in esperas {
            let (texto, tramos) = hechas[linea]
            guard let r = texto.range(of: buscado) else {
                Issue.record("«\(buscado)» no está en «\(texto)»", sourceLocation: origen)
                continue
            }
            let inicio = texto.distance(from: texto.startIndex, to: r.lowerBound)
            let suyo = tramos.first { $0.rango.contains(inicio) && $0.rango.contains(inicio + buscado.count - 1) }
            #expect(suyo?.categoria == categoria, "\(lenguaje.rawValue): «\(buscado)» en «\(texto)»", sourceLocation: origen)
        }
    }

    @Test("Lo que queda abierto en una línea sigue en la siguiente: comentarios, cadenas, textos de shell, etiquetas y vallas")
    func variasLineas() {
        comprobar(.swift, #"""
            /* uno /* dos */ let
            let a */ let b = 1
            """#, [(0, "let", .comentario), (1, "let a", .comentario), (1, "let b", nil), (1, "1", .numero)])
        comprobar(.c, "/* uno /* dos */ int a;\nx = y\n  * 3;", [(0, "int", .tipo), (2, "3", .numero)])
        comprobar(.python, "\"\"\"Un texto que no\nacaba: let's return 3\n\"\"\"\nreturn 3",
                  [(1, "return 3", .cadena), (3, "return", .palabraClave), (3, "3", .numero)])
        comprobar(.javascript, "const t = `uno ${f(`dos ${3}`, {a: 1})} tres\nreturn 4`; return 5",
                  [(0, "uno", .cadena), (0, "f", .funcion), (0, "dos", .cadena), (0, "3", .numero), (0, "tres", .cadena), (1, "return 4", .cadena), (1, "5", .numero)])
        comprobar(.shell, "cat <<'FIN' | sort\nif $x \"\nFIN\nif true; then",
                  [(0, "sort", .funcion), (1, "if $x \"", .cadena), (2, "FIN", .tipo), (3, "if", .palabraClave)])
        comprobar(.shell, "x=$(cat <<-FIN\n\thola $nombre fin\n\tFIN\n)\nfi", [(1, "hola", .cadena), (1, "$nombre", .tipo), (1, "fin", .cadena), (4, "fi", .palabraClave)])
        comprobar(.yaml, "- run: |\n    clave: 3 # no\n\n    otra\n  with: 3", [(1, "clave: 3 # no", .cadena), (3, "otra", .cadena), (4, "with", .tipo), (4, "3", .numero)])
        comprobar(.toml, "a = \"\"\"\nb = 3\n\"\"\"\nc = 3", [(1, "b = 3", .cadena), (3, "c", .tipo), (3, "3", .numero)])
        comprobar(.markdown, "```swift\nlet a = 1\n```\nlet a = 1", [(1, "let", .palabraClave), (1, "1", .numero), (3, "let", nil)])
        comprobar(.html, "<!-- a\n<b> --><script>\nconst a = 1; // fin </script><p class=\"let\">Don't</p>",
                  [(1, "<b>", .comentario), (2, "const", .palabraClave), (2, "// fin", .comentario), (2, "p", .palabraClave), (2, "Don't", nil)])
        comprobar(.rust, "let r = r#\"con \"dos\"\nlet\"#; let c = 1;", [(0, "dos", .cadena), (1, "c", nil), (1, "1", .numero)])
        comprobar(.sql, "SELECT 'it''s\nFROM' FROM t", [(0, "it''s", .cadena), (1, "FROM'", .cadena), (1, "t", nil)])
        // Una que no puede seguir no arrastra a las de abajo.
        comprobar(.swift, "let a = \"sin cerrar\nlet b = 1", [(1, "let", .palabraClave)])
        comprobar(.c, "char *a = \"uno \\\nint dos\"; int b;", [(1, "int dos", .cadena), (1, "int b", nil), (1, "int", .cadena)])
    }

    @Test("Comillas que no abren nada, cadenas dentro de cadenas, expresiones regulares y JSX")
    func unaLinea() {
        comprobar(.swift, ##"let a = "uno \(f("dos", 3)) tres \" fin"; let b = #"x "y" \(z)"#; c(for: 1)"##,
                  [(0, "uno ", .cadena), (0, "dos", .cadena), (0, "3", .numero), (0, "fin", .cadena), (0, "let b", nil), (0, #"y" \(z)"#, .cadena), (0, "for", nil)])
        comprobar(.rust, "let c = '\"'; let d = '\\''; fn f<'a>(x: &'a str) {}", [(0, "let d", nil), (0, "fn", .palabraClave), (0, "'a", .tipo), (0, "str", .tipo)])
        comprobar(.python, "a = f'{b[\"c\"]:>3} {{no}}' + r'\\d'  # it's", [(0, "c", .cadena), (0, "{{no}}", .cadena), (0, "# it's", .comentario)])
        comprobar(.javascript, #"const r = /["'\/]+/gi, a = b / 2 / c; // fin"#, [(0, #"/["'\/]+/gi"#, .cadena), (0, "2", .numero), (0, "c;", nil), (0, "// fin", .comentario)])
        comprobar(.javascript, #"return <p className="a" {...x}>Don't {si ? <B n={1}/> : "no"} let</p>; let z = 1"#,
                  [(0, "className", .tipo), (0, "Don't", nil), (0, "B", .tipo), (0, "1", .numero), (0, "no", .cadena), (0, " let<", nil), (0, "z", nil)])
        comprobar(.tsx, "const f = <T,>(x: T) => 1; const g = <A extends B>(x: A) => 2", [(0, "const g", nil), (0, "2", .numero)])
        comprobar(.cpp, #"auto s = R"x(hola " )" y)x"; int n = 1'000'000;"#, [(0, #"hola " )" y"#, .cadena), (0, "int", .tipo), (0, "1'000'000", .numero)])
        comprobar(.css, "a { background: url(http://x.y/z) no-repeat; color: #fff }", [(0, "http://x.y/z", .cadena), (0, "color", .tipo), (0, "#fff", .numero)])
        comprobar(.scss, "$a: url(http://x); // fin", [(0, "http://x", .cadena), (0, "// fin", .comentario)])
        comprobar(.shell, #"echo "a $(cat "$f" | wc) b" done; if x"#, [(0, "echo", .funcion), (0, "$f", .tipo), (0, "wc", .funcion), (0, " b", .cadena), (0, "done", nil), (0, "if", .palabraClave)])
        comprobar(.kotlin, "val data = value; data class A(val b: Int)", [(0, "value", nil), (0, "data class", nil), (0, "A", .tipo)])
    }

    @Test("Lo que se parece a una comilla, a un comentario o a un texto de varias líneas y no lo es")
    func parecidos() {
        // Un desplazamiento de bits no anuncia un texto, y de dos anunciados viene antes el primero.
        comprobar(.shell, "x=$((1 << n)); (( a<<b ))\nif true; then", [(0, "n)", nil), (1, "if", .palabraClave)])
        comprobar(.shell, "cat <<A <<'B'\nuno $x\nA\ndos $x\nB\nfi", [(1, "$x", .tipo), (2, "A", .tipo), (3, "dos $x", .cadena), (4, "B", .tipo), (5, "fi", .palabraClave)])
        comprobar(.shell, #"[[ $x =~ ^(uno|"dos")\ $ ]] && echo si 2>&1 fin"#, [(0, "^(uno|", .cadena), (0, "echo", .funcion), (0, "fin", nil)])
        comprobar(.shell, "case $x in\n  uno|dos) echo;;\nesac\nL=(uno # nota\n  dos \"$x\")\nls",
                  [(1, "uno", nil), (1, "dos", nil), (1, "echo", .funcion), (3, "uno", nil), (3, "# nota", .comentario), (4, "dos", nil), (4, "$x", .tipo), (5, "ls", .funcion)])
        comprobar(.python, "a = f'{n:#06x} {d[1:2]} {b:>{ancho}}' + 'x' # fin\nb = f'{uno +\n  2} tres'\nc = 3",
                  [(0, ":#06x", .cadena), (0, "2", .numero), (0, "ancho", nil), (0, "'x'", .cadena), (0, "# fin", .comentario),
                   (1, "uno", nil), (2, "2", .numero), (2, "tres'", .cadena), (3, "3", .numero)])
        comprobar(.kotlin, "val a = \"uno ${\n  x } dos\"; val b = 1", [(0, "uno", .cadena), (1, "x", nil), (1, "dos\"", .cadena), (1, "1", .numero)])
        comprobar(.swift, ##"let r = /https?:\/\/["']/; let s = a / 2 / b; reduce(1, /); let t = #/a"b\/"##, [(0, ##"/https?:\/\/["']/"##, .cadena), (0, "2", .numero), (0, "let t", nil), (0, "/a\"b", .cadena)])
        comprobar(.swift, "let r = #/\n  \"uno # nota\n/#; let s = 1", [(1, "uno", .cadena), (2, "1", .numero)])
        comprobar(.swift, "static func /(a: Uno, b: Dos) -> Tres { a.x/b.y }", [(0, "Uno", .tipo), (0, "Tres", .tipo)])
        comprobar(.typescript, #"const x = a++ / 2, y = b! / 3; const z = "s/"; if (!/"/.test(w)) return 4"#,
                  [(0, "2", .numero), (0, "3", .numero), (0, #""s/""#, .cadena), (0, #"/"/"#, .cadena), (0, "4", .numero)])
        comprobar(.tsx, #"return <Lista<Fila<A>> alto={1} clase="b">Don't</Lista>; const z = 2"#,
                  [(0, "alto", .tipo), (0, "\"b\"", .cadena), (0, "Don't", nil), (0, "2", .numero)])
        comprobar(.c, "#pragma once /* abre\nint */ int a = 1'000;\n// sigue \\\nint b;\nint c;",
                  [(0, "/* abre", .comentario), (1, "int */", .comentario), (1, "1'000", .numero), (3, "int b;", .comentario), (4, "int", .tipo)])
        comprobar(.sql, #"SELECT E'a\'b', '\', $$it's$$ FROM t"#, [(0, #"E'a\'b'"#.dropFirst().description, .cadena), (0, "it's", .cadena), (0, "FROM", .palabraClave)])
        comprobar(.html, "<svg><![CDATA[ a < b \"x\nit's ]]><path d=\"M1\"/>", [(1, "it's", .cadena), (1, "path", .palabraClave), (1, "\"M1\"", .cadena)])
        comprobar(.yaml, "# uno: dos\na: 1", [(0, "# uno: dos", .comentario), (1, "a", .tipo)])
        comprobar(.toml, "a = [\n  [\"b\"]\n]\n[c]\nd = 1", [(1, "\"b\"", .cadena), (3, "[c]", .palabraClave), (4, "d", .tipo)])
        comprobar(.markdown, "1. ```sh\n   echo \"x\"\n   ```\nfin `x`", [(1, "echo", .funcion), (3, "fin", nil), (3, "`x`", .cadena)])
    }

    @Test("Lo que queda abierto se sabe igual al colorear una línea que al pasar por ella")
    func seguirComoColorear() {
        let raras = ["let r = a / 2 / \"x", "/x\"/ /* a", "f\"{a:", "}\" ' ``` <<A $((1<<b", "<a b='", "=(a \"$(", "#/ [ {", "|", "x! / y++ / 2 */ ]"]
        for lenguaje in LenguajeRevision.allCases where lenguaje != .desconocido {
            var estado = EstadoCodigo.inicio
            for texto in raras + raras.reversed() {
                var analizador = AnalizadorCodigo(texto, lenguaje: lenguaje, estado: estado, anota: true)
                analizador.recorrer()
                comprobarLimites(analizador.tramos, texto)
                ResaltadoRevision.seguir(&estado, tras: texto, lenguaje: lenguaje)
                #expect(analizador.estado == estado, "\(lenguaje.rawValue): \(texto)")
            }
        }
    }

    @Test("Una línea enorme hecha para que buscar en ella no acabe se recorre igual de deprisa", arguments: [
        (LenguajeRevision.shell, "a|", 20_000), (.toml, "a ", 20_000), (.markdown, "](", 20_000), (.javascript, "=/[", 33_000),
    ])
    func lineaHostil(lenguaje: LenguajeRevision, trozo: String, veces: Int) {
        var estado = EstadoCodigo.inicio
        // Mirando cada vez hasta el final, cada una pasa de los cuarenta segundos; así, se queda en unos cinco.
        let tarda = ContinuousClock().measure { ResaltadoRevision.seguir(&estado, tras: String(repeating: trozo, count: veces), lenguaje: lenguaje) }
        #expect(tarda < .seconds(20), "\(tarda)")
    }

    @Test("Lo que hay debajo del último cambio también se colorea con lo que tiene encima")
    func debajoDelUltimo() throws {
        let lineas = ["\"\"\"abre", "uno", "dos", "return 3", "\"\"\"", "return 4"]
        let trozos = [TrozoCambio(lineas: [LineaCambio(tipo: .mas, antes: nil, despues: 1, texto: lineas[0]),
                                           LineaCambio(tipo: .igual, antes: 1, despues: 2, texto: lineas[1])])]
        let suyos = try #require(EstadosArchivo(ArchivoPorColorear(ruta: "a.py", clave: "a", trozos: trozos, entero: lineas, raiz: nil)))
        #expect(suyos.estado(SitioLinea(lado: .ahora, numero: 4)) != .inicio)
        #expect(suyos.estado(SitioLinea(lado: .ahora, numero: 6)) == .inicio)
        #expect(suyos.estado(SitioLinea(lado: .antes, numero: 3)) == .inicio, "antes no había texto")
    }

    @Test("Un trozo que empieza a mitad de un texto se colorea con lo que tiene encima, en cada versión con lo suyo")
    func trozoAMitad() throws {
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        // En la de antes, la línea 2 no abría nada.
        let ahora = ["import os", "\"\"\"abre", "uno", "dos", "return 3", "cuatro", "\"\"\"", "return 4", "fin", "return 5"]
        try ahora.joined(separator: "\n").write(to: carpeta.appending(path: "a.py"), atomically: true, encoding: .utf8)
        let trozos = [TrozoCambio(lineas: [LineaCambio(tipo: .igual, antes: 1, despues: 1, texto: ahora[0]),
                                           LineaCambio(tipo: .menos, antes: 2, despues: nil, texto: "pass"),
                                           LineaCambio(tipo: .mas, antes: nil, despues: 2, texto: ahora[1])]),
                      TrozoCambio(lineas: [LineaCambio(tipo: .igual, antes: 5, despues: 5, texto: ahora[4]),
                                           LineaCambio(tipo: .mas, antes: nil, despues: 6, texto: ahora[5])])]
        func estados(_ raiz: String?) throws -> EstadosArchivo {
            try #require(EstadosArchivo(ArchivoPorColorear(ruta: "a.py", clave: "a", trozos: trozos, entero: nil, raiz: raiz)))
        }
        let suyos = try estados(carpeta.path)
        #expect(suyos.estado(SitioLinea(lado: .ahora, numero: 5)) != .inicio, "dentro del texto")
        #expect(suyos.estado(SitioLinea(lado: .antes, numero: 5)) == .inicio, "antes no había texto")
        #expect(suyos.estado(SitioLinea(lado: .ahora, numero: 8)) == .inicio, "ya se ha cerrado")
        #expect(try estados(nil).estado(SitioLinea(lado: .ahora, numero: 5)) == .inicio, "sin el archivo no se inventa")
        // El de la carpeta ya no es el que se enseña: no vale.
        try "otra\ncosa".write(to: carpeta.appending(path: "a.py"), atomically: true, encoding: .utf8)
        #expect(try estados(carpeta.path).estado(SitioLinea(lado: .ahora, numero: 5)) == .inicio)

        func supuesto(_ lenguaje: LenguajeRevision, _ lineas: [String]) -> Bool { ResaltadoRevision.suponer(lineas, lenguaje: lenguaje) != .inicio }
        #expect(supuesto(.swift, ["  sigue", "  acaba */", "let a"]))
        #expect(!supuesto(.swift, ["let a /* b */"]) && !supuesto(.swift, ["let a"]))
        #expect(supuesto(.python, ["uno", "acaba.\"\"\"", "return"]))
        #expect(!supuesto(.python, ["def a():", "    \"\"\"Abre", "    \"\"\""]) && !supuesto(.python, ["x = \"\"\"", "a"]))
        #expect(supuesto(.html, ["a -->", "<!-- b -->"]))
    }

    // MARK: Contraste

    @Test("El código, sus colores, los avisos y lo encontrado se leen sobre verde, rojo y lo que cambia, en todos los estilos y con cualquier cristal",
          arguments: BaseEstilo.allCases)
    func contrasteSintaxis(base: BaseEstilo) {
        typealias RGB = SIMD3<Double>
        func rgb(_ c: ColorTema) -> RGB { ContrasteAspectoTests.rgb(c) }
        func sobre(_ c: ColorTema, _ alfa: Double, _ bajo: RGB) -> RGB { rgb(c) * alfa + bajo * (1 - alfa) }
        var fallos: [String] = []
        for oscuro in [false, true] {
            for (cristal, alto) in [(0.0, false), (0.5, false), (1, false), (0, true)] {
                let colores = ColoresEstilo(AspectoBrida(base: base), cristal: cristal)
                let suyos = colores.sintaxis(oscuro: oscuro, alto: alto)
                let cristalTema = oscuro ? colores.cristalOscuro : colores.cristalClaro, paleta = cristalTema.paleta
                // Lo que hay detrás se compone aquí por su cuenta, con lo que el material deja pasar medido en pantalla.
                typealias Alto = PaletaAltaContraste
                let superficie = alto ? ColorTema(oscuro ? Alto.superficieOscura : Alto.superficieClaro) : paleta.superficie
                let mas = alto ? ColorTema(oscuro ? Alto.activoOscuro : Alto.activoClaro) : paleta.activo
                let menos = alto ? ColorTema(oscuro ? Alto.errorOscuro : Alto.errorClaro) : paleta.error
                var bases = [rgb(superficie)]
                if cristal > 0 {
                    for (_, material) in ContrasteAspectoTests.material(oscuro: oscuro) {
                        for fondo in [paleta.fondo, paleta.tono] { bases.append(sobre(superficie, cristalTema.superficie, sobre(fondo, cristalTema.velo, material))) }
                    }
                }
                let fondos = bases.flatMap { base in
                    [base] + [mas, menos].flatMap { tinte in
                        [sobre(tinte, SintaxisTema.suave, base), sobre(tinte, SintaxisTema.fuerte, sobre(tinte, SintaxisTema.suave, base))]
                    }
                }
                func exigir(_ que: String, _ color: ColorTema, _ minimo: Double) {
                    let peor = fondos.map { ContrasteTokensTests.razon(rgb(color), $0) }.min() ?? 0
                    if peor < minimo { fallos.append("\(que) \(oscuro ? "oscuro" : "claro") cristal \(cristal) alto \(alto): \(peor)") }
                }
                let codigo = [("clave", suyos.clave), ("función", suyos.funcion), ("tipo", suyos.tipo), ("cadena", suyos.cadena),
                              ("número", suyos.numero), ("comentario", suyos.comentario)]
                for (nombre, color) in codigo + [("texto", suyos.texto), ("renglón", suyos.renglon), ("aviso", suyos.aviso), ("más", suyos.mas), ("menos", suyos.menos)] {
                    exigir(nombre, color, 4.5)
                }
                exigir("marco", suyos.marco, 3)
                // La letra que engaña va en negativo sobre el ámbar.
                let engano = ContrasteTokensTests.razon(rgb(superficie), rgb(suyos.aviso))
                if engano < 4.5 { fallos.append("engaño \(oscuro) \(cristal) \(alto): \(engano)") }
                let hallado = ContrasteTokensTests.razon(rgb(suyos.sobreHallado), rgb(suyos.hallado))
                if hallado < 4.5 { fallos.append("hallado \(oscuro) \(cristal) \(alto): \(hallado)") }
                // Lo que se mira, que también va relleno, no parece un aviso; ni lo parece ningún color del código.
                for (nombre, color) in codigo + [("hallado", suyos.hallado)] where distancia(color, suyos.aviso) < 0.12 {
                    fallos.append("\(nombre) parece un aviso, \(oscuro ? "oscuro" : "claro") cristal \(cristal) alto \(alto): \(distancia(color, suyos.aviso))")
                }
                // Ningún color del código se confunde con los demás.
                for (n, uno) in codigo.enumerated() {
                    for otro in codigo[(n + 1)...] where distancia(uno.1, otro.1) < 0.055 {
                        fallos.append("\(uno.0) y \(otro.0) se confunden, \(oscuro ? "oscuro" : "claro") cristal \(cristal) alto \(alto): \(distancia(uno.1, otro.1))")
                    }
                }
            }
        }
        #expect(fallos.isEmpty, "\(base.rawValue): \(fallos.count) fallos\n\(fallos.prefix(12).joined(separator: "\n"))")
    }

    private func distancia(_ a: ColorTema, _ b: ColorTema) -> Double {
        let resta = ContrasteAspectoTests.rgb(a) - ContrasteAspectoTests.rgb(b)
        return (resta * resta).sum().squareRoot()
    }

    @Test("Una letra que engaña se ve dentro de un tipo y dentro de lo que se ha encontrado", arguments: [false, true])
    func enganoALaVista(oscuro: Bool) throws {
        _ = FuentesBrida.registrar()
        let tintas = TintasCodigo(TemaActivo.compartido.colores, oscuro: oscuro, alto: TemaActivo.compartido.contrasteAlto)
        let ambar = try #require(tintas.aviso.usingColorSpace(.sRGB))
        /// Los puntos ámbar que hay en la línea dibujada.
        func ambares(_ texto: String, nota: String? = nil, buscado: Range<Int>? = nil) throws -> Int {
            let celda = CeldaCodigo(frame: NSRect(x: 0, y: 0, width: 700, height: 19))
            celda.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
            let visible = LineaVisible(texto[...], nota: nota)
            var pintura = PinturaCodigo()
            pintura.colores = ResaltadoRevision.tramos(visible.texto, lenguaje: .swift)
            pintura.actual = buscado
            celda.poner(.linea(LineaRevision(tipo: .mas, antes: nil, ahora: 1, visible: visible, cambio: nil)), medidas: MedidasCodigo(cifras: 3), numeros: 2,
                        senalada: false, actual: false, encima: false, pintura: pintura)
            let mapa = try #require(celda.bitmapImageRepForCachingDisplay(in: celda.bounds))
            celda.cacheDisplay(in: celda.bounds, to: mapa)
            var cuantos = 0
            for x in 0..<mapa.pixelsWide {
                for y in 0..<mapa.pixelsHigh {
                    guard let suyo = mapa.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if abs(suyo.redComponent - ambar.redComponent) + abs(suyo.greenComponent - ambar.greenComponent) + abs(suyo.blueComponent - ambar.blueComponent) < 0.06 { cuantos += 1 }
                }
            }
            return cuantos
        }
        let engana = "let a: Vist\u{430}Revision = 1"
        let hallado = 7..<27
        #expect(try ambares("let a: VistaRevision = 1") == 0, "el código normal no lleva nada del color de los avisos")
        let relleno = try ambares(engana)
        #expect(relleno > 400, "va relleno")
        #expect(try ambares(engana, buscado: hallado) > 400, "también dentro de lo encontrado")
        let conNota = try ambares("let a = 1", nota: "sin salto")
        #expect(conNota > 0 && conNota * 2 < relleno, "lo que dice Brida de la línea no va relleno: no engaña (\(conNota))")
    }

    // MARK: Motor de búsqueda

    private func lineasDePrueba() -> [LineaCambio] {
        [
            LineaCambio(tipo: .igual, antes: 1, despues: 1, texto: "let valor = 1 // valor"),
            LineaCambio(tipo: .menos, antes: 2, despues: nil, texto: "const precio = 2"),
            LineaCambio(tipo: .mas, antes: nil, despues: 2, texto: "const precio = 3 // precio"),
            LineaCambio(tipo: .mas, antes: nil, despues: 3, texto: "const VALOR = precio(4)"),
        ]
    }

    private func buscar(_ consulta: ConsultaBusqueda, _ lineas: [LineaCambio], ruta: String = "a.ts", desde: SitioLinea? = nil) async throws -> ResultadoBusquedaRevision {
        try await MotorBusquedaRevision.buscar(consulta, en: [ArchivoBusquedaRevision(ruta: ruta, trozos: [TrozoCambio(lineas: lineas)])], desde: (ruta, desde))
    }

    @Test("Buscar distingue mayúsculas, respeta la versión de cada línea y cuenta en letras, no en bytes")
    func busquedaEnArchivo() async throws {
        let sinMayus = try await buscar(consulta("valor"), lineasDePrueba())
        #expect(sinMayus.total == 3 && sinMayus.coincidencias.map(\.rango) == [4..<9, 17..<22, 6..<11])
        #expect(sinMayus.coincidencias.allSatisfy { $0.sitio.lado == .ahora && $0.ruta == "a.ts" })
        let conMayus = try await buscar(consulta("VALOR", mayusculas: true), lineasDePrueba())
        #expect(conMayus.coincidencias.map(\.rango) == [6..<11] && conMayus.coincidencias.map(\.sitio) == [SitioLinea(lado: .ahora, numero: 3)])
        let precio = try await buscar(consulta("precio"), lineasDePrueba())
        #expect(precio.coincidencias.map(\.sitio) == [SitioLinea(lado: .antes, numero: 2), SitioLinea(lado: .ahora, numero: 2),
                                                       SitioLinea(lado: .ahora, numero: 2), SitioLinea(lado: .ahora, numero: 3)])
        #expect(precio.coincidencias.map(\.rango) == [6..<12, 6..<12, 20..<26, 14..<20])
        #expect(precio.indices(de: LineaHallada(ruta: "a.ts", sitio: SitioLinea(lado: .ahora, numero: 2), parte: 0)) == 1..<3)
        #expect(precio.indices(de: LineaHallada(ruta: "b.ts", sitio: SitioLinea(lado: .ahora, numero: 2), parte: 0)).isEmpty)

        func rangos(_ buscado: String, _ texto: String, regex: Bool = false) async throws -> [Range<Int>] {
            try await buscar(consulta(buscado, regex: regex), [LineaCambio(tipo: .igual, antes: 1, despues: 1, texto: texto)]).coincidencias.map(\.rango)
        }
        #expect(try await rangos("ñu", "añ👨‍👩‍👧ÑU ñu") == [3..<5, 6..<8])
        #expect(try await rangos("u", "añ👨‍👩‍👧ÑU ñu", regex: true) == [4..<5, 7..<8])
        #expect(try await rangos("aa", "aaaaa") == [0..<2, 2..<4])
        #expect(try await rangos("\u{301}", "e\u{301}a", regex: true) == [0..<1], "media letra señala la letra entera")
        #expect(try await rangos("x", "\tx") == [4..<5], "el tabulador ocupa lo que se ve")
    }

    @Test("La primera es la que hay desde donde se mira, y si no queda ninguna se da la vuelta")
    func desdeDondeSeMira() async throws {
        let desde2 = try await buscar(consulta("valor"), lineasDePrueba(), desde: SitioLinea(lado: .ahora, numero: 2))
        #expect(desde2.primera == 2)
        #expect(try await buscar(consulta("nota"), lineasDePrueba(), desde: SitioLinea(lado: .ahora, numero: 3)).primera == 0)
        #expect(try await buscar(consulta("let"), lineasDePrueba(), desde: SitioLinea(lado: .ahora, numero: 3)).primera == 0)
    }

    @Test("Lo que falta de una línea larguísima también se busca, y su parte se enseña al ir")
    func lineaLarguisima() async throws {
        let larga = String(repeating: "a", count: 5_000) + "aguja" + String(repeating: "b", count: 3_000)
        let resultado = try await buscar(consulta("aguja"), [LineaCambio(tipo: .mas, antes: nil, despues: 1, texto: larga)], ruta: "a.js")
        #expect(resultado.coincidencias.map(\.linea.parte) == [2] && resultado.coincidencias.map(\.rango) == [1_000..<1_005])

        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen(MuestraRevision.sobre(#""archivos":[]"#))
        almacen.recibir(CambiosAgentes(archivos: [ArchivoCambiado(ruta: "a.js", mas: 1, trozos: [TrozoCambio(lineas: [LineaCambio(tipo: .mas, antes: nil, despues: 1, texto: larga)])])]))
        #expect(almacen.filas.count == 2, "una parte y lo que falta")
        almacen.ir(a: try #require(resultado.coincidencias.first))
        try await esperar("la línea entera") { almacen.filas.count == 5 && almacen.salto?.destino?.parte == 2 }
        #expect(almacen.salto?.destino?.letras == 1_000..<1_005 && almacen.salto?.destino?.tomarElTeclado == false)
    }

    @Test("En una línea larguísima también se encuentra lo que queda entre dos partes, y el principio y el final son los de la línea")
    func entreDosPartes() async throws {
        let larga = String(repeating: "x", count: LineaVisible.tope - 2) + "aguja" + String(repeating: "\t", count: LineaVisible.tope) + "fin"
        let lineas = [LineaCambio(tipo: .mas, antes: nil, despues: 1, texto: larga)]
        for regex in [false, true] {
            let hallado = try await buscar(consulta("aguja", regex: regex), lineas)
            #expect(hallado.total == 1 && hallado.coincidencias.first?.linea.parte == 0)
            #expect(hallado.coincidencias.first?.rango == LineaVisible.tope - 2..<LineaVisible.tope, "se señala lo que cabe en su parte")
        }
        #expect(try await buscar(consulta("^.", regex: true), lineas).total == 1)
        let final = try await buscar(consulta(".$", regex: true), lineas)
        #expect(final.total == 1 && final.coincidencias.first?.linea.parte == 2)
    }

    @Test("Si la expresión regular se rinde con una línea enorme, se dice: no es que no haya nada")
    func expresionQueSeRinde() async throws {
        let lineas = [LineaCambio(tipo: .mas, antes: nil, despues: 1, texto: String(repeating: "ab", count: 200_000))]
        await #expect(throws: ErrorBusquedaRevision.tardaDemasiado) { try await self.buscar(self.consulta("(a|b)*c", regex: true), lineas) }
        #expect(try await buscar(consulta("ba$", regex: true), lineas).total == 0)
        #expect(try await buscar(consulta("ab$", regex: true), lineas).total == 1)
    }

    @Test("La expresión regular vale para buscar y avisa cuando está mal; las coincidencias vacías no cuentan")
    func busquedaRegex() async throws {
        let conRegex = try await buscar(consulta(#"precio\(\d\)"#, regex: true), lineasDePrueba())
        #expect(conRegex.coincidencias.map(\.rango) == [14..<23])
        #expect(try await buscar(consulta("VALOR", regex: true), lineasDePrueba()).total == 3)
        #expect(try await buscar(consulta("VALOR", mayusculas: true, regex: true), lineasDePrueba()).total == 1)
        #expect(try await buscar(consulta("x*", regex: true), lineasDePrueba()).total == 0)
        await #expect(throws: ErrorBusquedaRevision.expresionInvalida) { try await self.buscar(self.consulta("[", regex: true), self.lineasDePrueba()) }
    }

    @Test("Una expresión regular que no acabaría nunca se corta, sola o al pedirle que pare")
    func expresionSinFin() async throws {
        let mala = consulta("(a+)+$", regex: true)
        let lineas = [LineaCambio(tipo: .mas, antes: nil, despues: 1, texto: String(repeating: "a", count: 60) + "!")]
        let reloj = ContinuousClock(), inicio = reloj.now
        await #expect(throws: ErrorBusquedaRevision.tardaDemasiado) { try await self.buscar(mala, lineas) }
        #expect(reloj.now - inicio < .seconds(10))
        let tarea = Task { try await self.buscar(mala, lineas) }
        try await Task.sleep(for: .milliseconds(40))
        tarea.cancel()
        await #expect(throws: CancellationError.self) { try await tarea.value }
    }

    @Test("Ciento treinta mil líneas con cientos de miles de coincidencias: se cuentan todas y moverse entre ellas no cuesta")
    func muchasCoincidencias() async throws {
        let lineas = (1...130_000).map { LineaCambio(tipo: .mas, antes: nil, despues: $0, texto: "const valor\($0) = await valor(valor)") }
        let reloj = ContinuousClock(), inicio = reloj.now
        let resultado = try await buscar(consulta("valor"), lineas)
        let tarda = reloj.now - inicio
        #expect(resultado.total == 390_000 && resultado.coincidencias.count == MotorBusquedaRevision.topeGuardadas && resultado.truncado)
        let estado = EstadoBusquedaRevision()
        _ = estado.recibir(resultado, de: consulta("valor"), sinLeer: 0, ruta: "a.ts")
        let mover = reloj.measure { for _ in 0..<1_000 { _ = estado.mover(-1) } }
        print("REVISION-BUSCAR 130000 lineas=\(tarda) mover=\(mover / 1_000)")
        #expect(mover < .milliseconds(500), "mil saltos: \(mover)")
        #expect(estado.seleccion == MotorBusquedaRevision.topeGuardadas - 1_000)
    }

    @Test("Si cambian las líneas sin preguntar otra cosa, se sigue en la misma y no se mueve nada")
    func seSigueDondeEstaba() async throws {
        let estado = EstadoBusquedaRevision(), pregunta = consulta("valor")
        let primera = estado.recibir(try await buscar(pregunta, lineasDePrueba()), de: pregunta, sinLeer: 0, ruta: "a.ts")
        #expect(primera?.rango == 4..<9)
        #expect(estado.mover(1)?.rango == 17..<22)
        // Se abre un hueco: hay otra antes.
        let conMas = [LineaCambio(tipo: .igual, antes: 9, despues: 9, texto: "valor")] + lineasDePrueba()
        #expect(estado.recibir(try await buscar(pregunta, conMas), de: pregunta, sinLeer: 0, ruta: "a.ts") == nil)
        #expect(estado.seleccion == 2 && estado.actual?.rango == 17..<22)
        // En otro archivo, la primera se elige sin ir; Retorno va a ella y no a la segunda.
        #expect(estado.recibir(try await buscar(pregunta, lineasDePrueba(), ruta: "b.ts"), de: pregunta, sinLeer: 0, ruta: "b.ts") == nil)
        #expect(estado.seleccion == 0)
        #expect(estado.mover(1)?.rango == 4..<9)
        #expect(estado.mover(1)?.rango == 17..<22)
        #expect(estado.mover(1)?.rango == 6..<11)
        #expect(estado.mover(1)?.rango == 4..<9, "da la vuelta")
    }

    @Test("Buscar en todos va por orden, dice cuántos archivos no se han leído enteros y los lee si se pide")
    func busquedaEnTodos() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let lista = MuestraRevision.sobre(#""archivos":[\#(MuestraRevision.archivo("a.ts", mas: 1, trozos: MuestraRevision.trozo(["precio"]))),\#(MuestraRevision.archivo("b.ts", mas: 1))]"#)
        let suelto = MuestraRevision.archivo("b.ts", mas: 1, trozos: MuestraRevision.trozo(["un precio"]))
        let veces = Mutex(0)
        let ejecutor = EjecutorAgentesDoble { orden in
            guard case .verCarpeta(_, .archivo) = orden else { return lista }
            // La primera vez no se puede leer.
            let primera = veces.withLock { vez in vez += 1; return vez == 1 }
            return primera ? Data(#"{"version_contrato":1,"estado":"error","error":{"codigo":"no_esta","mensaje":"No se encuentra."}}"#.utf8)
                : MuestraRevision.sobre(String(suelto.dropFirst().dropLast()))
        }
        let almacen = AlmacenRevision(origen: .carpeta("/w"), cliente: AgentesCliente(ejecutor: ejecutor),
                                      registro: RegistroComentarios(clave: "/w", directorio: carpeta, deshacer: PilaDeshacer()), defaults: DefaultsDePrueba.nuevo()).unoAUno()
        await almacen.cargar()
        let pregunta = consulta("precio", ambito: .todos)
        let antes = almacen.paraBuscar(.todos)
        #expect(antes.archivos.map(\.ruta) == ["a.ts"] && antes.sinLeer == 1)
        #expect(almacen.paraBuscar(.archivo).sinLeer == 0)
        await almacen.leerLoQueFalta()
        #expect(almacen.falloAlLeerLoQueFalta != nil && almacen.paraBuscar(.todos).sinLeer == 1, "si no se puede leer, se dice")
        await almacen.leerLoQueFalta()
        #expect(almacen.falloAlLeerLoQueFalta == nil)
        let despues = almacen.paraBuscar(.todos)
        #expect(despues.sinLeer == 0 && !almacen.leyendoLoQueFalta)
        let resultado = try await MotorBusquedaRevision.buscar(pregunta, en: despues.archivos, desde: ("b.ts", nil))
        #expect(resultado.coincidencias.map(\.ruta) == ["a.ts", "b.ts"] && resultado.primera == 1)
    }

    @Test("Los colores no se esperan: la primera vez no hay y llegan después, una sola vez")
    func coloreadoAsincrono() async throws {
        let coloreado = ColoreadoRevision(), texto = #"func sumar(a: Int) -> Int { return a + 12 } // nota"#, sitio = SitioLinea(lado: .ahora, numero: 1)
        func archivo(_ ruta: String) -> ArchivoPorColorear {
            ArchivoPorColorear(ruta: ruta, clave: ruta, trozos: [TrozoCambio(lineas: [LineaCambio(tipo: .mas, antes: nil, despues: 1, texto: texto)])], entero: nil, raiz: nil)
        }
        var avisos = 0
        coloreado.alTerminar = { avisos += 1 }
        coloreado.abrir("a.swift") { archivo("a.swift") }
        #expect(coloreado.tramos(texto, sitio) == nil, "la primera vez no espera a analizar")
        try await esperar("los colores") { coloreado.tramos(texto, sitio) != nil }
        #expect(coloreado.tramos(texto, sitio)?.contains { $0.categoria == .funcion } == true)
        let antes = avisos
        coloreado.abrir("a.swift") { Issue.record("el mismo archivo no se vuelve a leer"); return nil }
        #expect(coloreado.tramos(texto, sitio) != nil && avisos == antes)
        coloreado.abrir("a.txt") { archivo("a.txt") }
        try await esperar("nada que colorear") { coloreado.tramos(texto, sitio) == [] }
    }

    // MARK: En la vista

    @Test("Con ⌘F se busca en la vista: teclear, Retorno va a la siguiente sin soltar el campo, Mayúsculas y expresión regular cambian lo encontrado, y Escape cierra y devuelve el teclado al código")
    func buscarEnLaVista() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = await almacen(try Fixture.datos("revision_cambios"))
        almacen.elegir("src/textos/idioma.ts")
        let estado = EstadoBusquedaRevision()
        let (ventana, tabla) = try await abrir(almacen, busqueda: estado)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        ventana.window.makeFirstResponder(tabla)
        try tecla("f", codigo: 3, en: tabla, [.command])
        try await esperar("la barra abierta") { estado.visible }
        try await ventana.asentar()
        let raiz = try #require(ventana.window.contentView)
        let campo = try #require(campoDeBusqueda(en: raiz))
        try await esperar("el campo recibe el teclado") { campo.currentEditor() is NSTextView }
        let editor = try #require(campo.currentEditor() as? NSTextView, "el campo de búsqueda recibe el teclado")
        // La petición de foco se consume cuando el campo lo recibe.
        try await esperar("el campo anota que tiene el foco") { estado.focoPedido == false }
        editor.insertText("catalogo", replacementRange: editor.selectedRange())
        try await esperar("las coincidencias de catalogo") { !estado.buscando && estado.resultado.total == 4 }
        #expect(estado.seleccion == 0)
        #expect(estado.actual?.sitio == SitioLinea(lado: .antes, numero: 5))
        #expect(almacen.salto?.sitio == SitioLinea(lado: .antes, numero: 5))
        #expect(almacen.salto?.destino?.tomarElTeclado == false)
        #expect(ventana.window.firstResponder is NSTextView, "la búsqueda no le quita el teclado al campo")

        // Los colores de sintaxis llegan después, sin bloquear, y las coincidencias se marcan en la tabla.
        try await esperar("los colores de las celdas") { self.celdasVisibles(tabla).contains { !$0.pintura.colores.isEmpty } }
        try await esperar("las coincidencias pintadas") { self.celdasVisibles(tabla).contains { !$0.pintura.rangos.isEmpty } }
        #expect(self.celdasVisibles(tabla).contains { $0.pintura.actual != nil })

        func pulsar(_ letras: String, _ codigo: UInt16, _ modificadores: NSEvent.ModifierFlags = []) throws {
            ventana.window.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modificadores, timestamp: 0, windowNumber: ventana.window.windowNumber,
                context: nil, characters: letras, charactersIgnoringModifiers: letras, isARepeat: false, keyCode: codigo)))
        }
        try pulsar("\r", 36)
        try await esperar("la segunda coincidencia") { estado.seleccion == 1 }
        #expect(estado.actual?.sitio == SitioLinea(lado: .ahora, numero: 6))
        #expect(ventana.window.firstResponder is NSTextView, "Retorno no suelta el campo")

        // ⌘G, con el teclado en el campo.
        func atajo(_ modificadores: NSEvent.ModifierFlags) throws -> Bool {
            ventana.window.performKeyEquivalent(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modificadores, timestamp: 0, windowNumber: ventana.window.windowNumber,
                context: nil, characters: "g", charactersIgnoringModifiers: modificadores.contains(.shift) ? "G" : "g", isARepeat: false, keyCode: 5)))
        }
        #expect(try atajo([.command]))
        try await esperar("⌘G va a la tercera") { estado.seleccion == 2 }
        #expect(try atajo([.command, .shift]))
        try await esperar("⇧⌘G vuelve a la segunda") { estado.seleccion == 1 }

        // Comentar mueve las filas, pero no lo que se está mirando.
        let salto = almacen.salto
        almacen.senaladas = [SitioLinea(lado: .ahora, numero: 1)]
        almacen.comentar()
        almacen.escribir("Una nota.")
        almacen.guardarBorrador()
        try await Task.sleep(for: .milliseconds(200))
        #expect(estado.seleccion == 1 && almacen.salto == salto)
        ventana.window.makeFirstResponder(campo)

        // Mayúsculas: «Idioma» con mayúscula solo aparece tres veces.
        estado.consulta.distinguirMayusculas = true
        estado.consulta.texto = "Idioma"
        try await esperar("solo Idioma con mayúsculas") { !estado.buscando && estado.resultado.total == 3 }
        #expect(estado.resultado.coincidencias.allSatisfy { $0.ruta == "src/textos/idioma.ts" })

        // Una expresión regular mal escrita avisa y no deja resultados.
        estado.consulta.expresionRegular = true
        estado.consulta.texto = "["
        try await esperar("el error de expresión regular") { estado.error == .expresionInvalida && !estado.buscando }
        #expect(estado.resultado.total == 0)

        // En todos: encuentra en otro archivo y ⌘G lleva hasta él.
        estado.consulta = consulta("idioma", ambito: .todos)
        try await esperar("las coincidencias en todos") { !estado.buscando && estado.error == nil && estado.resultado.total > 4 }
        #expect(estado.sinLeer == 0)
        #expect(estado.resultado.coincidencias.contains { $0.ruta == "src/paginas/portada.tsx" })
        #expect(estado.actual?.ruta == "src/textos/idioma.ts", "primero, lo encontrado en el archivo que se mira")
        for _ in 0..<120 where almacen.elegido != "src/paginas/portada.tsx" {
            try tecla("g", codigo: 5, en: tabla, [.command])
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(almacen.elegido == "src/paginas/portada.tsx")
        #expect(estado.actual?.ruta == "src/paginas/portada.tsx")

        // Escape cierra la búsqueda y devuelve el teclado al código.
        ventana.window.makeFirstResponder(tabla)
        try await ventana.asentar()
        try tecla("f", codigo: 3, en: tabla, [.command])
        try await esperar("otra vez la barra con el campo") { estado.visible && ventana.window.firstResponder is NSTextView }
        try await ventana.asentar()
        try pulsar("\u{1B}", 53)
        try await esperar("la barra cerrada") { !estado.visible }
        try await ventana.asentar()
        #expect(ventana.window.firstResponder is TablaRevision, "Escape devuelve el teclado al código")
        #expect(estado.focoPedido == false)
    }

    // MARK: Rendimiento

    @Test("Ciento treinta mil líneas de TypeScript: los colores son solo de lo que se ve, se calculan fuera del hilo principal y no empeoran el recorrido")
    func enormeConColores() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let lineas = (1...130_000).map {
            LineaCambio(tipo: $0 % 3 == 0 ? .mas : $0 % 3 == 1 ? .menos : .igual, antes: $0, despues: $0,
                        texto: "  const valor\($0) = await precio(idioma, carrito) // nota \($0)")
        }
        let almacen = await almacen(try Fixture.datos("revision_cambios"))
        let reloj = ContinuousClock()
        let preparar = reloj.measure {
            almacen.recibir(CambiosAgentes(archivos: [ArchivoCambiado(ruta: "grande.ts", mas: 130_000, trozos: [TrozoCambio(lineas: lineas)])]))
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
        // Se deja que se coloreen las filas que quedan a la vista y se mide un fotograma con los colores ya puestos.
        let inicioEspera = reloj.now
        for _ in 0..<300 {
            let celdas = celdasVisibles(tabla)
            if !celdas.isEmpty, celdas.allSatisfy({ !$0.pintura.colores.isEmpty }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let espera = reloj.now - inicioEspera
        let celdas = celdasVisibles(tabla)
        #expect(!celdas.isEmpty && celdas.allSatisfy { !$0.pintura.colores.isEmpty }, "las filas a la vista tienen colores")
        let dibujo = reloj.measure {
            for _ in 0..<100 {
                tabla.enumerateAvailableRowViews { fila, _ in
                    (fila.view(atColumn: 0) as? CeldaCodigo)?.needsDisplay = true
                }
                tabla.displayIfNeeded()
            }
        }
        var vivas = 0
        tabla.enumerateAvailableRowViews { _, _ in vivas += 1 }
        print("REVISION-COLOREADO preparar=\(preparar) recorridoMedia=\(recorrido / 300) recorridoPeor=\(peor) esperaColores=\(espera) dibujoMedio=\(dibujo / 100) celdas=\(celdas.count) filasVivas=\(vivas)")
        #expect(vivas < 400, "hay \(vivas) filas vivas")
    }
}
