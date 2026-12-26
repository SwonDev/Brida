//
//  EnlacesBrida.swift — helper puro de URLs externas
//
//  Los enlaces que llegan desde el backend se abren solo si cumplen https y
//  un host exacto de la allowlist. Sin este filtro, un prefijo «http» deja
//  pasar esquemas arbitrarios y dominios suplantados.
//

import Foundation

public enum EnlacesBrida {
    /// Devuelve la URL solo si es https, con host exacto permitido, sin
    /// información de usuario ni puerto no estándar.
    public static func seguro(_ texto: String?, hosts: Set<String>) -> URL? {
        guard let texto, let url = URL(string: texto),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), hosts.contains(host),
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              url.fragment == nil else { return nil }
        return url
    }

    /// Última palabra de un texto libre que parezca un enlace; se valida
    /// después con `seguro`, nunca se pasa directamente a `Link`.
    public static func ultimaPalabra(_ texto: String?) -> String? {
        guard let texto else { return nil }
        return texto.split(whereSeparator: { $0.isWhitespace }).last.map(String.init)
    }
}
