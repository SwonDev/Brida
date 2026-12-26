//
//  ActualizacionBrida.swift — actualización de la app sin feed notarizado
//
//  La app comprueba si hay una versión nueva publicada en los releases del
//  proyecto. Una copia publicada la descarga y la instala sola cuando no molesta
//  (`AlmacenActualizacionBrida+Sola.swift`); con el interruptor apagado, avisa y
//  espera un clic. No hay
//  feed notarizado: cada publicación se verifica por la huella SHA-256 que
//  publica el propio release o por la firma Ed25519 del proyecto, y sin ninguna
//  de las dos la versión se rechaza. Con la clave pública del proyecto
//  configurada, la firma es obligatoria: la huella sola no basta.
//
//  El recorrido es: comprobar, leer las notas, aplazar, preparar (descargar,
//  verificar y dejar la copia nueva en una carpeta de preparación), promover
//  (sustituir la app instalada) y abrir la nueva, que confirma que funciona. Si
//  no supera alguna comprobación o no llega a abrirse, vuelve la anterior.
//
//  Ningún argumento de lanzamiento ni el modo captura instalan nada, salvo el
//  modo sin ventana que lanza la barra, que pasa por las mismas comprobaciones.
//

import AppKit
import CryptoKit
import Foundation
import GestorModelosCore
import Observation
import SwiftUI

// MARK: - Configuración

/// Origen de las publicaciones. El repositorio llega del paquete publicado o de lo que
/// escriba la persona; el código no trae ninguno y, sin él, la app no consulta nada.
nonisolated struct ConfiguracionActualizacionBrida: Sendable, Equatable {
    /// Repositorio del proyecto, con la forma «propietario/repositorio».
    var repositorio: String = ""
    /// Base de la API de publicaciones; por omisión, la de GitHub.
    var baseAPI: URL = ConfiguracionActualizacionBrida.baseAPIPorDefecto
    /// Clave pública Ed25519 del proyecto, en base64 (32 bytes). Vacía si el
    /// proyecto no firma sus publicaciones.
    var clavePublica: String = ""

    static let baseAPIPorDefecto = URL(string: "https://api.github.com")!

    var estaConfigurada: Bool {
        ConfiguracionActualizacionBrida.repositorioValido(repositorio)
    }

    /// Con una clave se comprueba quién firma la versión. Sin ella, la suma solo dice que llegó entera: no basta para
    /// instalarla sin que nadie lo decida.
    var compruebaElOrigen: Bool {
        Data(base64Encoded: clavePublica.trimmingCharacters(in: .whitespacesAndNewlines))?.count == 32
    }

    /// Repositorio con la forma exacta, sin rutas, sin «..» y sin más de un separador.
    static func repositorioValido(_ texto: String) -> Bool {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty, !limpio.contains(".."), !limpio.hasPrefix("/"),
              !limpio.hasPrefix("~"), !limpio.contains("\\") else { return false }
        let partes = limpio.split(separator: "/", omittingEmptySubsequences: false)
        guard partes.count == 2 else { return false }
        return partes.allSatisfy { parte in
            !parte.isEmpty && parte.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
        }
    }

    /// Dirección del último release publicado.
    func urlUltimoRelease() -> URL? {
        guard ConfiguracionActualizacionBrida.repositorioValido(repositorio) else { return nil }
        return baseAPI
            .appendingPathComponent("repos")
            .appendingPathComponent(repositorio)
            .appendingPathComponent("releases")
            .appendingPathComponent("latest")
    }
}

/// Destinos admitidos: HTTPS siempre y HTTP solo en el propio equipo, que es lo
/// que usa el servidor local de las pruebas. Cualquier otro destino se rechaza.
nonisolated enum PoliticaURLActualizacion {
    static func admitida(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil,
              !url.absoluteString.contains("\\"),
              let esquema = url.scheme?.lowercased() else { return false }
        if esquema == "https" { return true }
        guard esquema == "http", let host = url.host?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "::1"].contains(host)
    }
}

// MARK: - Versión comparable

/// Versión de la app tal y como la publica un release: «1.2.0», «v1.2» o
/// «1.3.0-beta». Una versión con sufijo es anterior a la misma sin sufijo.
nonisolated struct VersionBridaComparable: Sendable, Equatable, Comparable, CustomStringConvertible {
    let componentes: [Int]
    let sufijo: String?

    var description: String {
        let base = componentes.map(String.init).joined(separator: ".")
        guard let sufijo else { return base }
        return base + "-" + sufijo
    }

    init?(_ texto: String) {
        var limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return nil }
        if let primero = limpio.first, primero == "v" || primero == "V" { limpio.removeFirst() }
        if let mas = limpio.firstIndex(of: "+") { limpio = String(limpio[..<mas]) }
        let partes = limpio.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numeros = partes[0].split(separator: ".", omittingEmptySubsequences: false)
        guard !numeros.isEmpty, numeros.count <= 6 else { return nil }
        var componentes: [Int] = []
        for numero in numeros {
            guard numero.allSatisfy(\.isNumber), let valor = Int(numero), valor >= 0 else { return nil }
            componentes.append(valor)
        }
        self.componentes = componentes
        if partes.count > 1 {
            let sufijo = partes[1].trimmingCharacters(in: .whitespaces)
            self.sufijo = sufijo.isEmpty ? nil : sufijo
        } else {
            self.sufijo = nil
        }
    }

    /// «1.4» y «1.4.0» son la misma versión: la igualdad compara componente a
    /// componente, igual que el orden.
    static func == (izquierda: Self, derecha: Self) -> Bool {
        let total = max(izquierda.componentes.count, derecha.componentes.count)
        for indice in 0..<total {
            let a = indice < izquierda.componentes.count ? izquierda.componentes[indice] : 0
            let b = indice < derecha.componentes.count ? derecha.componentes[indice] : 0
            if a != b { return false }
        }
        return izquierda.sufijo == derecha.sufijo
    }

    static func < (izquierda: Self, derecha: Self) -> Bool {
        let total = max(izquierda.componentes.count, derecha.componentes.count)
        for indice in 0..<total {
            let a = indice < izquierda.componentes.count ? izquierda.componentes[indice] : 0
            let b = indice < derecha.componentes.count ? derecha.componentes[indice] : 0
            if a != b { return a < b }
        }
        switch (izquierda.sufijo, derecha.sufijo) {
        case (nil, nil): return false
        case (nil, .some): return false
        case (.some, nil): return true
        case let (.some(a), .some(b)): return Self.sufijoMenor(a, b)
        }
    }

    /// Compara identificadores separados por punto; los tramos numéricos van como
    /// enteros y sin locale, así que `beta.9` es anterior a `beta.10`.
    static func sufijoMenor(_ izquierda: String, _ derecha: String) -> Bool {
        let a = izquierda.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        let b = derecha.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        for indice in 0..<max(a.count, b.count) {
            let x = indice < a.count ? String(a[indice]) : ""
            let y = indice < b.count ? String(b[indice]) : ""
            if x == y { continue }
            if x.isEmpty { return true }
            if y.isEmpty { return false }
            if let nx = Int(x), let ny = Int(y) { return nx < ny }
            if Int(x) != nil { return true }
            if Int(y) != nil { return false }
            return x < y
        }
        return false
    }
}
// MARK: - Publicación

/// Un archivo adjunto a una publicación.
nonisolated struct RecursoReleaseBrida: Sendable, Equatable, Identifiable {
    var id: String { nombre }
    let nombre: String
    let url: URL
    let tamano: Int?
    /// Huella SHA-256 que publica el propio release, en minúsculas y sin prefijo.
    let huellaPublicada: String?
}

/// Una publicación del proyecto, tal y como la describe la API de releases.
nonisolated struct ReleaseBrida: Sendable, Equatable {
    let etiqueta: String
    let nombre: String?
    let notas: String
    let publicada: Date?
    let recursos: [RecursoReleaseBrida]

    var version: VersionBridaComparable? { VersionBridaComparable(etiqueta) }

    /// El paquete que instala el actualizador, por su nombre exacto: una publicación puede llevar otros comprimidos.
    var recursoInstalable: RecursoReleaseBrida? {
        guard let version else { return nil }
        return recursos.first { $0.nombre == "Brida-\(version).zip" }
    }

    /// Título que se muestra: el nombre de la publicación o su etiqueta.
    var titulo: String {
        let limpio = nombre?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return limpio.isEmpty ? etiqueta : limpio
    }
}

