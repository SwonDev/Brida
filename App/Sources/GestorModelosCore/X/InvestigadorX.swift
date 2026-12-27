//
//  InvestigadorX.swift — investigación de fuentes de las entidades detectadas en lo guardado
//
//  El investigador consulta solo fuentes aprobadas (metadatos estructurados de Hugging Face, GitHub
//  y Civitai, y artículos de la lista cerrada: arXiv y las páginas papers y blog de Hugging Face) por
//  HTTPS, con redirecciones controladas, direcciones IP públicas, tope de tamaño y plazos. Ningún
//  contenido se ejecuta: lo leído se trata como dato. Cada dato registra su valor, su URL de fuente y
//  el instante de consulta; la ausencia se expresa como desconocido y nunca se inventa. Esta
//  investigación es determinista y no usa ningún modelo: comprueba que existe lo que la publicación
//  enlaza y qué es.
//

import Darwin
import Foundation
import Synchronization

// MARK: - Errores

/// Por qué una consulta o la investigación no sale. Cada motivo se muestra al usuario como dato.
public enum ErrorInvestigadorX: Error, Equatable, Sendable {
    /// Esquema, puerto o host fuera de la lista aprobada.
    case urlNoPermitida(String)
    /// El host resuelve a una dirección que no es pública (loopback, privada, enlace local…).
    case ipNoPermitida(String, String)
    /// El host no se pudo resolver por DNS.
    case hostSinResolver(String)
    /// La redirección excede el tope de saltos o apunta a un destino no permitido.
    case redireccionNoPermitida(String)
    /// La respuesta supera el tope de tamaño.
    case demasiadoGrande(String)
    /// La fuente no dio respuesta HTTP reconocible.
    case sinRespuesta(String)
    /// El cuerpo no es JSON reconocible.
    case jsonIlegible(String)
}

// MARK: - Política de red

/// Dominios aprobados y guardas de red. Solo estos hosts se consultan; todo lo demás se corta antes
/// de abrir conexión, y cada redirección se valida igual que la URL inicial.
public enum PoliticaInvestigacionX {
    /// Fuentes aprobadas: sus APIs y sus páginas. Coincide el host exacto o sus subdominios.
    public static let hostsPermitidos = ["huggingface.co", "github.com", "api.github.com", "civitai.com"]

    /// Lista cerrada de hosts de artículo, ampliable. Para empezar: arXiv, su sitio de resúmenes
    /// (abs) y su API de metadatos (export), sin descargar el PDF. Las páginas papers y blog de
    /// Hugging Face viven en un host ya aprobado y se reconocen por su ruta.
    public static let hostsArticulo = ["arxiv.org", "export.arxiv.org"]
    /// Primera ruta de segmento que marca una página de artículo dentro de un host aprobado.
    public static let rutasArticulo = ["papers", "blog"]

    /// Los metadatos son JSON pequeño; ningún cuerpo justifica megabytes.
    public static let maxBytes = 2 * 1024 * 1024
    /// Cadena de redirecciones corta: más saltos que esto no son una fuente, son un rodeo.
    public static let maxRedirecciones = 3
    /// Plazos: ni una consulta de metadatos espera más que esto.
    public static let timeoutPeticion: TimeInterval = 15
    public static let timeoutRecurso: TimeInterval = 30

    /// La URL se puede consultar: HTTPS, puerto seguro, host aprobado y sin credenciales en la URL.
    public static func permiteURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host else { return false }
        return permiteHost(host)
    }

    /// Host aprobado: exacto o subdominio de una fuente o de un host de artículo. Un sufijo engañoso
    /// (`fuente.co.ejemplo`, `evilhuggingface.co`) no coincide porque exige el punto antes del dominio.
    public static func permiteHost(_ host: String) -> Bool {
        let minusculas = host.lowercased()
        return (hostsPermitidos + hostsArticulo).contains { minusculas == $0 || minusculas.hasSuffix("." + $0) }
    }

    /// La URL es un artículo de la lista cerrada: un host de artículo o una ruta de artículo dentro
    /// de un host aprobado. Es lo que el fetcher de artículos consulta o cita.
    public static func esArticulo(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if hostsArticulo.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        // Las rutas de artículo (papers, blog) solo viven en Hugging Face; en otro host aprobado no lo son.
        guard host == "huggingface.co" || host.hasSuffix(".huggingface.co") else { return false }
        return rutasArticulo.contains(url.pathComponents.dropFirst().first?.lowercased() ?? "")
    }

    /// La redirección se puede seguir: dentro del tope de saltos y a un destino permitido.
    public static func permiteRedireccion(_ destino: URL, saltos: Int) -> Bool {
        saltos <= maxRedirecciones && permiteURL(destino)
    }

    /// Dirección pública: rechaza loopback, privadas, enlace local, multicast y reservadas (IPv4 e
    /// IPv6, incluido el IPv4 mapeado). Bloquea destinos locales y el reenvío a la propia máquina.
    public static func esIPPublica(_ texto: String) -> Bool {
        let ip = texto.trimmingCharacters(in: .whitespaces)
        return ip.contains(":") ? esIPv6Publica(ip) : esIPv4Publica(ip)
    }

    private static func esIPv4Publica(_ texto: String) -> Bool {
        let octetos = texto.split(separator: ".", omittingEmptySubsequences: false)
        guard octetos.count == 4 else { return false }
        var bytes: [Int] = []
        for octeto in octetos {
            guard octeto.count <= 3, let valor = Int(octeto), valor <= 255 else { return false }
            bytes.append(valor)
        }
        let (a, b) = (bytes[0], bytes[1])
        if a == 0 || a == 10 || a == 127 { return false }              // esta red, privada, loopback
        if a == 100 && (64...127).contains(b) { return false }         // CGNAT 100.64/10
        if a == 169 && b == 254 { return false }                       // enlace local 169.254/16
        if a == 172 && (16...31).contains(b) { return false }          // privada 172.16/12
        if a == 192 && b == 168 { return false }                       // privada 192.168/16
        if a == 192 && b == 0 && bytes[2] == 2 { return false }        // documentación 192.0.2/24
        if a == 192 && b == 0 && bytes[2] == 0 { return false }        // reservada 192.0.0/24
        if a == 198 && b == 51 && bytes[2] == 100 { return false }     // documentación 198.51.100/24
        if a == 198 && (b == 18 || b == 19) { return false }           // benchmark 198.18/15
        if a == 203 && b == 0 && bytes[2] == 113 { return false }      // documentación 203.0.113/24
        if a >= 224 { return false }                                   // multicast y reservada
        return true
    }

    private static func esIPv6Publica(_ texto: String) -> Bool {
        var s = texto.lowercased()
        if let corte = s.firstIndex(of: "%") { s = String(s[..<corte]) }
        if s == ":" || s == "::" || s == "::1" { return false }        // sin dirección o loopback
        if s.hasPrefix("::ffff:") { return esIPv4Publica(String(s.dropFirst(7))) }
        let primero = s.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard primero.count <= 4, let grupo = UInt(primero, radix: 16) else { return false }
        if (0xFC00...0xFDFF).contains(grupo) { return false }          // ULA fc00::/7
        if (0xFE80...0xFEBF).contains(grupo) { return false }          // enlace local fe80::/10
        if grupo >= 0xFF00 { return false }                            // multicast ff00::/8
        return true
    }
}

