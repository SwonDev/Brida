//
//  VideoGaleriaModelo.swift — datos y archivos del editor de vídeo
//
//  Un vídeo de la galería, su carpeta de generación y la escritura de la
//  captura de fotograma como una generación de imagen más. Ninguna función
//  toca el vídeo de origen: la captura y los recortes son archivos nuevos.
//

import AppKit
import Foundation
import GestorModelosCore

/// Vídeo abierto en el editor. Solo se construye desde una generación de la
/// Galería: `carpeta` es obligatoria y la captura nunca escribe fuera de
/// `generaciones/` de la biblioteca.
nonisolated struct VideoGaleriaEditable: Identifiable, Equatable, Sendable {
    let id: String
    let ruta: URL
    let titulo: String
    let carpeta: URL
    let fecha: String

    init(id: String, ruta: URL, titulo: String, carpeta: URL, fecha: String) {
        self.id = id
        self.ruta = ruta
        self.titulo = titulo
        self.carpeta = carpeta
        self.fecha = fecha
    }

    @MainActor init?(elemento: ElementoGaleria) {
        guard elemento.tipo == "video",
              let ruta = elemento.salidas.first?.ruta, !ruta.isEmpty,
              let carpeta = elemento.carpeta else { return nil }
        self.id = elemento.jobId
        self.ruta = URL(fileURLWithPath: ruta)
        self.titulo = URL(fileURLWithPath: ruta).lastPathComponent
        self.carpeta = URL(fileURLWithPath: carpeta, isDirectory: true)
        self.fecha = elemento.fechaTexto
    }

    /// Etiqueta corta para elegir el segundo vídeo: la fecha y el job, nunca
    /// el nombre de salida, que se repite entre generaciones.
    var etiquetaLista: String {
        let dia = fecha.split(separator: " ").first.map(String.init) ?? fecha
        guard !dia.isEmpty else { return ruta.lastPathComponent }
        return "\(dia) · \(id.prefix(6))"
    }

}

/// Resultado de una captura: el PNG y la generación nueva que lo contiene.
struct ResultadoCapturaFotograma: Sendable, Equatable {
    let png: URL
    let generacion: URL
}

enum ArchivosVideoGaleria {
    /// PNG a partir del fotograma extraído por AVFoundation.
    nonisolated static func datosPNG(_ imagen: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: imagen)
        return rep.representation(using: .png, properties: [:])
    }

    /// Nombre libre dentro de la carpeta, sin pisar nada: `clip.mp4`,
    /// `clip-2.mp4`, `clip-3.mp4`…
    nonisolated static func destinoUnico(carpeta: URL, nombre: String) -> URL {
        let gestor = FileManager.default
        let base = (nombre as NSString).deletingPathExtension
        let extensionArchivo = (nombre as NSString).pathExtension
        var candidato = carpeta.appendingPathComponent(nombre)
        var indice = 2
        while gestor.fileExists(atPath: candidato.path) {
            let nuevo = extensionArchivo.isEmpty
                ? "\(base)-\(indice)"
                : "\(base)-\(indice).\(extensionArchivo)"
            candidato = carpeta.appendingPathComponent(nuevo)
            indice += 1
            if indice > 999 { break }
        }
        return candidato
    }

    /// Escribe el fotograma y lo registra como generación de imagen en la
    /// galería. Si la carpeta no cuelga de `generaciones/`, no escribe nada.
    nonisolated static func capturarFotograma(datos: Data, ancho: Int, alto: Int, instante: Double,
                                  video: VideoGaleriaEditable,
                                  fecha: Date = Date()) throws -> ResultadoCapturaFotograma {
        let gestor = FileManager.default

        guard let raiz = VideoEdicionNucleo.raizGeneraciones(desdeCarpeta: video.carpeta) else {
            throw ErrorCapturaVideo.fueraDeGaleria
        }

        let identificador = VideoEdicionNucleo.identificadorCaptura(
            origen: video.id, fecha: fecha, nombre: video.ruta.lastPathComponent)
        var carpetaNueva = VideoEdicionNucleo.carpetaGeneracion(
            raiz: raiz, tipo: "imagen", fecha: fecha, identificador: identificador)
        var intento = 2
        while gestor.fileExists(atPath: carpetaNueva.path), intento < 20 {
            carpetaNueva = VideoEdicionNucleo.carpetaGeneracion(
                raiz: raiz, tipo: "imagen", fecha: fecha,
                identificador: VideoEdicionNucleo.identificadorCaptura(
                    origen: "\(video.id)-\(intento)", fecha: fecha,
                    nombre: video.ruta.lastPathComponent))
            intento += 1
        }
        try gestor.createDirectory(at: carpetaNueva, withIntermediateDirectories: true)
        let png = carpetaNueva.appendingPathComponent("fotograma.png")
        try datos.write(to: png, options: .atomic)

        let resolucion = "\(ancho)x\(alto)"
        let receta = try VideoEdicionNucleo.recetaCapturaJSON(
            rutaPNG: png.path, bytes: datos.count,
            sha256: VideoEdicionNucleo.sha256Hex(datos),
            resolucion: resolucion, rutaVideo: video.ruta.path,
            jobIdOrigen: video.id, fotograma: instante, fecha: fecha)
        try receta.write(to: carpetaNueva.appendingPathComponent("receta.json"), options: .atomic)

        return ResultadoCapturaFotograma(png: png, generacion: carpetaNueva)
    }

    /// Carpeta donde caen los recortes y exportaciones: la del vídeo.
    nonisolated static func carpetaSalida(para video: VideoGaleriaEditable) -> URL {
        video.ruta.deletingLastPathComponent()
    }
}