/// Forma real de la respuesta de la API de releases.
private nonisolated struct RespuestaReleaseGitHub: Decodable {
    let etiqueta: String
    let nombre: String?
    let notas: String
    let publicada: String?
    let recursos: [RecursoGitHub]

    struct RecursoGitHub: Decodable {
        let nombre: String
        let urlDescarga: String
        let tamano: Int?
        let huella: String?

        enum CodingKeys: String, CodingKey {
            case nombre = "name"
            case urlDescarga = "browser_download_url"
            case tamano = "size"
            case huella = "digest"
        }
    }

    enum CodingKeys: String, CodingKey {
        case etiqueta = "tag_name"
        case nombre = "name"
        case notas = "body"
        case publicada = "published_at"
        case recursos = "assets"
    }

    init(from decoder: Decoder) throws {
        let contenedor = try decoder.container(keyedBy: CodingKeys.self)
        etiqueta = try contenedor.decode(String.self, forKey: .etiqueta)
        nombre = try contenedor.decodeIfPresent(String.self, forKey: .nombre)
        notas = try contenedor.decodeIfPresent(String.self, forKey: .notas) ?? ""
        publicada = try contenedor.decodeIfPresent(String.self, forKey: .publicada)
        recursos = try contenedor.decodeIfPresent([RecursoGitHub].self, forKey: .recursos) ?? []
    }

    func modelo() -> ReleaseBrida {
        let formateador = ISO8601DateFormatter()
        let fecha = publicada.flatMap { formateador.date(from: $0) }
        let adjuntos = recursos.compactMap { recurso -> RecursoReleaseBrida? in
            guard let url = URL(string: recurso.urlDescarga) else { return nil }
            return RecursoReleaseBrida(
                nombre: recurso.nombre,
                url: url,
                tamano: recurso.tamano,
                huellaPublicada: recurso.huella.flatMap(VerificadorReleaseBrida.huellaPublicada))
        }
        return ReleaseBrida(etiqueta: etiqueta, nombre: nombre, notas: notas,
                            publicada: fecha, recursos: adjuntos)
    }
}

// MARK: - Errores

nonisolated enum ErrorActualizacionBrida: Sendable, Equatable, LocalizedError {
    case sinConfigurar
    case sinPublicaciones
    case repositorioInvalido
    case destinoNoAdmitido
    case respuestaInvalida
    case sinPaqueteInstalable
    case sinVerificacion
    case huellaNoCoincide
    case firmaAusente
    case firmaInvalida
    case descargaFallida
    case paqueteInvalido(String)
    case versionNoNueva
    case firmaPaqueteInvalida
    case autocomprobacionFallida
    case promocionFallida
    case promocionEnCurso
    case firmaDeOtroOrigen
    /// La copia preparada ya no es la que se verificó.
    case copiaCambiada
    case sinEspacio
    /// Ya se instaló una vez y no llegó a abrirse en este Mac.
    case versionRetirada(String)
    /// Brida se abrió desde el dmg o desde una carpeta donde no puede sustituirse.
    case ubicacionNoActualizable
    /// macOS impidió el intercambio aunque la carpeta admite cambios.
    case permisoDeApps
    /// La nueva falló ya instalada y volvió la anterior; lleva el motivo.
    case revertida(String)
    /// La nueva falló y la anterior no pudo volver a su sitio; lleva la ruta donde está.
    case restauracionFallida(String)
    case accionNoDisponibleEnCaptura

    var errorDescription: String? {
        switch self {
        case .sinConfigurar:
            return TextosZona02a.t("actualizacion.error.sin-configurar")
        case .sinPublicaciones:
            return TextosZona02a.t("actualizacion.error.sin-publicaciones")
        case .repositorioInvalido:
            return TextosZona02a.t("actualizacion.error.repositorio-invalido")
        case .destinoNoAdmitido:
            return TextosZona02a.t("actualizacion.error.destino-no-admitido")
        case .respuestaInvalida:
            return TextosZona02a.t("actualizacion.error.respuesta-invalida")
        case .sinPaqueteInstalable:
            return TextosZona02a.t("actualizacion.error.sin-paquete")
        case .sinVerificacion:
            return TextosZona02a.t("actualizacion.error.sin-verificacion")
        case .huellaNoCoincide:
            return TextosZona02a.t("actualizacion.error.huella-no-coincide")
        case .firmaAusente:
            return TextosZona02a.t("actualizacion.error.firma-ausente")
        case .firmaInvalida:
            return TextosZona02a.t("actualizacion.error.firma-invalida")
        case .descargaFallida:
            return TextosZona02a.t("actualizacion.error.descarga-fallida")
        case .paqueteInvalido(let motivo):
            return TextosZona02a.t("actualizacion.error.paquete-invalido", motivo)
        case .versionNoNueva:
            return TextosZona02a.t("actualizacion.error.version-no-nueva")
        case .firmaPaqueteInvalida:
            return TextosZona02a.t("actualizacion.error.firma-paquete")
        case .autocomprobacionFallida:
            return TextosZona02a.t("actualizacion.error.autocomprobacion")
        case .promocionFallida:
            return TextosZona02a.t("actualizacion.error.promocion")
        case .promocionEnCurso:
            return TextosZona02a.t("actualizacion.error.promocion-en-curso")
        case .firmaDeOtroOrigen:
            return TextosZona02a.t("actualizacion.error.firma-otro-origen")
        case .copiaCambiada:
            return TextosZona02a.t("actualizacion.error.copia-cambiada")
        case .sinEspacio:
            return TextosZona02a.t("actualizacion.error.sin-espacio")
        case .versionRetirada(let version):
            return TextosZona02a.t("actualizacion.error.version-retirada", version)
        case .ubicacionNoActualizable:
            return TextosZona02a.t("actualizacion.error.ubicacion")
        case .permisoDeApps:
            return TextosZona02a.t("actualizacion.error.permiso-apps")
        case .revertida(let motivo):
            return TextosZona02a.t("actualizacion.error.revertida", motivo)
        case .restauracionFallida(let ruta):
            return TextosZona02a.t("actualizacion.error.restauracion", ruta)
        case .accionNoDisponibleEnCaptura:
            return TextosZona02a.t("actualizacion.error.en-captura")
        }
    }
}

// MARK: - Verificación

/// Cómo se verificó una publicación. Sin una de estas dos, no hay preparación.
nonisolated enum VerificacionReleaseBrida: Sendable, Equatable {
    case huellaPublicada
    case firmaPropia

    var descripcion: String {
        switch self {
        case .huellaPublicada: return TextosZona02a.t("actualizacion.verificacion.huella")
        case .firmaPropia: return TextosZona02a.t("actualizacion.verificacion.firma")
        }
    }
}

nonisolated enum VerificadorReleaseBrida {
    /// SHA-256 de un archivo, en minúsculas y sin prefijo.
    static func huella(archivo: URL) throws -> String {
        let manejador = try FileHandle(forReadingFrom: archivo)
        defer { try? manejador.close() }
        var resumen = SHA256()
        while true {
            let trozo = try manejador.read(upToCount: 1 << 20) ?? Data()
            if trozo.isEmpty { break }
            resumen.update(data: trozo)
        }
        return resumen.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// La firma del proyecto se calcula sobre la huella del paquete, así que
    /// verificar no obliga a cargar el archivo entero en memoria.
    static func firmaValida(huella: String, firma: Data, clavePublica: String) -> Bool {
        let limpia = clavePublica.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let clave = Data(base64Encoded: limpia), clave.count == 32,
              let publica = try? Curve25519.Signing.PublicKey(rawRepresentation: clave) else {
            return false
        }
        return publica.isValidSignature(firma, for: Data(huella.utf8))
    }

    /// Firma en base64 o en hexadecimal; 64 bytes exactos.
    static func datosDeFirma(_ texto: String) -> Data? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return nil }
        if let datos = Data(base64Encoded: limpio), datos.count == 64 { return datos }
        guard limpio.count == 128, limpio.allSatisfy(\.isHexDigit) else { return nil }
        var datos = Data(capacity: 64)
        var indice = limpio.startIndex
        while indice < limpio.endIndex {
            let siguiente = limpio.index(indice, offsetBy: 2)
            guard let byte = UInt8(limpio[indice..<siguiente], radix: 16) else { return nil }
            datos.append(byte)
            indice = siguiente
        }
        return datos
    }

    /// Huella publicada: admite «sha256:hex», un hex suelto o una línea
    /// «hex  nombre» de un archivo de sumas.
    static func huellaPublicada(_ texto: String) -> String? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !limpio.isEmpty else { return nil }
        let primerToken = limpio.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let sinPrefijo = primerToken.hasPrefix("sha256:") ? String(primerToken.dropFirst(7)) : primerToken
        guard sinPrefijo.count == 64, sinPrefijo.allSatisfy(\.isHexDigit) else { return nil }
        return sinPrefijo
    }

    /// Huella de un archivo concreto en una lista de sumas («hex  nombre», una por línea).
    /// Sin una línea con ese nombre no hay huella: la de otro archivo no vale.
    static func huella(de archivo: String, enSumas texto: String) -> String? {
        for linea in texto.split(whereSeparator: \.isNewline) {
            let partes = linea.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard partes.count == 2 else { continue }
            var nombre = partes[1].trimmingCharacters(in: .whitespaces)
            // `shasum -b` antepone un asterisco al nombre.
            if nombre.hasPrefix("*") { nombre.removeFirst() }
            if nombre == archivo { return huellaPublicada(String(partes[0])) }
        }
        return nil
    }
}

// MARK: - Cliente de publicaciones