// MARK: - Resolución de direcciones

/// Resuelve un host a sus direcciones. La producción usa DNS; las pruebas inyectan direcciones.
public protocol ResolucionInvestigadorX: Sendable {
    func ips(host: String) throws -> [String]
}

/// Resolución DNS con `getaddrinfo`. Un host que no resuelve es un error, no una lista vacía.
public struct ResolucionDNSInvestigadorX: ResolucionInvestigadorX {
    public init() {}

    public func ips(host: String) throws -> [String] {
        var puntero: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, nil, &puntero) == 0 else {
            throw ErrorInvestigadorX.hostSinResolver(host)
        }
        defer { freeaddrinfo(puntero) }
        var direcciones: [String] = []
        var actual = puntero
        while let info = actual {
            if let texto = Self.textoDe(info.pointee.ai_addr) { direcciones.append(texto) }
            actual = info.pointee.ai_next
        }
        return direcciones
    }

    private static func textoDe(_ addr: UnsafeMutablePointer<sockaddr>?) -> String? {
        guard let addr else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if addr.pointee.sa_family == sa_family_t(AF_INET) {
            return addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { ipv4 in
                guard let texto = inet_ntop(AF_INET, &ipv4.pointee.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) else {
                    return nil
                }
                return String(cString: texto)
            }
        }
        if addr.pointee.sa_family == sa_family_t(AF_INET6) {
            return addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { ipv6 in
                guard let texto = inet_ntop(AF_INET6, &ipv6.pointee.sin6_addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) else {
                    return nil
                }
                return String(cString: texto)
            }
        }
        return nil
    }
}

// MARK: - Transporte

/// Lo que devolvió una fuente: cuerpo, código HTTP y la URL final tras las redirecciones.
public struct RespuestaInvestigadorX: Sendable {
    public let datos: Data
    public let codigo: Int
    public let urlFinal: URL

    public init(datos: Data, codigo: Int, urlFinal: URL) {
        self.datos = datos
        self.codigo = codigo
        self.urlFinal = urlFinal
    }
}

/// Transporte de investigación: un GET de metadatos bajo la política de red. Solo lanza fallos de
/// transporte o de política; el código HTTP (incluido 404) vuelve como respuesta, no como error.
public protocol TransporteInvestigadorX: Sendable {
    func obtener(_ url: URL) async throws -> RespuestaInvestigadorX
}

/// Transporte de producción: sesión efímera sin cookies ni caché, redirecciones validadas salto a
/// salto (lista, IP pública y tope), direcciones públicas en la URL inicial, tope de tamaño cortado
/// mientras llega y plazos. El cuerpo se lee como dato; nunca se ejecuta ni se interpreta.
public struct TransporteRedInvestigadorX: TransporteInvestigadorX {
    private let sesion: URLSession
    private let resolucion: any ResolucionInvestigadorX

    public init(
        resolucion: any ResolucionInvestigadorX = ResolucionDNSInvestigadorX(),
        sesion: URLSession = TransporteRedInvestigadorX.sesionPorOmision()
    ) {
        self.resolucion = resolucion
        self.sesion = sesion
    }

    public static func sesionPorOmision() -> URLSession {
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.httpCookieStorage = nil
        configuracion.httpShouldSetCookies = false
        configuracion.httpCookieAcceptPolicy = .never
        configuracion.urlCache = nil
        configuracion.urlCredentialStorage = nil
        configuracion.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuracion.timeoutIntervalForRequest = PoliticaInvestigacionX.timeoutPeticion
        configuracion.timeoutIntervalForResource = PoliticaInvestigacionX.timeoutRecurso
        configuracion.waitsForConnectivity = false
        return URLSession(configuration: configuracion)
    }

    public func obtener(_ url: URL) async throws -> RespuestaInvestigadorX {
        try await Self.validar(url, resolucion: resolucion)
        var peticion = URLRequest(url: url)
        peticion.httpShouldHandleCookies = false
        peticion.setValue("application/json", forHTTPHeaderField: "Accept")
        let delegado = DelegadoInvestigacionX(resolucion: resolucion)
        let (datos, respuesta): (Data, URLResponse)
        do {
            (datos, respuesta) = try await sesion.data(for: peticion, delegate: delegado)
        } catch {
            if delegado.excedido { throw ErrorInvestigadorX.demasiadoGrande(url.absoluteString) }
            if delegado.rechazada { throw ErrorInvestigadorX.redireccionNoPermitida(url.absoluteString) }
            throw ErrorInvestigadorX.sinRespuesta(url.absoluteString)
        }
        guard let http = respuesta as? HTTPURLResponse else {
            throw ErrorInvestigadorX.sinRespuesta(url.absoluteString)
        }
        if (300..<400).contains(http.statusCode) || delegado.rechazada {
            throw ErrorInvestigadorX.redireccionNoPermitida(url.absoluteString)
        }
        guard let final = http.url, PoliticaInvestigacionX.permiteURL(final) else {
            throw ErrorInvestigadorX.redireccionNoPermitida(url.absoluteString)
        }
        // Red de seguridad del tope: el delegado corta la descarga en cuanto supera el tope, y esta
        // comprobación rechaza lo que llegue entero (p. ej. una entrega síncrona sin saltos de red).
        guard datos.count <= PoliticaInvestigacionX.maxBytes else {
            throw ErrorInvestigadorX.demasiadoGrande(url.absoluteString)
        }
        RegistroPrivacidad.compartido.registrar(host: final.host, bytes: datos.count)
        return RespuestaInvestigadorX(datos: datos, codigo: http.statusCode, urlFinal: final)
    }

