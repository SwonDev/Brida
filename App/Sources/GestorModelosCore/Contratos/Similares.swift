//
//  Similares.swift — imágenes parecidas por EmbeddingGemma 2 · contrato
//  `imagenes-similares`
//
//  `imagenes-similares --json-stdin` busca, por una imagen o por un texto,
//  entre las generaciones guardadas y las miniaturas cacheadas de Brida.
//  La entrada lleva exactamente una de `texto`, `clave`, `ruta` o `job_id`;
//  la salida trae el modo (`ok`/`aplazado`/`error`), las filas y el estado de
//  indexación, que la app muestra para seguir en segundo plano.
//

import Foundation

/// La consulta: exactamente una forma, siempre. La validación del enum se
/// aplica antes de emitir nada por stdin: el backend rechaza lo demás con
/// `codigo: "entrada"`.
public enum ConsultaSimilares: Sendable, Equatable {
    /// `{ "texto": "describe lo que buscas" }` — texto ≤ 500 caracteres, una línea.
    case texto(String)
    /// `{ "clave": "<64 hex>" }` — sha256 de la URL de una miniatura cacheada.
    case clave(String)
    /// `{ "ruta": "…" }` — ruta exacta en generaciones o en la caché de miniaturas.
    case ruta(String)
    /// `{ "job_id": "<6-32 hex>" }` — toma la primera imagen de esa generación.
    case jobId(String)

    private static let RE_CLAVE = try! NSRegularExpression(pattern: "^[0-9a-f]{64}$")
    private static let RE_JOB = try! NSRegularExpression(pattern: "^[0-9a-f]{6,32}$")

    public var esValida: Bool {
        switch self {
        case let .texto(t):
            let limpio = t.trimmingCharacters(in: .whitespacesAndNewlines)
            return !limpio.isEmpty && limpio.count <= 500 && !limpio.contains("\n") && !limpio.contains("\t")
        case let .clave(c):
            return Self.RE_CLAVE.firstMatch(in: c, range: NSRange(c.startIndex..., in: c)) != nil
        case let .ruta(r):
            return !r.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let .jobId(j):
            return Self.RE_JOB.firstMatch(in: j, range: NSRange(j.startIndex..., in: j)) != nil
        }
    }

    /// Llaves exactas del sobre del backend.
    enum Claves: String, CodingKey {
        case texto, clave, ruta, jobId = "job_id"
    }

    public func encode(to encoder: Encoder) throws {
        var contenedor = encoder.container(keyedBy: Claves.self)
        switch self {
        case let .texto(t): try contenedor.encode(t.trimmingCharacters(in: .whitespacesAndNewlines), forKey: .texto)
        case let .clave(c): try contenedor.encode(c, forKey: .clave)
        case let .ruta(r): try contenedor.encode(r.trimmingCharacters(in: .whitespacesAndNewlines), forKey: .ruta)
        case let .jobId(j): try contenedor.encode(j, forKey: .jobId)
        }
    }
}

extension ConsultaSimilares: Encodable {}

/// Sobre de entrada a `imagenes-similares --json-stdin`. Los ámbitos se
/// envían exactamente con el nombre que el backend acepta: `generaciones` y
/// `catalogo`. La validación exige: lista no vacía, sin repetidos, consulta
/// bien formada, `limite` 1...50 y `umbral` -1...1.
public struct EntradaSimilares: Encodable, Sendable, Equatable {
    public static let ambitosConocidos: [String] = ["generaciones", "catalogo"]

    public let versionContrato = 1
    public let consulta: ConsultaSimilares
    public let ambitos: [String]
    public let limite: Int
    public let umbral: Double

    public init?(consulta: ConsultaSimilares, ambitos: [String], limite: Int = 20, umbral: Double = 0.0) {
        guard consulta.esValida, !ambitos.isEmpty,
              Set(ambitos).count == ambitos.count,
              ambitos.allSatisfy({ Self.ambitosConocidos.contains($0) }),
              (1...50).contains(limite), (-1.0...1.0).contains(umbral) else { return nil }
        self.consulta = consulta
        self.ambitos = ambitos
        self.limite = limite
        self.umbral = umbral
    }

    public enum CodingKeys: String, CodingKey {
        case consulta, ambitos, limite, umbral
        case versionContrato = "version_contrato"
    }
}

/// Fila de resultados: el backend devuelve `ruta` y `clave`/`job_id`/`tipo`
/// como claves opcionales (null cuando el ámbito no aplica).
public struct FilaSimilares: Codable, Sendable, Equatable {
    public let ambito: String
    public let ruta: String
    public let clave: String?
    public let jobId: String?
    public let tipo: String?
    public let similitud: Double

    public enum CodingKeys: String, CodingKey {
        case ambito, ruta, clave, tipo, similitud
        case jobId = "job_id"
    }
}

/// Respuesta del verbo: trae el estado del servicio y el progreso de
/// indexación (`indexadas`/`nuevas`/`pendientes`) que la app muestra mientras
/// vuelve a llamar en segundo plano.
public struct RespuestaSimilares: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    /// `ok` | `aplazado` | `error`. Los estados `aplazado` y `error` pueden
    /// llevar `error` no nulo y `consulta` de la descripción original; la app
    /// los traduce a fase de interfaz en vez de a excepción.
    public let estado: String
    public let consulta: [String: String]?
    public let resultados: [FilaSimilares]
    public let indexadas: Int?
    public let nuevas: Int?
    public let pendientes: Int?
    public let dimensiones: Int?
    public let modelo: String?
    public let leeLlavero: Bool?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case estado, consulta, resultados, indexadas, nuevas, pendientes, dimensiones, modelo, error
        case leeLlavero = "lee_llavero"
        case versionContrato = "version_contrato"
    }
}
