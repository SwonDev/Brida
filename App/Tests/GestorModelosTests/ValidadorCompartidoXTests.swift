//
//  ValidadorCompartidoXTests.swift — qué acepta Brida desde el menú Compartir
//
//  Solo se aceptan enlaces a publicaciones de X, y siempre acotados.
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("X · validación de lo compartido desde la hoja", .estadoDePruebaPropio)
struct ValidadorCompartidoXTests {
    @Test("Un payload sin URL se rechaza")
    func payloadSinURLSeRechaza() {
        #expect(Self.falloDe(url: nil, texto: "solo texto") == .urlAusente)
        #expect(Self.falloDe(url: "", texto: "solo texto") == .urlAusente)
        #expect(Self.falloDe(url: "   ", texto: nil) == .urlAusente)
        #expect(Self.falloDe(url: nil, texto: nil) == .urlAusente)
    }

    @Test("Un formato ajeno a X se rechaza", arguments: [
        "https://x.com/home",
        "file:///private.txt",
        "javascript:alert(1)",
        "ftp://x.com/ana/status/42",
        "https://evil.example/ana/status/42",
        "https://x.com/ana",
        "https://x.com/ana/status/abc",
        "https://x.com/ana/status/42?" + String(repeating: "a", count: 2100),
    ])
    func formatoAjenoSeRechaza(url: String) {
        #expect(Self.falloDe(url: url, texto: nil) == .urlNoReconocida)
    }

    @Test("Un permalink con medios o parámetros apunta a la misma publicación", arguments: [
        "https://x.com/Ana/status/42/photo/1", "http://twitter.com/Ana/status/42?s=20", " https://x.com/Ana/Status/42 ",
    ])
    func permalinkSeLimpia(url: String) throws {
        let envio = try ValidadorCompartidoX.validar(url: url, texto: nil).get()
        #expect(envio.url == "https://x.com/Ana/status/42")
        let captura = try #require(CapturaX(compartida: envio))
        #expect(captura.raiz.urlCanonica == "https://x.com/ana/status/42")
        #expect(captura.raiz.usuario == "Ana")
    }

    @Test("Sin URL se usa el enlace a X que haya en el texto, aunque no sea el primero")
    func enlaceDentroDelTexto() throws {
        let envio = try ValidadorCompartidoX.validar(
            url: nil, texto: "Mira https://example.com/a y https://x.com/ana/status/42").get()
        #expect(envio.url == "https://x.com/ana/status/42")
        #expect(Self.falloDe(url: nil, texto: "Mira https://example.com/a") == .urlNoReconocida)
    }

    @Test("El texto se acota por escalares, también si forman un solo carácter")
    func textoAcotado() throws {
        let combinado = "a" + String(repeating: "\u{301}", count: 50_000)
        let envio = try ValidadorCompartidoX.validar(url: "https://x.com/ana/status/42", texto: combinado).get()
        #expect(envio.texto.unicodeScalars.count == ValidadorCompartidoX.maximoTexto)
    }

    private static func falloDe(url: String?, texto: String?) -> ValidadorCompartidoX.Fallo? {
        if case let .failure(fallo) = ValidadorCompartidoX.validar(url: url, texto: texto) {
            return fallo
        }
        return nil
    }
}
