//
//  AperturaChatBrida.swift — abrir una conversación concreta desde un enlace
//
//  El almacén del chat es compartido (`paraEsteMac`); un enlace de Spotlight o
//  una intención pueden pedir la conversación antes de que el Asistente se
//  pinte. Cargar es idempotente y abrir no crea nada si el id no existe.
//

import Foundation

@MainActor
enum AperturaChatBrida {
    static func abrir(id: UUID, almacen: AlmacenChatVLM? = nil) {
        let store = almacen ?? AlmacenChatVLM.paraEsteMac()
        Task { @MainActor in
            await store.cargar()
            store.abrir(id, mantenerModeloActivo: true)
        }
    }
}
