//
//  LetraLegibleTests.swift — ninguna letra por debajo de 11 pt en la app, la barra ni el widget
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Letra legible", .estadoDePruebaPropio)
struct LetraLegibleTests {
    private static let minimo = 11.0
    private static let raiz = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Dónde se escribe un tamaño de letra: los tokens a medida y las fuentes de sistema o por nombre. De «a ? 10: 12» cuenta el primero.
    private static var tamano: Regex<(Substring, Substring)> { #/(?:(?:mono|inter|lectura)\(|ofSize:|fixedSize:|\.system\(size:|\.custom\("[^"]+", size:)\s*(?:\w+ \? )?(\d+(?:\.\d+)?)\s*(?:[,)]|:)/# }
    private static var rol: Regex<(Substring, Substring?)> { #/Estilo\.(etiqueta|ayuda|procedencia|descripcion|cuerpo|encabezado|tituloVista|valorTarjeta|cifraTarjeta)\b|\.fuente\(\.boton\)/# }
    private static var reduccion: Regex<(Substring, Substring)> { #/minimumScaleFactor\((\d+(?:\.\d+)?)\)/# }

    private static func fuentes(_ carpeta: String) throws -> [(archivo: String, codigo: String)] {
        let archivos = FileManager.default.enumerator(at: raiz.appendingPathComponent(carpeta), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(!archivos.isEmpty, "\(carpeta) no tiene código que revisar")
        return try archivos.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    /// Los tamaños de un código que quedan por debajo del mínimo, también tras encoger.
    static func pequenas(_ codigo: String) -> [String] {
        var fallos = codigo.matches(of: tamano).filter { (Double($0.1) ?? 0) < minimo }.map { String($0.0) }
        for encoge in codigo.matches(of: reduccion) {
            // La letra que encoge es la última escrita antes en la misma cadena de modificadores.
            let antes = codigo[..<encoge.range.lowerBound].suffix(420)
            let medida = antes.matches(of: tamano).last, token = antes.matches(of: rol).last
            let puntos: Double
            if let medida, token.map({ $0.range.lowerBound < medida.range.lowerBound }) ?? true {
                puntos = Double(medida.1) ?? 0
            } else if let token {
                puntos = switch token.1 {
                case "etiqueta", "ayuda", "procedencia": 11
                case "cuerpo": 13
                case "encabezado": 17
                case "valorTarjeta": 15
                case "tituloVista", "cifraTarjeta": 22
                default: 12
                }
            } else { continue }
            if puntos * (Double(encoge.1) ?? 0) < minimo { fallos.append("\(puntos) pt con \(encoge.0)") }
        }
        return fallos
    }

    @Test("Ningún rol baja de 11 pt, con ninguna preferencia de tamaño")
    func roles() {
        for tamano in Estilo.TamanoTexto.allCases {
            for rol in Estilo.RolTexto.allCases {
                #expect(tamano.puntos(base: Estilo.escala(rol).puntos) >= Self.minimo, "\(rol) en \(tamano)")
            }
        }
    }

    @Test("Ninguna vista de la app, la barra, el widget o Compartir pide una letra menor", arguments: ["App/Sources", "App/BarraBrida/Sources"])
    func codigo(carpeta: String) throws {
        for (archivo, codigo) in try Self.fuentes(carpeta) {
            #expect(Self.pequenas(codigo).isEmpty, "\(archivo): \(Self.pequenas(codigo))")
        }
    }

    @Test("El detector ve los tamaños pequeños y los que encogen de más")
    func detector() {
        #expect(Self.pequenas("Text(a).font(Estilo.mono(10))").count == 1)
        #expect(Self.pequenas("Text(a).font(.system(size: 9.5))").count == 1)
        #expect(Self.pequenas("Text(a).font(Estilo.mono(corto ? 10 : 12))").count == 1)
        #expect(Self.pequenas("Text(a).font(Estilo.ayuda).lineLimit(1).minimumScaleFactor(0.9)").count == 1)
        #expect(Self.pequenas("Text(a).font(Estilo.mono(12)).minimumScaleFactor(0.8)").count == 1)
        #expect(Self.pequenas("Text(a).font(Estilo.mono(12)).minimumScaleFactor(0.92)").isEmpty)
        #expect(Self.pequenas("Text(a).font(Estilo.tituloVista).minimumScaleFactor(0.7)").isEmpty)
    }

    @Test("DESIGN.md dice los mismos tamaños que la app")
    func diseno() throws {
        let texto = try String(contentsOf: Self.raiz.appendingPathComponent("docs/DESIGN.md"), encoding: .utf8)
        let roles: [(String, Estilo.RolTexto)] = [
            ("titulo-vista", .tituloVista), ("encabezado", .encabezado), ("valor", .valor), ("cuerpo", .cuerpo),
            ("descripcion", .descripcion), ("etiqueta", .etiqueta), ("ayuda", .ayuda),
            ("procedencia", .procedencia), ("navegacion", .navegacion), ("boton", .boton),
        ]
        for (nombre, rol) in roles {
            let fila = try #require(texto.split(separator: "\n").first { $0.hasPrefix("  \(nombre): { fontFamily") }, "\(nombre)")
            #expect(fila.contains("fontSize: \(Int(Estilo.escala(rol).puntos))pt"), "\(nombre): \(fila)")
        }
    }
}
