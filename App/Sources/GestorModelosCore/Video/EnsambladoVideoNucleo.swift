//
//  EnsambladoVideoNucleo.swift — reglas puras del ensamblado de clips
//
//  Une de 2 a N clips de la Galería en un MP4 o MOV nuevo: orden explícito,
//  normalización en una sola pasada de FFmpeg (resolución, fps, audio) y receta
//  de generación con la procedencia de cada clip. Nada de aquí toca la UI ni
//  los originales: solo calcula argumentos, valida la sonda y compone metadatos.
//

import CryptoKit
import Foundation
import OSLog

public enum FormatoEnsambladoVideo: String, CaseIterable, Sendable, Identifiable {
    case mp4
    case mov

    public var id: String { rawValue }
    public var titulo: String { rawValue.uppercased() }
    public var extensionArchivo: String { rawValue }
    public var mime: String { self == .mov ? "video/quicktime" : "video/mp4" }
}

/// Un clip de entrada, en el orden elegido por la persona.
public struct ClipEnsamblado: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let ruta: URL
    public let titulo: String

    public init(id: String, ruta: URL, titulo: String) {
        self.id = id
        self.ruta = ruta
        self.titulo = titulo
    }
}

/// Lo que ffprobe sabe de un clip y hace falta para normalizarlo.
public struct InfoClipEnsamblado: Sendable, Equatable {
    public let duracion: Double
    public let ancho: Int
    public let alto: Int
    public let fps: Double
    public let tieneAudio: Bool
    public let codecVideo: String
    public let codecAudio: String?

    public init(duracion: Double, ancho: Int, alto: Int, fps: Double, tieneAudio: Bool,
                codecVideo: String, codecAudio: String?) {
        self.duracion = duracion
        self.ancho = ancho
        self.alto = alto
        self.fps = fps
        self.tieneAudio = tieneAudio
        self.codecVideo = codecVideo
        self.codecAudio = codecAudio
    }
}

public enum ErrorEnsambladoVideo: Error, LocalizedError, Equatable, Sendable {
    case menosDeDosClips
    case archivoNoEncontrado(String)
    case archivoIlegible(String)
    case ffmpegNoDisponible
    case ffprobeNoDisponible
    case sinEspacio(necesario: Int64, libre: Int64)
    case falloFFmpeg(String)
    case cancelado
    case fueraDeGaleria
    case noSePudoRegistrar(String)

    public var errorDescription: String? {
        switch self {
        case .menosDeDosClips:
            TextosZona02e.t("core.video.ensamblado.minimo-dos-clips")
        case .archivoNoEncontrado(let nombre):
            TextosZona02e.t("core.video.ensamblado.clip-desaparecido", nombre)
        case .archivoIlegible(let nombre):
            TextosZona02e.t("core.video.ensamblado.clip-ilegible", nombre)
        case .ffmpegNoDisponible:
            TextosZona02e.t("core.video.ensamblado.ffmpeg-no-disponible")
        case .ffprobeNoDisponible:
            TextosZona02e.t("core.video.ensamblado.ffprobe-no-disponible")
        case .sinEspacio(let necesario, let libre):
            TextosZona02e.t("core.video.ensamblado.sin-espacio", FormatoNumeros.bytes(necesario), FormatoNumeros.bytes(libre))
        case .falloFFmpeg(let mensaje):
            mensaje
        case .cancelado:
            TextosZona02e.t("core.video.ensamblado.cancelado")
        case .fueraDeGaleria:
            TextosZona02e.t("core.video.ensamblado.clip-fuera-de-galeria")
        case .noSePudoRegistrar(let motivo):
            TextosZona02e.t("core.ensamblado-video-nucleo.video-ensamblo-pero-no-pudo-dejar", motivo)
        }
    }
}

