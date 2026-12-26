//
//  SeparadoresTerminosFijados.swift — protección de términos fijados con separadores
//
//  El modelo local no conserva de forma fiable los marcadores «⟦N⟧» del backend: pierde o desordena
//  los que no son de su formato, y la traducción y la mejora fallaban siempre. Aquí cada término fijado
//  se sustituye por un separador numerado que el modelo sí conserva («[[1]]», «<<1>>», «__1__»), se
//  envía el prompt entero en una sola llamada y el término literal vuelve a su sitio solo si cada
//  separador aparece exactamente una vez y en orden. Si un formato se pierde, se prueba el siguiente.
//  Ningún término fijado llega al modelo.
//

import Foundation

public enum SeparadoresTerminosFijados {
    /// Formatos de separador probados con el modelo local, en orden de preferencia.
    public static let formatos = ["<<{n}>>", "[[{n}]]", "__{n}__"]

    /// Texto a enviar: cada coincidencia del glosario sustituida por su separador numerado.
    public static func preparar(_ plan: PlanProteccionGlosario, formato: String) -> String {
        var texto = ""
        var cursor = plan.textoOriginal.startIndex
        for (indice, coincidencia) in plan.coincidencias.enumerated() {
            texto += plan.textoOriginal[cursor..<coincidencia.rango.lowerBound]
            texto += marcador(formato, indice + 1)
            cursor = coincidencia.rango.upperBound
        }
        texto += plan.textoOriginal[cursor...]
        return texto
    }

    /// Monta el texto devuelto con el término literal en lugar de cada separador.
    /// Devuelve nil si el modelo no conservó cada separador exactamente una vez y en orden.
    public static func reconstruir(_ devuelto: String, plan: PlanProteccionGlosario, formato: String) -> String? {
        var montado = ""
        var cursor = devuelto.startIndex
        for (indice, coincidencia) in plan.coincidencias.enumerated() {
            let separador = marcador(formato, indice + 1)
            guard devuelto.components(separatedBy: separador).count == 2,
                  let rango = devuelto.range(of: separador, range: cursor..<devuelto.endIndex) else {
                return nil
            }
            montado += devuelto[cursor..<rango.lowerBound]
            montado += coincidencia.termino.termino
            cursor = rango.upperBound
        }
        montado += devuelto[cursor...]
        return montado
    }

    private static func marcador(_ formato: String, _ numero: Int) -> String {
        formato.replacingOccurrences(of: "{n}", with: String(numero))
    }
}
