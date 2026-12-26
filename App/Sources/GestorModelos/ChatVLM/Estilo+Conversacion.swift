//
//  Estilo+Conversacion.swift — la letra de lo que se lee seguido: las respuestas del Asistente y el texto del Estudio
//
//  Un punto más que el cuerpo del resto de la app: aquí no se consulta un dato, se lee. La negrita es la de cada familia y
//  la cursiva, si la familia no trae la suya, se inclina.
//

import AppKit
import GestorModelosCore
import SwiftUI

extension LetraBrida {
    /// La negrita de la letra de leer; `nil` si la familia solo tiene un peso, y entonces lo destacado sube de tono.
    var lecturaFuerte: String? {
        switch self {
        case .brida: nil
        case .prensa: "BridaNewsreader-Medium"
        case .cuaderno: "BridaAtkinson-SemiBold"
        default: rotulo(.fuerte)
        }
    }
}

extension Estilo {
    static let puntosConversacion: CGFloat = 14

    static var conversacion: TextoLectura {
        let letra = nsConversacion()
        let propio = letra.ascender - letra.descender + letra.leading
        return TextoLectura(fuente: Font(letra), interlineado: max(0, tamanoActual.puntos(base: puntosConversacion) * TextoLectura.altoLinea - propio))
    }

    static func nsConversacion(fuerte: Bool = false, cursiva: Bool = false, escala: CGFloat = 1) -> NSFont {
        let puntos = tamanoActual.puntos(base: puntosConversacion) * ficha.letra.escalaLectura * escala
        let letra = letras.fuente(fuerte ? ficha.letra.lecturaFuerte ?? ficha.letra.lectura : ficha.letra.lectura, puntos: puntos)
        guard cursiva else { return letra }
        // Con el descriptor, la matriz sustituye al tamaño y la letra sale de un punto: la copia conserva los dos.
        var inclinacion = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
        return CTFontCreateCopyWithAttributes(letra, puntos, &inclinacion, nil) as NSFont
    }

    /// Los títulos de dentro de una respuesta. Nunca pasan del de la sección.
    static func encabezadoConversacion(_ nivel: Int) -> Font {
        Font(nsConversacion(fuerte: true, escala: nivel == 1 ? 1.36 : nivel == 2 ? 1.2 : nivel == 3 ? 1.07 : 1))
    }

    /// El código de una respuesta, dentro de una frase o en su bloque.
    static var codigoConversacion: Font { codigo(12.5) }

    enum LetraFormula { case recta, cursiva }

    /// Las fórmulas van con la letra de matemáticas de macOS en todos los estilos.
    static func nsFormula(_ letra: LetraFormula, escala: CGFloat = 1) -> NSFont {
        let puntos = tamanoActual.puntos(base: puntosConversacion) * 1.12 * escala
        return NSFont(name: letra == .cursiva ? "STIXTwoText-Italic" : "STIXTwoMath-Regular", size: puntos) ?? .systemFont(ofSize: puntos)
    }
}
