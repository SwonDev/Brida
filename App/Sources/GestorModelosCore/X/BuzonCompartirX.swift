//
//  BuzonCompartirX.swift — buzón del App Group entre la extensión de compartir y la app
//
//  La extensión vive en su sandbox y no puede escribir en el almacén de la app: deposita cada
//  envío en `X/buzon-compartir/<UUID>.json` dentro del App Group y la app lo recoge al arrancar
//  y al activarse. Así funciona aunque Brida estuviera cerrada.
//
//  Lo que hay en el buzón no es fiable. Solo se miran archivos regulares con nombre UUID, sin
//  seguir enlaces simbólicos, con un tope de tamaño y otro de elementos por pasada.
//

import Darwin
import Foundation
import Security

public enum BuzonCompartirX {
    static let carpeta = "X/buzon-compartir"
    static let carpetaApartados = "apartados"
    static let carpetaEnProceso = "en-proceso"

    /// Cabe el texto máximo aunque el JSON escape cada escalar.
    static let maximoBytesElemento = 256 * 1_024
    /// Lo que pase de aquí espera a la siguiente pasada.
    static let maximoPorPasada = 100

    public enum Fallo: Error, Equatable, Sendable {
        /// El archivo no contiene un envío válido.
        case elementoCorrupto
    }

    /// Contenedor del App Group con el que está firmado este proceso, o `nil` si la firma no
    /// declara ninguno. El identificador se lee de la propia firma: con equipo lleva su prefijo.
    public static func contenedorFirmado() -> URL? {
        guard let tarea = SecTaskCreateFromSelf(nil),
              let valor = SecTaskCopyValueForEntitlement(
                  tarea, "com.apple.security.application-groups" as CFString, nil),
              let grupo = (valor as? [String])?.first else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: grupo)
    }

    /// Las copias de prueba y de capturas llevan el mismo App Group que la Brida del usuario: lo que depositaran
    /// acabaría entre sus guardados.
    public static func esDePruebas(_ identificador: String?) -> Bool {
        identificador?.split(separator: ".").contains { $0 == "pruebas" || $0.hasPrefix("capturas-") } == true
    }

    public static func directorio(en contenedor: URL) -> URL {
        contenedor.appendingPathComponent(carpeta, isDirectory: true)
    }

    /// Deposita el envío con escritura atómica: nunca deja un archivo a medias.
    @discardableResult
    public static func depositar(_ envio: EnvioCompartidoX, en buzon: URL) throws -> URL {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys]
        let destino = buzon.appendingPathComponent("\(UUID().uuidString).json")
        try EscrituraAtomicaX.publicar(try codificador.encode(envio), en: destino)
        return destino
    }

    /// `true` solo si la ruta no existe. Una carpeta que macOS no deja mirar no falta.
    public static func falta(_ url: URL) -> Bool {
        var datos = stat()
        return lstat(url.path, &datos) != 0 && errno == ENOENT
    }

    /// Envíos pendientes, en orden estable y con tope. Lo que no tiene nombre de envío se ignora.
    public static func elementos(en buzon: URL) throws -> [URL] {
        guard !falta(buzon) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: buzon.path)
            .filter(esNombreDeEnvio)
            .sorted()
            .prefix(maximoPorPasada)
            .map { buzon.appendingPathComponent($0) }
    }

    private static func esNombreDeEnvio(_ nombre: String) -> Bool {
        nombre.hasSuffix(".json") && UUID(uuidString: String(nombre.dropLast(5))) != nil
    }

    /// Lee y vuelve a validar el envío: del archivo solo salen un enlace a X y un texto acotados.
    public static func leer(_ archivo: URL) throws(Fallo) -> EnvioCompartidoX {
        guard let datos = leerAcotado(archivo) else { throw .elementoCorrupto }
        let envio: EnvioCompartidoX
        do {
            envio = try JSONDecoder().decode(EnvioCompartidoX.self, from: datos)
        } catch {
            throw .elementoCorrupto
        }
        guard envio.version == EnvioCompartidoX.versionActual,
              case let .success(valido) = ValidadorCompartidoX.validar(url: envio.url, texto: envio.texto) else {
            throw .elementoCorrupto
        }
        return valido
    }

    /// `O_NONBLOCK` evita que una tubería con nombre de envío deje la lectura esperando.
    private static func leerAcotado(_ archivo: URL) -> Data? {
        let descriptor = open(archivo.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var datosArchivo = stat()
        guard fstat(descriptor, &datosArchivo) == 0, datosArchivo.st_mode & S_IFMT == S_IFREG,
              datosArchivo.st_size <= maximoBytesElemento else { return nil }
        var datos = Data(count: maximoBytesElemento + 1)
        var leidos = 0
        while leidos < datos.count {
            let cantidad = datos.withUnsafeMutableBytes { bytes in
                read(descriptor, bytes.baseAddress?.advanced(by: leidos), bytes.count - leidos)
            }
            if cantidad < 0, errno == EINTR { continue }
            guard cantidad >= 0 else { return nil }
            if cantidad == 0 { break }
            leidos += cantidad
        }
        return leidos <= maximoBytesElemento ? datos.prefix(leidos) : nil
    }

    /// Reclama un envío con un cambio de nombre, que es atómico: otra pasada simultánea no lo
    /// procesa dos veces. `nil` si ya se lo llevó otra; si no se puede mover, sigue pendiente.
    public static func reclamar(_ archivo: URL, en buzon: URL) throws -> URL? {
        do {
            return try mover(archivo, a: buzon.appendingPathComponent(carpetaEnProceso, isDirectory: true))
        } catch let error as POSIXError where error.code == .ENOENT {
            return nil
        }
    }

    /// Conserva un envío ilegible fuera del buzón, donde no estorba a los demás.
    public static func apartar(_ archivo: URL, en buzon: URL) throws {
        try mover(archivo, a: buzon.appendingPathComponent(carpetaApartados, isDirectory: true))
    }

    /// Devuelve al buzón lo que se reclamó y no se llegó a guardar: la pasada falló o Brida se
    /// cerró a mitad. Si ya se había guardado, el almacén reconoce la publicación y no la duplica.
    /// Uno que no se pueda mover no frena a los demás. Devuelve cuántos siguen reclamados.
    public static func recuperarInterrumpidos(en buzon: URL) throws -> Int {
        let enProceso = buzon.appendingPathComponent(carpetaEnProceso, isDirectory: true)
        var atascados = 0
        for archivo in try elementos(en: enProceso) {
            do {
                try mover(archivo, a: buzon)
            } catch let error as POSIXError where error.code == .ENOENT {
                continue
            } catch {
                atascados += 1
            }
        }
        return atascados
    }

    public static func borrar(_ archivo: URL) throws {
        try FileManager.default.removeItem(at: archivo)
    }

    @discardableResult
    private static func mover(_ archivo: URL, a carpeta: URL) throws -> URL {
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let destino = carpeta.appendingPathComponent(archivo.lastPathComponent)
        guard rename(archivo.path, destino.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return destino
    }
}
