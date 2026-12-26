#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaMusicaHoja.swift — audio de muestra para la hoja «Confirmar audio del cover»
//
//  Solo con una captura (`--seccion=…`) y `--audioHoja=<ruta>`, igual que las demás
//  semillas de captura: fuera de ese modo devuelve nil y no toca ningún estado.
//  El WAV es sintético y lo genera la unidad bajo tmp/; nunca es un audio del usuario.
//

import Foundation

enum SemillaCapturaMusicaHoja {
    static func archivo(en argumentos: [String] = CommandLine.arguments) -> URL? {
        guard ArgumentosCaptura.esCaptura(en: argumentos),
              let ruta = ArgumentosCaptura.valor("audioHoja", en: argumentos), !ruta.isEmpty
        else { return nil }
        return URL(fileURLWithPath: ruta)
    }
}
#endif
