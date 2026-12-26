//
//  TituloPlanCatalogo.swift — título visible de un plan de `planificar`
//
//  `RespuestaPlan.entrada.valor` es un identificador, no un nombre: en Civitai
//  es el id numérico del modelo (`35960`). La hoja de confirmación no puede
//  titularse con él, así que todo título prefiere el nombre legible del
//  elemento de la ficha y solo cae al valor de la entrada cuando este sí es un
//  nombre (Hugging Face publica el repo).
//

import Foundation

enum TituloPlanCatalogo {
    /// Título legible de un plan. El id numérico de Civitai nunca es título.
    static func titulo(nombre: String?, valorEntrada: String?, origen: String,
                       respaldo: String) -> String {
        if let nombre = limpio(nombre) { return nombre }
        if origen.lowercased() != "civitai", let valor = limpio(valorEntrada) { return valor }
        return respaldo
    }

    private static func limpio(_ valor: String?) -> String? {
        guard let valor else { return nil }
        let recortado = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        return recortado.isEmpty ? nil : recortado
    }
}