    /// La URL se puede consultar y su host resuelve a direcciones públicas. Se comprueba antes de
    /// abrir conexión; cada salto de redirección se valida igual en el delegado.
    static func validar(_ url: URL, resolucion: any ResolucionInvestigadorX) async throws {
        guard PoliticaInvestigacionX.permiteURL(url), let host = url.host else {
            throw ErrorInvestigadorX.urlNoPermitida(url.absoluteString)
        }
        let direcciones = try resolucion.ips(host: host)
        guard !direcciones.isEmpty, direcciones.allSatisfy(PoliticaInvestigacionX.esIPPublica) else {
            throw ErrorInvestigadorX.ipNoPermitida(host, direcciones.first ?? "")
        }
    }
}

/// Valida cada redirección antes de seguirla (lista, IP pública y tope de saltos) y corta la descarga
/// cuando el cuerpo supera el tope, para que un cuerpo grande no se acumule entero. Quita cookies y
/// credenciales en cada salto; un salto no permitido corta la cadena.
final class DelegadoInvestigacionX: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let resolucion: any ResolucionInvestigadorX
    private let estado = Mutex((saltos: 0, rechazada: false, excedido: false))
    private let recibidos = Mutex(0)

    init(resolucion: any ResolucionInvestigadorX) { self.resolucion = resolucion }

    var rechazada: Bool { estado.withLock { $0.rechazada } }
    var excedido: Bool { estado.withLock { $0.excedido } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let permitida = estado.withLock { valor -> Bool in
            valor.saltos += 1
            guard let destino = request.url,
                  PoliticaInvestigacionX.permiteRedireccion(destino, saltos: valor.saltos),
                  let host = destino.host else { valor.rechazada = true; return false }
            let direcciones: [String]
            do { direcciones = try resolucion.ips(host: host) } catch { valor.rechazada = true; return false }
            let publica = !direcciones.isEmpty && direcciones.allSatisfy(PoliticaInvestigacionX.esIPPublica)
            if !publica { valor.rechazada = true }
            return publica
        }
        guard permitida else { completionHandler(nil); return }
        var siguiente = request
        siguiente.httpShouldHandleCookies = false
        siguiente.setValue(nil, forHTTPHeaderField: "Cookie")
        siguiente.setValue(nil, forHTTPHeaderField: "Authorization")
        completionHandler(siguiente)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let excede = recibidos.withLock { total -> Bool in
            total += data.count
            return total > PoliticaInvestigacionX.maxBytes
        }
        if excede {
            estado.withLock { $0.excedido = true }
            dataTask.cancel()
        }
    }
}

// MARK: - Datos de una fuente

/// Lo que una fuente contó sobre la entidad. Los campos ausentes quedan desconocidos, no inventados.
struct DatosFuenteX: Sendable {
    /// Identidad que la fuente confirma (`owner/repo` o identificador numérico).
    var identidad: String? = nil
    /// Licencia tal como la declara la fuente (SPDX o `NOASSERTION`).
    var licencia: String? = nil
    /// Tamaño en bytes, si la fuente lo da.
    var bytes: Int? = nil
    /// Última actividad o release, si la fuente la da.
    var ultimaActividad: Date? = nil
    /// Indicios de formato de archivo (`gguf`, `mlx`): formato declarado, no prueba de ejecución.
    var formatos: Set<String> = []
    /// Qué es, si la fuente lo dice: un LoRA se publica en el mismo sitio que un modelo.
    var tipo: TipoEntidadX? = nil
    var descripcion: String? = nil
    var estrellas: Int? = nil
    var lenguaje: String? = nil
    /// URL consultada: la cita de todo lo que esta fuente aportó.
    let fuenteURL: String
}

/// Resultado de consultar una fuente: los datos, las notas visibles, si se hizo la consulta y si falló
/// por red (fallo de transporte) frente a una respuesta definitiva (p. ej. HTTP 404).
struct ConsultaFuenteX: Sendable {
    var datos: DatosFuenteX?
    var notas: [String]
    var consultada: Bool
    var falloTransporte: Bool
}

/// Identidades candidatas por fuente, deducidas de la identidad canónica y de las URL de la entidad.
struct CandidatosX {
    var huggingface: [String] = []
    var github: [String] = []
    var civitai: [String] = []

    var vacios: Bool { huggingface.isEmpty && github.isEmpty && civitai.isEmpty }
}

// MARK: Artículos

/// Lo que un artículo aporta: título, fecha, URL canónica y resumen corto. Cada dato lleva su fuente
/// y su instante, como los demás fetchers. Nada se ejecuta: el texto se lee como dato.
public struct DatosArticuloX: Equatable, Sendable {
    public let titulo: DatoInvestigadoX
    public let fecha: DatoInvestigadoX
    public let urlCanonica: DatoInvestigadoX
    public let resumen: DatoInvestigadoX

    public init(titulo: DatoInvestigadoX, fecha: DatoInvestigadoX, urlCanonica: DatoInvestigadoX, resumen: DatoInvestigadoX) {
        self.titulo = titulo
        self.fecha = fecha
        self.urlCanonica = urlCanonica
        self.resumen = resumen
    }
}

/// Resultado de investigar o citar un artículo. Un artículo de la lista cerrada se consulta y se
/// extraen sus datos; uno fuera de la lista se cita por URL sin descargarlo.
public struct ResultadoArticuloX: Equatable, Sendable {
    /// URL de entrada: la consultada o la citada.
    public let url: String
    /// Datos extraídos; nil cuando el artículo se cita por URL sin descargar.
    public let datos: DatosArticuloX?
    /// true cuando el artículo está fuera de la lista y solo se cita por URL.
    public let citadaSinDescargar: Bool
    public let notas: [String]
    /// La fuente no llegó a contestar.
    public let sinRespuesta: Bool

    public init(url: String, datos: DatosArticuloX?, citadaSinDescargar: Bool, notas: [String], sinRespuesta: Bool = false) {
        self.url = url
        self.datos = datos
        self.citadaSinDescargar = citadaSinDescargar
        self.notas = notas
        self.sinRespuesta = sinRespuesta
    }
}

/// Fetcher de artículos: consulta un artículo de la lista cerrada y extrae título, fecha, URL canónica
/// y resumen corto; uno fuera de la lista se cita por URL sin descargarlo. Reutiliza el mismo
/// transporte, con los mismos límites de IP pública, redirecciones y tamaño. Determinista: no usa
/// ningún modelo y no ejecuta el contenido traído.
public struct InvestigadorArticulosX: Sendable {
    private let transporte: any TransporteInvestigadorX

    public init(transporte: any TransporteInvestigadorX) { self.transporte = transporte }

