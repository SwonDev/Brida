//
//  SuavizarVideoPropio.swift — Estudio › Vídeo: suavizar un vídeo de la persona, sin instalar ningún modelo
//
//  Copia el archivo a la Galería con las mismas comprobaciones que «Importar» y abre sobre él la hoja
//  «Suavizar movimiento». Suavizar corre en la propia app: funciona desde el primer día.
//

import AVFoundation
import GestorModelosCore
import SwiftUI

/// Un vídeo ya en la Galería, con lo que la hoja necesita saber de él.
struct VideoPorSuavizar: Equatable, Sendable {
    let video: VideoGaleriaEditable
    let duracion: Double
    let fps: Double

    /// Copia `origen` a la Galería y mide su pista de vídeo.
    @concurrent
    static func importar(_ origen: URL, raiz: URL) async throws -> VideoPorSuavizar {
        let resultado = try await ImportacionGaleria.importar(origen, raiz: raiz)
        let clip = AVURLAsset(url: resultado.salida)
        let duracion = try await clip.load(.duration).seconds
        let fps = try await clip.loadTracks(withMediaType: .video).first?.load(.nominalFrameRate) ?? 0
        return VideoPorSuavizar(
            video: VideoGaleriaEditable(id: resultado.jobId, ruta: resultado.salida, titulo: origen.lastPathComponent,
                                        carpeta: resultado.salida.deletingLastPathComponent(),
                                        fecha: VideoEdicionNucleo.sello(fecha: Date())),
            duracion: duracion, fps: fps > 0 ? Double(fps) : VideoEdicionNucleo.fpsRespaldo)
    }
}

struct SuavizarVideoPropio: View {
    let almacen: AlmacenEstudio

    @State private var importando = false
    @State private var porSuavizar: VideoPorSuavizar?
    @State private var fallo: String?
    @State private var sesion = SesionSuavizadoVideo()

    var body: some View {
        Button { elegir() } label: {
            HStack(spacing: Estilo.espacioMicro) {
                IconoPixel(.suavizarMovimiento)
                Text(importando ? TextosZona02b.texto("zona02b.galeriaimportar.encurso")
                                : TextosZona02d.t("estudio.video.suavizar-propio"))
            }
        }
        .buttonStyle(.bridaSecundario)
        .disabled(importando)
        .tooltipBrida(TextosZona02d.t("estudio.video.suavizar-propio-ayuda"))
        .accessibilityIdentifier("estudio-suavizar-video-propio")
        .hojaBrida(isPresented: Binding(get: { porSuavizar != nil }, set: { if !$0 { porSuavizar = nil } }),
                   titulo: TextosZona02b.texto("zona02b.galeriasuavizado.titulo"),
                   alEsc: { sesion.gestionarEscape() }) {
            if let porSuavizar {
                HojaSuavizadoVideo(video: porSuavizar.video, duracion: porSuavizar.duracion, fps: porSuavizar.fps,
                                   alRefrescar: { almacen.leerGaleria() }, sesion: sesion)
            }
        }
        .dialogoBrida(
            TextosZona02b.texto("zona02b.galeriaimportar.errortitulo"),
            isPresented: Binding(get: { fallo != nil }, set: { if !$0 { fallo = nil } }),
            mensaje: fallo ?? "",
            confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.galeriaimportar.otro"), destructiva: false) {
                fallo = nil
                elegir()
            })
    }

    private func elegir() {
        guard !importando, let url = ImportacionGaleria.elegir(
            tipos: ImportacionGaleria.tiposVideo, varios: false,
            ayuda: TextosZona02d.t("estudio.video.suavizar-propio-ayuda")).first else { return }
        importando = true
        Task { @MainActor in
            defer { importando = false }
            do {
                let elegido = try await VideoPorSuavizar.importar(url, raiz: almacen.raizGaleria)
                almacen.leerGaleria()
                sesion = SesionSuavizadoVideo()
                porSuavizar = elegido
            } catch {
                fallo = ErrorLegible.causa(error)
            }
        }
    }
}
