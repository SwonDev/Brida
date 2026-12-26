//
//  GuardiaEstadoCompartidoTests.swift — lo compartido entre pruebas, siempre con su mecanismo
//
//  Cada suite declara cómo se aísla de las demás: con su estado propio por tarea
//  (.estadoDePruebaPropio) o bajo el cerrojo común (.estadoCompartidoEnSerie).
//  Las que dibujan vistas o mutan estado global del proceso tienen que ir bajo el cerrojo.
//  BRIDA_GUARDIA_ESTADO_RAIZ sobreescribe la carpeta para ejercitar la guardia con copias mutadas.
//

import Foundation
import Testing

private let rasgosDeAislamiento = [".estadoDePruebaPropio", ".estadoCompartidoEnSerie"]

/// Vistas y ayudantes de render: SwiftUI puede leer o cambiar lo compartido fuera de la tarea de la prueba.
private let patronesDeInterfaz = [
    "NSHostingView", "ImageRenderer", "ArbolAccesible", "EscenaArbol", "EscenaArmazon",
    "EscenasEstudio", "CapturasInterfazTests", "bitmapImageRepForCachingDisplay",
    "cacheDisplay", "fotografiar", "VentanaPrueba", "VentanaArmazon", "VistaCaptura",
]

/// Cambios de estado global que el aislamiento por tarea no cubre.
private let patronesGlobales = [
    "setenv(", "unsetenv(", "putenv(", "FuentesBrida.registrar(", "SesionWebX.abrirFuera",
    "AspectoBarra.compartido.aplicar(",
]

/// La mutación de entorno de esta suite corre dentro de processExitsWith: es un proceso hijo.
private let excepcionesDeEntorno: Set<String> = ["AlmacenBridaTests.swift"]

private func carpetaDePruebas() -> URL {
    if let override = ProcessInfo.processInfo.environment["BRIDA_GUARDIA_ESTADO_RAIZ"], !override.isEmpty {
        return URL(fileURLWithPath: override, isDirectory: true)
    }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
}

/// Contenido entre paréntesis de cada declaración @Suite(...) del texto, saltando comentarios.
private func declaracionesDeSuite(en texto: String) -> [String] {
    let lineas = texto.components(separatedBy: .newlines).filter {
        let limpia = $0.trimmingCharacters(in: .whitespaces)
        return !limpia.hasPrefix("//") && !limpia.hasPrefix("/*") && !limpia.hasPrefix("*")
    }
    let caracteres = Array(lineas.joined(separator: "\n"))
    var resultado: [String] = []
    var i = 0
    while i + 6 <= caracteres.count {
        if String(caracteres[i..<(i + 6)]) == "@Suite",
           i + 6 == caracteres.count || !(caracteres[i + 6].isLetter || caracteres[i + 6].isNumber || caracteres[i + 6] == "_") {
            var j = i + 6
            while j < caracteres.count, caracteres[j].isWhitespace { j += 1 }
            if j < caracteres.count, caracteres[j] == "(" {
                let inicio = j
                var profundidad = 0
                var enCadena = false
                var k = j
                var fin: Int?
                while k < caracteres.count {
                    let c = caracteres[k]
                    if enCadena {
                        if c == "\\" { k += 2; continue }
                        if c == "\"" { enCadena = false }
                    } else if c == "\"" {
                        enCadena = true
                    } else if c == "(" {
                        profundidad += 1
                    } else if c == ")" {
                        profundidad -= 1
                        if profundidad == 0 { fin = k; break }
                    }
                    k += 1
                }
                if let fin {
                    resultado.append(String(caracteres[(inicio + 1)..<fin]))
                    i = fin + 1
                    continue
                }
                resultado.append(String(caracteres[(inicio + 1)...]))
                break
            }
        }
        i += 1
    }
    return resultado
}

/// Sin comentarios ni textos de varias líneas: un programa que una prueba escribe y compila no es código suyo.
private func lineasDeCodigo(_ texto: String) -> String {
    var enTexto = false
    return texto.components(separatedBy: .newlines).filter {
        let limpia = $0.trimmingCharacters(in: .whitespaces), dentro = enTexto
        if limpia.split(separator: "\"\"\"", omittingEmptySubsequences: false).count.isMultiple(of: 2) { enTexto.toggle() }
        return !dentro && !limpia.hasPrefix("//") && !limpia.hasPrefix("/*") && !limpia.hasPrefix("*")
    }.joined(separator: "\n")
}

