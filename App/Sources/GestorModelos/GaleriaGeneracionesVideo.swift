//
//  GaleriaGeneracionesVideo.swift — salidas de vídeo en la biblioteca
//
//  Solo lectura, como la galería de imagen: `video/<fecha>/<job>/receta.json`
//  y su vídeo. La vista previa (primer fotograma en JPEG) se busca junto al
//  trabajo; si no existe, la tarjeta lo dice en vez de inventar una imagen.
//

import Foundation
import GestorModelosCore

nonisolated struct EntradaVideoGaleria: Identifiable, Equatable, Sendable {
    let id: String
    let receta: RecetaGenerar
    let video: URL
    let poster: URL?

    var fechaTexto: String {
        guard let terminada = receta.terminada else { return TextosZona02b.texto("zona02b.galeriageneracionesvideoswift.001") }
        return FormatoNumeros.fecha(texto: terminada)
    }

    var resolucion: String? {
        guard let a = receta.parametros.ancho, let h = receta.parametros.alto else { return nil }
        return "\(a)×\(h)"
    }

    var duracionTexto: String? {
        guard let fotogramas = receta.metricas?.fotogramas else { return nil }
        return TextosZona02b.texto("zona02b.galeriageneracionesvideoswift.003", [String(describing: (FormatoNumeros.decimal(Double(fotogramas) / 24, fraccion: 0...1)))])
    }
}

nonisolated enum GaleriaGeneracionesVideo {
    static var raiz: URL { GaleriaGeneraciones.raiz }

    static func leer(raiz: URL = Self.raiz) -> [EntradaVideoGaleria] {
        let fm = FileManager.default
        let base = raiz.appendingPathComponent("video", isDirectory: true)
        guard let dias = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var entradas: [EntradaVideoGaleria] = []
        for dia in dias {
            guard let trabajos = try? fm.contentsOfDirectory(at: dia, includingPropertiesForKeys: nil,
                                                             options: [.skipsHiddenFiles]) else { continue }
            for carpeta in trabajos {
                let archivo = carpeta.appendingPathComponent("receta.json")
                guard let receta = GaleriaGeneraciones.receta(en: archivo), receta.tipo == .video else { continue }
                guard let ruta = receta.salidas.lazy.compactMap(\.ruta)
                    .compactMap({ GaleriaGeneraciones.dentro($0, raiz: raiz) })
                    .first(where: { ["mp4", "mov"].contains($0.pathExtension.lowercased()) }),
                      fm.fileExists(atPath: ruta.path) else { continue }
                let previas = carpeta.appendingPathComponent("previas", isDirectory: true)
                let poster = (try? fm.contentsOfDirectory(at: previas, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]))?
                    .filter { ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                    .first
                entradas.append(EntradaVideoGaleria(id: carpeta.lastPathComponent, receta: receta,
                                                    video: ruta, poster: poster))
            }
        }
        return entradas.sorted { ($0.receta.terminada ?? "") > ($1.receta.terminada ?? "") }
    }
}
