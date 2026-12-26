//
//  LogoProveedor.swift — resolución tolerante de los logotipos empaquetados
//
//  No usa `Bundle.module`: en un executable target esa accessor hace
//  fatalError si el bundle de recursos no está donde SwiftPM lo espera.
//  Aquí se intentan las rutas reales del bundle de la app y se devuelve nil
//  si no hay logo, para que la vista caiga a un monograma o SF Symbol sin romperse.
//
//  Solo marcas oficiales verificadas (lobe-icons MIT, web oficial, repositorio del
//  proyecto u organización real). Nunca se usan avatares personales de GitHub o
//  Hugging Face; los elementos sin logo de marca se declaran explícitamente en
//  `sinLogoDeMarca`.
//

import AppKit
import GestorModelosCore
import Foundation

/// Estilo de placa coherente (esquinas rectas según DESIGN.md) para logos
/// opacos o con trazos oscuros que necesitan contraste en modo oscuro.
enum EstiloPlacaLogo: Equatable, Sendable {
    case ninguna
    case neutra
    case clara
    /// Marca de color demasiado oscura para un fondo oscuro: placa clara solo ahí.
    case claraEnOscuro
    /// Marca de color demasiado clara para un fondo claro: placa oscura solo ahí.
    case oscuraEnClaro
    case oscura

    /// La placa que toca dibujar con el aspecto en pantalla.
    func visible(oscuro: Bool) -> EstiloPlacaLogo {
        switch self {
        case .claraEnOscuro: oscuro ? .clara : .ninguna
        case .oscuraEnClaro: oscuro ? .ninguna : .oscura
        case .ninguna, .neutra, .clara, .oscura: self
        }
    }
}

enum LogoProveedor {
    /// Organización, fabricante o motor reconocible → archivo PNG sin extensión.
    /// Solo se enumeran marcas oficiales empaquetadas (≤ 256 px).
    static let archivosOficiales: [String] = [
        // Proveedores y familias base
        "ai2", "alibaba", "apple", "arcee", "baidu", "bfl", "bytedance", "civitai",
        "claude", "cohere", "comfyui", "deepseek", "doubao", "fireworks", "gemini",
        "gemma", "google", "huggingface", "hunyuan", "ibm", "internlm", "kimi",
        "kling", "liquid", "luma", "meta", "microsoft", "minimax", "mistral",
        "nvidia", "openai", "openrouter", "perplexity", "qwen", "sensenova",
        "stability", "stepfun", "tencent", "together", "yi", "zhipu",
        // Fabricantes y familias ampliados
        "acestep", "alephalpha", "antgroup", "atomicchat", "baai", "convai",
        "edge0", "gigachat", "hexgrad", "higurashi", "krafton",
        "krea", "map", "paddlepaddle", "prismml", "rvc", "sevren", "speridlabs",
        "thinkingmachines", "xinntao",
        // Motores de inferencia
        "fastvideo", "llamacpp", "magnitude", "megakernel", "mflux", "mlx",
        "mlxserve", "mtplx", "neywa", "ollama", "omlx", "rapidmlx", "sdcpp",
        "splash", "strata", "vllm",
    ]

    /// Alias heredados de la API que ya usaban las vistas y las pruebas.
    static var nombres: [String] { archivosOficiales }

    /// Lista negra de nombres de archivo de avatares personales rechazados.
    /// Ninguno de estos archivos puede existir en `Resources/Logos/`.
    static let avataresPersonalesRechazados: Set<String> = [
        "lykon", "qwegn", "seedvc",
    ]

