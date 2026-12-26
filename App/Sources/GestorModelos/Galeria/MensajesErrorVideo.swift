import Foundation
import GestorModelosCore
import OSLog

enum RutaErrorVideo: CaseIterable {
    case subtitulos
    case audio
    case transcripcion
    case captura
    case reproduccion
    case ensamblado
    case exportacion

    var contexto: String {
        switch self {
        case .subtitulos: TextosZona02e.t("app.mensajes-error-video.carga-subtitulos")
        case .audio: TextosZona02e.t("app.mensajes-error-video.carga-audio")
        case .transcripcion: TextosZona02e.t("app.mensajes-error-video.lectura-transcripcion")
        case .captura: TextosZona02e.t("app.mensajes-error-video.captura-fotograma")
        case .reproduccion: TextosZona02e.t("app.mensajes-error-video.apertura-video")
        case .ensamblado: TextosZona02e.t("app.mensajes-error-video.ensamblado-video")
        case .exportacion: TextosZona02e.t("app.mensajes-error-video.exportacion-video")
        }
    }

    var textoUsuario: String {
        switch self {
        case .subtitulos: TextosZona02e.t("core.video.ruta.subtitulos")
        case .audio: TextosZona02e.t("core.video.ruta.audio")
        case .transcripcion: TextosZona02e.t("core.video.ruta.transcripcion")
        case .captura: TextosZona02e.t("core.video.ruta.captura")
        case .reproduccion: TextosZona02e.t("core.video.ruta.reproduccion")
        case .ensamblado: TextosZona02e.t("core.video.ruta.ensamblado")
        case .exportacion: TextosZona02e.t("core.video.ruta.exportacion")
        }
    }
}

enum ErrorVideoUI: Error {
    case cargaAudioSustitucion
    case ffmpegNoDisponible
    case audioSustitutoNoDisponible
}

enum MensajesErrorVideo {
    private static let registro = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Brida",
        category: "ErroresVideo"
    )

    static func traducir(_ error: Error, en ruta: RutaErrorVideo) -> String {
        registro.error("\(ruta.contexto, privacy: .public): \(error.localizedDescription, privacy: .private)")
        switch ruta {
        case .audio:
            if let error = error as? ErrorVideoUI, case .cargaAudioSustitucion = error {
                return TextosZona02e.t("core.video.error.audio-sustitucion")
            }
        case .ensamblado:
            if let error = error as? ErrorEnsambladoVideo {
                return mensajeSeguro(error)
            }
        case .exportacion:
            if let error = error as? ErrorVideoUI {
                switch error {
                case .cargaAudioSustitucion:
                    break
                case .ffmpegNoDisponible:
                    return TextosZona02e.t("core.video.error.ffmpeg-no-disponible")
                case .audioSustitutoNoDisponible:
                    return VideoEdicionNucleo.audioSustitutoNoDisponible
                }
            }
            if let error = error as? ErrorExportacionVideo {
                switch error {
                case .ffmpegNoEncontrado:
                    return TextosZona02e.t("core.video.error.ffmpeg-no-disponible")
                case .noSePudoIniciar:
                    return TextosZona02e.t("core.video.error.ffmpeg-no-inicia")
                case .cancelado:
                    return TextosZona02e.t("core.video.error.exportacion-cancelada")
                case .salida(let codigo, let mensaje):
                    return VideoEdicionNucleo.mensajeDeErrorExportacion(codigo: codigo, salida: mensaje)
                }
            }
            if error is ErrorRecorteVideo {
                return TextosZona02e.t("core.video.error.recorte-rapido-no-compatible")
            }
        default:
            break
        }
        return ruta.textoUsuario
    }

    private static func mensajeSeguro(_ error: ErrorEnsambladoVideo) -> String {
        switch error {
        case .menosDeDosClips:
            TextosZona02e.t("core.video.ensamblado.minimo-dos-clips")
        case .archivoNoEncontrado(let nombre):
            TextosZona02e.t("core.video.ensamblado.clip-desaparecido", nombre)
        case .archivoIlegible(let nombre):
            TextosZona02e.t("core.video.ensamblado.clip-ilegible", nombre)
        case .ffmpegNoDisponible:
            TextosZona02d.t("piezas.falta-ensamblado")
        case .ffprobeNoDisponible:
            TextosZona02e.t("core.video.ensamblado.ffprobe-no-disponible")
        case .sinEspacio(let necesario, let libre):
            TextosZona02e.t(
                "core.video.ensamblado.sin-espacio",
                FormatoNumeros.bytes(necesario), FormatoNumeros.bytes(libre)
            )
        case .falloFFmpeg:
            TextosZona02e.t("core.video.ensamblado.fallo-ffmpeg")
        case .cancelado:
            TextosZona02e.t("core.video.ensamblado.cancelado")
        case .fueraDeGaleria:
            TextosZona02e.t("core.video.ensamblado.clip-fuera-de-galeria")
        case .noSePudoRegistrar:
            TextosZona02e.t("core.video.ensamblado.no-se-pudo-registrar")
        }
    }
}

@MainActor
func asignarMensajeErrorVideo(
    _ error: Error,
    en ruta: RutaErrorVideo,
    asignar: @MainActor (String) -> Void
) {
    asignar(MensajesErrorVideo.traducir(error, en: ruta))
}
