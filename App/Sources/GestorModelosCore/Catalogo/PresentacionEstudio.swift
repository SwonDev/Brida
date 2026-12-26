//
//  PresentacionEstudio.swift — modelos puros del Estudio
//
//  Perfiles iniciales, validación de parámetros y compatibilidad de LoRA. Sin
//  vistas y sin llamadas al backend: la plantilla instalada puede sobrescribir
//  estos valores, pero nunca se infiere un perfil por una coincidencia parcial
//  de nombre (FLUX.3 Klein base y destilado son perfiles distintos).
//

import Foundation

public struct PerfilEstudio: Sendable, Equatable {
    public let modelo: String
    public let variante: String?
    public let pasos: Int
    public let cfg: Double?
    public let sampler: String?
    public let scheduler: String?
    public let ancho: Int
    public let alto: Int
    public let usaNegativo: Bool
    /// Familia base para contrastar LoRAs; `nil` si no consta.
    public let baseModel: String?

    public init(modelo: String, variante: String? = nil, pasos: Int, cfg: Double?,
                sampler: String?, scheduler: String?, ancho: Int, alto: Int,
                usaNegativo: Bool, baseModel: String?) {
        self.modelo = modelo; self.variante = variante; self.pasos = pasos; self.cfg = cfg
        self.sampler = sampler; self.scheduler = scheduler; self.ancho = ancho; self.alto = alto
        self.usaNegativo = usaNegativo; self.baseModel = baseModel
    }
}

public enum CompatibilidadLoRA: String, Sendable, Equatable {
    case compatible, incompatible, sinConfirmar
}

public enum PresentacionEstudio {
    /// Perfiles iniciales. Orden estable: variantes antes que familias, para no
    /// devolver el perfil genérico por coincidencia.
    public static let perfiles: [PerfilEstudio] = [
        PerfilEstudio(modelo: "krea 2", variante: "turbo", pasos: 8, cfg: 1,
                      sampler: "Euler", scheduler: "simple", ancho: 1024, alto: 1024,
                      usaNegativo: false, baseModel: "krea2"),
        PerfilEstudio(modelo: "krea 2", variante: "raw", pasos: 52, cfg: nil,
                      sampler: nil, scheduler: nil, ancho: 1024, alto: 1024,
                      usaNegativo: false, baseModel: "krea2"),
        PerfilEstudio(modelo: "qwen image 2.1", variante: "turbo", pasos: 8, cfg: 1,
                      sampler: "Euler", scheduler: "ManualSigmas", ancho: 1024, alto: 1024,
                      usaNegativo: false, baseModel: "qwen"),
        PerfilEstudio(modelo: "qwen image 2.1", variante: nil, pasos: 25, cfg: 1,
                      sampler: "Euler", scheduler: "simple", ancho: 1024, alto: 1024,
                      usaNegativo: false, baseModel: "qwen"),
        PerfilEstudio(modelo: "flux.3 klein", variante: "destilado", pasos: 16, cfg: 1,
                      sampler: "Euler", scheduler: "simple", ancho: 1024, alto: 1024,
                      usaNegativo: false, baseModel: "flux3"),
        PerfilEstudio(modelo: "flux.3 klein", variante: "base", pasos: 50, cfg: 3.5,
                      sampler: "Euler", scheduler: "simple", ancho: 1024, alto: 1024,
                      usaNegativo: true, baseModel: "flux3"),
        PerfilEstudio(modelo: "h3 image", variante: nil, pasos: 6, cfg: 1,
                      sampler: nil, scheduler: nil, ancho: 2048, alto: 2048,
                      usaNegativo: false, baseModel: "h3-image"),
        PerfilEstudio(modelo: "sdxl", variante: nil, pasos: 20, cfg: 7,
                      sampler: "DPM++ 2M", scheduler: "Karras", ancho: 1024, alto: 1024,
                      usaNegativo: true, baseModel: "sdxl"),
        // Pony hereda el perfil SDXL de Spirit Pixel Studio; no es un estándar upstream.
        PerfilEstudio(modelo: "pony", variante: nil, pasos: 20, cfg: 7,
                      sampler: "DPM++ 2M", scheduler: "Karras", ancho: 1024, alto: 1024,
                      usaNegativo: true, baseModel: "sdxl"),
        PerfilEstudio(modelo: "illustrious", variante: nil, pasos: 25, cfg: 6,
                      sampler: "Euler Ancestral", scheduler: "normal", ancho: 1024, alto: 1024,
                      usaNegativo: true, baseModel: "sdxl"),
    ]