    public func investigar(_ url: URL, ahora: Date) async -> ResultadoArticuloX {
        guard PoliticaInvestigacionX.esArticulo(url) else {
            return ResultadoArticuloX(
                url: url.absoluteString, datos: nil, citadaSinDescargar: true,
                notas: [TextosZona02e.t("core.investigador-x.articulo-fuera-lista-cita-por-url")])
        }
        // arXiv solo se consulta el abstracto (abs/<id>); un enlace a otro formato (PDF) se cita sin descargarlo.
        if Self.esEnlaceArxivFueraDeAbstracto(url) {
            return ResultadoArticuloX(
                url: url.absoluteString, datos: nil, citadaSinDescargar: true,
                notas: [TextosZona02e.t("core.investigador-x.enlace-arxiv-no-es-abstracto-cita")])
        }
        let instante = InvestigadorX.instanteISO8601(ahora)
        do {
            let (respuesta, fuente) = try await Self.consultar(url, transporte: transporte)
            // Una respuesta que no es 200 no aporta datos: su cuerpo no se extrae como título.
            guard respuesta.codigo == 200 else {
                return ResultadoArticuloX(
                    url: url.absoluteString, datos: nil, citadaSinDescargar: false,
                    notas: [TextosZona02e.t("core.investigador-x.fuente-no-encontro-articulo-http", respuesta.codigo)],
                    sinRespuesta: !InvestigadorX.esDefinitivo(respuesta.codigo))
            }
            let texto = String(decoding: respuesta.datos, as: UTF8.self)
            let datos = Self.extraer(texto, fuente: fuente, instante: instante)
            return ResultadoArticuloX(url: url.absoluteString, datos: datos, citadaSinDescargar: false,
                                      notas: datos == nil ? [TextosZona02e.t("core.investigador-x.articulo-no-existe-fuente")] : [])
        } catch let error as ErrorInvestigadorX {
            return ResultadoArticuloX(
                url: url.absoluteString, datos: nil, citadaSinDescargar: false,
                notas: [TextosZona02e.t("core.investigador-x.no-pudo-consultar-articulo", InvestigadorX.motivoDe(error))],
                sinRespuesta: InvestigadorX.esPasajero(error))
        } catch {
            return ResultadoArticuloX(
                url: url.absoluteString, datos: nil, citadaSinDescargar: false,
                notas: [TextosZona02e.t("core.investigador-x.no-pudo-consultar-articulo", error.localizedDescription)])
        }
    }

    /// Construye la consulta: un abs de arXiv se lee por su API de metadatos (sin descargar el PDF);
    /// el resto de artículos se consulta tal cual. Devuelve la respuesta y la URL citada como fuente.
    static func consultar(_ url: URL, transporte: any TransporteInvestigadorX) async throws -> (RespuestaInvestigadorX, String) {
        if let identificador = identificadorArxiv(url) {
            let api = URL(string: "https://export.arxiv.org/api/query?id_list=\(identificador)")!
            return (try await transporte.obtener(api), api.absoluteString)
        }
        return (try await transporte.obtener(url), url.absoluteString)
    }

    /// Identificador de arXiv de una URL abs (`2401.12345` o el antiguo `hep-th/9901001`), seguro para la API.
    static func identificadorArxiv(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(), host == "arxiv.org" || host.hasSuffix(".arxiv.org") else { return nil }
        let partes = url.pathComponents.filter { $0 != "/" }
        guard partes.count >= 2, partes[0] == "abs" else { return nil }
        let identificador = partes.dropFirst().joined(separator: "/")
        return InvestigadorX.esIdSeguro(identificador) ? identificador : nil
    }

