//
//  GeneracionesBarra.swift — generaciones guardadas y en curso, del registro de trabajos
//
//  Cada trabajo vive en `estado/trabajos/<id>.json`. Las generaciones completadas
//  son las de tipo `generar` y estado `completado`; las en curso son `preparado` o
//  `en_curso`, con su progreso si el trabajo lo publica. La lectura es en proceso y
//  se reutiliza mientras el directorio no cambie: una pasada no recorre la galería
//  ni lanza ningún proceso.
//

import Foundation
import GestorModelosCore

public struct GeneracionBarra: Identifiable, Sendable, Equatable {
    public let id: String
    public let actualizado: Date
}

/// Una generación en curso, con su progreso si el trabajo lo publica.
public struct GeneracionEnCursoBarra: Identifiable, Sendable, Equatable {
    public let id: String
    public let actualizado: Date
    /// Unidades hechas y totales (pasos, imágenes…), si el trabajo las publica.
    public let hechos: Int?
    public let total: Int?
    public let unidad: String?

    public var fraccion: Double? {
        guard let hechos, let total, total > 0 else { return nil }
        return min(1, max(0, Double(hechos) / Double(total)))
    }

    /// «12/30 pasos»; nil si el trabajo aún no publica progreso.
    public var progresoTexto: String? {
        guard let hechos, let total, total > 0 else { return nil }
        let cruda = unidad.flatMap { $0.isEmpty ? nil : $0 } ?? "pasos"
        return "\(hechos)/\(total) \(PalabrasServicio.unidad(cruda))"
    }
}

public struct GeneracionesBarra: Sendable, Equatable {
    public static let vacias = GeneracionesBarra(total: 0, recientes: [], enCurso: [])

    /// Cuántas generaciones completadas hay en el registro.
    public let total: Int
    /// Las tres más recientes, de la más nueva a la más antigua.
    public let recientes: [GeneracionBarra]
    /// Las que están en curso ahora, de la más nueva a la más antigua.
    public let enCurso: [GeneracionEnCursoBarra]

    public init(total: Int, recientes: [GeneracionBarra], enCurso: [GeneracionEnCursoBarra] = []) {
        self.total = total
        self.recientes = Array(recientes.prefix(Self.recientesMaximas))
        self.enCurso = enCurso
    }

    public var ultima: GeneracionBarra? { recientes.first }

    public static let recientesMaximas = 3

    /// Filtra y ordena las filas crudas del registro. Sin E/S: se prueba con datos en memoria.
    public static func desde(_ trabajos: [[String: Any]]) -> GeneracionesBarra {
        let completadas: [GeneracionBarra] = trabajos.compactMap { trabajo in
            guard JSONBarra.texto(trabajo["tipo"]) == "generar",
                  JSONBarra.texto(trabajo["estado"]) == "completado",
                  let id = JSONBarra.texto(trabajo["id"]),
                  let marca = JSONBarra.doble(trabajo["actualizado"]) ?? JSONBarra.doble(trabajo["creado"])
            else { return nil }
            return GeneracionBarra(id: id, actualizado: Date(timeIntervalSince1970: marca))
        }
        .sorted { $0.actualizado > $1.actualizado }
        let enCurso: [GeneracionEnCursoBarra] = trabajos.compactMap { trabajo in
            guard JSONBarra.texto(trabajo["tipo"]) == "generar",
                  let estado = JSONBarra.texto(trabajo["estado"]),
                  ["preparado", "en_curso"].contains(estado),
                  let id = JSONBarra.texto(trabajo["id"]),
                  let marca = JSONBarra.doble(trabajo["actualizado"]) ?? JSONBarra.doble(trabajo["creado"])
            else { return nil }
            let progreso = (trabajo["meta"] as? [String: Any])?["progreso"] as? [String: Any]
            return GeneracionEnCursoBarra(
                id: id,
                actualizado: Date(timeIntervalSince1970: marca),
                hechos: JSONBarra.entero(progreso?["hechos"]),
                total: JSONBarra.entero(progreso?["total"]),
                unidad: JSONBarra.texto(progreso?["unidad"])
            )
        }
        .sorted { $0.actualizado > $1.actualizado }
        return GeneracionesBarra(total: completadas.count, recientes: completadas, enCurso: enCurso)
    }
}

/// Caché de la lectura del registro, invalidada por la fecha del directorio.
public final class CacheGeneracionesBarra: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var fecha: Date?
    private var valor: GeneracionesBarra = .vacias

    public func valor(paraFecha nueva: Date?, calcular: () -> GeneracionesBarra) -> GeneracionesBarra {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        if let nueva, let fecha, nueva == fecha { return valor }
        let nuevo = calcular()
        fecha = nueva
        valor = nuevo
        return nuevo
    }
}

public extension ArchivosBarra {
    fileprivate static let cacheGeneraciones = CacheGeneracionesBarra()

    /// Lee el registro de trabajos sin lanzar procesos. Si el directorio no cambió, devuelve la caché.
    static func generaciones(_ rutas: RutasBarra) -> GeneracionesBarra {
        let directorio = rutas.estado("trabajos")
        let fecha = try? FileManager.default.attributesOfItem(atPath: directorio.path)[.modificationDate] as? Date
        return cacheGeneraciones.valor(paraFecha: fecha) {
            let archivos = (try? FileManager.default.contentsOfDirectory(at: directorio,
                                                                         includingPropertiesForKeys: nil)) ?? []
            let trabajos: [[String: Any]] = archivos
                .filter { $0.pathExtension == "json" }
                .compactMap { JSONBarra.leer($0) as? [String: Any] }
            return GeneracionesBarra.desde(trabajos)
        }
    }
}
