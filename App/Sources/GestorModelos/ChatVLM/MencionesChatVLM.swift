//
//  MencionesChatVLM.swift — adjuntar archivos reales escribiendo «@nombre» en el compositor
//
//  Solo salen archivos que existen: los de las colecciones de Documentos y las imágenes generadas.
//  Si lo que sigue a «@» no nombra ninguno (código pegado como «@decoradores», un correo o una
//  mención dentro de un bloque de código), no se propone nada.
//

import Foundation
import GestorModelosCore

/// Un archivo real al que se puede llegar con «@».
nonisolated struct MencionChatVLM: Identifiable, Equatable, Sendable {
    let url: URL
    let nombre: String
    /// Distingue la imagen de un documento para la fila del menú.
    let esImagen: Bool
    /// El nombre sin mayúsculas ni tildes: se compara con cada tecla y puede haber miles.
    let clave: String

    init(url: URL, nombre: String, esImagen: Bool) {
        self.url = url
        self.nombre = nombre
        self.esImagen = esImagen
        clave = MencionesChatVLM.clave(nombre)
    }

    var id: String { url.path }
}

nonisolated enum MencionesChatVLM {
    /// Extensiones que el chat sabe adjuntar: documentos legibles e imágenes admitidas.
    static let extensiones: Set<String> = ExtractorAdjuntoChatVLM.extensiones.union(ArchivoAdjuntoChatVLM.extensionesImagen)
    /// Las filas que caben en el menú.
    static let tope = 6

    static func clave(_ texto: String) -> String {
        texto.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    /// Archivos reales de las colecciones y de la galería, sin repetir, por nombre.
    static func candidatos(colecciones: [ColeccionDocumentos], galeria: [URL] = [],
                           existe: (URL) -> Bool = { archivoRegular($0) }) -> [MencionChatVLM] {
        var vistos = Set<String>()
        var salida: [MencionChatVLM] = []
        let rutas = colecciones.flatMap(\.rutas) + galeria.map(\.path)
        for ruta in rutas where !ruta.isEmpty {
            let url = URL(fileURLWithPath: ruta).standardizedFileURL
            let extensionArchivo = url.pathExtension.lowercased()
            guard extensiones.contains(extensionArchivo), !vistos.contains(url.path) else { continue }
            guard existe(url) else { continue }
            vistos.insert(url.path)
            salida.append(MencionChatVLM(url: url, nombre: url.lastPathComponent.precomposedStringWithCanonicalMapping,
                                        esImagen: ArchivoAdjuntoChatVLM.extensionesImagen.contains(extensionArchivo)))
        }
        return salida.sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
    }

    static func archivoRegular(_ url: URL) -> Bool {
        do {
            let valores = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return valores.isRegularFile == true && valores.isSymbolicLink != true
        } catch {
            return false   // no está o no se puede mirar: no se ofrece
        }
    }

    /// La consulta «@…» al final de lo escrito, si el último «@» abre una mención y no está en un bloque de código.
    static func consulta(en texto: String) -> String? {
        guard let arroba = texto.lastIndex(of: "@") else { return nil }
        if arroba > texto.startIndex {
            let antes = texto[texto.index(before: arroba)]
            guard antes.isWhitespace || antes.isNewline else { return nil }
        }
        let antesDelArroba = texto[..<arroba]
        guard antesDelArroba.components(separatedBy: "```").count % 2 == 1 else { return nil }
        let consulta = String(texto[texto.index(after: arroba)...])
        guard consulta.count <= 80, !consulta.contains(where: \.isNewline),
              !consulta.contains(where: { "@[]{}()<>#/\\|".contains($0) }) else { return nil }
        return consulta
    }

    /// Los archivos cuyo nombre empieza por lo escrito tras «@», sin distinguir mayúsculas ni tildes.
    static func sugerencias(en texto: String, candidatos: [MencionChatVLM]) -> [MencionChatVLM] {
        guard let consulta = consulta(en: texto) else { return [] }
        let prefijo = clave(consulta)
        return Array(candidatos.lazy.filter { prefijo.isEmpty || $0.clave.hasPrefix(prefijo) }.prefix(tope))
    }

    /// Lo que enseña la fila del menú: el nombre y, si dos archivos se llaman igual, la carpeta. Si también la carpeta se llama
    /// igual, las de encima que hagan falta para distinguirlos.
    static func etiqueta(_ archivo: MencionChatVLM, entre candidatos: [MencionChatVLM]) -> String {
        let suyas = Array(archivo.url.deletingLastPathComponent().pathComponents)
        let otras = candidatos.filter { $0.clave == archivo.clave && $0.url.path != archivo.url.path }
            .map { $0.url.deletingLastPathComponent().pathComponents }
        guard !otras.isEmpty else { return "@\(archivo.nombre)" }
        let niveles = (1...max(1, suyas.count)).first { nivel in !otras.contains { $0.suffix(nivel) == suyas.suffix(nivel) } }
        return "@\(archivo.nombre) — \(suyas.suffix(niveles ?? suyas.count).joined(separator: "/"))"
    }

    /// Quita la mención del final del borrador: el archivo ya queda adjunto en su ficha.
    static func quitarMencion(de texto: String) -> String {
        guard consulta(en: texto) != nil, let arroba = texto.lastIndex(of: "@") else { return texto }
        let antes = String(texto[..<arroba])
        return antes.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
