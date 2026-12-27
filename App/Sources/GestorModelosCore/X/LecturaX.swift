//
//  LecturaX.swift — lo que se le puede pedir a X sin guardarlo: buscar, un perfil, sus publicaciones o una conversación
//
//  Las cuatro capacidades son las del canal de X de Agent-Reach (https://github.com/Panniantong/Agent-Reach), hechas aquí con
//  el navegador de Brida: sin Node, sin Chrome aparte y sin otra sesión. No se ha copiado código suyo.
//

import Foundation

/// Cuánto se ha movido una publicación. `nil` es que X no lo enseña; 0, que no hay ninguna.
public struct CifrasX: Codable, Equatable, Hashable, Sendable {
    public var respuestas: Int?
    public var reposts: Int?
    public var meGusta: Int?
    public var vistas: Int?

    public init(respuestas: Int? = nil, reposts: Int? = nil, meGusta: Int? = nil, vistas: Int? = nil) {
        (self.respuestas, self.reposts, self.meGusta, self.vistas) = (respuestas, reposts, meGusta, vistas)
    }

    /// Lo que manda la página no es de fiar: solo pasan números enteros con sentido.
    init(_ valor: Any?) {
        let datos = valor as? [String: Any] ?? [:]
        func cifra(_ nombre: String) -> Int? { (datos[nombre] as? Int).flatMap { (0...1_000_000_000_000).contains($0) ? $0 : nil } }
        self.init(respuestas: cifra("respuestas"), reposts: cifra("reposts"), meGusta: cifra("meGusta"), vistas: cifra("vistas"))
    }

    public var vacias: Bool { self == CifrasX() }
}

/// La cabecera de un perfil. Las cantidades van como las escribe X («12,4 M»): no da la exacta.
public struct PerfilX: Codable, Equatable, Hashable, Sendable {
    public let usuario: String
    public let nombre: String
    public let biografia: String
    public let lugar: String
    public let alta: String
    public let enlace: URL?
    public let siguiendo: String
    public let seguidores: String
    public let foto: URL?

    public var direccion: String { "https://x.com/\(usuario)" }

