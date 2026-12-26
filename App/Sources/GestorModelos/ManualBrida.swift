//
//  ManualBrida.swift — manual integrado de Brida
//
//  MANUAL.md viaja dentro del bundle (empaquetar.sh lo copia a
//  Contents/Resources). Aquí vive la lectura, el troceado por secciones y la
//  búsqueda que comparten la ventana del manual y la Ayuda de macOS.
//

import Foundation
import GestorModelosCore

/// Una sección `##` del manual, con su markdown ya sin el título.
nonisolated struct SeccionManual: Identifiable, Equatable, Sendable {
    let id: String
    let titulo: String
    let markdown: String
}

/// Manual de la aplicación. El contenido no se duplica: se lee del archivo
/// que el empaquetado deja en el bundle.
nonisolated enum ManualBrida {
    static let nombreArchivo = "MANUAL"
    static var nombreLibro: String { TextosZona02b.texto("zona02b.manualbridaswift.001") }
    static let identificadorVentana = "manual-brida"
    static var tituloVentana: String { TextosZona02b.texto("zona02b.manualbridaswift.002") }

    static var mensajeAusente: String { TextosZona02b.texto("zona02b.manualbridaswift.003") }

    struct Contenido: Sendable {
        let texto: String?
        let secciones: [SeccionManual]

        var disponible: Bool { texto != nil }
    }

    /// El manual en el idioma de Brida; se lee al abrir la ventana y pesa menos de 100 KB.
    static var contenido: Contenido { contenido(locale: IdiomaApp.localeActiva) }

    static func contenido(locale: Locale) -> Contenido {
        let leido = texto(en: .main, locale: locale)
        return Contenido(texto: leido, secciones: leido.map { secciones($0, locale: locale) } ?? [])
    }

    static func url(en bundle: Bundle = .main, locale: Locale = IdiomaApp.localeActiva) -> URL? {
        let codigo = IdiomaApp.codigoCatalogo(for: locale)
        if let lproj = bundle.url(forResource: codigo, withExtension: "lproj") {
            let localizada = lproj.appendingPathComponent("\(nombreArchivo).md")
            if FileManager.default.fileExists(atPath: localizada.path) { return localizada }
        }
        if let url = bundle.url(forResource: nombreArchivo, withExtension: "md") {
            return url
        }
        guard let recursos = bundle.resourceURL else { return nil }
        let candidato = recursos.appendingPathComponent("MANUAL.md")
        return FileManager.default.fileExists(atPath: candidato.path) ? candidato : nil
    }

    static func texto(en bundle: Bundle = .main, locale: Locale = IdiomaApp.localeActiva) -> String? {
        texto(desde: url(en: bundle, locale: locale))
    }

    static func texto(desde url: URL?) -> String? {
        guard let url else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Trocea el manual por títulos `##`. El texto anterior al primer título es
    /// la introducción («inicio»), y el `#` inicial del documento no se repite.
    /// Los `##` dentro de un bloque de código no abren sección.
    static func secciones(_ texto: String, locale: Locale = IdiomaApp.localeActiva) -> [SeccionManual] {
        let normalizado = texto.replacingOccurrences(of: "\r\n", with: "\n")
        var introduccion: [String] = []
        var tituloActual: String?
        var lineasActuales: [String] = []
        var resultado: [SeccionManual] = []
        var enCodigo = false
        var usados: [String: Int] = [:]

        func cerrarSeccion() {
            guard let titulo = tituloActual else { return }
            let base = identificador(titulo)
            let veces = (usados[base] ?? 0) + 1
            usados[base] = veces
            let id = veces == 1 ? base : "\(base)-\(veces)"
            let markdown = lineasActuales.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            resultado.append(SeccionManual(id: id, titulo: titulo, markdown: markdown))
        }

        for crudo in normalizado.split(separator: "\n", omittingEmptySubsequences: false) {
            let linea = String(crudo)
            if linea.hasPrefix("```") { enCodigo.toggle() }
            if !enCodigo, linea.hasPrefix("## ") {
                cerrarSeccion()
                tituloActual = String(linea.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                lineasActuales = []
                continue
            }
            if tituloActual == nil {
                if !enCodigo, linea.hasPrefix("# ") { continue }
                introduccion.append(linea)
            } else {
                lineasActuales.append(linea)
            }
        }
        cerrarSeccion()

        let textoIntroduccion = introduccion.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !textoIntroduccion.isEmpty {
            resultado.insert(
                SeccionManual(id: "inicio", titulo: TextosZona02b.texto("zona02b.manualbridaswift.004"), markdown: textoIntroduccion),
                at: 0
            )
        }
        if resultado.isEmpty {
            let todo = normalizado.trimmingCharacters(in: .whitespacesAndNewlines)
            if !todo.isEmpty {
                resultado = [SeccionManual(id: "inicio", titulo: TextosZona02b.texto("zona02b.manualbridaswift.004"), markdown: todo)]
            }
        }
        return resultado
    }

    /// Filtro de la caja de búsqueda: título y cuerpo, sin distinguir mayúsculas
    /// ni tildes («galeria» encuentra «Galería»).
    static func filtrar(_ consulta: String, en secciones: [SeccionManual]) -> [SeccionManual] {
        let texto = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !texto.isEmpty else { return secciones }
        let patron = plegado(texto)
        return secciones.filter { plegado($0.titulo + "\n" + $0.markdown).contains(patron) }
    }

    /// Identificador estable y sin tildes para anclas y nombres de página.
    static func identificador(_ titulo: String) -> String {
        var salida = ""
        var guionPendiente = false
        for scalar in plegado(titulo).unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                salida.unicodeScalars.append(scalar)
                guionPendiente = false
            } else if !salida.isEmpty, !guionPendiente {
                salida.append("-")
                guionPendiente = true
            }
        }
        while salida.hasSuffix("-") { salida.removeLast() }
        return salida.isEmpty ? "seccion" : salida
    }

    /// `true` cuando el bundle declara un libro de Ayuda de macOS registrable.
    static func tieneLibroDeAyuda(en bundle: Bundle = .main) -> Bool {
        guard let info = bundle.infoDictionary else { return false }
        let carpeta = (info["CFBundleHelpBookFolder"] as? String)?.isEmpty == false
        let nombre = (info["CFBundleHelpBookName"] as? String)?.isEmpty == false
        return carpeta && nombre
    }

    private static func plegado(_ texto: String) -> String {
        texto.folding(options: [.diacriticInsensitive, .caseInsensitive],
                      locale: Locale(identifier: "es"))
    }
}
