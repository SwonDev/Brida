//
//  ArchivosGeneracion.swift — archivos de una generación que la app escribe sin el backend
//

import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import OSLog
import UniformTypeIdentifiers

public enum ArchivosGeneracion {
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "generaciones-locales")

    /// Prepara una generación en una carpeta oculta y la publica en `final` solo cuando está
    /// completa: la Galería nunca ve una a medias, y si algo falla no queda nada.
    public static func publicar<Resultado>(
        en final: URL, prefijo: String,
        _ preparar: (_ temporal: URL) async throws -> Resultado
    ) async throws -> Resultado {
        let temporal = final.deletingLastPathComponent()
            .appendingPathComponent(".\(prefijo)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        var publicada = false
        defer { if !publicada { retirarTemporal(temporal) } }
        let resultado = try await preparar(temporal)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temporal, to: final)
        publicada = true
        return resultado
    }

    /// Retira la carpeta temporal de un trabajo fallido o cancelado sin ocultar el fallo.
    static func retirarTemporal(_ temporal: URL) {
        do {
            try FileManager.default.removeItem(at: temporal)
        } catch {
            registro.error("No se pudo retirar la carpeta temporal: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Tamaño y SHA-256 sin cargar el archivo entero en memoria.
    public static func huella(_ url: URL) throws -> (Int, String) {
        let gestor = FileManager.default
        let atributos = try gestor.attributesOfItem(atPath: url.path)
        let tamano = (atributos[.size] as? NSNumber)?.intValue ?? 0
        let manejador = try FileHandle(forReadingFrom: url)
        defer {
            do {
                try manejador.close()
            } catch {
                registro.error("No se pudo cerrar el archivo tras calcular su huella: \(error.localizedDescription, privacy: .public)")
            }
        }
        var hash = SHA256()
        while let bloque = try manejador.read(upToCount: 4 * 1024 * 1024), !bloque.isEmpty {
            hash.update(data: bloque)
        }
        return (tamano, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// Primer fotograma para la rejilla; si falla, la Galería sigue mostrando el vídeo.
    public static func guardarMiniatura(de video: URL, en destino: URL) async {
        do {
            let generador = AVAssetImageGenerator(asset: AVURLAsset(url: video))
            generador.appliesPreferredTrackTransform = true
            let imagen = try await generador.image(at: .zero).image
            try FileManager.default.createDirectory(
                at: destino.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let escritor = CGImageDestinationCreateWithURL(
                destino as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            CGImageDestinationAddImage(escritor, imagen, nil)
            guard CGImageDestinationFinalize(escritor) else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            registro.error("Sin miniatura para el vídeo: \(error.localizedDescription, privacy: .public)")
        }
    }
}
