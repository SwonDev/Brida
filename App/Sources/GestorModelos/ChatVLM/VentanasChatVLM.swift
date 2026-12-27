//
//  VentanasChatVLM.swift — las ventanas que tienen abierto el mismo historial
//
//  Cada ventana lleva su propio almacén, pero las conversaciones son las mismas: mientras una contesta, las demás no pueden
//  escribir en esa conversación, y lo que una acaba de borrar sigue siendo recuperable aunque se abra otra.
//

import Foundation

@MainActor
@Observable
final class VentanasChatVLM {
    private struct Ventana { weak var almacen: AlmacenChatVLM? }
    private struct Registro { weak var ventanas: VentanasChatVLM? }

    @ObservationIgnored private static var porCarpeta: [String: Registro] = [:]
    private var ventanas: [Ventana] = []

    /// Las del mismo historial en disco. Un historial en memoria es de una sola ventana.
    static func de(_ carpeta: URL?) -> VentanasChatVLM {
        guard let carpeta else { return VentanasChatVLM() }
        let clave = carpeta.standardizedFileURL.path
        if let hay = porCarpeta[clave]?.ventanas { return hay }
        let nuevas = VentanasChatVLM()
        porCarpeta = porCarpeta.filter { $0.value.ventanas != nil }
        porCarpeta[clave] = Registro(ventanas: nuevas)
        return nuevas
    }

    func entra(_ almacen: AlmacenChatVLM) {
        ventanas.removeAll { $0.almacen == nil }
        ventanas.append(Ventana(almacen: almacen))
    }

    /// Otra ventana está pidiendo o recibiendo una respuesta en esa conversación.
    func respondeOtra(en conversacion: UUID, que almacen: AlmacenChatVLM) -> Bool {
        ventanas.contains { $0.almacen.map { $0 !== almacen && $0.conversacionEnTurno == conversacion } ?? false }
    }

    /// Lo que alguna ventana ha borrado y aún puede recuperar.
    var recuperables: [ConversacionVLM] { ventanas.compactMap(\.almacen).flatMap(\.borradasHacePoco) }
}
