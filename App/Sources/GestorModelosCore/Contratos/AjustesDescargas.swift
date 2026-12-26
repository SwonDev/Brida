//
//  AjustesDescargas.swift — ajustes de transferencia y acciones de pausa
//
//  `modelos-control descargas-ajustes --json|--json-stdin` lee y guarda seis
//  ajustes: espejo de Hugging Face, confianza en el espejo, proxy HTTP y HTTPS,
//  límite de caudal y reparación automática de modelos dañados. El backend guarda cada clave por separado; por eso la app
//  envía una petición por cambio: un fallo queda en su campo y no deja escrituras
//  a medias. Una URL de proxy con `usuario:clave@` pasa al Llavero y en el JSON
//  solo queda `esquema://servidor:puerto`.
//

import Foundation

/// Ajustes de transferencia tal como los devuelve el backend. Ninguna clave
/// de credencial llega aquí: solo dos booleanos de presencia, de lectura.
public struct AjustesDescargas: Codable, Sendable, Equatable {
    public let hfEndpoint: String
    public let espejoConfiable: Bool
    public let proxyHttp: String
    public let proxyHttps: String
    public let limiteMiBs: Int
    /// Brida vuelve a descargar sola los archivos dañados de un modelo. `nil` si el backend no lo informa.
    public let repararModelosSolo: Bool?
    /// Hay una credencial del proxy HTTP en el Llavero. `nil` si el backend no lo informa (versión anterior o Llavero no comprobable).
    public let proxyHttpCredencial: Bool?
    /// Igual que `proxyHttpCredencial`, para el proxy HTTPS.
    public let proxyHttpsCredencial: Bool?

    public static let oficial = AjustesDescargas(
        hfEndpoint: "https://huggingface.co", espejoConfiable: false,
        proxyHttp: "", proxyHttps: "", limiteMiBs: 0)

    public init(hfEndpoint: String, espejoConfiable: Bool, proxyHttp: String, proxyHttps: String, limiteMiBs: Int,
                repararModelosSolo: Bool? = nil,
                proxyHttpCredencial: Bool? = nil, proxyHttpsCredencial: Bool? = nil) {
        self.hfEndpoint = hfEndpoint
        self.espejoConfiable = espejoConfiable
        self.proxyHttp = proxyHttp
        self.proxyHttps = proxyHttps
        self.limiteMiBs = limiteMiBs
        self.repararModelosSolo = repararModelosSolo
        self.proxyHttpCredencial = proxyHttpCredencial
        self.proxyHttpsCredencial = proxyHttpsCredencial
    }

    enum CodingKeys: String, CodingKey {
        case hfEndpoint = "hf_endpoint"
        case espejoConfiable = "espejo_confiable"
        case proxyHttp = "proxy_http"
        case proxyHttps = "proxy_https"
        case limiteMiBs = "descarga_limite_mib_s"
        case repararModelosSolo = "reparar_modelos_solo"
        case proxyHttpCredencial = "proxy_http_credencial"
        case proxyHttpsCredencial = "proxy_https_credencial"
    }

    /// Lee solo sus claves de `ajustes`; las demás del backend se ignoran.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hfEndpoint = try c.decodeIfPresent(String.self, forKey: .hfEndpoint) ?? Self.oficial.hfEndpoint
        espejoConfiable = try c.decodeIfPresent(Bool.self, forKey: .espejoConfiable) ?? false
        proxyHttp = try c.decodeIfPresent(String.self, forKey: .proxyHttp) ?? ""
        proxyHttps = try c.decodeIfPresent(String.self, forKey: .proxyHttps) ?? ""
        limiteMiBs = try c.decodeIfPresent(Int.self, forKey: .limiteMiBs) ?? 0
        repararModelosSolo = try c.decodeIfPresent(Bool.self, forKey: .repararModelosSolo)
        proxyHttpCredencial = try c.decodeIfPresent(Bool.self, forKey: .proxyHttpCredencial)
        proxyHttpsCredencial = try c.decodeIfPresent(Bool.self, forKey: .proxyHttpsCredencial)
    }

    /// Sobre de `descargas-ajustes --json`: `{"estado":"ok","ajustes":{…}}`.
    struct Sobre: Decodable {
        let estado: String
        let ajustes: AjustesDescargas?
    }
}

/// Un único cambio de ajuste. Cada variante corresponde a una petición.
public enum CambioAjusteDescarga: Sendable, Equatable {
    case hfEndpoint(String)
    /// `confirmado` debe ser `true` solo tras el aviso de riesgo; sin él el backend rechaza el cambio.
    case espejoConfiable(Bool, confirmado: Bool)
    /// Cadena vacía borra el proxy. Con `usuario:clave@`, la credencial va al Llavero.
    case proxyHttp(String)
    case proxyHttps(String)
    case limiteMiBs(Int)
    case repararModelosSolo(Bool)

    /// Cuerpo `--json-stdin` de esta única clave.
    public func cuerpoJSON() throws -> Data {
        var cuerpo: [String: Any]
        switch self {
        case let .hfEndpoint(url): cuerpo = ["hf_endpoint": url]
        case let .espejoConfiable(valor, confirmado):
            cuerpo = ["espejo_confiable": valor]
            if valor { cuerpo["confirmar_espejo"] = confirmado }
        case let .proxyHttp(url): cuerpo = ["proxy_http": url]
        case let .proxyHttps(url): cuerpo = ["proxy_https": url]
        case let .limiteMiBs(mibs): cuerpo = ["descarga_limite_mib_s": mibs]
        case let .repararModelosSolo(valor): cuerpo = ["reparar_modelos_solo": valor]
        }
        return try JSONSerialization.data(withJSONObject: cuerpo, options: [.sortedKeys])
    }
}

/// Respuesta de `trabajo pausar|reanudar` y de los ajustes con error:
/// `{"estado":"ok", …}` o `{"estado":"error","error":{"codigo","mensaje"}}`.
public struct RespuestaAccionDescarga: Decodable, Sendable, Equatable {
    public let estado: String
    public let id: String?
    public let mensaje: String?
    public let error: DetalleErrorDescarga?

    public struct DetalleErrorDescarga: Decodable, Sendable, Equatable {
        public let codigo: String
        public let mensaje: String
    }
}
