//
//  VistaExplorador+Servicios.swift — filtro local de modalidad sobre la página leída
//
//  El backend ya publica `modalidad` y `subtipo`; este filtro no consulta la
//  red ni inventa modalidades: solo oculta ítems de la página vigente.
//

import GestorModelosCore
import SwiftUI

extension Array where Element == ItemCatalogo {
    /// Filtra por modalidad y subtipo `modelos-servicios`; `nil` en cualquiera
    /// significa «todos».
    func filtradosB21(modalidad: String?, subtipo: String?) -> [ItemCatalogo] {
        filter { item in
            if let modalidad, item.modalidad != modalidad { return false }
            if let subtipo, item.subtipoB21 != subtipo { return false }
            return true
        }
    }
}

extension EstadoListado {
    /// Copia del estado con los ítems filtrados, conservando fase y procedencia.
    func conFiltroB21(modalidad: String?, subtipo: String?) -> EstadoListado {
        var copia = self
        if modalidad != nil || subtipo != nil {
            copia.items = items.filtradosB21(modalidad: modalidad, subtipo: subtipo)
        }
        return copia
    }
}
