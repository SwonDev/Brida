//
//  VozEstudioTests — vacío de resultados y paneles en Voz
//
//  El vacío explica qué aparecerá y dónde, con una frase completa. Y el tiempo
//  real no queda dentro de un PanelBrida exterior: DESIGN.md prohíbe anidar paneles.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Estudio Voz: vacío y paneles", .estadoDePruebaPropio)
struct VozEstudioTests {
    private static func fuente(_ ruta: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: raiz.appendingPathComponent("Sources/GestorModelos/" + ruta),
                          encoding: .utf8)
    }

    @Test("El vacío de resultados es una frase completa que dice qué hacer")
    func vacioCompleto() throws {
        let resultado = try Self.fuente("Voz/VistaEstudioVoz+Resultado.swift")
        #expect(resultado.contains("\"estudio.voz-vacio\" : \"estudio.voz-vacio-audio\""))
        #expect(TextosZona02c.t("estudio.voz-vacio", locale: Locale(identifier: "es"))
                == "Escribe lo que debe decir y pulsa Generar")
        #expect(!resultado.contains("causa: \"Aquí y en la galería.\""))
    }

    @Test("La vista de tiempo real no queda dentro de un PanelBrida exterior")
    func sinPanelAnidado() throws {
        let formulario = try Self.fuente("Voz/VistaEstudioVoz.swift")
        let rama = try #require(formulario.range(of: "if almacen.esTiempoReal {"))
        let vista = try #require(formulario.range(of: "VistaVozTiempoReal(almacen: almacen"))
        let panel = try #require(formulario.range(of: "PanelBrida {"))
        #expect(rama.lowerBound < vista.lowerBound)
        #expect(vista.lowerBound < panel.lowerBound)
        #expect(formulario.components(separatedBy: "PanelBrida {").count == 2)
    }
}
