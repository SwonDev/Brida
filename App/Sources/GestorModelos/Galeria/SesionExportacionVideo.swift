//
//  SesionExportacionVideo.swift — exportar, recortar y cancelar
//
//  Dos caminos, cada uno para lo que sabe hacer bien:
//  · AVFoundation recorta sin recodificar cuando el contenedor lo permite y
//    comprueba la duración real; si el corte no cae donde debe, recodifica.
//  · FFmpeg exporta MP4, GIF o WebM con progreso real y cancelación.
//  Nada toca el vídeo original: todo sale en un archivo nuevo.
//

import AVFoundation
import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class SesionExportacionVideo {
    enum Fase: Equatable {
        case inactiva
        case preparando
        case exportando
        case recortando
        case completado(String)
        case cancelada
        case fallido(String)
    }

    private(set) var fase: Fase = .inactiva
    private(set) var fraccion: Double = 0
    private(set) var salida: URL?
    /// «Sin recodificar» o «Recodificado», para que la ficha lo diga sin adornos.
    private(set) var modo: String?
    private(set) var ffmpeg: URL?
    private(set) var avisoSeguridadFFmpeg: String?
    private(set) var estadoFFmpeg: String?
    private(set) var estadoVersionFFmpeg: String?
    private(set) var decisionFFmpeg: String?
    private(set) var falloConsultaFFmpeg = false
    private(set) var comprobandoFFmpeg: Bool

    private var consultaFFmpegIniciada = false

    private var trabajo: ExportadorVideoFFmpeg?
    private var sesionAV: AVAssetExportSession?
    /// Archivo que la operación en curso está escribiendo: cancelar lo retira
    /// sin esperar a que la tarea termine.
    private var salidaEnCurso: URL?
    private var cancelado = false
    /// Identidad de la operación en curso: una tarea antigua no pisa el estado
    /// de la nueva sesión que ya empezó.
    private var generacion = 0
    /// Barrera de la cancelación: se cumple cuando el hijo terminó y la tarea
    /// de limpieza acabó. La interfaz no la espera; la prueba sí.
    private(set) var cancelacionTerminada = false
    private(set) var cancelacionCodigo: Int32?
    private var esperaCancelacion: CheckedContinuation<Void, Never>?
    /// Barrera de la operación en curso: se cumple cuando su tarea terminó y la
    /// fase final ya quedó publicada. La interfaz no la espera; la prueba y el
    /// diagnóstico sí, sin sondear el estado.
    private(set) var operacionTerminada = false
    private var esperaOperacion: CheckedContinuation<Void, Never>?

    init(ffmpeg: URL? = nil, avisoSeguridadFFmpeg: String? = nil,
         estadoFFmpeg: String? = nil, estadoVersionFFmpeg: String? = nil,
         decisionFFmpeg: String? = nil) {
        self.ffmpeg = ffmpeg
        self.avisoSeguridadFFmpeg = ffmpeg == nil ? nil : avisoSeguridadFFmpeg
        self.estadoFFmpeg = estadoFFmpeg
        self.estadoVersionFFmpeg = estadoVersionFFmpeg
        self.decisionFFmpeg = decisionFFmpeg
        comprobandoFFmpeg = ffmpeg == nil && avisoSeguridadFFmpeg == nil && estadoVersionFFmpeg == nil
    }

    /// La consulta puede tardar varios segundos si la comprobación de versiones
    /// usa la red; se ejecuta en segundo plano para no detener el editor.
    func resolverFFmpeg(
        con resolver: @escaping @Sendable () -> ResultadoResolucionFFmpeg? = {
            VideoEdicionNucleo.resolucionFFmpeg()
        }
    ) async {
        guard !consultaFFmpegIniciada else { return }
        consultaFFmpegIniciada = true
        defer { consultaFFmpegIniciada = ffmpeg != nil }
        comprobandoFFmpeg = true
        let resultado = await Task.detached(priority: .utility) { resolver() }.value
        ffmpeg = resultado?.ruta
        estadoFFmpeg = resultado?.estado
        estadoVersionFFmpeg = resultado?.estadoVersion
        decisionFFmpeg = resultado?.decision
        avisoSeguridadFFmpeg = resultado?.aviso
        falloConsultaFFmpeg = resultado == nil
        comprobandoFFmpeg = false
    }

    /// Brida puede instalar una copia comprobada: no hay ninguna que se pueda usar y la suya no tiene avisos.
    var puedeInstalarFFmpeg: Bool {
        !comprobandoFFmpeg && ffmpeg == nil && decisionFFmpeg == "instalar_propia"
    }

    var mensajeNoDisponibleFFmpeg: String? {
        guard !comprobandoFFmpeg, ffmpeg == nil else { return nil }
        if falloConsultaFFmpeg {
            return TextosZona02e.t("core.video.ffmpeg.consulta-seguridad-fallida")
        }
        if estadoVersionFFmpeg == "vulnerable" {
            return avisoSeguridadFFmpeg ?? TextosZona02e.t("core.video.ffmpeg.aviso-seguridad-ausente")
        }
        if estadoVersionFFmpeg == "versión sin comprobar" {
            return TextosZona02e.t("core.video.ffmpeg.version-sin-comprobar")
        }
        if puedeInstalarFFmpeg { return TextosZona02d.t("piezas.ffmpeg") }
        if decisionFFmpeg == "resolver_dependencia" {
            return TextosZona02e.t("core.video.ffmpeg.dependencia-no-resuelta")
        }
        return TextosZona02e.t("core.video.error.ffmpeg-no-disponible")
    }

    var ocupada: Bool {
        switch fase {
        case .preparando, .exportando, .recortando: return true
        case .inactiva, .completado, .cancelada, .fallido: return false
        }
    }

    var mensajeFase: String? {
        switch fase {
        case .inactiva: return nil
        case .preparando: return TextosZona02b.texto("zona02b.galeriasesionexportacionvideoswi.001")
        case .exportando: return TextosZona02b.texto("zona02b.galeriasesionexportacionvideoswi.002")
        case .recortando: return TextosZona02b.texto("zona02b.galeriasesionexportacionvideoswi.003")
        case .completado(let texto): return texto
        case .cancelada: return TextosZona02b.texto("zona02b.galeriasesionexportacionvideoswi.004")
        case .fallido(let texto): return texto
        }
    }

    // MARK: - FFmpeg

    func exportar(entrada: URL, salida: URL, ajustes: AjustesExportacionVideo,
                  duracionTotal: Double) {
        marcarNuevaOperacion()
        guard let ffmpeg else {
            asignarMensajeErrorVideo(ErrorVideoUI.ffmpegNoDisponible, en: .exportacion) {
                fase = .fallido($0)
            }
            marcarOperacionTerminada()
            return
        }
        cancelar()
        cancelado = false
        cancelacionTerminada = false
        cancelacionCodigo = nil
        generacion += 1
        let miGeneracion = generacion
        fraccion = 0
        modo = nil
        self.salida = nil
        // El sustituto se validó al elegirlo, pero puede haberse borrado o
        // desmontado el volumen: comprobarlo aquí evita un fallo opaco.
        guard VideoEdicionNucleo.audioSustitutoDisponible(ajustes.audioSustituto) else {
            asignarMensajeErrorVideo(ErrorVideoUI.audioSustitutoNoDisponible, en: .exportacion) {
                fase = .fallido($0)
            }
            marcarOperacionTerminada()
            return
        }
        fase = .exportando

        let argumentos = VideoEdicionNucleo.argumentosFFmpeg(
            entrada: entrada, salida: salida, ajustes: ajustes)
        let duracion = ajustes.rango?.duracion ?? duracionTotal
        let trabajo = ExportadorVideoFFmpeg(
            ejecutable: ffmpeg, argumentos: argumentos, duracionSalida: duracion
        ) { [weak self] nueva in
            Task { @MainActor in
                guard let self, self.generacion == miGeneracion else { return }
                self.fraccion = nueva
            }
        }
        self.trabajo = trabajo
        salidaEnCurso = salida
        Task {
            do {
                try await trabajo.ejecutar()
                guard self.generacion == miGeneracion else { return }
                if self.generacion == miGeneracion { self.salidaEnCurso = nil }
                if self.cancelado {
                    try? FileManager.default.removeItem(at: salida)
                    self.fase = .inactiva
                } else {
                    self.fraccion = 1
                    self.salida = salida
                    self.fase = .completado(TextosZona02b.texto("zona02b.galeriasesionexportacionvideoswi.006", [String(describing: (formatoLegible(salida)))]))
                }
            } catch ErrorExportacionVideo.cancelado {
                // El archivo es de esta operación: se borra aunque una sesión
                // nueva ya haya tomado el estado.
                try? FileManager.default.removeItem(at: salida)
                if self.generacion == miGeneracion {
                    self.salidaEnCurso = nil
                    self.cancelacionCodigo = trabajo.codigoTerminacion
                    self.fase = .cancelada
                    self.fraccion = 0
                    self.marcarCancelacionTerminada()
                }
            } catch {
                try? FileManager.default.removeItem(at: salida)
                if self.generacion == miGeneracion { self.salidaEnCurso = nil }
                guard self.generacion == miGeneracion else { return }
                asignarMensajeErrorVideo(error, en: .exportacion) { self.fase = .fallido($0) }
            }
            if self.generacion == miGeneracion {
                self.trabajo = nil
                self.marcarOperacionTerminada()
            }
        }
    }

    // MARK: - Recorte con AVFoundation

    func recortar(entrada: URL, rango: RangoVideo, destino: URL) {
        marcarNuevaOperacion()
        cancelar()
        cancelado = false
        cancelacionTerminada = false
        cancelacionCodigo = nil
        generacion += 1
        let miGeneracion = generacion
        fraccion = 0
        modo = nil
        salida = nil
        salidaEnCurso = destino
        fase = .recortando
        Task {
            let asset = AVURLAsset(url: entrada)
            do {
                var recodificado = false
                do {
                    try await exportarAV(asset: asset, rango: rango, destino: destino,
                                         recodificar: false, generacion: miGeneracion)
                    let duracionReal = (try? await AVURLAsset(url: destino).load(.duration).seconds) ?? 0
                    if abs(duracionReal - rango.duracion) > 0.25 {
                        // El corte de passthrough no cae en un fotograma clave: se recodifica.
                        try? FileManager.default.removeItem(at: destino)
                        try await exportarAV(asset: asset, rango: rango, destino: destino,
                                             recodificar: true, generacion: miGeneracion)
                        recodificado = true
                    }
                } catch {
                    guard !self.cancelado else { throw error }
                    // El pase directo no admite este códec o contenedor: un solo
                    // reintento con recodificación antes de darse por vencido.
                    try? FileManager.default.removeItem(at: destino)
                    try await exportarAV(asset: asset, rango: rango, destino: destino,
                                         recodificar: true, generacion: miGeneracion)
                    recodificado = true
                }
                if self.generacion == miGeneracion { self.salidaEnCurso = nil }
                guard self.generacion == miGeneracion else { return }
                if self.cancelado {
                    try? FileManager.default.removeItem(at: destino)
                    self.fase = .cancelada
                    self.marcarCancelacionTerminada()
                } else {
                    self.modo = recodificado ? TextosZona02b.texto("zona02b.galeriasesionexportacionvideoswi.007") : TextosZona02b.texto("zona02b.galeriasesionexportacionvideoswi.008")
                    self.fraccion = 1
                    self.salida = destino
                    self.fase = .completado(TextosZona02b.texto("zona02b.galeriasesionexportacionvideoswi.009", [String(describing: (formatoLegible(destino)))]))
                }
            } catch {
                try? FileManager.default.removeItem(at: destino)
                if self.generacion == miGeneracion { self.salidaEnCurso = nil }
                guard self.generacion == miGeneracion else { return }
                if self.cancelado {
                    self.fase = .cancelada
                    self.marcarCancelacionTerminada()
                } else {
                    asignarMensajeErrorVideo(error, en: .exportacion) { self.fase = .fallido($0) }
                }
            }
            if self.generacion == miGeneracion {
                self.sesionAV = nil
                self.fraccion = 0
                self.marcarOperacionTerminada()
            }
        }
    }

    private func exportarAV(asset: AVURLAsset, rango: RangoVideo, destino: URL,
                            recodificar: Bool, generacion miGeneracion: Int) async throws {
        guard generacion == miGeneracion else { throw CancellationError() }
        let preset = recodificar ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough
        guard let sesion = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ErrorRecorteVideo.sinSesion
        }
        sesion.timeRange = CMTimeRange(
            start: CMTime(seconds: rango.inicio, preferredTimescale: 600),
            end: CMTime(seconds: rango.fin, preferredTimescale: 600))
        let tipo: AVFileType = destino.pathExtension.lowercased() == "mov" ? .mov : .mp4
        if FileManager.default.fileExists(atPath: destino.path) {
            try FileManager.default.removeItem(at: destino)
        }
        sesionAV = sesion
        if generacion == miGeneracion { fase = .recortando }
        let vigilante = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.generacion == miGeneracion else { return }
                self.fraccion = min(1, max(0, Double(sesion.progress)))
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        do {
            try await sesion.export(to: destino, as: tipo)
            vigilante.cancel()
        } catch {
            vigilante.cancel()
            if generacion == miGeneracion { sesionAV = nil }
            throw error
        }
        if generacion == miGeneracion { sesionAV = nil }
    }

    // MARK: - Cancelación

    func cancelar() {
        if let esperaCancelacion {
            esperaCancelacion.resume()
            self.esperaCancelacion = nil
        }
        cancelacionTerminada = false
        cancelacionCodigo = nil
        // La identidad de la operación NO cambia al cancelar: la tarea
        // cancelada debe poder cerrar su barrera y su limpieza. Solo una
        // operación nueva (exportar/recortar) avanza la generación.
        cancelado = true
        trabajo?.cancelar()
        trabajo = nil
        sesionAV?.cancelExport()
        sesionAV = nil
        if let salidaEnCurso {
            try? FileManager.default.removeItem(at: salidaEnCurso)
            self.salidaEnCurso = nil
        }
        if ocupada { fase = .cancelada }
        fraccion = 0
    }

    /// Espera a que la cancelación en curso haya terminado de verdad (el hijo
    /// ya salió y la limpieza corrió). Solo para pruebas y diagnóstico: la
    /// interfaz muestra «Cancelada» al instante y no espera.
    func esperarCancelacion() async {
        if cancelacionTerminada { return }
        await withCheckedContinuation { continuacion in
            if cancelacionTerminada {
                continuacion.resume()
            } else {
                esperaCancelacion = continuacion
            }
        }
    }

    private func marcarCancelacionTerminada() {
        cancelacionTerminada = true
        esperaCancelacion?.resume()
        esperaCancelacion = nil
    }

    /// Espera a que la operación en curso haya terminado y su fase final esté
    /// publicada. Una operación nueva invalida la espera anterior al empezar.
    /// Solo para pruebas y diagnóstico: la interfaz no espera.
    func esperarOperacion() async {
        if operacionTerminada { return }
        await withCheckedContinuation { continuacion in
            if operacionTerminada {
                continuacion.resume()
            } else {
                esperaOperacion = continuacion
            }
        }
    }

    private func marcarNuevaOperacion() {
        operacionTerminada = false
        esperaOperacion?.resume()
        esperaOperacion = nil
    }

    private func marcarOperacionTerminada() {
        operacionTerminada = true
        esperaOperacion?.resume()
        esperaOperacion = nil
    }

    func limpiar() {
        if !ocupada {
            fase = .inactiva
            salida = nil
            modo = nil
            fraccion = 0
        }
    }

    // MARK: - Textos

    private func formatoLegible(_ url: URL) -> String {
        guard let atributos = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = atributos[.size] as? Int else { return url.lastPathComponent }
        return "\(url.lastPathComponent) · \(FormatoNumeros.bytes(Int64(bytes)))"
    }

}

enum ErrorRecorteVideo: Error {
    case sinSesion
}
