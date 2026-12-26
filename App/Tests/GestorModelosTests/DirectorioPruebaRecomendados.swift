//
//  DirectorioPruebaRecomendados.swift — directorios temporales de las pruebas
//
//  Cada prueba que necesita disco usa una carpeta propia bajo el temporal del
//  proceso (la suite exporta TMPDIR dentro de la biblioteca). Nunca preferencias
//  del sistema ni el almacén real de la persona.
//

import Foundation

enum DirectorioPruebaRecomendados {
    static func nuevo(_ etiqueta: String = "r6-03") -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(etiqueta)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func quitar(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
