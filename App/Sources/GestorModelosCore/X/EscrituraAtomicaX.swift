//
//  EscrituraAtomicaX.swift — publicación atómica de un archivo con permisos 0600
//
//  La usan el almacén de X y el buzón de la extensión de compartir: temporal nuevo con permisos
//  privados, escritura completa, fsync y cambio de nombre sobre el destino. Si algo falla, el
//  temporal se borra y el destino queda intacto.
//

import Darwin
import Foundation

enum EscrituraAtomicaX {
    /// `antesDePublicar` se ejecuta entre la escritura del temporal y el cambio de nombre: las
    /// pruebas simulan ahí un corte.
    static func publicar(_ datos: Data, en url: URL,
                         antesDePublicar: @Sendable () throws -> Void = {}) throws {
        let carpeta = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let temporal = carpeta.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try escribir(datos, en: temporal)
            try antesDePublicar()
            guard rename(temporal.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            unlink(temporal.path)
            throw error
        }
    }

    private static func escribir(_ datos: Data, en url: URL) throws {
        let descriptor = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(descriptor) }
        try datos.withUnsafeBytes { bytes in
            var escritos = 0
            while escritos < bytes.count {
                let cantidad = write(descriptor, bytes.baseAddress?.advanced(by: escritos), bytes.count - escritos)
                if cantidad < 0, errno == EINTR { continue }
                guard cantidad > 0 else { throw CocoaError(.fileWriteUnknown) }
                escritos += cantidad
            }
        }
        guard fsync(descriptor) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