/// Pruebas sueltas y tipos con pruebas que no llevan ninguno de los dos mecanismos. Leen el idioma, el tema o el
/// movimiento que otra suite cambia a la vez: pasan solas y fallan con todas.
private func sinMecanismo(en codigo: String) -> [String] {
    let tipo = /^(?:(?:public|private|fileprivate|final|nonisolated) )*(?:struct|class|enum|actor) (\w+)/
    let aislada = { (texto: String) in rasgosDeAislamiento.contains { texto.contains($0) } }
    var fallos: [String] = []
    var atributos = "", actual: (nombre: String, cubierto: Bool)?
    for linea in codigo.components(separatedBy: "\n") {
        if let encontrado = linea.replacing(/^(?:@\w+(?:\(.*?\))? )+/, with: "").firstMatch(of: tipo) {
            actual = (String(encontrado.1), aislada(atributos + linea))
            atributos = ""
        } else if linea.hasPrefix("@") || (!atributos.isEmpty && !linea.contains(/\bfunc \w/)) {
            atributos += linea
        } else if linea.first?.isWhitespace == true, linea.contains("@Test"), let tipoActual = actual, !tipoActual.cubierto {
            fallos.append("\(tipoActual.nombre) tiene pruebas")
            actual = nil
        }
        if !atributos.isEmpty, let funcion = linea.firstMatch(of: /\bfunc (\w+)/) {
            if atributos.contains("@Test") || linea.contains("@Test"), !aislada(atributos + linea) {
                fallos.append("la prueba suelta \(funcion.1)")
            }
            atributos = ""
        }
    }
    return fallos
}

private func violaciones(en carpeta: URL) throws -> [String] {
    var fallos: [String] = []
    guard let enumerador = FileManager.default.enumerator(at: carpeta, includingPropertiesForKeys: nil) else {
        throw CocoaError(.fileReadNoSuchFile)
    }
    while let url = enumerador.nextObject() as? URL {
        guard url.pathExtension == "swift", url.lastPathComponent != "GuardiaEstadoCompartidoTests.swift" else { continue }
        let texto = try String(contentsOf: url, encoding: .utf8)
        let suites = declaracionesDeSuite(en: texto)
        let nombre = url.lastPathComponent
        fallos += sinMecanismo(en: lineasDeCodigo(texto)).map { "\(nombre): \($0) sin .estadoDePruebaPropio ni .estadoCompartidoEnSerie" }
        guard !suites.isEmpty else { continue }
        for (indice, suite) in suites.enumerated() {
            let rasgos = rasgosDeAislamiento.filter { suite.contains($0) }
            if rasgos.isEmpty {
                fallos.append("\(nombre): la suite \(indice + 1) no declara .estadoDePruebaPropio ni .estadoCompartidoEnSerie")
            } else if rasgos.count > 1 {
                fallos.append("\(nombre): la suite \(indice + 1) declara los dos mecanismos a la vez")
            }
        }
        let bajoCerrojo = suites.allSatisfy { $0.contains(".estadoCompartidoEnSerie") }
        guard !bajoCerrojo else { continue }
        let codigo = lineasDeCodigo(texto)
        for patron in patronesDeInterfaz where codigo.contains(patron) {
            fallos.append("\(nombre): usa «\(patron)» sin .estadoCompartidoEnSerie")
        }
        let patronesAplicables = excepcionesDeEntorno.contains(nombre)
            ? patronesGlobales.filter { !["setenv(", "unsetenv(", "putenv("].contains($0) }
            : patronesGlobales
        for patron in patronesAplicables where codigo.contains(patron) {
            fallos.append("\(nombre): cambia estado global con «\(patron)» sin .estadoCompartidoEnSerie")
        }
    }
    return fallos
}

@Suite("Guardia: lo compartido entre pruebas siempre tiene su mecanismo", .estadoDePruebaPropio)
struct GuardiaEstadoCompartidoTests {

    @Test("Todas las suites de la app declaran su aislamiento y las de vistas van en serie")
    func guardiaReal() throws {
        let fallos = try violaciones(en: carpetaDePruebas())
        #expect(fallos.isEmpty, "Suites sin el mecanismo o con estado global mal aislado:\n\(fallos.joined(separator: "\n"))")
    }

    @Test("Las suites de la barra de menús, también")
    func guardiaBarra() throws {
        let barra = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../BarraBrida/Tests/BridaBarraTests").standardizedFileURL
        let fallos = try violaciones(en: barra)
        #expect(fallos.isEmpty, "Suites sin el mecanismo o con estado global mal aislado:\n\(fallos.joined(separator: "\n"))")
    }

