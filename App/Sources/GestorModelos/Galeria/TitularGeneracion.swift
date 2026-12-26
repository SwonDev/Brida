//
//  TitularGeneracion.swift — con qué palabras se reconoce una creación en la Galería
//
//  Veinte imágenes del mismo modelo se llamaban igual. El titular es lo que se pidió. El servicio no lo
//  incluye en sus listas a propósito, así que se lee de la receta guardada junto a la miniatura, solo para
//  las tarjetas que se ven, y no sale de la memoria de la app.
//

import Foundation
import GestorModelosCore

@MainActor
enum TitularGeneracion {
    /// Una receta mayor que esto no es una receta.
    nonisolated static let maximoBytes = 4 * 1024 * 1024
    /// Lo que cabe de sobra en una línea de tarjeta y en su ayuda.
    nonisolated static let maximoLetras = 160

    private static var leidos: [String: String] = [:]

    static func sabido(_ jobId: String) -> String? { leidos[jobId] }

    /// ¿Tiene un texto pedido por la persona? Solo entonces merece la pena abrir la receta.
    nonisolated static func tieneTexto(_ elemento: ElementoGaleria) -> Bool {
        elemento.textosDisponibles?.contains("prompt") == true && elemento.carpeta?.isEmpty == false
    }

    static func leer(_ elemento: ElementoGaleria) async -> String? {
        if let sabido = leidos[elemento.jobId] { return sabido }
        guard tieneTexto(elemento), let carpeta = elemento.carpeta else { return nil }
        guard let titular = await enDisco(carpeta), !Task.isCancelled else { return nil }
        if leidos.count > 4_000 { leidos.removeAll(keepingCapacity: true) }
        leidos[elemento.jobId] = titular
        return titular
    }

    /// De una en una y en su propio hilo: en un disco de red que no contesta, veinte lecturas a la vez pararían la app.
    nonisolated private static let lectura = DispatchQueue(label: "brida.titular-generacion", qos: .userInitiated)

    nonisolated private static func enDisco(_ carpeta: String) async -> String? {
        await withCheckedContinuation { continuacion in
            lectura.async { continuacion.resume(returning: titular(enCarpeta: carpeta)) }
        }
    }

    nonisolated static func titular(enCarpeta carpeta: String) -> String? {
        let receta = URL(fileURLWithPath: carpeta, isDirectory: true).appendingPathComponent("receta.json")
        guard let datos = try? receta.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              datos.isRegularFile == true, datos.isSymbolicLink != true, (datos.fileSize ?? .max) <= maximoBytes,
              let contenido = try? Data(contentsOf: receta),
              let campos = try? JSONSerialization.jsonObject(with: contenido) as? [String: Any],
              let pedido = campos["prompt"] as? String else { return nil }
        return enUnaLinea(pedido)
    }

    /// En una línea, sin saltos ni espacios repetidos, y cortado por una palabra entera.
    nonisolated static func enUnaLinea(_ texto: String) -> String? {
        let limpio = texto.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !limpio.isEmpty else { return nil }
        guard limpio.count > maximoLetras else { return limpio }
        let corte = limpio.prefix(maximoLetras)
        let entero = corte.lastIndex(of: " ").map { corte[..<$0] } ?? corte
        return "\(entero)…"
    }
}
