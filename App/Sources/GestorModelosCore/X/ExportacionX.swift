//
//  ExportacionX.swift — lo guardado de X en un archivo que se puede llevar a otro sitio
//

import Foundation

public enum ExportacionX: String, CaseIterable, Sendable {
    case markdown, csv, json

    public var extensionDeArchivo: String { self == .markdown ? "md" : rawValue }

    /// `categorias`, los nombres de las suyas para cada publicación.
    public func datos(_ elementos: [ElementoX], categorias: [UUID: [String]]) throws -> Data {
        switch self {
        case .markdown: Data(elementos.map { Self.markdown($0, categorias[$0.id] ?? []) }.joined(separator: "\n\n---\n\n").appending("\n").utf8)
        // La marca del principio hace que Excel y Numbers lean bien las tildes.
        case .csv: Data(("\u{FEFF}" + ([Self.columnas] + elementos.map { Self.fila($0, categorias[$0.id] ?? []) })
                .map { $0.map(Self.celda).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n").utf8)
        case .json:
            try JSONSerialization.data(withJSONObject: elementos.map { Dictionary(uniqueKeysWithValues: zip(Self.columnas, Self.fila($0, categorias[$0.id] ?? []))) },
                                       options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        }
    }

    private static let columnas = ["direccion", "autor", "publicada", "guardada", "categorias", "texto", "resumen", "nota", "etiquetas", "favorita", "enlaces"]

    private static func fila(_ elemento: ElementoX, _ categorias: [String]) -> [String] {
        [elemento.raiz.urlCanonica, elemento.raiz.usuario, elemento.raiz.fecha?.ISO8601Format() ?? "",
         elemento.procedencia.capturadaEn.ISO8601Format(), categorias.joined(separator: "; "),
         elemento.publicaciones.map(\.texto).joined(separator: "\n\n"), elemento.marcador?.resumen ?? "", elemento.marcador?.nota ?? "",
         (elemento.marcador?.etiquetas ?? []).joined(separator: "; "), elemento.marcador?.favorita == true ? "1" : "0",
         enlaces(elemento).joined(separator: "\n")]
    }

    private static func enlaces(_ elemento: ElementoX) -> [String] {
        var vistos = Set<String>()
        return (elemento.publicaciones.flatMap(\.enlaces).map(\.url.absoluteString) + (elemento.marcador?.entidades ?? []).flatMap(\.urlsFuente))
            .filter { vistos.insert($0.lowercased()).inserted }
    }

    /// Una celda que empieza como una fórmula la ejecutaría la hoja de cálculo, y el texto es de desconocidos.
    private static func celda(_ texto: String) -> String {
        let segura = texto.first.map { "=+-@\t\r".contains($0) } == true ? "'" + texto : texto
        return "\"" + segura.replacing("\"", with: "\"\"") + "\""
    }

    private static func markdown(_ elemento: ElementoX, _ categorias: [String]) -> String {
        var partes = ["## [@\(elemento.raiz.usuario)](\(elemento.raiz.urlCanonica))"]
        let fecha = (elemento.raiz.fecha?.ISO8601Format()).map { String($0.prefix(10)) }
        let datos = ([fecha].compactMap(\.self) + categorias + (elemento.marcador?.etiquetas ?? []).map { "#" + escapado($0) }).joined(separator: " · ")
        if !datos.isEmpty { partes.append(datos) }
        if let resumen = elemento.marcador?.resumen { partes.append("**\(escapado(resumen))**") }
        partes += elemento.publicaciones.map(\.texto).filter { !$0.isEmpty }.map(cita)
        for otra in elemento.publicaciones.compactMap(\.cita) { partes.append(cita("@\(otra.usuario): \(otra.texto)\n\(otra.urlCanonica)")) }
        if let nota = elemento.marcador?.nota { partes.append(nota) }
        let enlaces = enlaces(elemento)
        if !enlaces.isEmpty { partes.append(enlaces.map { "- <\($0)>" }.joined(separator: "\n")) }
        return partes.joined(separator: "\n\n")
    }

    private static func cita(_ texto: String) -> String {
        texto.split(separator: "\n", omittingEmptySubsequences: false).map { "> \(escapado(String($0)))" }.joined(separator: "\n")
    }

    private static func escapado(_ texto: String) -> String { texto.replacing(/[\\`*_\[\]<>#]/) { "\\\($0.output)" } }
}
