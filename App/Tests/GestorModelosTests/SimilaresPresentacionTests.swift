//
//  SimilaresPresentacionTests — metadatos y motivo visible del panel
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Presentación del panel Similares", .estadoDePruebaPropio)
struct SimilaresPresentacionTests {
    private static let raizApp = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let raiz = raizApp.appendingPathComponent("Sources/GestorModelos")

    private func fuente(_ relativa: String) throws -> String {
        try String(contentsOf: Self.raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    @Test("Modo, procedencia, modelo y dimensiones se presentan juntos, sin rutas")
    func metadatos() throws {
        let m = MetadatosSimilares(modo: "Texto a imagen", procedencia: "Descripción",
                                   modelo: "embeddinggemma-2", dimensiones: 256)
        let linea = try #require(m.linea)
        #expect(linea.contains("Modo: Texto a imagen"))
        #expect(linea.contains("Procedencia: Descripción"))
        #expect(linea.contains("Modelo: embeddinggemma-2"))
        #expect(linea.contains("Dimensiones: 256 px"))
        #expect(!linea.contains("/Users/"))
        #expect(!linea.contains("sha256"))
    }

    @Test("Los campos vacíos no dejan etiquetas colgando")
    func parciales() throws {
        #expect(MetadatosSimilares(modo: nil, procedencia: nil, modelo: nil, dimensiones: nil).linea == nil)
        let solo = MetadatosSimilares(modo: "Imagen a imagen", procedencia: "Miniatura del catálogo",
                                      modelo: "", dimensiones: 0)
        let linea = try #require(solo.linea)
        #expect(!linea.contains("Modelo"))
        #expect(!linea.contains("Dimensiones"))
        #expect(linea.contains("Modo") && linea.contains("Procedencia"))
    }

    @Test("El motivo del botón deshabilitado se ve, salvo en estados ya explicados")
    func motivoVisible() {
        #expect(MotivoBotonSimilares.visible(estadoExplicado: false, textoValido: false, ocupado: false)
                == "Escribe una descripción")
        #expect(MotivoBotonSimilares.visible(estadoExplicado: false, textoValido: true, ocupado: true)
                == "Búsqueda en curso")
        #expect(MotivoBotonSimilares.visible(estadoExplicado: true, textoValido: false, ocupado: false) == nil)
        #expect(MotivoBotonSimilares.visible(estadoExplicado: false, textoValido: true, ocupado: false) == nil)
    }

    @Test("El panel usa la línea de metadatos y el motivo visible, no solo el tooltip")
    func enganches() throws {
        let texto = try fuente("RejillaSimilares.swift")
        #expect(texto.contains("MetadatosSimilares("))
        #expect(texto.contains("MotivoBotonSimilares.visible("))
        #expect(texto.contains("modo: store.modoConsulta?.etiqueta"))
        #expect(texto.contains("procedencia: store.procedenciaConsulta?.etiqueta"))
        #expect(texto.contains("modelo: store.modelo"))
        #expect(texto.contains("dimensiones: store.dimensiones"))
        #expect(texto.contains(".tooltipBrida(motivoDeshabilitado)"))
    }
}
