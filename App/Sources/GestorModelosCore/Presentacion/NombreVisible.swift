//
//  NombreVisible.swift — nombre que se muestra y sus insignias
//
//  El nombre visible no es el identificador del repositorio: se quitan los
//  sufijos de formato y cuantización (`GGUF`, `Q4_K_M`, `4bit`), que pasan a
//  insignias, y las etiquetas de origen sin significado para el usuario
//  (`GSQ`, `RCO`), que solo quedan en la ayuda emergente. Las siglas con
//  significado se conservan en mayúsculas (`MT3`, `A3B`, `30B`), porque el
//  backend a veces las publica en minúsculas o capitalizadas (`Mt3`, `A3b`).
//

import Foundation
import Synchronization

public struct NombreVisible: Equatable, Sendable {
    /// Nombre legible, sin sufijos de formato ni de origen.
    public let nombre: String
    /// Formato, cuantización o escala que se muestran como insignia.
    public let insignias: [String]
    /// Identificador completo, para la ayuda emergente.
    public let completo: String

    public init(nombre: String, insignias: [String] = [], completo: String) {
        self.nombre = nombre
        self.insignias = insignias
        self.completo = completo
    }

    /// «Glimmer 1.5 · INT4»: para menús, donde no caben insignias y dos variantes no pueden leerse igual.
    public var conInsignias: String { ([nombre] + insignias).joined(separator: " · ") }

    /// Con alias propio el alias es el nombre; las insignias de formato y el identificador
    /// completo se conservan, porque distinguen variantes y siguen en la ayuda.
    public func conAlias(_ alias: String?) -> NombreVisible {
        guard let alias, !alias.isEmpty else { return self }
        return NombreVisible(nombre: alias, insignias: insignias, completo: completo)
    }
}

public extension NombreModelo {
    /// Título visible y ayuda emergente de un identificador de modelo. El título nunca es el id
    /// crudo; el id, sin espacios sobrantes, queda en la ayuda.
    static func etiqueta(_ id: String) -> (titulo: String, ayuda: String) {
        let ayuda = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return (presentable(ayuda), ayuda)
    }
}

public extension FavoritoBrida {
    /// Título que muestra un favorito. Los guardados antiguos llevan el id crudo como título; ese caso
    /// se humaniza al mostrarlo. Un título propio (Civitai, ya humanizado) se conserva tal cual.
    var tituloVisible: String {
        titulo == modeloId ? NombreModelo.presentable(modeloId) : titulo
    }
}

/// Nombres de los endpoints de Servidores. Dos endpoints con el mismo modelo y el mismo motor se
/// distinguen por sus insignias de precisión y, si aún chocan, por el puerto.
public enum NombreEndpoint {
    /// Nombre visible de cada endpoint, indexado por `EndpointServidor.id`.
    public static func nombres(_ endpoints: [EndpointServidor]) -> [String: String] {
        let filas = endpoints.map { endpoint -> (id: String, nombre: String, insignias: [String]) in
            let visible = NombreModelo.visible(endpoint.idModelo)
            return (endpoint.id, visible.nombre, NombreModelo.insigniasDePrecision(visible.insignias))
        }
        let base = NombreModelo.nombresDeFilas(filas)
        var conteo: [String: Int] = [:]
        for nombre in base.values { conteo[nombre, default: 0] += 1 }
        var resultado: [String: String] = [:]
        for endpoint in endpoints {
            let nombre = base[endpoint.id] ?? NombreModelo.presentable(endpoint.idModelo)
            resultado[endpoint.id] = (conteo[nombre] ?? 0) > 1 ? "\(nombre) · :\(endpoint.puerto)" : nombre
        }
        return resultado
    }
}

public extension NombreVisible {
    /// Nombre acotado a `maximo` caracteres, con «…» al final. El completo va al tooltip.
    func recortado(maximo: Int) -> String {
        guard nombre.count > maximo, maximo > 1 else { return nombre }
        return String(nombre.prefix(maximo - 1)) + "…"
    }
}

extension NombreModelo {
    /// Formatos, cuantizaciones y etiquetas técnicas que se muestran como insignia y no como nombre.
    static let etiquetasDeFormato: [String: String] = [
        "gguf": "GGUF", "mlx": "MLX", "safetensors": "safetensors", "onnx": "ONNX",
        "gptq": "GPTQ", "awq": "AWQ", "fp8": "FP8", "fp16": "FP16", "bf16": "BF16",
        "int4": "INT4", "int8": "INT8", "mxfp4": "MXFP4",
        "mxfp8": "MXFP8", "scaled": "scaled", "convrot": "convrot", "mtp": "MTP",
    ]

