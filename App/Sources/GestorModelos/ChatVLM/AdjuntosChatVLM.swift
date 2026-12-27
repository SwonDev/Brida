//
//  AdjuntosChatVLM.swift — firma, errores y comprobaciones de los adjuntos del chat.
//
//  Valida cada archivo antes de admitirlo y dice, con su nombre, por qué no vale y qué hacer.
//  Los originales no se copian ni se modifican: las imágenes se leen de su ruta con ámbito de seguridad.
//

import AppKit
import CoreGraphics
import Foundation
import GestorModelosCore
import ImageIO
import UniformTypeIdentifiers

/// Tipo real de una imagen por sus primeros bytes. Amplía la firma del Estudio con HEIC y HEIF.
nonisolated enum FirmaImagenChatVLM {
    static let admitidos: Set<String> = ["image/png", "image/jpeg", "image/webp", "image/heic", "image/heif"]

    static func mime(_ cabecera: Data) -> String? {
        if let conocido = FirmaImagenEntrada.mime(cabecera) { return conocido }
        let bytes = [UInt8](cabecera.prefix(12))
        guard bytes.count >= 12,
              bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 else { return nil }
        let marca = String(decoding: bytes[8..<12], as: UTF8.self).lowercased()
        switch marca {
        case "heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs": return "image/heic"
        case "heif", "mif1", "msf1": return "image/heif"
        default: return nil
        }
    }

    static func transcodificable(_ mime: String) -> Bool {
        mime == "image/heic" || mime == "image/heif"
    }
}

/// Por qué no se ha admitido o enviado un adjunto, con el nombre visible y una acción concreta.
nonisolated enum ErrorAdjuntoChatVLM: Error, Equatable, Sendable {
    case carpeta(String)
    case enlace(String)
    case noArchivo(String)
    case vacio(String)
    case tipoNoAdmitido(String)
    case imagenInvalida(String)
    case demasiadoGrande(String, Int)
    case demasiadoTotal(Int, Int)
    case sinTextoNoVision(String)
    case duplicado(String)
    case noEncontrado(String)
    case lectura(ErrorLecturaAdjunto, String)
    case sinPermiso(String)

    var mensaje: String {
        switch self {
        case let .carpeta(nombre): TextosZona02a.t("chat.adjunto.es-carpeta", nombre)
        case let .enlace(nombre): TextosZona02a.t("chat.adjunto.enlace", nombre)
        case let .noArchivo(nombre): TextosZona02a.t("chat.adjunto.no-archivo", nombre)
        case let .vacio(nombre): TextosZona02a.t("chat.adjunto.vacio", nombre)
        case let .tipoNoAdmitido(nombre): TextosZona02a.t("chat.adjunto.tipo-no-admitido", nombre)
        case let .imagenInvalida(nombre): TextosZona02a.t("chat.adjunto.imagen-invalida", nombre)
        case let .demasiadoGrande(nombre, tamano):
            TextosZona02a.t("chat.adjunto.demasiado-grande", nombre, FormatoNumeros.bytes(tamano),
                            FormatoNumeros.bytes(ArchivoAdjuntoChatVLM.maximoBytes))
        case let .demasiadoTotal(total, maximo):
            TextosZona02a.t("chat.adjunto.demasiado-total", FormatoNumeros.bytes(total), FormatoNumeros.bytes(maximo))
        case let .sinTextoNoVision(nombre): TextosZona02a.t("chat.adjunto.sin-vision.sin-texto", nombre)
        case let .duplicado(nombre): TextosZona02a.t("chat.adjunto.duplicado", nombre)
        case let .noEncontrado(nombre): TextosZona02a.t("chat.adjunto.no-encontrado", nombre)
        case let .lectura(motivo, nombre): motivo.mensaje(nombre)
        case let .sinPermiso(nombre): TextosZona02a.t("chat.adjunto.sin-permiso", nombre)
        }
    }
}

