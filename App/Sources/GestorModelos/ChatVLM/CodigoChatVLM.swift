//
//  CodigoChatVLM.swift — el código de una respuesta, con los colores del estilo
//
//  Los colores salen del analizador de «Revisar cambios», que sigue lo que queda abierto de una línea a otra. Mientras
//  llega el texto solo se analiza lo nuevo: las líneas acabadas ya no cambian.
//

import AppKit
import GestorModelosCore
import SwiftUI

@MainActor
final class PintorCodigo {
    struct Tintas: Equatable {
        let oscuro, alto: Bool
        let colores: ObjectIdentifier
    }

    private var lenguaje = LenguajeRevision.desconocido
    private var tintas: Tintas?
    /// Las líneas acabadas, ya pintadas, y con qué empieza la siguiente.
    private var acabadas: [Substring] = []
    private var pintadas = AttributedString()
    private var estado = EstadoCodigo.inicio
    private var paleta: [CategoriaSintaxis: Color] = [:]
    private(set) var analizadas = 0

    func pintar(_ codigo: String, lenguaje nuevo: LenguajeRevision, oscuro: Bool) -> AttributedString {
        let tema = TemaActivo.compartido
        let suyas = Tintas(oscuro: oscuro, alto: tema.contrasteAlto, colores: ObjectIdentifier(tema.colores))
        let lineas = codigo.split(separator: "\n", omittingEmptySubsequences: false)
        let cerradas = lineas.dropLast()
        if nuevo != lenguaje || suyas != tintas || cerradas.count < acabadas.count || !zip(acabadas, cerradas).allSatisfy(==) {
            (lenguaje, tintas, acabadas, pintadas, estado) = (nuevo, suyas, [], AttributedString(), .inicio)
            let tonos = tema.colores.sintaxis(oscuro: oscuro, alto: suyas.alto)
            func color(_ tono: ColorTema) -> Color { Color(nsColor: Paleta.nsColor(tono.hex)) }
            paleta = [.palabraClave: color(tonos.clave), .funcion: color(tonos.funcion), .tipo: color(tonos.tipo),
                      .cadena: color(tonos.cadena), .numero: color(tonos.numero), .comentario: color(tonos.comentario)]
        }
        for linea in cerradas.dropFirst(acabadas.count) {
            pintadas += pintada(String(linea)) + AttributedString("\n")
            ResaltadoRevision.seguir(&estado, tras: String(linea), lenguaje: lenguaje)
            acabadas.append(linea)
        }
        return pintadas + pintada(String(lineas.last ?? ""))
    }

    private func pintada(_ linea: String) -> AttributedString {
        analizadas += 1
        var hecha = AttributedString(linea)
        let letras = hecha.characters
        for tramo in ResaltadoRevision.tramos(linea, lenguaje: lenguaje, estado: estado) {
            guard let desde = letras.index(letras.startIndex, offsetBy: tramo.rango.lowerBound, limitedBy: letras.endIndex),
                  let hasta = letras.index(desde, offsetBy: tramo.rango.count, limitedBy: letras.endIndex) else { continue }
            hecha[desde..<hasta].foregroundColor = paleta[tramo.categoria]
        }
        return hecha
    }
}

/// El nombre con el que se conoce cada lenguaje, a partir de lo que el modelo escribió tras las comillas.
enum NombreLenguaje {
    static func visible(_ valla: String) -> String {
        switch valla.lowercased() {
        case "sh", "shell", "bash": return "Bash"
        case "zsh": return "Zsh"
        case "jsx": return "JSX"
        case "vue": return "Vue"
        case "svelte": return "Svelte"
        case "xml": return "XML"
        case "less": return "Less"
        case "sass": return "Sass"
        case "metal": return "Metal"
        case "glsl": return "GLSL"
        case "rb", "ruby": return "Ruby"
        case "php": return "PHP"
        case "cs", "csharp", "c#": return "C#"
        case "r": return "R"
        case "lua": return "Lua"
        case "dart": return "Dart"
        case "diff": return "Diff"
        case "latex", "tex": return "LaTeX"
        case "ini": return "INI"
        case "powershell", "ps1": return "PowerShell"
        case "gdscript", "gd": return "GDScript"
        case "mermaid": return "Mermaid"
        case "csv": return "CSV"
        case "text", "txt", "plaintext", "plain": return TextosZona02a.t("markdown.texto")
        default: break
        }
        switch LenguajeRevision.de(valla: valla) {
        case .swift: return "Swift"
        case .rust: return "Rust"
        case .python: return "Python"
        case .javascript: return "JavaScript"
        case .typescript: return "TypeScript"
        case .tsx: return "TSX"
        case .json: return "JSON"
        case .html: return "HTML"
        case .css: return "CSS"
        case .scss: return "SCSS"
        case .c: return "C"
        case .cpp: return "C++"
        case .go: return "Go"
        case .java: return "Java"
        case .kotlin: return "Kotlin"
        case .shell: return "Bash"
        case .yaml: return "YAML"
        case .toml: return "TOML"
        case .markdown: return "Markdown"
        case .sql: return "SQL"
        case .gml: return "GML"
        case .desconocido: return valla
        }
    }
}

struct VistaBloqueCodigoChatVLM: View {
    let lenguaje: String?
    let contenido: String
    let copiado: Bool
    let copiar: () -> Void
    @State private var pintor = PintorCodigo()
    @Environment(\.colorScheme) private var esquema
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento

    var body: some View {
        let nombre = lenguaje.map(NombreLenguaje.visible)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Estilo.espacioControl) {
                Text(verbatim: nombre ?? TextosZona02a.t("markdown.codigo"))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1)
                Spacer(minLength: 0)
                BotonDiscretoChatVLM(titulo: TextosZona02a.t(copiado ? "markdown.copiado" : "comun.copiar"),
                                     icono: copiado ? .cabe : .copiar, accion: copiar)
                    .accessibilityLabel(TextosZona02a.t("markdown.copiar.accesible", nombre.map { TextosZona02a.t("markdown.copiar.accesible.lenguaje", $0) } ?? ""))
            }
            .animation(MovimientoBrida.fundido(.estandar, reducir: reducirMovimiento), value: copiado)
            .padding(.leading, Estilo.espacioGrupo)
            .padding([.trailing, .vertical], Estilo.espacioMicro)
            .background(Estilo.relleno)
            ReglaBrida()
            // El código va sobre el papel de la respuesta, que es sobre lo que se han medido sus colores.
            ScrollView(.horizontal) {
                Text(pintor.pintar(contenido, lenguaje: lenguaje.map(LenguajeRevision.de(valla:)) ?? .desconocido, oscuro: esquema == .dark))
                    .font(Estilo.codigoConversacion)
                    .foregroundStyle(Estilo.textoEnfasis)
                    .lineSpacing(4)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(Estilo.espacioGrupo)
                    .seleccionBrida()
            }
            .barrasBrida()
        }
        .marcoDeRespuesta()
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// El marco de lo que en una respuesta va aparte: un bloque de código o una tabla. Solo él lleva esquinas.
    func marcoDeRespuesta() -> some View {
        clipShape(Estilo.forma(.panel))
            .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: Estilo.grosorLinea).allowsHitTesting(false) }
    }
}
