//
//  GeneradorAyudaBrida.swift — libro de Ayuda de macOS desde MANUAL.md
//
//  El menú Ayuda de macOS solo muestra su buscador cuando la app declara un
//  Help Book. `empaquetar.sh` ejecuta este modo del propio binario antes de
//  firmar: escribe Contents/Resources/Brida.help con una página por sección y
//  `hiutil` construye el índice. Sin interfaz, sin red y sin escribir fuera del
//  bundle de salida.
//

import Foundation
import GestorModelosCore

nonisolated enum GeneradorAyudaBrida {
    static let argumentoSalida = "--generar-ayuda="
    static let argumentoManual = "--manual="
    static let carpetaLibro = "Brida.help"

    struct ErrorGeneracion: LocalizedError {
        let mensaje: String
        var errorDescription: String? { mensaje }
    }

    /// Punto de entrada desatendido. Sin `--generar-ayuda=` no hace nada.
    static func ejecutarSiSePide(_ argumentos: [String] = CommandLine.arguments) {
        guard let salida = valor(argumentoSalida, en: argumentos), !salida.isEmpty else { return }
        guard let manual = valor(argumentoManual, en: argumentos), !manual.isEmpty else {
            fallar(TextosZona02e.t("ayuda.cli.falta-manual"))
        }
        do {
            let destino = URL(fileURLWithPath: salida, isDirectory: true)
            var secciones = 0
            for (codigo, ruta) in manuales(junto: URL(fileURLWithPath: manual)) {
                secciones = try generar(manual: String(contentsOf: ruta, encoding: .utf8), en: destino,
                                        locale: Locale(identifier: codigo))
            }
            print(TextosZona02e.t("ayuda.cli.generada", "\(secciones)", salida))
            exit(0)
        } catch {
            fallar(error.localizedDescription)
        }
    }

    /// El manual en español y sus traducciones: `MANUAL.md`, `MANUAL.en.md`, `MANUAL.zh-Hans.md`.
    static func manuales(junto original: URL) -> [(codigo: String, ruta: URL)] {
        let nombre = original.deletingPathExtension().lastPathComponent
        let carpeta = original.deletingLastPathComponent()
        return [("es", original)] + ["en", "zh-Hans"].compactMap { codigo in
            let ruta = carpeta.appendingPathComponent("\(nombre).\(codigo).md")
            return FileManager.default.fileExists(atPath: ruta.path) ? (codigo, ruta) : nil
        }
    }

    /// Escribe el libro en un idioma y devuelve cuántas secciones publicó. El español crea el
    /// libro desde cero; los demás añaden su carpeta.
    @discardableResult
    static func generar(manual: String, en destino: URL, locale: Locale = Locale(identifier: "es")) throws -> Int {
        let secciones = ManualBrida.secciones(manual, locale: locale)
        guard !secciones.isEmpty else {
            throw ErrorGeneracion(mensaje: TextosZona02e.t("ayuda.cli.manual-sin-secciones", locale: locale))
        }
        let gestor = FileManager.default
        let codigo = IdiomaApp.codigoCatalogo(for: locale)
        if codigo == "es", gestor.fileExists(atPath: destino.path) {
            try gestor.removeItem(at: destino)
        }
        let nombreAyuda = TextosZona02e.t("ayuda.manual.nombre", locale: locale)
        let recursos = destino
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("\(codigo).lproj", isDirectory: true)
        try gestor.createDirectory(at: recursos, withIntermediateDirectories: true)

        // Cada idioma lleva el título del libro en su `InfoPlist.strings`; el `Info.plist` es común.
        let titulos = ["CFBundleName": nombreAyuda, "HPDBookTitle": nombreAyuda]
        try PropertyListSerialization.data(fromPropertyList: titulos, format: .xml, options: 0)
            .write(to: recursos.appendingPathComponent("InfoPlist.strings"), options: .atomic)
        let nombreComun = TextosZona02e.t("ayuda.manual.nombre", locale: Locale(identifier: "es"))
        let plist: [String: Any] = [
            "CFBundleDevelopmentRegion": "es",
            "CFBundleIdentifier": "\(IdentidadBrida.aplicacion).ayuda",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": nombreComun,
            "CFBundlePackageType": "BNDL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleSignature": "hbwr",
            "HPDBookAccessPath": "index.html",
            "HPDBookIndexPath": "search.helpindex",
            "HPDBookTitle": nombreComun,
            "HPDBookType": "3",
        ]
        let datos = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try datos.write(to: destino.appendingPathComponent("Contents/Info.plist"), options: .atomic)

        let introduccion = secciones.first(where: { $0.id == "inicio" })
        let capitulos = secciones.filter { $0.id != "inicio" }
        try escribir(htmlIndice(introduccion: introduccion, capitulos: capitulos, locale: locale),
                     en: recursos.appendingPathComponent("index.html"))
        for capitulo in capitulos {
            try escribir(htmlSeccion(capitulo, locale: locale), en: recursos.appendingPathComponent("\(capitulo.id).html"))
        }
        return capitulos.count
    }

    static func htmlIndice(introduccion: SeccionManual?, capitulos: [SeccionManual], locale: Locale = IdiomaApp.localeActiva) -> String {
        var cuerpo = "<a name=\"inicio\"></a>\n"
        if let introduccion, !introduccion.markdown.isEmpty {
            cuerpo += convertirAMarkdownAHtml(introduccion.markdown)
        }
        cuerpo += "<h2>\(TextosZona02e.t("ayuda.manual.secciones", locale: locale))</h2>\n<ul>\n"
        for capitulo in capitulos {
            cuerpo += "<li><a href=\"\(escapar(capitulo.id)).html\">\(escapar(capitulo.titulo))</a></li>\n"
        }
        cuerpo += "</ul>\n"
        let nombreAyuda = TextosZona02e.t("ayuda.manual.nombre", locale: locale)
        return pagina(titulo: nombreAyuda,
                      appleTitle: nombreAyuda,
                      cuerpo: cuerpo, locale: locale)
    }

    static func htmlSeccion(_ seccion: SeccionManual, locale: Locale = IdiomaApp.localeActiva) -> String {
        let nombreAyuda = TextosZona02e.t("ayuda.manual.nombre", locale: locale)
        let navegacion = "<p><a href=\"index.html\">\(escapar(TextosZona02e.t("ayuda.manual.volver", nombreAyuda, locale: locale)))</a></p>\n"
        let cuerpo = "<a name=\"\(escapar(seccion.id))\"></a>\n<h1>\(escapar(seccion.titulo))</h1>\n"
            + convertirAMarkdownAHtml(seccion.markdown)
            + "\n" + navegacion
        return pagina(titulo: "\(seccion.titulo) — \(nombreAyuda)",
                      appleTitle: seccion.titulo,
                      cuerpo: cuerpo, locale: locale)
    }

    static func pagina(titulo: String, appleTitle: String, cuerpo: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        let idioma = IdiomaApp.codigoCatalogo(for: locale)
        return """
        <!DOCTYPE html>
        <html lang="\(idioma)">
        <head>
        <meta charset="utf-8">
        <meta name="AppleTitle" content="\(escapar(appleTitle))">
        <meta name="AppleFont" content="Helvetica">
        <title>\(escapar(titulo))</title>
        </head>
        <body>
        \(cuerpo)</body>
        </html>
        """
    }

    /// Conversión mínima y sin dependencias: títulos, párrafos, listas,
    /// tablas y énfasis. Todo el texto se escapa antes de crear etiquetas.
    static func convertirAMarkdownAHtml(_ markdown: String) -> String {
        let lineas = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        var salida: [String] = []
        var enLista = false
        var enCodigo = false

        func cerrarLista() {
            if enLista {
                salida.append("</ul>")
                enLista = false
            }
        }

        for lineaCruda in lineas {
            let linea = lineaCruda.trimmingCharacters(in: .whitespaces)
            if linea.hasPrefix("```") || linea.hasPrefix("~~~") {
                cerrarLista()
                enCodigo.toggle()
                continue
            }
            if enCodigo {
                salida.append("<pre>\(escapar(linea))</pre>")
                continue
            }
            if linea.isEmpty {
                cerrarLista()
                continue
            }
            if linea.hasPrefix("### ") {
                cerrarLista()
                salida.append("<h3>\(enLinea(String(linea.dropFirst(4))))</h3>")
            } else if linea.hasPrefix("## ") {
                cerrarLista()
                salida.append("<h2>\(enLinea(String(linea.dropFirst(3))))</h2>")
            } else if linea.hasPrefix("# ") {
                cerrarLista()
                salida.append("<h1>\(enLinea(String(linea.dropFirst(2))))</h1>")
            } else if linea.hasPrefix("- ") || linea.hasPrefix("* ") {
                if !enLista { salida.append("<ul>"); enLista = true }
                salida.append("<li>\(enLinea(String(linea.dropFirst(2))))</li>")
            } else if esFilaDeTabla(linea) {
                cerrarLista()
                let celdas = linea.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .filter { !esSeparadorDeTabla($0) }
                if !celdas.isEmpty {
                    salida.append("<p class=\"fila\">\(enLinea(celdas.joined(separator: " · ")))</p>")
                }
            } else {
                cerrarLista()
                salida.append("<p>\(enLinea(linea))</p>")
            }
        }
        cerrarLista()
        return salida.joined(separator: "\n") + "\n"
    }

    static func escapar(_ texto: String) -> String {
        texto
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - Interno

    private static func escribir(_ texto: String, en url: URL) throws {
        try Data(texto.utf8).write(to: url, options: .atomic)
    }

    private static func enLinea(_ texto: String) -> String {
        var resultado = escapar(texto)
        resultado = reemplazar(#"\*\*([^*]+)\*\*"#, en: resultado, con: "<strong>$1</strong>")
        resultado = reemplazar(#"`([^`]+)`"#, en: resultado, con: "<code>$1</code>")
        return resultado
    }

    private static func reemplazar(_ patron: String, en texto: String, con plantilla: String) -> String {
        guard let expresion = try? NSRegularExpression(pattern: patron) else { return texto }
        let rango = NSRange(texto.startIndex..., in: texto)
        return expresion.stringByReplacingMatches(in: texto, range: rango, withTemplate: plantilla)
    }

    private static func esFilaDeTabla(_ linea: String) -> Bool {
        linea.hasPrefix("|") && linea.hasSuffix("|") && linea.filter { $0 == "|" }.count >= 2
    }

    private static func esSeparadorDeTabla(_ celda: String) -> Bool {
        !celda.isEmpty && celda.allSatisfy { $0 == "-" || $0 == ":" }
    }

    private static func valor(_ prefijo: String, en argumentos: [String]) -> String? {
        for argumento in argumentos where argumento.hasPrefix(prefijo) {
            return String(argumento.dropFirst(prefijo.count))
        }
        return nil
    }

    private static func fallar(_ mensaje: String) -> Never {
        FileHandle.standardError.write(Data("ayuda: \(mensaje)\n".utf8))
        exit(1)
    }
}
