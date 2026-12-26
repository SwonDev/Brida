//
//  PresentacionFechas.swift — fechas que llegan a la pantalla
//
//  Ningún texto visible puede mostrar una fecha ISO cruda: todo dato de fecha
//  pasa por `FormatoNumeros` antes de escribirse en una vista.
//

import Foundation

public enum PresentacionFechas {
    /// «Comprobado: 24/11/26 17:18». Sin dato legible, «Comprobado: sin fecha».
    public static func comprobado(_ texto: String?, locale: Locale = IdiomaApp.localeActiva) -> String {
        guard let fecha = FormatoNumeros.parsearFecha(texto) else {
            return TextosBrida.texto("fechas.sin-comprobar", respaldo: "Comprobado: sin fecha")
        }
        return TextosBrida.texto("fechas.comprobado", respaldo: "Comprobado: %@",
                                 causa: FormatoNumeros.fecha(fecha, locale: locale))
    }

    /// Detecta el patrón ISO-8601 que no debe aparecer en un texto visible.
    public static func contieneISO(_ texto: String) -> Bool {
        (try? NSRegularExpression(pattern: #"\d{4}-\d{2}-\d{2}T"#))?
            .firstMatch(in: texto, range: NSRange(texto.startIndex..., in: texto)) != nil
    }
}
