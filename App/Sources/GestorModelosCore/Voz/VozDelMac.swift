//
//  VozDelMac.swift — las voces de macOS como un motor de texto a voz más
//
//  Vienen con el sistema: el Estudio puede hablar desde el primer día, sin instalar ni
//  descargar nada. Se añaden como una plantilla más a lo que publica el servicio local,
//  así el formulario, los avisos y la Galería son los mismos. La síntesis se hace en la
//  app; el servicio local no conoce este motor y nunca se le pide.
//

import AVFoundation
import Foundation
import OSLog

public nonisolated enum VozDelMac {
    public static let motorId = "voz-macos"
    public static let plantillaId = "voz-del-mac-tts"

    public struct Voz: Equatable, Sendable, Identifiable {
        public enum Calidad: Int, Sendable { case normal, mejorada, premium }

        public let id: String
        public let nombre: String
        /// Código de idioma con región, como «es-ES».
        public let idioma: String
        public let calidad: Calidad

        public init(id: String, nombre: String, idioma: String, calidad: Calidad = .normal) {
            self.id = id; self.nombre = nombre; self.idioma = idioma; self.calidad = calidad
        }
    }

    /// Voces instaladas, sin las de broma ni la voz personal, que pide un permiso aparte.
    /// La primera lectura tarda: se hace fuera del hilo principal.
    @concurrent
    public static func instaladas() async -> [Voz] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice]) }
            .map { voz in
                let calidad: Voz.Calidad = switch voz.quality {
                case .premium: .premium
                case .enhanced: .mejorada
                default: .normal
                }
                return Voz(id: voz.identifier, nombre: voz.name, idioma: voz.language, calidad: calidad)
            }
    }

    /// Idioma con región en el que empieza a hablar: el del Mac si coincide con el de la app y, si
    /// no, la variante que macOS usa por defecto para ella.
    public static func idiomaPreferido(app: String) -> String {
        let delMac = AVSpeechSynthesisVoice.currentLanguageCode()
        if base(delMac) == base(app) { return delMac }
        return AVSpeechSynthesisVoice(language: app)?.language ?? app
    }

    /// El idioma pedido primero, después sus variantes y el resto por código; dentro de cada uno,
    /// la mejor voz primero.
    public static func ordenadas(_ voces: [Voz], idioma: String) -> [Voz] {
        func rango(_ voz: Voz) -> Int { voz.idioma == idioma ? 0 : base(voz.idioma) == base(idioma) ? 1 : 2 }
        return voces.sorted { a, b in
            if rango(a) != rango(b) { return rango(a) < rango(b) }
            if a.idioma != b.idioma { return a.idioma < b.idioma }
            if a.calidad != b.calidad { return a.calidad.rawValue > b.calidad.rawValue }
            return a.nombre.localizedCaseInsensitiveCompare(b.nombre) == .orderedAscending
        }
    }

    /// Voces que hablan un idioma, con la mejor primero.
    public static func voces(_ voces: [Voz], idioma: String) -> [Voz] {
        voces.filter { $0.idioma == idioma }
    }

    /// Lo que publica el servicio local más las voces del Mac. Sin voces no se añade nada:
    /// no se ofrece un motor que no podría hablar.
    public static func añadir(_ voces: [Voz], a r: RespuestaRecursosVoz) -> RespuestaRecursosVoz {
        guard !voces.isEmpty, !r.plantillas.contains(where: { $0.id == plantillaId }) else { return r }
        var motores = r.motores
        motores[motorId] = MotorVoz(instalado: true, version: nil)
        var idiomas: [String] = []
        for voz in voces where !idiomas.contains(voz.idioma) { idiomas.append(voz.idioma) }
        let plantilla = PlantillaVoz(
            id: plantillaId, version: 1, motor: motorId, tipo: "audio_voz", modo: "tts",
            parametros: ["voz": ReglaParametroVoz(lista: voces.map(\.id)),
                         "idioma": ReglaParametroVoz(lista: idiomas)],
            requiereModelo: false, requierePrompt: true)
        return RespuestaRecursosVoz(plantillas: r.plantillas + [plantilla], recursos: r.recursos,
                                    motores: motores, limites: r.limites, comparativaStt: r.comparativaStt)
    }

    /// «es-ES» → «es».
    private static func base(_ codigo: String) -> String {
        codigo.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? codigo
    }

    // MARK: - Síntesis

    public enum Fallo: LocalizedError, Sendable, Equatable {
        case vozAusente, sinAudio, sinRespuesta

        public var errorDescription: String? {
            switch self {
            case .vozAusente:
                TextosBrida.texto("voz.mac.error.voz-ausente", respaldo: "Esa voz ya no está en este Mac. Elige otra.")
            case .sinAudio:
                TextosBrida.texto("voz.mac.error.sin-audio", respaldo: "La voz no pudo leer ese texto. Prueba con otra voz o revisa que el texto esté en su idioma.")
            case .sinRespuesta:
                TextosBrida.texto("voz.mac.error.sin-respuesta", respaldo: "macOS no respondió. Vuelve a intentarlo o elige otra voz.")
            }
        }
    }

    public typealias Sintetizar = @Sendable (_ texto: String, _ voz: String, _ destino: URL) async throws -> Void

    /// Lee `texto` con la voz `id` y deja un WAV de 16 bits en `destino`.
    public static func sintetizar(_ texto: String, voz id: String, en destino: URL) async throws {
        guard let voz = AVSpeechSynthesisVoice(identifier: id) else { throw Fallo.vozAusente }
        let frase = AVSpeechUtterance(string: texto)
        frase.voice = voz
        let sintetizador = AVSpeechSynthesizer()
        let escritor = EscritorWAV(destino: destino)
        // macOS entrega el audio por trozos y acaba con uno vacío. Si deja de responder, un
        // vigilante cierra la espera; cada trozo nuevo la renueva.
        let trozos = AsyncThrowingStream<Void, any Error> { continuacion in
            sintetizador.write(frase) { bufer in
                guard let audio = bufer as? AVAudioPCMBuffer, audio.frameLength > 0 else {
                    continuacion.finish()
                    return
                }
                do {
                    try escritor.escribir(audio)
                    continuacion.yield()
                } catch {
                    continuacion.finish(throwing: error)
                }
            }
            let vigilante = Task {
                var vistos = -1
                while vistos != escritor.trozos {
                    vistos = escritor.trozos
                    try await Task.sleep(for: .seconds(30))
                }
                continuacion.finish(throwing: Fallo.sinRespuesta)
            }
            continuacion.onTermination = { _ in vigilante.cancel() }
        }
        defer {
            sintetizador.stopSpeaking(at: .immediate)
            escritor.cerrar()
        }
        for try await _ in trozos {}
        try Task.checkCancellation()
        guard escritor.trozos > 0 else { throw Fallo.sinAudio }
    }
}

