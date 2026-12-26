//
//  CompromisoAlmacenamiento.swift — reemplazo de varios archivos con punto de compromiso
//
//  `rutas.env`, la configuración de Brida y los motores deben cambiar juntos.
//  Ningún `os.replace` cubre varios archivos, así que el cambio se hace así:
//
//    1. Cada contenido se escribe en un temporal junto a su destino, con fsync.
//    2. Un diario `preparado` lista los pares destino → temporal (escrito atómicamente).
//    3. El diario pasa a `confirmado`. Este es el punto de compromiso.
//    4. Cada temporal se renombra sobre su destino (rename es atómico por archivo).
//    5. Se borra el diario.
//
//  Si el proceso se corta antes del paso 3, `recuperar` descarta los temporales y
//  nada cambia. Si se corta después, `recuperar` termina los renombrados que faltan.
//

import Foundation

/// Un archivo que debe quedar con este contenido.
public struct CambioArchivo: Sendable {
    public let destino: URL
    public let contenido: Data

    public init(destino: URL, contenido: Data) {
        self.destino = destino
        self.contenido = contenido
    }
}

public enum CompromisoAlmacenamiento {
    public enum Error: Swift.Error, Equatable {
        case diarioIlegible
        case interrumpido
    }

    enum Fase: String, Codable {
        case preparado
        case confirmado
    }

    struct Entrada: Codable, Equatable {
        let destino: String
        let temporal: String
    }

    struct Diario: Codable, Equatable {
        var fase: Fase
        var entradas: [Entrada]
    }

    /// Aplica los cambios. `tras` se llama después de cada renombrado con el índice
    /// ya completado: las pruebas la usan para simular un corte. Si lanza, el
    /// compromiso queda a medias y `recuperar` lo termina o lo descarta.
    public static func aplicar(_ cambios: [CambioArchivo], diario: URL,
                               antesDeConfirmar: (() throws -> Void)? = nil,
                               tras: ((Int) throws -> Void)? = nil) throws {
        let gestor = FileManager.default
        var entradas: [Entrada] = []
        // Temporales con fsync. Nada del destino se toca todavía.
        for cambio in cambios {
            let carpeta = cambio.destino.deletingLastPathComponent()
            try gestor.createDirectory(at: carpeta, withIntermediateDirectories: true)
            let temporal = carpeta.appendingPathComponent(".\(cambio.destino.lastPathComponent).almac-\(UUID().uuidString)")
            try escribirConSincronizacion(cambio.contenido, en: temporal)
            entradas.append(Entrada(destino: cambio.destino.path, temporal: temporal.path))
        }
        // Diario preparado, luego confirmado.
        var estado = Diario(fase: .preparado, entradas: entradas)
        try escribirDiario(estado, en: diario)
        try antesDeConfirmar?()
        estado.fase = .confirmado
        try escribirDiario(estado, en: diario)
        // Renombrados. Desde aquí, `recuperar` es la única vía válida.
        for (indice, entrada) in entradas.enumerated() {
            try renombrar(entrada.temporal, a: entrada.destino)
            try tras?(indice + 1)
        }
        try? gestor.removeItem(at: diario)
    }

    /// Termina o descarta un compromiso interrumpido. Devuelve `true` si había algo que hacer.
    @discardableResult
    public static func recuperar(diario: URL) throws -> Bool {
        let gestor = FileManager.default
        guard gestor.fileExists(atPath: diario.path) else { return false }
        guard let datos = try? Data(contentsOf: diario),
              let estado = try? JSONDecoder().decode(Diario.self, from: datos)
        else { throw Error.diarioIlegible }
        for entrada in estado.entradas where gestor.fileExists(atPath: entrada.temporal) {
            if estado.fase == .confirmado {
                try renombrar(entrada.temporal, a: entrada.destino)
            } else {
                try? gestor.removeItem(atPath: entrada.temporal)
            }
        }
        try gestor.removeItem(at: diario)
        return true
    }

    /// Escritura atómica de un solo archivo con permisos 0600 (temporal con fsync y `rename`).
    public static func escribirPrivado(_ datos: Data, en url: URL) throws {
        let temporal = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        do {
            try escribirConSincronizacion(datos, en: temporal)
            try renombrar(temporal.path, a: url.path)
        } catch {
            try? FileManager.default.removeItem(at: temporal)
            throw error
        }
    }

    private static func escribirConSincronizacion(_ datos: Data, en url: URL) throws {
        // 0600: configuración, raíces y `rutas.env` son del usuario; `rename` conserva el modo en el destino.
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw Error.interrumpido }
        defer { close(descriptor) }
        try datos.withUnsafeBytes { bytes in
            var escritos = 0
            while escritos < bytes.count {
                let n = write(descriptor, bytes.baseAddress! + escritos, bytes.count - escritos)
                guard n > 0 else { throw Error.interrumpido }
                escritos += n
            }
        }
        guard fsync(descriptor) == 0 else { throw Error.interrumpido }
    }

    private static func escribirDiario(_ estado: Diario, en url: URL) throws {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys]
        let datos = try codificador.encode(estado)
        let temporal = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        try escribirConSincronizacion(datos, en: temporal)
        try renombrar(temporal.path, a: url.path)
    }

    private static func renombrar(_ origen: String, a destino: String) throws {
        guard rename(origen, destino) == 0 else { throw Error.interrumpido }
    }
}