    /// Tooltip para los elementos sin logo oficial publicado que usan glifo neutro de modalidad.
    static var tooltipSinLogoOficial: String { TextosZona02d.t("logo.sin-logo") }
    /// Elementos sin logo de marca oficial verificado. Se muestran con un glifo neutro de modalidad
    /// de `IconoBrida`, nunca con monograma ni avatar.
    static let sinLogoDeMarca: [(elemento: String, motivo: String)] = [
        ("seed-vc", "Repositorio personal Plachtaa/seed-vc sin logo ni web de marca; glifo neutro de voz."),
        ("qwegn", "Organización qwegnai con identicon por defecto en GitHub y sin logotipo en el repo; glifo neutro de texto."),
        ("trellis-silicon", "Adaptación comunitaria de TRELLIS para Apple Silicon sin logo propio; glifo neutro de 3D."),
        ("sculta", "Programa sin logo de marca verificado en el árbol; glifo neutro de 3D."),
        ("ccore", "Recomendado ccore/CCORE-Web-Coder-4B sin marca publicada; glifo neutro de texto."),
        ("lmstudio", "Servidor LM Studio externo sin logo de marca verificado en el árbol; glifo neutro de texto."),
        ("bionic", "Nombre de la app de LM Studio en el Mac, sin logo de marca propio; glifo neutro de texto."),
        ("sushi", "Motor de texto sin logo de marca verificado en el árbol; glifo neutro de texto."),
        ("uzu", "Motor de texto sin logo de marca verificado en el árbol; glifo neutro de texto."),
        ("nanoattention", "Proyecto sin logo de marca verificado en el árbol; glifo neutro de texto."),
        ("llama-blood", "Proyecto sin logo de marca verificado en el árbol; glifo neutro de texto."),
        ("transformers", "Biblioteca sin logo propio distinto del de su editor; glifo neutro de texto."),
        ("acemusic", "Modelo de música sin logo de marca verificado en el árbol; glifo neutro de música."),
        ("magenta-rt", "Proyecto sin logo de marca verificado en el árbol; glifo neutro de música."),
        ("parakeet-mlx", "Adaptación comunitaria de Parakeet para MLX sin logo propio; glifo neutro de voz."),
        ("rifemetal", "Adaptación comunitaria de Practical-RIFE para Metal sin logo de marca verificado en el árbol; glifo neutro de vídeo."),
        ("dreamshaper", "DreamShaper y Lykon no tienen logotipo de marca publicado distinto de una ilustración de portada; glifo neutro de imagen."),
        ("lykon", "Cuenta de Hugging Face sin logotipo de marca publicado; glifo neutro de imagen."),
    ]

    /// Motores sin logo de marca verificado (clave normalizada): usan glifo neutro de modalidad.
    static let motoresSinLogoDeMarca: Set<String> = [
        "seedvc", "qwegn", "lmstudio", "bionic", "trellissilicon", "rifemetal", "sculta",
        "sushi", "uzu", "nanoattention", "transformers", "acemusic", "magentart", "parakeetmlx", "llamablood",
    ]

    /// Glifo neutro de modalidad del sistema de iconos de Brida para un motor sin logo oficial.
    static func glifoSinLogoDeMarca(paraMotor motor: String) -> IconoBrida? {
        switch normalizar(motor) {
        case "seedvc", "parakeetmlx": return .generarVoz
        case "acemusic", "magentart": return .generarMusica
        case "qwegn", "lmstudio", "bionic", "sushi", "uzu", "nanoattention", "transformers", "llamablood": return .modalidadTexto
        case "trellissilicon", "sculta": return .generar3D
        case "rifemetal": return .generarVideo
        default: return nil
        }
    }