public enum EnsambladoVideoNucleo {
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "ensamblado-video")

    /// Resolución y fps de destino: los del primer clip, redondeados a valores que H.264 admite.
    public static func objetivo(_ infos: [InfoClipEnsamblado]) -> (ancho: Int, alto: Int, fps: Double) {
        let primero = infos.first
        let ancho = max(2, ((primero?.ancho ?? 1280) / 2) * 2)
        let alto = max(2, ((primero?.alto ?? 720) / 2) * 2)
        let fpsCrudo = primero?.fps ?? VideoEdicionNucleo.fpsRespaldo
        let fps = fpsCrudo.isFinite && fpsCrudo > 0 ? min(60, max(1, fpsCrudo)) : VideoEdicionNucleo.fpsRespaldo
        return (ancho, alto, fps)
    }

    /// Primer ffprobe ejecutable, preferentemente el que acompaña al FFmpeg elegido.
    public static func detectarFFprobe(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        recursosBundle: URL? = Bundle.main.resourceURL,
        casa: String? = nil,
        existe: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        guard let dependencia = ResolvedorEjecutables.dependenciaBase(
            "ffprobe", recursosBundle: recursosBundle, entorno: entorno, casa: casa),
              let ruta = dependencia.ruta,
              existe(ruta),
              VideoEdicionNucleo.dependenciaVideoAdmitida(
                estado: dependencia.estado, version: dependencia.estadoVersion) else { return nil }
        return URL(fileURLWithPath: ruta)
    }

    /// La suma de duraciones, que es el total que anuncia el progreso y la receta.
    public static func duracionTotal(_ infos: [InfoClipEnsamblado]) -> Double {
        infos.reduce(0) { $0 + max(0, $1.duracion) }
    }

    /// ¿Hay audio que conservar? Si ningún clip lo tiene, el resultado sale sin pista.
    public static func hayAudio(_ infos: [InfoClipEnsamblado]) -> Bool {
        infos.contains { $0.tieneAudio }
    }

    /// Interpreta `ffprobe -print_format json -show_streams -show_format`.
    public static func interpretarFFprobe(_ datos: Data) -> InfoClipEnsamblado? {
        let objeto: Any
        do {
            objeto = try JSONSerialization.jsonObject(with: datos)
        } catch {
            // Fallo cerrado: una sonda ilegible hace que el clip cuente como ilegible.
            registro.error("ffprobe devolvió un JSON no válido: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let raiz = objeto as? [String: Any],
              let streams = raiz["streams"] as? [[String: Any]] else { return nil }
        guard let video = streams.first(where: { ($0["codec_type"] as? String) == "video" }),
              let ancho = numero(video["width"]).map(Int.init), ancho > 0,
              let alto = numero(video["height"]).map(Int.init), alto > 0 else { return nil }
        let fps = velocidad(video["avg_frame_rate"]) ?? velocidad(video["r_frame_rate"])
            ?? VideoEdicionNucleo.fpsRespaldo
        let audios = streams.filter { ($0["codec_type"] as? String) == "audio" }
        let formato = raiz["format"] as? [String: Any]
        let duracion = numero(formato?["duration"]) ?? numero(video["duration"])
            ?? audios.compactMap { numero($0["duration"]) }.max()
        guard let duracion, duracion.isFinite, duracion > 0 else { return nil }
        return InfoClipEnsamblado(
            duracion: duracion, ancho: ancho, alto: alto, fps: fps,
            tieneAudio: !audios.isEmpty,
            codecVideo: (video["codec_name"] as? String) ?? "desconocido",
            codecAudio: audios.first.flatMap { $0["codec_name"] as? String })
    }

    private static func numero(_ valor: Any?) -> Double? {
        if let n = valor as? NSNumber { return n.doubleValue }
        if let s = valor as? String { return Double(s) }
        return nil
    }

    private static func velocidad(_ valor: Any?) -> Double? {
        guard let texto = valor as? String else { return nil }
        let partes = texto.split(separator: "/")
        if partes.count == 2, let n = Double(partes[0]), let d = Double(partes[1]), d > 0, n > 0 {
            return n / d
        }
        guard let n = Double(texto), n > 0 else { return nil }
        return n
    }

    /// Una sola pasada de FFmpeg: escala y rellena cada clip al objetivo, fija fps,
    /// añade silencio a quien no tiene audio y concatena en el orden recibido.
    public static func argumentosFFmpeg(clips: [URL], infos: [InfoClipEnsamblado],
                                        salida: URL, formato: FormatoEnsambladoVideo,
                                        ancho: Int, alto: Int, fps: Double,
                                        etiquetas: [String] = []) -> [String] {
        var argumentos = ["-hide_banner", "-loglevel", "warning", "-nostdin", "-y"]
        for clip in clips { argumentos += ["-i", clip.path] }
        let conAudio = hayAudio(infos)
        let fpsTexto = String(format: "%.6f", fps)
        var filtros: [String] = []
        var entradasConcat = ""
        for (indice, info) in infos.enumerated() {
            let duracion = String(format: "%.3f", max(0.01, info.duracion))
            filtros.append(
                "[\(indice):v]scale=\(ancho):\(alto):force_original_aspect_ratio=decrease,"
                + "pad=\(ancho):\(alto):(ow-iw)/2:(oh-ih)/2:color=black,setsar=1,fps=\(fpsTexto),"
                + "format=yuv420p,trim=duration=\(duracion),setpts=PTS-STARTPTS[v\(indice)]")
            if conAudio {
                if info.tieneAudio {
                    filtros.append(
                        "[\(indice):a]aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo,"
                        + "apad,atrim=duration=\(duracion),asetpts=PTS-STARTPTS[a\(indice)]")
                } else {
                    filtros.append(
                        "anullsrc=channel_layout=stereo:sample_rate=48000,"
                        + "atrim=duration=\(duracion),asetpts=PTS-STARTPTS[a\(indice)]")
                }
                entradasConcat += "[v\(indice)][a\(indice)]"
            } else {
                entradasConcat += "[v\(indice)]"
            }
        }
        filtros.append("\(entradasConcat)concat=n=\(infos.count):v=1:a=\(conAudio ? 1 : 0)[outv]"
                       + (conAudio ? "[outa]" : ""))
        argumentos += ["-filter_complex", filtros.joined(separator: ";"), "-map", "[outv]"]
        if conAudio { argumentos += ["-map", "[outa]"] }
        argumentos += [
            "-c:v", "libx264", "-preset", "medium", "-crf", "18",
            "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-sn", "-dn",
        ]
        if conAudio { argumentos += ["-c:a", "aac", "-b:a", "192k"] } else { argumentos += ["-an"] }
        if !etiquetas.isEmpty {
            argumentos += ["-metadata", "comment=Ensamblado con Brida; clips=\(etiquetas.joined(separator: ","))"]
        }
        argumentos += ["-metadata", "title=Ensamblado Brida"]
        argumentos += ["-progress", "pipe:1", "-nostats", "-f", formato == .mov ? "mov" : "mp4", salida.path]
        return argumentos
    }

    /// Identificador hexadecimal estable de la generación nueva (16 caracteres).
    public static func identificador(clips: [ClipEnsamblado], fecha: Date, formato: FormatoEnsambladoVideo) -> String {
        let semilla = clips.map { $0.ruta.path }.joined(separator: "|")
            + "|\(fecha.timeIntervalSince1970)|\(formato.rawValue)|\(UUID().uuidString)"
        return SHA256.hash(data: Data(semilla.utf8)).map { String(format: "%02x", $0) }
            .joined().prefix(16).lowercased()
    }

    /// Estimación conservadora del espacio necesario: los originales más un 20 % y 16 MiB.
    public static func espacioNecesario(clips: [ClipEnsamblado], infos: [InfoClipEnsamblado]) -> Int64 {
        let tamanos = clips.reduce(Int64(0)) { total, clip in
            do {
                return total + Int64(try clip.ruta.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            } catch {
                // Sin tamaño de este clip, la estimación se apoya en la duración total.
                registro.error("No se pudo leer el tamaño de un clip: \(error.localizedDescription, privacy: .public)")
                return total
            }
        }
        let porDuracion = Int64(duracionTotal(infos) * 2_500_000)   // ~20 Mbit/s
        return max(tamanos + tamanos / 5, porDuracion) + 16 * 1024 * 1024
    }

    /// `receta.json` de una generación de vídeo ensamblada. Las entradas llevan
    /// el `job_id` de cada clip; la galería añade también su `origen_job_id`.
    public static func recetaJSON(jobId: String, clips: [ClipEnsamblado], infos: [InfoClipEnsamblado],
                                  salida: URL, formato: FormatoEnsambladoVideo,
                                  ancho: Int, alto: Int, fps: Double,
                                  bytes: Int, sha256: String, fecha: Date) throws -> Data {
        let mime = formato.mime
        let orden = clips.map(\.id)
        let entradas: [[String: Any]] = clips.enumerated().map { indice, clip in
            [
                "ruta": clip.ruta.path,
                "mime": clip.ruta.pathExtension.lowercased() == "mov" ? "video/quicktime" : "video/mp4",
                "origen_job_id": clip.id,
                "orden": indice,
            ]
        }
        let fichas: [[String: Any]] = clips.enumerated().map { indice, clip in
            let info = infos.indice(indice)
            return [
                "job_id": clip.id,
                "ruta": clip.ruta.path,
                "titulo": clip.titulo,
                "orden": indice,
                "duracion_s": info?.duracion ?? 0,
                "ancho": info?.ancho ?? 0,
                "alto": info?.alto ?? 0,
                "fps": info?.fps ?? 0,
                "tiene_audio": info?.tieneAudio ?? false,
            ]
        }
        let receta: [String: Any] = [
            "version_contrato": 1,
            "tipo": "video",
            "modo": "ensamblado",
            "motor_id": "ffmpeg",
            "terminada": VideoEdicionNucleo.sello(fecha: fecha),
            "salidas": [[
                "ruta": salida.path,
                "mime": mime,
                "bytes": bytes,
                "sha256": sha256,
            ]],
            "duracion_s": duracionTotal(infos),
            "metricas": [
                "resolucion": "\(ancho)x\(alto)",
                "fps": fps,
                "clips": clips.count,
                "normalizado": true,
            ],
            "entradas": entradas,
            "ensamblado": [
                "formato": formato.rawValue,
                "orden": orden,
                "clips": fichas,
                "resolucion": "\(ancho)x\(alto)",
                "fps": fps,
                "audio_normalizado": hayAudio(infos),
                "una_pasada": true,
            ],
            "procedencia": [
                "fuente": "galeria",
                "operacion": "ensamblado",
                "app": "Brida",
                "clips": orden,
            ],
        ]
        return try JSONSerialization.data(withJSONObject: receta, options: [.prettyPrinted, .sortedKeys])
    }
}

private extension Array where Element == InfoClipEnsamblado {
    func indice(_ indice: Int) -> InfoClipEnsamblado? {
        indices.contains(indice) ? self[indice] : nil
    }
}
