//
//  CargadorImagenesPolitica.swift — lista cerrada de hosts y límites
//
//  Imágenes públicas de Civitai, avatares HF y las de las publicaciones de X que la persona guarda.
//  Todo lo demás pasa por `modelos-control`; los destinos iniciales y de
//  redirección permanecen en listas cerradas.
//

import Foundation

public enum PoliticaImagenes {
    /// El servidor de imágenes de X.
    public static let hostX = "pbs.twimg.com"
    public static let hostsIniciales: Set<String> = [
        "image.civitai.com", "imagecache.civitai.com", "cdn-avatars.huggingface.co", hostX,
    ]
    public static let hostsRedireccion: Set<String> = ["blobs-b2.civitai.com"]
    public static let maxBytes = 2 * 1024 * 1024
    public static let maxPixeles = 40_000_000
    /// Miniatura de galería a 450 px. Casi todas pesan menos de 150 KB, pero un PNG o un GIF corto pasa de 200: el tope solo corta
    /// lo que no es una miniatura.
    public static let maxBytesMiniatura = 1024 * 1024
    /// Vídeos de muestra (transcode a 450 px): unos 2 MiB; tope de 12 MiB.
    public static let maxBytesVideo = 12 * 1024 * 1024
    public static let maxRedirecciones = 3
    /// Anchos que publica el CDN de Civitai en la propia ruta (`/width=N/`): 96
    /// para avatares, 450 para tarjetas y los dos del visor.
    public static let anchosCivitai: Set<Int> = [96, 450, 768, 1280]

    /// Petición inicial: https, sin credenciales en la URL, puerto por defecto y host de la lista.
    public static func permiteInicial(_ url: URL) -> Bool {
        valida(url, hosts: hostsIniciales)
    }

    /// Destino de redirección: cualquiera de la lista, incluido blobs-b2.
    public static func permiteRedireccion(_ url: URL) -> Bool {
        valida(url, hosts: hostsIniciales.union(hostsRedireccion))
    }

    /// Admite una cadena del backend y la normaliza; `nil` si la política la rechaza.
    public static func url(_ texto: String?) -> URL? {
        guard let texto, let url = URL(string: texto), permiteInicial(url) else { return nil }
        return url
    }

    /// La misma imagen con otro ancho del CDN (`/width=N/` en la ruta). Un ancho
    /// fuera de la lista cerrada o una URL sin ese segmento devuelven la original.
    public static func variante(_ url: URL, ancho: Int) -> URL {
        guard anchosCivitai.contains(ancho), permiteInicial(url),
              var partes = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let segmentos = partes.path.split(separator: "/", omittingEmptySubsequences: false)
        guard let posicion = segmentos.firstIndex(where: { $0.hasPrefix("width=") }) else { return url }
        partes.path = segmentos.enumerated().map { indice, segmento in
            indice == posicion ? "width=\(ancho)" : String(segmento)
        }.joined(separator: "/")
        return partes.url.flatMap { permiteInicial($0) ? $0 : nil } ?? url
    }

    /// Ancho del visor grande: 1280 solo si cabe en la pantalla; si no, 768. La
    /// comparación es con el ancho visible de la pantalla, nunca con la ventana.
    public static func anchoVisor(pantallaVisible: Double) -> Int {
        pantallaVisible >= 1300 ? 1280 : 768
    }

    /// Miniatura de galería: se queda en 450, el ancho que ya entrega el backend
    /// y que cabe en el tope de 150 KB por tarjeta.
    public static func miniatura(_ texto: String?) -> URL? {
        url(texto).map { variante($0, ancho: 450) }
    }

    private static func valida(_ url: URL, hosts: Set<String>) -> Bool {
        guard let componentes = URLComponents(url: url, resolvingAgainstBaseURL: false),
              componentes.scheme?.lowercased() == "https",
              componentes.user == nil, componentes.password == nil,
              componentes.port == nil || componentes.port == 443,
              let host = componentes.host?.lowercased() else { return false }
        return hosts.contains(host)
    }
}

public enum ErrorImagen: Error, Sendable, Equatable {
    case hostNoPermitido
    case redireccionNoPermitida
    case respuesta(Int)
    case noEsImagen
    case demasiadoGrande
    case demasiadosPixeles
    case ilegible

    /// Volver a pedirla puede dar otra cosa: lo que se descarta por lo que es, no.
    public var sePuedeReintentar: Bool {
        switch self {
        case .respuesta(let codigo): codigo >= 500 || codigo == 408 || codigo == 429
        case .hostNoPermitido, .redireccionNoPermitida, .noEsImagen, .demasiadoGrande, .demasiadosPixeles, .ilegible: false
        }
    }
}
