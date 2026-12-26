//
//  PlanSimilaresCivitai.swift — acción «Buscar similares a «palabra»» del vacío de Civitai
//
//  Decide, sin vistas, qué pestaña se abre, qué texto queda prellenado y qué
//  consulta se lanza. La vista solo lo aplica, así que la prueba comprueba el
//  mismo plan que ve el usuario.
//

import Foundation
import GestorModelosCore

struct PlanSimilaresCivitai: Equatable {
    let pestana: PestanaCivitai
    let texto: String
    let consulta: ConsultaSimilares

    /// Solo con una palabra: con varias el texto se decide en la pestaña, no aquí.
    static func desde(palabra: String) -> PlanSimilaresCivitai? {
        let limpia = palabra.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpia.isEmpty, !limpia.contains(" ") else { return nil }
        return PlanSimilaresCivitai(pestana: .similares, texto: limpia, consulta: .texto(limpia))
    }
}