/// Cliente real contra la API de releases. Es el único punto que toca la red.
nonisolated final class ClienteReleasesGitHub: ProveedorRelease, @unchecked Sendable {
    private let sesion: URLSession

    private static let sesionCompartida = URLSession(
        configuration: .default, delegate: DelegadoRedirecciones(), delegateQueue: nil)

    init(sesion: URLSession? = nil) {
        self.sesion = sesion ?? Self.sesionCompartida
    }

    func ultimoRelease(_ configuracion: ConfiguracionActualizacionBrida) async throws -> ReleaseBrida {
        guard let url = configuracion.urlUltimoRelease() else {
            throw configuracion.estaConfigurada
                ? ErrorActualizacionBrida.repositorioInvalido
                : ErrorActualizacionBrida.sinConfigurar
        }
        guard PoliticaURLActualizacion.admitida(url) else {
            throw ErrorActualizacionBrida.destinoNoAdmitido
        }
        var peticion = URLRequest(url: url)
        peticion.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        peticion.setValue("Brida", forHTTPHeaderField: "User-Agent")
        peticion.timeoutInterval = 20
        let (datos, respuesta) = try await sesion.data(for: peticion)
        if (respuesta as? HTTPURLResponse)?.statusCode == 404 {
            throw ErrorActualizacionBrida.sinPublicaciones
        }
        try Self.exigirExito(respuesta)
        guard let dto = try? JSONDecoder().decode(RespuestaReleaseGitHub.self, from: datos) else {
            throw ErrorActualizacionBrida.respuestaInvalida
        }
        return dto.modelo()
    }

    func datos(_ url: URL) async throws -> Data {
        guard PoliticaURLActualizacion.admitida(url) else {
            throw ErrorActualizacionBrida.destinoNoAdmitido
        }
        var peticion = URLRequest(url: url)
        peticion.timeoutInterval = 60
        let (datos, respuesta) = try await sesion.data(for: peticion)
        if (respuesta as? HTTPURLResponse)?.statusCode == 404 { throw ErrorActualizacionBrida.sinPublicaciones }
        try Self.exigirExito(respuesta)
        return datos
    }

    func descargar(_ url: URL, a destino: URL) async throws {
        try await descargar(url, a: destino, tamano: nil, enSegundoPlano: false)
    }

    func descargar(_ url: URL, a destino: URL, tamano: Int?, enSegundoPlano: Bool) async throws {
        guard PoliticaURLActualizacion.admitida(url) else {
            throw ErrorActualizacionBrida.destinoNoAdmitido
        }
        try await DescargaReanudable(sesion: sesion, url: url, destino: destino, tamano: tamano,
                                     enSegundoPlano: enSegundoPlano).descargar()
    }

    private static func exigirExito(_ respuesta: URLResponse) throws {
        guard let http = respuesta as? HTTPURLResponse else {
            throw ErrorActualizacionBrida.respuestaInvalida
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ErrorActualizacionBrida.descargaFallida
        }
    }
}

