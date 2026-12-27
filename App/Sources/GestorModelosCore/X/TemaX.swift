//
//  TemaX.swift — de qué trata una publicación guardada
//
//  La lista es cerrada: el modelo local elige uno de estos temas y, mientras no hay ninguno encendido,
//  lo deducen las palabras de la publicación. En disco va el identificador, nunca su nombre traducido.
//

import Foundation

public enum TemaX: String, Codable, CaseIterable, Sendable {
    case texto, codigo, rust, agentes, imagen, video, voz, musica
    case tresD = "3d"
    case motores, entrenamiento, otros

    public var titulo: String { TextosZona02e.t("x.tema.\(rawValue)") }

    /// Lo que delata cada tema en español, inglés y chino. Las palabras se comparan enteras y sin tildes;
    /// las chinas, que no llevan espacios, donde aparezcan.
    private static let palabras: [(tema: TemaX, terminos: [String])] = [
        (.video, ["video", "videos", "text-to-video", "image-to-video", "t2v", "i2v", "wan", "ltx", "hunyuanvideo", "fps", "视频"]),
        (.imagen, ["imagen", "imagenes", "image", "images", "text-to-image", "flux", "sdxl", "comfyui", "inpainting", "krea", "ideogram", "upscaler", "图像", "图片", "绘画"]),
        (.musica, ["musica", "music", "song", "songs", "cancion", "canciones", "suno", "音乐", "歌曲"]),
        (.voz, ["voz", "voces", "voice", "voices", "speech", "tts", "asr", "whisper", "transcripcion", "transcription", "audio", "语音", "声音"]),
        (.tresD, ["3d", "mesh", "malla", "splat", "splats", "gaussian", "trellis", "三维"]),
        (.entrenamiento, ["entrenar", "entrenamiento", "training", "finetune", "finetuning", "fine-tuning", "fine-tune", "dataset", "datasets", "qlora", "dpo", "grpo", "训练", "微调"]),
        (.agentes, ["agente", "agentes", "agent", "agents", "agentic", "mcp", "tool-calling", "computer-use", "智能体"]),
        (.rust, ["rust", "rustc", "cargo", "crate", "crates", "crates.io", "gpui", "tokio", "borrow-checker", "wgpu", "tauri"]),
        (.codigo, ["codigo", "code", "coding", "coder", "programar", "programacion", "ide", "swe-bench", "代码", "编程"]),
        (.motores, ["mlx", "llama.cpp", "ollama", "vllm", "metal", "inferencia", "inference", "tok/s", "tokens/s", "quantization", "cuantizacion", "speculative", "motor", "engine", "推理", "引擎", "量化"]),
        (.texto, ["llm", "llms", "chat", "reasoning", "razonamiento", "instruct", "gguf", "qwen", "gemma", "llama", "mistral", "deepseek", "context", "contexto", "大模型", "推理模型"]),
    ]

    /// El tema con más palabras propias en el texto; a igualdad, el más concreto, que va antes en la lista.
    public static func deducir(_ texto: String) -> TemaX {
        let limpio = TextoAjenoX.comparable(texto)
        let sueltas = Set(limpio.split { !($0.isLetter || $0.isNumber || "-./".contains($0)) }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-./")) })
        var mejor: (tema: TemaX, veces: Int) = (.otros, 0)
        for (tema, terminos) in palabras {
            let veces = terminos.count { termino in
                termino.unicodeScalars.contains { $0.value > 0x2E80 } ? limpio.contains(termino) : sueltas.contains(termino)
            }
            if veces > mejor.veces { mejor = (tema, veces) }
        }
        return mejor.tema
    }
}

/// Lectura de lo que escribió otra persona: siempre como texto, nunca como instrucción.
public enum TextoAjenoX {
    /// Minúsculas y sin tildes, para comparar.
    static func comparable(_ texto: String) -> String {
        texto.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Solo letras y cifras: «Qwen4 35B-A3B» y «qwen4_35b_a3b» son el mismo nombre.
    public static func clave(_ nombre: String) -> String {
        String(comparable(nombre).filter { $0.isLetter || $0.isNumber })
    }

    /// Una línea sin saltos, sin caracteres de control ni de formato (los que cambian el sentido de lectura o no se ven).
    static func limpio(_ texto: String) -> String {
        let visibles = texto.unicodeScalars.map { escalar -> Character in
            switch escalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate: " "
            default: Character(escalar)
            }
        }
        return String(visibles).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func recortado(_ texto: String, _ maximo: Int) -> String {
        guard texto.count > maximo else { return texto }
        let corte = texto.prefix(maximo - 1)
        let entera = corte.lastIndex(of: " ").map { corte[..<$0] } ?? corte
        return entera + "…"
    }

    /// Las frases de un texto, tal como están escritas.
    static func frases(_ texto: String) -> [String] {
        var salida: [String] = []
        texto.enumerateSubstrings(in: texto.startIndex..., options: [.byParagraphs]) { parrafo, _, _, _ in
            guard let parrafo else { return }
            var inicio = parrafo.startIndex
            var actual = parrafo.startIndex
            while actual < parrafo.endIndex {
                let siguiente = parrafo.index(after: actual)
                let cierra = "。！？".contains(parrafo[actual])
                    || (".!?".contains(parrafo[actual]) && siguiente < parrafo.endIndex && parrafo[siguiente].isWhitespace)
                if cierra {
                    salida.append(String(parrafo[inicio..<siguiente]))
                    inicio = siguiente
                }
                actual = siguiente
            }
            salida.append(String(parrafo[inicio...]))
        }
        return salida.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}
