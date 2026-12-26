//
//  ExportacionLoteGaleria.swift — copia en lote de generaciones a una carpeta
//
//  Copia los archivos tal cual, sin recodificar, y nunca sobrescribe: si el nombre
//  ya existe en el destino se añade un sufijo numérico. Un fallo en un archivo no
//  detiene el lote; se devuelve la lista de lo que no se pudo copiar.
//

import Foundation
import GestorModelosCore

nonisolated enum ExportacionLoteGaleria {
    struct Fuente: Equatable, Sendable {
        let origen: URL
        let nombre: String
    }

    struct Resultado: Equatable, Sendable {
        let copiados: [URL]
        let fallidos: [String]
        let cancelada: Bool
    }

    struct Progreso: Equatable, Sendable {
        let archivosCompletados: Int
        let archivosTotales: Int
        let bytesCopiados: Int64
        let bytesTotales: Int64
        let nombreActual: String?

        var fraccion: Double {
            if bytesTotales > 0 { return min(1, Double(bytesCopiados) / Double(bytesTotales)) }
            guard archivosTotales > 0 else { return 0 }
            return min(1, Double(archivosCompletados) / Double(archivosTotales))
        }
    }

    /// La copia se ejecuta en una tarea de utilidad y publica progreso por archivo y por bloque.
    /// Cada archivo se escribe en un temporal y aparece con su nombre final solo al terminar.
    static func exportar(
        _ fuentes: [Fuente],
        a carpeta: URL,
        alProgresar: (@Sendable (Progreso) -> Void)? = nil
    ) async throws -> Resultado {
        let tarea = Task.detached(priority: .utility) {
            try exportarEnSegundoPlano(fuentes, a: carpeta, alProgresar: alProgresar)
        }
        return try await withTaskCancellationHandler {
            try await tarea.value
        } onCancel: {
            tarea.cancel()
        }
    }

    private static func exportarEnSegundoPlano(
        _ fuentes: [Fuente],
        a carpeta: URL,
        alProgresar: (@Sendable (Progreso) -> Void)?
    ) throws -> Resultado {
        var copiados: [URL] = []
        var fallidos: [String] = []
        var bytesCopiados: Int64 = 0
        let bytesTotales = fuentes.reduce(into: Int64.zero) { total, fuente in
            total += ((try? FileManager.default.attributesOfItem(atPath: fuente.origen.path)[.size]) as? NSNumber)?.int64Value ?? 0
        }
        alProgresar?(Progreso(archivosCompletados: 0, archivosTotales: fuentes.count,
                              bytesCopiados: 0, bytesTotales: bytesTotales, nombreActual: nil))

        for (indice, fuente) in fuentes.enumerated() {
            do {
                try comprobarCancelacion()
            } catch is CancellationError {
                return Resultado(copiados: copiados, fallidos: fallidos, cancelada: true)
            }
            do {
                let resultado = try copiarAtomico(fuente, a: carpeta) { bytes in
                    bytesCopiados += bytes
                    alProgresar?(Progreso(archivosCompletados: indice, archivosTotales: fuentes.count,
                                          bytesCopiados: bytesCopiados, bytesTotales: bytesTotales,
                                          nombreActual: fuente.nombre))
                }
                copiados.append(resultado)
                alProgresar?(Progreso(archivosCompletados: copiados.count, archivosTotales: fuentes.count,
                                      bytesCopiados: bytesCopiados, bytesTotales: bytesTotales,
                                      nombreActual: fuente.nombre))
            } catch is CancellationError {
                return Resultado(copiados: copiados, fallidos: fallidos, cancelada: true)
            } catch {
                fallidos.append(fuente.nombre)
                alProgresar?(Progreso(archivosCompletados: copiados.count, archivosTotales: fuentes.count,
                                      bytesCopiados: bytesCopiados, bytesTotales: bytesTotales,
                                      nombreActual: fuente.nombre))
            }
        }
        return Resultado(copiados: copiados, fallidos: fallidos, cancelada: false)
    }

    private static func copiarAtomico(_ fuente: Fuente, a carpeta: URL,
                                      alCopiarBytes: (Int64) -> Void) throws -> URL {
        let gestor = FileManager.default
        let temporal = carpeta.appendingPathComponent(".brida-lote-\(UUID().uuidString).partial")
        guard gestor.createFile(atPath: temporal.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? gestor.removeItem(at: temporal) }

        let entrada = try FileHandle(forReadingFrom: fuente.origen)
        let salida: FileHandle
        do {
            salida = try FileHandle(forWritingTo: temporal)
        } catch {
            try? entrada.close()
            throw error
        }
        defer {
            try? entrada.close()
            try? salida.close()
        }

        while true {
            try comprobarCancelacion()
            guard let bloque = try entrada.read(upToCount: 1024 * 1024), !bloque.isEmpty else { break }
            try salida.write(contentsOf: bloque)
            alCopiarBytes(Int64(bloque.count))
#if BRIDA_PRUEBAS
            retardoUITestSiConfigurado()
#endif
        }
        try comprobarCancelacion()
        try salida.synchronize()

        let destino = try moverSinSobrescribir(temporal, nombre: fuente.nombre, a: carpeta)
        if let permisos = try? gestor.attributesOfItem(atPath: fuente.origen.path)[.posixPermissions] as? NSNumber {
            // Conserva los permisos del original; si no se pueden aplicar, queda registrado.
            PermisosBrida.restringir(destino, a: permisos.intValue, motivo: "permisos del original en la exportación de galería")
        } else {
            PermisosBrida.restringir(destino, a: 0o600, motivo: "exportación de galería sin permisos legibles en el original")
        }
        return destino
    }

    private static func moverSinSobrescribir(_ temporal: URL, nombre: String, a carpeta: URL) throws -> URL {
        let base = (nombre as NSString).deletingPathExtension
        let ext = (nombre as NSString).pathExtension
        var numero = 1
        while true {
            try comprobarCancelacion()
            let nombreCandidato = numero == 1 ? nombre : (ext.isEmpty ? "\(base)-\(numero)" : "\(base)-\(numero).\(ext)")
            let destino = carpeta.appendingPathComponent(nombreCandidato)
            do {
                try FileManager.default.moveItem(at: temporal, to: destino)
                return destino
            } catch {
                guard FileManager.default.fileExists(atPath: destino.path) else { throw error }
                numero += 1
            }
        }
    }

#if BRIDA_PRUEBAS
    /// Mantiene visible el progreso el tiempo suficiente para que XCTest pueda
    /// observarlo y cancelar una copia real por bloques.
    private static func retardoUITestSiConfigurado() {
        guard RanuraPruebasBrida.esBundle(Bundle.main.bundleIdentifier),
              let milisegundos = ProcessInfo.processInfo.environment["BRIDA_UITEST_EXPORT_DELAY_MS"]
                .flatMap(Int.init), (1...250).contains(milisegundos) else { return }
        Thread.sleep(forTimeInterval: Double(milisegundos) / 1_000)
    }
#endif

    private static func comprobarCancelacion() throws {
        if Task.isCancelled { throw CancellationError() }
    }

    static func nombre(para jobId: String, archivo: String) -> String {
        let identificador = String(jobId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }.prefix(48))
        return "\(identificador.isEmpty ? "generacion" : identificador)-\(URL(fileURLWithPath: archivo).lastPathComponent)"
    }

    /// Una fuente por archivo de la generación, con su `jobId` en el nombre y sin repetir rutas.
    static func fuentes(jobId: String, rutas: [String]) -> [Fuente] {
        var vistas = Set<String>()
        return rutas.compactMap { ruta in
            let url = URL(fileURLWithPath: ruta).standardizedFileURL
            guard vistas.insert(url.path).inserted else { return nil }
            return Fuente(origen: url, nombre: nombre(para: jobId, archivo: url.lastPathComponent))
        }
    }

    /// `foto.png`, después `foto-2.png`, `foto-3.png`… sin pisar ningún archivo existente.
    static func destinoLibre(para nombre: String, en carpeta: URL,
                             gestor: FileManager = .default) -> URL {
        let base = (nombre as NSString).deletingPathExtension
        let extensionArchivo = (nombre as NSString).pathExtension
        var candidato = carpeta.appendingPathComponent(nombre)
        var n = 2
        while gestor.fileExists(atPath: candidato.path) {
            let con = base + "-\(n)"
            candidato = carpeta.appendingPathComponent(extensionArchivo.isEmpty ? con : con + "." + extensionArchivo)
            n += 1
        }
        return candidato
    }
}
