//
//  BuzonLecturasX.swift — por dónde el servicio le pide a Brida que lea en X, y dónde le contesta
//
//  Un archivo por petición en una carpeta de la cuenta, nunca en otro disco: el servicio escribe `pedido-<id>.json`; Brida lo hace suyo cambiándole el nombre,
//  lee y deja `respuesta-<id>.json`, que el servicio borra al recogerla. Contrato: «Lecturas de X» en CONTRATOS.md.
//

import Foundation

public struct PedidoLecturaX: Equatable, Sendable {
    public let id: UUID
    public let peticion: PeticionX
    public let limite: Int
}

public struct BuzonLecturasX: Sendable {
    public static let version = 1
    static let maximoBytes = 16 * 1024
    /// Pasado este tiempo, quien lo pidió ya no espera.
    static let caducidad: TimeInterval = 180
    static let prefijoPedido = "pedido-", prefijoTomado = "tomado-", prefijoRespuesta = "respuesta-"

    public let carpeta: URL

    public init(carpeta: URL) { self.carpeta = carpeta }

    public enum Recogido: Equatable, Sendable {
        case pedido(PedidoLecturaX)
        case noValido(UUID)
    }

    /// El mismo sitio que `lectura_x.carpeta()`: en un disco externo o de red, macOS puede no respetar de quién es cada archivo.
    public static var carpetaDeLaCuenta: URL {
        URL.homeDirectory.appending(path: ".local/state/modelos-motores/lecturas-x", directoryHint: .isDirectory)
    }

    /// Crea la carpeta, comprueba que es solo de la persona y retira lo que quedó de otra vez.
    public func preparar(ahora: Date = .now) throws {
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var datos = stat()
        guard lstat(carpeta.path, &datos) == 0, datos.st_mode & S_IFMT == S_IFDIR, datos.st_uid == getuid(), datos.st_mode & 0o077 == 0
        else { throw CocoaError(.fileReadNoPermission) }
        for archivo in try archivos() where identificador(archivo) != nil && caducado(archivo, ahora) { try borrar(archivo) }
    }

    /// Los pedidos que esperan, el más antiguo primero y `maximo` como mucho. Cada uno se entrega una sola vez.
    public func recoger(maximo: Int = 32, ahora: Date = .now) throws -> [Recogido] {
        var recogidos: [Recogido] = []
        let esperan = try archivos().filter { $0.lastPathComponent.hasPrefix(Self.prefijoPedido) }
            .sorted { (escrito($0) ?? .distantPast) < (escrito($1) ?? .distantPast) }
        for archivo in esperan {
            guard let id = identificador(archivo) else { continue }
            guard !caducado(archivo, ahora) else { try borrar(archivo); continue }
            guard recogidos.count < maximo else { break }
            let tomado = carpeta.appendingPathComponent("\(Self.prefijoTomado)\(id.uuidString.lowercased()).json")
            guard rename(archivo.path, tomado.path) == 0 else { continue }
            recogidos.append(leer(tomado, id).map(Recogido.pedido) ?? .noValido(id))
            try borrar(tomado)
        }
        return recogidos
    }

    public func contestar(_ id: UUID, lectura: LecturaX) throws {
        try contestar(id, estado: "ok", mensaje: nil, lectura: lectura)
    }

    public func contestar(_ id: UUID, estado: String, mensaje: String?) throws {
        try contestar(id, estado: estado, mensaje: mensaje, lectura: LecturaX())
    }

    private func contestar(_ id: UUID, estado: String, mensaje: String?, lectura: LecturaX) throws {
        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .iso8601
        codificador.keyEncodingStrategy = .convertToSnakeCase
        let respuesta = Respuesta(versionContrato: Self.version, id: id.uuidString.lowercased(), estado: estado, mensaje: mensaje,
                                  perfil: lectura.perfil, publicaciones: lectura.publicaciones.map(Publicacion.init))
        try EscrituraAtomicaX.publicar(try codificador.encode(respuesta),
                                       en: carpeta.appendingPathComponent("\(Self.prefijoRespuesta)\(id.uuidString.lowercased()).json"))
    }

    // MARK: - Archivos

    private struct Entrada: Decodable {
        let version_contrato: Int
        let accion: String
        let valor: String
        let recientes: Bool?
        let limite: Int?
    }

    private struct Respuesta: Encodable {
        let versionContrato: Int
        let id: String
        let estado: String
        let mensaje: String?
        let perfil: PerfilX?
        let publicaciones: [Publicacion]
    }

    private struct Publicacion: Encodable {
        let id, enlace, autor, texto: String
        let fecha: Date?
        let respuestas, reposts, meGusta, vistas: Int?
        let medios, enlaces: [URL]
        let cita: CitaX?

        init(_ leida: PublicacionLeidaX) {
            let p = leida.captura
            (id, enlace, autor, texto, fecha) = (p.identificador, p.urlCanonica, p.usuario, p.texto, p.fecha)
            (respuestas, reposts, meGusta, vistas) = (leida.cifras.respuestas, leida.cifras.reposts, leida.cifras.meGusta, leida.cifras.vistas)
            (medios, enlaces, cita) = (p.medios, p.enlaces.map(\.url), p.cita)
        }
    }

    private func leer(_ archivo: URL, _ id: UUID) -> PedidoLecturaX? {
        do {
            guard let datos = try Self.contenido(archivo) else { return nil }
            let entrada = try JSONDecoder().decode(Entrada.self, from: datos)
            guard entrada.version_contrato == Self.version else { return nil }
            let peticion: PeticionX? = switch entrada.accion {
            case "buscar": .busqueda(entrada.valor, recientes: entrada.recientes ?? true)
            case "perfil": .perfil(de: entrada.valor)
            case "publicaciones": .publicaciones(de: entrada.valor)
            case "hilo": .hilo(de: entrada.valor)
            default: nil
            }
            return peticion.map { PedidoLecturaX(id: id, peticion: $0, limite: min(max(1, entrada.limite ?? 20), 100)) }
        } catch {
            return nil
        }
    }

    /// Lo que hay dentro si es un archivo normal que no pasa del máximo; un enlace simbólico no se sigue.
    private static func contenido(_ archivo: URL) throws -> Data? {
        let descriptor = open(archivo.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let fichero = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var datos = stat()
        guard fstat(descriptor, &datos) == 0, datos.st_mode & S_IFMT == S_IFREG, datos.st_size <= maximoBytes else { return nil }
        return try fichero.read(upToCount: maximoBytes)
    }

    /// Solo archivos normales: un enlace simbólico no se sigue.
    private func archivos() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            .filter {
                do {
                    let v = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    return v.isRegularFile == true && v.isSymbolicLink != true
                } catch { return false }
            }
    }

    private func identificador(_ archivo: URL) -> UUID? {
        guard archivo.pathExtension == "json" else { return nil }
        let nombre = archivo.deletingPathExtension().lastPathComponent
        for prefijo in [Self.prefijoPedido, Self.prefijoTomado, Self.prefijoRespuesta] where nombre.hasPrefix(prefijo) {
            return UUID(uuidString: String(nombre.dropFirst(prefijo.count)))
        }
        return nil
    }

    private func escrito(_ archivo: URL) -> Date? {
        do { return try archivo.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate } catch { return nil }
    }

    private func caducado(_ archivo: URL, _ ahora: Date) -> Bool {
        escrito(archivo).map { ahora.timeIntervalSince($0) > Self.caducidad } ?? true
    }

    private func borrar(_ archivo: URL) throws { try FileManager.default.removeItem(at: archivo) }
}