/// Junta los trozos que entrega macOS, desde el hilo que sea, en un solo WAV.
private nonisolated final class EscritorWAV: @unchecked Sendable {
    private let destino: URL
    private let candado = NSLock()
    private var archivo: AVAudioFile?
    private var escritos = 0

    init(destino: URL) { self.destino = destino }

    var trozos: Int { candado.withLock { escritos } }

    func escribir(_ audio: AVAudioPCMBuffer) throws {
        try candado.withLock {
            if archivo == nil {
                archivo = try AVAudioFile(
                    forWriting: destino,
                    settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                               AVSampleRateKey: audio.format.sampleRate,
                               AVNumberOfChannelsKey: audio.format.channelCount,
                               AVLinearPCMBitDepthKey: 16,
                               AVLinearPCMIsFloatKey: false,
                               AVLinearPCMIsBigEndianKey: false],
                    commonFormat: audio.format.commonFormat, interleaved: audio.format.isInterleaved)
            }
            try archivo?.write(from: audio)
            escritos += 1
        }
    }

    func cerrar() { candado.withLock { archivo = nil } }
}

// MARK: - Galería

extension VozDelMac {
    public struct Generacion: Sendable, Equatable {
        public let jobId: String
        public let audio: URL
        public let metricas: MetricasVoz
        public let fecha: Date
        /// SHA-256 del audio: liga la confirmación de guardar o descartar a esta salida.
        public let huella: String
    }

