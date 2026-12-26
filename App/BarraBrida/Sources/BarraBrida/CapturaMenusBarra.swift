//
//  CapturaMenusBarra.swift — apoyo solo para las capturas
//
//  No forma parte de la app normal: la barra real nunca llama a nada de este
//  archivo. Existe para fotografiar los menús Motor, Contexto y Razonamiento
//  desplegados con el mismo panel y el mismo estado real. El único cambio que
//  hace sobre la instantánea es añadir opciones de contexto al primer modelo
//  cargado cuando el estado real no ofrece ninguna (el menú Contexto queda
//  deshabilitado y no se podría fotografiar abierto).
//

import Foundation

extension InstantaneaBarra {
    /// Instantánea real con opciones de contexto en el primer modelo cargado.
    public func paraCapturaMenus() -> InstantaneaBarra {
        guard let indice = modelos.firstIndex(where: { $0.activo }),
              modelos[indice].opcionesContexto.isEmpty
        else { return self }
        let maximo = modelos[indice].contextoMax ?? 1_048_576
        let opciones = [131_072, 262_144, 524_288].filter { $0 <= maximo }
        guard !opciones.isEmpty else { return self }
        return con { $0.modelos[indice].opcionesContexto = opciones }
    }
}