    @Test("La guardia detecta suites sin mecanismo, vistas sin cerrojo y entorno global, y deja pasar lo correcto")
    func detectaMutaciones() throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("guardia-estado-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        func escribir(_ nombre: String, _ texto: String) throws {
            try texto.write(to: carpeta.appendingPathComponent(nombre), atomically: true, encoding: .utf8)
        }

        // Control limpio: una suite de lógica y una de interfaz, cada una con su mecanismo.
        try escribir("LimpiaTests.swift", "@Suite(\"Lógica pura\", .estadoDePruebaPropio)\nstruct LimpiaTests {}\n")
        try escribir("VistaLimpiaTests.swift", "@Suite(\"Vista\", .estadoCompartidoEnSerie)\nstruct VistaLimpiaTests {}\n")
        try escribir("SondaTests.swift", "@Suite(\"Sonda\", .estadoDePruebaPropio)\n// NSHostingView y setenv( en un comentario no cuentan\nstruct SondaTests {}\n")
        #expect(try violaciones(en: carpeta).isEmpty)

        // Sin mecanismo.
        try escribir("SinRasgoTests.swift", "@Suite(\"Sin rasgo\")\nstruct SinRasgoTests {}\n")
        #expect(try violaciones(en: carpeta).contains { $0.contains("SinRasgoTests.swift") && $0.contains("no declara") })
        try FileManager.default.removeItem(at: carpeta.appendingPathComponent("SinRasgoTests.swift"))

        // Sin @Suite: un tipo con pruebas y una prueba suelta tampoco se libran.
        try escribir("SinSuiteTests.swift", """
            @MainActor
            struct SinSuiteTests {
                @Test("Una") func una() {}
            }

            @Test("Con mecanismo", .estadoDePruebaPropio, arguments: [
                1, 2,
            ])
            func conMecanismo(n: Int) {}

            @Test func suelta() {}
            """)
        let sinSuite = try violaciones(en: carpeta)
        #expect(sinSuite.contains { $0.contains("SinSuiteTests tiene pruebas") })
        #expect(sinSuite.contains { $0.contains("la prueba suelta suelta") })
        #expect(sinSuite.count == 2, "\(sinSuite)")
        try FileManager.default.removeItem(at: carpeta.appendingPathComponent("SinSuiteTests.swift"))

        // Lo que va dentro de un texto de varias líneas no es código; lo que sigue, sí.
        try escribir("ConTextoTests.swift", """
            @Suite("Con texto", .estadoDePruebaPropio)
            struct ConTextoTests {
                let hijo = #\"""
            enum Hijo {
            \"""#
                @Test("Una") func una() {}
            }

            @Test func otraSuelta() {}
            """)
        #expect(try violaciones(en: carpeta) == ["ConTextoTests.swift: la prueba suelta otraSuelta sin .estadoDePruebaPropio ni .estadoCompartidoEnSerie"])
        try FileManager.default.removeItem(at: carpeta.appendingPathComponent("ConTextoTests.swift"))

        // Vista con SwiftUI sin cerrojo.
        try escribir("VistaSueltaTests.swift", "@Suite(\"Vista suelta\", .estadoDePruebaPropio)\nstruct VistaSueltaTests { let v = NSHostingView(rootView: EmptyView()) }\n")
        #expect(try violaciones(en: carpeta).contains { $0.contains("VistaSueltaTests.swift") && $0.contains("NSHostingView") })
        try FileManager.default.removeItem(at: carpeta.appendingPathComponent("VistaSueltaTests.swift"))

        // Entorno global sin cerrojo, salvo la excepción del proceso hijo.
        try escribir("EntornoSueltoTests.swift", "@Suite(\"Entorno suelto\", .estadoDePruebaPropio)\nstruct EntornoSueltoTests { setenv(\"X\", \"1\", 1) }\n")
        #expect(try violaciones(en: carpeta).contains { $0.contains("EntornoSueltoTests.swift") && $0.contains("setenv(") })
        try FileManager.default.removeItem(at: carpeta.appendingPathComponent("EntornoSueltoTests.swift"))

        try escribir("AlmacenBridaTests.swift", "@Suite(\"Proceso hijo\", .estadoDePruebaPropio)\nstruct AlmacenBridaTests { setenv(\"X\", \"1\", 1) }\n")
        #expect(try violaciones(en: carpeta).isEmpty)
    }
}