/// Comprobaciones comunes de un archivo del chat: tipo, permiso de lectura, tamaño y cabecera.
nonisolated enum ArchivoAdjuntoChatVLM {
    static let maximoBytes = 8 * 1024 * 1024
    static let ladoMaximo = 8192
    static let pixelesMaximos = 40_000_000
    static let extensionesImagen: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "heif"]

    struct Inspeccion: Sendable {
        let tamano: Int
        let cabecera: Data
    }

    static func inspeccionar(_ origen: URL, soloGeneraciones: Bool = false,
                             maximo: Int = maximoBytes) throws(ErrorAdjuntoChatVLM) -> Inspeccion {
        let url: URL
        if soloGeneraciones {
            guard let dentro = GaleriaGeneraciones.dentro(origen.path) else {
                throw .imagenInvalida(origen.lastPathComponent)
            }
            url = dentro
        } else {
            url = origen.standardizedFileURL
        }
        let acceso = url.startAccessingSecurityScopedResource()
        defer { if acceso { url.stopAccessingSecurityScopedResource() } }
        let nombre = origen.lastPathComponent

        var ficha = stat()
        let examinado = url.withUnsafeFileSystemRepresentation { ruta -> Int32 in
            guard let ruta else { return -1 }
            return lstat(ruta, &ficha)
        }
        guard examinado == 0 else {
            let codigo = errno
            if codigo == EACCES || codigo == EPERM { throw .sinPermiso(nombre) }
            if codigo == ENOENT || codigo == ENOTDIR { throw .noEncontrado(nombre) }
            throw .lectura(.ilegible, nombre)
        }
        switch ficha.st_mode & S_IFMT {
        case S_IFDIR: throw .carpeta(nombre)
        case S_IFLNK: throw .enlace(nombre)
        case S_IFREG: break
        default: throw .noArchivo(nombre)
        }

        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            let codigo = errno
            if codigo == EACCES || codigo == EPERM { throw .sinPermiso(nombre) }
            if codigo == ENOENT { throw .noEncontrado(nombre) }
            if codigo == ELOOP { throw .enlace(nombre) }
            throw .lectura(.ilegible, nombre)
        }
        defer { close(descriptor) }
        var abierta = stat()
        guard fstat(descriptor, &abierta) == 0, abierta.st_mode & S_IFMT == S_IFREG else {
            throw .lectura(.ilegible, nombre)
        }
        guard abierta.st_size > 0 else { throw .vacio(nombre) }
        guard abierta.st_size <= maximo else { throw .demasiadoGrande(nombre, Int(abierta.st_size)) }
        var cabecera = [UInt8](repeating: 0, count: 12)
        let leidos = cabecera.withUnsafeMutableBytes { buffer in
            read(descriptor, buffer.baseAddress, buffer.count)
        }
        guard leidos > 0 else { throw .lectura(.ilegible, nombre) }
        return Inspeccion(tamano: Int(abierta.st_size), cabecera: Data(cabecera.prefix(leidos)))
    }
}

