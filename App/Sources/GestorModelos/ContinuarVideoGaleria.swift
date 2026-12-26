//
//  ContinuarVideoGaleria.swift — «Continuar desde el último fotograma»
//
//  Extrae el último fotograma de un vídeo de la Galería a un PNG nuevo bajo
//  `generaciones/entradas` (nunca toca el vídeo) y prepara el Estudio con la
//  receta del vídeo, el fotograma como primero y su procedencia.
//

import AppKit
import AVFoundation
import Foundation
import GestorModelosCore

enum ErrorContinuacionVideo: Error, LocalizedError, Sendable {
    case sinRuta
    case sinDuracion
    case noSePudoLeer(String)
    case codificacion

    var errorDescription: String? {
        switch self {
        case .sinRuta:
            return TextosZona02b.texto("zona02b.galeriacontinuar.sinSalida")
        case .sinDuracion:
            return TextosZona02b.texto("zona02b.galeriacontinuar.sinDuracion")
        case .noSePudoLeer(let detalle):
            return TextosZona02b.texto("zona02b.galeriacontinuar.ilegible", [detalle])
        case .codificacion:
            return TextosZona02b.texto("zona02b.galeriavideogaleriamodeloswift.001")
        }
    }
}

nonisolated enum ContinuacionVideoGaleria {
    /// Último fotograma de la pista de vídeo, con su orientación y su instante.
    static func ultimoFotograma(de url: URL) async throws -> (imagen: CGImage, instante: Double) {
        let asset = AVURLAsset(url: url)
        let fin: Double
        let fps: Float
        do {
            // El final es el de la pista de vídeo: el audio puede durar algo más.
            guard let pista = try await asset.loadTracks(withMediaType: .video).first else {
                throw ErrorContinuacionVideo.sinDuracion
            }
            let (rango, cadencia) = try await pista.load(.timeRange, .nominalFrameRate)
            fin = rango.end.seconds.isFinite ? rango.end.seconds : 0
            fps = cadencia
        } catch let error as ErrorContinuacionVideo {
            throw error
        } catch {
            throw ErrorContinuacionVideo.noSePudoLeer(error.localizedDescription)
        }
        guard fin > 0.05 else { throw ErrorContinuacionVideo.sinDuracion }
        let generador = AVAssetImageGenerator(asset: asset)
        generador.appliesPreferredTrackTransform = true
        generador.requestedTimeToleranceBefore = .zero
        generador.requestedTimeToleranceAfter = .zero
        generador.maximumSize = .zero
        // Medio fotograma antes del final cae dentro del último, a cualquier cadencia.
        let instante = max(0, fin - 0.5 / Double(fps > 0 ? fps : 60))
        do {
            let (imagen, _) = try await generador.image(
                at: CMTime(seconds: instante, preferredTimescale: 60_000))
            return (imagen, instante)
        } catch {
            throw ErrorContinuacionVideo.noSePudoLeer(error.localizedDescription)
        }
    }

    /// PNG nuevo bajo `generaciones/entradas`; el vídeo de origen no se modifica.
    static func guardarEntrada(_ imagen: CGImage, en raizGaleria: URL) throws -> EntradaImagenEstudio {
        guard let datos = ArchivosVideoGaleria.datosPNG(imagen) else {
            throw ErrorContinuacionVideo.codificacion
        }
        let identificador = "continuacion-\(UUID().uuidString)"
        let carpeta = raizGaleria.appendingPathComponent("entradas/\(identificador)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            let url = carpeta.appendingPathComponent("ultimo-fotograma.png")
            try datos.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return EntradaImagenEstudio(id: identificador, ruta: url.path, nombre: url.lastPathComponent,
                                        bytes: datos.count, mime: "image/png", desdeGaleria: false)
        } catch let error as ErrorContinuacionVideo {
            throw error
        } catch {
            throw ErrorContinuacionVideo.noSePudoLeer(error.localizedDescription)
        }
    }

    /// Modo y modelo con los que continuar. Manda el modelo del vídeo si admite
    /// FLF2V o I2V; si no, otro instalado en ese orden. Sin ninguno, I2V a la
    /// espera: el Estudio muestra el fotograma y ofrece instalar un modelo.
    static func destino(_ recursos: RespuestaRecursosGenerar?,
                        modeloDelVideo: String?) -> (modo: ModoGeneracion, modelo: String?) {
        let candidatos = [ModoGeneracion.flf2vid, .img2vid].map { modo in
            (modo: modo, modelos: recursos.map { PlanEstudio.modelosVideo($0, modo: modo) } ?? [])
        }
        if let propio = candidatos.first(where: { $0.modelos.contains { $0.id == modeloDelVideo } }) {
            return (propio.modo, modeloDelVideo)
        }
        if let otro = candidatos.first(where: { !$0.modelos.isEmpty }) {
            return (otro.modo, otro.modelos.first?.id)
        }
        return (.img2vid, nil)
    }

    /// Una imagen de la Galería, tal cual, como primer fotograma de un vídeo nuevo.
    @MainActor
    static func preparar(estudio: AlmacenEstudio, imagen elemento: ElementoGaleria, ruta: URL) throws {
        let bytes = try ruta.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let destino = destino(estudio.recursos, modeloDelVideo: nil)
        estudio.cargarColaEstudio()
        estudio.modalidad = .video
        estudio.modoVideo = destino.modo
        estudio.elegirModeloVideo(destino.modelo ?? "")
        estudio.avisoReceta = nil
        estudio.entradaVideo = EntradaImagenEstudio(
            id: elemento.jobId, ruta: ruta.path, nombre: ruta.lastPathComponent, bytes: bytes,
            mime: AlmacenEstudio.mimeDeExtension(ruta), desdeGaleria: true)
        estudio.entradaVideoFinal = nil
    }

    @MainActor
    static func preparar(estudio: AlmacenEstudio, elemento: ElementoGaleria,
                         prompt: String?, negativo: String?,
                         entrada: EntradaImagenEstudio, instante: Double) {
        let destino = destino(estudio.recursos, modeloDelVideo: elemento.receta?.modelo?.id)
        // El borrador guardado se lee antes: si lo leyera el Estudio al aparecer,
        // pisaría la continuación.
        estudio.cargarColaEstudio()
        estudio.conVuelta {
            // Primero modo y modelo, porque cambiarlos reinicia parámetros y LoRA;
            // después la receta, que ya no puede volver al modo del vídeo.
            estudio.modalidad = .video
            estudio.modoVideo = destino.modo
            estudio.elegirModeloVideo(destino.modelo ?? "")
            estudio.avisoReceta = nil
            estudio.aplicar(elemento: elemento, prompt: prompt, negativo: negativo, modoFijado: destino.modo)

            var fotograma = entrada
            fotograma.origen = OrigenContinuacionVideo(jobId: elemento.jobId, fecha: elemento.fechaTexto,
                                                       segundo: instante)
            estudio.entradaVideo = fotograma
            estudio.entradaVideoFinal = nil
            let continuacion = TextosZona02a.t("estudio.video.continuado-desde", elemento.fechaTexto)
            estudio.avisoReceta = [estudio.avisoReceta, continuacion].compactMap(\.self).joined(separator: " ")
        }
    }
}