/// La política de destinos también se aplica a las redirecciones: una respuesta
/// que redirige a un destino no admitido se corta y se trata como un fallo.
private final class DelegadoRedirecciones: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, PoliticaURLActualizacion.admitida(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

// MARK: - Utilidades de disco y de proceso

nonisolated enum UtilidadesActualizacionBrida {
    /// Marca de tiempo en UTC para nombrar copias sin sobrescribir nada.
    static func marcaTiempo() -> String {
        let formateador = DateFormatter()
        formateador.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        formateador.timeZone = TimeZone(secondsFromGMT: 0)
        formateador.locale = Locale(identifier: "en_US_POSIX")
        return formateador.string(from: Date())
    }

    /// Ruta libre: si la base ya existe, se añade un sufijo numérico. Nunca se
    /// sobrescribe ni se borra lo que hubiera.
    static func rutaUnica(_ base: URL) -> URL {
        var candidata = base
        var indice = 2
        let gestor = FileManager.default
        while gestor.fileExists(atPath: candidata.path) {
            candidata = base.deletingLastPathComponent()
                .appendingPathComponent(base.lastPathComponent + "-\(indice)")
            indice += 1
        }
        return candidata
    }

    /// Nombre de carpeta seguro a partir de la etiqueta de la publicación.
    static func carpetaDe(_ etiqueta: String) -> String {
        let limpio = etiqueta.map { caracter -> Character in
            caracter.isLetter || caracter.isNumber || "._-".contains(caracter) ? caracter : "-"
        }
        let resultado = String(limpio)
        // Un nombre formado solo por puntos («.» o «..») saldría de la carpeta.
        if resultado.isEmpty || resultado.allSatisfy({ $0 == "." }) { return "version" }
        return resultado
    }
}

nonisolated enum EjecutorProcesoBrida {
    struct Resultado: Sendable, Equatable {
        let codigo: Int32
        let salida: String
    }

    /// Ejecuta un proceso con tiempo máximo y devuelve su código y su salida.
    /// La salida va a un archivo temporal propio que se borra al terminar.
    static func ejecutar(_ ruta: String, argumentos: [String],
                         entorno: [String: String]? = nil,
                         tiempoMaximo: TimeInterval = 60) throws -> Resultado {
        let gestor = FileManager.default
        let registro = TemporalesActualizacion.registroDeProceso(en: gestor.temporaryDirectory)
        guard gestor.createFile(atPath: registro.path, contents: nil) else {
            throw ErrorActualizacionBrida.paqueteInvalido(TextosZona02a.t("actualizacion.error.registro-proceso"))
        }
        defer { try? gestor.removeItem(at: registro) }
        let manejador = try FileHandle(forWritingTo: registro)
        defer { try? manejador.close() }

        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: ruta)
        proceso.arguments = argumentos
        if let entorno { proceso.environment = entorno }
        proceso.standardOutput = manejador
        proceso.standardError = manejador
        try proceso.run()

        let limite = Date().addingTimeInterval(tiempoMaximo)
        while proceso.isRunning && Date() < limite {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proceso.isRunning {
            proceso.terminate()
            Thread.sleep(forTimeInterval: 0.5)
            if proceso.isRunning { kill(proceso.processIdentifier, SIGKILL) }
        }
        proceso.waitUntilExit()
        let texto = (try? String(contentsOf: registro, encoding: .utf8)) ?? ""
        return Resultado(codigo: proceso.terminationStatus, salida: texto)
    }
}

// MARK: - Preparación (descarga, verificación y copia lista)

/// Copia nueva ya verificada y lista para promover.
nonisolated struct PreparacionBrida: Sendable, Equatable {
    let release: ReleaseBrida
    let ruta: URL
    /// Huella del código de la copia recién extraída; al instalar tiene que seguir siendo la misma.
    let huella: String
    let verificaciones: [VerificacionReleaseBrida]
}

/// Descarga el paquete de una publicación, lo verifica y lo deja descomprimido
/// en la carpeta de preparación. No toca la app instalada.
nonisolated struct PreparadorVersionBrida: Sendable {
    let cliente: any ProveedorRelease
    /// Carpeta propia de la app para descargas y copias preparadas.
    let raiz: URL
    let identificadorEsperado: String

    /// `@concurrent`: la huella del paquete y `ditto` tardan, y en el hilo principal congelarían la ventana.
    @concurrent
    func preparar(release: ReleaseBrida, configuracion: ConfiguracionActualizacionBrida,
                  versionInstalada: VersionBridaComparable?, enSegundoPlano: Bool = false) async throws -> PreparacionBrida {
        guard let versionPublicada = release.version else {
            throw ErrorActualizacionBrida.respuestaInvalida
        }
        // Sin saber qué versión hay instalada no se puede descartar que esta sea anterior.
        guard let versionInstalada, versionPublicada > versionInstalada else {
            throw ErrorActualizacionBrida.versionNoNueva
        }
        guard let recurso = release.recursoInstalable else {
            throw ErrorActualizacionBrida.sinPaqueteInstalable
        }

        let gestor = FileManager.default
        let carpeta = UtilidadesActualizacionBrida.carpetaDe(release.etiqueta)
        soloLaVersion(carpeta)
        // El nombre local sale del que publica el release, así que se sanea: no
        // puede contener separadores ni subir de carpeta.
        let archivo = raiz.appendingPathComponent("descargas", isDirectory: true)
            .appendingPathComponent(carpeta, isDirectory: true)
            .appendingPathComponent(UtilidadesActualizacionBrida.carpetaDe(recurso.nombre))
        var publicada = recurso.huellaPublicada
        if publicada == nil {
            publicada = try await huellaAdjunta(recurso)
        }
        let huella = try await descargada(archivo, recurso: recurso, huella: publicada, enSegundoPlano: enSegundoPlano)
        var verificaciones: [VerificacionReleaseBrida] = []
        // Lo que no pasa una comprobación no sirve para seguir otro día: la próxima vez se descarga entero. Si solo ha fallado la
        // red al pedir la firma, el paquete sigue ahí y la próxima vez falta solo la firma.
        var conservar = false
        defer { if !conservar { TemporalesActualizacion.borrar(archivo) } }

        // Todo lo que la publicación ofrece tiene que pasar. Sin clave pública, la
        // huella publicada es la verificación. Con clave pública, la firma del
        // proyecto es obligatoria: la huella la publica quien sube el release y no
        // puede sustituir a la firma.
        if let publicada {
            guard publicada == huella else { throw ErrorActualizacionBrida.huellaNoCoincide }
            verificaciones.append(.huellaPublicada)
        }
        let clave = configuracion.clavePublica.trimmingCharacters(in: .whitespacesAndNewlines)
        if clave.isEmpty {
            guard !verificaciones.isEmpty else { throw ErrorActualizacionBrida.sinVerificacion }
        } else {
            conservar = true
            let texto = try await textoAdjunto(recurso.nombre + ".sig", junto: recurso)
            conservar = false
            guard let texto, let firma = VerificadorReleaseBrida.datosDeFirma(texto) else {
                throw ErrorActualizacionBrida.firmaAusente
            }
            guard VerificadorReleaseBrida.firmaValida(huella: huella, firma: firma, clavePublica: clave) else {
                throw ErrorActualizacionBrida.firmaInvalida
            }
            verificaciones.append(.firmaPropia)
        }

        let destino = raiz.appendingPathComponent("preparacion", isDirectory: true)
            .appendingPathComponent(carpeta, isDirectory: true)
        try gestor.createDirectory(at: destino, withIntermediateDirectories: true)
        let descompresion = try EjecutorProcesoBrida.ejecutar(
            "/usr/bin/ditto", argumentos: ["-x", "-k", archivo.path, destino.path], tiempoMaximo: 600)
        guard descompresion.codigo == 0 else {
            TemporalesActualizacion.borrar(destino)
            throw descompresion.salida.contains("No space left")
                ? ErrorActualizacionBrida.sinEspacio
                : .paqueteInvalido(TextosZona02a.t("actualizacion.error.descomprimir"))
        }
        // Entre leer la huella y extraer se consulta la red: lo extraído tiene que venir del mismo archivo.
        guard try VerificadorReleaseBrida.huella(archivo: archivo) == huella else {
            throw ErrorActualizacionBrida.copiaCambiada
        }

        let app = try localizarApp(en: destino)
        try validar(app: app, versionPublicada: versionPublicada)
        guard let huellaApp = PromotorVersionBrida.huella(de: app) else {
            throw ErrorActualizacionBrida.firmaPaqueteInvalida
        }
        conservar = true
        return PreparacionBrida(release: release, ruta: app, huella: huellaApp, verificaciones: verificaciones)
    }

    /// La huella del paquete, descargado ahora o entero de una vez anterior. Lo que se quedó a medias sigue donde estaba.
    private func descargada(_ archivo: URL, recurso: RecursoReleaseBrida, huella publicada: String?,
                            enSegundoPlano: Bool) async throws -> String {
        if let publicada, FileManager.default.fileExists(atPath: archivo.path),
           try VerificadorReleaseBrida.huella(archivo: archivo) == publicada {
            return publicada
        }
        do {
            try await cliente.descargar(recurso.url, a: archivo, tamano: recurso.tamano, enSegundoPlano: enSegundoPlano)
        } catch let error as ErrorActualizacionBrida {
            throw error
        } catch {
            throw ErrorActualizacionBrida.descargaFallida
        }
        return try VerificadorReleaseBrida.huella(archivo: archivo)
    }

    /// Deja solo lo descargado de esa versión, y nada extraído: lo que se instala sale siempre del paquete recién verificado.
    private func soloLaVersion(_ carpeta: String) {
        TemporalesActualizacion.borrar(raiz.appendingPathComponent("preparacion", isDirectory: true))
        let descargas = raiz.appendingPathComponent("descargas", isDirectory: true)
        TemporalesActualizacion.borrarTodo(en: descargas, salvo: carpeta)
    }

    /// Huella publicada como archivo adjunto: «<paquete>.sha256» o su línea en la lista de sumas.
    private func huellaAdjunta(_ recurso: RecursoReleaseBrida) async throws -> String? {
        if let texto = try await textoAdjunto(recurso.nombre + ".sha256", junto: recurso),
           let huella = VerificadorReleaseBrida.huellaPublicada(texto) {
            return huella
        }
        guard let sumas = try await textoAdjunto("SHA256SUMS", junto: recurso) else { return nil }
        return VerificadorReleaseBrida.huella(de: recurso.nombre, enSumas: sumas)
    }

    /// `nil` si la publicación no lo trae. Si no se ha podido preguntar, no se sabe: es un fallo de la descarga.
    private func textoAdjunto(_ nombre: String, junto recurso: RecursoReleaseBrida) async throws -> String? {
        guard let url = URL(string: nombre, relativeTo: recurso.url.deletingLastPathComponent()) else { return nil }
        do {
            return String(data: try await cliente.datos(url), encoding: .utf8)
        } catch ErrorActualizacionBrida.sinPublicaciones {
            return nil
        } catch {
            throw ErrorActualizacionBrida.descargaFallida
        }
    }

    /// La aplicación del paquete: en la raíz o un nivel dentro.
    func localizarApp(en carpeta: URL) throws -> URL {
        let gestor = FileManager.default
        let nivelUno = (try? gestor.contentsOfDirectory(at: carpeta,
                                                        includingPropertiesForKeys: nil)) ?? []
        if let directa = nivelUno.first(where: { $0.pathExtension == "app" }) { return directa }
        for entrada in nivelUno {
            var esCarpeta: ObjCBool = false
            guard gestor.fileExists(atPath: entrada.path, isDirectory: &esCarpeta),
                  esCarpeta.boolValue else { continue }
            let nivelDos = (try? gestor.contentsOfDirectory(at: entrada,
                                                            includingPropertiesForKeys: nil)) ?? []
            if let interna = nivelDos.first(where: { $0.pathExtension == "app" }) { return interna }
        }
        throw ErrorActualizacionBrida.paqueteInvalido(TextosZona02a.t("actualizacion.error.sin-aplicacion"))
    }

    /// La copia tiene que ser la app esperada, con ejecutable y con la versión que anuncia la publicación: un
    /// paquete anterior sigue bien firmado aunque se publique con una etiqueta nueva.
    func validar(app: URL, versionPublicada: VersionBridaComparable) throws {
        let paquete = try DescripcionPaqueteBrida(app: app, identificadorEsperado: identificadorEsperado)
        guard let declarada = VersionBridaComparable(paquete.version) else {
            throw ErrorActualizacionBrida.paqueteInvalido(TextosZona02a.t("actualizacion.error.sin-version"))
        }
        guard declarada == versionPublicada else {
            throw ErrorActualizacionBrida.paqueteInvalido(TextosZona02a.t("actualizacion.error.otra-version"))
        }
    }
}

/// Lo que un paquete dice de sí mismo. Solo existe si es la app esperada y se puede lanzar.
nonisolated struct DescripcionPaqueteBrida {
    let ejecutable: URL
    let version: String

    init(app: URL, identificadorEsperado: String) throws {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let datos = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: datos, format: nil)
                as? [String: Any] else {
            throw ErrorActualizacionBrida.paqueteInvalido(TextosZona02a.t("actualizacion.error.sin-descripcion"))
        }
        guard info["CFBundleIdentifier"] as? String ?? "" == identificadorEsperado else {
            throw ErrorActualizacionBrida.paqueteInvalido(TextosZona02a.t("actualizacion.error.otra-aplicacion"))
        }
        let nombre = info["CFBundleExecutable"] as? String ?? ""
        ejecutable = app.appendingPathComponent("Contents/MacOS").appendingPathComponent(nombre)
        guard !nombre.isEmpty, FileManager.default.isExecutableFile(atPath: ejecutable.path) else {
            throw ErrorActualizacionBrida.paqueteInvalido(TextosZona02a.t("actualizacion.error.sin-ejecutable"))
        }
        version = info["CFBundleShortVersionString"] as? String ?? ""
    }
}

// MARK: - Almacén

/// Estado y decisiones de la actualización de la app.
@Observable
@MainActor
final class AlmacenActualizacionBrida {
    enum Fase: Sendable, Equatable {
        case inicial
        case sinConfigurar
        case comprobando
        case alDia
        case disponible(ReleaseBrida)
        case aplazada(ReleaseBrida, hasta: Date)
        case preparando
        case preparada(PreparacionBrida)
        case instalando
        case instalada(version: String)
        case fallo(String)
    }

    static let claveRepositorio = "actualizacionBrida.repositorio"
    static let claveClavePublica = "actualizacionBrida.clavePublica"
    static let claveAplazadaHasta = "actualizacionBrida.aplazadaHasta"
    static let claveAplazadaVersion = "actualizacionBrida.aplazadaVersion"
    static let claveAutomatica = "actualizacionBrida.automatica"
    static let claveConsultada = "actualizacionBrida.consultadaEl"
    static let claveRetenida = "actualizacionBrida.retenida"

