//
//  IdentidadRecomendados.swift — qué repo de Hugging Face es un modelo instalado
//
//  Los candidatos de Recomendados son repos de Hugging Face (`org/nombre`).
//  Un modelo instalado solo se empareja con ellos cuando su identidad es
//  fiable:
//  - el backend publica su procedencia (`procedencia.fuente == huggingface`
//    con `procedencia.repo`), que es el caso de los checkpoints de ComfyUI;
//  - el id lleva el prefijo `hf:` (`hf:org/nombre@revisión`);
//  - el id tiene exactamente la forma `org/nombre`.
//  Nunca se empareja por el último componente del nombre: `inkling-2-mini`
//  o `Qwen3-8B` pueden existir en varias organizaciones y eso sería
//  inventar un repo. Sin identidad fiable devuelve `nil` y la interfaz lo dice.
//

import Foundation

public enum IdentidadModeloRecomendados {
    private static let extensionesDePeso: Set<String> = [
        "safetensors", "gguf", "ckpt", "pt", "pth", "bin", "onnx", "mlmodel", "npz", "ply", "splat",
    ]
    /// Carpetas de recursos locales: `checkpoints/nombre` no es un repo aunque tenga una barra.
    private static let carpetasDeRecurso: Set<String> = [
        "checkpoints", "loras", "vae", "diffusion_models", "text_encoders", "audio_encoders",
        "upscale_models", "controlnet", "clip", "clip_vision", "unet", "embeddings",
        "huggingface", "civitai",
    ]

    /// Clave de comparación: los repos de Hugging Face no distinguen mayúsculas.
    public static func clave(_ repo: String) -> String {
        repo.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// El modelo de un repo, sin quién lo publica ni con qué precisión: «mlx-community/M-7B-4bit» y «org/M-7B-GGUF» son el
    /// mismo. Vale también para el nombre de uno instalado, que no siempre dice de qué repo vino.
    public static func modelo(_ repoONombre: String) -> String {
        NombreModelo.visible(repoONombre).nombre.lowercased()
    }

    /// Repo de un id de inventario, servicio o modelo; `nil` si el id no lo dice.
    public static func repo(deId id: String) -> String? {
        var texto = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if texto.hasPrefix("hf:") {
            texto = String(texto.dropFirst(3))
            if let arroba = texto.firstIndex(of: "@") { texto = String(texto[..<arroba]) }
        }
        return tieneFormaDeRepo(texto) ? texto : nil
    }

    /// Repo de un recurso local del backend: su procedencia de Hugging Face y,
    /// si no la trae, su id cuando es de la forma `hf:` o `org/nombre`.
    /// Civitai y los recursos sin origen no tienen repo: `nil`.
    public static func repo(de recurso: RecursoGenerar) -> String? {
        if let procedencia = recurso.procedencia {
            if procedencia.fuente?.lowercased() == "huggingface",
               let repo = procedencia.repo?.trimmingCharacters(in: .whitespacesAndNewlines),
               tieneFormaDeRepo(repo) {
                return repo
            }
            if let fuente = procedencia.fuente?.lowercased(), fuente != "huggingface" { return nil }
        }
        return repo(deId: recurso.id)
    }

    /// `org/nombre` con caracteres de repo; sin rutas, extensiones de pesos ni carpetas de recursos.
    static func tieneFormaDeRepo(_ texto: String) -> Bool {
        let partes = texto.split(separator: "/", omittingEmptySubsequences: false)
        guard partes.count == 2, partes.allSatisfy({ !$0.isEmpty }) else { return false }
        let permitidos = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard partes.allSatisfy({ $0.unicodeScalars.allSatisfy(permitidos.contains) }) else { return false }
        if carpetasDeRecurso.contains(partes[0].lowercased()) { return false }
        if partes[1].contains("."), let sufijo = partes[1].split(separator: ".").last,
           extensionesDePeso.contains(sufijo.lowercased()) {
            return false
        }
        return true
    }
}
