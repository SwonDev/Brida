//
//  ReproductorOndaPulidoTests — controles del reproductor fuera de la onda
//
//  «▷» y «Reiniciar» se montaban sobre las barras de la onda y bajaban el contraste del
//  rótulo (a 1440 en oscuro). Ahora van en su propia franja sobre el relleno opaco de la
//  tarjeta, que `ContrasteTokensTests` ya exige ≥ 4,5:1 para texto en los seis temas.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Controles del reproductor fuera de la onda", .estadoDePruebaPropio)
struct ReproductorOndaPulidoTests {
    private static func fuente(_ ruta: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: raiz.appendingPathComponent("Sources/GestorModelos/" + ruta),
                          encoding: .utf8)
    }

    @Test("Los controles no se montan sobre las barras de la onda")
    func controlesFueraDeLaOnda() throws {
        let fuente = try Self.fuente("Visual/FormaOndaAudio.swift")
        // La superposición era el defecto: no puede volver un ZStack que abrace
        // onda y botones a la vez.
        #expect(!fuente.contains("ZStack(alignment: .bottomLeading)"))
        let onda = try #require(fuente.range(of: "GraphOnda(valores:"))
        let controles = try #require(fuente.range(of: "Button(TextosZona02d.t(\"estudio.video.reiniciar\"))"))
        #expect(TextosZona02d.t("estudio.video.reiniciar", locale: Locale(identifier: "es")) == "Reiniciar")
        let fondo = try #require(fuente.range(of: ".background(Estilo.relleno, in: Estilo.forma(.panel))"))
        // La onda va primero, los controles después y ambos dentro de la tarjeta
        // opaca: el rótulo se pinta sobre relleno, no sobre las barras.
        #expect(onda.lowerBound < controles.lowerBound)
        #expect(controles.upperBound < fondo.lowerBound)
    }

    @Test("El comportamiento del reproductor no cambia")
    func comportamientoIntacto() throws {
        let fuente = try Self.fuente("Visual/FormaOndaAudio.swift")
        for llamada in ["motor.alternar()", "motor.reiniciar()", ".task(id: url)",
                        ".onDisappear { motor.soltar() }"] {
            #expect(fuente.contains(llamada))
        }
    }
}