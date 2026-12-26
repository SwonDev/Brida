//
// InstantaneaAlmacenamiento.swift — datos visibles de la biblioteca sin rutas locales
//

import Foundation
import GestorModelosCore

/// Proyección segura del desglose de almacenamiento. Conserva los nombres y
/// tamaños que muestra la vista, pero convierte las rutas en relativas y omite
/// la propuesta de limpieza, que contiene destinos absolutos.
nonisolated struct InstantaneaAlmacenamiento: Codable, Equatable, Sendable {
    let carga: Data

    init?(_ respuesta: RespuestaAlmacenamiento) {
        guard respuesta.error == .ninguno,
              let datos = try? JSONEncoder().encode(respuesta),
              var objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any]
        else { return nil }

        let raiz = respuesta.raiz ?? respuesta.volumen?.ruta ?? AlmacenamientoConfig.raizTroncal?.path ?? "/"
        objeto["raiz"] = NSNull()
        objeto.removeValue(forKey: "propuesta_limpieza")
        if var volumen = objeto["volumen"] as? [String: Any],
           let ruta = volumen["ruta"] as? String {
            volumen["ruta"] = Self.rutaRelativa(ruta, raiz: raiz)
            objeto["volumen"] = volumen
        }
        for clave in ["carpetas", "huggingface", "modelos", "packs", "ollama"] {
            objeto[clave] = Self.sanitizarEntradas(objeto[clave], raiz: raiz)
        }
        objeto["huerfanos"] = Self.sanitizarEntradas(objeto["huerfanos"], raiz: raiz)
        objeto["error"] = NSNull()

        guard let segura = try? JSONSerialization.data(withJSONObject: objeto, options: [.sortedKeys]) else {
            return nil
        }
        carga = segura
    }

    func respuesta() -> RespuestaAlmacenamiento? {
        try? JSONDecoder().decode(RespuestaAlmacenamiento.self, from: carga)
    }

    private static func sanitizarEntradas(_ valor: Any?, raiz: String) -> [[String: Any]] {
        guard let entradas = valor as? [[String: Any]] else { return [] }
        return entradas.map { entrada in
            var segura = entrada
            if let ruta = entrada["ruta"] as? String {
                segura["ruta"] = rutaRelativa(ruta, raiz: raiz)
            }
            // Los manifiestos pueden apuntar al HOME del usuario.
            segura["manifiesto"] = NSNull()
            return segura
        }
    }

    private static func rutaRelativa(_ ruta: String, raiz: String) -> String {
        let normalizada = URL(fileURLWithPath: ruta).standardizedFileURL.path
        let raizNormalizada = URL(fileURLWithPath: raiz).standardizedFileURL.path
        if normalizada == raizNormalizada {
            return URL(fileURLWithPath: normalizada).lastPathComponent
        }
        if normalizada.hasPrefix(raizNormalizada + "/") {
            return String(normalizada.dropFirst(raizNormalizada.count + 1))
        }
        guard normalizada.hasPrefix("/") else { return normalizada }
        return URL(fileURLWithPath: normalizada).lastPathComponent
    }
}
