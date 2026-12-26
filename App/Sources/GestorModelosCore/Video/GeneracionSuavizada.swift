//
//  GeneracionSuavizada.swift — guarda un vídeo suavizado como generación nueva de la Galería
//
//  Todo se escribe en una carpeta oculta y solo se publica completa, con su receta: qué
//  vídeo entró, con qué modelo y con qué ajustes. El original no se toca.
//

import AVFoundation
import Foundation
import UniformTypeIdentifiers

public enum ModeloSuavizado {
    public static let motorId = "rifemetal"
    public static let id = "rife-v4.25"
    /// Huella de los pesos incluidos en `Vendor/RifeMetal`.
    public static let sha256 = "ef29a643a76a9202600458a23dddce16919337ef01743d0fbe817684ec990f74"
}

extension InterpoladorVideo {
    /// Suaviza `video`, que cuelga de la carpeta de una generación, y devuelve el resultado ya
    /// publicado en `generaciones/video/<fecha>/<id>/`.
    public func suavizar(video: URL, origenJobId: String, carpeta: URL,
                         ajustes: AjustesInterpolacionVideo, fecha: Date = Date(),
                         progreso: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> ResultadoInterpolacionVideo {
        guard let raiz = VideoEdicionNucleo.raizGeneraciones(desdeCarpeta: carpeta) else {
            throw ErrorInterpolacionVideo.fueraDeGaleria
        }
        let jobId = VideoEdicionNucleo.identificadorCaptura(
            origen: origenJobId, fecha: fecha,
            nombre: "suavizado-\(ajustes.factor.rawValue)x-\(ajustes.calidad.rawValue)")
        let final = VideoEdicionNucleo.carpetaGeneracion(
            raiz: raiz, tipo: "video", fecha: fecha, identificador: jobId)
        do {
            return try await ArchivosGeneracion.publicar(en: final, prefijo: "suavizado") { temporal in
                let nombre = "salida.mov"
                var resultado = try await interpolar(
                    entrada: video, salida: temporal.appendingPathComponent(nombre),
                    ajustes: ajustes, progreso: progreso)
                await ArchivosGeneracion.guardarMiniatura(de: resultado.salida,
                                                           en: temporal.appendingPathComponent("previas/primer-fotograma.jpg"))
                let (bytes, sha256) = try ArchivosGeneracion.huella(resultado.salida)
                resultado.salida = final.appendingPathComponent(nombre)
                let receta = try Self.receta(
                    resultado: resultado, ajustes: ajustes, bytes: bytes, sha256: sha256,
                    video: video, origenJobId: origenJobId,
                    contenidoAdultos: Self.contenidoAdultos(en: carpeta), fecha: fecha)
                try receta.write(to: temporal.appendingPathComponent("receta.json"), options: .atomic)
                return resultado
            }
        } catch let error as ErrorInterpolacionVideo {
            throw error
        } catch is CancellationError {
            throw ErrorInterpolacionVideo.cancelado
        } catch {
            throw ErrorInterpolacionVideo.escrituraFallida(error.localizedDescription)
        }
    }

    private static func receta(resultado: ResultadoInterpolacionVideo, ajustes: AjustesInterpolacionVideo,
                               bytes: Int, sha256: String, video: URL, origenJobId: String,
                               contenidoAdultos: Bool, fecha: Date) throws -> Data {
        let mimeOrigen = UTType(filenameExtension: video.pathExtension)?.preferredMIMEType ?? "video/mp4"
        var receta: [String: Any] = [
            "version_contrato": 1,
            "tipo": "video",
            "modo": "suavizado",
            "motor_id": ModeloSuavizado.motorId,
            "modelo": ["id": ModeloSuavizado.id, "sha256": ModeloSuavizado.sha256],
            "parametros": ["factor": ajustes.factor.rawValue, "metodo": ajustes.calidad.rawValue],
            "terminada": VideoEdicionNucleo.sello(fecha: fecha),
            "duracion_s": resultado.duracion,
            "salidas": [[
                "ruta": resultado.salida.path,
                "mime": "video/quicktime",
                "bytes": bytes,
                "sha256": sha256,
            ]],
            "metricas": [
                "resolucion": "\(resultado.ancho)x\(resultado.alto)",
                "fps": resultado.fps,
                "memoria_pico_gib": Double(resultado.picoMemoriaBytes) / 1_073_741_824,
            ],
            "entradas": [["ruta": video.path, "mime": mimeOrigen, "origen_job_id": origenJobId]],
            "procedencia": ["fuente": "galeria", "operacion": "suavizado", "app": "Brida"],
        ]
        if contenidoAdultos { receta["contenido_adultos"] = true }
        return try JSONSerialization.data(withJSONObject: receta, options: [.prettyPrinted, .sortedKeys])
    }

    /// El vídeo suavizado muestra lo mismo que el original: hereda su aviso de contenido.
    private static func contenidoAdultos(en carpeta: URL) -> Bool {
        do {
            let datos = try Data(contentsOf: carpeta.appendingPathComponent("receta.json"))
            return try JSONDecoder().decode(RecetaGenerar.self, from: datos).contenidoAdultos == true
        } catch {
            registro.error("No se pudo leer la receta del vídeo original: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
