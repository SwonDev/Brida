//
//  CoincidenciaConsulta.swift — verificación de que un resultado responde a la consulta
//
//  La búsqueda de los proveedores es difusa y ordena por tendencia: la página
//  puede traer modelos que no contienen lo escrito. La app no presenta como
//  respuesta nada que no verifique; este tipo decide qué se conserva y permite
//  explicar cuántos resultados se descartaron.
//

import Foundation

public enum CoincidenciaConsulta {
    /// ¿La consulta tiene forma de repo id de Hugging Face (`autor/modelo`)?
    /// Un repo id se resuelve por identidad exacta, nunca por parecido.
    public static func esRepoId(_ consulta: String) -> Bool {
        let limpia = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpia.isEmpty, limpia.utf8.count <= 200 else { return false }
        let partes = limpia.split(separator: "/", omittingEmptySubsequences: false)
        guard partes.count == 2 else { return false }
        let permitidos = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return partes.allSatisfy { parte in
            guard !parte.isEmpty, parte.unicodeScalars.count <= 96 else { return false }
            return parte.unicodeScalars.allSatisfy { permitidos.contains($0) }
        }
    }

    /// Texto comparable: minúsculas, sin tildes y solo letras y cifras.
    public static func normalizar(_ texto: String) -> String {
        let plegado = texto.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                    locale: Locale(identifier: "es"))
        return String(plegado.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// Palabras de la consulta con dos o más caracteres; las de un carácter
    /// (números sueltos, iniciales) no discriminan y se ignoran.
    static func palabras(_ consulta: String) -> [String] {
        consulta.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { normalizar(String($0)) }
            .filter { $0.count >= 2 }
    }

    /// ¿El resultado contiene la consulta? Un repo id exige el mismo
    /// identificador; el texto exige que todas sus palabras aparezcan en el id,
    /// el nombre o las etiquetas.
    public static func coincide(id: String, nombre: String?, tags: [String], consulta: String) -> Bool {
        let limpia = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpia.isEmpty else { return true }
        if esRepoId(limpia) {
            return id.compare(limpia, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        let campo = normalizar([id, nombre ?? "", tags.joined(separator: " ")].joined(separator: " "))
        guard !campo.isEmpty else { return false }
        let palabras = palabras(limpia)
        if palabras.isEmpty { return campo.contains(normalizar(limpia)) }
        return palabras.allSatisfy { campo.contains($0) }
    }

    /// Conserva solo los resultados que responden a la consulta.
    public static func filtrar(_ items: [ItemCatalogo], consulta: String) -> [ItemCatalogo] {
        let limpia = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpia.isEmpty else { return items }
        return items.filter { coincide(id: $0.id, nombre: $0.nombre, tags: $0.tags, consulta: limpia) }
    }
}
