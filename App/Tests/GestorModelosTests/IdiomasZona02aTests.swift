//
//  IdiomasZona02aTests.swift — valida el catálogo propio de la zona 02a
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Catálogo de idiomas de la zona 02a", .estadoDePruebaPropio)
struct IdiomasZona02aTests {
    private static let idiomas = ["es", "en", "zh-Hans"]

    private var raizApp: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func catalogo() throws -> [String: [String: Any]] {
        let url = raizApp.appending(path: "Sources/GestorModelos/Resources/IdiomasZona02a.xcstrings")
        let datos = try Data(contentsOf: url)
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(raiz["sourceLanguage"] as? String == "es")
        return try #require(raiz["strings"] as? [String: [String: Any]])
    }

    private static func marcadores(_ texto: String) -> [String] {
        let patron = /%(?:\d+\$)?(?:@|lld|ld|d|s|f)/
        return texto.matches(of: patron).map { String($0.output) }.sorted()
    }

    @Test("Todas las claves tienen es, en y zh-Hans traducidos y con los mismos marcadores")
    func catalogoCompleto() throws {
        let cadenas = try catalogo()
        #expect(!cadenas.isEmpty)
        for clave in cadenas.keys.sorted() {
            let muestra = try #require(cadenas[clave], "falta la entrada de \(clave)")
            let localizaciones = try #require(muestra["localizations"] as? [String: [String: Any]],
                                               "la clave \(clave) no tiene localizaciones")
            var expectativa: [String]?
            for idioma in Self.idiomas {
                let unidad = try #require(localizaciones[idioma]?["stringUnit"] as? [String: Any],
                                          "\(clave) sin \(idioma)")
                #expect(unidad["state"] as? String == "translated", "\(clave) en \(idioma) sin estado translated")
                let valor = try #require(unidad["value"] as? String, "\(clave) en \(idioma) sin valor")
                #expect(!valor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        "\(clave) en \(idioma) está vacío")
                let marcadores = Self.marcadores(valor)
                if let expectativa {
                    #expect(marcadores == expectativa,
                            "los marcadores de \(clave) no coinciden en \(idioma): \(marcadores) frente a \(expectativa)")
                } else {
                    expectativa = marcadores
                }
            }
        }
    }

    @Test("Toda clave usada por TextosZona02a vive en el catálogo de la zona")
    func clavesUsadasEnElCatalogo() throws {
        let cadenas = try catalogo()
        let fuentes = raizApp.appending(path: "Sources/GestorModelos")
        var claves = Set<String>()
        var pendientes: [URL] = [fuentes]
        while let url = pendientes.popLast() {
            var esDirectorio: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &esDirectorio) else { continue }
            if esDirectorio.boolValue {
                pendientes.append(contentsOf: try FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: nil))
            } else if url.pathExtension == "swift" {
                let texto = try String(contentsOf: url, encoding: .utf8)
                for coincidencia in texto.matches(of: /TextosZona02a\.t\("([A-Za-z0-9._-]+)"/) {
                    claves.insert(String(coincidencia.1))
                }
            }
        }
        #expect(TextosZona02a.tabla == "IdiomasZona02a")
        #expect(claves.count >= 50, "solo se encontraron \(claves.count) claves usadas")
        for clave in claves.sorted() {
            #expect(cadenas[clave] != nil, "la clave usada \(clave) falta en IdiomasZona02a.xcstrings")
        }
    }

    @Test("Los textos de la zona cambian con el idioma activo")
    func textosPorIdioma() {
        let es = TextosZona02a.t("comun.cerrar", locale: Locale(identifier: "es"))
        let en = TextosZona02a.t("comun.cerrar", locale: Locale(identifier: "en"))
        let zh = TextosZona02a.t("comun.cerrar", locale: Locale(identifier: "zh-Hans"))
        #expect(es == "Cerrar")
        #expect(en == "Close")
        #expect(zh == "关闭")
        let interpolado = TextosZona02a.t("filtros.idioma", "Inglés", locale: Locale(identifier: "en"))
        #expect(interpolado == "Language Inglés")
    }
}