    /// Siglas con significado que conservan mayúsculas, también cuando el backend las publica
    /// en minúsculas («Mt3», «A3b»). Su guion lo decide `separadorEntre`, no el identificador.
    static let acronimosConservados: [String: String] = [
        "mt3": "MT3", "a3b": "A3B", "a14b": "A14B", "vl": "VL", "tts": "TTS", "t2v": "T2V", "i2v": "I2V", "ti2v": "TI2V",
        "asr": "ASR", "moe": "MoE", "lora": "LoRA", "vae": "VAE", "lm": "LM", "xl": "XL",
        "sd": "SD", "aio": "AIO", "mflux": "MFLUX",
    ]

    /// Siglas de familia que se unen a la palabra anterior con guion: «Hy-MT3», «Qwen3-VL».
    static let siglasConGuion: Set<String> = ["mt3", "vl", "moe"]

    /// Marcas con mayúsculas propias que no se deducen del identificador («minimax» → «MiniMax»,
    /// «ternary-bonsai» → «Ternary Bonsai», como se escribe en el catálogo y en Hugging Face).
    static let marcasConocidas: [String: String] = [
        "minimax": "MiniMax", "dreamshaper": "DreamShaper", "yue2": "YuE2",
        "embeddinggemma": "EmbeddingGemma", "sherryomni": "SherryOmni",
    ]

    /// Palabras pegadas que el identificador escribe juntas y el nombre separa: «flux3» → «Flux 3».
    static let partidasConocidas: [String: String] = [
        "flux3": "Flux 3", "krea2": "Krea 2", "music3": "Music 3", "qwen3tts": "Qwen3 TTS", "qwen3vl": "Qwen3-VL",
    ]

    /// «x4plus» lleva minúscula inicial en el catálogo, y capitalizarla la desfiguraría.
    static let conservadasTalCual: Set<String> = ["x4plus"]

    /// Precisión pegada en una palabra: «2bit» → «2 bits», y «oQ4e», la de oMLX, como la escribe su autor.
    static func precision(_ palabra: String) -> String? {
        let clave = palabra.lowercased()
        if clave.range(of: #"^\d{1,2}bits?$"#, options: .regularExpression) != nil {
            return "\(clave.prefix(while: \.isNumber)) bits"
        }
        guard clave.range(of: #"^oq\d+[a-z]?$"#, options: .regularExpression) != nil else { return nil }
        return "oQ" + clave.dropFirst(2)
    }

    /// En una línea, con letras, cifras y puntuación simple, y con un tope: el nombre de un modelo lo elige quien lo publica, y lo
    /// lee otro modelo.
    static func saneado(_ nombre: String) -> String {
        let puntuacion = " ._-+:/()[]@#&,%'~·".unicodeScalars, tope = 120
        var limpio = String.UnicodeScalarView()
        for escalar in nombre.unicodeScalars {
            // Como en Python, también los separadores de información.
            if escalar.properties.isWhitespace || ("\u{1C}"..."\u{1F}").contains(escalar) { limpio.append(" ") } else if puntuacion.contains(escalar) || esLetraOCifra(escalar) {
                limpio.append(escalar)
            }
        }
        let junto = limpio.split(separator: " ").map(String.init).joined(separator: " ")
        guard junto.unicodeScalars.count > tope else { return junto }
        return String(String.UnicodeScalarView(junto.unicodeScalars.prefix(tope - 1))) + "…"
    }

    private static func esLetraOCifra(_ escalar: Unicode.Scalar) -> Bool {
        switch escalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark, .spacingMark,
             .enclosingMark, .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }

    /// Nombre visible de un identificador o archivo, con sus insignias.
    /// Una lista pide el mismo nombre muchas veces —al pintar, filtrar y ordenar— y calcularlo pasa por varias
    /// expresiones regulares: se guarda.
    public static func visible(_ bruto: String) -> NombreVisible {
        let clave = IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva) + "\u{0}" + bruto
        if let guardado = visibles.withLock({ $0[clave] }) { return guardado }
        let nombre = calcularVisible(bruto)
        visibles.withLock { guardados in
            if guardados.count >= 4_096 { guardados.removeAll(keepingCapacity: true) }
            guardados[clave] = nombre
        }
        return nombre
    }

    private static let visibles = Mutex<[String: NombreVisible]>([:])