    var fase: Fase {
        didSet { if case .fallo(let motivo) = fase, fase != oldValue { bitacora.anotar(fallo: motivo) } }
    }
    private(set) var configuracion: ConfiguracionActualizacionBrida
    /// Versión corta de la app instalada, tal y como la declara su paquete.
    private(set) var versionInstalada: String
    /// Lo que ha elegido la persona. De fábrica, solo en una copia publicada.
    private var quiereAutomatica: Bool
    /// Se descarga y se instala sola.
    var automatica: Bool { quiereAutomatica && configuracion.compruebaElOrigen }
    /// Lo mismo ahora: la persona pudo apagarla en Ajustes mientras otro proceso, el de la barra, descargaba.
    var sigueAutomatica: Bool { automatica && preferencias.object(forKey: Self.claveAutomatica) as? Bool != false }
    /// Por qué no avanza ahora mismo una actualización que se instala sola.
    var espera: MotivoEsperaActualizacion? {
        didSet { if let espera, espera != oldValue { bitacora.anotar(espera: espera) } }
    }
    /// Lo que pasó con la última versión, hasta que la persona cierra la línea que lo cuenta.
    var ultima: RegistroActualizacionBrida.Ultima?
    /// Permisos que macOS retiró al cambiar de versión.
    var permisosPerdidos: [PermisoBrida] = []
    /// Permisos que habrá que volver a dar tras instalar la versión que está lista.
    var permisosPorPerder: [PermisoBrida] = []

    @ObservationIgnored private let cliente: any ProveedorRelease
    @ObservationIgnored let preferencias: UserDefaults
    @ObservationIgnored let raiz: URL
    @ObservationIgnored let destino: URL
    @ObservationIgnored private let identificador: String
    @ObservationIgnored let colaboradores: ColaboradoresActualizacion
    /// Tras un fallo de la red o del disco no se insiste hasta entonces.
    @ObservationIgnored var siguienteIntento = Date.distantPast
    @ObservationIgnored private let argumentos: [String]
    @ObservationIgnored let enCaptura: Bool
    /// Publicación de la que viene esta copia; `nil` si se compiló en local.
    private(set) var origen: OrigenPublicacionBrida?
    @ObservationIgnored private var arrancada = false
    @ObservationIgnored private var vigilando = false
    /// El fallo visible es de una consulta y repetirla puede arreglarlo.
    @ObservationIgnored var falloDeConsulta = false
    /// Envía una copia preparada a la papelera; las pruebas ponen la suya.
    @ObservationIgnored private let descartar: @Sendable (URL) throws -> Void

    /// Instancia que comparte toda la app: la comprobación de arranque y el
    /// panel de Ajustes leen el mismo estado.
    static let compartido = AlmacenActualizacionBrida(preferencias: preferenciasDelProceso)

    static var preferenciasDelProceso: UserDefaults {
        PruebaActualizacionBrida.actual?.preferencias ?? DefaultsDePrueba.paraProceso()
    }

    init(cliente: (any ProveedorRelease)? = nil,
         preferencias: UserDefaults = .standard,
         raiz: URL? = nil,
         destino: URL? = nil,
         identificador: String? = nil,
         argumentos: [String] = CommandLine.arguments,
         versionInstalada: String? = nil,
         origen: OrigenPublicacionBrida? = OrigenPublicacionBrida(info: Bundle.main.infoDictionary),
         colaboradores: ColaboradoresActualizacion? = nil,
         descartar: @escaping @Sendable (URL) throws -> Void = { ruta in
             try FileManager.default.trashItem(at: ruta, resultingItemURL: nil)
         }) {
        let info = Bundle.main.infoDictionary
        self.cliente = cliente ?? ClienteReleasesGitHub()
        self.preferencias = preferencias
        self.raiz = raiz ?? RegistroActualizacionBrida.raizDelMac(argumentos: argumentos)
        let destino = destino ?? Bundle.main.bundleURL
        self.destino = destino
        self.colaboradores = colaboradores ?? .reales(destino: destino)
        quiereAutomatica = preferencias.object(forKey: Self.claveAutomatica) as? Bool ?? (origen != nil)
        self.identificador = identificador ?? (Bundle.main.bundleIdentifier ?? "")
        self.argumentos = argumentos
        self.versionInstalada = versionInstalada
            ?? (info?["CFBundleShortVersionString"] as? String) ?? ""
        self.enCaptura = ArgumentosCaptura.esCaptura(en: argumentos)
        self.descartar = descartar

        self.origen = origen
        let configuracion = ConfiguracionActualizacionBrida.vigente(origen: origen, preferencias: preferencias)
        self.configuracion = configuracion

        self.fase = configuracion.estaConfigurada ? .inicial : .sinConfigurar
        if enCaptura { sembrar() }
    }

    // MARK: Comprobar

    /// Lectura sin efectos: consulta el último release y compara versiones. No
    /// descarga nada y no toca la app instalada.
    func comprobar() async {
        guard !enCaptura else { return }
        guard configuracion.estaConfigurada else {
            fase = .sinConfigurar
            return
        }
        guard fase != .comprobando else { return }
        fase = .comprobando
        falloDeConsulta = false
        espera = nil
        preferencias.set(Date().timeIntervalSince1970, forKey: Self.claveConsultada)
        preferencias.removeObject(forKey: Self.claveRetenida)
        let consultada = configuracion
        do {
            let release = try await cliente.ultimoRelease(consultada)
            guard configuracion == consultada else { return }
            guard let publicada = release.version else {
                fase = .fallo(ErrorLegible.causa(ErrorActualizacionBrida.respuestaInvalida))
                return
            }
            let instalada = VersionBridaComparable(versionInstalada)
            if let instalada, publicada <= instalada {
                fase = .alDia
                return
            }
            if registro.retirada(publicada) {
                // La siguiente puede tener el arreglo: se sigue consultando.
                falloDeConsulta = true
                fase = .fallo(ErrorLegible.causa(ErrorActualizacionBrida.versionRetirada(publicada.description)))
                return
            }
            if let hasta = aplazamientoVigente(para: release.etiqueta) {
                fase = .aplazada(release, hasta: hasta)
                return
            }
            fase = .disponible(release)
        } catch {
            guard configuracion == consultada else { return }
            falloDeConsulta = true
            fase = .fallo(ErrorLegible.causa(error))
        }
    }

    /// Con la app abierta durante días, vuelve a consultar cada cierto tiempo y, si se actualiza sola, da el paso que
    /// toque. Una versión ya ofrecida, a medio preparar o instalada se deja como está.
    func vigilar(cada intervalo: Duration = .seconds(86_400), paso: Duration = .seconds(60)) async {
        guard !enCaptura, !vigilando else { return }
        vigilando = true
        defer { vigilando = false }
        let paso = min(paso, .seconds(colaboradores.reposo))
        var consulta = ContinuousClock.now + intervalo
        while !Task.isCancelled {
            do { try await Task.sleep(for: min(paso, intervalo)) } catch { return }
            if ContinuousClock.now >= consulta {
                consulta = .now + intervalo
                switch fase {
                case .inicial, .alDia, .aplazada: await comprobar()
                case .fallo where falloDeConsulta: await comprobar()
                default: break
                }
            }
            await avanzarSola()
        }
    }

    /// Comprobación de arranque: solo si hay repositorio configurado.
    func comprobarSiEstaConfigurada() async {
        guard configuracion.estaConfigurada, case .inicial = fase else { return }
        await comprobar()
    }

    // MARK: Aplazar

    /// Aplaza la versión ofrecida durante los días pedidos. No descarga nada.
    func aplazar(dias: Int = 7) {
        guard case .disponible(let release) = fase else { return }
        let hasta = Date().addingTimeInterval(Double(max(1, dias)) * 86_400)
        preferencias.set(hasta.timeIntervalSince1970, forKey: Self.claveAplazadaHasta)
        preferencias.set(release.etiqueta, forKey: Self.claveAplazadaVersion)
        fase = .aplazada(release, hasta: hasta)
    }

    /// Retira el aplazamiento para volver a ofrecer la versión.
    func reanudar() {
        preferencias.removeObject(forKey: Self.claveAplazadaHasta)
        preferencias.removeObject(forKey: Self.claveAplazadaVersion)
        guard case .aplazada(let release, _) = fase else { return }
        fase = .disponible(release)
    }

    private func aplazamientoVigente(para etiqueta: String) -> Date? {
        guard preferencias.string(forKey: Self.claveAplazadaVersion) == etiqueta else { return nil }
        let hasta = preferencias.double(forKey: Self.claveAplazadaHasta)
        guard hasta > Date().timeIntervalSince1970 else { return nil }
        return Date(timeIntervalSince1970: hasta)
    }

    // MARK: Preparar

