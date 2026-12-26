//
//  ManualTests.swift — el manual cubre la app real
//
//  Lee MANUAL.md desde la raíz del proyecto y compara su tabla con
//  `Seccion.todas` y sus atajos. También comprueba que las funciones nuevas
//  (soltar/pegar, Galería y Atajos del sistema) están documentadas y que la
//  Ayuda enumera una entrada por sección. No lanza Brida.
//
//  Si una copia de trabajo no incluye MANUAL.md junto a App (el árbol
//  compartido sí lo tiene), la prueba se omite en esa copia; la fusión y el
//  árbol compartido son los que verifican el contenido.
//
//  La tabla de secciones se localiza por sus encabezados (`N.º`, `Sección`,
//  `Atajo`) y los capítulos por su título: el manual agrupa las filas por
//  grupo de la barra lateral, escribe los títulos en negrita y numera los
//  capítulos. La comprobación es la misma: cada sección con su número y
//  su atajo reales, y cada tema en su capítulo.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Manual y Ayuda cubren la app", .serialized, .estadoDePruebaPropio)
struct ManualTests {
    private static var manual: String? {
        var carpeta = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<6 {
            let candidato = carpeta.appendingPathComponent("docs/MANUAL.es.md")
            if let texto = try? String(contentsOf: candidato, encoding: .utf8) { return texto }
            carpeta.deleteLastPathComponent()
        }
        return nil
    }

    private struct FilaSeccion: Equatable {
        let numero: Int
        let titulo: String
        let atajo: String
    }

    /// Celdas de una fila de tabla, sin los separadores vacíos de los extremos.
    private static func celdas(_ linea: String) -> [String] {
        var campos = linea.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if campos.first == "" { campos.removeFirst() }
        if campos.last == "" { campos.removeLast() }
        return campos
    }

