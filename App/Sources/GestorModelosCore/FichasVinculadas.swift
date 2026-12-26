//
//  FichasVinculadas.swift — repositorio de origen que la persona asigna a un modelo
//
//  Un modelo copiado a mano no dice de dónde salió. Al vincularlo, Brida lee su
//  descripción y sus relaciones de esa ficha. Se guarda en `fichasVinculadas.json`,
//  dentro de los datos de Brida; no cambia el modelo ni lo que ven los programas.
//

import Foundation

public struct FichasVinculadas: Codable, Equatable, Sendable {
    public static let versionActual = 1
    public static let archivo = "fichasVinculadas.json"

    public enum ErrorVincular: Error, Equatable, Sendable {
        /// El texto no es un repositorio de Hugging Face ni un modelo de Civitai.
        case noReconocido
        /// El archivo lo escribió una Brida más nueva: no se pisa.
        case versionPosterior
        case escritura
    }

    public var version: Int
    /// Id del modelo (el del backend) → `organización/modelo` o `civitai:<número>`.
    public var fichas: [String: String]

    public init(version: Int = FichasVinculadas.versionActual, fichas: [String: String] = [:]) {
        self.version = version
        self.fichas = fichas
    }

    /// Lectura que nunca escribe: sin archivo, o si no se entiende, no hay fichas vinculadas.
    public static func leer(en directorio: URL = AlmacenBrida.base()) -> FichasVinculadas {
        do {
            let datos = try Data(contentsOf: directorio.appendingPathComponent(archivo))
            let leidas = try JSONDecoder().decode(FichasVinculadas.self, from: datos)
            guard leidas.version <= versionActual else { return FichasVinculadas(version: leidas.version) }
            return FichasVinculadas(fichas: leidas.fichas.filter { referencia($0.value) == $0.value })
        } catch {
            return FichasVinculadas()
        }
    }

    /// Vincula y guarda. Devuelve la referencia ya normalizada.
    @discardableResult
    public static func vincular(_ texto: String, a id: String,
                                en directorio: URL = AlmacenBrida.base()) throws -> String {
        guard let referencia = referencia(texto) else { throw ErrorVincular.noReconocido }
        var actuales = leer(en: directorio)
        guard actuales.version <= versionActual else { throw ErrorVincular.versionPosterior }
        actuales.fichas[id] = referencia
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
            try codificador.encode(actuales).write(to: directorio.appendingPathComponent(archivo), options: .atomic)
        } catch {
            throw ErrorVincular.escritura
        }
        return referencia
    }

    /// `organización/modelo` o `civitai:<número>` a partir de lo que se pega: el nombre o su enlace.
    public static func referencia(_ texto: String) -> String? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        if let numero = limpio.wholeMatch(of: /(?:civitai:|https:\/\/(?:www\.)?civitai\.com\/models\/)([0-9]{1,12})(?:[\/?#].*)?/)?.1 {
            return "civitai:\(numero)"
        }
        guard let partes = limpio.wholeMatch(
            of: /(?:https:\/\/(?:www\.)?(?:huggingface\.co|hf\.co)\/)?([A-Za-z0-9][\w.\-]{0,95})\/([A-Za-z0-9][\w.\-]{0,95})(?:[\/?#].*)?/)
        else { return nil }
        return "\(partes.1)/\(partes.2)"
    }

    /// Repositorio al que pertenece una carpeta de la caché de Hugging Face, por su propio nombre.
    public static func repo(deRuta ruta: String?) -> String? {
        guard let carpeta = ruta?.split(separator: "/").first(where: { $0.hasPrefix("models--") }) else { return nil }
        let partes = carpeta.dropFirst("models--".count).split(separator: "--", maxSplits: 1)
        return partes.count == 2 ? referencia("\(partes[0])/\(partes[1])") : nil
    }
}
