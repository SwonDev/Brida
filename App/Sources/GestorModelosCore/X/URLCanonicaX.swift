//
//  URLCanonicaX.swift — identidad de las publicaciones de X y de sus enlaces salientes
//
//  Normaliza solo lo que no cambia a qué publicación apunta. La clave canónica
//  (`https://x.com/<usuario>/status/<id>`) nombra cada guardado. X también reparte enlaces sin autor
//  (`/i/status/<id>` y `/i/web/status/<id>`): por eso dos guardados son el mismo si coincide su
//  identificador, que es único en todo X.
//  Lo que se guarda conserva la URL que llegó; esto solo sirve para comparar.
//

import Foundation

public enum URLCanonicaX {
    /// Identidad de un tweet: usuario tal como aparece en la URL e identificador numérico.
    public struct Tweet: Equatable, Hashable, Sendable {
        public let usuario: String
        public let identificador: String
    }

    /// Lo que X pone en el lugar del usuario cuando el enlace no dice de quién es.
    private static let sinUsuario = "i"

    private static let hostsDeTweet = ["x.com", "twitter.com", "mobile.twitter.com"]
    /// Hosts que son X o su infraestructura de medios: no son enlaces salientes.
    private static let hostsDeX = ["x.com", "twitter.com", "twimg.com"]
    private static let parametrosDeSeguimiento: Set<String> = ["fbclid", "gclid", "igshid", "mc_cid", "mc_eid"]

    public static func esSinUsuario(_ usuario: String) -> Bool { usuario.lowercased() == sinUsuario }

    /// Publicación de X a partir de su URL, o `nil` si la URL no es un permalink de tweet.
    public static func tweet(de texto: String) -> Tweet? {
        guard let componentes = URLComponents(string: texto.trimmingCharacters(in: .whitespacesAndNewlines)),
              let esquema = componentes.scheme?.lowercased(), esquema == "https" || esquema == "http",
              let host = componentes.host?.lowercased(), esHostDeTweet(host) else { return nil }
        var partes = componentes.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if partes.count >= 4, esSinUsuario(partes[0]), partes[1].lowercased() == "web" {
            partes.remove(at: 1)
        }
        guard partes.count >= 3, partes[1].lowercased() == "status",
              esUsuario(partes[0]), esIdentificador(partes[2]) else { return nil }
        return Tweet(usuario: partes[0], identificador: partes[2])
    }

    /// URL canónica de una publicación, sin diferencias de mayúsculas en el usuario.
    public static func clave(_ tweet: Tweet) -> String {
        "https://x.com/\(tweet.usuario.lowercased())/status/\(tweet.identificador)"
    }

    /// URL canónica de un texto que apunta a una publicación, o `nil` si no apunta a ninguna.
    public static func canonica(_ texto: String) -> String? {
        tweet(de: texto).map(clave)
    }

    /// Un usuario escrito por una persona: `nombre`, `@nombre` o la dirección de su perfil. `nil` si no puede ser uno.
    public static func usuario(_ texto: String) -> String? {
        var limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        if let componentes = URLComponents(string: limpio), let host = componentes.host?.lowercased() {
            guard esHostDeTweet(host), let primero = componentes.path.split(separator: "/").first else { return nil }
            limpio = String(primero)
        }
        if limpio.hasPrefix("@") { limpio.removeFirst() }
        return esUsuario(limpio) && !rutasPropias.contains(limpio.lowercased()) ? limpio : nil
    }

    /// Páginas de X que ocupan el sitio de un usuario en la dirección.
    private static let rutasPropias: Set<String> = [sinUsuario, "home", "explore", "search", "notifications", "messages", "settings", "intent", "login", "compose"]

    /// Enlace saliente normalizado: `http(s)` fuera de X, sin parámetros de seguimiento.
    public static func enlaceSaliente(_ texto: String) -> URL? {
        guard var componentes = URLComponents(string: texto.trimmingCharacters(in: .whitespacesAndNewlines)),
              let esquema = componentes.scheme?.lowercased(), esquema == "https" || esquema == "http",
              let host = componentes.host?.lowercased(), !host.isEmpty, !esHostDeX(host) else { return nil }
        componentes.scheme = esquema
        componentes.host = host
        let restantes = componentes.queryItems?.filter { !esSeguimiento($0.name) }
        componentes.queryItems = restantes?.isEmpty == false ? restantes : nil
        return componentes.url
    }

    /// `true` si la URL es un enlace acortado por X (`t.co`): su destino no se conoce sin red.
    public static func esAcortador(_ url: URL) -> Bool {
        url.host?.lowercased() == "t.co"
    }

    /// `true` si el host es X o su infraestructura de medios (subdominios incluidos).
    public static func esHostDeX(_ host: String) -> Bool {
        let limpio = sinWww(host.lowercased())
        return hostsDeX.contains { limpio == $0 || limpio.hasSuffix("." + $0) }
    }

    private static func esHostDeTweet(_ host: String) -> Bool {
        hostsDeTweet.contains(sinWww(host))
    }

    private static func sinWww(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Usuario de X: 1 a 15 caracteres ASCII de letras, cifras o guion bajo.
    private static func esUsuario(_ texto: String) -> Bool {
        (1...15).contains(texto.count) && texto.allSatisfy { caracter in
            caracter.isASCII && (caracter.isLetter || caracter.isNumber || caracter == "_")
        }
    }

    private static func esIdentificador(_ texto: String) -> Bool {
        (1...25).contains(texto.count) && texto.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func esSeguimiento(_ nombre: String) -> Bool {
        let minusculas = nombre.lowercased()
        return minusculas.hasPrefix("utm_") || parametrosDeSeguimiento.contains(minusculas)
    }
}