    /// Lee la entrada y la publica en `audio_voz/<fecha>/<id>/` con su receta, igual que una voz
    /// del servicio local; si es efímera, en `.efimeras/<id>/`, que la Galería no lee.
    /// El texto solo queda en la receta, legible únicamente por su dueño.
    public static func generar(_ entrada: EntradaVozGenerar, raiz: URL, fecha: Date = Date(),
                               sintetizar: Sintetizar) async throws -> Generacion {
        guard let texto = entrada.prompt, let voz = entrada.parametros["voz"]?.texto else { throw Fallo.vozAusente }
        let jobId = VideoEdicionNucleo.identificadorCaptura(
            origen: UUID().uuidString, fecha: fecha, nombre: plantillaId)
        let final = entrada.efimero
            ? carpetaEfimera(jobId, raiz: raiz) : carpetaGuardada(jobId, fecha: fecha, raiz: raiz)
        return try await ArchivosGeneracion.publicar(en: final, prefijo: prefijoTemporal) { temporal in
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temporal.path)
            let salida = temporal.appendingPathComponent(nombreAudio)
            let reloj = ContinuousClock()
            let inicio = reloj.now
            try await sintetizar(texto, voz, salida)
            let segundos = inicio.duration(to: reloj.now) / .seconds(1)
            let audio = try AVAudioFile(forReading: salida)
            let muestreo = audio.fileFormat.sampleRate
            let duracion = Double(audio.length) / muestreo
            guard duracion > 0 else { throw Fallo.sinAudio }
            let metricas = MetricasVoz(
                duracionAudioS: duracion, factorTiempoReal: segundos > 0 ? duracion / segundos : nil,
                muestreoHz: Int(muestreo), memoriaPicoGib: nil, duracionS: segundos)
            let (bytes, sha256) = try ArchivosGeneracion.huella(salida)
            var medidas: [String: Any] = ["duracion_audio_s": duracion, "muestreo_hz": Int(muestreo),
                                          "duracion_s": segundos]
            medidas["factor_tiempo_real"] = metricas.factorTiempoReal
            var parametros = ["voz": voz]
            parametros["idioma"] = entrada.parametros["idioma"]?.texto
            let receta: [String: Any] = [
                "version_contrato": 1,
                "tipo": "audio_voz",
                "modo": entrada.modo,
                "motor_id": motorId,
                "plantilla": ["id": entrada.plantilla.id, "version": entrada.plantilla.version],
                "prompt": texto,
                "parametros": parametros,
                "terminada": VideoEdicionNucleo.sello(fecha: fecha),
                "duracion_s": segundos,
                "salidas": [["ruta": final.appendingPathComponent(nombreAudio).path, "mime": "audio/wav",
                             "bytes": bytes, "sha256": sha256] as [String: Any]],
                "metricas": medidas,
                "entradas": [[String: Any]](),
            ]
            try escribirReceta(receta, en: temporal)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: salida.path)
            return Generacion(jobId: jobId, audio: final.appendingPathComponent(nombreAudio),
                              metricas: metricas, fecha: fecha, huella: sha256)
        }
    }

    /// Pasa una efímera a la Galería y devuelve dónde queda su audio.
    public static func guardar(_ generacion: Generacion, raiz: URL) throws -> URL {
        let origen = carpetaEfimera(generacion.jobId, raiz: raiz)
        let final = carpetaGuardada(generacion.jobId, fecha: generacion.fecha, raiz: raiz)
        let audio = final.appendingPathComponent(nombreAudio)
        var receta = try leerReceta(en: origen)
        receta["salidas"] = (receta["salidas"] as? [[String: Any]])?.map {
            $0.merging(["ruta": audio.path]) { _, nueva in nueva }
        }
        try FileManager.default.createDirectory(
            at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
        try escribirReceta(receta, en: origen)
        try FileManager.default.moveItem(at: origen, to: final)
        return audio
    }

    /// Borra una efímera sin guardarla.
    public static func descartar(_ generacion: Generacion, raiz: URL) throws {
        try FileManager.default.removeItem(at: carpetaEfimera(generacion.jobId, raiz: raiz))
    }

    /// Borra las efímeras de este motor que nadie guardó en 24 horas. Las del servicio local
    /// comparten carpeta y las retira él.
    @concurrent
    public static func retirarCaducadas(raiz: URL, ahora: Date = Date()) async {
        let gestor = FileManager.default
        let carpeta = raiz.appendingPathComponent(carpetaEfimeras, isDirectory: true)
        guard gestor.fileExists(atPath: carpeta.path) else { return }
        do {
            for url in try gestor.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: [.contentModificationDateKey]) {
                guard let cambio = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      ahora.timeIntervalSince(cambio) > vidaEfimera, esPropia(url) else { continue }
                try gestor.removeItem(at: url)
            }
        } catch {
            registro.error("No se pudieron retirar las voces caducadas: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "voz-del-mac")
    private static let nombreAudio = "salida.wav"
    private static let nombreReceta = "receta.json"
    private static let carpetaEfimeras = ".efimeras"
    private static let prefijoTemporal = "voz-mac"
    private static let vidaEfimera: TimeInterval = 24 * 3600

    private static func carpetaEfimera(_ jobId: String, raiz: URL) -> URL {
        raiz.appendingPathComponent(carpetaEfimeras, isDirectory: true)
            .appendingPathComponent(jobId, isDirectory: true)
    }

    private static func carpetaGuardada(_ jobId: String, fecha: Date, raiz: URL) -> URL {
        VideoEdicionNucleo.carpetaGeneracion(raiz: raiz, tipo: "audio_voz", fecha: fecha, identificador: jobId)
    }

    private static func leerReceta(en carpeta: URL) throws -> [String: Any] {
        let datos = try Data(contentsOf: carpeta.appendingPathComponent(nombreReceta))
        guard let receta = try JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return receta
    }

    private static func escribirReceta(_ receta: [String: Any], en carpeta: URL) throws {
        let archivo = carpeta.appendingPathComponent(nombreReceta)
        try JSONSerialization.data(withJSONObject: receta, options: [.prettyPrinted, .sortedKeys])
            .write(to: archivo, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
    }

    /// De este motor: su receta lo dice, o es una carpeta a medias que dejó un cierre inesperado.
    private static func esPropia(_ carpeta: URL) -> Bool {
        if carpeta.lastPathComponent.hasPrefix(".\(prefijoTemporal)-") { return true }
        do {
            return try leerReceta(en: carpeta)["motor_id"] as? String == motorId
        } catch {
            return false
        }
    }
}