    /// Glifo neutro de modalidad del sistema de iconos de Brida para un identificador sin logo oficial.
    static func glifoSinLogoDeMarca(para identificador: String) -> IconoBrida? {
        let id = identificador.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return nil }
        let segmentos = id.split(whereSeparator: { $0 == "/" || $0 == ":" }).map(String.init)
            .filter { !NombreModelo.segmentosDeOrigen.contains(NombreModelo.normalizarSegmento($0)) }
        if let primera = segmentos.first {
            switch normalizar(primera) {
            case "seedvc": return .generarVoz
            case "qwegn", "qwegnai", "ccore": return .modalidadTexto
            case "lykon", "dreamshaper", "dreamshaperxl": return .generarImagen
            default: break
            }
        }
        for segmento in segmentos {
            let normalizado = normalizar(segmento)
            if normalizado == "seedvc" { return .generarVoz }
            if normalizado == "qwegn" || normalizado == "qwegnai" || normalizado == "ccore" {
                return .modalidadTexto
            }
            if normalizado.hasPrefix("dreamshaper") || normalizado == "lykon" { return .generarImagen }
            for token in tokensCompletos(segmento) {
                if token == "qwegn" || token == "ccore" { return .modalidadTexto }
                if token.hasPrefix("dreamshaper") || token == "lykon" { return .generarImagen }
            }
        }
        return nil
    }

    /// Organizaciones formales (primer segmento `org/modelo`), en minúsculas sin signos.
    /// Prioridad 1: manda sobre tokens del nombre del modelo.
    static let organizacionesPorPrefijo: [String: String] = [
        // Proveedores base
        "qwen": "qwen", "alibaba": "alibaba", "tongyimai": "alibaba",
        "deepseek": "deepseek", "deepseekai": "deepseek",
        "meta": "meta", "metaai": "meta", "metallama": "meta", "metamodels": "meta", "facebook": "meta",
        "mistral": "mistral", "mistralai": "mistral",
        "google": "google", "huggingface": "huggingface",
        "tencent": "tencent", "tencentarc": "tencent",
        "sensenova": "sensenova", "sensetime": "sensenova",
        "anthropic": "claude", "claude": "claude",
        "stability": "stability", "stabilityai": "stability",
        "comfyui": "comfyui", "comfyorg": "comfyui",
        "civitai": "civitai", "nvidia": "nvidia",
        "bytedance": "bytedance", "doubao": "doubao",
        "minimax": "minimax", "microsoft": "microsoft",
        "cohere": "cohere", "cohereforai": "cohere",
        "ai2": "ai2", "allenai": "ai2",
        "zhipu": "zhipu", "zhipuai": "zhipu", "thudm": "zhipu",
        "01ai": "yi", "yi": "yi", "internlm": "internlm",
        "moonshot": "kimi", "moonshotai": "kimi", "kimi": "kimi",
        "stepfun": "stepfun", "stepfunai": "stepfun",
        "arcee": "arcee", "arceeai": "arcee",
        "perplexity": "perplexity", "perplexityai": "perplexity",
        "baidu": "baidu", "kling": "kling", "luma": "luma",
        "openrouter": "openrouter", "together": "together", "togethercomputer": "together",
        "fireworks": "fireworks", "fireworksai": "fireworks",
        "openai": "openai", "apple": "apple", "ibm": "ibm", "ibmgranite": "ibm",
        "liquid": "liquid", "liquidai": "liquid",
        "bfl": "bfl", "blackforestlabs": "bfl",
        // Fabricantes y organizaciones
        "thinkingmachines": "thinkingmachines", "thinkingmachineslab": "thinkingmachines",
        "osaurusai": "thinkingmachines", "istadaslab": "thinkingmachines", "lucebox": "thinkingmachines",
        "speridlabs": "speridlabs",
        "hexgrad": "hexgrad",
        "krea": "krea", "kreaai": "krea",
        "convai": "convai", "convaiinnovations": "convai",
        "prismml": "prismml", "prismmleng": "prismml",
        "acestep": "acestep",
        "multimodalartprojection": "map",
        "higurashi": "higurashi", "higurashiai": "higurashi",
        "xinntao": "xinntao",
        "paddlepaddle": "paddlepaddle",
        "baai": "baai",
        "antgroup": "antgroup", "inclusionai": "antgroup",
        "edge0": "edge0",
        "krafton": "krafton",
        "atomicchat": "atomicchat", "atomicbotai": "atomicchat",
        "aisage": "gigachat", "sber": "gigachat", "salutedevelopers": "gigachat",
        "rapidmlx": "rapidmlx",
        "sevren": "sevren", "sevrenai": "sevren",
        "alephalpha": "alephalpha",
        "rvc": "rvc", "rvcproject": "rvc",
    ]

    /// Familias y marcas inequívocas por token completo (o bigrama de tokens).
    /// No incluye palabras sueltas ambiguas como `map`, `edge`, `ace` o `ling`.
    static let familiasPorToken: [String: String] = [
        // Proveedores y familias base
        "qwen": "qwen", "alibaba": "alibaba", "deepseek": "deepseek",
        "meta": "meta", "metaai": "meta", "llama": "meta", "muse": "meta",
        "mistral": "mistral", "mistralai": "mistral", "voxtral": "mistral",
        "google": "google", "gemini": "gemini", "gemma": "gemma",
        "embeddinggemma": "gemma", "egemma": "gemma",
        "huggingface": "huggingface",
        "tencent": "tencent", "tencentarc": "tencent", "hunyuan": "hunyuan",
        "hy": "tencent", "hy4": "tencent", "hymt": "tencent", "hymt3": "tencent",
        "pixal3d": "tencent", "pixal": "tencent",
        "sensenova": "sensenova", "sensetime": "sensenova",
        "claude": "claude", "anthropic": "claude",
        "stability": "stability", "stabilityai": "stability",
        "comfyui": "comfyui", "comfyorg": "comfyui",
        "civitai": "civitai", "nvidia": "nvidia", "nemotron": "nvidia",
        "bytedance": "bytedance", "doubao": "doubao",
        "minimax": "minimax", "microsoft": "microsoft", "phi": "microsoft",
        "cohere": "cohere", "ai2": "ai2", "allenai": "ai2",
        "zhipu": "zhipu", "chatglm": "zhipu", "glm": "zhipu",
        "yi": "yi", "internlm": "internlm", "kimi": "kimi", "moonshot": "kimi",
        "moonshotai": "kimi", "stepfun": "stepfun", "arcee": "arcee",
        "perplexity": "perplexity", "baidu": "baidu", "ernie": "baidu",
        "kling": "kling", "luma": "luma", "openrouter": "openrouter",
        "together": "together", "fireworks": "fireworks",
        "openai": "openai", "gpt": "openai", "chatgpt": "openai", "whisper": "openai",
        "apple": "apple", "ibm": "ibm", "granite": "ibm",
        "liquid": "liquid", "liquidai": "liquid", "lfm": "liquid",
        "bfl": "bfl", "blackforestlabs": "bfl", "flux": "bfl",
        "wan": "alibaba", "wanx": "alibaba", "zimage": "alibaba", "tongyimai": "alibaba",
        // Fabricantes y familias (tokens completos e inequívocos)
        "thinkingmachines": "thinkingmachines", "thinkingmachineslab": "thinkingmachines",
        "inkling": "thinkingmachines",
        "speridlabs": "speridlabs", "idol": "speridlabs", "idolsdk": "speridlabs",
        "hexgrad": "hexgrad", "kokoro": "hexgrad",
        "krea": "krea", "kreaai": "krea",
        "convai": "convai", "convaiinnovations": "convai", "laya": "convai",
        "layamlx": "convai",
        "prismml": "prismml", "prismmleng": "prismml", "bonsai": "prismml",
        "ternarybonsai": "prismml", "llamacppprism": "prismml",
        "acestep": "acestep",
        "multimodalartprojection": "map", "yue": "map",
        "higurashi": "higurashi", "higurashiai": "higurashi", "haru": "higurashi",
        "harumlx": "higurashi",
        "xinntao": "xinntao", "realesrgan": "xinntao",
        "paddlepaddle": "paddlepaddle", "paddleocr": "paddlepaddle",
        "baai": "baai", "bge": "baai",
        "antgroup": "antgroup", "inclusionai": "antgroup",
        "edge0": "edge0",
        "krafton": "krafton", "raon": "krafton",
        "atomicchat": "atomicchat", "atomicbotai": "atomicchat",
        "gigachat": "gigachat", "aisage": "gigachat", "salutedevelopers": "gigachat",
        "sevren": "sevren", "sevrenai": "sevren", "embla": "sevren",
        "alephalpha": "alephalpha", "kolibri": "alephalpha",
        "rvc": "rvc", "rvcproject": "rvc",
    ]

    /// Alias de compatibilidad con pruebas previas.
    static var organizaciones: [String: String] { familiasPorToken }

    /// Motores de inferencia (`NombreModelo.motoresConocidos`) → archivo PNG oficial.
    /// Separado de `organizacionesPorPrefijo` para que un prefijo de empaquetador como
    /// `mlx-community/...` nunca secuestre el logo del fabricante del modelo.
    static let motores: [String: String] = [
        "llamacpp": "llamacpp", "ggml": "llamacpp", "ggmlorg": "llamacpp",
        "whispercpp": "llamacpp",
        "llamacppsherry": "llamacpp",
        "llamacppprism": "prismml",
        "omlx": "omlx",
        "mlx": "mlx", "mlexplore": "mlx", "mlxlm": "mlx",   // mlx-lm es el servidor oficial de ml-explore
        "mlxserve": "mlxserve",
        "mflux": "mflux", "mfluxcommunity": "mflux",
        "neywa": "neywa", "neywalabs": "neywa", "mlxaudio": "neywa", "mlxvlm": "neywa", "mlxvlmembed": "neywa",
        "comfyui": "comfyui",
        "ollama": "ollama",
        "vllm": "vllm", "vllmmlx": "vllm",
        "idolsdk": "speridlabs",
        "egemma": "gemma",
        "harumlx": "higurashi",
        "acestep": "acestep",
        "atomic": "atomicchat",
        "fastvideo": "fastvideo", "haoailab": "fastvideo",
        "magnitude": "magnitude", "magnitudedev": "magnitude",
        "megakernel": "megakernel",
        "yue": "map",
        "mtplx": "mtplx",
        "strata": "strata",
        "sdcpp": "sdcpp",
        "rapidmlx": "rapidmlx",
        "splash": "splash", "incoai": "splash",
        "layamlx": "convai",
        "rvc": "rvc", "rvcproject": "rvc",
    ]

    /// Marcas de una sola tinta sobre fondo transparente. Se dibujan como
    /// plantilla (`isTemplate = true`) y toman el color del texto en claro y oscuro.
    /// Incluye `kimi` y `yi` para que se vean con contraste completo en modo claro.
    static let monocromos: Set<String> = [
        "openai", "apple", "ibm", "liquid", "bfl",
        "baai", "krea", "ollama", "prismml",
        "kimi", "yi", "llamacpp", "alephalpha",
    ]

    /// Logos opacos (sin canal alfa) o con fondo oscuro propio que van sobre
    /// una placa neutra coherente con esquinas rectas (DESIGN.md).
    static let placaNeutra: Set<String> = [
        "acestep", "convai", "edge0", "gigachat", "hexgrad", "higurashi",
        "magnitude", "map", "mflux", "mlxserve", "neywa", "speridlabs", "splash",
    ]

    /// Logos con trazos oscuros o fondo blanco que requieren placa clara fija
    /// para conservar el contraste en modo oscuro.
    static let placaClara: Set<String> = [
        "fastvideo", "megakernel", "mlx", "sdcpp",
    ]

    /// Marcas de una tinta de color que no llega a 3:1 sobre el fondo oscuro.
    static let placaClaraEnOscuro: Set<String> = [
        "baidu", "fireworks", "paddlepaddle", "qwen", "tencent",
    ]

    /// Marcas tan claras que se borran sobre el fondo claro: no llegan a 2:1, o son un trazo muy fino (gemma).
    static let placaOscuraEnClaro: Set<String> = ["comfyui", "gemma", "openrouter", "sevren"]

    /// Estilo de placa para un archivo de logo ya resuelto.
    static func placa(paraArchivo archivo: String?) -> EstiloPlacaLogo {
        guard let archivo else { return .ninguna }
        if placaClara.contains(archivo) { return .clara }
        if placaNeutra.contains(archivo) { return .neutra }
        if placaClaraEnOscuro.contains(archivo) { return .claraEnOscuro }
        if placaOscuraEnClaro.contains(archivo) { return .oscuraEnClaro }
        return .ninguna
    }

    /// Lista de comprobación de organizaciones y fabricantes con logo oficial verificado.
    static let checklist: [(organizacion: String, logo: String?)] = [
        ("Qwen", "qwen.png"),
        ("Meta · Llama", "meta.png"),
        ("Google · Gemini · Gemma", "google.png"),
        ("Mistral AI · Voxtral", "mistral.png"),
        ("DeepSeek", "deepseek.png"),
        ("Hugging Face", "huggingface.png"),
        ("Tencent · Hunyuan · Pixal3D", "tencent.png"),
        ("SenseNova", "sensenova.png"),
        ("Anthropic · Claude", "claude.png"),
        ("Stability AI", "stability.png"),
        ("ComfyUI", "comfyui.png"),
        ("Civitai", "civitai.png"),
        ("NVIDIA", "nvidia.png"),
        ("ByteDance · Doubao", "bytedance.png"),
        ("MiniMax", "minimax.png"),
        ("Microsoft · Phi", "microsoft.png"),
        ("Cohere", "cohere.png"),
        ("Ai2 · AllenAI", "ai2.png"),
        ("Zhipu · GLM", "zhipu.png"),
        ("01.AI · Yi", "yi.png"),
        ("InternLM", "internlm.png"),
        ("Moonshot · Kimi", "kimi.png"),
        ("StepFun", "stepfun.png"),
        ("Arcee AI", "arcee.png"),
        ("Perplexity", "perplexity.png"),
        ("Baidu · ERNIE", "baidu.png"),
        ("Kling", "kling.png"),
        ("Luma AI", "luma.png"),
        ("OpenRouter", "openrouter.png"),
        ("Together AI", "together.png"),
        ("OpenAI · GPT · Whisper", "openai.png"),
        ("Apple", "apple.png"),
        ("IBM · Granite", "ibm.png"),
        ("Liquid AI · LFM", "liquid.png"),
        ("Black Forest Labs · FLUX", "bfl.png"),
        ("Alibaba · Wan · Z-Image", "alibaba.png"),
        ("Thinking Machines Lab · Inkling", "thinkingmachines.png"),
        ("Sperid Labs · IDOL", "speridlabs.png"),
        ("hexgrad · Kokoro", "hexgrad.png"),
        ("Krea AI", "krea.png"),
        ("Convai Innovations · Laya", "convai.png"),
        ("PrismML · Bonsai", "prismml.png"),
        ("ACE-Step", "acestep.png"),
        ("Multimodal Art Projection · YuE", "map.png"),
        ("Higurashi AI · Haru", "higurashi.png"),
        ("Real-ESRGAN", "xinntao.png"),
        ("PaddlePaddle · PaddleOCR", "paddlepaddle.png"),
        ("BAAI · BGE", "baai.png"),
        ("Ant Group · InclusionAI", "antgroup.png"),
        ("Edge0", "edge0.png"),
        ("KRAFTON · Raon", "krafton.png"),
        ("AtomicChat · Atomic", "atomicchat.png"),
        ("Salute Developers · GigaChat", "gigachat.png"),
        ("Sevren AI · Embla", "sevren.png"),
        ("Aleph Alpha · Kolibri", "alephalpha.png"),
        ("RVC Project", "rvc.png"),
    ]

    /// Organizaciones/proyectos conocidos sin logo de marca oficial (caen a monograma).
    static var monograma: [(organizacion: String, motivo: String)] {
        sinLogoDeMarca.map { ($0.elemento, $0.motivo) }
    }

    /// Archivo de logo oficial para un motor de `NombreModelo.motoresConocidos`.
    static func archivo(paraMotor motor: String) -> String? {
        let clave = normalizar(motor)
        guard !clave.isEmpty, !motoresSinLogoDeMarca.contains(clave) else { return nil }
        return motores[clave] ?? organizacionesPorPrefijo[clave]
    }

    /// Logo oficial empaquetado para un motor de inferencia, o nil si no tiene logo de marca.
    static func imagen(paraMotor motor: String) -> NSImage? {
        archivo(paraMotor: motor).flatMap { imagen(nombre: $0) }
    }

    /// Archivo de logo oficial para una organización o identificador de modelo
    /// (`Qwen/Qwen3.8-27B`, `deepseek-ai/...`, `sevren-ai/Embla1-4bit`), o nil.
    ///
    /// Prioridad:
    /// 1. Organización formal (`org/modelo`), excluyendo segmentos de origen/empaquetado.
    /// 2. Bigramas de tokens completos (`ace_step`, `z_image`, `aleph_alpha`).
    /// 3. Token completo exacto (y prefijo alfabético solo cuando el token lleva dígito de versión,
    ///    como `qwen3` → `qwen` o `embla1` → `embla`, nunca para palabras ambiguas como `edge0`).
    static func archivo(para identificador: String) -> String? {
        let id = identificador.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return nil }
        let segmentos = id.split(whereSeparator: { $0 == "/" || $0 == ":" }).map(String.init)
            .filter { !NombreModelo.segmentosDeOrigen.contains(NombreModelo.normalizarSegmento($0)) }

        // Prioridad 1: organización formal `org/modelo`.
        if let primera = segmentos.first, id.contains("/") {
            if let archivo = organizacionesPorPrefijo[normalizar(primera)] { return archivo }
        }

        // Prioridad 2: bigramas de tokens completos en todos los segmentos.
        for segmento in segmentos {
            let tokens = tokensCompletos(segmento)
            if tokens.count >= 2 {
                for indice in 0..<(tokens.count - 1) {
                    let bigrama = tokens[indice] + tokens[indice + 1]
                    if let archivo = familiasPorToken[bigrama] { return archivo }
                }
            }
        }

        // Prioridad 3: tokens completos en orden de aparición; si el token lleva dígito
        // de versión (`flux1`, `qwen3`, `krea2`, `embla1`, `yue2`), se acepta su raíz
        // alfabética si está registrada como familia inequívoca.
        for segmento in segmentos {
            for token in tokensCompletos(segmento) {
                if let archivo = familiasPorToken[token] { return archivo }
                let soloLetras = String(token.prefix { $0.isLetter })
                if !soloLetras.isEmpty, soloLetras != token,
                   let archivo = familiasPorToken[soloLetras] {
                    return archivo
                }
            }
        }
        return nil
    }

    /// Logo del modelo (nombre o id) si existe empaquetado; nil → monograma.
    static func imagen(para identificador: String) -> NSImage? {
        archivo(para: identificador).flatMap { imagen(nombre: $0) }
    }

    /// Dónde están los logotipos. Las pruebas no corren dentro de la app y ponen aquí el paquete que los lleva.
    static var recursos = Bundle.main

    /// Resuelve un logo en un bundle cualquiera; inyectable para pruebas.
    static func url(nombre: String, en bundle: Bundle = recursos) -> URL? {
        let seguro = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        guard archivosOficiales.contains(seguro) else { return nil }
        return bundle.url(forResource: seguro, withExtension: "png", subdirectory: "Logos")
            ?? bundle.url(forResource: seguro, withExtension: "png")
            ?? bundle.resourceURL?
                .appendingPathComponent("GestorModelos_GestorModelos.bundle", isDirectory: true)
                .appendingPathComponent("Contents/Resources/\(seguro).png")
            ?? bundle.resourceURL?
                .appendingPathComponent("GestorModelos_GestorModelos.bundle", isDirectory: true)
                .appendingPathComponent("\(seguro).png")
    }

    /// Imágenes ya leídas del disco: plegar la barra o recomponer una lista no
    /// vuelve a leer el archivo (ni lo deja sin logo si la lectura falla un instante).
    private static var cache: [String: NSImage] = [:]

    /// Logo oficial de la organización o `nil` si no hay uno empaquetado.
    static func imagen(nombre: String) -> NSImage? {
        let clave = nombre.lowercased().filter { $0.isLetter || $0.isNumber }
        if let guardada = cache[clave] { return guardada }
        guard let url = url(nombre: clave), let imagen = NSImage(contentsOf: url) else { return nil }
        // Las marcas de una tinta se pintan con el color del texto (ver `monocromos`).
        imagen.isTemplate = monocromos.contains(clave)
        cache[clave] = imagen
        return imagen
    }

    // MARK: - Normalización

    /// Minúsculas sin signos, para casar `Qwen` con `qwen` y `Qwen-AI` con `qwenai`.
    static func normalizar(_ texto: String) -> String {
        texto.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Tokens alfanuméricos completos separados por cualquier signo (`-`, `_`, `.`, espacio...).
    private static func tokensCompletos(_ id: String) -> [String] {
        var resultado: [String] = []
        var actual = ""
        for caracter in id {
            if caracter.isLetter || caracter.isNumber {
                actual.append(caracter)
            } else if !actual.isEmpty {
                resultado.append(actual)
                actual = ""
            }
        }
        if !actual.isEmpty { resultado.append(actual) }
        return resultado
    }
}
