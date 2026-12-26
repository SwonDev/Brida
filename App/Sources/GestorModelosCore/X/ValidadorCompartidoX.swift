//
//  ValidadorCompartidoX.swift — qué acepta Brida desde el menú Compartir de macOS
//
//  Solo enlaces a una publicación de X, con el texto que los acompañe. Lo usan los dos lados:
//  la extensión antes de depositar y la app al recoger, porque el buzón es un archivo que
//  cualquier proceso del usuario podría escribir.
//

import Foundation

/// Lo que la extensión deposita en el buzón: el enlace y el texto, nada más. La app compone
/// la captura a partir de ellos; ningún otro dato del archivo llega al almacén.
public struct EnvioCompartidoX: Codable, Equatable, Sendable {
    public static let versionActual = 1

    public let version: Int
    /// Enlace a la publicación sin parámetros, con el usuario tal como llegó.
    public let url: String
    public let texto: String

    init(url: String, texto: String) {
        version = Self.versionActual
        self.url = url
        self.texto = texto
    }
}

public enum ValidadorCompartidoX {
    public static let maximoBytesURL = 2_048
    /// En escalares Unicode y no en caracteres: un solo carácter puede combinar miles.
    public static let maximoTexto = 20_000

    public enum Fallo: Error, Equatable, Sendable {
        case urlAusente
        case urlNoReconocida
    }

    public static func validar(url: String?, texto: String?) -> Result<EnvioCompartidoX, Fallo> {
        let texto = String(String.UnicodeScalarView((texto ?? "").unicodeScalars.prefix(maximoTexto)))
        let limpio = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidato = limpio?.isEmpty == false ? limpio : enlace(en: texto)
        guard let candidato else { return .failure(.urlAusente) }
        guard candidato.utf8.count <= maximoBytesURL, let tweet = URLCanonicaX.tweet(de: candidato) else {
            return .failure(.urlNoReconocida)
        }
        return .success(EnvioCompartidoX(
            url: "https://x.com/\(tweet.usuario)/status/\(tweet.identificador)", texto: texto))
    }

    /// El primer enlace a una publicación de X que haya en el texto; si no hay ninguno, el
    /// primer enlace, para poder decir que no sirve en vez de que no llegó.
    private static func enlace(en texto: String) -> String? {
        let detector: NSDataDetector
        do {
            detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        } catch {
            return nil
        }
        let enlaces = detector.matches(in: texto, range: NSRange(texto.startIndex..., in: texto))
            .compactMap { $0.url?.absoluteString }
        return enlaces.first { URLCanonicaX.tweet(de: $0) != nil } ?? enlaces.first
    }
}
