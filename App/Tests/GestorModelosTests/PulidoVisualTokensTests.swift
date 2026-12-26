//
//  PulidoVisualTokensTests
//
//  Número de fila único, fechas sin ISO en pantalla, recomendados sin dato
//  huérfano, héroe de Inicio legible e insignia «INSTALADO» opaca.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Pulido visual", .estadoDePruebaPropio)
@MainActor
struct PulidoVisualTokensTests {
    private func fuente(_ nombre: String, subcarpeta: String = "") throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(subcarpeta)
            .appendingPathComponent(nombre), encoding: .utf8)
    }

    // MARK: 4. Fechas

    @Test("Ningún texto visible de las presentaciones muestra una fecha ISO cruda")
    func sinFechasISOEnPresentaciones() throws {
        let ISO = "2026-11-24T17:18:39+00:00"
        let fecha = try #require(FormatoNumeros.parsearFecha(ISO))
        let textos = [
            PresentacionFechas.comprobado(ISO, locale: Locale(identifier: "es")),
            PresentacionFechas.comprobado("2026-11-27 13:28:39", locale: Locale(identifier: "es")),
            PresentacionFechas.comprobado(nil),
            FormatoNumeros.fecha(texto: ISO),
            FormatoNumeros.fecha(fecha),
            PresentacionCatalogo.fecha(ISO),
        ]
        for texto in textos {
            #expect(!PresentacionFechas.contieneISO(texto), "Fecha ISO visible: «\(texto)»")
        }
        let comprobado = PresentacionFechas.comprobado(ISO)
        #expect(comprobado.hasPrefix("Comprobado: "))
        let valor = String(comprobado.dropFirst("Comprobado: ".count))
        #expect(valor.range(of: #"^\d{2}/\d{2}/\d{2} \d{2}:\d{2}$"#, options: .regularExpression) != nil)
        #expect(PresentacionFechas.comprobado(nil) == "Comprobado: sin fecha")
        #expect(PresentacionFechas.contieneISO(ISO))

        // El inspector no puede volver a interpolar el dato sin formatear.
        let inspector = try fuente("FichaModelo.swift")
        #expect(inspector.contains("PresentacionFechas.comprobado(comprobado)"))
        #expect(!inspector.contains(#"Text("Comprobado: \(comprobado)")"#))
    }

    // MARK: 5. Recomendados

    @Test("Sin velocidad medida no se escribe un «Sin dato» huérfano")
    func recomendadosSinDatoHuertano() throws {
        var objeto = try Fixture.objeto("recomendaciones_exito")
        guard var candidatos = objeto["candidatos"] as? [[String: Any]], !candidatos.isEmpty else {
            Issue.record("Fixture sin candidatos")
            return
        }
        candidatos[0]["tok_s"] = -1
        objeto["candidatos"] = candidatos
        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: Fixture.datos(objeto))

        let sinMedir = VistaRecomendados.detalle(cache.candidatos[0], tokS: cache.candidatos[0].tokS, verMotor: true, verRendimiento: false)
        #expect(!sinMedir.contains("Sin dato"))
        #expect(sinMedir.contains(cache.candidatos[0].formato.uppercased()))

        let original = try Fixture.decodificar(CacheRecomendaciones.self, "recomendaciones_exito")
        let conDato = VistaRecomendados.detalle(original.candidatos[0], tokS: original.candidatos[0].tokS, verMotor: true, verRendimiento: false)
        #expect(conDato.contains(try #require(RazonYOrdenRecomendados.velocidad(original.candidatos[0].tokS))))

        let senales = try fuente("VistaRecomendados+Senales.swift")
        #expect(VistaRecomendados.textoSinSenales == "La caché guardada no incluye señales")
        #expect(senales.contains("Text(Self.textoSinSenales)"))
        #expect(!senales.contains("Text(\"Sin dato\")"))
        #expect(!senales.contains("\"Sin dato\""))
        #expect(!senales.contains("comun.sin-dato"))
    }

    // MARK: 6. Héroe de Inicio

    @Test("Por qué se enseña ese modelo va en la ayuda, no en la pantalla")
    func criterioEnLaAyuda() throws {
        #expect(DatosPanel.ayudaCriterio(.benchmarkMasReciente).contains("benchmark"))

        let inicio = try fuente("InicioGaleria.swift", subcarpeta: "Visual")
        #expect(inicio.contains(".tooltipBrida(DatosPanel.ayudaCriterio"))
        #expect(!inicio.contains("ningún modelo cargado · destacado"))
    }

    // MARK: 7. Civitai

    @Test("INSTALADO usa la insignia opaca sobre la miniatura")
    func insigniaInstaladoOpaca() throws {
        for (nombre, esperado) in [
            ("TarjetaCivitai.swift", "InsigniaEstadoImagen(TextosZona02c.t(\"civitai.insignia.instalado\")"),
            ("FichaCivitai+Versiones.swift", "InsigniaEstadoImagen(TextosZona02a.t(\"zona02a.fichacivitaiversionesswift.062\")"),
        ] {
            let codigo = try fuente(nombre)
            #expect(!codigo.contains("InsigniaBrida(\"INSTALADO\""), "\(nombre) sigue usando la insignia translúcida")
            #expect(codigo.contains(esperado), "\(nombre) no usa la insignia opaca")
        }
        let tarjeta = try fuente("TarjetaCivitai.swift")
        #expect(tarjeta.contains(".background(Estilo.superficieOpaca, in: Estilo.forma(.insignia))"))
        #expect(tarjeta.contains("Estilo.forma(.insignia).strokeBorder(Estilo.lineaFuerte, lineWidth: 1)"))
        #expect(tarjeta.contains("Circle().fill(color)"))
    }
}