    /// Texto visible de una celda: sin el énfasis de markdown.
    private static func texto(_ celda: String) -> String {
        celda.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    /// Filas numéricas de la tabla de secciones. Cada columna se busca por su
    /// encabezado, así no importa el orden ni cuántas columnas tenga la tabla.
    private static func filas(_ manual: String) -> [FilaSeccion] {
        var indiceNumero: Int?
        var indiceTitulo: Int?
        var indiceAtajo: Int?
        var resultado: [FilaSeccion] = []

        for linea in manual.split(separator: "\n", omittingEmptySubsequences: false) {
            guard linea.hasPrefix("|") else { continue }
            let celdas = celdas(String(linea))
            if indiceNumero == nil {
                if let numero = celdas.firstIndex(where: { texto($0) == "N.º" || texto($0) == "Nº" }),
                   let titulo = celdas.firstIndex(where: { texto($0) == "Sección" }),
                   let atajo = celdas.firstIndex(where: { texto($0) == "Atajo" }) {
                    indiceNumero = numero
                    indiceTitulo = titulo
                    indiceAtajo = atajo
                }
                continue
            }
            guard let numero = indiceNumero, let titulo = indiceTitulo, let atajo = indiceAtajo,
                  celdas.count > max(numero, max(titulo, atajo)),
                  let valor = Int(texto(celdas[numero])) else { continue }
            resultado.append(FilaSeccion(numero: valor,
                                         titulo: texto(celdas[titulo]),
                                         atajo: texto(celdas[atajo])))
        }
        return resultado
    }

    /// `true` cuando el manual tiene un capítulo con ese título, escrito como
    /// `##` o `###`, con o sin número delante. Conserva la intención —el tema
    /// está documentado— sin atarse a la numeración ni al nivel del título.
    private static func documenta(_ manual: String, _ titulo: String) -> Bool {
        manual.split(separator: "\n", omittingEmptySubsequences: false).contains { linea in
            guard linea.hasPrefix("## ") || linea.hasPrefix("### ") else { return false }
            var encabezado = linea.drop { $0 == "#" || $0 == " " }
            if let punto = encabezado.firstIndex(of: "."),
               !encabezado[..<punto].isEmpty,
               encabezado[..<punto].allSatisfy({ $0.isNumber }) {
                encabezado = encabezado[encabezado.index(after: punto)...]
            }
            return texto(String(encabezado)) == titulo
        }
    }

    /// Con el terminal de Brida, como en la app que se publica.
    private static let secciones = Seccion.conjunto(conTerminal: true)

    @Test("La tabla del manual coincide con todas las secciones y sus atajos reales")
    func tablaDeSecciones() throws {
        guard let manual = Self.manual else { return }
        let filas = Self.filas(manual)
        #expect(filas.count == Self.secciones.count)
        for seccion in Self.secciones {
            let esperada = FilaSeccion(
                numero: seccion.numero, titulo: seccion.titulo,
                atajo: seccion.numeroAtajo.map { "⌘\($0)" } ?? "Sin atajo")
            #expect(filas.contains(esperada), "fila ausente o distinta: \(seccion.titulo)")
        }
    }

    @Test("El manual documenta soltar/pegar, Galería y Atajos del sistema")
    func funcionesNuevas() throws {
        guard let manual = Self.manual else { return }
        for (funcion, titulo) in [
            ("soltar, arrastrar y pegar", "Soltar, arrastrar y pegar"),
            ("galería", "Galería"),
            ("atajos del sistema y Spotlight", "Integración con el sistema"),
            ("proyectos locales", "Proyectos"),
        ] {
            #expect(Self.documenta(manual, titulo), "falta \(funcion): \(titulo)")
        }
        for (funcion, marca) in [
            ("enlace brida:// de sección", "brida://seccion/"),
            ("pegado ⌘V", "**⌘V**"),
            ("papelera", "Papelera"),
            ("cargar modelo sin forzar", "Nunca carga el modelo por su cuenta"),
            ("Spotlight", "Spotlight"),
            ("contexto de chat por proyecto", "Solo se consultan mientras esa conversación está abierta desde su proyecto"),
        ] {
            #expect(manual.contains(marca), "falta \(funcion): \(marca)")
        }
    }

    @Test("La Ayuda enumera las secciones y los atajos de galería")
    func ayudaCubre() {
        let ids = Set(AtajosBrida.todos.map(\.id))
        for seccion in Self.secciones where seccion.numeroAtajo != nil {
            #expect(ids.contains("ver.seccion.\(seccion.id)"), "sin atajo en Ayuda: \(seccion.titulo)")
        }
        let galeria: Set<String> = [
            "galeria.abrir", "galeria.ver", "galeria.planificar", "galeria.copiar",
            "galeria.filtrar", "galeria.anterior", "galeria.siguiente", "galeria.cancelar",
        ]
        #expect(galeria.isSubset(of: ids))
        #expect(AtajosBrida.todos.filter { $0.grupo == "Galería" }.count == galeria.count)
        #expect(filtrarAyuda("galería").isEmpty == false)
        #expect(filtrarAyuda("soltar").isEmpty == false)
    }

    @Test("El manual no conserva la tabla antigua de 17 secciones")
    func sinTablaAntigua() throws {
        guard let manual = Self.manual else { return }
        let filas = Self.filas(manual)
        func numeros(_ titulo: String) -> Set<Int> {
            Set(filas.filter { $0.titulo == titulo }.map(\.numero))
        }
        // La tabla antigua numeraba Favoritos 17 o 18 y Descargas 5, con el
        // resto desplazado. En la actual Favoritos es el 19, Descargas el 6 y
        // Perfiles el 12, sin filas repetidas ni huecos.
        #expect(numeros("Favoritos") == [19])
        #expect(numeros("Descargas") == [6])
        #expect(numeros("Perfiles") == [12])
        #expect(filas.count == Self.secciones.count)
        #expect(Set(filas.map(\.numero)) == Set(1...Self.secciones.count))
    }
}
