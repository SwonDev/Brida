//
//  VideoEdicionTests — reglas puras del editor de vídeo
//
//  Comprueba lo que decide el editor sin abrir ventana: fotogramas, rangos,
//  argumentos de FFmpeg, progreso, detección del binario y la receta de una
//  captura de fotograma como generación de imagen de la galería.
//

import AVFoundation
import AppKit
import Foundation
import Synchronization
@testable import GestorModelosCore
#if canImport(Darwin)
import Darwin
#endif
import SwiftUI
import Testing
@testable import GestorModelos

private actor ResolucionEnsambladoDiferida {
    private var iniciada = false
    private var continuacionDeInicio: CheckedContinuation<Void, Never>?
    private var continuacionDeResultado: CheckedContinuation<RutasHerramientasEnsamblado, Never>?
    private var resultadoPendiente: RutasHerramientasEnsamblado?

    func resolver() async -> RutasHerramientasEnsamblado {
        iniciada = true
        continuacionDeInicio?.resume()
        continuacionDeInicio = nil
        return await withCheckedContinuation { continuacion in
            if let resultadoPendiente {
                self.resultadoPendiente = nil
                continuacion.resume(returning: resultadoPendiente)
            } else {
                continuacionDeResultado = continuacion
            }
        }
    }

    func esperarInicio() async {
        guard !iniciada else { return }
        await withCheckedContinuation { continuacionDeInicio = $0 }
    }

    func completar(_ rutas: RutasHerramientasEnsamblado) {
        if let continuacionDeResultado {
            self.continuacionDeResultado = nil
            continuacionDeResultado.resume(returning: rutas)
        } else {
            resultadoPendiente = rutas
        }
    }
}

private actor EjecucionEnsambladoDiferida {
    private var iniciada = false
    private var continuacionDeInicio: CheckedContinuation<Void, Never>?
    private var continuacionDeResultado: CheckedContinuation<ResultadoEnsamblado, Never>?
    private var resultadoPendiente: ResultadoEnsamblado?

    func ejecutar() async -> ResultadoEnsamblado {
        iniciada = true
        continuacionDeInicio?.resume()
        continuacionDeInicio = nil
        return await withCheckedContinuation { continuacion in
            if let resultadoPendiente {
                self.resultadoPendiente = nil
                continuacion.resume(returning: resultadoPendiente)
            } else {
                continuacionDeResultado = continuacion
            }
        }
    }

    func esperarInicio() async {
        guard !iniciada else { return }
        await withCheckedContinuation { continuacionDeInicio = $0 }
    }

    func completar(_ resultado: ResultadoEnsamblado) {
        if let continuacionDeResultado {
            self.continuacionDeResultado = nil
            continuacionDeResultado.resume(returning: resultado)
        } else {
            resultadoPendiente = resultado
        }
    }
}

@MainActor
private final class EjecutorVideoGaleriaDiferido: EjecutorVideoGaleria {
    private let accionCancelar: () -> Void
    private let accionEjecutar: @MainActor () async throws -> ResultadoEnsamblado

    init(
        alCancelar: @escaping @MainActor () -> Void,
        alEjecutar: @escaping @MainActor () async throws -> ResultadoEnsamblado
    ) {
        accionCancelar = alCancelar
        accionEjecutar = alEjecutar
    }

    func cancelar() { accionCancelar() }

    func ejecutar(
        clips: [ClipEnsamblado],
        formato: FormatoEnsambladoVideo,
        raizGeneraciones: URL,
        alProgreso: @escaping @Sendable (Double) -> Void
    ) async throws -> ResultadoEnsamblado {
        try await accionEjecutar()
    }
}

@Suite("Editor de vídeo", .serialized, .fueraDelGrupoCooperativo, .estadoCompartidoEnSerie)
struct VideoEdicionTests {
    // MARK: - Tiempo y fotogramas

    @Test("El tiempo se lee en minutos, segundos y centésimas")
    func textoTiempo() {
        #expect(VideoEdicionNucleo.textoTiempo(0) == "00:00.00")
        #expect(VideoEdicionNucleo.textoTiempo(65.5) == "01:05.50")
        #expect(VideoEdicionNucleo.textoTiempo(3600) == "1:00:00.00")
        #expect(VideoEdicionNucleo.textoTiempo(-3) == "00:00.00")
    }

    @Test("Fotograma a fotograma sin deriva y sin salir del vídeo")
    func pasoDeFotogramas() {
        let unFotograma = VideoEdicionNucleo.fotograma(0, fps: 24, pasos: 1, duracion: 2)
        #expect(abs(unFotograma - 1.0 / 24.0) < 0.0001)
        var tiempo = 0.0
        for _ in 0..<100 {
            tiempo = VideoEdicionNucleo.fotograma(tiempo, fps: 24, pasos: 1, duracion: 10)
        }
        #expect(abs(tiempo - 100.0 / 24.0) < 0.0001)
        #expect(VideoEdicionNucleo.fotograma(0, fps: 24, pasos: -1, duracion: 2) == 0)
        #expect(VideoEdicionNucleo.fotograma(2, fps: 24, pasos: 5, duracion: 2) == 2)
        #expect(VideoEdicionNucleo.fotograma(1, fps: 0, pasos: 1, duracion: 2) == 1 + 1 / 24.0)
    }

