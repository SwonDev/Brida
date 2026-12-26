//
//  VideoEdicionNucleo.swift — reglas puras del editor de vídeo
//
//  Todo lo que decide el editor sin abrir una ventana: fotograma a fotograma,
//  velocidad, bucle A-B, rango de recorte, nombres de archivo, argumentos de
//  FFmpeg, lectura de su progreso y la receta de una captura de fotograma.
//  La vista solo dibuja y llama; la suite comprueba estas reglas sin vídeo.
//

import CryptoKit
import Foundation

/// Resultado de `base estado --json`; conserva estado y decisión aunque la
/// política impida usar la ruta encontrada.
public struct ResultadoResolucionFFmpeg: Equatable, Sendable {
    public let ruta: URL?
    public let estado: String?
    public let estadoVersion: String?
    public let decision: String?
    public let aviso: String?

    public init(ruta: URL?, estado: String?, estadoVersion: String?, decision: String?, aviso: String?) {
        self.ruta = ruta
        self.estado = estado
        self.estadoVersion = estadoVersion
        self.decision = decision
        self.aviso = aviso
    }
}

/// Formato de salida del editor. El recorte rápido usa AVFoundation y no pasa
/// por aquí; estas son las exportaciones que pide FFmpeg.
public enum VideoFormatoExportacion: String, CaseIterable, Sendable, Identifiable {
    case mp4
    case gif
    case webm

    public var id: String { rawValue }

    public var titulo: String {
        switch self {
        case .mp4: return "MP4"
        case .gif: return "GIF"
        case .webm: return "WebM"
        }
    }

    public var extensionArchivo: String { rawValue }

    public var mime: String {
        switch self {
        case .mp4: return "video/mp4"
        case .gif: return "image/gif"
        case .webm: return "video/webm"
        }
    }
}

public enum PresetExportacionVideo: String, CaseIterable, Sendable, Identifiable {
    case web, x, maxima
    public static let predeterminado: Self = .maxima
    public var id: String { rawValue }
    public var titulo: String {
        switch self { case .web: "Web"; case .x: "X"; case .maxima: TextosZona02e.t("core.video-edicion-nucleo.maxima") }
    }
    public var crf: Int {
        switch self { case .web: 25; case .x: 23; case .maxima: 16 }
    }
}

/// Tramo de tiempo con inicio y fin absolutos dentro del vídeo.
public struct RangoVideo: Sendable, Equatable {
    public var inicio: Double
    public var fin: Double

    public init(inicio: Double, fin: Double) {
        self.inicio = inicio
        self.fin = fin
    }

    public var duracion: Double { max(0, fin - inicio) }
}

/// Ajustes de una exportación con FFmpeg.
public struct AjustesExportacionVideo: Sendable, Equatable {
    public var formato: VideoFormatoExportacion
    /// `nil`: el vídeo completo.
    public var rango: RangoVideo?
    public var fpsGif: Int
    public var anchoMaximoGif: Int
    public var crf: Int
    public var audioSustituto: URL?
    public var duracionTotal: Double?
    public var silenciarAudio: Bool

    public init(formato: VideoFormatoExportacion, rango: RangoVideo? = nil,
                fpsGif: Int = 15, anchoMaximoGif: Int = 720, crf: Int = 20,
                audioSustituto: URL? = nil, duracionTotal: Double? = nil,
                silenciarAudio: Bool = false) {
        self.formato = formato
        self.rango = rango
        self.fpsGif = fpsGif
        self.anchoMaximoGif = anchoMaximoGif
        self.crf = crf
        self.audioSustituto = audioSustituto
        self.duracionTotal = duracionTotal
        self.silenciarAudio = silenciarAudio
    }
}

