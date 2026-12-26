//
//  XURLCanonicaTests.swift — clave canónica de publicaciones y enlaces salientes de X
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("X · URL canónica de publicaciones", .estadoDePruebaPropio)
struct XURLCanonicaTests {
    @Test("Un permalink de tweet da usuario e identificador")
    func permalinkDaUsuarioEIdentificador() throws {
        let tweet = try #require(URLCanonicaX.tweet(de: "https://x.com/Persona_Dev/status/1234567890123456789"))
        #expect(tweet.usuario == "Persona_Dev")
        #expect(tweet.identificador == "1234567890123456789")
    }

    @Test("Hosts antiguos, parámetros y medios apuntan a la misma clave", arguments: [
        "https://twitter.com/usuario/status/42?s=20&t=abc",
        "https://mobile.twitter.com/usuario/status/42/photo/1",
        "http://www.x.com/usuario/status/42/",
    ])
    func variantesMismaClave(url: String) throws {
        let tweet = try #require(URLCanonicaX.tweet(de: url))
        #expect(URLCanonicaX.clave(tweet) == "https://x.com/usuario/status/42")
    }

    @Test("La clave no distingue mayúsculas del usuario, para no duplicar la misma publicación")
    func claveSinMayusculasDelUsuario() throws {
        let mayusculas = try #require(URLCanonicaX.tweet(de: "https://x.com/Usuario/status/7"))
        let minusculas = try #require(URLCanonicaX.tweet(de: "https://x.com/usuario/status/7"))
        #expect(URLCanonicaX.clave(mayusculas) == URLCanonicaX.clave(minusculas))
    }

    @Test("La ruta del enlace no depende de mayúsculas: /Status también es publicación")
    func rutaSinDependerDeMayusculas() throws {
        let tweet = try #require(URLCanonicaX.tweet(de: "https://x.com/ana/Status/42"))
        #expect(tweet.identificador == "42")
        #expect(URLCanonicaX.clave(tweet) == "https://x.com/ana/status/42")
    }

    @Test("Los enlaces que X reparte sin autor son de una publicación, y sus dos formas son la misma", arguments: [
        "https://x.com/i/status/42", "https://x.com/i/web/status/42?s=20", "https://twitter.com/I/Web/Status/42/photo/1",
    ])
    func enlaceSinAutor(url: String) throws {
        let tweet = try #require(URLCanonicaX.tweet(de: url))
        #expect(URLCanonicaX.clave(tweet) == "https://x.com/i/status/42")
        #expect(URLCanonicaX.esSinUsuario(tweet.usuario))
    }

    @Test("Lo que no es una publicación no se toma por tweet", arguments: [
        "https://x.com/usuario",
        "https://x.com/i/bookmarks",
        "https://x.com/i/web/42",
        "https://x.com/ana/web/status/42",
        "https://x.com/usuario/status/abc",
        "https://example.com/usuario/status/42",
        "javascript:alert(1)",
        "https://x.com/usu%20ario/status/1",
    ])
    func noEsPublicacion(url: String) {
        #expect(URLCanonicaX.tweet(de: url) == nil)
    }

    @Test("Un enlace saliente conserva su contenido y pierde el seguimiento")
    func enlaceSalienteQuitaSeguimiento() throws {
        let url = try #require(URLCanonicaX.enlaceSaliente("https://github.com/owner/repo?utm_source=x&id=2&fbclid=abc"))
        #expect(url.absoluteString == "https://github.com/owner/repo?id=2")
    }

    @Test("Enlaces dentro de X, otros esquemas y textos vacíos no son salientes", arguments: [
        "https://x.com/otro/status/1",
        "https://pbs.twimg.com/media/abc.jpg",
        "mailto:alguien@ejemplo.org",
        "",
        "https://",
    ])
    func noEsEnlaceSaliente(texto: String) {
        #expect(URLCanonicaX.enlaceSaliente(texto) == nil)
    }
}