    private static func calcularVisible(_ bruto: String) -> NombreVisible {
        let completo = saneado(bruto)
        var texto = completo
        if let barra = texto.lastIndex(of: "/") {
            texto = String(texto[texto.index(after: barra)...])
        }
        var insignias: [String] = []
        func anotar(_ etiqueta: String) {
            if !insignias.contains(etiqueta) { insignias.append(etiqueta) }
        }
        let minusculas = texto.lowercased()
        if let extension_ = extensiones.first(where: { minusculas.hasSuffix($0) }) {
            let formato = String(extension_.dropFirst())
            if let etiqueta = etiquetasDeFormato[formato] { anotar(etiqueta) }
            texto = String(texto.dropLast(extension_.count))
        }
        // Un modelo repartido en varios archivos sigue siendo uno: «-00001-of-00002» es el trozo, no el nombre.
        if let trozo = texto.range(of: #"[-_ ]\d{5}[-_ ]of[-_ ]\d{5}$"#, options: [.regularExpression, .caseInsensitive]) {
            texto.removeSubrange(trozo)
        }

        let (sinEtiquetas, etiquetas) = separarEtiquetas(texto)
        texto = sinEtiquetas
        let trozos = trozosDelNombre(texto)
        var palabras: [String] = []
        var indice = 0
        while indice < trozos.count {
            let trozo = trozos[indice]
            let clave = trozo.lowercased()
            // «UD» (Unsloth Dynamic) solo es prefijo de una cuantización: se descarta del nombre.
            if clave == "ud", indice + 1 < trozos.count, esCuantizacionGguf(trozos[indice + 1]) {
                indice += 1
                continue
            }
            if let etiqueta = etiquetasDeFormato[clave] ?? precision(trozo) {
                anotar(etiqueta)
                indice += 1
                continue
            }
            // Cuantización de GGUF: «Q4», seguido de «K», «M», «0», «1», «S», «L» o «XL» («Q4_K_XL»).
            if esCuantizacionGguf(trozo) {
                var partes = [trozo]
                indice += 1
                while indice < trozos.count, esParteDeCuantizacion(trozos[indice]) {
                    partes.append(trozos[indice])
                    indice += 1
                }
                anotar(partes.joined(separator: "_").uppercased())
                continue
            }
            // Nombre fijo que el identificador separa: «ace step» → «ACE-Step».
            if clave == "ace", indice + 1 < trozos.count, trozos[indice + 1].lowercased() == "step" {
                palabras.append("ACE-Step")
                indice += 2
                continue
            }
            // «sin censura» es una descripción, no parte de la marca: se dice en el idioma de la persona.
            if clave == "sin", indice + 1 < trozos.count, trozos[indice + 1].lowercased() == "censura" {
                palabras.append("sin censura")
                indice += 2
                continue
            }
            palabras.append(trozo)
            indice += 1
        }

        // Etiquetas de origen de repositorio (`GSQ`, `RCO`) al final: fuera del nombre.
        while let ultima = palabras.last, esEtiquetaDeOrigen(ultima), palabras.count > 1 {
            palabras.removeLast()
        }

        etiquetas.forEach(anotar)
        var nombre = ""
        for (posicion, palabra) in palabras.enumerated() {
            if posicion > 0 {
                nombre += separadorEntre(anterior: palabras[posicion - 1], actual: palabra)
            }
            nombre += formatearPalabra(palabra)
        }
        return NombreVisible(nombre: nombre.isEmpty ? completo : nombre, insignias: insignias, completo: completo)
    }

    /// Un dato que el catálogo añade entre paréntesis: dónde corre, qué ve, su formato, su precisión o su
    /// contexto. Es la misma lista que `avisos._ETIQUETA` en el backend.
    private static let etiquetaEntreParentesis =
        #"^(local|visi[oó]n|(mlx|gguf)( lossless)?|(hf-)?safetensors|lossless|mtp|int\d{1,2}|b?fp?\d{1,2}|\d{1,2}[ -]?bits?|(ud-)?i?q\d[a-z0-9_]*|[\d.]+ ?bpw|\d+([.,]\d+)? ?[km])$"#

