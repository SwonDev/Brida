//
//  LectorAdjuntosAsistente.swift — convierte un adjunto en texto, en este Mac y con límites.
//
//  El archivo se lee una sola vez y se comprueba y se extrae de esa misma copia. Nada se ejecuta ni sale a
//  Internet: el PDF lo abre PDFKit y el texto de las imágenes lo reconoce Vision.
//

import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

public nonisolated enum ErrorLecturaAdjunto: Error, Equatable, Sendable, CaseIterable {
    case ilegible, vacio, demasiadoGrande, noCoincide, cifrado, contenidoActivo, danado, sinTexto
    case demasiadasPaginas, demasiadoTexto, imagenDemasiadoGrande, sinPermiso

    /// Qué pasa con «nombre» y qué puede hacer la persona.
    public func mensaje(_ nombre: String) -> String {
        let (clave, respaldo) = switch self {
        case .ilegible: ("ilegible", "«%@» no se ha podido abrir. Comprueba que es un archivo normal y vuelve a adjuntarlo.")
        case .vacio: ("vacio", "«%@» está vacío. Escribe algo dentro o adjunta otro archivo.")
        case .demasiadoGrande: ("demasiado-grande", "«%@» ocupa demasiado al abrirlo. Adjunta una copia más pequeña.")
        case .noCoincide: ("no-coincide", "El contenido de «%@» no corresponde a su tipo de archivo. Comprueba la extensión o guarda el archivo en el formato correcto.")
        case .cifrado: ("cifrado", "«%@» está protegido con contraseña. Guarda una copia sin contraseña y adjúntala.")
        case .contenidoActivo: ("contenido-activo", "«%@» lleva programas, acciones automáticas o archivos incrustados. Imprímelo como PDF y adjunta esa copia.")
        case .danado: ("danado", "«%@» está dañado o usa un formato que Brida no puede comprobar. Ábrelo y guarda una copia nueva, o adjunta otro archivo.")
        case .sinTexto: ("sin-texto", "No hay texto legible en «%@». Adjunta un archivo con texto o una imagen más nítida.")
        case .demasiadasPaginas: ("demasiadas-paginas", "«%@» tiene demasiadas páginas. Adjunta solo las que necesites.")
        case .demasiadoTexto: ("demasiado-texto", "«%@» tiene demasiado texto. Adjunta solo la parte que necesites.")
        case .imagenDemasiadoGrande: ("imagen-demasiado-grande", "«%@» tiene demasiados píxeles. Adjunta una copia más pequeña.")
        case .sinPermiso: ("sin-permiso", "Brida no tiene permiso para leer «%@». Concede permiso de lectura o copia el archivo a una carpeta accesible y vuelve a adjuntarlo.")
        }
        return TextosBrida.texto("asistente.adjuntos.error.\(clave)", respaldo: respaldo, argumentos: [nombre])
    }
}

public nonisolated struct LimitesLecturaAdjunto: Sendable {
    public var bytes = 32 * 1024 * 1024
    public var paginas = 100
    /// Páginas sin texto, como las escaneadas, que se leen reconociendo su imagen.
    public var paginasReconocidas = 10
    /// Se cuentan como los cuenta el backend: una letra con mil tildes ocupa mil.
    public var caracteres = 32_000
    /// Con más texto del que cabe: `true` se queda con el principio y el final; `false` lo rechaza.
    public var recorta = false

    public init() {}
}