    public init?(datos: Data) {
        let leido: Any
        do { leido = try JSONSerialization.jsonObject(with: datos) } catch { return nil }
        guard let mensaje = leido as? [String: Any],
              let usuario = (mensaje["usuario"] as? String).flatMap(URLCanonicaX.usuario) else { return nil }
        func texto(_ campo: String, _ maximo: Int) -> String {
            String(((mensaje[campo] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(maximo))
        }
        self.usuario = usuario
        nombre = texto("nombre", 100)
        biografia = texto("biografia", 1_000)
        lugar = texto("lugar", 100)
        alta = texto("alta", 100)
        siguiendo = texto("siguiendo", 20)
        seguidores = texto("seguidores", 20)
        enlace = URLCanonicaX.enlaceSaliente(texto("enlace", 500))
        foto = URL(string: texto("foto", 500)).flatMap {
            $0.scheme == "https" && $0.host == "pbs.twimg.com" ? $0 : nil
        }
    }
}

/// Una publicación leída, sin guardar.
public struct PublicacionLeidaX: Equatable, Hashable, Identifiable, Sendable {
    public let captura: PublicacionX
    public let cifras: CifrasX
    public var id: String { captura.identificador }

    public init(captura: PublicacionX, cifras: CifrasX) {
        (self.captura, self.cifras) = (captura, cifras)
    }
}

public struct LecturaX: Equatable, Sendable {
    public var perfil: PerfilX?
    public var publicaciones: [PublicacionLeidaX] = []

    public init(perfil: PerfilX? = nil, publicaciones: [PublicacionLeidaX] = []) {
        (self.perfil, self.publicaciones) = (perfil, publicaciones)
    }
}

/// Lo que se le pide a X. Solo se construye con datos ya comprobados: de aquí sale la dirección que se abre.
public enum PeticionX: Equatable, Hashable, Sendable {
    /// Con `recientes`, lo último; si no, lo que X considera más destacado. Admite los operadores de X (`from:`, `since:`…).
    case buscar(String, recientes: Bool)
    case perfil(String)
    case publicaciones(String)
    /// La publicación con ese identificador, el hilo de su autor y las respuestas.
    case hilo(String)

    public static let maximoConsulta = 300

    public static func busqueda(_ texto: String, recientes: Bool = true) -> PeticionX? {
        let limpia = texto.split(whereSeparator: { $0.isWhitespace || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } })
            .joined(separator: " ")
        guard !limpia.isEmpty, limpia.count <= maximoConsulta else { return nil }
        return .buscar(limpia, recientes: recientes)
    }

    public static func perfil(de texto: String) -> PeticionX? { URLCanonicaX.usuario(texto).map(PeticionX.perfil) }
    public static func publicaciones(de texto: String) -> PeticionX? { URLCanonicaX.usuario(texto).map(PeticionX.publicaciones) }

    /// Un enlace a una publicación o su identificador.
    public static func hilo(de texto: String) -> PeticionX? {
        if let tweet = URLCanonicaX.tweet(de: texto) { return .hilo(tweet.identificador) }
        return URLCanonicaX.tweet(de: "https://x.com/i/status/\(texto)").flatMap { $0.identificador == texto ? .hilo(texto) : nil }
    }

    /// Lo que se escribe en la caja de buscar: un enlace es una conversación; `@alguien`, su perfil; el resto, una búsqueda.
    public static func escrita(_ texto: String, recientes: Bool) -> PeticionX? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        if URLCanonicaX.tweet(de: limpio) != nil { return hilo(de: limpio) }
        if limpio.hasPrefix("@"), let suyas = publicaciones(de: limpio) { return suyas }
        return busqueda(limpio, recientes: recientes)
    }

    public var direccion: URL {
        var partes = URLComponents()
        partes.scheme = "https"
        partes.host = "x.com"
        switch self {
        case let .buscar(consulta, recientes):
            partes.path = "/search"
            partes.queryItems = [URLQueryItem(name: "q", value: consulta), URLQueryItem(name: "src", value: "typed_query")]
                + (recientes ? [URLQueryItem(name: "f", value: "live")] : [])
            // `URLComponents` deja el «+» como está, y X lo lee como un espacio.
            partes.percentEncodedQuery = partes.percentEncodedQuery?.replacing("+", with: "%2B")
        case let .perfil(usuario), let .publicaciones(usuario): partes.path = "/\(usuario)"
        case let .hilo(id): partes.path = "/i/status/\(id)"
        }
        guard let url = partes.url else { preconditionFailure("La petición ya está comprobada") }
        return url
    }

    /// La página leída es la pedida: al abrir otra, la anterior sigue ahí un momento.
    public func es(ruta: String) -> Bool {
        let partes = ruta.split(separator: "/").map { $0.lowercased() }
        return switch self {
        case .buscar: partes.first == "search"
        case let .perfil(usuario), let .publicaciones(usuario): partes == [usuario.lowercased()]
        case let .hilo(id): partes.count >= 3 && partes.contains("status") && partes.contains(id)
        }
    }

    /// Una búsqueda no se enseña a quien no ha entrado; un perfil o una publicación, sí, aunque solo una parte.
    public var necesitaSesion: Bool { if case .buscar = self { true } else { false } }
}

extension CapturaX {
    /// Para guardar algo leído: la publicación y, si es su conversación, lo que su autor escribió a continuación.
    public init(leida raiz: PublicacionX, despues: [PublicacionX] = []) {
        self.init(raiz: raiz, respuestas: Array(despues.prefix { $0.usuario.lowercased() == raiz.usuario.lowercased() }
                      .prefix(ValidadorCapturaX.maximoRespuestas)),
                  paginaOrigen: raiz.urlCanonica, versionSelectores: SelectoresX.version)
    }
}
