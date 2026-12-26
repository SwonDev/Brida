//
//  ValidadorCapturaX.swift — convierte el mensaje del script en una captura válida o la rechaza
//
//  Barrera: si X cambia su estructura, la captura se rechaza con su motivo y nunca se guardan
//  datos incompletos en silencio. Lo que llega de la página no es confiable: cada campo se
//  comprueba aquí, no en el script.
//

import Foundation

public enum ValidadorCapturaX {
    /// En escalares Unicode y no en caracteres: un solo carácter puede combinar miles.
    public static let maximoTexto = ValidadorCompartidoX.maximoTexto
    public static let maximoMedios = 4
    public static let maximoEnlaces = 20
    public static let maximoRespuestas = 24

    /// Valida el cuerpo de un mensaje `bridaXCaptura`. El cuerpo llega de WebKit como diccionario de Foundation.
    public static func validar(_ cuerpo: Any) -> Result<CapturaX, ErrorCapturaX> {
        guard let mensaje = cuerpo as? [String: Any],
              let version = mensaje["version"] as? String,
              let pagina = mensaje["paginaOrigen"] as? String,
              let diagnostico = mensaje["diagnostico"] as? [String: Any],
              let articulos = diagnostico["articulos"] as? Int,
              let conPermalink = diagnostico["conPermalink"] as? Int,
              let entradas = mensaje["publicaciones"] as? [[String: Any]] else {
            return .failure(.formatoNoReconocido)
        }
        if articulos > 0, conPermalink == 0 {
            return .failure(.noDisponible(.estructuraCambiada))
        }
        guard let primera = entradas.first else {
            return .failure(.noDisponible(.sinIdentidad))
        }
        switch leer(primera) {
        case let .failure(motivo):
            return .failure(.noDisponible(motivo))
        case let .success(raiz):
            // Las respuestas que no superan la validación se descartan; la raíz ya es fiable.
            var respuestas: [PublicacionX] = []
            for entrada in entradas.dropFirst().prefix(maximoRespuestas) {
                if case let .success(respuesta) = leer(entrada) {
                    respuestas.append(respuesta)
                }
            }
            return .success(CapturaX(
                raiz: raiz,
                respuestas: respuestas,
                paginaOrigen: URLCanonicaX.canonica(pagina) ?? "https://x.com",
                versionSelectores: String(version.prefix(32))
            ))
        }
    }

    private static func leer(_ entrada: [String: Any]) -> Result<PublicacionX, MotivoRoturaX> {
        guard let url = entrada["url"] as? String,
              let tweet = URLCanonicaX.tweet(de: url),
              let usuario = entrada["usuario"] as? String,
              usuario.lowercased() == tweet.usuario.lowercased() else {
            return .failure(.sinIdentidad)
        }
        let texto = String(String.UnicodeScalarView(((entrada["texto"] as? String) ?? "").unicodeScalars.prefix(maximoTexto)))
        let medios = urlsDe(entrada["medios"], maximo: maximoMedios) { cadena in
            guard let url = URL(string: cadena), url.scheme?.lowercased() == "https" else { return nil }
            return url
        }
        let enlaces = urlsDe(entrada["enlaces"], maximo: maximoEnlaces, URLCanonicaX.enlaceSaliente).map {
            EnlaceX(url: $0, acortado: URLCanonicaX.esAcortador($0))
        }
        guard !texto.isEmpty || !medios.isEmpty else {
            return .failure(.sinContenido)
        }
        return .success(PublicacionX(
            usuario: tweet.usuario,
            identificador: tweet.identificador,
            urlCanonica: URLCanonicaX.clave(tweet),
            texto: texto,
            fecha: fecha(entrada["fecha"] as? String),
            medios: medios,
            enlaces: enlaces
        ))
    }

    /// Convierte una lista de cadenas en URLs válidas: sin duplicados, en orden y con tope.
    private static func urlsDe(_ valor: Any?, maximo: Int, _ filtro: (String) -> URL?) -> [URL] {
        guard let cadenas = valor as? [String] else { return [] }
        var vistas = Set<URL>()
        var resultado: [URL] = []
        for cadena in cadenas {
            guard resultado.count < maximo, let url = filtro(cadena), vistas.insert(url).inserted else { continue }
            resultado.append(url)
        }
        return resultado
    }

    private static func fecha(_ texto: String?) -> Date? {
        guard let texto else { return nil }
        let formato = ISO8601DateFormatter()
        formato.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let fecha = formato.date(from: texto) { return fecha }
        formato.formatOptions = [.withInternetDateTime]
        return formato.date(from: texto)
    }
}
