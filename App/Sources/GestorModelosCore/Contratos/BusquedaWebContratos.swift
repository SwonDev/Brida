//
//  BusquedaWebContratos.swift — contrato JSON de `busqueda-web --json-stdin`
//
//  Buscar en Internet viene apagado y lo decide `busqueda_web.py`: apagado, la orden responde con un
//  fallo y no abre ninguna conexión. A los buscadores solo les llega la consulta.
//  Si la consulta trae enlaces, se abren esas páginas y no se pregunta a ningún buscador.
//  `avisado` falso con `activa` verdadero: la persona aceptó solo Exa. Si falla, el chat enseña el aviso de ahora.
//

import Foundation

public struct EntradaBusquedaWeb: Encodable, Equatable, Sendable {
    public let versionContrato = 1
    public let operacion: String
    public var activa: Bool?
    public var avisado: Bool?
    public var consulta: String?

    public static let estado = EntradaBusquedaWeb(operacion: "estado")

    /// `avisado` dice que la persona ha leído qué se envía y a quién; sin eso no se enciende la primera vez.
    public static func ajustar(activa: Bool, avisado: Bool) -> EntradaBusquedaWeb {
        EntradaBusquedaWeb(operacion: "ajustar", activa: activa, avisado: avisado)
    }

    public static func buscar(_ consulta: String) -> EntradaBusquedaWeb {
        EntradaBusquedaWeb(operacion: "buscar", consulta: consulta)
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case operacion, activa, avisado, consulta
    }
}

/// Una página encontrada. Todo su texto lo ha escrito otra gente.
public struct FuenteInternet: Codable, Equatable, Sendable, Identifiable {
    public let titulo: String
    public let url: String
    /// Día de publicación, `AAAA-MM-DD`, si el buscador lo dice.
    public let fecha: String?
    /// Lo que se le da al modelo. No se guarda con la conversación.
    public let fragmento: String?

    public var id: String { url }

    public init(titulo: String, url: String, fecha: String? = nil, fragmento: String? = nil) {
        self.titulo = titulo
        self.url = url
        self.fecha = fecha
        self.fragmento = fragmento
    }

    /// El dominio al que lleva el enlace. Sale de la dirección, para que nadie pueda escribir otro.
    public var sitio: String {
        let servidor = enlace.flatMap(Self.servidor(de:)) ?? ""
        return servidor.hasPrefix("www.") ? String(servidor.dropFirst(4)) : servidor
    }

    /// La dirección, solo si es una página pública. Repite la regla de `busqueda_web.py`: una conversación
    /// importada no ha pasado por el servicio.
    public var enlace: URL? {
        guard url.count <= 4_000, let direccion = URL(string: url),
              ["http", "https"].contains(direccion.scheme?.lowercased() ?? ""),
              direccion.user == nil, direccion.password == nil,
              let servidor = Self.servidor(de: direccion), servidor.contains("."),
              !Self.sufijosLocales.contains(where: servidor.hasSuffix) else { return nil }
        let ultima = servidor.split(separator: ".").last ?? ""
        // Una dirección numérica no es una fuente que se pueda reconocer, y puede ser de este Mac.
        return ultima.wholeMatch(of: /0x[0-9a-f]*|[0-9]+/) == nil ? direccion : nil
    }

    /// El servidor tal como lo entiende la red: sin punto final y solo con las letras de un nombre. Uno con
    /// `%`, corchetes o espacios no es un nombre, y podría colar texto donde se enseña el sitio.
    private static func servidor(de direccion: URL) -> String? {
        guard var nombre = direccion.host(percentEncoded: true)?.lowercased() else { return nil }
        while nombre.hasSuffix(".") { nombre.removeLast() }
        return nombre.wholeMatch(of: /[a-z0-9._-]+/) == nil ? nil : nombre
    }

    private static let sufijosLocales = [".local", ".localhost", ".internal", ".lan", ".home.arpa"]

    public var sinFragmento: FuenteInternet {
        FuenteInternet(titulo: titulo, url: url, fecha: fecha)
    }
}

/// Lo que se buscó para una respuesta; se guarda con ella, sin el texto de las páginas.
public struct BusquedaRespuesta: Codable, Equatable, Sendable {
    public let consulta: String
    public let fuentes: [FuenteInternet]
    /// Por qué no se pudo buscar; la respuesta salió entonces solo del modelo.
    public let fallo: String?

    public init(consulta: String, fuentes: [FuenteInternet] = [], fallo: String? = nil) {
        self.consulta = consulta
        self.fuentes = fuentes
        self.fallo = fallo
    }
}

public struct RespuestaBusquedaWeb: Decodable, Equatable, Sendable {
    public struct Fallo: Decodable, Equatable, Sendable {
        public let codigo: String
        public let mensaje: String
    }

    public let versionContrato: Int
    public let error: Fallo?
    public let activa: Bool
    public let avisado: Bool
    public let consulta: String?
    public let resultados: [FuenteInternet]?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case error, activa, avisado, consulta, resultados
    }
}
