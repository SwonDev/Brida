//
//  ActualizacionGitHub/PoliticaRedireccionGitHub.swift — destinos admitidos
//
//  Mismo origen que la base o la lista cerrada de la CDN de GitHub, siempre HTTPS
//  en 443 salvo el HTTP de loopback de las pruebas. La aplican la petición, cada
//  salto de redirección y la respuesta final.
//

import Foundation

extension PoliticaURLActualizacion {
    /// Lista cerrada de hosts de la CDN a los que GitHub Releases redirige sus assets.
    nonisolated static let hostsCDNGitHub: Set<String> = [
        "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com",
    ]

    /// Mismo esquema, host y puerto que la base, o su CDN por HTTPS. Todo destino
    /// HTTPS de la cadena exige el puerto 443 (o ausente), sea cual sea el host de
    /// la base; el HTTP solo se admite en el propio equipo, que es la prueba local.
    nonisolated static func destinoPermitido(_ url: URL, base: URL) -> Bool {
        guard admitida(url), admitida(base), puertoSeguro(url) else { return false }
        if mismoOrigen(url, base: base) { return true }
        guard base.host?.lowercased() == "github.com",
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              hostsCDNGitHub.contains(host) else { return false }
        return true
    }

    /// HTTPS siempre en 443; HTTP solo lo admite `admitida` en loopback.
    nonisolated static func puertoSeguro(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else { return true }
        return url.port == nil || url.port == 443
    }

    nonisolated static func mismoOrigen(_ url: URL, base: URL) -> Bool {
        guard admitida(url), admitida(base),
              url.user == nil, url.password == nil,
              url.scheme?.lowercased() == base.scheme?.lowercased(),
              url.host?.lowercased() == base.host?.lowercased() else { return false }
        let puerto = { (url: URL) in url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return puerto(url) == puerto(base)
    }
}

/// Una redirección solo se sigue si `destinoPermitido` la admite.
nonisolated class DelegadoMismoOrigen: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let base: URL

    init(base: URL) { self.base = base }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, PoliticaURLActualizacion.destinoPermitido(url, base: base) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