    /// Descarga, verifica y deja la copia nueva en la carpeta de preparación.
    /// No toca la app instalada; la verificación es obligatoria.
    func preparar(enSegundoPlano: Bool = false) async {
        guard !enCaptura else {
            fase = .fallo(ErrorLegible.causa(ErrorActualizacionBrida.accionNoDisponibleEnCaptura))
            return
        }
        guard case .disponible(let release) = fase else { return }
        guard Self.sePuedeSustituir(destino) else {
            fase = .fallo(ErrorLegible.causa(ErrorActualizacionBrida.ubicacionNoActualizable))
            return
        }
        // La barra pudo empezar a descargarla con la app cerrada: dos a la vez se pisarían los archivos.
        guard let candado = CandadoActualizacion(raiz, "descarga") else {
            siguienteIntento = Date().addingTimeInterval(60)
            if !enSegundoPlano { fase = .fallo(ErrorLegible.causa(ErrorActualizacionBrida.promocionEnCurso)) }
            return
        }
        defer { candado.soltar() }
        fase = .preparando
        let preparador = PreparadorVersionBrida(
            cliente: cliente, raiz: raiz, identificadorEsperado: identificador)
        do {
            let preparacion = try await preparador.preparar(
                release: release, configuracion: configuracion,
                versionInstalada: VersionBridaComparable(versionInstalada), enSegundoPlano: enSegundoPlano)
            fase = .preparada(preparacion)
        } catch let error as ErrorActualizacionBrida where enSegundoPlano && [.descargaFallida, .sinEspacio].contains(error) {
            // Nadie espera delante: sigue donde se quedó dentro de un rato.
            espera = error == .sinEspacio ? .disco : .red
            siguienteIntento = Date().addingTimeInterval(Self.esperaTrasFallo)
            fase = .disponible(release)
        } catch {
            // La publicación puede corregirse: se vuelve a mirar en la consulta siguiente.
            falloDeConsulta = true
            fase = .fallo(ErrorLegible.causa(error))
        }
    }

    static let esperaTrasFallo: TimeInterval = 600

    /// Se está preparando o instalando una copia: cambiar ahora de repositorio la dejaría sin dueño.
    var cambioEnCurso: Bool {
        switch fase {
        case .preparando, .instalando: return true
        default: return false
        }
    }

    /// Descarta la copia preparada enviándola a la papelera, sin instalar nada.
    /// Si la papelera no la acepta, se avisa y la copia sigue en su carpeta.
    func descartarPreparacion() {
        guard case .preparada(let preparacion) = fase else { return }
        do {
            try descartar(preparacion.ruta)
        } catch {
            fase = .fallo(TextosZona02a.t("actualizacion.error.papelera"))
            return
        }
        fase = .disponible(preparacion.release)
    }

    // MARK: Arranque

    /// Primero se cierra una actualización que quedó a medias, después se barren los temporales y
    /// solo entonces se consulta si hay una versión nueva. Cada ventana que se abre lo pide, pero
    /// solo cuenta la primera: repetirlo durante una instalación la daría por fallida.
    func arrancar() async {
        guard !enCaptura, !arrancada else { return }
        arrancada = true
        let promotor = self.promotor
        let destino = self.destino
        let descargas = raiz.appendingPathComponent("descargas", isDirectory: true)
        let pendiente = promotor.pendiente(destino: destino)
        if let pendiente {
            // La han cambiado mientras esta se abría: que esta funcione no dice nada de la nueva.
            guard pendiente.versionNueva == versionInstalada else {
                fase = .instalada(version: pendiente.versionNueva)
                return
            }
            confirmarAlCerrar()
            await contarLoUltimo(estrenandose: true)
            // Abrirse no basta: la versión nueva se da por buena cuando lleva un rato funcionando.
            await BitacoraActualizacion.pausa(colaboradores.estreno)
        }
        do {
            let recuperacion = try await Task.detached(priority: .utility) {
                let recuperacion = try promotor.recuperar(destino: destino)
                promotor.barrer(destino: destino, descargas: descargas,
                                registros: FileManager.default.temporaryDirectory)
                return recuperacion
            }.value
            switch recuperacion {
            case .nada: break
            case .completada(let desde): try estrenada(desde: desde)
            case .sinInstalar where automatica: break
            case .sinInstalar: fase = .fallo(TextosZona02a.t("actualizacion.error.interrumpida"))
            case .revertida(let version):
                try registro.anotarRetirada(version, seSigueCon: pendiente?.versionAnterior ?? versionInstalada)
                fase = .fallo(TextosZona02a.t("actualizacion.error.revertida-al-arrancar"))
            }
        } catch {
            fase = .fallo(ErrorLegible.causa(error))
        }
        await contarLoUltimo()
        await comprobarSiEstaConfigurada()
    }

    var registro: RegistroActualizacionBrida { RegistroActualizacionBrida(raiz: raiz) }

    var promotor: PromotorVersionBrida { promotor(alPasar: { _ in }) }

    private func promotor(alPasar: @escaping @Sendable (PromotorVersionBrida.Punto) throws -> Void) -> PromotorVersionBrida {
        PromotorVersionBrida(identificadorEsperado: identificador,
                             argumentoAutocomprobacion: AutocomprobacionInstalacion.argumento, raiz: raiz, alPasar: alPasar)
    }

    /// Desde el dmg, desde la copia de solo lectura con la que macOS abre una app sin mover o en una
    /// carpeta ajena, la descarga entera acabaría en un fallo al instalar.
    nonisolated static func sePuedeSustituir(_ app: URL) -> Bool {
        !app.pathComponents.contains("AppTranslocation")
            && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && FileManager.default.isWritableFile(atPath: app.path)
    }

    // MARK: Promover

    /// Sustituye la app instalada por la copia preparada, cierra Brida y abre la nueva. Es la única acción que toca la app
    /// instalada. `sola`: nadie la ha pedido ahora, así que además espera a que Brida lleve un rato sin usarse.
    func promover(sola: Bool = false) async {
        guard !enCaptura else {
            fase = .fallo(ErrorLegible.causa(ErrorActualizacionBrida.accionNoDisponibleEnCaptura))
            return
        }
        guard case .preparada(let preparacion) = fase else {
            fase = .fallo(TextosZona02a.t("actualizacion.error.preparar-primero"))
            return
        }
        guard !sola || preparacion.verificaciones.contains(.firmaPropia) else { return }
        let reposo = sola ? colaboradores.reposo : nil
        espera = colaboradores.otraAbierta() ? .otraCuenta : colaboradores.ocupacion(reposo)
        guard espera == nil else { return }
        let turno: TurnoActualizacion?
        switch await colaboradores.pedirTurno() {
        case .libre(let concedido): turno = concedido
        case .ocupado(let motivo):
            espera = motivo
            return
        }
        defer { turno?.soltar() }
        guard case .preparada = fase else { return }
        fase = .instalando
        let ocupacion = colaboradores.ocupacion, otraAbierta = colaboradores.otraAbierta
        let promotor = self.promotor(alPasar: { punto in
            // Comprobar la copia tarda: antes de cambiar nada se vuelve a mirar si alguien ha empezado algo.
            guard punto == .candidataValidada else { return }
            if let motivo = DispatchQueue.main.sync(execute: {
                MainActor.assumeIsolated { otraAbierta() ? .otraCuenta : ocupacion(reposo) }
            }) {
                throw ActualizacionEnEspera(motivo: motivo)
            }
        })
        let origen = preparacion.ruta
        let huella = preparacion.huella
        let firmaDelProyecto = preparacion.verificaciones.contains(.firmaPropia)
        // Una vez instalada, lo descargado y lo preparado ya no sirven.
        let sobrantes = ["descargas", "preparacion"].map { raiz.appendingPathComponent($0, isDirectory: true) }
        let destino = self.destino
        do {
            let resultado = try await Task.detached {
                let resultado = try promotor.promover(desde: origen, hacia: destino, huella: huella,
                                                      firmaDelProyecto: firmaDelProyecto)
                sobrantes.forEach { TemporalesActualizacion.borrar($0) }
                return resultado
            }.value
            let anterior = versionInstalada
            // La versión instalada ya es la nueva; la que está en marcha es la anterior.
            versionInstalada = preparacion.release.version?.description ?? versionInstalada
            fase = .instalada(version: preparacion.release.etiqueta)
            // Aunque no se pueda anotar, hay que cerrarse: esta versión ya no tiene sus archivos. La nueva lo anota al estrenarse.
            bitacora.intentar("anotar la versión instalada") { try registro.anotarInstalada(versionInstalada, desde: anterior) }
            turno?.soltar()
            try colaboradores.relevar(resultado.anterior)
        } catch let error as ActualizacionEnEspera {
            espera = error.motivo
            fase = .preparada(preparacion)
        } catch let error as ErrorActualizacionBrida where error == .promocionEnCurso && sola {
            fase = .preparada(preparacion)
        } catch {
            falloDeConsulta = true
            if case .instalada = fase { return }
            if case .revertida = error as? ErrorActualizacionBrida {
                // Lo mismo volvería a pasar: esa versión no se intenta más.
                bitacora.intentar("anotar la versión retirada") {
                    try registro.anotarRetirada(preparacion.release.version?.description ?? preparacion.release.etiqueta,
                                                seSigueCon: versionInstalada)
                }
            }
            fase = .fallo(ErrorLegible.causa(error))
        }
    }

    // MARK: Interruptor

