//
//  PresentacionMetadatosFicha.swift — metadatos publicados en la ficha
//
//  La cuantización y la licencia se muestran tal como las entrega la fuente:
//  no se deducen del nombre del archivo ni del repositorio, no se inventa una
//  procedencia cuando falta y una lista recortada dice cuántos valores quedan
//  fuera. La vista solo presenta lo que este tipo devuelve.
//

import Foundation
import GestorModelosCore

struct PresentacionCuantizaciones: Equatable, Sendable {
    let todas: [String]
    let visibles: [String]
    let ocultas: Int

    var texto: String { visibles.isEmpty ? TextosZona02b.texto("zona02b.presentacionmetadatosfichaswift.001") : visibles.joined(separator: ", ") }

    /// Resumen de una línea; nunca calla que hay más valores.
    var resumen: String {
        ocultas == 0 ? texto : TextosZona02b.texto("zona02b.presentacionmetadatosfichaswift.002", [String(describing: (texto)), String(describing: (ocultas))])
    }
}

enum PresentacionMetadatosFicha {
    static let maximasVisibles = 4

    /// Elimina vacíos y repetidos conservando el orden de la fuente.
    static func cuantizaciones(_ valores: [String]) -> PresentacionCuantizaciones {
        var vistas = Set<String>()
        let utiles = valores.compactMap { valor -> String? in
            let limpio = valor.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !limpio.isEmpty, vistas.insert(limpio).inserted else { return nil }
            return limpio
        }
        return PresentacionCuantizaciones(
            todas: utiles,
            visibles: Array(utiles.prefix(maximasVisibles)),
            ocultas: max(0, utiles.count - maximasVisibles))
    }

    /// Separa el valor publicado de su procedencia. Sin valor no hay fuente.
    static func licencia(
        _ valor: String?, fuente: String?, sinDato: String = TextosZona02b.texto("zona02b.presentacionmetadatosfichaswift.001")
    ) -> (texto: String, procedencia: String?) {
        let limpio = valor?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !limpio.isEmpty, limpio != sinDato, limpio != PresentacionArtefacto.noInformado, limpio != "No informado", limpio != "Sin dato" else {
            return (sinDato, nil)
        }
        let origen = fuente?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (limpio, origen.isEmpty ? nil : origen)
    }
}