enum ErrorCapturaVideo: Error, LocalizedError, Sendable {
    case codificacion
    case fueraDeGaleria

    var errorDescription: String? {
        switch self {
        case .codificacion: return TextosZona02b.texto("zona02b.galeriavideogaleriamodeloswift.001")
        case .fueraDeGaleria: return TextosZona02b.texto("zona02b.galeriavideogaleriamodeloswift.002")
        }
    }
}

/// Subtítulo temporizado cargado desde un archivo local SRT o WebVTT.
struct SubtituloVideo: Equatable, Sendable {
    let inicio: Double
    let fin: Double
    let texto: String

    static func leer(_ url: URL) throws -> [SubtituloVideo] {
        let acceso = url.startAccessingSecurityScopedResource()
        defer { if acceso { url.stopAccessingSecurityScopedResource() } }
        let datos: Data
        do {
            datos = try Data(contentsOf: url)
        } catch {
            throw ErrorLecturaSubtitulos.noSePudoLeer
        }

        let contenido: String?
        if datos.starts(with: [0xFF, 0xFE]) {
            contenido = String(data: datos.dropFirst(2), encoding: .utf16LittleEndian)
        } else if datos.starts(with: [0xFE, 0xFF]) {
            contenido = String(data: datos.dropFirst(2), encoding: .utf16BigEndian)
        } else if datos.starts(with: [0xEF, 0xBB, 0xBF]) {
            contenido = String(data: datos.dropFirst(3), encoding: .utf8)
        } else {
            contenido = String(data: datos, encoding: .utf8)
                ?? String(data: datos, encoding: .windowsCP1252)
                ?? String(data: datos, encoding: .isoLatin1)
        }
        guard let contenido else { throw ErrorLecturaSubtitulos.codificacionNoCompatible }
        let subtitulos = parsear(contenido)
        guard !subtitulos.isEmpty else { throw ErrorLecturaSubtitulos.formatoNoValido }
        return subtitulos
    }

    static func parsear(_ texto: String) -> [SubtituloVideo] {
        let contenido = texto
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return contenido.components(separatedBy: "\n\n").compactMap { bloque in
            let lineas = bloque.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let indice = lineas.firstIndex(where: { $0.contains(" --> ") }) else { return nil }
            let tiempos = lineas[indice].components(separatedBy: " --> ")
            guard tiempos.count == 2,
                  let inicio = segundos(tiempos[0]), let fin = segundos(tiempos[1]),
                  fin > inicio else { return nil }
            let texto = lineas.dropFirst(indice + 1).joined(separator: "\n")
                .replacingOccurrences(of: #"<[^<>]+>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !texto.isEmpty else { return nil }
            return SubtituloVideo(inicio: inicio, fin: fin, texto: texto)
        }.sorted { $0.inicio < $1.inicio }
    }

    private static func segundos(_ valor: String) -> Double? {
        let sinEtiqueta = valor.components(separatedBy: " ").first ?? valor
        let partes = sinEtiqueta.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(partes.count), let seg = Double(partes.last ?? ""), seg.isFinite else { return nil }
        let min = Double(partes[partes.count - 2]) ?? -1
        let horas = partes.count == 3 ? (Double(partes[0]) ?? -1) : 0
        guard min >= 0, horas >= 0, seg >= 0, seg < 60 else { return nil }
        return horas * 3600 + min * 60 + seg
    }
}

private enum ErrorLecturaSubtitulos: LocalizedError {
    case noSePudoLeer
    case codificacionNoCompatible
    case formatoNoValido

    var errorDescription: String? {
        switch self {
        case .noSePudoLeer:
            TextosZona02b.texto("zona02b.galeriavideogaleriamodeloswift.003")
        case .codificacionNoCompatible:
            TextosZona02b.texto("zona02b.galeriavideogaleriamodeloswift.004")
        case .formatoNoValido:
            TextosZona02b.texto("zona02b.galeriavideogaleriamodeloswift.005")
        }
    }
}
