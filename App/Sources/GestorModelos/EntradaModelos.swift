//
//  EntradaModelos.swift — clasificador puro de lo que se suelta o se pega
//
//  Recibe lo que se suelta sobre la ventana (enlace o archivo) o se pega con
//  ⌘V y devuelve un destino validado — enlace https de Hugging Face o de
//  Civitai, archivo local soportado o carpeta MLX — o un error con motivo.
//  Es puro y determinista: nada se copia, se mueve ni se ejecuta.
//

import Foundation

/// Destino validado de una entrada (enum puro, sin efectos).
nonisolated
enum DestinoEntradaModelos: Equatable, Sendable {
    case hfURL(URL)
    case civitaiURL(URL)
    case archivoLocal(URL)
    case carpetaMLX(URL)
}

/// Motivo por el que una entrada se rechaza. `motivo` es el texto visible.
nonisolated
enum ErrorEntradaModelos: Error, Equatable, Sendable, CustomStringConvertible {
    case vacio
    case longitudExcedida
    case esquemaNoPermitido(String)
    case hostNoPermitido(String)
    case urlInvalida(String)
    case rutaInvalida
    case rutaNoExiste
    case tipoNoPermitido(String)
    case faltaConfigJSON
    case faltaPesos
    case symlinkFueraDeRuta(String)

    var motivo: String {
        switch self {
        case .vacio:
            return TextosZona02a.t("zona02a.entradamodelosswift.001")
        case .longitudExcedida:
            return TextosZona02a.t("zona02a.entradamodelosswift.002")
        case .esquemaNoPermitido(let esquema):
            return TextosZona02a.t("zona02a.entradamodelosswift.003", String(describing: (esquema)))
        case .hostNoPermitido(let host):
            return TextosZona02a.t("zona02a.entradamodelosswift.004", String(describing: (host)))
        case .urlInvalida(let motivo):
            return TextosZona02a.t("zona02a.entradamodelosswift.005", String(describing: (motivo)))
        case .rutaInvalida:
            return TextosZona02a.t("zona02a.entradamodelosswift.006")
        case .rutaNoExiste:
            return TextosZona02a.t("zona02a.entradamodelosswift.007")
        case .tipoNoPermitido(let tipo):
            return TextosZona02a.t("zona02a.entradamodelosswift.008", String(describing: (tipo)))
        case .faltaConfigJSON:
            return TextosZona02a.t("zona02a.entradamodelosswift.009")
        case .faltaPesos:
            return TextosZona02a.t("zona02a.entradamodelosswift.010")
        case .symlinkFueraDeRuta(let enlace):
            return TextosZona02a.t("zona02a.entradamodelosswift.011", String(describing: (enlace)))
        }
    }

    var description: String { motivo }
}

/// Clasificador puro de entradas «Soltar o pegar modelos». Sin efectos, sin
/// estado, sin red: toda entrada devuelve un Result.
nonisolated
enum EntradaModelos {
    /// Longitud máxima de la entrada, en caracteres.
    static let longitudMaxima = 4096

    /// Hosts permitidos, en minúsculas.
    static let hostsPermitidos: Set<String> = ["huggingface.co", "civitai.com"]

    /// Extensiones de pesos admitidas en archivos y carpetas MLX.
    static let extensionesPesos: Set<String> = ["gguf", "safetensors"]

    /// Clasifica la entrada. Nunca lanza: toda entrada devuelve un Result.
    static func analizar(_ texto: String, fileManager: FileManager = .default) -> Result<DestinoEntradaModelos, ErrorEntradaModelos> {
        let recortado = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recortado.isEmpty else { return .failure(.vacio) }
        guard recortado.count <= longitudMaxima else { return .failure(.longitudExcedida) }

        // Branches en este orden: URL (con «://»), esquema-like y ruta.
        if recortado.contains("://") {
            return analizarURL(recortado, fileManager: fileManager)
        }
        if let colon = recortado.firstIndex(of: ":") {
            let prefijo = recortado[..<colon]
            if !prefijo.isEmpty, prefijo.allSatisfy(esCaracterEsquema) {
                return .failure(.esquemaNoPermitido(String(prefijo)))
            }
        }
        return analizarRuta(recortado, fileManager: fileManager)
    }

    // MARK: - URLs https de Hugging Face y Civitai

    static func analizarURL(_ texto: String, fileManager: FileManager = .default) -> Result<DestinoEntradaModelos, ErrorEntradaModelos> {
        guard let url = URL(string: texto), let esquema = url.scheme?.lowercased() else {
            return .failure(.urlInvalida(TextosZona02a.t("zona02a.entradamodelosswift.012")))
        }

        // URL de archivo local (sin host): se reinterpreta como ruta.
        if esquema == "file" {
            guard url.host == nil else {
                return .failure(.hostNoPermitido(url.host ?? ""))
            }
            return analizarRuta(url.path, fileManager: fileManager)
        }

        guard esquema == "https" else {
            return .failure(.esquemaNoPermitido(esquema))
        }

        let host = url.host?.lowercased() ?? ""
        guard !host.isEmpty else {
            return .failure(.urlInvalida(TextosZona02a.t("zona02a.entradamodelosswift.019")))
        }
        if let puerto = url.port, puerto != 443 {
            return .failure(.urlInvalida(TextosZona02a.t("zona02a.entradamodelosswift.013", String(describing: (puerto)))))
        }
        // Los repositorios HF y los ids de Civitai nunca contienen «@».
        if texto.contains("@") {
            return .failure(.urlInvalida(TextosZona02a.t("zona02a.entradamodelosswift.014")))
        }
        if let query = url.query, !query.isEmpty {
            return .failure(.urlInvalida(TextosZona02a.t("zona02a.entradamodelosswift.015")))
        }
        if url.fragment != nil {
            return .failure(.urlInvalida(TextosZona02a.t("zona02a.entradamodelosswift.020")))
        }

        guard hostsPermitidos.contains(host) else {
            return .failure(.hostNoPermitido(host))
        }

        let segmentos = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)