/// Lee del archivo original una imagen admitida y prepara su contenido para la petición.
enum ValidadorImagenChatVLM {
    static func referencia(_ origen: URL, soloGeneraciones: Bool = false) throws(ErrorAdjuntoChatVLM) -> ReferenciaImagenConversacionVLM {
        let inspeccion = try ArchivoAdjuntoChatVLM.inspeccionar(origen, soloGeneraciones: soloGeneraciones)
        let nombre = origen.lastPathComponent
        let url: URL
        if soloGeneraciones {
            guard let dentro = GaleriaGeneraciones.dentro(origen.path) else { throw .imagenInvalida(nombre) }
            url = dentro
        } else {
            url = origen.standardizedFileURL
        }
        guard let mime = FirmaImagenChatVLM.mime(inspeccion.cabecera), FirmaImagenChatVLM.admitidos.contains(mime) else {
            throw .imagenInvalida(nombre)
        }
        let acceso = url.startAccessingSecurityScopedResource()
        defer { if acceso { url.stopAccessingSecurityScopedResource() } }
        guard let fuente = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(fuente) == 1,
              let propiedades = CGImageSourceCopyPropertiesAtIndex(fuente, 0, nil) as? [CFString: Any],
              let ancho = propiedades[kCGImagePropertyPixelWidth] as? Int,
              let alto = propiedades[kCGImagePropertyPixelHeight] as? Int,
              ancho > 0, alto > 0 else {
            throw .imagenInvalida(nombre)
        }
        guard ancho <= ArchivoAdjuntoChatVLM.ladoMaximo, alto <= ArchivoAdjuntoChatVLM.ladoMaximo,
              ancho * alto <= ArchivoAdjuntoChatVLM.pixelesMaximos else {
            throw .lectura(.imagenDemasiadoGrande, nombre)
        }
        let bookmark = try? url.bookmarkData(options: .withSecurityScope,
                                             includingResourceValuesForKeys: nil, relativeTo: nil)
        return ReferenciaImagenConversacionVLM(ruta: url.path, nombre: nombre, mime: mime, bookmark: bookmark)
    }

    static func previsualizar(_ referencia: ReferenciaImagenConversacionVLM) -> NSImage? {
        let url: URL
        if let pegada = ImagenesPegadasChat().propia(referencia.ruta) {
            url = pegada
        } else if let bookmark = referencia.bookmark {
            var obsoleto = false
            guard let resuelta = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope],
                                          relativeTo: nil, bookmarkDataIsStale: &obsoleto), !obsoleto else { return nil }
            url = resuelta
        } else {
            url = URL(fileURLWithPath: referencia.ruta)
        }
        let acceso = url.startAccessingSecurityScopedResource()
        defer { if acceso { url.stopAccessingSecurityScopedResource() } }
        return NSImage(contentsOf: url)
    }
}

/// Convierte una imagen HEIC o HEIF en JPEG de un tamaño que quepa en la petición.
nonisolated enum ImagenChatVLM {
    static func transcodificarAJPEG(_ datos: Data, nombre: String, maximo: Int) throws(ErrorAdjuntoChatVLM) -> Data {
        guard let fuente = CGImageSourceCreateWithData(datos as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(fuente) == 1,
              let propiedades = CGImageSourceCopyPropertiesAtIndex(fuente, 0, nil) as? [CFString: Any],
              let ancho = propiedades[kCGImagePropertyPixelWidth] as? Int,
              let alto = propiedades[kCGImagePropertyPixelHeight] as? Int,
              ancho > 0, alto > 0 else {
            throw .imagenInvalida(nombre)
        }
        guard ancho <= ArchivoAdjuntoChatVLM.ladoMaximo, alto <= ArchivoAdjuntoChatVLM.ladoMaximo,
              ancho * alto <= ArchivoAdjuntoChatVLM.pixelesMaximos else {
            throw .lectura(.imagenDemasiadoGrande, nombre)
        }
        let intentos: [(lado: Int, calidad: Double)] = [(4096, 0.85), (4096, 0.65), (3072, 0.6), (2048, 0.5)]
        var ultimo = datos.count
        for intento in intentos {
            let opciones: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: intento.lado,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let imagen = CGImageSourceCreateThumbnailAtIndex(fuente, 0, opciones as CFDictionary) else {
                throw .imagenInvalida(nombre)
            }
            let salida = NSMutableData()
            guard let destino = CGImageDestinationCreateWithData(salida, "public.jpeg" as CFString, 1, nil) else {
                throw .imagenInvalida(nombre)
            }
            CGImageDestinationAddImage(destino, imagen,
                                       [kCGImageDestinationLossyCompressionQuality: intento.calidad] as CFDictionary)
            guard CGImageDestinationFinalize(destino) else { throw .imagenInvalida(nombre) }
            let jpeg = salida as Data
            if jpeg.count <= maximo { return jpeg }
            ultimo = jpeg.count
        }
        throw .demasiadoGrande(nombre, ultimo)
    }
}
