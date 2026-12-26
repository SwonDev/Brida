//
//  Pulido.swift — piezas compartidas de Música, Voz y 3D
//
//  Tres utilidades puras y comprobables: el nombre legible de un código de
//  idioma (el código crudo sigue siendo el valor que viaja al backend), el
//  singular correcto de «generación» y el reparto de reglas entre bloques
//  visibles para que nunca queden dos separadores seguidos.
//

import GestorModelosCore
import SwiftUI

/// Nombre legible en español de un código de idioma. El código crudo nunca se
/// altera: es el valor que se envía al backend.
nonisolated enum IdiomaLegible {
    /// Códigos de dos letras, los de una letra de Kokoro y el marcador de
    /// idioma sin determinar que publica el backend.
    private static var nombres: [String: String] {
        [
        "es": TextosZona02a.t("zona02a.estudiopulidoue6swift.001"), "en": TextosZona02a.t("zona02a.estudiopulidoue6swift.002"), "pt": TextosZona02a.t("zona02a.estudiopulidoue6swift.003"), "fr": TextosZona02a.t("zona02a.estudiopulidoue6swift.004"),
        "de": TextosZona02a.t("zona02a.estudiopulidoue6swift.005"), "it": TextosZona02a.t("zona02a.estudiopulidoue6swift.023"), "ca": TextosZona02a.t("zona02a.estudiopulidoue6swift.009"), "eu": TextosZona02a.t("zona02a.estudiopulidoue6swift.024"),
        "gl": TextosZona02a.t("zona02a.estudiopulidoue6swift.025"), "zh": TextosZona02a.t("zona02a.estudiopulidoue6swift.026"), "ja": TextosZona02a.t("zona02a.estudiopulidoue6swift.006"), "ko": TextosZona02a.t("zona02a.estudiopulidoue6swift.027"),
        "ru": TextosZona02a.t("zona02a.estudiopulidoue6swift.028"), "ar": TextosZona02a.t("zona02a.estudiopulidoue6swift.007"), "hi": TextosZona02a.t("zona02a.estudiopulidoue6swift.029"), "nl": TextosZona02a.t("zona02a.estudiopulidoue6swift.010"),
        "pl": TextosZona02a.t("zona02a.estudiopulidoue6swift.030"), "tr": TextosZona02a.t("zona02a.estudiopulidoue6swift.031"), "sv": TextosZona02a.t("zona02a.estudiopulidoue6swift.032"), "cs": TextosZona02a.t("zona02a.estudiopulidoue6swift.033"),
        "el": TextosZona02a.t("zona02a.estudiopulidoue6swift.034"), "he": TextosZona02a.t("zona02a.estudiopulidoue6swift.035"), "id": TextosZona02a.t("zona02a.estudiopulidoue6swift.036"), "th": TextosZona02a.t("zona02a.estudiopulidoue6swift.011"),
        "vi": TextosZona02a.t("zona02a.estudiopulidoue6swift.037"), "uk": TextosZona02a.t("zona02a.estudiopulidoue6swift.038"), "ro": TextosZona02a.t("zona02a.estudiopulidoue6swift.039"), "da": TextosZona02a.t("zona02a.estudiopulidoue6swift.012"),
        "fi": TextosZona02a.t("zona02a.estudiopulidoue6swift.013"), "nb": TextosZona02a.t("zona02a.estudiopulidoue6swift.040"), "hu": TextosZona02a.t("zona02a.estudiopulidoue6swift.014"),
        "a": TextosZona02a.t("zona02a.estudiopulidoue6swift.015"), "b": TextosZona02a.t("zona02a.estudiopulidoue6swift.016"),
        "e": TextosZona02a.t("zona02a.estudiopulidoue6swift.019"), "f": TextosZona02a.t("zona02a.estudiopulidoue6swift.020"), "h": TextosZona02a.t("zona02a.estudiopulidoue6swift.041"), "i": TextosZona02a.t("zona02a.estudiopulidoue6swift.042"),
        "j": TextosZona02a.t("zona02a.estudiopulidoue6swift.021"), "p": TextosZona02a.t("zona02a.estudiopulidoue6swift.022"), "z": TextosZona02a.t("zona02a.estudiopulidoue6swift.043"),
        "unknown": TextosZona02a.t("zona02a.estudiopulidoue6swift.017"),
        ]
    }

    /// Nombre legible del código. Un código que no se reconoce se muestra tal
    /// cual llega: no se inventa un idioma que el backend no publicó.
    static func nombre(_ codigo: String) -> String {
        let limpio = codigo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return TextosZona02a.t("zona02a.estudiopulidoue6swift.008") }
        let clave = limpio.lowercased()
        if let nombre = nombres[clave] { return nombre }
        // «es-MX», «pt_BR» o «zh-CN» se resuelven por su subcódigo principal.
        if let principal = clave.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init),
           let nombre = nombres[principal] { return nombre }
        return limpio
    }

    /// Opciones de un menú: el valor es el código crudo y el título, su nombre legible.
    static func opciones(_ codigos: [String]) -> [(valor: String, titulo: String)] {
        codigos.map { (valor: $0, titulo: nombre($0)) }
    }
}

/// Recuento de generaciones con su singular correcto: nunca «1 generaciones».
nonisolated enum TextoGeneraciones {
    static func conteo(_ cantidad: Int) -> String {
        FormatoNumeros.plural(cantidad, TextosZona02a.t("zona02a.estudiopulidoue6swift.018"), TextosZona02e.t("app.pulido-ue6.generaciones"))
    }
}

/// Modos de voz que dibujan un bloque propio en el formulario.
nonisolated enum ModosVoz {
    static let conContenido: Set<String> = ["clonacion", "stt", "conversion"]

    /// Texto a voz solo tiene bloque propio si el modelo admite instrucciones: lo que se lee se escribe en la franja.
    static func tieneContenido(_ modo: String, instrucciones: Bool = false) -> Bool {
        conContenido.contains(modo) || (modo == "tts" && instrucciones)
    }
}

/// Reparto de reglas entre bloques apilados: una regla solo separa dos
/// bloques que se dibujan, así nunca quedan dos separadores seguidos.
nonisolated enum ReglasBrida {
    /// Para cada bloque, si lleva una regla delante. El primero nunca la lleva.
    static func reglas(visibles: [Bool]) -> [Bool] {
        (0..<visibles.count).map { posicion in
            posicion > 0 && visibles[posicion - 1] && visibles[posicion]
        }
    }

    /// Reglas que se dibujan en total.
    static func cantidad(visibles: [Bool]) -> Int {
        reglas(visibles: visibles).filter { $0 }.count
    }

    /// Regla de cabecera de una lista de filas: sin filas no queda una regla suelta.
    static func reglaInicial(filas: Int) -> Bool { filas > 0 }
}

/// Pila de bloques con una regla entre cada dos bloques visibles.
struct PilaBloquesReglaBrida: View {
    struct Bloque {
        let id: String
        let visible: Bool
        let contenido: AnyView
    }

    let bloques: [Bloque]

    var body: some View {
        let reglas = ReglasBrida.reglas(visibles: bloques.map(\.visible))
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            ForEach(Array(bloques.enumerated()), id: \.offset) { posicion, bloque in
                if reglas[posicion] { ReglaBrida() }
                if bloque.visible { bloque.contenido }
            }
        }
    }
}
