//
//  PaginacionCivitai.swift — avance de páginas vacías tras el filtro local
//
//  Si el filtro local deja vacía una página, la app avanza hasta 20 páginas
//  más con el cursor del backend, sin inventar cursores ni perder los filtros.
//  La decisión es pura para poder probarla sin red.
//

import Foundation
import GestorModelosCore

enum PaginacionCivitai {
    /// Tope de páginas adicionales que se piden sin mostrar resultados.
    static let maximoPaginasVacias = 20

    /// ¿Hay que pedir la página siguiente para llenar un hueco del filtro local?
    static func debeAvanzar(visibles: Int, cursor: String?, paginasPedidas: Int,
                            cargando: Bool) -> Bool {
        guard visibles == 0, cursor != nil, !cargando else { return false }
        return paginasPedidas < maximoPaginasVacias
    }

    /// ¿Se agotó el margen de avance sin resultados? Entonces el vacío se explica.
    static func agotado(visibles: Int, cursor: String?, paginasPedidas: Int) -> Bool {
        cursor == nil ? visibles == 0 : (visibles == 0 && paginasPedidas >= maximoPaginasVacias)
    }

    /// Texto del estado vacío cuando el filtro local consumió el margen de páginas.
    static func mensajeAgotado(paginas: Int, consulta: String?) -> String {
        let nombre = consulta?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let paginasTexto = FormatoNumeros.plural(paginas, TextosZona02b.texto("zona02b.paginacioncivitaiswift.001"), TextosZona02b.texto("zona02b.paginacioncivitaiswift.002"))
        if nombre.isEmpty {
            return TextosZona02b.texto("zona02b.paginacioncivitaiswift.003", [String(describing: (paginasTexto))])
        }
        return TextosZona02b.texto("zona02b.paginacioncivitaiswift.004", [String(describing: (paginasTexto)), String(describing: (nombre))])
    }
}