    @Test("El rango A-B exige dos extremos válidos y B después de A")
    func rangoAB() {
        #expect(VideoEdicionNucleo.rangoAB(desde: 1, hasta: 2, duracion: 3)
                == RangoVideo(inicio: 1, fin: 2))
        #expect(VideoEdicionNucleo.rangoAB(desde: 2, hasta: 1, duracion: 3) == nil)
        #expect(VideoEdicionNucleo.rangoAB(desde: 1, hasta: 1, duracion: 3) == nil)
        let acotado = VideoEdicionNucleo.rangoAB(desde: -4, hasta: 9, duracion: 3)
        #expect(acotado == RangoVideo(inicio: 0, fin: 3))
    }

    @Test("El recorte completo no se acepta como recorte")
    func rangoRecorte() {
        #expect(VideoEdicionNucleo.rangoRecorte(inicio: 0.5, fin: 2, duracion: 3)
                == RangoVideo(inicio: 0.5, fin: 2))
        #expect(VideoEdicionNucleo.rangoRecorte(inicio: 0, fin: 3, duracion: 3) == nil)
        #expect(VideoEdicionNucleo.rangoRecorte(inicio: 1, fin: 1.01, duracion: 3) == nil)
    }

    // MARK: - Nombres

    @Test("Los nombres de salida no llevan barras ni espacios raros")
    func nombres() {
        #expect(VideoEdicionNucleo.nombreLimpio("mi clip: final/2") == "mi-clip-final-2")
        let origen = URL(fileURLWithPath: "/tmp/clip.mp4")
        #expect(VideoEdicionNucleo.nombreSalida(origen: origen, formato: .gif) == "clip.gif")
        #expect(VideoEdicionNucleo.nombreSalida(origen: origen, formato: .mp4, sufijo: "recorte")
                == "clip-recorte.mp4")
    }

    @Test("Un destino ocupado recibe un sufijo, sin pisar nada")
    func destinoUnico() throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let primero = carpeta.appendingPathComponent("clip.mp4")
        try Data().write(to: primero)
        let segundo = ArchivosVideoGaleria.destinoUnico(carpeta: carpeta, nombre: "clip.mp4")
        #expect(segundo.lastPathComponent == "clip-2.mp4")
    }

    // MARK: - FFmpeg

    @Test("SRT y WebVTT conservan los tiempos y limpian etiquetas de formato")
    func parsearSubtitulos() {
        let srt = SubtituloVideo.parsear("1\n00:00:01,200 --> 00:00:02,500\nHola <i>Brida</i>\n\n")
        #expect(srt == [SubtituloVideo(inicio: 1.2, fin: 2.5, texto: "Hola Brida")])
        let vtt = SubtituloVideo.parsear("WEBVTT\n\n00:00:03.000 --> 00:00:04.250\nTexto\n")
        #expect(vtt == [SubtituloVideo(inicio: 3, fin: 4.25, texto: "Texto")])
        #expect(SubtituloVideo.parsear("00:00:04.000 --> 00:00:03.000\ninválido").isEmpty)
    }

    @Test("Lee SRT y WebVTT UTF-16 y Windows-1252 desde archivos")
    func leerCodificacionesSubtitulos() throws {
        guard let temporal = ProcessInfo.processInfo.environment["BRIDA_TMP"] else { return }
        let carpeta = URL(fileURLWithPath: temporal, isDirectory: true)
            .appendingPathComponent("brida-subtitulos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }

        let texto = "1\n00:00:01,000 --> 00:00:02,000\nMañana será otro día — ñandú\n"
        let cp1252 = try #require(texto.data(using: .windowsCP1252))
        let srt = carpeta.appendingPathComponent("subtitulos.srt")
        try cp1252.write(to: srt)
        #expect(try SubtituloVideo.leer(srt).first?.texto == "Mañana será otro día — ñandú")

        let vttTexto = "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nTexto en UTF-16\n"
        let vtt = carpeta.appendingPathComponent("subtitulos.vtt")
        var utf16 = Data([0xFF, 0xFE])
        utf16.append(try #require(vttTexto.data(using: .utf16LittleEndian)))
        try utf16.write(to: vtt)
        #expect(try SubtituloVideo.leer(vtt).first?.texto == "Texto en UTF-16")
    }

    @Test("Silenciar la pista silencia también el reproductor sustituto")
    func silenciarPistas() {
        let motor = MotorVideoEdicion()
        motor.silenciarAudio(true)
        #expect(motor.jugador.volume == 0)
        #expect(motor.jugadorAudio.volume == 0)
        motor.silenciarAudio(false)
        #expect(motor.jugadorAudio.volume == 1)
    }

    @Test("Un audio de sustitución inválido termina en error visible en español")
    func errorDeAudioSustituto() async throws {
        guard let temporal = ProcessInfo.processInfo.environment["BRIDA_TMP"] else { return }
        let archivo = URL(fileURLWithPath: temporal, isDirectory: true)
            .appendingPathComponent("audio-invalido-\(UUID().uuidString).wav")
        try Data([0, 1, 2, 3]).write(to: archivo)
        defer { try? FileManager.default.removeItem(at: archivo) }
        let motor = MotorVideoEdicion()
        await motor.sustituirAudio(archivo)
        #expect(!motor.cargandoAudio)
        #expect(motor.errorAudio == "No se pudo cargar el audio de sustitución. Comprueba el archivo y vuelve a elegirlo.")
        motor.soltar()
    }

    @Test("Preset de exportación sustituye el audio con un mapa explícito")
    func presetYAudioAlternativo() {
        let audio = URL(fileURLWithPath: "/volumen-simulado/tmp/audio.wav")
        let args = VideoEdicionNucleo.argumentosFFmpeg(
            entrada: URL(fileURLWithPath: "/volumen-simulado/tmp/clip.mp4"),
            salida: URL(fileURLWithPath: "/volumen-simulado/tmp/salida.mp4"),
            ajustes: AjustesExportacionVideo(formato: .mp4, crf: PresetExportacionVideo.maxima.crf,
                                             audioSustituto: audio))
        #expect(args.contains(audio.path))
        #expect(args.contains("1:a:0"))
        #expect(args.contains("16"))
        #expect(PresetExportacionVideo.allCases.map(\.titulo) == ["Web", "X", "Máxima"])
        #expect(PresetExportacionVideo.predeterminado.crf <= 20)
        let conTramo = VideoEdicionNucleo.argumentosFFmpeg(
            entrada: URL(fileURLWithPath: "/volumen-simulado/tmp/clip.mp4"),
            salida: URL(fileURLWithPath: "/volumen-simulado/tmp/tramo.mp4"),
            ajustes: AjustesExportacionVideo(formato: .mp4,
                rango: RangoVideo(inicio: 2, fin: 3), audioSustituto: audio))
        #expect(conTramo.filter { $0 == "-ss" }.count == 2)
        #expect(conTramo.contains("-t"))
        let silenciado = VideoEdicionNucleo.argumentosFFmpeg(
            entrada: URL(fileURLWithPath: "/volumen-simulado/tmp/clip.mp4"),
            salida: URL(fileURLWithPath: "/volumen-simulado/tmp/silencio.mp4"),
            ajustes: AjustesExportacionVideo(formato: .mp4, audioSustituto: audio,
                                              silenciarAudio: true))
        #expect(silenciado.contains("-an"))
        #expect(!silenciado.contains("1:a:0"))
    }

    @Test("FFmpeg exporta dos clips reales con duración, sincronía y mute correctos")
    nonisolated func exportacionRealDosClips() throws {
        let entorno = ProcessInfo.processInfo.environment
        guard let clipAPath = entorno["R6_17_CLIP_A"],
              let clipBPath = entorno["R6_17_CLIP_B"],
              let audioPath = entorno["R6_17_AUDIO"],
              let carpetaPath = entorno["BRIDA_TMP"],
              let ffprobe = entorno["R6_17_FFPROBE"],
              let ffmpeg = VideoEdicionNucleo.detectarFFmpeg() else { return }

        let carpeta = URL(fileURLWithPath: carpetaPath, isDirectory: true)
            .appendingPathComponent("video-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let audio = URL(fileURLWithPath: audioPath)

        for (nombre, clipPath) in [("A", clipAPath), ("B", clipBPath)] {
            let clip = URL(fileURLWithPath: clipPath)
            let duracionOriginal = try duracion(ffprobe: ffprobe, archivo: clip)

            let completo = carpeta.appendingPathComponent("\(nombre)-completo.mp4")
            try exportar(ffmpeg: ffmpeg, entrada: clip, salida: completo,
                         ajustes: AjustesExportacionVideo(formato: .mp4, crf: 16,
                             audioSustituto: audio, duracionTotal: duracionOriginal))
            #expect(abs(try duracion(ffprobe: ffprobe, archivo: completo) - duracionOriginal) < 0.12)
            #expect(try contienePistaAudio(ffprobe: ffprobe, archivo: completo))
            #expect(try frecuenciaDominante(ffmpeg: ffmpeg, archivo: completo, inicio: 0.15) == 440)
            #expect(try frecuenciaDominante(ffmpeg: ffmpeg, archivo: completo, inicio: 3.12) == 880)

            let tramoConSenal = carpeta.appendingPathComponent("\(nombre)-tramo-senal.mp4")
            try exportar(ffmpeg: ffmpeg, entrada: clip, salida: tramoConSenal,
                         ajustes: AjustesExportacionVideo(formato: .mp4,
                             rango: RangoVideo(inicio: 2.8, fin: 3.6), crf: 16, audioSustituto: audio,
                             duracionTotal: duracionOriginal))
            #expect(abs(try duracion(ffprobe: ffprobe, archivo: tramoConSenal) - 0.8) < 0.12)
            #expect(try frecuenciaDominante(ffmpeg: ffmpeg, archivo: tramoConSenal, inicio: 0.32) == 880)

            let tramoSilencioso = carpeta.appendingPathComponent("\(nombre)-tramo-silencio.mp4")
            try exportar(ffmpeg: ffmpeg, entrada: clip, salida: tramoSilencioso,
                         ajustes: AjustesExportacionVideo(formato: .mp4,
                             rango: RangoVideo(inicio: 4.02, fin: 4.83), crf: 16, audioSustituto: audio,
                             duracionTotal: duracionOriginal))
            #expect(abs(try duracion(ffprobe: ffprobe, archivo: tramoSilencioso) - 0.81) < 0.12)
            #expect(try rms(ffmpeg: ffmpeg, archivo: tramoSilencioso, inicio: 0.18) < 0.01)

            let silenciado = carpeta.appendingPathComponent("\(nombre)-silenciado.mp4")
            try exportar(ffmpeg: ffmpeg, entrada: clip, salida: silenciado,
                         ajustes: AjustesExportacionVideo(formato: .mp4, crf: 16,
                             audioSustituto: audio, duracionTotal: duracionOriginal,
                             silenciarAudio: true))
            #expect(abs(try duracion(ffprobe: ffprobe, archivo: silenciado) - duracionOriginal) < 0.12)
            #expect(try !contienePistaAudio(ffprobe: ffprobe, archivo: silenciado))
        }
    }

    private nonisolated func exportar(ffmpeg: URL, entrada: URL, salida: URL,
                          ajustes: AjustesExportacionVideo) throws {
        let proceso = Process()
        proceso.executableURL = ffmpeg
        proceso.arguments = VideoEdicionNucleo.argumentosFFmpeg(
            entrada: entrada, salida: salida, ajustes: ajustes)
        let error = Pipe()
        proceso.standardError = error
        proceso.standardOutput = FileHandle.nullDevice
        try proceso.run()
        proceso.waitUntilExit()
        guard proceso.terminationStatus == 0 else {
            let detalle = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw NSError(domain: "ffmpeg", code: Int(proceso.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: detalle])
        }
    }

    private nonisolated func duracion(ffprobe: String, archivo: URL) throws -> Double {
        let datos = try ejecutar(ffprobe, ["-v", "error", "-show_entries", "format=duration",
                                          "-of", "default=noprint_wrappers=1:nokey=1", archivo.path])
        let texto = String(decoding: datos, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return try #require(Double(texto))
    }

    private nonisolated func contienePistaAudio(ffprobe: String, archivo: URL) throws -> Bool {
        let datos = try ejecutar(ffprobe, ["-v", "error", "-select_streams", "a",
                                          "-show_entries", "stream=codec_type", "-of", "csv=p=0",
                                          archivo.path])
        return !String(decoding: datos, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private nonisolated func frecuenciaDominante(ffmpeg: URL, archivo: URL, inicio: Double) throws -> Int {
        let datos = try decodificar(ffmpeg: ffmpeg, archivo: archivo, inicio: inicio)
        let muestras = datos.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let tono440 = magnitudGoertzel(muestras, frecuencia: 440)
        let tono880 = magnitudGoertzel(muestras, frecuencia: 880)
        return tono440 > tono880 ? 440 : 880
    }

    private nonisolated func rms(ffmpeg: URL, archivo: URL, inicio: Double) throws -> Double {
        let datos = try decodificar(ffmpeg: ffmpeg, archivo: archivo, inicio: inicio)
        let muestras = datos.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard !muestras.isEmpty else { return .infinity }
        return sqrt(muestras.reduce(0.0) { $0 + Double($1 * $1) } / Double(muestras.count))
    }

    private nonisolated func decodificar(ffmpeg: URL, archivo: URL, inicio: Double) throws -> Data {
        try ejecutar(ffmpeg.path, ["-v", "error", "-ss", String(format: "%.3f", inicio),
                                   "-t", "0.2", "-i", archivo.path, "-vn", "-ac", "1",
                                   "-ar", "48000", "-f", "f32le", "pipe:1"])
    }

    private nonisolated func ejecutar(_ ruta: String, _ argumentos: [String]) throws -> Data {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: ruta)
        proceso.arguments = argumentos
        let salida = Pipe()
        proceso.standardOutput = salida
        try proceso.run()
        let datos = salida.fileHandleForReading.readDataToEndOfFile()
        proceso.waitUntilExit()
        guard proceso.terminationStatus == 0 else {
            throw NSError(domain: "proceso", code: Int(proceso.terminationStatus))
        }
        return datos
    }

    private nonisolated func magnitudGoertzel(_ muestras: [Float], frecuencia: Double) -> Double {
        let coeficiente = 2 * cos(2 * Double.pi * frecuencia / 48_000)
        var previo = 0.0
        var anterior = 0.0
        for muestra in muestras {
            let actual = Double(muestra) + coeficiente * previo - anterior
            anterior = previo
            previo = actual
        }
        return sqrt(max(0, previo * previo + anterior * anterior - coeficiente * previo * anterior))
    }

    @Test("Vídeo toma ruta, estado y aviso de base estado y cachea la consulta")
    func deteccion() async throws {
        guard let temporalTexto = ProcessInfo.processInfo.environment["TMPDIR"] else {
            Issue.record("la prueba necesita el TMPDIR aislado")
            return
        }
        let temporal = URL(fileURLWithPath: temporalTexto, isDirectory: true).standardizedFileURL
        let raizTMP = temporal.path.hasSuffix("/") ? temporal.path : temporal.path + "/"
        let aviso = "FFmpeg 9.1 tiene un aviso de seguridad. No hay una versión corregida disponible; Brida lo actualizará automáticamente en cuanto exista."

        func preparar(_ nombre: String, filas: [[String: Any]]) throws ->
            (raiz: URL, recursos: URL, casa: URL, ffmpeg: URL, ffprobe: URL, contador: URL) {
            let raiz = temporal.appendingPathComponent("base-ffmpeg-\(nombre)-\(UUID().uuidString)", isDirectory: true)
            let recursos = raiz.appendingPathComponent("recursos", isDirectory: true)
            let control = recursos.appendingPathComponent("backend/bin/modelos-control")
            let casa = raiz.appendingPathComponent("home", isDirectory: true)
            let binarios = casa.appendingPathComponent("homebrew/bin", isDirectory: true)
            let ffmpeg = binarios.appendingPathComponent("ffmpeg")
            let ffprobe = binarios.appendingPathComponent("ffprobe")
            let contador = raiz.appendingPathComponent("consultas.txt")
            let destinos = [raiz, recursos, control, casa, binarios, ffmpeg, ffprobe, contador]
            print("Rutas completas de la fixture:\n" + destinos.map { $0.standardizedFileURL.path }.joined(separator: "\n"))
            guard raiz.standardizedFileURL.path.hasPrefix(raizTMP),
                  destinos.dropFirst().allSatisfy({ $0.standardizedFileURL.path.hasPrefix(raiz.path + "/") }),
                  !FileManager.default.fileExists(atPath: raiz.path) else {
                throw NSError(domain: "PruebaFFmpeg", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "la fixture debe estar vacía dentro de TMPDIR"])
            }
            try FileManager.default.createDirectory(at: control.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: binarios, withIntermediateDirectories: true)
            for ejecutable in [ffmpeg, ffprobe] {
                try Data("#!/bin/sh\nexit 0\n".utf8).write(to: ejecutable)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ejecutable.path)
            }
            let rutasReales = filas.map { fila -> [String: Any] in
                var resolvida = fila
                if (fila["ruta"] as? String) == "@ffmpeg" { resolvida["ruta"] = ffmpeg.path }
                if (fila["ruta"] as? String) == "@ffprobe" { resolvida["ruta"] = ffprobe.path }
                return resolvida
            }
            let payload = try JSONSerialization.data(withJSONObject: ["estado": "ok", "dependencias": rutasReales])
            let json = String(decoding: payload, as: UTF8.self)
            let script = "#!/bin/sh\n[ \"$*\" = \"base estado --json\" ] || exit 20\nprintf x >> '\(contador.path)'\nprintf '%s' '\(json)'\n"
            try Data(script.utf8).write(to: control)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: control.path)
            return (raiz, recursos, casa, ffmpeg, ffprobe, contador)
        }

        let filaAviso: [[String: Any]] = [
            ["id": "ffmpeg", "estado": "reutilizada_con_aviso", "estado_version": "vulnerable_sin_corrección",
             "decision": "usar_con_aviso", "ruta": "@ffmpeg", "aviso": aviso],
            ["id": "ffprobe", "estado": "reutilizada_con_aviso",
             "estado_version": "vulnerable_sin_corrección", "decision": "usar_con_aviso",
             "ruta": "@ffprobe", "aviso": aviso],
        ]
        let avisoFixture = try preparar("aviso", filas: filaAviso)
        defer {
            do { try FileManager.default.removeItem(at: avisoFixture.raiz) }
            catch { Issue.record("no se pudo retirar la fixture de aviso: \(error)") }
        }
        let entorno: [String: String] = ["PATH": "/usr/bin:/bin"]
        #expect(VideoEdicionNucleo.detectarFFmpeg(entorno: entorno, recursosBundle: avisoFixture.recursos,
                                                  casa: avisoFixture.casa.path)?.path == avisoFixture.ffmpeg.path)
        #expect(VideoEdicionNucleo.avisoSeguridadFFmpeg(entorno: entorno, recursosBundle: avisoFixture.recursos,
                                                         casa: avisoFixture.casa.path) == aviso)
        #expect(SesionExportacionVideo(ffmpeg: avisoFixture.ffmpeg,
                                       avisoSeguridadFFmpeg: aviso).avisoSeguridadFFmpeg == aviso,
                "la sesión de exportación conserva el aviso que enseña el pie fijo del editor")
        #expect(EnsambladoVideoNucleo.detectarFFprobe(
            entorno: entorno, recursosBundle: avisoFixture.recursos,
            casa: avisoFixture.casa.path)?.path == avisoFixture.ffprobe.path)
        #expect(try String(contentsOf: avisoFixture.contador, encoding: .utf8) == "x",
                "FFmpeg, ffprobe y el aviso comparten una respuesta cacheada")

        let corregida = try preparar("corregida", filas: [
            ["id": "ffmpeg", "estado": "vulnerable", "estado_version": "vulnerable",
             "decision": "resolver_dependencia", "ruta": NSNull(), "version": "9.1",
             "aviso": "FFmpeg 9.1 tiene un aviso de seguridad. Hay una versión corregida disponible; Brida lo está actualizando automáticamente."],
        ])
        defer {
            do { try FileManager.default.removeItem(at: corregida.raiz) }
            catch { Issue.record("no se pudo retirar la fixture corregida: \(error)") }
        }
        #expect(VideoEdicionNucleo.detectarFFmpeg(entorno: entorno, recursosBundle: corregida.recursos,
                                                  casa: corregida.casa.path) == nil)
        let estadoCorregida = VideoEdicionNucleo.resolucionFFmpeg(
            entorno: entorno, recursosBundle: corregida.recursos, casa: corregida.casa.path)
        #expect(estadoCorregida?.estado == "vulnerable")
        #expect(estadoCorregida?.estadoVersion == "vulnerable")
        #expect(estadoCorregida?.decision == "resolver_dependencia")
        let avisoCorregible = "FFmpeg 9.1 tiene un aviso de seguridad. Hay una versión corregida disponible; Brida lo está actualizando automáticamente."
        #expect(estadoCorregida?.aviso == avisoCorregible)
        #expect(VideoEdicionNucleo.avisoSeguridadFFmpeg(
            entorno: entorno, recursosBundle: corregida.recursos, casa: corregida.casa.path) == avisoCorregible)
        let sesionCorregida = SesionExportacionVideo()
        await sesionCorregida.resolverFFmpeg { estadoCorregida }
        #expect(sesionCorregida.ffmpeg == nil)
        #expect(sesionCorregida.estadoVersionFFmpeg == "vulnerable")
        #expect(sesionCorregida.decisionFFmpeg == "resolver_dependencia")
        #expect(sesionCorregida.avisoSeguridadFFmpeg == avisoCorregible)
        #expect(sesionCorregida.mensajeNoDisponibleFFmpeg == avisoCorregible)
        #expect(PieEstadoEditor(sesion: sesionCorregida, errorAudio: nil,
                                mensaje: nil, captura: nil).avisoVisible == avisoCorregible)

        let avisoSinComprobar = "No se pudo comprobar si FFmpeg tiene avisos de seguridad; Brida mantiene esta versión como sin comprobar"
        let desconocida = try preparar("desconocida", filas: [
            ["id": "ffmpeg", "estado": "reutilizada_con_aviso", "estado_version": "versión sin comprobar",
             "decision": "usar_con_aviso", "ruta": "@ffmpeg", "version": "8.0", "aviso": avisoSinComprobar],
            ["id": "ffprobe", "estado": "reutilizada_con_aviso", "estado_version": "versión sin comprobar",
             "decision": "usar_con_aviso", "ruta": "@ffprobe", "version": "8.0", "aviso": avisoSinComprobar],
        ])
        defer {
            do { try FileManager.default.removeItem(at: desconocida.raiz) }
            catch { Issue.record("no se pudo retirar la fixture sin comprobar: \(error)") }
        }
        #expect(VideoEdicionNucleo.detectarFFmpeg(entorno: entorno, recursosBundle: desconocida.recursos,
                                                  casa: desconocida.casa.path)?.path == desconocida.ffmpeg.path,
                "Swift no impone un mínimo de versión paralelo al resolutor")
        #expect(VideoEdicionNucleo.avisoSeguridadFFmpeg(entorno: entorno, recursosBundle: desconocida.recursos,
                                                         casa: desconocida.casa.path)
                    == avisoSinComprobar,
                "una versión no indexada en OSV sigue siendo desconocida y se advierte en el editor")
        #expect(EnsambladoVideoNucleo.detectarFFprobe(
            entorno: entorno, recursosBundle: desconocida.recursos,
            casa: desconocida.casa.path)?.path == desconocida.ffprobe.path,
                "ffprobe conserva su ruta cuando la versión se debe presentar con aviso")

        let reutilizadaSinComprobar = try preparar("reutilizada-sin-comprobar", filas: [
            ["id": "ffmpeg", "estado": "reutilizada", "estado_version": "versión sin comprobar",
             "decision": "reutilizar_externa", "ruta": "@ffmpeg"],
            ["id": "ffprobe", "estado": "reutilizada", "estado_version": "versión sin comprobar",
             "decision": "reutilizar_externa", "ruta": "@ffprobe"],
        ])
        defer {
            do { try FileManager.default.removeItem(at: reutilizadaSinComprobar.raiz) }
            catch { Issue.record("no se pudo retirar la fixture reutilizada sin comprobar: \(error)") }
        }
        #expect(VideoEdicionNucleo.resolucionFFmpeg(
            entorno: entorno, recursosBundle: reutilizadaSinComprobar.recursos,
            casa: reutilizadaSinComprobar.casa.path)?.ruta == nil,
                "FFmpeg no admite como reutilizada una versión sin comprobar")
        #expect(EnsambladoVideoNucleo.detectarFFprobe(
            entorno: entorno, recursosBundle: reutilizadaSinComprobar.recursos,
            casa: reutilizadaSinComprobar.casa.path) == nil,
                "ffprobe aplica la misma regla de admisión que FFmpeg")
    }

    @Test("Python y Swift comparten el estado real de ffprobe sin corrección")
    func contratoRealDeFFprobe() throws {
        guard let temporalTexto = ProcessInfo.processInfo.environment["TMPDIR"] else {
            Issue.record("la prueba requiere TMPDIR aislado")
            return
        }
        let raizApp = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let variables = ProcessInfo.processInfo.environment
        let python = variables["BASE01_PYTHON"] ?? PythonDePruebas.ruta
        let biblioteca = variables["GESTOR_LIB"]
            ?? raizApp.appendingPathComponent("backend", isDirectory: true).path
        guard FileManager.default.isExecutableFile(atPath: python),
              FileManager.default.fileExists(atPath: biblioteca, isDirectory: nil) else {
            Issue.record("la prueba necesita el Python y backend del árbol aislado")
            return
        }
        let temporal = URL(fileURLWithPath: temporalTexto, isDirectory: true).standardizedFileURL
        let raiz = temporal.appendingPathComponent("contrato-ffprobe-\(UUID().uuidString)", isDirectory: true)
        let binarios = raiz.appendingPathComponent("bin", isDirectory: true)
        let casa = raiz.appendingPathComponent("home", isDirectory: true)
        let control = raiz.appendingPathComponent("modelos-control")
        let generador = raiz.appendingPathComponent("estado.py")
        defer {
            do { try FileManager.default.removeItem(at: raiz) }
            catch { Issue.record("no se pudo retirar la fixture de ffprobe: \(error)") }
        }
        try FileManager.default.createDirectory(at: binarios, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: casa, withIntermediateDirectories: true)
        for nombre in ["ffmpeg", "ffprobe"] {
            let ejecutable = binarios.appendingPathComponent(nombre)
            try "#!/bin/sh\nprintf '%s\\n' '\(nombre) version 9.1'\n".write(to: ejecutable,
                                                                    atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ejecutable.path)
        }
        func pythonLiteral(_ texto: String) -> String {
            let escapado = texto
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            return "'\(escapado)'"
        }
        let programa = """
        import json, sys
        from pathlib import Path
        sys.path.insert(0, \(pythonLiteral(biblioteca)))
        from gestor_modelos import base, motores
        raiz = Path(__file__).resolve().parent
        binarios = raiz / "bin"
        datos = base.cargar_manifiesto()
        ids = ("ffmpeg", "ffprobe")
        datos["componentes"] = [fila for fila in datos["componentes"] if fila["id"] in ids]
        datos["ejecutables_declarados"] = list(ids)
        base._DIRECTORIOS_USUARIO = ()
        motores._no_responde = lambda _ruta: False
        def consultar(_pieza, _version):
            return {"ultima": "9.1", "avisos": [{"id": "CVE-2026-137076", "versiones_corregidas": []}]}
        estado = base.estado(manifiesto=datos, path=str(binarios), casa=str(raiz / "home"),
                             consultar=consultar, incluir_registros=False)
        print(json.dumps(estado, ensure_ascii=False))
        """
        try programa.write(to: generador, atomically: true, encoding: .utf8)
        try "#!/bin/sh\nexec '\(python)' '\(generador.path)'\n".write(to: control,
                                                                      atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: control.path)
        let entorno = ["PATH": "/usr/bin:/bin", "BRIDA_MODELOS_CONTROL": control.path]
        // Python la devuelve sin enlaces, y la carpeta temporal de macOS (`/var`) es uno.
        #expect(EnsambladoVideoNucleo.detectarFFprobe(
            entorno: entorno, recursosBundle: nil, casa: casa.path
        )?.resolvingSymlinksInPath() == binarios.appendingPathComponent("ffprobe").resolvingSymlinksInPath(),
                "el consumidor Swift acepta el mismo estado que emite base.estado")
        let fila = ResolvedorEjecutables.dependenciaBase(
            "ffprobe", recursosBundle: nil, entorno: entorno, casa: casa.path)
        #expect(fila?.estado == "reutilizada_con_aviso")
        #expect(fila?.estadoVersion == "vulnerable_sin_corrección")
        #expect(fila?.decision == "usar_con_aviso")
    }

    @Test("La semilla crea un MP4 real en BRIDA_TMP y el error del editor es propio")
    func semillaVideoRealYErrorLocalizado() async throws {
        guard let temporal = ProcessInfo.processInfo.environment["BRIDA_TMP"] else {
            Issue.record("la prueba requiere BRIDA_TMP aislado")
            return
        }
        let raiz = URL(fileURLWithPath: temporal, isDirectory: true)
            .appendingPathComponent("video-temporal-\(UUID().uuidString)", isDirectory: true)
        let carpeta = raiz.appendingPathComponent("demostracion", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let argumentos = ["brida", "--seccion=galeria", "--volumen=generaciones", "--volumen-video=1",
                         "--volumen-n=3", "--volumen-video-carpeta=\(carpeta.path)"]
        let elementos = try #require(SemillaCapturaVolumen.elementosGaleriaSolicitados(en: argumentos))
        #expect(elementos.count == 3)
        let ruta = try #require(elementos.first?.salidas.first?.ruta)
        let video = URL(fileURLWithPath: ruta)
        #expect(video.path.hasPrefix(temporal + "/"))
        #expect(((try FileManager.default.attributesOfItem(atPath: video.path)[.size] as? NSNumber)?.intValue ?? 0) > 1_000)
        let asset = AVURLAsset(url: video)
        #expect(try await asset.load(.isPlayable))
        #expect((try await asset.load(.duration)).seconds > 1)
        let motor = MotorVideoEdicion()
        await motor.cargarA(video)
        #expect(motor.error == nil)
        #expect(motor.duracion > 1)
        motor.soltar()

        let archivoAusente = raiz.appendingPathComponent("ausente.mp4")
        let motorConError = MotorVideoEdicion()
        await motorConError.cargarA(archivoAusente)
        #expect(motorConError.error == "No se pudo abrir el vídeo. El archivo no existe o está dañado.")
        #expect(motorConError.error?.contains("The operation could not be completed") == false)
        motorConError.soltar()
    }

    @Test("la consulta lenta de FFmpeg no bloquea la interfaz")
    func resolverFFmpegEnSegundoPlano() async {
        let ruta = URL(fileURLWithPath: "/tmp/ffmpeg-prueba-aislada")
        let sesion = SesionExportacionVideo()
        let consulta = Task {
            await sesion.resolverFFmpeg {
                Thread.sleep(forTimeInterval: 0.25)
                return ResultadoResolucionFFmpeg(ruta: ruta, estado: "reutilizada_con_aviso",
                                                  estadoVersion: "vulnerable_sin_corrección",
                                                  decision: "usar_con_aviso", aviso: "aviso de prueba")
            }
        }
        _ = await esperarConPlazo(cada: .milliseconds(2)) { sesion.comprobandoFFmpeg }
        #expect(sesion.comprobandoFFmpeg)
        #expect(sesion.ffmpeg == nil)
        await consulta.value
        #expect(sesion.ffmpeg == ruta)
        #expect(sesion.avisoSeguridadFFmpeg == "aviso de prueba")
        #expect(!sesion.comprobandoFFmpeg)
    }

    @Test("erroresDeCadaRutaLleganTraducidosALaUI")
    @MainActor
    func erroresDeCadaRutaLleganTraducidosALaUI() async throws {
        let descripcion = "The operation could not be completed."
        let error = NSError(domain: "ErrorDePrueba", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: descripcion])
        for ruta in RutaErrorVideo.allCases {
            var mensajeRecibidoPorUI: String?
            asignarMensajeErrorVideo(error, en: ruta) { mensajeRecibidoPorUI = $0 }
            #expect(mensajeRecibidoPorUI == ruta.textoUsuario,
                    "\(ruta.contexto) entrega a la UI el texto traducido")
            #expect(mensajeRecibidoPorUI?.contains(descripcion) == false,
                    "\(ruta.contexto) no expone localizedDescription")
        }
        var faseEnPantalla = FaseEnsambladoGaleria.eligiendo
        var creaciones = 0
        let control = ControlGeneracionEnsambladoGaleria()
        let salidaUI = SalidaEnsambladoGaleria(
            alAsignarEnsamblador: { _ in },
            alCambiarFase: { faseEnPantalla = $0 },
            alCambiarProgreso: { _ in },
            alTerminar: { _ in }
        )
        let rutas = RutasHerramientasEnsamblado(
            ffmpeg: URL(fileURLWithPath: "/Volumes/DiscoExterno/usuario-prueba/ffmpeg"),
            ffprobe: URL(fileURLWithPath: "/Volumes/DiscoExterno/usuario-prueba/ffprobe")
        )
        await control.resolverYEnsamblar(
            identificador: control.generacionActual,
            rutas: rutas,
            clips: [],
            formato: .mp4,
            raizGeneraciones: URL(fileURLWithPath: "/Volumes/DiscoExterno/usuario-prueba/generaciones"),
            tareaCancelada: { false },
            crearEnsamblador: { _, _ in
                creaciones += 1
                return EjecutorVideoGaleriaDiferido(alCancelar: {}, alEjecutar: {
                    throw error
                })
            },
            salida: salidaUI
        )
        #expect(faseEnPantalla == .error(RutaErrorVideo.ensamblado.textoUsuario),
                "la fase que recibe la pantalla contiene el mensaje traducido de producción")
        #expect(faseEnPantalla != .error(descripcion),
                "la pantalla no muestra la descripción inglesa del sistema")
        #expect(creaciones == 1)
        #expect(MensajesErrorVideo.traducir(
            ErrorEnsambladoVideo.falloFFmpeg(descripcion), en: .ensamblado)
                == "FFmpeg no pudo completar el ensamblado. Revisa los clips e inténtalo de nuevo.")
        #expect(MensajesErrorVideo.traducir(
            ErrorExportacionVideo.noSePudoIniciar(descripcion), en: .exportacion)
                == "No se pudo iniciar FFmpeg. Comprueba la instalación e inténtalo de nuevo.")
        #expect(MensajesErrorVideo.traducir(
            ErrorVideoUI.cargaAudioSustitucion, en: .audio)
                == "No se pudo cargar el audio de sustitución. Comprueba el archivo y vuelve a elegirlo.")
        #expect(MensajesErrorVideo.traducir(
            ErrorVideoUI.ffmpegNoDisponible, en: .exportacion)
                == "FFmpeg no está instalado en este Mac.")
        #expect(MensajesErrorVideo.traducir(
            ErrorVideoUI.audioSustitutoNoDisponible, en: .exportacion)
                == VideoEdicionNucleo.audioSustitutoNoDisponible)

    }

    @Test("cancelarDuranteResolucionYReintento")
    @MainActor
    func cancelarDuranteResolucionYReintento() async throws {
        guard let temporal = ProcessInfo.processInfo.environment["BRIDA_TMP"] else {
            Issue.record("la prueba requiere BRIDA_TMP aislado")
            return
        }
        let raiz = URL(fileURLWithPath: temporal, isDirectory: true)
            .appendingPathComponent("cancelacion-ensamblado-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: raiz) }
            catch { Issue.record("no se pudo retirar la salida temporal de la cancelación: \(error)") }
        }
        let carpetaGeneracion = raiz.appendingPathComponent("generacion", isDirectory: true)
        let salida = carpetaGeneracion.appendingPathComponent("ensamblado.mp4")
        let rutasValidas = RutasHerramientasEnsamblado(
            ffmpeg: URL(fileURLWithPath: "/Volumes/DiscoExterno/usuario-prueba/ffmpeg"),
            ffprobe: URL(fileURLWithPath: "/Volumes/DiscoExterno/usuario-prueba/ffprobe")
        )
        let rutasSinFFmpeg = RutasHerramientasEnsamblado(ffmpeg: nil, ffprobe: rutasValidas.ffprobe)
        let resolucionA = ResolucionEnsambladoDiferida()
        let resolucionB = ResolucionEnsambladoDiferida()
        let control = ControlGeneracionEnsambladoGaleria()
        let resultado = ResultadoEnsamblado(
            jobId: "prueba-cancelacion",
            carpeta: carpetaGeneracion,
            salida: salida,
            duracion: 1,
            ancho: 16,
            alto: 16,
            fps: 24,
            formato: .mp4
        )
        var fase = FaseEnsambladoGaleria.eligiendo
        var progreso = 0.0
        var ensambladorActual: (any EjecutorVideoGaleria)?
        var creaciones = 0
        var llamadasAEnsamblar = 0
        var finales = 0
        var alConstruir: (@MainActor () -> Void)?
        var ejecucionDiferida: EjecucionEnsambladoDiferida?
        var cancelarAntesDelMovimiento = false
        var escribirSalidaSiSeEjecuta = true
        var comprobacionesCancelacion = 0
        var cancelarEnComprobacion: Int?
        let salidaUI = SalidaEnsambladoGaleria(
            alAsignarEnsamblador: { ensambladorActual = $0 },
            alCambiarFase: { fase = $0 },
            alCambiarProgreso: { progreso = $0 },
            alTerminar: { _ in finales += 1 }
        )

        let alResolver: @MainActor (UUID, RutasHerramientasEnsamblado) async -> Void = { identificador, rutas in
            await control.resolverYEnsamblar(
                identificador: identificador,
                rutas: rutas,
                clips: [],
                formato: .mp4,
                raizGeneraciones: raiz,
                tareaCancelada: {
                    comprobacionesCancelacion += 1
                    return Task.isCancelled || cancelarEnComprobacion.map {
                        $0 == comprobacionesCancelacion
                    } == true
                },
                crearEnsamblador: { _, _ in
                    creaciones += 1
                    alConstruir?()
                    return EjecutorVideoGaleriaDiferido(
                        alCancelar: {},
                        alEjecutar: {
                            llamadasAEnsamblar += 1
                            if let ejecucionDiferida {
                                let resultado = await ejecucionDiferida.ejecutar()
                                if cancelarAntesDelMovimiento && Task.isCancelled {
                                    throw ErrorEnsambladoVideo.cancelado
                                }
                                return resultado
                            }
                            if escribirSalidaSiSeEjecuta {
                                do {
                                    try FileManager.default.createDirectory(
                                        at: carpetaGeneracion, withIntermediateDirectories: true)
                                    try Data("salida no autorizada".utf8).write(to: salida)
                                }
                                catch { Issue.record("no se pudo escribir la salida temporal: \(error)") }
                            }
                            return resultado
                        }
                    )
                },
                salida: salidaUI
            )
        }

        let resolucionSinCancelarA = ResolucionEnsambladoDiferida()
        let resolucionSinCancelarB = ResolucionEnsambladoDiferida()
        let intentoSinCancelarA = control.iniciar(
            alIniciar: { _ in fase = .ensamblando },
            resolver: { await resolucionSinCancelarA.resolver() },
            alResolver: alResolver
        )
        await resolucionSinCancelarA.esperarInicio()
        let intentoSinCancelarB = control.iniciar(
            alIniciar: { _ in fase = .ensamblando },
            resolver: { await resolucionSinCancelarB.resolver() },
            alResolver: alResolver
        )
        await resolucionSinCancelarB.esperarInicio()
        #expect(!intentoSinCancelarA.tarea.isCancelled,
                "iniciar B no cancela A por sí solo")
        await resolucionSinCancelarA.completar(rutasValidas)
        await intentoSinCancelarA.tarea.value
        #expect(creaciones == 0, "la generación obsoleta no crea un ensamblador")
        #expect(llamadasAEnsamblar == 0, "la generación obsoleta no inicia el ensamblado")
        #expect(ensambladorActual == nil)
        #expect(fase == .ensamblando, "A no modifica la fase visible de B")
        #expect(finales == 0, "A no confirma un resultado que todavía no existe")
        #expect(!FileManager.default.fileExists(atPath: salida.path),
                "A no deja un archivo al terminar después de B")
        #expect(control.generacionActual == intentoSinCancelarB.identificador)
        #expect(control.cancelarResolucion(), "B conserva su tarea tras finalizar A")
        await resolucionSinCancelarB.completar(rutasValidas)
        await intentoSinCancelarB.tarea.value
        #expect(creaciones == 0)
        #expect(llamadasAEnsamblar == 0)
        #expect(!FileManager.default.fileExists(atPath: salida.path))
        if FileManager.default.fileExists(atPath: salida.path) {
            do { try FileManager.default.removeItem(at: salida) }
            catch { Issue.record("no se pudo retirar la salida de la mutación: \(error)") }
        }
        if FileManager.default.fileExists(atPath: carpetaGeneracion.path) {
            do { try FileManager.default.removeItem(at: carpetaGeneracion) }
            catch { Issue.record("no se pudo retirar la carpeta de la mutación: \(error)") }
        }
        fase = .eligiendo
        progreso = 0
        finales = 0

        let intentoA = control.iniciar(
            alIniciar: { _ in fase = .ensamblando },
            resolver: { await resolucionA.resolver() },
            alResolver: alResolver
        )
        await resolucionA.esperarInicio()
        #expect(control.cancelarResolucion(), "la cancelación A debe tener una tarea")

        let intentoB = control.iniciar(
            alIniciar: { _ in fase = .ensamblando },
            resolver: { await resolucionB.resolver() },
            alResolver: alResolver
        )
        await resolucionB.esperarInicio()
        await resolucionA.completar(rutasSinFFmpeg)
        await intentoA.tarea.value
        #expect(control.generacionActual == intentoB.identificador)
        #expect(fase == .ensamblando, "A no cambia el estado visible de B")

        #expect(control.cancelarResolucion(), "la cancelación B debe alcanzar su tarea")
        await resolucionB.completar(rutasValidas)
        await intentoB.tarea.value

        #expect(creaciones == 0)
        #expect(llamadasAEnsamblar == 0)
        #expect(ensambladorActual == nil)
        #expect(progreso == 0)
        #expect(!FileManager.default.fileExists(atPath: salida.path))

        escribirSalidaSiSeEjecuta = false
        comprobacionesCancelacion = 0
        cancelarEnComprobacion = 2
        let creacionesAntesDeSegundaGuarda = creaciones
        let resolucionE = ResolucionEnsambladoDiferida()
        let intentoE = control.iniciar(
            alIniciar: { _ in fase = .ensamblando },
            resolver: { await resolucionE.resolver() },
            alResolver: alResolver
        )
        await resolucionE.esperarInicio()
        await resolucionE.completar(rutasValidas)
        await intentoE.tarea.value
        #expect(comprobacionesCancelacion == 2,
                "la cancelación simulada ocurre justo en la segunda guarda de generación")
        #expect(creaciones == creacionesAntesDeSegundaGuarda,
                "la segunda guarda impide crear un ensamblador ya cancelado")
        #expect(llamadasAEnsamblar == 0)
        #expect(ensambladorActual == nil)
        #expect(!FileManager.default.fileExists(atPath: salida.path))

        cancelarEnComprobacion = nil
        comprobacionesCancelacion = 0
        let resolucionC = ResolucionEnsambladoDiferida()
        alConstruir = { #expect(control.cancelarResolucion(), "cancelación durante la construcción") }
        let intentoC = control.iniciar(
            alIniciar: { _ in fase = .ensamblando },
            resolver: { await resolucionC.resolver() },
            alResolver: alResolver
        )
        await resolucionC.esperarInicio()
        await resolucionC.completar(rutasValidas)
        await intentoC.tarea.value
        #expect(creaciones == 1)
        #expect(llamadasAEnsamblar == 0, "una generación invalidada al crear no inicia FFmpeg")
        #expect(ensambladorActual == nil, "la generación obsoleta no se guarda en la UI")
        #expect(progreso == 0)
        #expect(!FileManager.default.fileExists(atPath: salida.path))

        alConstruir = nil
        escribirSalidaSiSeEjecuta = false
        let resolucionD = ResolucionEnsambladoDiferida()
        let ensambladoD = EjecucionEnsambladoDiferida()
        ejecucionDiferida = ensambladoD
        let intentoD = control.iniciar(
            alIniciar: { _ in fase = .ensamblando },
            resolver: { await resolucionD.resolver() },
            alResolver: alResolver
        )
        await resolucionD.esperarInicio()
        await resolucionD.completar(rutasValidas)
        await ensambladoD.esperarInicio()
        #expect(ensambladorActual != nil)
        let carpetaTemporalConfirmada = raiz.appendingPathComponent("temporal-confirmada", isDirectory: true)
        try FileManager.default.createDirectory(at: carpetaTemporalConfirmada, withIntermediateDirectories: true)
        try Data("salida confirmada".utf8)
            .write(to: carpetaTemporalConfirmada.appendingPathComponent("ensamblado.mp4"), options: .atomic)
        try FileManager.default.moveItem(at: carpetaTemporalConfirmada, to: carpetaGeneracion)
        control.cancelarTareaVigente()
        ensambladorActual?.cancelar()
        await ensambladoD.completar(resultado)
        await intentoD.tarea.value
        #expect(fase == .exito(resultado), "un archivo movido se confirma aunque llegue cancelación")
        #expect(ensambladorActual == nil)
        #expect(progreso == 0)
        #expect(finales == 1, "un resultado ya movido llega a alTerminar")
        #expect(FileManager.default.fileExists(atPath: salida.path),
                "la salida comprometida permanece disponible en la Galería")
        do { try FileManager.default.removeItem(at: carpetaGeneracion) }
        catch { Issue.record("no se pudo retirar la salida confirmada de la prueba: \(error)") }

        finales = 0
        cancelarAntesDelMovimiento = true
        let resolucionF = ResolucionEnsambladoDiferida()
        let ensambladoF = EjecucionEnsambladoDiferida()
        ejecucionDiferida = ensambladoF
        let intentoF = control.iniciar(
            alIniciar: { _ in fase = .ensamblando },
            resolver: { await resolucionF.resolver() },
            alResolver: alResolver
        )
        await resolucionF.esperarInicio()
        await resolucionF.completar(rutasValidas)
        await ensambladoF.esperarInicio()
        control.cancelarTareaVigente()
        ensambladorActual?.cancelar()
        await ensambladoF.completar(resultado)
        await intentoF.tarea.value
        #expect(fase == .eligiendo, "la cancelación anterior a mover descarta el resultado")
        #expect(ensambladorActual == nil)
        #expect(progreso == 0)
        #expect(finales == 0, "la cancelación anterior al movimiento no notifica éxito")
        #expect(!FileManager.default.fileExists(atPath: salida.path))
    }

    @Test("la firma de detectarFFprobe solo contiene parámetros que usa")
    func firmaDetectarFFprobe() {
        let resolver: ([String: String], URL?, String?, (String) -> Bool) -> URL? =
            EnsambladoVideoNucleo.detectarFFprobe
        #expect(resolver(["PATH": "/usr/bin:/bin"], nil, "/Volumes/DiscoExterno/usuario-prueba",
                         { _ in false }) == nil)
    }

    @Test("la consulta de herramientas del ensamblado deja libre MainActor")
    func resolverHerramientasEnSegundoPlano() async throws {
        guard let temporalTexto = ProcessInfo.processInfo.environment["TMPDIR"] else {
            Issue.record("la prueba necesita el TMPDIR aislado")
            return
        }
        let raiz = URL(fileURLWithPath: temporalTexto, isDirectory: true)
            .appendingPathComponent("ensamblado-lento-\(UUID().uuidString)", isDirectory: true)
        let casa = raiz.appendingPathComponent("home", isDirectory: true)
        let binarios = raiz.appendingPathComponent("bin", isDirectory: true)
        let control = raiz.appendingPathComponent("modelos-control")
        try FileManager.default.createDirectory(at: casa, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: binarios, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: raiz) }
            catch { Issue.record("no se pudo retirar la fixture de base estado lenta: \(error)") }
        }

        let ffmpeg = binarios.appendingPathComponent("ffmpeg")
        let ffprobe = binarios.appendingPathComponent("ffprobe")
        for ruta in [ffmpeg, ffprobe] {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: ruta)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ruta.path)
        }
        let respuesta = try JSONSerialization.data(withJSONObject: [
            "estado": "ok",
            "dependencias": [
                ["id": "ffmpeg", "estado": "reutilizada", "estado_version": "9.1",
                 "decision": "reutilizar_externa", "ruta": ffmpeg.path],
                ["id": "ffprobe", "estado": "reutilizada", "estado_version": "9.1",
                 "decision": "reutilizar_externa", "ruta": ffprobe.path],
            ],
        ])
        let json = String(decoding: respuesta, as: UTF8.self)
        let marca = raiz.appendingPathComponent("empezado")
        let script = "#!/bin/sh\n[ \"$*\" = \"base estado --json\" ] || exit 20\n: > '\(marca.path)'\n/bin/sleep 3\nprintf '%s' '\(json)'\n"
        try Data(script.utf8).write(to: control)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: control.path)

        let entorno = ["PATH": "/usr/bin:/bin", "BRIDA_MODELOS_CONTROL": control.path]
        let resolver: @Sendable () -> RutasHerramientasEnsamblado = {
            let rutaFFmpeg = VideoEdicionNucleo.resolucionFFmpeg(
                entorno: entorno, recursosBundle: nil, casa: casa.path)?.ruta
            let rutaFFprobe = EnsambladoVideoNucleo.detectarFFprobe(
                entorno: entorno, recursosBundle: nil, casa: casa.path)
            return RutasHerramientasEnsamblado(ffmpeg: rutaFFmpeg, ffprobe: rutaFFprobe)
        }

        let inicio = Date()
        let resuelta = Mutex(false)
        let consulta = Task { @MainActor in
            let rutas = await ResolutorHerramientasEnsamblado.resolver(con: resolver)
            resuelta.withLock { $0 = true }
            return rutas
        }
        _ = await esperarConPlazo(cada: .milliseconds(10)) { FileManager.default.fileExists(atPath: marca.path) }
        #expect(!resuelta.withLock { $0 },
                "la interfaz responde mientras `base estado` duerme 3 s")
        let rutas = await consulta.value
        let duracionTotal = Date().timeIntervalSince(inicio)
        #expect(duracionTotal >= 2.5, "la fixture debe recorrer la consulta falsa de 3 s")
        #expect(rutas == RutasHerramientasEnsamblado(ffmpeg: ffmpeg, ffprobe: ffprobe))
    }

    @Test("base estado termina si supera el plazo global")
    func consultaBaseEstadoTieneLimite() throws {
        guard let temporalTexto = ProcessInfo.processInfo.environment["TMPDIR"] else {
            Issue.record("la prueba necesita el TMPDIR aislado")
            return
        }
        let raiz = URL(fileURLWithPath: temporalTexto, isDirectory: true)
            .appendingPathComponent("base-ffmpeg-timeout-\(UUID().uuidString)", isDirectory: true)
        let control = raiz.appendingPathComponent("modelos-control")
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: raiz) }
            catch { Issue.record("no se pudo retirar la fixture de timeout: \(error)") }
        }
        try Data("#!/bin/sh\nexec /bin/sleep 2\n".utf8).write(to: control)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: control.path)
        let entorno = ["PATH": "/usr/bin:/bin", "BRIDA_MODELOS_CONTROL": control.path]
        let inicio = Date()
        let resultado = ResolvedorEjecutables.dependenciaBase(
            "ffmpeg", recursosBundle: nil, entorno: entorno,
            casa: raiz.appendingPathComponent("home").path, tiempoMaximoS: 0.1)
        let duracion = Date().timeIntervalSince(inicio)
        #expect(resultado == nil)
        #expect(duracion < 1, "la consulta debe devolver fallo al superar su plazo, no dejar la sesión cargando")
    }

    @Test("base estado drena más de 100 KB antes de esperar al proceso")
    func salidaBaseEstadoMayorDeCienKB() throws {
        guard let temporalTexto = ProcessInfo.processInfo.environment["TMPDIR"] else {
            Issue.record("la prueba necesita el TMPDIR aislado")
            return
        }
        let raiz = URL(fileURLWithPath: temporalTexto, isDirectory: true)
            .appendingPathComponent("base-json-grande-\(UUID().uuidString)", isDirectory: true)
        let control = raiz.appendingPathComponent("modelos-control")
        defer { try? FileManager.default.removeItem(at: raiz) }
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let fila = "{\"estado\":\"ok\",\"dependencias\":[{\"id\":\"ffmpeg\",\"estado\":\"reutilizada_con_aviso\",\"estado_version\":\"vulnerable_sin_corrección\",\"ruta\":\"/tmp/ffmpeg\"}]}"
        let script = "#!/bin/sh\n[ \"$*\" = \"base estado --json\" ] || exit 20\nprintf '%s' '\(fila)'\nprintf '%120000s' ''\n"
        try script.write(to: control, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: control.path)
        let inicio = Date()
        let estado = ResolvedorEjecutables.dependenciaBase(
            "ffmpeg", recursosBundle: nil,
            entorno: ["PATH": "/usr/bin:/bin", "BRIDA_MODELOS_CONTROL": control.path],
            casa: raiz.appendingPathComponent("home").path,
            tiempoMaximoS: 3)
        let duracion = Date().timeIntervalSince(inicio)
        #expect(estado?.estado == "reutilizada_con_aviso",
                "el proceso escribe un JSON válido seguido de 120 KB de espacios antes de salir")
        #expect(estado?.estadoVersion == "vulnerable_sin_corrección")
        #expect(duracion < 2.5, "la tubería debe drenarse antes de esperar al proceso; tardó \(duracion) s")
    }

    @Test("MP4 usa H.264 y AAC con progreso por tubería")
    func argumentosMP4() {
        let args = VideoEdicionNucleo.argumentosFFmpeg(
            entrada: URL(fileURLWithPath: "/tmp/clip.mp4"),
            salida: URL(fileURLWithPath: "/tmp/salida.mp4"),
            ajustes: AjustesExportacionVideo(formato: .mp4,
                                             rango: RangoVideo(inicio: 1, fin: 2.5)))
        #expect(args.contains("libx264"))
        #expect(args.contains("aac"))
        #expect(args.contains("-ss"))
        #expect(args.contains("1.000"))
        #expect(args.contains("1.500"))
        #expect(args.contains("-progress"))
        #expect(args.last == "/tmp/salida.mp4")
        #expect(!args.contains("-vf"))
    }

    @Test("GIF lleva paleta y no intenta audio")
    func argumentosGIF() {
        let args = VideoEdicionNucleo.argumentosFFmpeg(
            entrada: URL(fileURLWithPath: "/tmp/clip.mov"),
            salida: URL(fileURLWithPath: "/tmp/salida.gif"),
            ajustes: AjustesExportacionVideo(formato: .gif, fpsGif: 12, anchoMaximoGif: 480))
        let filtro = args.first(where: { $0.contains("fps=12") }) ?? ""
        #expect(filtro.contains("palettegen"))
        #expect(filtro.contains("paletteuse"))
        #expect(args.contains("-an"))
        #expect(args.contains(where: { $0.contains("fps=12") }))
        #expect(args.contains(where: { $0.contains("scale=480:-2") }))
    }

    @Test("WebM usa VP9 y Opus")
    func argumentosWebM() {
        let args = VideoEdicionNucleo.argumentosFFmpeg(
            entrada: URL(fileURLWithPath: "/tmp/clip.mp4"),
            salida: URL(fileURLWithPath: "/tmp/salida.webm"),
            ajustes: AjustesExportacionVideo(formato: .webm))
        #expect(args.contains("libvpx-vp9"))
        #expect(args.contains("libopus"))
        #expect(args.contains("-b:v"))
    }

    @Test("El progreso entiende microsegundos y el formato de tiempo")
    func progreso() {
        #expect(VideoEdicionNucleo.segundosDeProgreso("out_time_us=1500000") == 1.5)
        #expect(VideoEdicionNucleo.segundosDeProgreso("out_time_ms=2500000") == 2.5)
        #expect(VideoEdicionNucleo.segundosDeProgreso("out_time=00:00:03.250000") == 3.25)
        #expect(VideoEdicionNucleo.segundosDeProgreso("frame=42") == nil)
        #expect(VideoEdicionNucleo.segundosDeProgreso("out_time_us=no") == nil)
        #expect(VideoEdicionNucleo.fraccionProgreso(segundos: 1, rango: RangoVideo(inicio: 0, fin: 4),
                                                   duracionTotal: 10) == 0.25)
        #expect(VideoEdicionNucleo.fraccionProgreso(segundos: 8, rango: nil, duracionTotal: 10) == 0.8)
    }

    // MARK: - Captura

    @Test("La raíz de generaciones se reconoce desde la carpeta de un vídeo")
    func raizGeneraciones() {
        let carpeta = URL(fileURLWithPath: "/volumen-simulado/AI/generaciones/video/2026-11-30/616a4c12")
        #expect(VideoEdicionNucleo.raizGeneraciones(desdeCarpeta: carpeta)?.path
                == "/volumen-simulado/AI/generaciones")
        #expect(VideoEdicionNucleo.raizGeneraciones(
            desdeCarpeta: URL(fileURLWithPath: "/tmp/video/2026-11-30/abc")) == nil)
    }

    @Test("El identificador de la captura es hexadecimal y estable")
    func identificador() {
        let fecha = Date(timeIntervalSince1970: 1_800_000_000)
        let primero = VideoEdicionNucleo.identificadorCaptura(
            origen: "616a4c12", fecha: fecha, nombre: "clip.mp4")
        let segundo = VideoEdicionNucleo.identificadorCaptura(
            origen: "616a4c12", fecha: fecha, nombre: "clip.mp4")
        #expect(primero == segundo)
        #expect(primero.count == 16)
        #expect(primero.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }

    @Test("La receta de la captura enlaza su PNG con el vídeo de origen")
    func recetaCaptura() throws {
        let fecha = Date(timeIntervalSince1970: 1_800_000_000)
        let datos = try VideoEdicionNucleo.recetaCapturaJSON(
            rutaPNG: "/volumen-simulado/AI/generaciones/imagen/2027-01-15/abcdef0123456789/fotograma.png",
            bytes: 1234, sha256: "abc",
            resolucion: "1920x1080",
            rutaVideo: "/volumen-simulado/AI/generaciones/video/2026-11-30/616a4c12/salida.mp4",
            jobIdOrigen: "616a4c12", fotograma: 1.25, fecha: fecha)
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto["tipo"] as? String == "imagen")
        #expect(objeto["modo"] as? String == "captura")
        #expect((objeto["terminada"] as? String)?.count == 19)
        let salidas = try #require(objeto["salidas"] as? [[String: Any]])
        #expect(salidas.first?["mime"] as? String == "image/png")
        #expect((salidas.first?["ruta"] as? String)?.hasSuffix("/fotograma.png") == true)
        let entradas = try #require(objeto["entradas"] as? [[String: Any]])
        #expect(entradas.first?["origen_job_id"] as? String == "616a4c12")
        let captura = try #require(objeto["captura"] as? [String: Any])
        #expect(captura["fotograma_s"] as? Double == 1.25)
        let metricas = try #require(objeto["metricas"] as? [String: Any])
        #expect(metricas["resolucion"] as? String == "1920x1080")
    }

    @Test("La captura crea una generación de imagen con su receta dentro")
    func capturaEnGaleria() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-galeria-\(UUID().uuidString)/generaciones", isDirectory: true)
        let carpetaVideo = raiz
            .appendingPathComponent("video/2026-11-30/616a4c12", isDirectory: true)
        try FileManager.default.createDirectory(at: carpetaVideo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz.deletingLastPathComponent()) }
        let videoURL = carpetaVideo.appendingPathComponent("salida_00001_.mp4")
        try Data([0]).write(to: videoURL)
        let video = VideoGaleriaEditable(id: "616a4c12", ruta: videoURL,
                                         titulo: "clip", carpeta: carpetaVideo, fecha: "30/11/26")
        let datos = Data([0x89, 0x50, 0x4E, 0x47])
        let resultado = try ArchivosVideoGaleria.capturarFotograma(
            datos: datos, ancho: 1920, alto: 1080, instante: 1.25, video: video)
        #expect(resultado.png.lastPathComponent == "fotograma.png")
        #expect(FileManager.default.fileExists(atPath: resultado.png.path))
        let recetaURL = resultado.generacion.appendingPathComponent("receta.json")
        let objeto = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: recetaURL)) as? [String: Any])
        #expect(objeto["tipo"] as? String == "imagen")
        #expect((objeto["salidas"] as? [[String: Any]])?.first?["ruta"] as? String == resultado.png.path)
    }

    @Test("La señal de cierre no alcanza a otro proceso que haya heredado el PID")
    nonisolated func senalSoloAlMismoProceso() throws {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: "/bin/sleep")
        proceso.arguments = ["60"]
        try proceso.run()
        defer { if proceso.isRunning { proceso.terminate() } }
        let inicio = try #require(ArchivoSesionControlMac.Supervisor.marcaDeInicio(proceso.processIdentifier))
        #expect(!ExportadorVideoFFmpeg.matar(proceso.processIdentifier, inicio: inicio + 1))
        #expect(proceso.isRunning)
        #expect(ExportadorVideoFFmpeg.matar(proceso.processIdentifier, inicio: inicio))
        proceso.waitUntilExit()
        #expect(proceso.terminationStatus == SIGKILL)
    }

    @Test("Cancelar una exportación garantiza el SIGKILL y borra el parcial")
    func cancelarExportacion() async throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }

        let falso = carpeta.appendingPathComponent("ffmpeg-falso.sh")
        let guion = """
        #!/bin/sh
        trap '' TERM
        for ultimo in "$@"; do :; done
        printf 'parcial' > "$ultimo"
        # El hijo no tiene plazo propio: vive mientras viva la prueba que lo lanzó,
        # así el SIGKILL de la cancelación siempre gana a una muerte natural, y si
        # la prueba muere el hijo se retira solo (protección de huérfanos).
        padre=$PPID
        while kill -0 "$padre" 2>/dev/null; do sleep 0.1; done
        """
        try guion.write(to: falso, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: falso.path)

        let entrada = carpeta.appendingPathComponent("entrada.mp4")
        try Data([0]).write(to: entrada)
        let salida = carpeta.appendingPathComponent("salida.mp4")

        let sesion = SesionExportacionVideo(ffmpeg: falso)
        sesion.exportar(entrada: entrada, salida: salida,
                        ajustes: AjustesExportacionVideo(formato: .mp4),
                        duracionTotal: 10)

        // Barrera de arranque: el doble escribe el parcial cuando ya corre.
        _ = await esperarConPlazo(cada: .milliseconds(10)) { FileManager.default.fileExists(atPath: salida.path) }
        #expect(FileManager.default.fileExists(atPath: salida.path))

        sesion.cancelar()
        // La interfaz no espera al hijo: el parcial y el estado cambian ya.
        #expect(!FileManager.default.fileExists(atPath: salida.path),
                "el parcial se retira sin esperar al hijo")
        #expect(sesion.fase == .cancelada)

        // Barrera real: se cumple cuando el Process observó la terminación y
        // la tarea de limpieza terminó. No se mide ningún tiempo de reloj.
        await sesion.esperarCancelacion()
        #expect(sesion.cancelacionTerminada)
        #expect(sesion.cancelacionCodigo == SIGKILL,
                "el hijo ignoró SIGTERM: debe morir por SIGKILL, no por SIGTERM")
    }

    @Test("Sin generación de la Galería, la captura no escribe nada junto al vídeo")
    func capturaFueraDeGaleria() throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-captura-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let url = carpeta.appendingPathComponent("clip.mov")
        try Data([0]).write(to: url)
        let video = VideoGaleriaEditable(
            id: "externo", ruta: url, titulo: "clip", carpeta: carpeta, fecha: "")
        #expect(throws: ErrorCapturaVideo.fueraDeGaleria) {
            try ArchivosVideoGaleria.capturarFotograma(
                datos: Data([1, 2, 3]), ancho: 10, alto: 10, instante: 65, video: video)
        }
        let sobran = try FileManager.default.contentsOfDirectory(atPath: carpeta.path)
            .filter { $0 != "clip.mov" }
        #expect(sobran.isEmpty)
    }

    // MARK: - Audio ausente y errores accionables

    @Test("El audio sustituto se comprueba antes de lanzar FFmpeg")
    func audioSustitutoSeCompruebaAntes() async throws {
        let carpeta = carpetaTemporal("brida-audio-antes")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let entrada = carpeta.appendingPathComponent("clip.mp4")
        try Data([0]).write(to: entrada)
        let salida = carpeta.appendingPathComponent("salida.mp4")
        let ausente = carpeta.appendingPathComponent("no-existe.wav")

        let sesion = SesionExportacionVideo(ffmpeg: URL(fileURLWithPath: "/bin/echo"))
        sesion.exportar(entrada: entrada, salida: salida,
                        ajustes: AjustesExportacionVideo(formato: .mp4, audioSustituto: ausente),
                        duracionTotal: 1)

        #expect(sesion.fase == .fallido(VideoEdicionNucleo.audioSustitutoNoDisponible))
        #expect(sesion.mensajeFase == VideoEdicionNucleo.audioSustitutoNoDisponible)
        #expect(!FileManager.default.fileExists(atPath: salida.path),
                "no se crea ningún archivo parcial")
        #expect(VideoEdicionNucleo.audioSustitutoDisponible(nil))
        #expect(VideoEdicionNucleo.audioSustitutoDisponible(ausente) == false)
    }

    @Test("Cada fallo de FFmpeg se explica en español y sin stderr crudo")
    func fallosDeFFmpegLocalizados() {
        let casos: [(crudo: String, esperado: String)] = [
            ("[in#1 @ 0x7f8] Error opening input: No such file or directory",
             "El archivo de entrada ya no está disponible. Comprueba que el vídeo y el audio siguen en su carpeta."),
            ("av_interleaved_write_frame(): Permission denied",
             "Sin permiso para leer o escribir en esa carpeta. Elige otra carpeta de salida."),
            ("No space left on device",
             "No queda espacio en el disco para la exportación. Libera espacio y vuelve a intentarlo."),
            ("[mov,mp4] moov atom not found",
             "El vídeo no se puede leer completo: puede estar dañado o a medio copiar."),
            ("Unknown encoder 'libvpx-vp9'",
             "FFmpeg no trae el codificador de este formato. Instala una versión completa de FFmpeg."),
            ("Conversion failed!",
             "No se pudo completar la exportación. Comprueba el vídeo y el audio elegidos y vuelve a intentarlo."),
        ]
        for caso in casos {
            let mensaje = VideoEdicionNucleo.mensajeDeErrorExportacion(codigo: 254, salida: caso.crudo)
            #expect(mensaje == caso.esperado)
            #expect(!mensaje.contains("FFmpeg falló"))
            #expect(!mensaje.lowercased().contains("error opening"))
        }
    }

    @Test("El proceso real entrega el stderr crudo y la app lo traduce")
    func errorRealDeFFmpegSeTraduce() async throws {
        let carpeta = carpetaTemporal("brida-ffmpeg-error")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let falso = carpeta.appendingPathComponent("ffmpeg-falso.sh")
        let guion = """
        #!/bin/sh
        printf '%s\\n' '[in#1 @ 0x7f8] Error opening input: No such file or directory' >&2
        exit 254
        """
        try guion.write(to: falso, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: falso.path)

        let exportador = ExportadorVideoFFmpeg(
            ejecutable: falso, argumentos: [], duracionSalida: 1) { _ in }
        var crudo = ""
        do {
            try await exportador.ejecutar()
            Issue.record("el doble debe terminar con error")
        } catch ErrorExportacionVideo.salida(let codigo, let texto) {
            #expect(codigo == 254)
            crudo = texto
        }
        #expect(crudo.contains("Error opening input"))
        let mensaje = VideoEdicionNucleo.mensajeDeErrorExportacion(codigo: 254, salida: crudo)
        #expect(mensaje.hasPrefix("El archivo de entrada ya no está disponible."))
    }

    @Test("El error de audio se limpia al corregir la causa o al reintentar")
    func errorDeAudioSeLimpia() async throws {
        let carpeta = carpetaTemporal("brida-audio-limpia")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let malo = carpeta.appendingPathComponent("audio-invalido.wav")
        try Data([0, 1, 2, 3]).write(to: malo)

        let motor = MotorVideoEdicion()
        await motor.sustituirAudio(malo)
        #expect(motor.errorAudio != nil)
        motor.descartarErrorAudio()
        #expect(motor.errorAudio == nil,
                "la línea de mensaje lo consume una vez y no tapa el siguiente")

        // Reintentar con la misma causa vuelve a avisar…
        await motor.sustituirAudio(malo)
        #expect(motor.errorAudio != nil)

        // …y corregirla lo retira sin dejar rastro.
        let bueno = try escribirWAVValido(en: carpeta)
        await motor.sustituirAudio(bueno)
        #expect(motor.errorAudio == nil)
        #expect(motor.urlAudio == bueno)
        motor.soltar()
    }

    // MARK: - Visible a 1100×800 y preset marcado

    @MainActor
    @Test("A 1100×800 el pie con progreso, Cancelar y mensaje queda dentro de la ventana")
    func pieFijoDentroDeLaVentana() async throws {
        TemaActivo.compartido.tema = .brida
        let carpeta = carpetaTemporal("brida-pie-fijo")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let lento = carpeta.appendingPathComponent("ffmpeg-lento.sh")
        try "#!/bin/sh\nsleep 30\n".write(to: lento, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lento.path)
        let entrada = carpeta.appendingPathComponent("clip.mp4")
        try Data([0]).write(to: entrada)
        let salida = carpeta.appendingPathComponent("salida.mp4")

        let sesion = SesionExportacionVideo(ffmpeg: lento)
        sesion.exportar(entrada: entrada, salida: salida,
                        ajustes: AjustesExportacionVideo(formato: .mp4), duracionTotal: 1)
        defer { sesion.cancelar() }
        #expect(sesion.ocupada, "el FFmpeg de prueba sigue trabajando")

        let cajaPie = CajaMarco()
        let cajaCuerpo = CajaMarco()
        let vista = MarcoEditorVideo {
            Color.clear
                .frame(height: 2000)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("ventana"))
                } action: { cajaCuerpo.rect = $0 }
        } pie: {
            PieEstadoEditor(sesion: sesion,
                            errorAudio: "No se pudo cargar el audio de sustitución. Comprueba el archivo y vuelve a elegirlo.",
                            mensaje: "Subtítulos cargados · 3",
                            captura: nil)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("ventana"))
                } action: { cajaPie.rect = $0 }
        }
        .padding(.top, Estilo.espacioGrupo)
        .padding(.bottom, Estilo.espacioMargen)
        .frame(width: 1100, height: 800, alignment: .topLeading)
        .coordinateSpace(name: "ventana")
        .background(Estilo.fondo)
        .environment(\.colorScheme, .light)

        try hospedar(vista, ancho: 1100, alto: 800, medidas: [cajaCuerpo, cajaPie])

        let pie = cajaPie.rect
        #expect(pie.height > 0, "el pie se dibuja")
        #expect(pie.minY >= 0 && pie.maxY <= 800, "el pie entero cae dentro de la ventana: \(pie)")
        #expect(pie.minY > 600, "el pie está abajo, no empujado fuera del marco: \(pie)")
        #expect(cajaCuerpo.rect.height > 800, "el cuerpo desborda la ventana y se desplaza")
        #expect(sesion.ocupada, "el pie dibujado es el de una exportación en curso")

        sesion.cancelar()
        await sesion.esperarCancelacion()
        #expect(!FileManager.default.fileExists(atPath: salida.path),
                "cancelar no deja un archivo parcial")
    }

    @MainActor
    @Test("El preset de calidad activo se ve marcado, uno solo, en claro y en oscuro")
    func presetActivoSeMarca() throws {
        TemaActivo.compartido.tema = .brida
        for esquema in [ColorScheme.light, .dark] {
            var centros: [CGFloat] = []
            for preset in PresetExportacionVideo.allCases {
                let mapa = try renderizarFila(preset: preset, formato: .mp4, esquema: esquema)
                let bloques = bloquesRellenos(mapa)
                #expect(bloques.count == 1,
                        "\(preset.titulo) · \(esquema): un solo preset marcado, no \(bloques.count)")
                if let bloque = bloques.first {
                    #expect(bloque.ancho >= 20, "el bloque es el fondo del botón, no una letra")
                    centros.append(CGFloat(bloque.inicio) + CGFloat(bloque.ancho) / 2)
                }
            }
            #expect(centros.count == 3)
            if centros.count == 3 {
                #expect(centros[0] < centros[1] && centros[1] < centros[2],
                        "Web, X y Máxima se marcan cada uno en su botón, en orden")
            }
            let gif = try renderizarFila(preset: .maxima, formato: .gif, esquema: esquema)
            #expect(bloquesRellenos(gif).isEmpty,
                    "en GIF ningún preset se marca: \(esquema)")
        }
    }

    @MainActor
    @Test("La sesión real muestra el fallo de FFmpeg en español y no el stderr crudo")
    func sesionTraduceFalloDeFFmpeg() async throws {
        let carpeta = carpetaTemporal("brida-sesion-error")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let falso = carpeta.appendingPathComponent("ffmpeg-falso.sh")
        let guion = """
        #!/bin/sh
        printf '%s\\n' '[in#1 @ 0x7f8] Error opening input: No such file or directory' >&2
        exit 254
        """
        try guion.write(to: falso, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: falso.path)
        let entrada = carpeta.appendingPathComponent("clip.mp4")
        try Data([0]).write(to: entrada)
        let salida = carpeta.appendingPathComponent("salida.mp4")

        let sesion = SesionExportacionVideo(ffmpeg: falso)
        sesion.exportar(entrada: entrada, salida: salida,
                        ajustes: AjustesExportacionVideo(formato: .mp4), duracionTotal: 1)
        // Barrera de la propia sesión: se cumple cuando la tarea terminó y su
        // fase final está publicada. Sin sondear ni plazos de reloj.
        await sesion.esperarOperacion()

        let texto = try #require(sesion.mensajeFase)
        #expect(texto == "El archivo de entrada ya no está disponible. Comprueba que el vídeo y el audio siguen en su carpeta.")
        #expect(!texto.contains("FFmpeg falló"))
        #expect(!texto.contains("Error opening"))
        #expect(!FileManager.default.fileExists(atPath: salida.path))
    }

    // MARK: - Ayudantes

    private func carpetaTemporal(_ prefijo: String) -> URL {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        return carpeta
    }

    /// Caja compartida con `onGeometryChange`: guarda el marco ya resuelto.
    @MainActor
    final class CajaMarco {
        var rect: CGRect = .null
    }

    /// Monta la vista en una ventana de 1100×800 y espera a que las dos cajas
    /// tengan marco estable. La ventana no se activa.
    @MainActor
    private func hospedar<V: View>(_ vista: V, ancho: CGFloat, alto: CGFloat,
                                   medidas: [CajaMarco]) throws {
        let host = NSHostingView(rootView: vista)
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: alto)
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: ancho, height: alto),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = host
        ventana.orderFrontRegardless()
        defer {
            ventana.contentView = nil
            ventana.close()
        }
        let limite = ContinuousClock.now + .seconds(5)
        var estables = 0
        var anterior: [CGRect] = []
        while ContinuousClock.now < limite {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            host.layoutSubtreeIfNeeded()
            let actual = medidas.map(\.rect)
            if actual.allSatisfy({ $0 != .null }), actual == anterior {
                estables += 1
                if estables >= 3 { return }
            } else {
                estables = 0
            }
            anterior = actual
        }
        throw NSError(domain: "video", code: 2,
                      userInfo: [NSLocalizedDescriptionKey:
                        "la geometría del editor no se estabilizó: \(medidas.map(\.rect))"])
    }

    /// Renderiza la fila de calidad real a píxeles, sin ventana.
    @MainActor
    private func renderizarFila(preset: PresetExportacionVideo,
                                formato: VideoFormatoExportacion,
                                esquema: ColorScheme) throws -> NSBitmapImageRep {
        let vista = FilaCalidadExportacion(preset: .constant(preset), formato: formato)
            .padding(.horizontal, 12)
            .frame(width: 600, height: 40, alignment: .leading)
            .background(Estilo.fondo)
            .environment(\.colorScheme, esquema)
        let renderer = ImageRenderer(content: vista)
        renderer.scale = 1
        guard let cgImage = renderer.cgImage else {
            throw NSError(domain: "video", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "ImageRenderer no produjo píxeles"])
        }
        return NSBitmapImageRep(cgImage: cgImage)
    }

    /// Bloques horizontales rellenos: se lee una franja por encima del texto,
    /// donde un botón activo es fondo macizo y uno inactivo solo tiene su
    /// borde de 1 px. Devuelve (inicio, ancho) de cada bloque ancho.
    private func bloquesRellenos(_ mapa: NSBitmapImageRep, anchoMinimo: Int = 20) -> [(inicio: Int, ancho: Int)] {
        guard let fondo = mapa.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB) else { return [] }
        let filas = [mapa.pixelsHigh / 2 + 7, mapa.pixelsHigh / 2 + 8, mapa.pixelsHigh / 2 + 9]
        var columnas = [Bool](repeating: false, count: mapa.pixelsWide)
        for x in 0..<mapa.pixelsWide {
            var marcadas = 0
            for y in filas {
                guard let color = mapa.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let distancia = max(abs(color.redComponent - fondo.redComponent),
                                    abs(color.greenComponent - fondo.greenComponent),
                                    abs(color.blueComponent - fondo.blueComponent))
                if distancia > 0.18 { marcadas += 1 }
            }
            columnas[x] = marcadas == filas.count
        }
        var bloques: [(Int, Int)] = []
        var inicio: Int?
        for x in 0...mapa.pixelsWide {
            let marcada = x < mapa.pixelsWide && columnas[x]
            if marcada, inicio == nil { inicio = x }
            if !marcada, let desde = inicio {
                if x - desde >= anchoMinimo { bloques.append((desde, x - desde)) }
                inicio = nil
            }
        }
        return bloques
    }

    /// WAV PCM 16 bits mono a 16 kHz, medio segundo de silencio. AVFoundation
    /// lo abre como una pista de audio real.
    private func escribirWAVValido(en carpeta: URL) throws -> URL {
        let url = carpeta.appendingPathComponent("audio-valido-\(UUID().uuidString).wav")
        let bytesDatos = 16_000
        var datos = Data()
        func u32(_ valor: UInt32) {
            withUnsafeBytes(of: valor.littleEndian) { datos.append(contentsOf: $0) }
        }
        func u16(_ valor: UInt16) {
            withUnsafeBytes(of: valor.littleEndian) { datos.append(contentsOf: $0) }
        }
        datos.append(contentsOf: Array("RIFF".utf8))
        u32(UInt32(36 + bytesDatos))
        datos.append(contentsOf: Array("WAVE".utf8))
        datos.append(contentsOf: Array("fmt ".utf8))
        u32(16); u16(1); u16(1)
        u32(16_000); u32(32_000); u16(2); u16(16)
        datos.append(contentsOf: Array("data".utf8))
        u32(UInt32(bytesDatos))
        datos.append(Data(count: bytesDatos))
        try datos.write(to: url)
        return url
    }
}