    /// Apagado, Brida sigue mirando si hay una versión nueva y espera a que la persona la instale.
    func cambiarAutomatica(_ activa: Bool) {
        quiereAutomatica = activa
        espera = nil
        preferencias.set(activa, forKey: Self.claveAutomatica)
    }

    // MARK: Configuración

    /// Guarda el repositorio y la clave pública. Devuelve «falso» si el
    /// repositorio no tiene la forma esperada; entonces no se guarda nada.
    @discardableResult
    func guardarConfiguracion(repositorio: String, clavePublica: String) -> Bool {
        let limpio = repositorio.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ConfiguracionActualizacionBrida.repositorioValido(limpio), !cambioEnCurso else { return false }
        if let origen, origen.esElRepositorio(limpio) {
            usarRepositorioDeOrigen()
            return true
        }
        preferencias.set(limpio, forKey: Self.claveRepositorio)
        preferencias.set(clavePublica.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.claveClavePublica)
        configuracion = .vigente(origen: origen, preferencias: preferencias)
        fase = .inicial
        return true
    }

    /// La clave la trae el paquete publicado y no se puede cambiar desde Ajustes.
    var claveDelPaquete: Bool { origen != nil }

    /// La persona usa un repositorio distinto del que traía su copia de Brida.
    var usaOtroRepositorio: Bool {
        guard let origen else { return false }
        return !origen.esElRepositorio(configuracion.repositorio)
    }

    /// Olvida el repositorio escrito a mano y vuelve al de la publicación de esta copia.
    func usarRepositorioDeOrigen() {
        guard origen != nil, !cambioEnCurso else { return }
        preferencias.removeObject(forKey: Self.claveRepositorio)
        preferencias.removeObject(forKey: Self.claveClavePublica)
        configuracion = .vigente(origen: origen, preferencias: preferencias)
        fase = .inicial
    }

    // MARK: Captura

    /// Estados sembrados para las capturas: nunca tocan la red ni la app instalada.
    private func sembrar() {
        guard let escenario = ArgumentosCaptura.valor("actualizacion", en: argumentos)?.lowercased() else {
            return
        }
        let release = Self.releaseDeCaptura
        switch escenario {
        case "sin-configurar":
            origen = nil
            configuracion = ConfiguracionActualizacionBrida()
            fase = .sinConfigurar
        case "al-dia":
            configuracion.repositorio = "proyecto/brida"
            fase = .alDia
        case "disponible":
            configuracion.repositorio = "proyecto/brida"
            fase = .disponible(release)
        case "aplazada":
            configuracion.repositorio = "proyecto/brida"
            fase = .aplazada(release, hasta: Date().addingTimeInterval(7 * 86_400))
        case "preparada":
            configuracion.repositorio = "proyecto/brida"
            fase = .preparada(preparacionDeCaptura(release))
        case "espera":
            configuracion.repositorio = "proyecto/brida"
            configuracion.clavePublica = Data(repeating: 1, count: 32).base64EncodedString()
            quiereAutomatica = true
            espera = .enUso
            fase = .preparada(preparacionDeCaptura(release))
        case "actualizada", "sin-permisos", "volvio":
            configuracion.repositorio = "proyecto/brida"
            versionInstalada = "1.4.0"
            fase = .alDia
            ultima = .init(version: "1.4.0", desde: "1.3.0", desenlace: escenario == "volvio" ? .revertida : .instalada)
            permisosPerdidos = escenario == "sin-permisos" ? [.accesibilidad, .microfono] : []
        case "perdera":
            configuracion.repositorio = "proyecto/brida"
            espera = .permisos
            permisosPorPerder = [.accesibilidad, .grabacion]
            fase = .preparada(preparacionDeCaptura(release))
        case "instalada":
            configuracion.repositorio = "proyecto/brida"
            versionInstalada = "1.4.0"
            fase = .instalada(version: release.etiqueta)
        case "revertida":
            configuracion.repositorio = "proyecto/brida"
            fase = .fallo(ErrorLegible.causa(ErrorActualizacionBrida.revertida(
                ErrorLegible.causa(ErrorActualizacionBrida.autocomprobacionFallida))))
        case "fallo":
            configuracion.repositorio = "proyecto/brida"
            fase = .fallo(TextosZona02a.t("actualizacion.error.conexion"))
        default:
            break
        }
    }

    private func preparacionDeCaptura(_ release: ReleaseBrida) -> PreparacionBrida {
        PreparacionBrida(release: release, ruta: raiz.appendingPathComponent("preparacion"), huella: "",
                         verificaciones: [.huellaPublicada, .firmaPropia])
    }

    /// Publicación sintética para las capturas; no se descarga nunca.
    private static var releaseDeCaptura: ReleaseBrida {
        ReleaseBrida(
            etiqueta: "v1.4.0",
            nombre: "Brida 1.4.0",
            notas: TextosZona02a.t("actualizacion.captura.notas"),
            publicada: Date(timeIntervalSince1970: 1_795_000_000),
            recursos: [])
    }
}

// MARK: - Panel de Ajustes

/// Panel «Actualización de Brida»: estado, notas, aplazamiento, preparación e
/// instalación. Cada botón llama a la acción real y dice lo que hace.
struct PanelActualizacionBrida: View {
    @State private var almacen: AlmacenActualizacionBrida
    @State private var repositorio = ""
    @State private var clavePublica = ""
    @State private var editando: Bool
    @State private var avisoConfiguracion: String?

    init(almacen: AlmacenActualizacionBrida = .compartido, editando: Bool = false) {
        _almacen = State(initialValue: almacen)
        _editando = State(initialValue: editando)
    }

    var body: some View {
        PanelBrida(titulo: TextosZona02a.t("actualizacion.titulo"),
                   detalle: TextosZona02a.t("actualizacion.detalle")) {
            estado
            ReglaBrida()
            datos
            if almacen.configuracion.estaConfigurada, almacen.configuracion.compruebaElOrigen {
                ReglaBrida()
                interruptor
            }
            if let notas = notasVisibles {
                ReglaBrida()
                notasVista(notas)
            }
            ReglaBrida()
            acciones
            if editando, !preparada {
                ReglaBrida()
                configuracion
            }
        }
        .anclaAjuste("actualizacion-app.panel")
        .task {
            repositorio = almacen.configuracion.repositorio
            clavePublica = almacen.configuracion.clavePublica
            await almacen.comprobarSiEstaConfigurada()
        }
    }

    // MARK: Estado

    private var estado: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            InsigniaBrida(textoEstado, tono: tonoEstado)
            if let detalle = detalleEstado {
                Text(detalle)
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var textoEstado: String {
        switch almacen.fase {
        case .inicial: return TextosZona02a.t("actualizacion.estado.sin-comprobar")
        case .sinConfigurar: return TextosZona02a.t("actualizacion.estado.compilacion-propia")
        case .comprobando: return TextosZona02a.t("actualizacion.estado.comprobando")
        case .alDia: return TextosZona02a.t("actualizacion.estado.al-dia")
        case .disponible: return TextosZona02a.t("actualizacion.estado.disponible")
        case .aplazada: return TextosZona02a.t("actualizacion.estado.aplazada")
        case .preparando: return TextosZona02a.t("actualizacion.estado.preparando")
        case .preparada: return TextosZona02a.t("actualizacion.estado.preparada")
        case .instalando: return TextosZona02a.t("actualizacion.estado.instalando")
        case .instalada: return TextosZona02a.t("actualizacion.estado.instalada")
        case .fallo: return TextosZona02a.t("actualizacion.estado.fallo")
        }
    }

    private var tonoEstado: InsigniaBrida.Tono {
        switch almacen.fase {
        case .inicial, .sinConfigurar, .aplazada: return .neutro
        case .comprobando, .preparando, .instalando: return .trabajando
        case .disponible: return .novedad
        case .alDia, .preparada, .instalada: return .activo
        case .fallo: return .error
        }
    }

    private var detalleEstado: String? {
        switch almacen.fase {
        case .sinConfigurar:
            return TextosZona02a.t("actualizacion.detalle.sin-configurar")
        case .comprobando:
            return TextosZona02a.t("actualizacion.detalle.comprobando")
        case .alDia:
            return TextosZona02a.t("actualizacion.detalle.al-dia")
        case .disponible(let release):
            return conEspera(TextosZona02a.t("actualizacion.detalle.disponible", release.etiqueta))
        case .aplazada(let release, let hasta):
            return TextosZona02a.t("actualizacion.detalle.aplazada", release.etiqueta, Self.fecha(hasta))
        case .preparando:
            return TextosZona02a.t("actualizacion.detalle.preparando")
        case .preparada:
            return conEspera(TextosZona02a.t(almacen.automatica ? "actualizacion.detalle.preparada-sola"
                                                                : "actualizacion.detalle.preparada"))
        case .instalando:
            return TextosZona02a.t("actualizacion.detalle.instalando")
        case .instalada(let version):
            return TextosZona02a.t("actualizacion.detalle.instalada", version)
        case .fallo(let motivo):
            return ErrorLegible.legible(motivo)
        case .inicial:
            return nil
        }
    }

    /// Lo que falta para que siga, si algo la tiene parada.
    private func conEspera(_ frase: String) -> String {
        almacen.espera.map { frase + " " + $0.texto } ?? frase
    }

    // MARK: Interruptor

    private var interruptor: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(TextosZona02a.t("actualizacion.sola.titulo")).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                Text(TextosZona02a.t("actualizacion.sola.detalle"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Estilo.espacioControl)
            SelectorBrida(
                opciones: [(true, TextosZona02c.t("comun.si")), (false, TextosZona02c.t("comun.no"))],
                seleccion: Binding(get: { almacen.automatica }, set: { almacen.cambiarAutomatica($0) }),
                etiquetaAccesible: TextosZona02a.t("actualizacion.sola.titulo"))
                .fixedSize()
        }
    }

