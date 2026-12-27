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

    /// Un paso por los marcadores de X, ya comprobado.
    public struct PasoMarcadores: Equatable, Sendable {
        public let capturas: [CapturaX]
        /// Lo que la página enseñaba y no se pudo leer entero.
        public let ilegibles: Int
        /// La página sigue siendo la de los marcadores.
        public let enMarcadores: Bool
        /// No queda más página hacia abajo.
        public let alFinal: Bool
        /// X aún está trayendo publicaciones.
        public let cargando: Bool
        /// Hay publicaciones y ninguna dice cuál es: X ha cambiado su página.
        public let estructuraCambiada: Bool
        /// Respuestas, reposts, me gusta y vistas de cada publicación, por su identificador.
        public var cifras: [String: CifrasX] = [:]
        /// La ruta de la página leída, para saber que ya es la pedida y no la anterior.
        public var ruta = ""
    }

    static let maximoPorPaso = 200

    /// X los enseña en `/i/bookmarks` o, desde 2026, en «Historia» (`/i/history`), junto a «Me gusta» y otras pestañas
    /// que no son marcadores. Una carpeta suelta tampoco vale: solo tiene una parte.
    public static func esPaginaDeMarcadores(_ pagina: URLComponents) -> Bool {
        let tramos = pagina.path.lowercased().split(separator: "/")
        guard tramos.first == "i", tramos.count > 1, tramos.last?.allSatisfy(\.isNumber) == false else { return false }
        if tramos[1] == "bookmarks" { return true }
        let pestaña = (pagina.queryItems ?? []).compactMap { $0.value?.lowercased() }
        return tramos[1] == "history" && (tramos.count == 2 || tramos[2] == "bookmarks")
            && !pestaña.contains { ["likes", "articles", "videos"].contains($0) }
    }

    /// Valida lo que devuelve `SelectoresX.llamadaPaso`, con las mismas reglas que una captura suelta.
    public static func validarPaso(_ datos: Data) -> PasoMarcadores? {
        let leido: Any
        // Lo que no es JSON es que la página aún no responde.
        do { leido = try JSONSerialization.jsonObject(with: datos) } catch { return nil }
        guard let mensaje = leido as? [String: Any],
              let version = mensaje["version"] as? String,
              let pagina = (mensaje["paginaOrigen"] as? String).flatMap(URLComponents.init(string:)),
              let diagnostico = mensaje["diagnostico"] as? [String: Any],
              let articulos = diagnostico["articulos"] as? Int,
              let conPermalink = diagnostico["conPermalink"] as? Int,
              let entradas = mensaje["publicaciones"] as? [[String: Any]],
              let alFinal = mensaje["alFinal"] as? Bool,
              let cargando = mensaje["cargando"] as? Bool else { return nil }
        let leidas = entradas.prefix(maximoPorPaso).map(leer)
        let publicaciones = leidas.compactMap { leida in if case let .success(publicacion) = leida { publicacion } else { nil } }
        return PasoMarcadores(
            capturas: publicaciones.map {
                CapturaX(raiz: $0, respuestas: [], paginaOrigen: "https://x.com", versionSelectores: String(version.prefix(32)))
            },
            ilegibles: leidas.count - publicaciones.count,
            enMarcadores: esPaginaDeMarcadores(pagina),
            alFinal: alFinal, cargando: cargando,
            estructuraCambiada: articulos > 0 && conPermalink == 0,
            cifras: Dictionary(entradas.prefix(maximoPorPaso).compactMap { entrada in
                (entrada["url"] as? String).flatMap(URLCanonicaX.tweet(de:)).map { ($0.identificador, CifrasX(entrada["cifras"])) }
            }, uniquingKeysWith: { primera, _ in primera }),
            ruta: pagina.path)
    }

    /// Cuándo se publicó, según el propio identificador: X mete dentro los milisegundos desde noviembre de 2010.
    /// `nil` para los anteriores, que eran un simple contador.
    static func fechaDe(identificador: String) -> Date? {
        guard let numero = UInt64(identificador), numero > 30_000_000_000 else { return nil }
        let fecha = Date(timeIntervalSince1970: Double((numero >> 22) + 1_288_834_974_657) / 1000)
        return fecha < Date.now.addingTimeInterval(86_400) ? fecha : nil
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
            fecha: fecha(entrada["fecha"] as? String) ?? fechaDe(identificador: tweet.identificador),
            medios: medios,
            enlaces: enlaces,
            cita: (entrada["cita"] as? [String: Any]).flatMap { cita in
                guard let url = cita["url"] as? String, let texto = cita["texto"] as? String else { return nil }
                return CitaX(url: url, texto: texto)
            }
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
