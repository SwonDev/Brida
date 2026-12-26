//
//  NombreModelo.swift — nombre presentable de un modelo y de su fabricante
//
//  La tarjeta muestra un nombre legible, no el archivo ni la ruta del repositorio:
//  `org/Modelo-4bit` → «Modelo 4bit», `pesos.safetensors` → «pesos». El identificador
//  completo queda para la ayuda emergente. Sin reglas de nombre fijas por modelo.
//

import Foundation
import os

public enum NombreModelo {
    /// Extensiones de archivo de pesos que no forman parte del nombre visible.
    public static let extensiones = [".safetensors", ".gguf", ".mlpackage", ".onnx", ".pth", ".pt", ".bin"]

    /// Organizaciones genéricas de redistribución: no identifican al fabricante del modelo.
    static let organizacionesGenericas: Set<String> = [
        "mlx-community", "lmstudio-community", "unsloth", "bartowski", "thebloke", "huggingface",
    ]

    /// Nombre legible de un identificador o archivo. Delega en `visible` (`NombreVisible.swift`), la única
    /// fuente de nombres: sin organización, sin extensión ni sufijos de formato, con siglas y guiones propios.
    public static func presentable(_ bruto: String) -> String {
        visible(bruto).nombre
    }

    /// Segmentos de ruta o de prefijo que indican dónde está el archivo, no quién lo hizo.
    /// Escritos sin signos (ver `normalizar`): «diffusion_models» es «diffusionmodels».
    public static let segmentosDeOrigen: Set<String> = [
        "huggingface", "hf", "diffusionmodels", "textencoders", "checkpoints", "loras", "lora",
        "vae", "unet", "models", "transformers", "gguf", "mlx", "hub",
    ]