    // MARK: Datos

    /// Un nombre largo baja de línea. En una sola, su ancho empujaba el panel debajo del de al lado.
    static func filaRepositorio(_ repositorio: String) -> some View {
        FilaClaveValor(TextosZona02a.t("actualizacion.dato.repositorio"),
                       repositorio.isEmpty ? TextosZona02a.t("actualizacion.dato.repositorio-ninguno") : repositorio,
                       anchoClave: Estilo.anchoClaveMedia)
    }

    private var datos: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FilaClaveValor(TextosZona02a.t("actualizacion.dato.version-instalada"),
                           VersionBrida.etiqueta(version: almacen.versionInstalada, build: nil),
                           anchoClave: Estilo.anchoClaveMedia)
            Self.filaRepositorio(almacen.configuracion.repositorio)
            if case .preparada(let preparacion) = almacen.fase {
                FilaClaveValor(TextosZona02a.t("actualizacion.dato.verificacion"),
                               preparacion.verificaciones.map(\.descripcion).joined(separator: " " + TextosZona02a.t("comun.si") + " "),
                               anchoClave: Estilo.anchoClaveMedia)
            }
        }
    }

    private var notasVisibles: String? {
        switch almacen.fase {
        case .disponible(let release), .aplazada(let release, _):
            return release.notas.isEmpty ? nil : release.notas
        case .preparada(let preparacion):
            return preparacion.release.notas.isEmpty ? nil : preparacion.release.notas
        default:
            return nil
        }
    }

    private func notasVista(_ notas: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02a.t("actualizacion.notas"))
            Text(notas)
                .font(Estilo.cuerpo)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Acciones

    private var acciones: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02a.t("actualizacion.accion.comprobar")) {
                    Task { await almacen.comprobar() }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t("actualizacion.accion.comprobar-accesible"))
                .disabled(!almacen.configuracion.estaConfigurada || enCurso || preparada)
                .tooltipBrida(preparada ? TextosZona02a.t("actualizacion.decide-antes") : nil)

                Button(editando ? TextosZona02a.t("actualizacion.accion.cerrar-config") : rotuloConfiguracion) {
                    editando.toggle()
                    avisoConfiguracion = nil
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(editando ? TextosZona02a.t("actualizacion.accion.cerrar-config-accesible")
                                             : etiquetaAccesibleConfiguracion)
                .disabled(enCurso || preparada)
                .tooltipBrida(preparada ? TextosZona02a.t("actualizacion.decide-antes") : nil)
            }

            if case .disponible = almacen.fase {
                HStack(spacing: Estilo.espacioControl) {
                    if almacen.automatica {
                        Button(TextosZona02a.t("actualizacion.accion.ahora")) {
                            Task {
                                await almacen.preparar()
                                if case .preparada = almacen.fase { await almacen.promover() }
                            }
                        }
                        .buttonStyle(.bridaPrimario)
                    } else {
                        Button(TextosZona02a.t("actualizacion.accion.preparar")) {
                            Task { await almacen.preparar() }
                        }
                        .buttonStyle(.bridaPrimario)
                        .accessibilityLabel(TextosZona02a.t("actualizacion.accion.preparar-accesible"))
                    }

                    Button(TextosZona02a.t("actualizacion.accion.aplazar")) { almacen.aplazar() }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("actualizacion.accion.aplazar-accesible"))
                }
            }

            if case .aplazada = almacen.fase {
                Button(TextosZona02a.t("actualizacion.accion.reanudar")) { almacen.reanudar() }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02a.t("actualizacion.accion.reanudar-accesible"))
            }

            if case .preparada = almacen.fase {
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02a.t("actualizacion.accion.instalar")) {
                        Task { await almacen.promover() }
                    }
                    .buttonStyle(.bridaPrimario)
                    .accessibilityLabel(TextosZona02a.t("actualizacion.accion.instalar-accesible"))

                    if !almacen.automatica {
                        Button(TextosZona02a.t("actualizacion.accion.descartar")) { almacen.descartarPreparacion() }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02a.t("actualizacion.accion.descartar-accesible"))
                    }
                }
            }
        }
    }

    /// Comprobar o cambiar de repositorio dejaría sin dueño la copia ya descargada.
    private var preparada: Bool {
        if case .preparada = almacen.fase { return true }
        return false
    }

    private var enCurso: Bool {
        switch almacen.fase {
        case .comprobando, .preparando, .instalando: return true
        default: return false
        }
    }

    /// Sin repositorio todavía no hay nada que cambiar: el botón lo configura.
    private var rotuloConfiguracion: String {
        almacen.configuracion.estaConfigurada
            ? TextosZona02a.t("actualizacion.accion.cambiar-repositorio") : TextosZona02a.t("actualizacion.accion.configurar-repositorio")
    }

    private var etiquetaAccesibleConfiguracion: String {
        almacen.configuracion.estaConfigurada
            ? TextosZona02a.t("actualizacion.accion.cambiar-repositorio-accesible") : TextosZona02a.t("actualizacion.accion.configurar-repositorio-accesible")
    }

    // MARK: Configuración

    private var configuracion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                EtiquetaBrida(TextosZona02a.t("actualizacion.campo.repositorio"))
                CampoTextoNativoBrida(texto: $repositorio,
                                      indicacion: TextosZona02a.t("actualizacion.campo.repositorio-indicacion"),
                                      identificador: "actualizacion-repositorio")
                    .frame(height: Estilo.altoControl)
                    .accessibilityLabel(TextosZona02a.t("actualizacion.campo.repositorio-accesible"))
            }
            if almacen.claveDelPaquete {
                Text(TextosZona02a.t("actualizacion.campo.clave-del-paquete"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                campoClave
            }
            if let avisoConfiguracion {
                Text(avisoConfiguracion)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02a.t("comun.guardar")) { guardar() }
                    .buttonStyle(.bridaPrimario)
                    .accessibilityLabel(TextosZona02a.t("actualizacion.accion.guardar-accesible"))
                    .disabled(enCurso)
                Button(TextosZona02a.t("comun.cancelar")) {
                    editando = false
                    avisoConfiguracion = nil
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t("actualizacion.accion.cancelar-accesible"))
                if almacen.usaOtroRepositorio {
                    Button(TextosZona02a.t("actualizacion.accion.usar-origen")) { volverAlOrigen() }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("actualizacion.accion.usar-origen-accesible"))
                        .disabled(enCurso)
                }
            }
        }
    }

    private var campoClave: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02a.t("actualizacion.campo.clave"))
            CampoTextoNativoBrida(texto: $clavePublica,
                                  indicacion: TextosZona02a.t("actualizacion.campo.clave-indicacion"),
                                  identificador: "actualizacion-clave")
                .frame(height: Estilo.altoControl)
                .accessibilityLabel(TextosZona02a.t("actualizacion.campo.clave-accesible"))
            Text(TextosZona02a.t("actualizacion.campo.clave-ayuda"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func guardar() {
        guard almacen.guardarConfiguracion(repositorio: repositorio, clavePublica: clavePublica) else {
            avisoConfiguracion = TextosZona02a.t("actualizacion.aviso.repositorio")
            return
        }
        avisoConfiguracion = nil
        editando = false
        Task { await almacen.comprobar() }
    }

    private func volverAlOrigen() {
        almacen.usarRepositorioDeOrigen()
        repositorio = almacen.configuracion.repositorio
        clavePublica = almacen.configuracion.clavePublica
        avisoConfiguracion = nil
        editando = false
        Task { await almacen.comprobar() }
    }

    private static func fecha(_ fecha: Date) -> String {
        let formateador = DateFormatter()
        formateador.locale = FormatoNumeros.localeDeFechas(IdiomaApp.localeActiva)
        formateador.dateStyle = .long
        formateador.timeStyle = .none
        return formateador.string(from: fecha)
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var actualizacionApp: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "actualizacion-app", titulo: TextosZona02a.t("actualizacion.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "actualizacion-app.panel", control: TextosZona02a.t("actualizacion.titulo"),
                    terminos: ["actualización", "actualizacion", "actualizar", "versión", "version",
                               "app", "aplicación", "aplicacion", "automática", "automatica", "sola", "releases", "publicación",
                               "publicacion", "instalar", "aplazar", "notas"]),
            ])
    }
}

