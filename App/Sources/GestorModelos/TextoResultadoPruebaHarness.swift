//
//  TextoResultadoPruebaHarness.swift — línea del resultado de la prueba de un endpoint
//
//  «herramienta · modelo» muestra el nombre visible del modelo; el id crudo queda en la ayuda emergente.
//

import Foundation
import GestorModelosCore

enum TextoResultadoPruebaHarness {
    static func linea(herramienta: String, modelo: String) -> (texto: String, ayuda: String) {
        let etiqueta = NombreModelo.etiqueta(modelo)
        return ("\(herramienta) · \(etiqueta.titulo)", etiqueta.ayuda)
    }
}
