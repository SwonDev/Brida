//
//  GaleriaGeneraciones3D.swift — salidas 3D en la biblioteca (solo lectura)
//
//  `3d/<fecha>/<job>/receta.json` con su `salida.ply` (IDOL), su `malla.glb`
//  (TRELLIS.2-4B), la vista previa y la cámara. Ninguna ruta
//  fuera de la raíz de generaciones se abre.
//

import Foundation
import GestorModelosCore

nonisolated struct Receta3DGaleria: Decodable, Sendable, Equatable {
    let tipo: String?
    let modo: String?
    let plantilla: PlantillaReceta3DGaleria?
    let parametros: [String: ValorReglaGenerar]?
    let terminada: String?
    let salidas: [Salida3DGaleria]
    let metricas: Metricas3D?

    private enum CodingKeys: String, CodingKey { case tipo, modo, plantilla, parametros, terminada, salidas, metricas }
}

nonisolated struct PlantillaReceta3DGaleria: Decodable, Sendable, Equatable {
    let id: String?
    let version: Int?
}

nonisolated struct Salida3DGaleria: Decodable, Sendable, Equatable {
    let ruta: String?
}

nonisolated struct Entrada3DGaleria: Identifiable, Equatable, Sendable {
    let id: String
    let receta: Receta3DGaleria
    let ply: URL?
    let glb: URL?
    let preparada: URL?
    let camara: URL?

    var fechaTexto: String {
        guard let terminada = receta.terminada else { return TextosZona02c.t("galeria3d.fecha-sin-dato") }
        return FormatoNumeros.fecha(texto: terminada)
    }

    /// Hecho con «Construir con piezas»: se abre con sus versiones y se puede seguir cambiando.
    var dePiezas: Bool { receta.modo == EntradaPiezas.modo }

    var gaussianosTexto: String? {
        guard let n = receta.metricas?.gaussianos else { return nil }
        return TextosZona02c.t("galeria3d.parametro-gaussianos", FormatoNumeros.entero(n))
    }

    /// Rótulo de la tarjeta: la malla GLB con sus cifras medidas; el splat, con sus gaussianos.
    var tituloTexto: String {
        if dePiezas, let n = receta.metricas?.piezas {
            return FormatoNumeros.plural(n, TextosZona02c.t("piezas.pieza-una"), TextosZona02c.t("piezas.pieza-varias"))
        }
        if glb != nil {
            if let m = receta.metricas, let v = m.vertices, let t = m.triangulos {
                return TextosZona02c.t("galeria3d.malla-con-cifras", FormatoNumeros.entero(v), FormatoNumeros.entero(t))
            }
            return TextosZona02c.t("galeria3d.malla")
        }
        return gaussianosTexto ?? TextosZona02c.t("visor3d.gaussian-splat")
    }
}

nonisolated enum GaleriaGeneraciones3D {
    static var raiz: URL { GaleriaGeneraciones.raiz }

    static func leer(raiz: URL = Self.raiz) -> [Entrada3DGaleria] {
        let fm = FileManager.default
        let base = raiz.appendingPathComponent("3d", isDirectory: true)
        guard let dias = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return [] }
        var entradas: [Entrada3DGaleria] = []
        for dia in dias {
            guard let trabajos = try? fm.contentsOfDirectory(at: dia, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]) else { continue }
            for carpeta in trabajos {
                let archivo = carpeta.appendingPathComponent("receta.json")
                guard let datos = try? Data(contentsOf: archivo), datos.count < 1_000_000,
                      let receta = try? JSONDecoder().decode(Receta3DGaleria.self, from: datos),
                      receta.tipo == "3d" else { continue }
                let rutas = receta.salidas.compactMap(\.ruta)
                    .compactMap { GaleriaGeneraciones.dentro($0, raiz: raiz) }
                    .filter { fm.fileExists(atPath: $0.path) }
                let ply = rutas.first { $0.pathExtension.lowercased() == "ply" }
                let glb = rutas.first { $0.pathExtension.lowercased() == "glb" }
                let preparada = rutas.first { ["png", "jpg", "jpeg", "webp"].contains($0.pathExtension.lowercased()) }
                let camara = rutas.first { $0.pathExtension.lowercased() == "json" }
                guard ply != nil || glb != nil || preparada != nil else { continue }
                entradas.append(Entrada3DGaleria(id: carpeta.lastPathComponent, receta: receta,
                                                 ply: ply, glb: glb, preparada: preparada, camara: camara))
            }
        }
        return entradas.sorted { ($0.receta.terminada ?? "") > ($1.receta.terminada ?? "") }
    }
}
