//
//  RepositorioGlosarioPrompt.swift — persistencia, exportación e importación seguras del
//  glosario de términos fijados del Estudio
//
//  Guarda un único JSON versionado bajo `AlmacenBrida.base()/estudio/glosario-prompt.json`
//  con permisos 0700/0600, escritura atómica y validación estricta de symlinks, tamaño y
//  esquema. La lectura nunca crea carpetas ni escribe a disco.
//

import Foundation
import GestorModelosCore

nonisolated protocol RepositorioGlosarioPromptProtocolo: Sendable {
    func cargar() throws -> DocumentoGlosarioPrompt?
    func guardar(_ documento: DocumentoGlosarioPrompt) throws
    func exportar(_ documento: DocumentoGlosarioPrompt, a url: URL) throws
    func importar(desde url: URL) throws -> DocumentoGlosarioPrompt
    func apartarArchivoDanado(fecha: Date) -> URL?
    /// El archivo que también cambia el Asistente; `nil` si el repositorio no está en el disco.
    var archivoCompartido: URL? { get }
}

extension RepositorioGlosarioPromptProtocolo {
    nonisolated func apartarArchivoDanado(fecha: Date = .now) -> URL? { nil }
    nonisolated var archivoCompartido: URL? { nil }
}

nonisolated struct RepositorioGlosarioPrompt: RepositorioGlosarioPromptProtocolo {
    static let limiteBytes = 2 * 1024 * 1024

    @RutaDeBrida var directorio: URL

    /// Comprueba un cambio sin escribirlo: lo que enseña el Asistente antes de que la persona lo apruebe.
    private let ensayo: Bool

    init(directorio: URL? = nil, ensayo: Bool = false) {
        self.ensayo = ensayo
        _directorio = RutaDeBrida((directorio ?? AlmacenBrida.base().appendingPathComponent("estudio", isDirectory: true))
            .standardizedFileURL)
    }

    var archivo: URL {
        directorio.appendingPathComponent("glosario-prompt.json", isDirectory: false)
    }

    var archivoCompartido: URL? { archivo }

    func cargar() throws -> DocumentoGlosarioPrompt? {
        let fm = FileManager.default
        if fm.fileExists(atPath: directorio.path) {
            try validarDirectorio()
        }
        guard fm.fileExists(atPath: archivo.path) || esEnlaceSimbolico(archivo) else { return nil }
        return try leerDocumento(en: archivo)
    }

    func guardar(_ documento: DocumentoGlosarioPrompt) throws {
        guard documento.esValido else { throw ErrorGlosarioPrompt.datosInvalidos }
        guard !ensayo else { return }
        try prepararDirectorio()
        let datos = try codificar(documento, bonito: false)
        guard datos.count <= Self.limiteBytes else { throw ErrorGlosarioPrompt.archivoInvalido }
        do {
            try datos.write(to: archivo, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
        } catch {
            throw ErrorGlosarioPrompt.escrituraFallida(error.localizedDescription)
        }
    }

    func exportar(_ documento: DocumentoGlosarioPrompt, a destino: URL) throws {
        var exportable = documento
        exportable.exportadoEn = .now
        guard exportable.esValido else { throw ErrorGlosarioPrompt.datosInvalidos }

        let url = destino.standardizedFileURL
        let acceso = url.startAccessingSecurityScopedResource()
        defer { if acceso { url.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) || esEnlaceSimbolico(url) {
            let valores = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard valores?.isSymbolicLink != true, valores?.isRegularFile == true else {
                throw ErrorGlosarioPrompt.archivoInvalido
            }
        }
        let datos = try codificar(exportable, bonito: true)
        guard datos.count <= Self.limiteBytes else { throw ErrorGlosarioPrompt.archivoInvalido }
        do {
            try datos.write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw ErrorGlosarioPrompt.escrituraFallida(error.localizedDescription)
        }
    }

    func importar(desde origen: URL) throws -> DocumentoGlosarioPrompt {
        let url = origen.standardizedFileURL
        let acceso = url.startAccessingSecurityScopedResource()
        defer { if acceso { url.stopAccessingSecurityScopedResource() } }
        return try leerDocumento(en: url)
    }

    func apartarArchivoDanado(fecha: Date = .now) -> URL? { AlmacenBrida.apartarDanado(archivo, fecha: fecha) }

    // MARK: - Auxiliares

    private func esEnlaceSimbolico(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private func leerDocumento(en url: URL) throws -> DocumentoGlosarioPrompt {
        let valores: URLResourceValues
        do {
            valores = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        } catch {
            throw ErrorGlosarioPrompt.archivoInvalido
        }
        guard valores.isRegularFile == true,
              valores.isSymbolicLink != true,
              let tamano = valores.fileSize, tamano > 0, tamano <= Self.limiteBytes else {
            throw ErrorGlosarioPrompt.archivoInvalido
        }
        let datos: Data
        do {
            datos = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw ErrorGlosarioPrompt.archivoInvalido
        }
        guard datos.count <= Self.limiteBytes else { throw ErrorGlosarioPrompt.archivoInvalido }
        guard String(data: datos, encoding: .utf8) != nil else { throw ErrorGlosarioPrompt.archivoInvalido }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let documento: DocumentoGlosarioPrompt
        do {
            documento = try decoder.decode(DocumentoGlosarioPrompt.self, from: datos)
        } catch {
            throw ErrorGlosarioPrompt.archivoInvalido
        }
        guard documento.esValido else { throw ErrorGlosarioPrompt.archivoInvalido }
        return documento
    }

    private func codificar(_ documento: DocumentoGlosarioPrompt, bonito: Bool) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = bonito ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        do {
            return try encoder.encode(documento)
        } catch {
            throw ErrorGlosarioPrompt.datosInvalidos
        }
    }

    private func prepararDirectorio() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directorio.path) {
            do {
                try fm.createDirectory(at: directorio, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
            } catch {
                throw ErrorGlosarioPrompt.escrituraFallida(error.localizedDescription)
            }
        }
        try validarDirectorio()
    }

    private func validarDirectorio() throws {
        let valores: URLResourceValues
        do {
            valores = try directorio.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        } catch {
            throw ErrorGlosarioPrompt.archivoInvalido
        }
        guard valores.isDirectory == true, valores.isSymbolicLink != true else {
            throw ErrorGlosarioPrompt.archivoInvalido
        }
    }
}