    /// Normaliza nombres con guiones, puntos y espacios sin perder la variante.
    public static func normalizar(_ texto: String) -> String {
        let permitidos = texto.lowercased().map { car -> Character in
            car == "-" || car == "_" || car == "." ? " " : car
        }
        return String(permitidos).split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    /// Perfil inicial de un modelo. Las variantes explícitas mandan; las
    /// familias ambiguas sin variante devuelven `nil` en vez de adivinar.
    public static func perfil(modelo: String) -> PerfilEstudio? {
        let nombre = normalizar(modelo)
        if nombre.isEmpty { return nil }
        for p in perfiles where p.variante != nil {
            let clave = normalizar("\(p.modelo) \(p.variante!)")
            if nombre == clave || nombre == "\(clave) image" { return p }
        }
        // Las variantes de FLUX.3 Klein requieren nombre explícito: no se infiere.
        if nombre.contains(normalizar("flux.3 klein")) { return nil }
        if nombre == normalizar("krea 2") { return perfiles[0] }
        if nombre == normalizar("qwen image 2.1") || nombre == normalizar("qwen 2.1") { return perfiles[3] }
        return perfiles.first {
            normalizar($0.modelo) == nombre || normalizar("\($0.modelo) image") == nombre
        }
    }

    /// Errores en español sobre los parámetros recibidos. Un valor ausente no
    /// es error: la plantilla instalada puede completarlo.
    public static func validar(_ parametros: ParametrosGeneracion, perfil: PerfilEstudio? = nil) -> [String] {
        var fallos: [String] = []
        if let pasos = parametros.pasos, !(1...200).contains(pasos) { fallos.append(TextosZona02e.t("core.presentacion-estudio.pasos-fuera-rango-1-200")) }
        if let cfg = parametros.cfg, (!cfg.isFinite || cfg < 0 || cfg > 30) {
            fallos.append(TextosZona02e.t("core.presentacion-estudio.cfg-fuera-rango-0-30"))
        }
        for (etiqueta, valor) in [(TextosZona02e.t("core.presentacion-estudio.ancho"), parametros.ancho), (TextosZona02e.t("barra.razonamiento.alto"), parametros.alto)] {
            if let valor, !(64...8192).contains(valor) { fallos.append(TextosZona02e.t("core.presentacion-estudio.fuera-rango-64-8192", etiqueta)) }
        }
        if let lote = parametros.lote, !(1...16).contains(lote) { fallos.append(TextosZona02e.t("core.presentacion-estudio.lote-fuera-rango-1-16")) }
        if let segundos = parametros.segundos, (!segundos.isFinite || segundos < 1 || segundos > 60) {
            fallos.append(TextosZona02e.t("core.presentacion-estudio.duracion-fuera-rango-1-60-s"))
        }
        if let fps = parametros.fps, !(1...120).contains(fps) { fallos.append(TextosZona02e.t("core.presentacion-estudio.fps-fuera-rango-1-120")) }
        if let fotogramas = parametros.fotogramas, !(1...124).contains(fotogramas) {
            fallos.append(TextosZona02e.t("core.presentacion-estudio.fotogramas-fuera-rango-1-124"))
        }
        if let denoise = parametros.denoise, (!denoise.isFinite || denoise < 0 || denoise > 1) {
            fallos.append(TextosZona02e.t("core.presentacion-estudio.denoise-fuera-rango-0-1"))
        }
        if let seed = parametros.seed, seed < 0 { fallos.append(TextosZona02e.t("core.presentacion-estudio.seed-no-puede-ser-negativa")) }
        if let perfil, let ancho = parametros.ancho, let alto = parametros.alto,
           ancho * alto > 16_777_216 {
            fallos.append(TextosZona02e.t("core.presentacion-estudio.resolucion-por-encima-limite-declarado-perfil", perfil.modelo))
        }
        return fallos
    }

    /// Una LoRA sin base confirmada no se aplica silenciosamente.
    public static func compatibilidad(_ lora: LoRAGenerar, con perfil: PerfilEstudio?) -> CompatibilidadLoRA {
        guard let base = lora.baseModel, !base.isEmpty, let familia = perfil?.baseModel, !familia.isEmpty else {
            return .sinConfirmar
        }
        let a = normalizar(base)
        let b = normalizar(familia)
        return a == b || a.contains(b) || b.contains(a) ? .compatible : .incompatible
    }

    /// Peso MODEL/CLIP válido solo en 0–2 (1,0 al añadir una LoRA).
    public static func pesoValido(_ peso: Double?) -> Bool {
        guard let peso, peso.isFinite else { return false }
        return (0...2).contains(peso)
    }
}
