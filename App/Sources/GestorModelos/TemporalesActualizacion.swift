//
//  TemporalesActualizacion.swift — nombres y limpieza de los temporales de la actualización
//
//  Un temporal vive junto a su destino como `.<nombre>.tmp-<UUID>`: oculto, en el mismo volumen y
//  reconocible sin dudas. Si un corte lo deja atrás, el arranque lo borra cuando pasa de una hora.
//  Los respaldos y cualquier otro archivo quedan siempre fuera.
//

import Darwin
import Foundation
import GestorModelosCore
import os

nonisolated enum TemporalesActualizacion {
    static let edadMaxima: TimeInterval = 3600
    private static let prefijoRegistro = "brida-actualizacion-"
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "actualizacion")

    static func hermano(de destino: URL) -> URL {
        destino.deletingLastPathComponent()
            .appendingPathComponent(".\(destino.lastPathComponent).tmp-\(UUID().uuidString)")
    }

    static func registroDeProceso(en carpeta: URL) -> URL {
        carpeta.appendingPathComponent("\(prefijoRegistro)\(UUID().uuidString).log")
    }

    /// Nombre del destino al que pertenece un temporal, o `nil` si el nombre no es de un temporal.
    static func destino(deTemporal nombre: String) -> String? {
        guard nombre.hasPrefix("."), let marca = nombre.range(of: ".tmp-", options: .backwards),
              UUID(uuidString: String(nombre[marca.upperBound...])) != nil else { return nil }
        let destino = nombre[..<marca.lowerBound].dropFirst()
        return destino.isEmpty ? nil : String(destino)
    }

    /// Borra los temporales propios con más de una hora: copias de la app junto a la instalada,
    /// descargas a medias y registros de proceso. Sin `app` no se mira ninguna copia de la app. Un
    /// fallo no impide seguir con los demás.
    @discardableResult
    static func barrer(app: URL?, descargas: URL, registros: URL, ahora: Date = Date()) -> [URL] {
        var candidatos: [URL] = []
        if let app {
            candidatos += contenido(app.deletingLastPathComponent()).filter {
                destino(deTemporal: $0.lastPathComponent) == app.lastPathComponent && tipo($0) == S_IFDIR
            }
        }
        candidatos += contenido(descargas).filter { tipo($0) == S_IFDIR }.flatMap(contenido).filter {
            destino(deTemporal: $0.lastPathComponent) != nil && tipo($0) == S_IFREG
        }
        candidatos += contenido(registros).filter { esRegistro($0.lastPathComponent) && tipo($0) == S_IFREG }
        return candidatos.filter { antiguo($0, ahora: ahora) && borrar($0) }
    }

    /// Borra un temporal propio; si no puede, lo anota y lo deja para el siguiente arranque.
    @discardableResult
    static func borrar(_ url: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch CocoaError.fileNoSuchFile {
            return false
        } catch {
            registro.error("No se pudo borrar un temporal de actualización: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    static func borrarTodo(en carpeta: URL, salvo nombre: String) {
        contenido(carpeta).filter { $0.lastPathComponent != nombre }.forEach { borrar($0) }
    }

    private static func esRegistro(_ nombre: String) -> Bool {
        guard nombre.hasPrefix(prefijoRegistro), nombre.hasSuffix(".log") else { return false }
        return UUID(uuidString: String(nombre.dropFirst(prefijoRegistro.count).dropLast(4))) != nil
    }

    private static func contenido(_ carpeta: URL) -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            registro.error("No se pudo revisar una carpeta de actualización: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private static func estado(_ url: URL) -> stat? {
        var datos = stat()
        return lstat(url.path, &datos) == 0 ? datos : nil
    }

    private static func tipo(_ url: URL) -> mode_t? { estado(url).map { $0.st_mode & S_IFMT } }

    /// Una copia conserva la fecha de modificación del original, así que también cuenta la de cambio.
    private static func antiguo(_ url: URL, ahora: Date) -> Bool {
        guard let datos = estado(url) else { return false }
        let reciente = max(datos.st_mtimespec.tv_sec, datos.st_ctimespec.tv_sec)
        return ahora.timeIntervalSince1970 - TimeInterval(reciente) > edadMaxima
    }
}