        if host == "huggingface.co" {
            guard segmentos.count >= 2 else {
                return .failure(.urlInvalida(TextosZona02a.t("zona02a.entradamodelosswift.021")))
            }
            for segmento in segmentos {
                if segmento.isEmpty || segmento == "." || segmento == ".." {
                    return .failure(.urlInvalida(TextosZona02a.t("zona02a.entradamodelosswift.016")))
                }
            }
            // Hugging Face no acepta ids exactos con el segmento "models": el
            // repo es org/nombre (o org/nombre-extra); los segmentos solo se
            // verifican por su validez, no por la forma exacta.
            return .success(.hfURL(url))
        }

        // Solo queda civitai.com (el host fue validado arriba).
        if host == "civitai.com" {
            guard segmentos.count == 2, segmentos[0] == "models" else {
                return .failure(.urlInvalida(TextosZona02a.t("zona02a.entradamodelosswift.022")))
            }
            let id = segmentos[1]
            guard !id.isEmpty, id.allSatisfy(\.isNumber) else {
                return .failure(.urlInvalida(TextosZona02a.t("zona02a.entradamodelosswift.017")))
            }
            return .success(.civitaiURL(url))
        }

        return .failure(.hostNoPermitido(host))
    }

    // MARK: - Rutas locales

    static func analizarRuta(_ texto: String, fileManager: FileManager) -> Result<DestinoEntradaModelos, ErrorEntradaModelos> {
        guard texto.hasPrefix("/") else {
            // El host sin esquema (p. ej. «huggingface.co/repo») no es una ruta.
            return .failure(.rutaInvalida)
        }
        guard !texto.contains("\0") else { return .failure(.rutaInvalida) }

        let url = URL(fileURLWithPath: texto).standardizedFileURL
        let canonical = url.resolvingSymlinksInPath()

        var esCarpeta: ObjCBool = false
        guard fileManager.fileExists(atPath: canonical.path, isDirectory: &esCarpeta) else {
            return .failure(.rutaNoExiste)
        }

        if esCarpeta.boolValue {
            return analizarCarpetaMLX(canonical, fileManager: fileManager)
        }

        // La extensión se lee de la ruta que escribió el usuario: un objetivo
        // de enlace simbólico puede ser un blob sin extensión (p. ej. un
        // archivo de Hugging Face), pero la intención de importarlo se dice
        // con el nombre de la ruta visible. La presencia real se comprueba
        // sobre la ruta resuelta.
        let ext = url.pathExtension.lowercased()
        guard extensionesPesos.contains(ext) else {
            let tipo = ext.isEmpty ? TextosZona02a.t("zona02a.entradamodelosswift.018") : "." + ext
            return .failure(.tipoNoPermitido(tipo))
        }
        return .success(.archivoLocal(canonical))
    }

    // MARK: - Carpetas MLX (config.json + pesos)

    static func analizarCarpetaMLX(_ carpeta: URL, fileManager: FileManager) -> Result<DestinoEntradaModelos, ErrorEntradaModelos> {
        let carpetaCanonica = carpeta.resolvingSymlinksInPath()
        let raiz = carpetaCanonica.path

        // config.json: existe y resuelve dentro de la carpeta.
        let configURL = carpetaCanonica.appendingPathComponent("config.json")
        let configCanonica = configURL.resolvingSymlinksInPath()
        var esCarpeta: ObjCBool = false
        guard fileManager.fileExists(atPath: configCanonica.path, isDirectory: &esCarpeta) else {
            return .failure(.faltaConfigJSON)
        }
        guard !esCarpeta.boolValue else { return .failure(.faltaConfigJSON) }
        guard configCanonica.path.hasPrefix(raiz + "/") else {
            return .failure(.symlinkFueraDeRuta("config.json"))
        }

        let contenido: [String]
        do {
            contenido = try fileManager.contentsOfDirectory(atPath: carpetaCanonica.path)
        } catch {
            return .failure(.faltaConfigJSON)
        }

        var pesos = 0
        for nombre in contenido {
            let ext = (nombre as NSString).pathExtension.lowercased()
            guard extensionesPesos.contains(ext) else { continue }
            let pesoURL = carpetaCanonica.appendingPathComponent(nombre)
            let pesoCanonico = pesoURL.resolvingSymlinksInPath()
            guard pesoCanonico.path.hasPrefix(raiz + "/") else {
                return .failure(.symlinkFueraDeRuta(nombre))
            }
            var esCarpetaPeso: ObjCBool = false
            guard fileManager.fileExists(atPath: pesoCanonico.path, isDirectory: &esCarpetaPeso),
                  !esCarpetaPeso.boolValue else { continue }
            pesos += 1
        }
        guard pesos > 0 else { return .failure(.faltaPesos) }
        return .success(.carpetaMLX(carpetaCanonica))
    }

    // MARK: - Utilidades

    /// Caracteres válidos en un esquema (sin corchetes ni índices).
    static func esCaracterEsquema(_ caracter: Character) -> Bool {
        caracter.isLetter || caracter.isNumber || caracter == "+" || caracter == "-" || caracter == "."
    }

    /// Id del modelo Civitai (p. ej. «1234») desde un enlace ya validado.
    static func modeloCivitai(de url: URL) -> String? {
        let segmentos = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segmentos.count == 2, segmentos[0] == "models" else { return nil }
        let id = segmentos[1]
        return !id.isEmpty && id.allSatisfy(\.isNumber) ? id : nil
    }
}
