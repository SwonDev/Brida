#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaCapacidad.swift — fixture local y de solo lectura para capturas.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaCapacidad {
    @discardableResult
    static func aplicar(_ almacen: AlmacenApp) -> Bool {
        guard ArgumentosCaptura.capacidadH39(),
              let url = Bundle.module.url(forResource: "capacidad", withExtension: "json", subdirectory: "CapturasCapacidad")
                ?? Bundle.module.url(forResource: "capacidad", withExtension: "json"),
              let datos = try? Data(contentsOf: url),
              let respuesta = try? JSONDecoder().decode(RespuestaCapacidad.self, from: datos) else {
            return false
        }

        almacen.capacidad.valor = respuesta
        almacen.capacidad.marca = nil
        almacen.capacidad.detalle = nil
        almacen.capacidad.fase = .listo
        return true
    }

    /// Una tarea en marcha y otro modelo apagado que no cabe.
    static func cabida() throws -> CabidaTareas {
        try JSONDecoder().decode(CabidaTareas.self, from: Data("""
        {"modelos":[{"modelo":"qwen4-35b-a3b","trabajan":1,"mas":2,"frase":null},
                    {"modelo":"mistral-5-nano","trabajan":0,"mas":0,"frase":"\(TextosZona02c.t("trabajar.caben.muestra-frase"))"}],
         "programas":[{"tarea":"7B0A3E9C-93B7-4E0C-9E5B-6A1D0F4C2B11","titulo":"\(TextosZona02c.t("trabajar.caben.muestra-tarea"))","memoria_gib":1.4}]}
        """.utf8))
    }
}
#endif