    /// Aparta los paréntesis que solo llevan datos del modelo: «Modelo 7B (local, visión, INT4, 512K)» →
    /// «Modelo 7B» con «INT4» y «512K». Los que el catálogo empieza por «local» son todos suyos, también con una
    /// técnica que no se conoce («ISTA GSQ-RCO»). Cualquier otro paréntesis es parte del nombre.
    static func separarEtiquetas(_ texto: String) -> (nombre: String, etiquetas: [String]) {
        var nombre = texto
        var etiquetas: [String] = []
        var desde = nombre.startIndex
        while let grupo = nombre.range(of: #"\s*\([^()]*\)"#, options: .regularExpression, range: desde..<nombre.endIndex) {
            let datos = nombre[grupo].trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let conocidas = datos.filter {
                $0.range(of: etiquetaEntreParentesis, options: [.regularExpression, .caseInsensitive]) != nil
            }
            let sonDelCatalogo = datos.count > 1 && datos[0].lowercased() == "local"
            guard !datos.isEmpty, sonDelCatalogo || conocidas.count == datos.count, grupo.lowerBound > nombre.startIndex else {
                desde = grupo.upperBound
                continue
            }
            etiquetas += conocidas.flatMap(etiquetasVisibles)
            let posicion = nombre.distance(from: nombre.startIndex, to: grupo.lowerBound)
            // «Sin censura» distingue al modelo, esté donde esté: se queda en el nombre.
            let distintivo = datos.first { sinCensura.contains($0.lowercased()) }.map { " " + $0 } ?? ""
            nombre.replaceSubrange(grupo, with: distintivo)
            desde = nombre.index(nombre.startIndex, offsetBy: posicion)
        }
        return (nombre, etiquetas)
    }

