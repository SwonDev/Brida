//
//  CarpetasCivitai.swift — a qué carpeta va cada tipo de artefacto
//
//  Los diez tipos de Civitai se traducen a las carpetas de ComfyUI que ya usa
//  el backend. Es una proyección pura: no decide la ruta real —esa la fija el
//  plan— sino la carpeta esperada por tipo, para que el plan pueda explicarla y
//  la prueba tenga un valor por tipo.
//

import Foundation

public enum TipoArtefactoCivitai: String, CaseIterable, Sendable, Identifiable {
    case checkpoint = "Checkpoint"
    case locon = "LoCon"
    case lora = "LoRA"
    case dora = "DoRA"
    case vae = "VAE"
    case textualInversion = "TextualInversion"
    case controlnet = "ControlNet"
    case upscaler = "Upscaler"
    case hypernetwork = "Hypernetwork"
    case motionModule = "MotionModule"

    public var id: String { rawValue }

    /// Carpeta de ComfyUI, tal como la nombra el backend.
    public var carpeta: String {
        switch self {
        case .checkpoint: return "checkpoints"
        case .lora, .locon, .dora: return "loras"
        case .vae: return "vae"
        case .textualInversion: return "embeddings"
        case .controlnet: return "controlnet"
        case .upscaler: return "upscale_models"
        case .hypernetwork: return "hypernetworks"
        case .motionModule: return "animatediff_models"
        }
    }

    /// Modalidad que declara el tipo; el motor lo decide el plan, no el nombre.
    public var modalidad: String {
        self == .motionModule ? "video" : "imagen"
    }

    /// Nombre legible para la interfaz.
    public var titulo: String {
        switch self {
        case .textualInversion: return "Embedding"
        default: return rawValue
        }
    }

    /// Lee el tipo declarado por `explorar` sin deducirlo del nombre del
    /// archivo. Un valor desconocido devuelve `nil` en lugar de caer en
    /// «checkpoints».
    public static func desde(_ valor: String?) -> TipoArtefactoCivitai? {
        let limpio = valor?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !limpio.isEmpty else { return nil }
        switch limpio {
        case "checkpoint", "checkpoints": return .checkpoint
        case "lora", "loras": return .lora
        case "locon": return .locon
        case "dora": return .dora
        case "vae": return .vae
        case "textualinversion", "textual_inversion", "embedding", "embeddings":
            return .textualInversion
        case "controlnet": return .controlnet
        case "upscaler", "upscale": return .upscaler
        case "hypernetwork", "hypernetworks": return .hypernetwork
        case "motionmodule", "motion_module", "animatediff": return .motionModule
        default: return nil
        }
    }
}

public enum CarpetasCivitai {
    /// Carpeta relativa a la raíz de pesos de imagen: `<raíz>/<carpeta>/<base>`,
    /// sin base cuando el modelo no la declara.
    public static func carpeta(raiz: String, tipo: TipoArtefactoCivitai, base: String?) -> String {
        let limpia = base?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let componentes = [raiz, tipo.carpeta] + (limpia.isEmpty ? [] : [limpia])
        return componentes.joined(separator: "/")
    }

    /// Tipo que corresponde a una carpeta de destino: sirve para explicar un
    /// plan real sin fiarse del nombre del archivo.
    public static func tipo(deCarpeta carpeta: String?) -> TipoArtefactoCivitai? {
        guard let carpeta else { return nil }
        let ultima = (carpeta as NSString).standardizingPath.split(separator: "/").last.map(String.init)
        guard let ultima else { return nil }
        return TipoArtefactoCivitai.allCases.first { $0.carpeta == ultima }
    }
}