public enum VideoEdicionNucleo {
    /// Velocidades admitidas, de 0,25× a 2×.
    public static let velocidades: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    /// Sin fps del contenedor se usa el de las plantillas de vídeo de Brida.
    public static let fpsRespaldo: Double = 24
    /// Por debajo de este tramo el recorte no tiene sentido y se rechaza.
    public static let duracionMinimaRango: Double = 0.05

    /// Aviso de `base estado --json` para versiones vulnerables sin corrección o sin comprobar.
    public static func avisoSeguridadFFmpeg(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        recursosBundle: URL? = Bundle.main.resourceURL,
        casa: String? = nil
    ) -> String? {
        guard let resultado = resolucionFFmpeg(entorno: entorno, recursosBundle: recursosBundle, casa: casa) else {
            return nil
        }
        return resultado.aviso
    }

    // MARK: - Tiempo

    /// `mm:ss.cc` (o `h:mm:ss.cc` a partir de una hora).
    public static func textoTiempo(_ segundos: Double) -> String {
        FormatoNumeros.duracionTiempo(segundos)
    }

    /// Posición válida dentro de un vídeo de duración conocida.
    public static func acotar(_ tiempo: Double, duracion: Double) -> Double {
        guard duracion.isFinite, duracion > 0, tiempo.isFinite else { return 0 }
        return min(max(0, tiempo), duracion)
    }

    /// Avanza o retrocede fotogramas completos sin acumular deriva: el tiempo
    /// se cuantiza a la rejilla de fps antes de sumar el paso.
    public static func fotograma(_ tiempo: Double, fps: Double, pasos: Int, duracion: Double) -> Double {
        let rejilla = fps.isFinite && fps > 0 ? fps : fpsRespaldo
        let actual = (acotar(tiempo, duracion: duracion) * rejilla).rounded()
        return acotar((actual + Double(pasos)) / rejilla, duracion: duracion)
    }

    /// Rango A-B válido, con los dos extremos dentro del vídeo y B después de A.
    public static func rangoAB(desde: Double, hasta: Double, duracion: Double) -> RangoVideo? {
        guard duracion.isFinite, duracion >= duracionMinimaRango else { return nil }
        let a = acotar(desde, duracion: duracion)
        let b = acotar(hasta, duracion: duracion)
        guard b - a >= duracionMinimaRango else { return nil }
        return RangoVideo(inicio: a, fin: b)
    }

    /// Rango de recorte válido. Un recorte completo (0…duración) no es un recorte.
    public static func rangoRecorte(inicio: Double, fin: Double, duracion: Double) -> RangoVideo? {
        guard let rango = rangoAB(desde: inicio, hasta: fin, duracion: duracion) else { return nil }
        guard rango.duracion < duracion - duracionMinimaRango else { return nil }
        return rango
    }

    // MARK: - Nombres

    /// Nombre limpio: sin barras, dos puntos ni espacios repetidos.
    public static func nombreLimpio(_ texto: String, maximo: Int = 80) -> String {
        let permitidos = texto.unicodeScalars.map { escalar -> Character in
            if CharacterSet.alphanumerics.contains(escalar) { return Character(escalar) }
            switch escalar {
            case "-", "_", ".": return Character(escalar)
            default: return "-"
            }
        }
        var nombre = String(permitidos)
        while nombre.contains("--") { nombre = nombre.replacingOccurrences(of: "--", with: "-") }
        nombre = nombre.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        if nombre.isEmpty { nombre = "video" }
        return String(nombre.prefix(maximo))
    }

    /// `clip.mp4` + `mp4` + `recorte` → `clip-recorte.mp4`.
    public static func nombreSalida(origen: URL, formato: VideoFormatoExportacion,
                                    sufijo: String? = nil) -> String {
        let base = nombreLimpio(origen.deletingPathExtension().lastPathComponent)
        let cola = sufijo.map { "-" + nombreLimpio($0, maximo: 40) } ?? ""
        return "\(base)\(cola).\(formato.extensionArchivo)"
    }

    // MARK: - FFmpeg