    /// Un enlace de arXiv que no es un abstracto (p. ej. un PDF) no se descarga: se cita por URL.
    static func esEnlaceArxivFueraDeAbstracto(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), host == "arxiv.org" || host.hasSuffix(".arxiv.org") else { return false }
        return identificadorArxiv(url) == nil
    }

    /// Extrae los datos según el formato de la fuente: el texto de arXiv es un feed Atom (su API de
    /// metadatos); el de Hugging Face es una página con metas. Lo ausente queda desconocido.
    static func extraer(_ texto: String, fuente: String, instante: String) -> DatosArticuloX? {
        if fuente.hasPrefix("https://export.arxiv.org") {
            return desdeAtom(texto, fuente: fuente, instante: instante)
        }
        return desdeMetasHTML(texto, fuente: fuente, instante: instante)
    }

    /// Lee la primera entrada del feed Atom de arXiv: título, fecha de publicación, identificador y
    /// resumen. Sin `<entry>` el artículo no existe en la fuente y no hay dato. Nada se ejecuta.
    static func desdeAtom(_ texto: String, fuente: String, instante: String) -> DatosArticuloX? {
        guard texto.range(of: "<entry") != nil else { return nil }
        func dato(_ etiqueta: String) -> DatoInvestigadoX {
            guard let valor = contenidoDeEntrada(texto, etiqueta), !valor.isEmpty else { return DatoInvestigadoX(instante: instante) }
            return DatoInvestigadoX(instante: instante, valor: valor, fuente: fuente)
        }
        let fecha = contenidoDeEntrada(texto, "published").flatMap(InvestigadorX.fechaISO8601).map(InvestigadorX.instanteISO8601)
        let resumen = contenidoDeEntrada(texto, "summary").map { resumenCorto($0) }
        return DatosArticuloX(
            titulo: dato("title"),
            fecha: fecha.map { DatoInvestigadoX(instante: instante, valor: $0, fuente: fuente) } ?? DatoInvestigadoX(instante: instante),
            urlCanonica: dato("id"),
            resumen: resumen.map { DatoInvestigadoX(instante: instante, valor: $0, fuente: fuente) } ?? DatoInvestigadoX(instante: instante)
        )
    }

    /// Lee las metas de la página de Hugging Face: título, descripción, fecha publicada y URL canónica.
    /// La lectura es de texto acotada; lo ausente queda desconocido y nada se ejecuta.
    static func desdeMetasHTML(_ texto: String, fuente: String, instante: String) -> DatosArticuloX {
        func dato(_ valor: String?) -> DatoInvestigadoX {
            guard let valor, !valor.isEmpty else { return DatoInvestigadoX(instante: instante) }
            return DatoInvestigadoX(instante: instante, valor: valor, fuente: fuente)
        }
        let fecha = valorDespuesDeMarca(texto, "property=\"article:published_time\"", "content")
            .flatMap(InvestigadorX.fechaISO8601).map(InvestigadorX.instanteISO8601)
        let resumen = valorDespuesDeMarca(texto, "name=\"description\"", "content").map { resumenCorto($0) }
        return DatosArticuloX(
            titulo: dato(contenidoEntre(texto, "<title>", "</title>")),
            fecha: dato(fecha),
            urlCanonica: dato(valorDespuesDeMarca(texto, "rel=\"canonical\"", "href")),
            resumen: dato(resumen)
        )
    }

    /// Contenido de la primera `<etiqueta>` dentro de la primera `<entry>` de un feed.
    static func contenidoDeEntrada(_ texto: String, _ etiqueta: String) -> String? {
        guard let inicio = texto.range(of: "<entry") else { return nil }
        let resto = texto[inicio.upperBound...]
        guard let fin = resto.range(of: "</entry>") else { return nil }
        return contenidoEntre(String(resto[resto.startIndex..<fin.lowerBound]), "<\(etiqueta)>", "</\(etiqueta)>")
    }

    /// Contenido entre las marcas `abre` y `cierra`, sin atributos (p. ej. el texto de `<title>`).
    static func contenidoEntre(_ texto: String, _ abre: String, _ cierra: String) -> String? {
        guard let inicio = texto.range(of: abre) else { return nil }
        let resto = texto[inicio.upperBound...]
        guard let fin = resto.range(of: cierra) else { return nil }
        return String(resto[resto.startIndex..<fin.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Valor de `atributo` buscado después de la marca `marca`, dentro de la misma etiqueta. Lectura de
    /// texto acotada; no interpreta el marcado más allá de la etiqueta.
    static func valorDespuesDeMarca(_ texto: String, _ marca: String, _ atributo: String) -> String? {
        guard let inicio = texto.range(of: marca) else { return nil }
        let resto = texto[inicio.upperBound...]
        guard let fin = resto.range(of: ">") else { return nil }
        let etiqueta = resto[resto.startIndex..<fin.lowerBound]
        return contenidoEntre(String(etiqueta), "\(atributo)=\"", "\"")
    }

    /// Resumen corto: el texto se colapsa a una línea y se recorta en un límite para que sea un dato
    /// manejable, no un volcado.
    static func resumenCorto(_ texto: String, maximo: Int = 300) -> String {
        let colapsado = texto.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard colapsado.count > maximo else { return colapsado }
        let corte = colapsado.index(colapsado.startIndex, offsetBy: maximo)
        guard let espacio = colapsado[colapsado.startIndex..<corte].lastIndex(of: " ") else {
            return String(colapsado[..<corte])
        }
        return String(colapsado[..<espacio])
    }
}

/// Resultado de investigar una entidad: la entidad con su ficha investigada, el estado de la
/// investigación, las notas tipadas y los artículos citados en sus fuentes. Las notas son datos que
/// se muestran al usuario, nunca órdenes.
public struct ResultadoInvestigacionX: Equatable, Sendable {
    public let entidad: EntidadX
    public let estado: EstadoInvestigacion
    public let notas: [String]
    /// Resultados de los artículos de la lista cerrada citados en las fuentes de la entidad.
    public let articulos: [ResultadoArticuloX]
    /// Alguna fuente no contestó: vale la pena volver a preguntar.
    public let sinRed: Bool

    public init(entidad: EntidadX, estado: EstadoInvestigacion, notas: [String], articulos: [ResultadoArticuloX] = [],
                sinRed: Bool = false) {
        self.entidad = entidad
        self.estado = estado
        self.notas = notas
        self.articulos = articulos
        self.sinRed = sinRed
    }
}

// MARK: - Investigador

/// Investiga una entidad contra las fuentes aprobadas y deriva su ficha. Determinista: no usa ningún
/// modelo, no ejecuta contenido y no provoca efectos más allá de leer metadatos de fuentes permitidas.
public struct InvestigadorX: Sendable {
    /// Días de actividad sin cambios para considerar desfasado lo investigado. El diseño no fija
    /// umbral; se documenta esta elección y se puede inyectar en las pruebas.
    public static let umbralVigenciaDias = 365

    private let transporte: any TransporteInvestigadorX
    private let umbralVigenciaDias: Int

    public init(transporte: any TransporteInvestigadorX, umbralVigenciaDias: Int = umbralVigenciaDias) {
        self.transporte = transporte
        self.umbralVigenciaDias = umbralVigenciaDias
    }

    /// Investiga una entidad: consulta cada fuente candidata, deriva la ficha y fija el estado.
    /// Las notas de las fuentes y las de la derivación se conservan juntas: ningún motivo se pierde.
    public func investigar(_ entidad: EntidadX, ahora: Date) async -> ResultadoInvestigacionX {
        let candidatos = Self.candidatos(entidad)
        var notasDeFuentes: [String] = []
        async let hf = Self.consultar(candidatos.huggingface, .huggingface, transporte)
        async let gh = Self.consultar(candidatos.github, .github, transporte)
        async let ci = Self.consultar(candidatos.civitai, .civitai, transporte)
        let resultados = await (hf, gh, ci)
        var datosFuentes: [DatosFuenteX] = []
        var fallosTransporte = 0
        for resultado in [resultados.0, resultados.1, resultados.2] {
            notasDeFuentes.append(contentsOf: resultado.notas)
            if resultado.falloTransporte { fallosTransporte += 1 }
            if let datos = resultado.datos { datosFuentes.append(datos) }
        }
        // Si alguna fuente consultada falló por red, la consulta queda incompleta y la identidad no se
        // confirma: los datos investigados antes se conservan (una respuesta aislada no los borra).
        let redCaida = fallosTransporte > 0
        let articulos = await Self.articulosDe(entidad, transporte: transporte, ahora: ahora)
        if entidad.tipo == .tecnica, let articulo = articulos.first {
            return Self.derivar(entidad, articulo: articulo)
        }
        let derivado = Self.derivar(entidad, fuentes: datosFuentes, ahora: ahora, umbral: umbralVigenciaDias, redCaida: redCaida)
        return ResultadoInvestigacionX(
            entidad: derivado.entidad, estado: derivado.estado,
            notas: notasDeFuentes + derivado.notas, articulos: articulos, sinRed: redCaida
        )
    }

    /// Comprueba en su fuente lo que una publicación enlaza. Lo que solo se nombra se deja como está: no hay
    /// ninguna dirección que comprobar. Tampoco se repite lo ya comprobado ni se llama a los sitios de `evitando`.
    /// `sinContestar` son los sitios que no contestaron, a los que conviene volver a preguntar más tarde.
    public func investigar(_ entidades: [EntidadX], evitando: Set<String> = [], ahora: Date) async
        -> (entidades: [EntidadX], sinContestar: Set<String>) {
        var investigadas: [EntidadX] = []
        var sinContestar = Set<String>()
        for entidad in entidades {
            guard let sitio = entidad.sitio, !entidad.comprobada, !evitando.contains(sitio), !sinContestar.contains(sitio) else {
                investigadas.append(entidad)
                continue
            }
            let resultado = await investigar(entidad, ahora: ahora)
            // Lo que publica la fuente también es ajeno: si no cumple los límites de la ficha, no entra en ella.
            investigadas.append(resultado.entidad.esValido ? resultado.entidad : entidad)
            if resultado.sinRed { sinContestar.insert(sitio) }
        }
        return (investigadas, sinContestar)
    }

    // MARK: Candidatos por fuente

    /// Identidades candidatas por fuente. Manda la dirección que enlaza la publicación: el mismo nombre en otro
    /// sitio puede ser otra cosa. Si no enlaza ningún repositorio se prueba la identidad canónica donde encaja.
    static func candidatos(_ entidad: EntidadX) -> CandidatosX {
        var candidatos = CandidatosX()
        for referencia in entidad.urlsFuente.lazy.compactMap(URL.init(string:)).compactMap(ExtractoraX.referencia)
        where referencia.tipo != .tecnica {
            switch referencia.url.host {
            case "huggingface.co": candidatos.huggingface.append(referencia.id)
            case "github.com": candidatos.github.append(referencia.id)
            default: candidatos.civitai.append(referencia.id)
            }
        }
        guard candidatos.vacios, entidad.tipo != .tecnica else { return candidatos }
        let identidad = entidad.canonicalId
        if identidad.contains("/"), esIdSeguro(identidad) {
            candidatos.huggingface.append(identidad)
            candidatos.github.append(identidad)
        } else if !identidad.isEmpty, identidad.allSatisfy({ $0.isNumber }) {
            candidatos.civitai.append(identidad)
        }
        return candidatos
    }

    /// Identidad segura para construir una URL de fuente: solo letras, dígitos, `.`, `-`, `_` y `/`,
    /// sin traversal ni esquema. Refleja la identidad que ya exige la ficha.
    static func esIdSeguro(_ texto: String) -> Bool {
        guard (1...128).contains(texto.count), !texto.contains(".."), !texto.contains(":") else { return false }
        return texto.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" || $0 == "/"
        }
    }

    // MARK: Consulta a una fuente

    /// La fuente dice que eso no existe o no es público. Un límite de peticiones o un fallo suyo no dicen nada:
    /// habrá que volver a preguntar. Hugging Face contesta 401 a un repositorio que no existe.
    static func esDefinitivo(_ codigo: Int) -> Bool { [401, 404, 410, 451].contains(codigo) }

    /// Volver a preguntar no cambia una respuesta desmedida, ilegible o que lleva a otro sitio.
    static func esPasajero(_ error: ErrorInvestigadorX) -> Bool {
        switch error {
        case .sinRespuesta, .hostSinResolver, .ipNoPermitida: true
        case .urlNoPermitida, .redireccionNoPermitida, .demasiadoGrande, .jsonIlegible: false
        }
    }

    /// Consulta la primera identidad candidata de una fuente. Devuelve los datos, las notas visibles y
    /// si la consulta se hizo y falló por red. Un 404 es una respuesta definitiva; un fallo de
    /// transporte (red o política) se marca aparte para no borrar datos investigados antes.
    static func consultar(
        _ identidades: [String], _ fuente: FuenteInvestigadaX, _ transporte: any TransporteInvestigadorX
    ) async -> ConsultaFuenteX {
        guard let identidad = identidades.first, esIdSeguro(identidad),
              let url = fuente.urlDe(identidad) else {
            return ConsultaFuenteX(datos: nil, notas: [], consultada: false, falloTransporte: false)
        }
        do {
            let respuesta = try await transporte.obtener(url)
            guard respuesta.codigo == 200 else {
                let motivo = respuesta.codigo == 404
                    ? TextosZona02e.t("core.investigador-x.fuente-no-encontro-http-404", identidad)
                    : TextosZona02e.t("core.investigador-x.fuente-respondio-http-para", respuesta.codigo, identidad)
                return ConsultaFuenteX(datos: nil, notas: [motivo], consultada: true, falloTransporte: !esDefinitivo(respuesta.codigo))
            }
            return ConsultaFuenteX(
                datos: try Self.parsear(respuesta.datos, fuente: fuente, url: respuesta.urlFinal),
                notas: [], consultada: true, falloTransporte: false)
        } catch let error as ErrorInvestigadorX {
            return ConsultaFuenteX(
                datos: nil, notas: [TextosZona02e.t("core.investigador-x.no-pudo-consultar", url.host ?? "", Self.motivoDe(error))],
                consultada: true, falloTransporte: esPasajero(error))
        } catch {
            return ConsultaFuenteX(
                datos: nil, notas: [TextosZona02e.t("core.investigador-x.no-pudo-consultar", url.host ?? "", error.localizedDescription)],
                consultada: true, falloTransporte: false)
        }
    }

    /// Investiga los artículos citados en las fuentes de la entidad. Los de la lista cerrada se
    /// consultan con el mismo transporte y sus límites; los demás no son artículos y se ignoran aquí.
    static func articulosDe(_ entidad: EntidadX, transporte: any TransporteInvestigadorX, ahora: Date) async -> [ResultadoArticuloX] {
        let fetcher = InvestigadorArticulosX(transporte: transporte)
        var resultados: [ResultadoArticuloX] = []
        for url in entidad.urlsFuente {
            guard let urlFuente = URL(string: url), PoliticaInvestigacionX.esArticulo(urlFuente) else { continue }
            resultados.append(await fetcher.investigar(urlFuente, ahora: ahora))
        }
        return resultados
    }

    enum FuenteInvestigadaX: String, Sendable {
        case huggingface
        case github
        case civitai

        func urlDe(_ identidad: String) -> URL? {
            switch self {
            case .huggingface: return URL(string: "https://huggingface.co/api/models/\(identidad)")
            case .github: return URL(string: "https://api.github.com/repos/\(identidad)")
            case .civitai: return URL(string: "https://civitai.com/api/v1/models/\(identidad)")
            }
        }
    }

    /// Lee el JSON de la fuente con los campos mínimos documentados. Lo que la fuente no da, queda
    /// desconocido. El texto se conserva como dato; nada se ejecuta ni se interpreta.
    static func parsear(_ datos: Data, fuente: FuenteInvestigadaX, url: URL) throws -> DatosFuenteX {
        guard let objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
            throw ErrorInvestigadorX.jsonIlegible(url.absoluteString)
        }
        var datosFuente = DatosFuenteX(fuenteURL: url.absoluteString)
        switch fuente {
        case .huggingface:
            datosFuente.identidad = objeto["id"] as? String
            if let modificado = objeto["lastModified"] as? String { datosFuente.ultimaActividad = fechaISO8601(modificado) }
            if let licencia = objeto["license"] as? String { datosFuente.licencia = normalizarLicencia(licencia) }
            if datosFuente.licencia == nil, let etiquetas = objeto["tags"] as? [String] {
                for etiqueta in etiquetas where etiqueta.lowercased().hasPrefix("license:") {
                    datosFuente.licencia = normalizarLicencia(String(etiqueta.dropFirst(8)))
                    break
                }
            }
            var formatos = Set<String>()
            if let etiquetas = objeto["tags"] as? [String],
               etiquetas.contains(where: { $0.lowercased() == "mlx" }) { formatos.insert("mlx") }
            if let etiquetas = (objeto["tags"] as? [String])?.map({ $0.lowercased() }) {
                let esAjuste = etiquetas.contains { ["lora", "peft"].contains($0) || $0.hasPrefix("base_model:adapter:") }
                    || datosFuente.identidad.map(ExtractoraX.diceLora) == true
                datosFuente.tipo = esAjuste ? .lora : .modelo
            }
            if let hermanos = objeto["siblings"] as? [[String: Any]] {
                for hermano in hermanos {
                    if let nombre = hermano["rfilename"] as? String, nombre.lowercased().hasSuffix(".gguf") {
                        formatos.insert("gguf")
                        break
                    }
                }
            }
            datosFuente.formatos = formatos
        case .github:
            datosFuente.identidad = objeto["full_name"] as? String
            if let licencia = (objeto["license"] as? [String: Any])?["spdx_id"] as? String {
                datosFuente.licencia = normalizarLicencia(licencia)
            }
            if let tamano = objeto["size"] as? Int { datosFuente.bytes = tamano * 1024 }
            if let texto = (objeto["description"] as? String).map(TextoAjenoX.limpio), !texto.isEmpty {
                datosFuente.descripcion = TextoAjenoX.recortado(texto, EntidadX.maximoDescripcion)
            }
            if let estrellas = objeto["stargazers_count"] as? Int, estrellas >= 0 { datosFuente.estrellas = estrellas }
            if let lenguaje = (objeto["language"] as? String).map(TextoAjenoX.limpio),
               (1...EntidadX.maximoLenguaje).contains(lenguaje.count) { datosFuente.lenguaje = lenguaje }
            if let actividad = objeto["pushed_at"] as? String { datosFuente.ultimaActividad = fechaISO8601(actividad) }
            if datosFuente.ultimaActividad == nil, let actualizado = objeto["updated_at"] as? String {
                datosFuente.ultimaActividad = fechaISO8601(actualizado)
            }
        case .civitai:
            if let identificador = objeto["id"] as? Int { datosFuente.identidad = String(identificador) }
            if let tipo = objeto["type"] as? String { datosFuente.tipo = ["LORA", "LoCon", "DoRA"].contains(tipo) ? .lora : .modelo }
            if let versiones = objeto["modelVersions"] as? [[String: Any]] {
                // Solo la versión más reciente aporta el tamaño: sumar todas duplica el modelo.
                // Se elige la de actividad más reciente; sin fechas, no hay dato.
                var ultima: Date?
                var elegida: [String: Any]?
                for candidata in versiones {
                    var fecha: Date?
                    for clave in ["updatedAt", "createdAt"] {
                        if let texto = candidata[clave] as? String, let valor = fechaISO8601(texto) {
                            fecha = max(fecha ?? valor, valor)
                        }
                    }
                    if let fecha, ultima == nil || fecha > ultima! { ultima = fecha; elegida = candidata }
                }
                var bytes = 0
                var formats = Set<String>()
                if let archivos = elegida?["files"] as? [[String: Any]] {
                    for archivo in archivos {
                        if let kb = archivo["sizeKBf"] as? Double { bytes += Int(kb * 1024) }
                        else if let kb = archivo["sizeKB"] as? Int { bytes += kb * 1024 }
                        if let nombre = archivo["name"] as? String, nombre.lowercased().hasSuffix(".gguf") {
                            formats.insert("gguf")
                        }
                    }
                }
                datosFuente.ultimaActividad = ultima
                if bytes > 0 { datosFuente.bytes = bytes }
                datosFuente.formatos = formats
            }
        }
        return datosFuente
    }

    /// La licencia se registra tal como la declara la fuente. `other` de Hugging Face se anota como
    /// `NOASSERTION`: una licencia no estándar no equivale a permiso, y esa lectura la hacen después
    /// los planes que firman el usuario.
    static func normalizarLicencia(_ texto: String) -> String? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return nil }
        // Lo que no cabe en la ficha no es el nombre de ninguna licencia.
        if limpio.lowercased() == "other" || limpio.count > EntidadX.maximoLicencia { return "NOASSERTION" }
        return limpio
    }

    // MARK: Derivación de la ficha

    /// Deriva la ficha y el estado a partir de lo que respondieron las fuentes. Cada dato cita su
    /// fuente y el instante de consulta; lo ausente queda desconocido. Si alguna fuente consultada cayó
    /// por red (`redCaida`), los datos investigados antes se conservan; un 404 sí los limpia.
    static func derivar(
        _ entidad: EntidadX, fuentes: [DatosFuenteX], ahora: Date, umbral: Int, redCaida: Bool = false
    ) -> ResultadoInvestigacionX {
        let instante = instanteISO8601(ahora)
        var notas: [String] = []

        // Solo cuentan las fuentes cuya identidad coincide con la canónica; las demás no contaminan. Si la publicación
        // enlaza la fuente, un nombre distinto es que el repositorio lo ha cambiado: el enlace sigue llevando a él.
        let validas = fuentes.filter { fuente in
            fuente.identidad.map { $0.lowercased() == entidad.canonicalId.lowercased() || (entidad.enlazada && EntidadX.esIdentidad($0)) } ?? false
        }
        guard let confirmacion = validas.first else {
            var fichaFinal = entidad.investigacion
            if !redCaida {
                fichaFinal.repositorio = DatoInvestigadoX(instante: instante)
                fichaFinal.licenciaSpdx = DatoInvestigadoX(instante: instante)
                fichaFinal.bytes = DatoBytesX()
            }
            var entidadSinFicha = entidad
            entidadSinFicha.investigacion = fichaFinal
            notas.append(TextosZona02e.t("core.investigador-x.identidad-no-confirmo-ninguna-fuente-consultada"))
            if redCaida {
                notas.append(TextosZona02e.t("core.investigador-x.alguna-fuente-no-pudo-consultar-por"))
            }
            return ResultadoInvestigacionX(entidad: entidadSinFicha, estado: .error, notas: notas)
        }

        // La ficha parte de la previa: los campos que ninguna fuente válida aporta conservan su valor.
        var ficha = entidad.investigacion
        ficha.repositorio = DatoInvestigadoX(instante: instante, valor: confirmacion.identidad ?? entidad.canonicalId, fuente: confirmacion.fuenteURL)

        let conLicencia = validas.first(where: { $0.licencia != nil })
        if let fuente = conLicencia?.fuenteURL, let valor = conLicencia?.licencia {
            ficha.licenciaSpdx = DatoInvestigadoX(instante: instante, valor: valor, fuente: fuente)
        } else if ficha.licenciaSpdx.valor == nil {
            notas.append(TextosZona02e.t("core.investigador-x.licencia-no-encontrada-fuentes"))
        }

        ficha.descripcion = validas.lazy.compactMap(\.descripcion).first ?? ficha.descripcion
        ficha.estrellas = validas.lazy.compactMap(\.estrellas).first ?? ficha.estrellas
        ficha.lenguaje = validas.lazy.compactMap(\.lenguaje).first ?? ficha.lenguaje

        let conBytes = validas.first(where: { $0.bytes != nil })
        if let fuente = conBytes?.fuenteURL, let valor = conBytes?.bytes {
            ficha.bytes = DatoBytesX(valor: valor, fuente: fuente)
        } else if ficha.bytes.valor == nil {
            notas.append(TextosZona02e.t("core.investigador-x.tamano-no-disponible-fuentes"))
        }

        // Vigencia: la actividad más reciente de las fuentes válidas frente al instante de consulta.
        let actividad = validas.compactMap { fuente -> (Date, String)? in
            guard let fecha = fuente.ultimaActividad else { return nil }
            return (fecha, fuente.fuenteURL)
        }.max(by: { $0.0 < $1.0 })
        if let (fecha, fuente) = actividad {
            let dias = Int(ahora.timeIntervalSince(fecha) / 86_400)
            let estadoVigencia = dias <= umbral ? EstadoVigenciaX.actual : .desfasado
            ficha.vigencia = VigenciaInvestigadaX(
                estado: estadoVigencia,
                evidencia: [EvidenciaX(texto: TextosZona02e.t("core.investigador-x.ultima-actividad", instanteISO8601(fecha)), url: fuente)]
            )
        } else if ficha.vigencia.estado == .incierto {
            notas.append(TextosZona02e.t("core.investigador-x.sin-fecha-actividad-vigencia-incierta"))
        }

        if validas.contains(where: { $0.formatos.contains("mlx") }) { ficha.appleSilicon.mlx = .si }
        if validas.contains(where: { $0.formatos.contains("gguf") }) { ficha.appleSilicon.llamaCpp = .si }

        var entidadInvestigada = entidad
        entidadInvestigada.investigacion = ficha
        // La fuente distingue un modelo de un ajuste; de un programa no dice nada.
        if entidad.tipo == .modelo || entidad.tipo == .lora {
            entidadInvestigada.tipo = validas.lazy.compactMap(\.tipo).first ?? entidad.tipo
        }

        // `NOASSERTION` no equivale a permiso: una licencia no estándar no deja la investigación completa.
        let completa = ficha.licenciaSpdx.valor != nil && ficha.licenciaSpdx.valor != "NOASSERTION" && ficha.vigencia.estado != .incierto
        let estado = completa ? EstadoInvestigacion.completa : .parcial
        return ResultadoInvestigacionX(entidad: entidadInvestigada, estado: estado, notas: notas)
    }

    /// Un artículo se comprueba por su título: con él, la publicación deja de enseñar solo un número.
    static func derivar(_ entidad: EntidadX, articulo: ResultadoArticuloX) -> ResultadoInvestigacionX {
        guard let titulo = articulo.datos?.titulo.valor.map(TextoAjenoX.limpio), !titulo.isEmpty else {
            return ResultadoInvestigacionX(entidad: entidad, estado: .error, notas: articulo.notas, articulos: [articulo],
                                           sinRed: articulo.sinRespuesta)
        }
        var investigada = entidad
        investigada.investigacion.repositorio = DatoInvestigadoX(
            instante: articulo.datos?.titulo.instante ?? entidad.investigacion.repositorio.instante,
            valor: entidad.canonicalId, fuente: articulo.datos?.titulo.fuente)
        investigada.nombre = TextoAjenoX.recortado(titulo.replacing(#/^Paper page - /#, with: ""), EntidadX.maximoNombre)
        return ResultadoInvestigacionX(entidad: investigada, estado: .completa, notas: articulo.notas, articulos: [articulo])
    }

    // MARK: Auxiliares

    static func fechaISO8601(_ texto: String) -> Date? {
        let formato = ISO8601DateFormatter()
        formato.formatOptions = [.withInternetDateTime]
        if let fecha = formato.date(from: texto) { return fecha }
        formato.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formato.date(from: texto)
    }

    static func instanteISO8601(_ fecha: Date) -> String {
        let formato = ISO8601DateFormatter()
        formato.formatOptions = [.withInternetDateTime]
        return formato.string(from: fecha)
    }

    static func motivoDe(_ error: ErrorInvestigadorX) -> String {
        switch error {
        case .urlNoPermitida: return TextosZona02e.t("core.investigador-x.url-no-es-permitida-esquema-puerto")
        case .ipNoPermitida: return TextosZona02e.t("core.investigador-x.host-resuelve-direccion-no-publica")
        case .hostSinResolver: return TextosZona02e.t("core.investigador-x.host-no-pudo-resolver")
        case .redireccionNoPermitida: return TextosZona02e.t("core.investigador-x.redireccion-no-es-permitida")
        case .demasiadoGrande: return TextosZona02e.t("core.investigador-x.respuesta-excede-tamano-maximo")
        case .sinRespuesta: return TextosZona02e.t("core.investigador-x.fuente-no-respondio")
        case .jsonIlegible: return TextosZona02e.t("core.investigador-x.datos-fuente-no-tienen-formato-valido")
        }
    }
}