//
//  RegistroCopiaBrida.swift — registro de fallos al medir o preparar una copia
//
//  Las medias de la copia que solo alimentan la interfaz (bytes y elementos de
//  cada sección) no pueden inventar cifras. Si una sección no se puede
//  codificar, el fallo queda en el registro con su nombre y la interfaz dice
//  «sin medir» en vez de mostrar un cero que parecería un dato real.
//

import Foundation
import OSLog

public enum RegistroCopiaBrida {
    static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "copia")

    /// Registra que una sección no se pudo medir y explica por qué.
    public static func falloDeMedida(_ error: Error) {
        registro.error("No se pudo medir una sección de la copia: \(error.localizedDescription, privacy: .public)")
    }
}
