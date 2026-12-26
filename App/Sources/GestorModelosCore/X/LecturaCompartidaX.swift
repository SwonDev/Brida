//
//  LecturaCompartidaX.swift — lee lo que otra app entrega a la extensión de compartir
//

import Foundation

@MainActor
public enum LecturaCompartidaX {
    /// Del más específico al más general: algunas apps solo entregan la selección como `public.text`.
    private static let tiposTexto = ["public.plain-text", "public.text"]
    /// Suficiente para el texto máximo: un escalar ocupa como mucho cuatro bytes en UTF-8.
    private static let maximoBytesTexto = ValidadorCompartidoX.maximoTexto * 4

    /// El primer texto no vacío que ofrece el proveedor.
    public static func texto(_ proveedor: NSItemProvider) async -> String? {
        for tipo in tiposTexto {
            if let valor = await leer(proveedor, como: tipo), !valor.isEmpty { return valor }
        }
        return nil
    }

    public static func url(_ proveedor: NSItemProvider) async -> String? {
        guard proveedor.hasItemConformingToTypeIdentifier("public.url") else { return nil }
        return await withCheckedContinuation { continuacion in
            _ = proveedor.loadObject(ofClass: URL.self) { enlace, _ in
                continuacion.resume(returning: enlace?.absoluteString)
            }
        }
    }

    private static func leer(_ proveedor: NSItemProvider, como tipo: String) async -> String? {
        guard proveedor.hasItemConformingToTypeIdentifier(tipo) else { return nil }
        let maximo = maximoBytesTexto
        return await withCheckedContinuation { continuacion in
            _ = proveedor.loadDataRepresentation(forTypeIdentifier: tipo) { datos, _ in
                continuacion.resume(returning: datos.map { String(decoding: $0.prefix(maximo), as: UTF8.self) })
            }
        }
    }
}
