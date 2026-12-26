//
//  EnsambladorVideoFFmpeg.swift — ensambla clips reales con una sola pasada
//
//  Sondea los clips con ffprobe, comprueba el espacio, normaliza resolución/fps/audio
//  en el mismo grafo de FFmpeg y escribe la generación en la Galería con su receta.
//  Todo el trabajo va en una carpeta oculta temporal: si se cancela o falla, no
//  queda ningún parcial ni una generación a medias.
//

import Foundation
import OSLog

public struct ResultadoEnsamblado: Sendable, Equatable {
    public let jobId: String
    public let carpeta: URL
    public let salida: URL
    public let duracion: Double
    public let ancho: Int
    public let alto: Int
    public let fps: Double
    public let formato: FormatoEnsambladoVideo

    public init(jobId: String, carpeta: URL, salida: URL, duracion: Double,
                ancho: Int, alto: Int, fps: Double, formato: FormatoEnsambladoVideo) {
        self.jobId = jobId
        self.carpeta = carpeta
        self.salida = salida
        self.duracion = duracion
        self.ancho = ancho
        self.alto = alto
        self.fps = fps
        self.formato = formato
    }
}

public final class EnsambladorVideoFFmpeg: @unchecked Sendable {
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "ensamblado-video")

    private let ffmpeg: URL
    private let ffprobe: URL
    private let candado = NSLock()
    private var exportador: ExportadorVideoFFmpeg?

    public init(ejecutable: URL, ffprobe: URL) {
        self.ffmpeg = ejecutable
        self.ffprobe = ffprobe
    }

    /// Cancela el FFmpeg en curso; la carpeta temporal la retira `ensamblar` al salir.
    public func cancelar() {
        conCandado { exportador }?.cancelar()
    }

    /// `NSLock` no se puede usar directamente en un contexto async (macOS 27).
    private func conCandado<T>(_ cuerpo: () -> T) -> T {
        candado.lock()
        defer { candado.unlock() }
        return cuerpo()
    }

    /// Ensambla los clips en una generación nueva bajo `raizGeneraciones/video/<fecha>/<job_id>`.
    /// `espacioLibre` se inyecta en las pruebas para simular un disco lleno.
    public func ensamblar(clips: [ClipEnsamblado],
                          formato: FormatoEnsambladoVideo,
                          raizGeneraciones: URL,
                          fecha: Date = Date(),
                          espacioLibre: (() -> Int64?)? = nil,
                          alProgreso: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ResultadoEnsamblado {
        guard clips.count >= 2 else { throw ErrorEnsambladoVideo.menosDeDosClips }
        let raiz = raizGeneraciones.resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.fileExists(atPath: raiz.path, isDirectory: nil) else {
            throw ErrorEnsambladoVideo.fueraDeGaleria
        }
        for clip in clips {
            let ruta = clip.ruta.resolvingSymlinksInPath().standardizedFileURL
            guard ruta.path.hasPrefix(raiz.path + "/") else { throw ErrorEnsambladoVideo.fueraDeGaleria }
            guard FileManager.default.fileExists(atPath: ruta.path) else {
                throw ErrorEnsambladoVideo.archivoNoEncontrado(clip.titulo)
            }
        }

        var infos: [InfoClipEnsamblado] = []
        for clip in clips {
            infos.append(try sondear(clip, ffprobe: ffprobe))
        }
        let objetivo = EnsambladoVideoNucleo.objetivo(infos)
        let duracion = EnsambladoVideoNucleo.duracionTotal(infos)
        let necesario = EnsambladoVideoNucleo.espacioNecesario(clips: clips, infos: infos)
        let libre = espacioLibre?() ?? Self.espacioLibre(en: raiz)
        if let libre, libre < necesario {
            throw ErrorEnsambladoVideo.sinEspacio(necesario: necesario, libre: libre)
        }

        let jobId = EnsambladoVideoNucleo.identificador(clips: clips, fecha: fecha, formato: formato)
        let final = VideoEdicionNucleo.carpetaGeneracion(
            raiz: raiz, tipo: "video", fecha: fecha, identificador: jobId)
        let carpetaDia = final.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: carpetaDia, withIntermediateDirectories: true)
        let temporal = carpetaDia.appendingPathComponent(".ensamblado-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)

        var movido = false
        defer {
            if !movido { ArchivosGeneracion.retirarTemporal(temporal) }
            conCandado { exportador = nil }
        }

        let salidaTemporal = temporal.appendingPathComponent("salida.\(formato.extensionArchivo)")
        let argumentos = EnsambladoVideoNucleo.argumentosFFmpeg(
            clips: clips.map(\.ruta), infos: infos, salida: salidaTemporal, formato: formato,
            ancho: objetivo.ancho, alto: objetivo.alto, fps: objetivo.fps,
            etiquetas: clips.map(\.id))
        let trabajo = ExportadorVideoFFmpeg(
            ejecutable: ffmpeg, argumentos: argumentos, duracionSalida: duracion, alProgreso: alProgreso)
        conCandado { exportador = trabajo }

        do {
            try await trabajo.ejecutar()
        } catch ErrorExportacionVideo.cancelado {
            throw ErrorEnsambladoVideo.cancelado
        } catch ErrorExportacionVideo.salida(let codigo, let mensaje) {
            throw ErrorEnsambladoVideo.falloFFmpeg(
                VideoEdicionNucleo.mensajeDeErrorExportacion(codigo: codigo, salida: mensaje))
        } catch {
            throw ErrorEnsambladoVideo.falloFFmpeg(
                TextosZona02e.t("core.ensamblador-video-ffmpeg.no-pudo-iniciar-ffmpeg-para-ensamblado", error.localizedDescription))
        }

        guard FileManager.default.fileExists(atPath: salidaTemporal.path) else {
            throw ErrorEnsambladoVideo.falloFFmpeg(TextosZona02e.t("core.ensamblador-video-ffmpeg.ffmpeg-termino-sin-escribir-video-ensamblado"))
        }
        let (bytes, sha) = try ArchivosGeneracion.huella(salidaTemporal)
        let salidaFinal = final.appendingPathComponent("salida.\(formato.extensionArchivo)")
        let receta = try EnsambladoVideoNucleo.recetaJSON(
            jobId: jobId, clips: clips, infos: infos, salida: salidaFinal, formato: formato,
            ancho: objetivo.ancho, alto: objetivo.alto, fps: objetivo.fps,
            bytes: bytes, sha256: sha, fecha: fecha)
        try receta.write(to: temporal.appendingPathComponent("receta.json"), options: .atomic)

        // Miniatura de la rejilla; si falla, la galería sigue listando el vídeo.
        do {
            try Self.generarMiniatura(ffmpeg: ffmpeg, entrada: salidaTemporal,
                                      destino: temporal.appendingPathComponent("previas/primer-fotograma.jpg"))
        } catch {
            Self.registro.error("Sin miniatura para el vídeo ensamblado: \(error.localizedDescription, privacy: .public)")
        }
        try FileManager.default.moveItem(at: temporal, to: final)
        movido = true
        return ResultadoEnsamblado(
            jobId: jobId, carpeta: final, salida: salidaFinal,
            duracion: duracion, ancho: objetivo.ancho, alto: objetivo.alto,
            fps: objetivo.fps, formato: formato)
    }

    private func sondear(_ clip: ClipEnsamblado, ffprobe: URL) throws -> InfoClipEnsamblado {
        let proceso = Process()
        proceso.executableURL = ffprobe
        proceso.arguments = ["-v", "error", "-print_format", "json", "-show_streams", "-show_format", clip.ruta.path]
        let salida = Pipe()
        proceso.standardOutput = salida
        proceso.standardError = FileHandle.nullDevice
        do {
            try proceso.run()
        } catch {
            throw ErrorEnsambladoVideo.archivoIlegible(clip.titulo)
        }
        let datos = salida.fileHandleForReading.readDataToEndOfFile()
        proceso.waitUntilExit()
        guard proceso.terminationStatus == 0,
              let info = EnsambladoVideoNucleo.interpretarFFprobe(datos) else {
            throw ErrorEnsambladoVideo.archivoIlegible(clip.titulo)
        }
        return info
    }

    private static func espacioLibre(en url: URL) -> Int64? {
        do {
            return try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
        } catch {
            // Espacio desconocido: se omite la comprobación previa; FFmpeg fallará si el disco se llena.
            registro.error("No se pudo leer el espacio libre: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func generarMiniatura(ffmpeg: URL, entrada: URL, destino: URL) throws {
        try FileManager.default.createDirectory(at: destino.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let proceso = Process()
        proceso.executableURL = ffmpeg
        proceso.arguments = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                             "-ss", "0", "-i", entrada.path, "-frames:v", "1", "-q:v", "2", destino.path]
        proceso.standardOutput = FileHandle.nullDevice
        proceso.standardError = FileHandle.nullDevice
        try proceso.run()
        proceso.waitUntilExit()
        guard proceso.terminationStatus == 0 else {
            throw ErrorEnsambladoVideo.falloFFmpeg(TextosZona02e.t("core.ensamblador-video-ffmpeg.no-pudo-generar-miniatura"))
        }
    }
}
