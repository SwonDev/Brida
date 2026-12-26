//
//  TextoInlineChatVLM.swift — lo que va dentro de una frase: negrita, cursiva, código, enlaces y fórmulas cortas
//

import Foundation
import GestorModelosCore
import SwiftUI

enum TextoInlineChatVLM {
    /// `fuerte`: el texto ya va en negrita, como en un encabezado.
    @MainActor
    static func atribuido(_ texto: String, fuerte: Bool = false, escala: CGFloat = 1) -> AttributedString {
        var salida = AttributedString()
        let tramos = FormulasEnLinea.separar(texto)
        for (indice, tramo) in tramos.enumerated() {
            guard !tramo.esFormula else {
                salida += FormulaEnFrase.atribuida(tramo.texto, escala: escala) ?? codigo(tramo.texto)
                continue
            }
            // Foundation se come los espacios de los extremos de cada tramo si no hay nada más.
            var suyo = conFormato(tramo.texto, fuerte: fuerte, escala: escala)
            if tramos.count > 1 {
                let antes = tramo.texto.prefix { $0 == " " }, despues = tramo.texto.reversed().prefix { $0 == " " }
                if indice > 0, !antes.isEmpty, suyo.characters.first != " " { suyo = AttributedString(" ") + suyo }
                if indice < tramos.count - 1, !despues.isEmpty, suyo.characters.last != " " { suyo += AttributedString(" ") }
            }
            salida += suyo
        }
        return salida
    }

    @MainActor
    private static func codigo(_ texto: String) -> AttributedString {
        var hecho = AttributedString(texto)
        hecho.font = Estilo.codigoConversacion
        hecho.backgroundColor = Estilo.rellenoHover
        return hecho
    }

    @MainActor
    private static func conFormato(_ texto: String, fuerte: Bool, escala: CGFloat) -> AttributedString {
        let opciones = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var atribuido = (try? AttributedString(markdown: texto, options: opciones)) ?? AttributedString(texto)
        for tramo in atribuido.runs {
            if let destino = tramo.link {
                if let abrible = EnlaceDeRespuesta.abrible(destino) {
                    atribuido[tramo.range].link = abrible
                    atribuido[tramo.range].foregroundColor = Estilo.acento
                    atribuido[tramo.range].underlineStyle = .single
                } else {
                    atribuido[tramo.range].link = nil
                }
            }
            guard let intencion = tramo.inlinePresentationIntent else { continue }
            let negrita = intencion.contains(.stronglyEmphasized), cursiva = intencion.contains(.emphasized)
            if negrita || cursiva {
                atribuido[tramo.range].font = Font(Estilo.nsConversacion(fuerte: negrita || fuerte, cursiva: cursiva, escala: escala))
                if negrita, tramo.link == nil { atribuido[tramo.range].foregroundColor = Estilo.texto }
            }
            if intencion.contains(.strikethrough) { atribuido[tramo.range].strikethroughStyle = .single }
            if intencion.contains(.code) {
                atribuido[tramo.range].font = Estilo.codigoConversacion
                atribuido[tramo.range].backgroundColor = Estilo.rellenoHover
            }
        }
        return atribuido
    }
}

/// Lo que se puede abrir de una respuesta. La escribe un modelo: un enlace puede llevar a otro sitio del que dice, o dentro
/// de la dirección algo de la persona. Solo se abren páginas web, y antes se enseña adónde van.
enum EnlaceDeRespuesta {
    static func abrible(_ url: URL) -> URL? {
        guard let esquema = url.scheme?.lowercased(), ["https", "http"].contains(esquema), url.host()?.isEmpty == false, url.user == nil else { return nil }
        return url
    }

    /// La dirección entera, con el nombre del sitio como lo resuelve la red: así una letra disfrazada se ve.
    static func visible(_ url: URL) -> String { url.absoluteString }
}