    /// Argumentos de FFmpeg para exportar el tramo pedido. Siempre en array:
    /// ninguna ruta pasa por un shell.
    public static func argumentosFFmpeg(entrada: URL, salida: URL,
                                        ajustes: AjustesExportacionVideo) -> [String] {
        var argumentos = ["-hide_banner", "-loglevel", "warning", "-nostdin", "-y"]
        if let rango = ajustes.rango, rango.duracion > 0 {
            argumentos += ["-ss", String(format: "%.3f", rango.inicio)]
        }
        argumentos += ["-i", entrada.path]
        if let audio = ajustes.audioSustituto {
            if let rango = ajustes.rango, rango.duracion > 0 {
                argumentos += ["-ss", String(format: "%.3f", rango.inicio)]
            }
            argumentos += ["-i", audio.path]
        }
        if let rango = ajustes.rango, rango.duracion > 0 {
            argumentos += ["-t", String(format: "%.3f", rango.duracion)]
        } else if let duracion = ajustes.duracionTotal, duracion.isFinite, duracion > 0 {
            argumentos += ["-t", String(format: "%.3f", duracion)]
        }
        switch ajustes.formato {
        case .mp4:
            argumentos += [
                "-map", "0:v:0",
                "-c:v", "libx264", "-preset", "medium",
                "-crf", String(max(0, min(51, ajustes.crf))),
                "-pix_fmt", "yuv420p",
                "-movflags", "+faststart",
                "-sn", "-dn",
            ]
            if ajustes.silenciarAudio {
                argumentos += ["-an"]
            } else {
                argumentos += ["-map", ajustes.audioSustituto == nil ? "0:a:0?" : "1:a:0",
                               "-c:a", "aac", "-b:a", "192k"]
            }
        case .gif:
            let ancho = max(120, min(4096, ajustes.anchoMaximoGif))
            let fps = max(1, min(60, ajustes.fpsGif))
            let filtro = "fps=\(fps),scale=\(ancho):-2:flags=lanczos,"
                + "split[a][b];[a]palettegen=stats_mode=diff[p];"
                + "[b][p]paletteuse=dither=bayer:bayer_scale=5"
            argumentos += ["-map", "0:v:0", "-an", "-vf", filtro, "-loop", "0"]
        case .webm:
            argumentos += [
                "-map", "0:v:0",
                "-c:v", "libvpx-vp9",
                "-crf", String(max(4, min(63, ajustes.crf + 12))),
                "-b:v", "0", "-row-mt", "1",
                "-sn", "-dn",
            ]
            if ajustes.silenciarAudio {
                argumentos += ["-an"]
            } else {
                argumentos += ["-map", ajustes.audioSustituto == nil ? "0:a:0?" : "1:a:0",
                               "-c:a", "libopus", "-b:a", "128k"]
            }
        }
        argumentos += ["-progress", "pipe:1", "-nostats", salida.path]
        return argumentos
    }

    /// Una sola regla evita admitir ffprobe en un estado que FFmpeg rechaza.
    static func dependenciaVideoAdmitida(estado: String?, version: String?) -> Bool {
        guard let estado else { return false }
        let version = version ?? ""
        if estado == "reutilizada" {
            return !["versión sin comprobar", "vulnerable", "vulnerable_sin_corrección"].contains(version)
        }
        return estado == "reutilizada_con_aviso"
            && ["vulnerable_sin_corrección", "versión sin comprobar"].contains(version)
    }

