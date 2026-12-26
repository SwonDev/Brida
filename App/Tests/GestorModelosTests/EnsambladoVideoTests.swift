//
//  EnsambladoVideoTests.swift — de 2 a N clips a MP4 o MOV
//
//  Clips sintéticos reales generados con el FFmpeg local. Se comprueba la
//  duración, el orden, el audio normalizado, la receta con procedencia y que
//  los originales no cambian. Los casos negativos no dejan parciales.
//

import CryptoKit
import Foundation
import GestorModelosCore
import Testing

@Suite("Ensamblado de clips", .serialized, .fueraDelGrupoCooperativo, .estadoDePruebaPropio)
nonisolated struct EnsambladoVideoTests {
    @Test("Dos clips se ensamblan en MP4 con duración, orden, audio y originales intactos")
    func dosClipsMP4() async throws {
        let entorno = try prepararEntorno()
        defer { try? FileManager.default.removeItem(at: entorno.base) }
        let primero = try crearClip(entorno, jobId: "a1b2c3d401", tono: 440, duracion: 1.0,
                                    fps: 24, ancho: 160, alto: 120, conAudio: true)
        let segundo = try crearClip(entorno, jobId: "a1b2c3d402", tono: 880, duracion: 1.2,
                                    fps: 30, ancho: 128, alto: 96, conAudio: true)
        let hashes = try [primero, segundo].map { try sha256($0.ruta) }

        let resultado = try await EnsambladorVideoFFmpeg(ejecutable: entorno.ffmpeg,
                                                         ffprobe: entorno.ffprobe)
            .ensamblar(clips: [primero, segundo], formato: .mp4, raizGeneraciones: entorno.raiz)

        #expect(resultado.jobId.count == 16)
        #expect(FileManager.default.fileExists(atPath: resultado.salida.path))
        #expect(resultado.salida.path.contains("/video/"))
        let duracion = try duracionDe(entorno.ffprobe, resultado.salida)
        #expect(abs(duracion - 2.2) < 0.4, "duración \(duracion)")
        let pista = try pistaDeVideo(entorno.ffprobe, resultado.salida)
        #expect(pista.ancho == 160 && pista.alto == 120, "normaliza a la resolución del primero")
        #expect(abs(pista.fps - 24) < 0.6, "fps \(pista.fps)")
        #expect(try tieneAudio(entorno.ffprobe, resultado.salida))
        #expect(try frecuenciaDominante(entorno.ffmpeg, resultado.salida, inicio: 0.45) == 440)
        #expect(try frecuenciaDominante(entorno.ffmpeg, resultado.salida, inicio: 1.55) == 880)
        #expect(try [primero, segundo].map { try sha256($0.ruta) } == hashes,
                "los originales no cambian")

        let receta = try recetaDe(resultado.carpeta)
        #expect(receta["tipo"] as? String == "video")
        #expect(receta["modo"] as? String == "ensamblado")
        #expect((receta["entradas"] as? [[String: Any]])?.count == 2)
        let ensamblado = try #require(receta["ensamblado"] as? [String: Any])
        #expect(ensamblado["orden"] as? [String] == [primero.id, segundo.id])
        #expect(ensamblado["una_pasada"] as? Bool == true)
        let salida = try #require((receta["salidas"] as? [[String: Any]])?.first)
        #expect(salida["ruta"] as? String == resultado.salida.path)
        #expect(salida["mime"] as? String == "video/mp4")
        #expect(try comentarioDelContenedor(entorno.ffprobe, resultado.salida)
            .contains(primero.id) == true)
    }

    @Test("Tres clips, uno sin audio y fps distintos: se normaliza y el silencio se conserva")
    func tresClipsUnoSinAudio() async throws {
        let entorno = try prepararEntorno()
        defer { try? FileManager.default.removeItem(at: entorno.base) }
        let primero = try crearClip(entorno, jobId: "b1b2c3d401", tono: 440, duracion: 1.0,
                                    fps: 24, ancho: 160, alto: 120, conAudio: true)
        let mudo = try crearClip(entorno, jobId: "b1b2c3d402", tono: nil, duracion: 1.0,
                                 fps: 30, ancho: 128, alto: 96, conAudio: false)
        let tercero = try crearClip(entorno, jobId: "b1b2c3d403", tono: 660, duracion: 1.0,
                                    fps: 20, ancho: 192, alto: 108, conAudio: true)

        let resultado = try await EnsambladorVideoFFmpeg(ejecutable: entorno.ffmpeg,
                                                         ffprobe: entorno.ffprobe)
            .ensamblar(clips: [primero, mudo, tercero], formato: .mp4, raizGeneraciones: entorno.raiz)
        let duracion = try duracionDe(entorno.ffprobe, resultado.salida)
        #expect(abs(duracion - 3.0) < 0.5, "duración \(duracion)")
        #expect(try tieneAudio(entorno.ffprobe, resultado.salida), "hay audio de los otros clips")
        #expect(try frecuenciaDominante(entorno.ffmpeg, resultado.salida, inicio: 0.45) == 440)
        #expect(try rms(entorno.ffmpeg, resultado.salida, inicio: 1.45) < 0.02,
                "el clip sin audio se rellena con silencio")
        #expect(try frecuenciaDominante(entorno.ffmpeg, resultado.salida, inicio: 2.45) == 660)
        let receta = try recetaDe(resultado.carpeta)
        let fichas = try #require((receta["ensamblado"] as? [String: Any])?["clips"] as? [[String: Any]])
        #expect(fichas.map { $0["job_id"] as? String } == [primero.id, mudo.id, tercero.id])
        #expect(fichas[1]["tiene_audio"] as? Bool == false)
    }

    @Test("El formato MOV deja un QuickTime con la misma receta")
    func movConMimeQuickTime() async throws {
        let entorno = try prepararEntorno()
        defer { try? FileManager.default.removeItem(at: entorno.base) }
        let a = try crearClip(entorno, jobId: "c1b2c3d401", tono: 440, duracion: 0.6,
                              fps: 24, ancho: 160, alto: 120, conAudio: true)
        let b = try crearClip(entorno, jobId: "c1b2c3d402", tono: 660, duracion: 0.6,
                              fps: 24, ancho: 160, alto: 120, conAudio: true)
        let resultado = try await EnsambladorVideoFFmpeg(ejecutable: entorno.ffmpeg,
                                                         ffprobe: entorno.ffprobe)
            .ensamblar(clips: [a, b], formato: .mov, raizGeneraciones: entorno.raiz)
        #expect(resultado.salida.pathExtension == "mov")
        let receta = try recetaDe(resultado.carpeta)
        let salida = try #require((receta["salidas"] as? [[String: Any]])?.first)
        #expect(salida["mime"] as? String == "video/quicktime")
        #expect(abs(try duracionDe(entorno.ffprobe, resultado.salida) - 1.2) < 0.3)
    }

    @Test("Un solo clip se rechaza antes de tocar FFmpeg")
    func unSoloClip() async throws {
        let entorno = try prepararEntorno()
        defer { try? FileManager.default.removeItem(at: entorno.base) }
        let unico = try crearClip(entorno, jobId: "d1b2c3d401", tono: 440, duracion: 0.6,
                                  fps: 24, ancho: 160, alto: 120, conAudio: true)
        await #expect(throws: ErrorEnsambladoVideo.menosDeDosClips) {
            _ = try await EnsambladorVideoFFmpeg(ejecutable: entorno.ffmpeg,
                                                 ffprobe: entorno.ffprobe)
                .ensamblar(clips: [unico], formato: .mp4, raizGeneraciones: entorno.raiz)
        }
        #expect(try carpetasDeEnsamblado(entorno).isEmpty)
    }

    @Test("Un archivo corrupto se rechaza sin dejar parciales")
    func archivoCorrupto() async throws {
        let entorno = try prepararEntorno()
        defer { try? FileManager.default.removeItem(at: entorno.base) }
        let bueno = try crearClip(entorno, jobId: "e1b2c3d401", tono: 440, duracion: 0.6,
                                  fps: 24, ancho: 160, alto: 120, conAudio: true)
        let carpeta = entorno.raiz.appendingPathComponent("video/2026-12-08/e1b2c3d402", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let corrupto = carpeta.appendingPathComponent("roto.mp4")
        try Data((0..<2048).map { UInt8($0 % 251) }).write(to: corrupto)
        let malo = ClipEnsamblado(id: "e1b2c3d402", ruta: corrupto, titulo: "roto.mp4")
        do {
            _ = try await EnsambladorVideoFFmpeg(ejecutable: entorno.ffmpeg, ffprobe: entorno.ffprobe)
                .ensamblar(clips: [bueno, malo], formato: .mp4, raizGeneraciones: entorno.raiz)
            Issue.record("el archivo corrupto debía rechazarse")
        } catch let error as ErrorEnsambladoVideo {
            if case .archivoIlegible(let nombre) = error {
                #expect(nombre == "roto.mp4")
            } else {
                Issue.record("error inesperado: \(error)")
            }
        }
        #expect(try carpetasDeEnsamblado(entorno).isEmpty)
    }

    @Test("Cancelar a mitad no deja archivos parciales ni generación")
    func cancelacion() async throws {
        let entorno = try prepararEntorno()
        defer { try? FileManager.default.removeItem(at: entorno.base) }
        let a = try crearClip(entorno, jobId: "f1b2c3d401", tono: 440, duracion: 0.6,
                              fps: 24, ancho: 160, alto: 120, conAudio: true)
        let b = try crearClip(entorno, jobId: "f1b2c3d402", tono: 660, duracion: 0.6,
                              fps: 24, ancho: 160, alto: 120, conAudio: true)
        let falso = entorno.base.appendingPathComponent("ffmpeg-lento.sh")
        let marca = entorno.base.appendingPathComponent("ffmpeg-lanzado")
        let guion = """
        #!/bin/sh
        for ultimo in "$@"; do :; done
        printf 'parcial' > "$ultimo"
        printf 'listo' > "\(marca.path)"
        n=0; while [ $n -lt 300 ]; do sleep 0.1; n=$((n+1)); done
        """
        try Data(guion.utf8).write(to: falso)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: falso.path)
        let ensamblador = EnsambladorVideoFFmpeg(ejecutable: falso, ffprobe: entorno.ffprobe)
        let tarea = Task {
            try await ensamblador.ensamblar(clips: [a, b], formato: .mp4, raizGeneraciones: entorno.raiz)
        }
        let lanzado = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(10)) {
            FileManager.default.fileExists(atPath: marca.path)
        }
        #expect(lanzado, "el FFmpeg falso debe haber empezado antes de cancelar")
        ensamblador.cancelar()
        do {
            _ = try await tarea.value
            Issue.record("la cancelación debía lanzar")
        } catch let error as ErrorEnsambladoVideo {
            #expect(error == .cancelado)
        }
        #expect(try carpetasDeEnsamblado(entorno).isEmpty)
        let salidas = try FileManager.default.contentsOfDirectory(atPath: entorno.raiz.path)
            .filter { $0.hasSuffix(".mp4") || $0.hasSuffix(".mov") || $0.hasPrefix(".ensamblado") }
        #expect(salidas.isEmpty)
    }

    @Test("Sin espacio se rechaza antes de lanzar FFmpeg")
    func sinEspacio() async throws {
        let entorno = try prepararEntorno()
        defer { try? FileManager.default.removeItem(at: entorno.base) }
        let a = try crearClip(entorno, jobId: "a2b2c3d401", tono: 440, duracion: 0.6,
                              fps: 24, ancho: 160, alto: 120, conAudio: true)
        let b = try crearClip(entorno, jobId: "a2b2c3d402", tono: 660, duracion: 0.6,
                              fps: 24, ancho: 160, alto: 120, conAudio: true)
        do {
            _ = try await EnsambladorVideoFFmpeg(ejecutable: entorno.ffmpeg, ffprobe: entorno.ffprobe)
                .ensamblar(clips: [a, b], formato: .mp4, raizGeneraciones: entorno.raiz,
                           espacioLibre: { 0 })
            Issue.record("sin espacio debía rechazarse")
        } catch let error as ErrorEnsambladoVideo {
            if case .sinEspacio = error { } else { Issue.record("error inesperado: \(error)") }
        }
        #expect(try carpetasDeEnsamblado(entorno).isEmpty)
    }

    @Test("La normalización usa la resolución y fps del primer clip")
    func objetivoDelPrimero() {
        let primero = InfoClipEnsamblado(duracion: 1, ancho: 161, alto: 91, fps: 29.97,
                                         tieneAudio: true, codecVideo: "h264", codecAudio: "aac")
        let segundo = InfoClipEnsamblado(duracion: 1, ancho: 1920, alto: 1080, fps: 60,
                                         tieneAudio: false, codecVideo: "hevc", codecAudio: nil)
        let objetivo = EnsambladoVideoNucleo.objetivo([primero, segundo])
        #expect(objetivo.ancho == 160 && objetivo.alto == 90)
        #expect(abs(objetivo.fps - 29.97) < 0.01)
        #expect(EnsambladoVideoNucleo.duracionTotal([primero, segundo]) == 2)
        #expect(EnsambladoVideoNucleo.hayAudio([primero, segundo]))
    }

    // MARK: - Entorno y clips

    private struct Entorno {
        let base: URL
        let raiz: URL
        let ffmpeg: URL
        let ffprobe: URL
    }

    private func prepararEntorno() throws -> Entorno {
        var entornoHerramientas = ProcessInfo.processInfo.environment
        let raizApp = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let control = raizApp.appendingPathComponent("backend/bin/modelos-control")
        guard FileManager.default.isExecutableFile(atPath: control.path) else {
            throw NSError(domain: "EnsambladoVideoTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "No se encuentra el modelos-control del árbol de prueba."])
        }
        entornoHerramientas["BRIDA_MODELOS_CONTROL"] = control.path
        entornoHerramientas["GESTOR_LIB"] = raizApp.appendingPathComponent("backend", isDirectory: true).path
        let ffmpeg = try #require(VideoEdicionNucleo.detectarFFmpeg(entorno: entornoHerramientas),
                                  "FFmpeg local necesario para generar los clips")
        let ffprobe = try #require(EnsambladoVideoNucleo.detectarFFprobe(entorno: entornoHerramientas),
                                   "ffprobe local necesario para las comprobaciones")
        let raizTemporal = ProcessInfo.processInfo.environment["BRIDA_TMP"]
            .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? FileManager.default.temporaryDirectory
        let base = raizTemporal.appendingPathComponent("pruebas-gestor/ensamblado-\(UUID().uuidString)",
                                                       isDirectory: true)
        let raiz = base.appendingPathComponent("generaciones", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        return Entorno(base: base, raiz: raiz, ffmpeg: ffmpeg, ffprobe: ffprobe)
    }

    private func crearClip(_ entorno: Entorno, jobId: String, tono: Int?, duracion: Double,
                           fps: Int, ancho: Int, alto: Int, conAudio: Bool) throws -> ClipEnsamblado {
        let carpeta = entorno.raiz.appendingPathComponent("video/2026-12-08/\(jobId)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let ruta = carpeta.appendingPathComponent("clip.mp4")
        var argumentos = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                          "-f", "lavfi", "-i", "color=c=black:s=\(ancho)x\(alto):r=\(fps):d=\(duracion)"]
        if conAudio, let tono {
            argumentos += ["-f", "lavfi", "-i", "sine=frequency=\(tono):sample_rate=48000:duration=\(duracion)"]
            argumentos += ["-c:a", "aac", "-b:a", "128k"]
        } else {
            argumentos += ["-an"]
        }
        argumentos += ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
                       "-t", String(duracion), ruta.path]
        try ejecutar(entorno.ffmpeg.path, argumentos)
        return ClipEnsamblado(id: jobId, ruta: ruta, titulo: "clip-\(jobId).mp4")
    }

    private func carpetasDeEnsamblado(_ entorno: Entorno) throws -> [String] {
        let video = entorno.raiz.appendingPathComponent("video")
        guard let dias = try? FileManager.default.contentsOfDirectory(atPath: video.path) else { return [] }
        var salida: [String] = []
        for dia in dias {
            let carpeta = video.appendingPathComponent(dia)
            for nombre in (try? FileManager.default.contentsOfDirectory(atPath: carpeta.path)) ?? []
            where nombre.hasPrefix(".ensamblado") {
                salida.append(nombre)
            }
        }
        return salida
    }

    private func recetaDe(_ carpeta: URL) throws -> [String: Any] {
        let datos = try Data(contentsOf: carpeta.appendingPathComponent("receta.json"))
        return try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    private func duracionDe(_ ffprobe: URL, _ archivo: URL) throws -> Double {
        let datos = try ejecutar(ffprobe.path, ["-v", "error", "-show_entries", "format=duration",
                                                "-of", "default=noprint_wrappers=1:nokey=1", archivo.path])
        return try #require(Double(String(decoding: datos, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private func pistaDeVideo(_ ffprobe: URL, _ archivo: URL) throws -> (ancho: Int, alto: Int, fps: Double) {
        let datos = try ejecutar(ffprobe.path, ["-v", "error", "-select_streams", "v:0",
                                                "-show_entries", "stream=width,height,avg_frame_rate",
                                                "-of", "json", archivo.path])
        let raiz = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        let flujo = try #require((raiz["streams"] as? [[String: Any]])?.first)
        let ancho = try #require(flujo["width"] as? Int)
        let alto = try #require(flujo["height"] as? Int)
        let texto = (flujo["avg_frame_rate"] as? String) ?? "0/1"
        let partes = texto.split(separator: "/")
        let fps: Double
        if partes.count == 2, let n = Double(partes[0]), let d = Double(partes[1]), d > 0 {
            fps = n / d
        } else {
            fps = 0
        }
        return (ancho, alto, fps)
    }

    private func tieneAudio(_ ffprobe: URL, _ archivo: URL) throws -> Bool {
        let datos = try ejecutar(ffprobe.path, ["-v", "error", "-select_streams", "a",
                                                "-show_entries", "stream=codec_type", "-of", "csv=p=0", archivo.path])
        return !String(decoding: datos, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func comentarioDelContenedor(_ ffprobe: URL, _ archivo: URL) throws -> String {
        let datos = try ejecutar(ffprobe.path, ["-v", "error", "-show_entries", "format_tags=comment",
                                                "-of", "default=noprint_wrappers=1:nokey=1", archivo.path])
        return String(decoding: datos, as: UTF8.self)
    }

    private func sha256(_ url: URL) throws -> String {
        let datos = try Data(contentsOf: url)
        return SHA256.hash(data: datos).map { String(format: "%02x", $0) }.joined()
    }

    private func frecuenciaDominante(_ ffmpeg: URL, _ archivo: URL, inicio: Double) throws -> Int {
        let muestras = try muestrasDe(ffmpeg, archivo, inicio: inicio)
        let tonos = [440, 660, 880].map { ($0, magnitudGoertzel(muestras, frecuencia: Double($0))) }
        return tonos.max { $0.1 < $1.1 }?.0 ?? 0
    }

    private func rms(_ ffmpeg: URL, _ archivo: URL, inicio: Double) throws -> Double {
        let muestras = try muestrasDe(ffmpeg, archivo, inicio: inicio)
        guard !muestras.isEmpty else { return .infinity }
        return sqrt(muestras.reduce(0.0) { $0 + Double($1 * $1) } / Double(muestras.count))
    }

    private func muestrasDe(_ ffmpeg: URL, _ archivo: URL, inicio: Double) throws -> [Float] {
        let datos = try ejecutar(ffmpeg.path, ["-v", "error", "-ss", String(format: "%.3f", inicio),
                                               "-t", "0.2", "-i", archivo.path, "-vn", "-ac", "1",
                                               "-ar", "48000", "-f", "f32le", "pipe:1"])
        return datos.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    private func ejecutar(_ ruta: String, _ argumentos: [String]) throws -> Data {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: ruta)
        proceso.arguments = argumentos
        let salida = Pipe()
        let errores = Pipe()
        proceso.standardOutput = salida
        proceso.standardError = errores
        try proceso.run()
        let datos = salida.fileHandleForReading.readDataToEndOfFile()
        proceso.waitUntilExit()
        guard proceso.terminationStatus == 0 else {
            let detalle = String(decoding: errores.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw NSError(domain: "ensamblado", code: Int(proceso.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: detalle])
        }
        return datos
    }

    private func magnitudGoertzel(_ muestras: [Float], frecuencia: Double) -> Double {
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
}