    /// Cómo se escribe una etiqueta. «local» y «visión» no se repiten: todo lo del Inventario es local y la
    /// modalidad ya dice si ve imágenes.
    private static func etiquetasVisibles(_ dato: String) -> [String] {
        let clave = dato.lowercased()
        if clave == "local" || clave.hasPrefix("visi") || clave.hasSuffix("safetensors") { return [] }
        // El contexto del nombre es el que tenía al darlo de alta; el que usa lo dicen su ficha y Perfiles.
        if clave.wholeMatch(of: #/\d+([.,]\d+)? ?[km]/#) != nil { return [] }
        if clave.hasSuffix(" lossless") { return [String(dato.prefix(while: { $0 != " " })).uppercased(), "lossless"] }
        if clave == "lossless" { return ["lossless"] }
        if clave.contains("bit") { return ["\(clave.prefix(while: \.isNumber)) bits"] }
        if clave.hasSuffix("bpw") { return [clave] }
        return [dato.uppercased()]
    }

    /// Lo que distingue a un modelo sin censura del original.
    private static let sinCensura: Set<String> = ["sin censura", "uncensored"]

    /// Una frase del servicio que nombra un modelo, sin los datos que el catálogo le añade entre paréntesis.
    public static func sinEtiquetas(_ frase: String) -> String {
        guard frase.contains("(") else { return frase }
        return separarEtiquetas(frase).nombre
    }

    /// Trozos de un nombre, separados por guion, guion bajo o espacio. El separador original no
    /// decide nada: el mismo modelo se escribe igual venga con guiones o con espacios.
    static func trozosDelNombre(_ texto: String) -> [String] {
        texto.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }).map(String.init)
    }

    /// Separador entre dos palabras del nombre. Solo las siglas de familia (`MT3`, `VL`, `MoE`) y
    /// un activo de tamaño seguido de `A3B` se unen con guion; el resto va con espacio.
    /// «Hy-MT3 30B-A3B», «Qwen3-VL 8B», «Wan2.2 T2V A14B», «Kokoro TTS», «Stable Diffusion XL Base».
    static func separadorEntre(anterior: String, actual: String) -> String {
        let siguiente = actual.lowercased()
        if siglasConGuion.contains(siguiente) { return "-" }
        let esActivo = siguiente.range(of: #"^a\d+b$"#, options: .regularExpression) != nil
        let esTamano = anterior.lowercased().range(of: #"^\d+(\.\d+)?b$"#, options: .regularExpression) != nil
        return esActivo && esTamano ? "-" : " "
    }

    /// Cómo se escribe cada palabra: siglas conservadas, marcas y partidas conocidas, variantes con
    /// mayúscula inicial («flash» → «Flash»), escala de parámetros («30b» → «30B»), versión `v3`
    /// (minúscula) y, en lo demás, mayúscula inicial sin tocar el resto («Qwen3.5», «DreamShaper»).
    static func formatearPalabra(_ palabra: String) -> String {
        let minusculas = palabra.lowercased()
        if sinCensura.contains(minusculas), palabra.contains(" ") { return TextosZona02e.t("core.nombre-visible.sin-censura") }
        if conservadasTalCual.contains(minusculas) { return palabra }
        if let sigla = acronimosConservados[minusculas] { return sigla }
        if let marca = marcasConocidas[minusculas] { return marca }
        if let partida = partidasConocidas[minusculas] { return partida }
        if palabrasDeVariante.contains(minusculas) {
            return palabra.prefix(1).uppercased() + String(palabra.dropFirst()).lowercased()
        }
        let minusculaFinal = palabra.last.map { "bkm".contains($0.lowercased()) } ?? false
        let escala = palabra.dropLast()
        if minusculaFinal, palabra.count >= 2, escala.contains(where: \.isNumber),
           escala.allSatisfy({ $0.isNumber || $0 == "." }) {
            return String(escala) + String(palabra.last!).uppercased()
        }
        if minusculas.range(of: #"^v\d+(\.\d+)*$"#, options: .regularExpression) != nil { return palabra }
        return capitalizarInicial(palabra)
    }

    /// Mayúscula en la primera letra si está en minúscula; el resto de la palabra no cambia.
    static func capitalizarInicial(_ palabra: String) -> String {
        guard let primera = palabra.first, primera.isLowercase, primera.isLetter else { return palabra }
        return primera.uppercased() + palabra.dropFirst()
    }

    /// Cuantización de GGUF: «Q» seguida solo de cifras («Q4», «Q8»).
    static func esCuantizacionGguf(_ palabra: String) -> Bool {
        let minusculas = palabra.lowercased()
        return minusculas.count >= 2 && minusculas.first == "q" && minusculas.dropFirst().allSatisfy(\.isNumber)
    }

    /// Parte de la cuantización que sigue a «Q4»: «K», «M», «S», «L», «0», «1» o «XL».
    static func esParteDeCuantizacion(_ palabra: String) -> Bool {
        ["k", "m", "s", "l", "0", "1", "xl"].contains(palabra.lowercased())
    }

    /// Etiqueta de origen sin significado para el usuario: solo mayúsculas de 2 a 5 letras
    /// sin cifras y que no sean una sigla conservada.
    static func esEtiquetaDeOrigen(_ palabra: String) -> Bool {
        guard (2...5).contains(palabra.count), palabra.allSatisfy({ $0.isLetter && $0.isUppercase }) else { return false }
        return acronimosConservados[palabra.lowercased()] == nil && etiquetasDeFormato[palabra.lowercased()] == nil
    }
}

extension NombreModelo {
    /// Insignias de precisión (cuantización y bits): las únicas que separan dos variantes de un mismo
    /// modelo («INT4» frente a «INT8», «4 bits», «Q4_K_XL»). Las de técnica u origen (`convrot`, `scaled`,
    /// GGUF, MLX, safetensors) no distinguen una variante y se descartan. Sin repetidos, en orden.
    public static func insigniasDePrecision(_ insignias: [String]) -> [String] {
        var resultado: [String] = []
        for insignia in insignias where !resultado.contains(insignia) {
            let esPrecision = precisionFija.contains(insignia)
                || insignia.range(of: #"^(Q\d+(_[0-9A-Z]+)*|oQ\d+[a-z]?|\d+ bits)$"#, options: .regularExpression) != nil
            if esPrecision { resultado.append(insignia) }
        }
        return resultado
    }

    static let precisionFija: Set<String> = [
        "INT4", "INT8", "FP8", "FP16", "BF16", "4 bits", "8 bits", "MXFP4", "MXFP8", "GPTQ", "AWQ",
    ]

    /// Nombre que muestra cada fila (id → nombre). Si dos filas comparten nombre visible, sus insignias
    /// las separan: «Qwen2.5 0.5B Instruct · 4 bits» frente a «Qwen2.5 0.5B Instruct». Sin repetidos, el
    /// nombre no cambia. Lo usan Perfiles e Inicio, para que las dos listas coincidan.
    public static func nombresDeFilas(_ filas: [(id: String, nombre: String, insignias: [String])]) -> [String: String] {
        var conteo: [String: Int] = [:]
        for fila in filas { conteo[fila.nombre, default: 0] += 1 }
        var nombres: [String: String] = [:]
        for fila in filas {
            let repetido = (conteo[fila.nombre] ?? 0) > 1
            nombres[fila.id] = repetido && !fila.insignias.isEmpty
                ? "\(fila.nombre) · \(fila.insignias.joined(separator: " · "))"
                : fila.nombre
        }
        return nombres
    }
}