    /// Usa ruta, estado y decisión publicados por `base estado --json`.
    public static func resolucionFFmpeg(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        recursosBundle: URL? = Bundle.main.resourceURL,
        casa: String? = nil,
        existe: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> ResultadoResolucionFFmpeg? {
        guard let dependencia = ResolvedorEjecutables.dependenciaBase(
            "ffmpeg", recursosBundle: recursosBundle, entorno: entorno, casa: casa) else { return nil }
        let rutaAdmitida = dependenciaVideoAdmitida(
            estado: dependencia.estado, version: dependencia.estadoVersion)
        let ruta = dependencia.ruta.flatMap { texto -> URL? in
            guard rutaAdmitida, existe(texto) else { return nil }
            return URL(fileURLWithPath: texto)
        }
        return ResultadoResolucionFFmpeg(
            ruta: ruta,
            estado: dependencia.estado,
            estadoVersion: dependencia.estadoVersion,
            decision: dependencia.decision,
            aviso: dependencia.aviso
        )
    }

    /// Ruta externa de FFmpeg solo cuando la clasificación compartida permite usarla.
    public static func detectarFFmpeg(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        recursosBundle: URL? = Bundle.main.resourceURL,
        casa: String? = nil,
        existe: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        resolucionFFmpeg(entorno: entorno, recursosBundle: recursosBundle,
                         casa: casa, existe: existe)?.ruta
    }

    /// Aviso único cuando el audio elegido ya no está en disco: se comprueba
    /// antes de lanzar FFmpeg, no después de un fallo opaco.
    public static let audioSustitutoNoDisponible =
        TextosZona02e.t("core.video.exportacion.audio-sustituto-no-disponible")

    /// `nil` siempre está disponible (no hay sustituto). Un archivo que ya no
    /// se puede leer, no.
    public static func audioSustitutoDisponible(
        _ url: URL?,
        legible: (String) -> Bool = { FileManager.default.isReadableFile(atPath: $0) }
    ) -> Bool {
        guard let url else { return true }
        return legible(url.path)
    }

    /// Traduce el stderr de FFmpeg a una causa accionable en español. El texto
    /// crudo del proceso —en inglés y con direcciones de memoria— no se enseña.
    public static func mensajeDeErrorExportacion(codigo: Int32, salida: String) -> String {
        let detalle = salida.lowercased()
        if detalle.contains("no such file or directory") {
            return TextosZona02e.t("core.video.exportacion.archivo-entrada-no-disponible")
        }
        if detalle.contains("permission denied") {
            return TextosZona02e.t("core.video.exportacion.sin-permiso")
        }
        if detalle.contains("no space left on device") {
            return TextosZona02e.t("core.video.exportacion.sin-espacio")
        }
        if detalle.contains("invalid data found") || detalle.contains("moov atom not found") {
            return TextosZona02e.t("core.video.exportacion.video-ilegible")
        }
        if detalle.contains("unknown encoder") || detalle.contains("encoder not found") {
            return TextosZona02e.t("core.video.exportacion.codificador-no-disponible")
        }
        return TextosZona02e.t("core.video.ruta.exportacion")
    }

    /// Segundos que anuncia FFmpeg en una línea de `-progress pipe:1`.
    /// Acepta `out_time_us`, el histórico `out_time_ms` (que ya son µs) y
    /// `out_time=HH:MM:SS.micro`.
    public static func segundosDeProgreso(_ linea: String) -> Double? {
        let limpio = linea.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let corte = limpio.firstIndex(of: "=") else { return nil }
        let clave = String(limpio[..<corte])
        let valor = String(limpio[limpio.index(after: corte)...])
        switch clave {
        case "out_time_us", "out_time_ms", "out_time":
            guard let segundos = segundosDesde(valor, esMicrosegundos: clave != "out_time"),
                  segundos.isFinite, segundos >= 0 else { return nil }
            return segundos
        default:
            return nil
        }
    }

    /// `HH:MM:SS.micro` o un entero de microsegundos.
    public static func segundosDesde(_ valor: String, esMicrosegundos: Bool) -> Double? {
        if esMicrosegundos {
            guard let micros = Double(valor) else { return nil }
            return micros / 1_000_000
        }
        let partes = valor.split(separator: ":", omittingEmptySubsequences: false)
        guard partes.count == 3,
              let horas = Double(partes[0]), let minutos = Double(partes[1]),
              let segundos = Double(partes[2]) else { return nil }
        return horas * 3600 + minutos * 60 + segundos
    }

    /// Fracción de progreso del tramo exportado.
    public static func fraccionProgreso(segundos: Double, rango: RangoVideo?, duracionTotal: Double) -> Double {
        let base = rango?.duracion ?? duracionTotal
        guard base.isFinite, base > 0 else { return 0 }
        return min(1, max(0, segundos / base))
    }

    // MARK: - Captura de fotograma

    /// Raíz `generaciones/` a partir de la carpeta de una generación guardada.
    /// Devuelve `nil` si la ruta no tiene la forma esperada.
    public static func raizGeneraciones(desdeCarpeta carpeta: URL) -> URL? {
        var actual = carpeta.standardizedFileURL
        for _ in 0..<8 {
            if actual.lastPathComponent == "generaciones" { return actual }
            let padre = actual.deletingLastPathComponent()
            guard padre.path != actual.path else { return nil }
            actual = padre
        }
        return nil
    }

    /// Identificador hexadecimal de 16 caracteres para la generación capturada.
    public static func identificadorCaptura(origen: String, fecha: Date, nombre: String) -> String {
        let semilla = "\(origen)|\(fecha.timeIntervalSince1970)|\(nombre)"
        let digest = SHA256.hash(data: Data(semilla.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(16).lowercased()
    }

    /// `generaciones/<tipo>/<AAAA-MM-DD>/<hex>/`.
    public static func carpetaGeneracion(raiz: URL, tipo: String, fecha: Date, identificador: String) -> URL {
        let formateador = DateFormatter()
        formateador.locale = Locale(identifier: "en_US_POSIX")
        formateador.dateFormat = "yyyy-MM-dd"
        return raiz
            .appendingPathComponent(tipo, isDirectory: true)
            .appendingPathComponent(formateador.string(from: fecha), isDirectory: true)
            .appendingPathComponent(identificador, isDirectory: true)
    }

    /// Sello de la receta: `AAAA-MM-DD HH:MM:SS`, el formato que lee la galería.
    public static func sello(fecha: Date) -> String {
        let formateador = DateFormatter()
        formateador.locale = Locale(identifier: "en_US_POSIX")
        formateador.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formateador.string(from: fecha)
    }

    /// `receta.json` de una captura: una generación de imagen normal, enlazada
    /// al vídeo de origen. La galería la lista como cualquier otra imagen.
    public static func recetaCapturaJSON(rutaPNG: String, bytes: Int, sha256: String,
                                         resolucion: String?, rutaVideo: String,
                                         jobIdOrigen: String, fotograma: Double,
                                         fecha: Date) throws -> Data {
        var metricas: [String: Any] = [:]
        if let resolucion, !resolucion.isEmpty { metricas["resolucion"] = resolucion }
        let receta: [String: Any] = [
            "version_contrato": 1,
            "tipo": "imagen",
            "modo": "captura",
            "terminada": sello(fecha: fecha),
            "salidas": [[
                "ruta": rutaPNG,
                "mime": "image/png",
                "bytes": bytes,
                "sha256": sha256,
            ]],
            "metricas": metricas,
            "entradas": [[
                "ruta": rutaVideo,
                "mime": "video/mp4",
                "origen_job_id": jobIdOrigen,
            ]],
            "captura": [
                "origen_job_id": jobIdOrigen,
                "fotograma_s": (fotograma * 1000).rounded() / 1000,
            ],
        ]
        return try JSONSerialization.data(withJSONObject: receta, options: [.prettyPrinted, .sortedKeys])
    }

    /// SHA-256 en hexadecimal, como lo guarda la receta.
    public static func sha256Hex(_ datos: Data) -> String {
        SHA256.hash(data: datos).map { String(format: "%02x", $0) }.joined()
    }
}