public nonisolated enum LectorAdjuntosAsistente {
    /// Reconoce el texto de una imagen. Se sustituye en las pruebas.
    public typealias Reconocedor = @Sendable (CGImage, CGImagePropertyOrientation) throws -> String

    static let ladoMaximo = 8192
    static let pixelesMaximos = 40_000_000

    public static func leer(
        _ fuente: FuenteAdjunto, tipo: TipoAdjuntoAsistente, limites: LimitesLecturaAdjunto = .init(),
        reconocer: Reconocedor = reconocerTexto
    ) throws(ErrorLecturaAdjunto) -> String {
        let datos: Data
        var formato: UTType?
        switch fuente {
        case let .pegado(pegado): datos = pegado
        case let .archivo(url):
            datos = try contenido(de: url, maximo: limites.bytes)
            formato = UTType(filenameExtension: url.pathExtension.lowercased())
        }
        guard !datos.isEmpty else { throw .vacio }
        guard datos.count <= limites.bytes else { throw .demasiadoGrande }
        let texto = switch tipo {
        case .texto, .log: try textoPlano(datos)
        case .configuracion: try textoPlano(listaDePropiedades(datos) ?? datos)
        case .informeCierre: try textoDePDF(datos, limites: limites, reconocer: reconocer)
        case .captura: try textoDeImagen(datos, formato: formato, reconocer: reconocer)
        }
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { throw .sinTexto }
        guard limpio.unicodeScalars.count > limites.caracteres else { return limpio }
        guard limites.recorta else { throw .demasiadoTexto }
        return recortado(limpio, a: limites.caracteres)
    }

    // MARK: Lectura

    /// Lee hasta el final con tope. Un enlace simbólico o algo que no sea un archivo no se abre.
    static func contenido(de origen: URL, maximo: Int) throws(ErrorLecturaAdjunto) -> Data {
        let url = origen.standardizedFileURL
        let acceso = url.startAccessingSecurityScopedResource()
        defer { if acceso { url.stopAccessingSecurityScopedResource() } }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            let codigo = errno
            throw codigo == EACCES || codigo == EPERM ? .sinPermiso : .ilegible
        }
        let archivo = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var ficha = stat()
        guard fstat(descriptor, &ficha) == 0, ficha.st_mode & S_IFMT == S_IFREG else { throw .ilegible }
        guard ficha.st_size <= maximo else { throw .demasiadoGrande }
        var datos = Data()
        do {
            while datos.count <= maximo, let tramo = try archivo.read(upToCount: 1024 * 1024), !tramo.isEmpty {
                datos.append(tramo)
            }
        } catch { throw .ilegible }
        guard datos.count <= maximo else { throw .demasiadoGrande }
        return datos
    }

    /// UTF-8, UTF-16 con marca o, si no, el juego de caracteres occidental de los registros antiguos.
    private static func textoPlano(_ datos: Data) throws(ErrorLecturaAdjunto) -> String {
        let marcas: [[UInt8]] = [[0xFF, 0xFE], [0xFE, 0xFF]]
        let codificaciones: [String.Encoding] = marcas.contains { datos.starts(with: $0) } ? [.utf16] : [.utf8, .windowsCP1252]
        guard let texto = codificaciones.lazy.compactMap({ String(data: datos, encoding: $0) }).first,
              !texto.unicodeScalars.contains(where: { $0.value == 0 }) else { throw .noCoincide }
        return texto.hasPrefix("\u{FEFF}") ? String(texto.dropFirst()) : texto
    }

    /// Los ajustes de macOS suelen ir en binario: se pasan a su forma de texto.
    private static func listaDePropiedades(_ datos: Data) -> Data? {
        guard datos.starts(with: Array("bplist".utf8)) else { return nil }
        do {
            let lista = try PropertyListSerialization.propertyList(from: datos, format: nil)
            return try PropertyListSerialization.data(fromPropertyList: lista, format: .xml, options: 0)
        } catch { return nil }
    }

    static func recortado(_ texto: String, a maximo: Int) -> String {
        let mitad = maximo / 2
        let aviso = TextosBrida.texto("asistente.adjuntos.recorte", respaldo: "[… %@ caracteres omitidos …]",
                                      argumentos: ["\(texto.unicodeScalars.count - 2 * mitad)"])
        return [String(texto.unicodeScalars.prefix(mitad)), aviso, String(texto.unicodeScalars.suffix(mitad))]
            .joined(separator: "\n")
    }

    // MARK: PDF

    private static func textoDePDF(
        _ datos: Data, limites: LimitesLecturaAdjunto, reconocer: Reconocedor
    ) throws(ErrorLecturaAdjunto) -> String {
        try InspectorPDF.revisar(datos)
        guard let documento = PDFDocument(data: datos), documento.pageCount > 0 else { throw .danado }
        guard !documento.isEncrypted, !documento.isLocked else { throw .cifrado }
        guard documento.pageCount <= limites.paginas else { throw .demasiadasPaginas }
        var paginas: [String] = []
        var caracteres = 0
        var reconocidas = 0
        for indice in 0..<documento.pageCount {
            guard let pagina = documento.page(at: indice) else { throw .danado }
            var texto = (pagina.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if texto.isEmpty, reconocidas < limites.paginasReconocidas, let imagen = imagen(de: pagina) {
                reconocidas += 1
                do { texto = try reconocer(imagen, .up) } catch { throw .ilegible }
            }
            guard !texto.isEmpty else { continue }
            caracteres += texto.unicodeScalars.count
            guard limites.recorta || caracteres <= limites.caracteres else { throw .demasiadoTexto }
            paginas.append(TextosBrida.texto("asistente.adjuntos.pagina", respaldo: "[Página %@]\n%@",
                                             argumentos: ["\(indice + 1)", texto]))
        }
        return paginas.joined(separator: "\n\n")
    }

    /// La página dibujada a unos 200 ppp, bastante para leerla.
    private static func imagen(de pagina: PDFPage) -> CGImage? {
        let caja = pagina.bounds(for: .cropBox)
        let mayor = max(caja.width, caja.height)
        guard mayor.isFinite, mayor > 0, min(caja.width, caja.height) > 0 else { return nil }
        let escala = min(200.0 / 72, 2400 / mayor)
        let giro = pagina.rotation % 180 != 0
        let ancho = Int((giro ? caja.height : caja.width) * escala)
        let alto = Int((giro ? caja.width : caja.height) * escala)
        guard ancho > 0, alto > 0,
              let lienzo = CGContext(data: nil, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        lienzo.setFillColor(CGColor(gray: 1, alpha: 1))
        lienzo.fill(CGRect(x: 0, y: 0, width: ancho, height: alto))
        lienzo.scaleBy(x: escala, y: escala)
        pagina.draw(with: .cropBox, to: lienzo)
        return lienzo.makeImage()
    }

    // MARK: Imágenes

    private static func textoDeImagen(
        _ datos: Data, formato: UTType?, reconocer: Reconocedor
    ) throws(ErrorLecturaAdjunto) -> String {
        guard let origen = CGImageSourceCreateWithData(datos as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let tipo = CGImageSourceGetType(origen).flatMap({ UTType($0 as String) }) else { throw .danado }
        if let formato, tipo != formato { throw .noCoincide }
        let imagenes = CGImageSourceGetCount(origen)
        guard imagenes > 0 else { throw .danado }
        guard imagenes == 1 else { throw .noCoincide }
        guard let ficha = CGImageSourceCopyPropertiesAtIndex(origen, 0, nil) as? [CFString: Any],
              let ancho = ficha[kCGImagePropertyPixelWidth] as? Int, let alto = ficha[kCGImagePropertyPixelHeight] as? Int,
              ancho > 0, alto > 0 else { throw .danado }
        guard ancho <= ladoMaximo, alto <= ladoMaximo, ancho * alto <= pixelesMaximos else { throw .imagenDemasiadoGrande }
        guard estaEntera(datos, tipo: tipo),
              let imagen = CGImageSourceCreateImageAtIndex(origen, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatus(origen) == .statusComplete,
              CGImageSourceGetStatusAtIndex(origen, 0) == .statusComplete else { throw .danado }
        let orientacion = (ficha[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init) ?? .up
        do { return try reconocer(imagen, orientacion) } catch { throw .ilegible }
    }

    /// ImageIO rellena en gris lo que falta de una imagen cortada y casi nunca avisa. Se comprueba que el archivo
    /// llega hasta donde él mismo declara; TIFF y GIF no hace falta, porque cortados no se abren.
    private static func estaEntera(_ datos: Data, tipo: UTType) -> Bool {
        let bytes = [UInt8](datos)
        func numero(_ posicion: Int, _ cuantos: Int, menorPrimero: Bool = false) -> Int? {
            guard posicion + cuantos <= bytes.count else { return nil }
            let tramo = bytes[posicion..<(posicion + cuantos)]
            return Int(exactly: (menorPrimero ? Array(tramo.reversed()) : Array(tramo)).reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        }
        switch tipo {
        case .png:
            var posicion = 8
            while let largo = numero(posicion, 4), posicion + 12 + largo <= bytes.count {
                if bytes[(posicion + 4)..<(posicion + 8)].elementsEqual("IEND".utf8) { return true }
                posicion += 12 + largo
            }
            return false
        case .jpeg:
            // La miniatura lleva su propia marca de fin: la buena va después del último tramo de datos.
            guard let datosImagen = datos.range(of: Data([0xFF, 0xDA]), options: .backwards),
                  let fin = datos.range(of: Data([0xFF, 0xD9]), options: .backwards) else { return false }
            return fin.lowerBound > datosImagen.lowerBound
        case .webP: return numero(4, 4, menorPrimero: true).map { $0 + 8 <= bytes.count } ?? false
        case .bmp: return numero(2, 4, menorPrimero: true).map { $0 <= bytes.count } ?? false
        case .heic:
            var posicion = 0
            while posicion < bytes.count {
                guard var largo = numero(posicion, 4) else { return false }
                if largo == 0 { return true }
                if largo == 1 { largo = numero(posicion + 8, 8) ?? 0 }
                guard largo >= 8, largo <= bytes.count - posicion else { return false }
                posicion += largo
            }
            return true
        default: return true
        }
    }

    /// Reconoce el texto en este Mac, línea a línea.
    public static func reconocerTexto(_ imagen: CGImage, _ orientacion: CGImagePropertyOrientation) throws -> String {
        let peticion = VNRecognizeTextRequest()
        peticion.recognitionLevel = .accurate
        peticion.recognitionLanguages = ["es-ES", "en-US", "zh-Hans"]
        peticion.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: imagen, orientation: orientacion).perform([peticion])
        return (peticion.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

/// Un adjunto ya leído, como lo recibe `asistir`: su nombre, su tipo y su texto. Nunca lleva la ruta.
public nonisolated struct ContenidoAdjuntoAsistente: Codable, Sendable, Equatable {
    public let nombre: String
    public let tipo: String
    public let texto: String
}

extension LectorAdjuntosAsistente {
    /// Texto que cabe entre todos los adjuntos de una consulta sin llenar el contexto de un modelo local.
    static let caracteresPorConsulta = 24_000

    /// Lee los adjuntos de una consulta fuera del hilo principal. El primero que falla la detiene y dice por qué.
    @concurrent
    public static func leerTodos(
        _ adjuntos: [AdjuntoAsistente], reconocer: @escaping Reconocedor = reconocerTexto
    ) async throws(ErrorAdjuntoAsistente) -> [ContenidoAdjuntoAsistente] {
        var limites = LimitesLecturaAdjunto()
        limites.recorta = true
        limites.caracteres = caracteresPorConsulta / max(1, adjuntos.count)
        var leidos: [ContenidoAdjuntoAsistente] = []
        for adjunto in adjuntos {
            guard let fuente = adjunto.fuente else {
                throw ErrorAdjuntoAsistente(mensaje: ErrorLecturaAdjunto.ilegible.mensaje(adjunto.nombre))
            }
            do {
                let texto = try leer(fuente, tipo: adjunto.tipo, limites: limites, reconocer: reconocer)
                leidos.append(ContenidoAdjuntoAsistente(nombre: String(adjunto.nombre.unicodeScalars.suffix(120)),
                                                        tipo: adjunto.tipo.rawValue, texto: texto))
            } catch {
                throw ErrorAdjuntoAsistente(mensaje: error.mensaje(adjunto.nombre))
            }
        }
        return leidos
    }
}
