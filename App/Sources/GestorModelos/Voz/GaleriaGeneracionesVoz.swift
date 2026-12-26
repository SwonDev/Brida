//
//  GaleriaGeneracionesVoz.swift — salidas de voz en la biblioteca (solo lectura)
//
//  `audio_voz/<fecha>/<job>/receta.json` con su `salida.wav` o sus archivos
//  privados `transcripcion.txt`/`.json`. Solo se abre lo que está dentro de la
//  raíz de generaciones; ninguna ruta de una receta externa se sigue.
//

import Foundation
import GestorModelosCore

nonisolated struct RecetaVozGaleria: Decodable, Sendable, Equatable {
    let tipo: String?
    let modo: String?
    let terminada: String?
    let salidas: [SalidaSimpleVoz]
    let metricas: MetricasVoz?

    private enum CodingKeys: String, CodingKey { case tipo, modo, terminada, salidas, metricas }

    nonisolated init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tipo = try? c.decodeIfPresent(String.self, forKey: .tipo)
        modo = try? c.decodeIfPresent(String.self, forKey: .modo)
        terminada = try? c.decodeIfPresent(String.self, forKey: .terminada)
        salidas = (try? c.decodeIfPresent([SalidaSimpleVoz].self, forKey: .salidas)) ?? []
        metricas = try? c.decodeIfPresent(MetricasVoz.self, forKey: .metricas)
    }
}

nonisolated struct SalidaSimpleVoz: Decodable, Sendable, Equatable {
    let ruta: String?
}

nonisolated struct EntradaVozGaleria: Identifiable, Equatable, Sendable {
    let id: String
    let carpeta: URL
    let receta: RecetaVozGaleria
    let audio: URL?
    let transcripcion: URL?

    var fechaTexto: String {
        guard let terminada = receta.terminada else { return TextosZona02d.t("voz.galeria.fecha-sin-dato") }
        return FormatoNumeros.fecha(texto: terminada)
    }

    var modoTexto: String {
        switch receta.modo {
        case "tts": TextosZona02d.t("voz.texto-a-voz")
        case "clonacion": TextosZona02d.t("voz.clonacion")
        case "stt": TextosZona02d.t("comun.transcripcion")
        case "conversion": TextosZona02d.t("voz.conversion")
        default: receta.modo ?? TextosZona02d.t("comun.voz")
        }
    }

    var duracionTexto: String? {
        guard let segundos = receta.metricas?.duracionAudioS, segundos > 0 else { return nil }
        return TextosZona02d.t("estudio.musica.s", "\(FormatoNumeros.decimal(segundos, fraccion: 0...2))")
    }
}

nonisolated enum GaleriaGeneracionesVoz {
    static var raiz: URL { GaleriaGeneraciones.raiz }

    static func leer(raiz: URL = Self.raiz) -> [EntradaVozGaleria] {
        let fm = FileManager.default
        let base = raiz.appendingPathComponent("audio_voz", isDirectory: true)
        guard let dias = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return [] }
        var entradas: [EntradaVozGaleria] = []
        for dia in dias {
            guard let trabajos = try? fm.contentsOfDirectory(at: dia, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]) else { continue }
            for carpeta in trabajos {
                let archivo = carpeta.appendingPathComponent("receta.json")
                guard let datos = try? Data(contentsOf: archivo), datos.count < 1_000_000,
                      let receta = try? JSONDecoder().decode(RecetaVozGaleria.self, from: datos) else { continue }
                let rutas = receta.salidas.compactMap(\.ruta)
                    .compactMap { GaleriaGeneraciones.dentro($0, raiz: raiz) }
                    .filter { fm.fileExists(atPath: $0.path) }
                let audio = rutas.first { $0.pathExtension.lowercased() == "wav" }
                let transcripcion = rutas.first { ["txt", "json"].contains($0.pathExtension.lowercased()) }
                guard audio != nil || transcripcion != nil else { continue }
                entradas.append(EntradaVozGaleria(id: carpeta.lastPathComponent, carpeta: carpeta,
                                                  receta: receta, audio: audio, transcripcion: transcripcion))
            }
        }
        return entradas.sorted { ($0.receta.terminada ?? "") > ($1.receta.terminada ?? "") }
    }
}