    /// Minúsculas sin signos, como en `LogoProveedor`.
    public static func normalizarSegmento(_ texto: String) -> String {
        texto.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Monograma de dos letras para un modelo sin logo empaquetado: las del nombre que se lee al lado («ace step 1.5» →
    /// «AS», «Haru 4B» → «HA»); sin nombre, las del fabricante. Nil solo si no hay ninguna palabra útil.
    public static func monograma(id: String, nombre: String?) -> String? {
        if nombre == nil, let fabricante = iniciales(de: id) { return fabricante }
        return inicialesDeFamilia(visible(nombre ?? id).nombre) ?? iniciales(de: id)
    }

    private static func inicialesDeFamilia(_ base: String) -> String? {
        var familia: [String] = []
        for palabra in palabrasDeMarca(base) {
            // Solo las letras iniciales de cada palabra («Krea2» → «Krea»); la familia acaba en la primera cifra.
            let letras = String(palabra.prefix { $0.isLetter })
            guard !letras.isEmpty else { break }
            familia.append(letras)
            if letras.count != palabra.count { break }
        }
        if familia.count >= 2 {
            return familia.prefix(2).compactMap { $0.first }.map(String.init).joined().uppercased()
        }
        if let unica = familia.first, unica.count >= 2 { return String(unica.prefix(2)).uppercased() }
        return nil
    }

    /// Palabras que marcan una variante de un modelo, además de las que llevan cifras.
    static let palabrasDeVariante: Set<String> = [
        "uncensored", "instruct", "flash", "next", "mini", "xl", "base", "turbo", "chat", "thinking",
    ]

    /// Insignia de versión o variante del nombre visible: «Hy4 Flash» → «Hy4 · Flash»,
    /// «Inkling 2 Mini Instruct» → «2 · Mini · Instruct». Distingue modelos de un mismo
    /// fabricante, que comparten logo. Nil si el nombre no trae cifras ni variantes.
    public static func insignia(nombre: String) -> String? {
        let marcas = nombre.split(separator: " ").map(String.init).filter { palabra in
            palabra.contains(where: \.isNumber) || palabrasDeVariante.contains(palabra.lowercased())
        }
        return marcas.isEmpty ? nil : marcas.joined(separator: " · ")
    }

    /// Única tabla de nombres de motor, escritos como los escribe su autor. La usan Inventario, Servicios, el historial, el
    /// Estudio, Plan3D y las etiquetas de accesibilidad, siempre por `motorPresentable`. Los del registro del servicio
    /// (`motores.json`) se comprueban con `scripts/guarda-motores.py`.
    public static var motoresConocidos: [String: String] { [
        "omlx": "oMLX",
        "mtplx": "MTPLX",
        "mlx-serve": "MLX-Serve",
        "llamacpp": "llama.cpp",
        "qwegn": "Qwegn",
        "strata": "Strata",
        "sd-cpp": "stable-diffusion.cpp",
        "mlx-vlm": "MLX-VLM",
        "vllm-mlx": "vllm-mlx",
        "rapid-mlx": "Rapid-MLX",
        "sushi": "Sushi",
        "llama-blood": "llama.blood",
        "uzu": "uzu",
        "atomic": "Atomic Engine",
        "ollama": "Ollama",
        "splash": "Splash",
        "megakernel": "megakernel-zoo",
        "comfyui": "ComfyUI",
        "mflux": "MFLUX",
        "fastvideo": "FastVideo",
        "mlx-audio": "MLX-Audio",
        "acestep": "ACE-Step",
        "acemusic": "ACE Music",
        "yue": "YuE",
        "magenta-rt": "Magenta RealTime",
        "idol-sdk": "Idol",
        "trellis-silicon": "TRELLIS-Silicon",
        "sculta": "Sculta",
        "whisper-cpp": "whisper.cpp",
        "parakeet-mlx": "Parakeet MLX",
        "haru-mlx": "Haru",
        "seed-vc": "Seed-VC",
        "rvc": "RVC",
        "egemma": "EmbeddingGemma",
        "mlx-vlm-embed": "MLX-VLM Embed",
        "laya-mlx": "Laya",
        "magnitude": "Magnitude",
        "llamacpp-prism": "llama.cpp (PrismML)",
        "llamacpp-sherry": "llama.cpp (SherryOmni)",
        "nanoattention": "nanoattention",
        "transformers": "Transformers",
        // Los que el servicio nombra sin tenerlos en su registro.
        "llama.cpp": "llama.cpp", "mlx": "MLX", "mlx-lm": "MLX-LM", "vllm": "vLLM", "rifemetal": "RifeMetal",
        "lmstudio": lmStudioExterno, "bionic": lmStudioExterno,
    ] }

    /// La tabla de un idioma, hecha una vez: se consulta por cada modelo y cada fila, y montarla cuesta más que buscar en ella.
    private static func motores(_ locale: Locale) -> [String: String] {
        guardados.withLock { guardados in
            if let tabla = guardados[locale.identifier] { return tabla }
            let tabla = motoresConocidos
            guardados[locale.identifier] = tabla
            return tabla
        }
    }

    private static let guardados = OSAllocatedUnfairLock<[String: [String: String]]>(initialState: [:])

    private static var lmStudioExterno: String {
        TextosBrida.texto("motores.nombre.lmstudio", respaldo: "LM Studio (externo)")
    }

    /// Siglas que se escriben en mayúsculas al humanizar un identificador de motor desconocido.
    static let siglasMotor: Set<String> = ["MLX", "GGUF", "TTS", "LLM", "LM", "VL"]

    /// Nombre legible de un motor fuera de la tabla: separa por `-` y `_`, pone mayúscula
    /// inicial en cada palabra y respeta las siglas conocidas («motor-mlx» → «Motor MLX»).
    static func humanizarMotor(_ id: String) -> String {
        let palabras = id.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        guard !palabras.isEmpty else { return id }
        return palabras.map { palabra -> String in
            if siglasMotor.contains(palabra.uppercased()) { return palabra.uppercased() }
            return palabra.prefix(1).uppercased() + String(palabra.dropFirst())
        }.joined(separator: " ")
    }

    /// Nombre presentable de un motor de inferencia: «omlx» → «oMLX», «llamacpp» → «llama.cpp».
    /// Un motor fuera de la tabla nunca se muestra con su id crudo: se humaniza (`humanizarMotor`).
    public static func motorPresentable(_ bruto: String?) -> String? {
        guard let bruto = bruto?.trimmingCharacters(in: .whitespacesAndNewlines), !bruto.isEmpty else { return nil }
        let clave = bruto.lowercased()
        if clave == VozDelMac.motorId {
            return TextosBrida.texto("voz.mac.nombre", respaldo: "Voz del Mac")
        }
        return motores(IdiomaApp.localeActiva)[clave] ?? humanizarMotor(bruto)
    }

    /// Sustituye cada identificador conocido de motor que aparece como palabra completa en
    /// `texto` por su nombre presentable. Las claves más largas van primero («mlx-serve»
    /// antes que «mlx») y los límites de palabra dejan intactos «haru-mlx» o «mlx-community/…».
    public static func textoConMotores(_ texto: String) -> String {
        // Cada identificador es una expresión que hay que compilar: solo las de los que están en el texto.
        motoresConocidos
            .filter { texto.range(of: $0.key, options: .caseInsensitive) != nil }
            .sorted { a, b in a.key.count != b.key.count ? a.key.count > b.key.count : a.key < b.key }
            .reduce(texto) { acumulado, par in
                let patron = "(?<![\\w.-])" + NSRegularExpression.escapedPattern(for: par.key) + "(?![\\w.-])"
                return acumulado.replacingOccurrences(
                    of: patron, with: NSRegularExpression.escapedTemplate(for: par.value),
                    options: [.regularExpression, .caseInsensitive])
            }
    }

    /// Organización del identificador `org/modelo`, o nil si no la tiene.
    public static func organizacion(_ identificador: String) -> String? {
        let partes = identificador.split(separator: "/").map(String.init)
        // El primer segmento que no es origen de descarga («huggingface/», «diffusion_models/»).
        // Solo los segmentos de carpeta cuentan: el último es el modelo, no el fabricante.
        guard partes.count >= 2, let primera = partes.dropLast().first(where: {
            !segmentosDeOrigen.contains(normalizarSegmento($0)) && !$0.isEmpty && !$0.contains(" ")
        }) else { return nil }
        return primera
    }

    /// Iniciales del fabricante para el monograma: «OsaurusAI» → «OA», «Qwen» → «QW».
    /// Nil si la organización es genérica (no dice quién hizo el modelo) o no hay organización.
    public static func iniciales(de identificador: String) -> String? {
        guard let org = organizacion(identificador),
              !organizacionesGenericas.contains(org.lowercased()) else { return nil }
        let palabras = palabrasDeMarca(org)
        let letras: String
        if palabras.count >= 2 {
            letras = palabras.prefix(2).compactMap { $0.first }.map(String.init).joined()
        } else if let unica = palabras.first {
            letras = String(unica.prefix(2))
        } else {
            return nil
        }
        return letras.uppercased()
    }

    /// Separa una marca por guiones, puntos y cambios de mayúscula a minúscula («OsaurusAI» → Osaurus, AI).
    static func palabrasDeMarca(_ texto: String) -> [String] {
        var palabras: [String] = []
        var actual = ""
        var anterior: Character?
        for caracter in texto {
            let separador = !(caracter.isLetter || caracter.isNumber)
            let cambio = anterior.map { $0.isLowercase && caracter.isUppercase } ?? false
            if separador {
                if !actual.isEmpty { palabras.append(actual); actual = "" }
            } else {
                if cambio, !actual.isEmpty { palabras.append(actual); actual = "" }
                actual.append(caracter)
            }
            anterior = caracter
        }
        if !actual.isEmpty { palabras.append(actual) }
        return palabras
    }
}
