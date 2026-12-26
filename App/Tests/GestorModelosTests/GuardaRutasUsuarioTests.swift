//
//  GuardaRutasUsuarioTests.swift
//
//  El repo será público: ninguna prueba ni fuente de App puede fijar una ruta de
//  usuario bajo /Users/ fija. Las rutas de las pruebas se derivan del HOME aislado o del
//  sandbox de cada prueba. Esta guardia decide por contenido, no por extensión: escanea
//  todos los archivos de texto de App/Tests y App/Sources (código Swift, fixtures .json,
//  .jsonl, .html, .plist, .txt, …) y falla si aparece un literal /Users/<token> que no sea
//  un marcador sintético ni una expresión regular de redacción. Los binarios (UTF-8
//  inválido: .png, .wav, .ply, fuentes) se saltean al no poder decodificarse. Reintroducir
//  una ruta real en cualquier archivo de texto la tumba.
//

import Foundation
import Testing

@Suite("LIMPIO-RUTAS-PRUEBAS · sin rutas fijas de usuario", .estadoDePruebaPropio)
nonisolated struct GuardaRutasUsuarioTests {

    /// `App/`, tres niveles por encima de este archivo (GestorModelosTests → Tests → App).
    private static var raizApp: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// Marcadores sintéticos admitidos tras `/Users/`: son datos de prueba o
    /// marcadores de redacción, nunca cuentas reales. Cualquier token que no esté
    /// aquí es una ruta fija de usuario y tumba la guardia. No se añade aquí ningún
    /// nombre de una cuenta real.
    private static let marcadoresSinteticos: Set<String> = [
        "prueba", "usuario", "usuario-prueba", "cuenta", "x", "u", "alguien",
        "ana", "persona", "otra", "me", "modelos", "privado", "Brida",
        "SECRETO", "SECRETO-CARPETA", ".minimax",
    ]

    /// Tokens `/Users/<token>` del texto. Un token vacío (cuando tras `/Users/`
    /// viene `[` de una clase de caracteres o `<` de un marcador) no se devuelve:
    /// así las expresiones regulares de redacción y los `<usuario>` no se señalan.
    private static func tokensRutaUsuario(en texto: String) -> [String] {
        var resultado: [String] = []
        var busqueda = texto.startIndex
        while let alcance = texto.range(of: "/Users/", range: busqueda..<texto.endIndex) {
            var cursor = alcance.upperBound
            var token = ""
            while cursor < texto.endIndex {
                let caracter = texto[cursor]
                guard caracter.isLetter || caracter.isNumber
                    || caracter == "_" || caracter == "." || caracter == "-" else { break }
                token.append(caracter)
                cursor = texto.index(after: cursor)
            }
            if !token.isEmpty { resultado.append(token) }
            busqueda = cursor
        }
        return resultado
    }

    /// Todos los archivos regulares de una carpeta, recursivo, sin filtrar por extensión:
    /// lo que se revisa se decide por contenido. Las pruebas y sus datos viven en
    /// `App/Tests`; `App/Sources` aporta código y recursos.
    private func archivosRevisados(_ carpeta: URL) throws -> [URL] {
        guard let enumerador = FileManager.default.enumerator(at: carpeta, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var resultado: [URL] = []
        while let url = enumerador.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                resultado.append(url)
            }
        }
        return resultado
    }

    @Test("App/Tests y App/Sources no fijan rutas de usuario bajo /Users/")
    func sinRutasFijasDeUsuario() throws {
        var violaciones: [String] = []
        for subcarpeta in ["Tests", "Sources"] {
            let carpeta = Self.raizApp.appendingPathComponent(subcarpeta, isDirectory: true)
            for archivo in try archivosRevisados(carpeta) {
                // Decidir por contenido: un binario (UTF-8 inválido) lanza al decodificar y
                // se salta; el resto se escanea como texto.
                guard let texto = try? String(contentsOf: archivo, encoding: .utf8) else { continue }
                for token in Self.tokensRutaUsuario(en: texto) {
                    if !Self.marcadoresSinteticos.contains(token) {
                        violaciones.append("\(archivo.path): /Users/\(token)")
                    }
                }
            }
        }
        let detalle = violaciones.joined(separator: "\n")
        #expect(violaciones.isEmpty, "Rutas fijas de usuario detectadas:\n\(detalle)")
    }
}