//
//  EstadoLocalRecomendados.swift — uso y ocultos de Recomendados que sobreviven al reinicio
//
//  Un único JSON versionado dentro de la raíz de datos de Brida
//  (`AlmacenBrida.base()`, la misma que `favoritos.json`): cada ranura de
//  pruebas usa su propio contenedor y las pruebas, un directorio temporal.
//  Sin `UserDefaults`. Un archivo ilegible se trata como vacío y se avisa;
//  nunca falla el arranque. La lectura nunca escribe.
//

import Foundation

/// Lo que se recuerda entre arranques: cuántas veces se usó cada modelo y
/// cada modalidad, y los modelos ocultos con su motivo.
public struct DatosLocalesRecomendados: Codable, Sendable, Equatable {
    public static let versionActual = 1
    /// Tope de ocultos: al alcanzarlo se rechaza ocultar otro, nunca se descarta uno en silencio.
    public static let limiteOcultos = 500

    public var version: Int
    /// Uso por repo (clave en minúsculas): `["org/modelo": 3]`.
    public var usoPorModelo: [String: Int]
    /// Uso por modalidad canónica: `["imagen": 4]`.
    public var usoPorModalidad: [String: Int]
    public var ocultos: [OcultoRecomendado]

    public enum ResultadoOcultar: Sendable, Equatable {
        case oculto
        case limiteAlcanzado
    }

    public init(usoPorModelo: [String: Int] = [:], usoPorModalidad: [String: Int] = [:],
                ocultos: [OcultoRecomendado] = []) {
        self.version = Self.versionActual
        self.usoPorModelo = usoPorModelo
        self.usoPorModalidad = usoPorModalidad
        self.ocultos = ocultos
    }

    enum CodingKeys: String, CodingKey {
        case version
        case usoPorModelo = "uso_por_modelo"
        case usoPorModalidad = "uso_por_modalidad"
        case ocultos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        usoPorModelo = (try? c.decode([String: Int].self, forKey: .usoPorModelo)) ?? [:]
        usoPorModalidad = (try? c.decode([String: Int].self, forKey: .usoPorModalidad)) ?? [:]
        ocultos = (try? c.decode([OcultoRecomendado].self, forKey: .ocultos)) ?? []
    }

    public mutating func registrarUsoModelo(_ repo: String) {
        usoPorModelo[IdentidadModeloRecomendados.clave(repo), default: 0] += 1
    }

    public mutating func registrarUsoModalidad(_ clave: String) {
        usoPorModalidad[clave, default: 0] += 1
    }

    /// Oculta el repo con su motivo (reemplaza una entrada anterior del mismo repo).
    @discardableResult
    public mutating func ocultar(repo: String, motivo: String,
                                 ahora: TimeInterval = Date().timeIntervalSince1970) -> ResultadoOcultar {
        let clave = IdentidadModeloRecomendados.clave(repo)
        let yaOculto = ocultos.contains { IdentidadModeloRecomendados.clave($0.repo) == clave }
        if !yaOculto, ocultos.count >= Self.limiteOcultos { return .limiteAlcanzado }
        ocultos.removeAll { IdentidadModeloRecomendados.clave($0.repo) == clave }
        ocultos.append(OcultoRecomendado(repo: repo, motivo: motivo, fecha: ahora))
        ocultos.sort { $0.fecha > $1.fecha }
        return .oculto
    }

    /// Devuelve el repo a la lista; `false` si no estaba oculto.
    @discardableResult
    public mutating func desocultar(repo: String) -> Bool {
        let clave = IdentidadModeloRecomendados.clave(repo)
        let antes = ocultos.count
        ocultos.removeAll { IdentidadModeloRecomendados.clave($0.repo) == clave }
        return ocultos.count != antes
    }

    /// Claves (minúsculas) de los repos ocultos.
    public var clavesOcultas: Set<String> {
        Set(ocultos.map { IdentidadModeloRecomendados.clave($0.repo) })
    }
}

/// Archivo `recomendados.json` de una raíz de datos. Sin directorio, vive solo
/// en memoria (almacenes auxiliares y pruebas que no necesitan disco).
public final class ArchivoLocalRecomendados: @unchecked Sendable {
    public static let nombre = "recomendados.json"

    public struct Lectura: Sendable, Equatable {
        public let datos: DatosLocalesRecomendados
        /// Causa en lenguaje de usuario si el archivo existe pero no se pudo leer.
        public let aviso: String?
    }

    private let ruta: RutaDeBrida?
    public var archivo: URL? { ruta?.wrappedValue }

    public init(directorio: URL?) {
        ruta = directorio.map { RutaDeBrida($0.appendingPathComponent(Self.nombre, isDirectory: false)) }
    }

    public func leer() -> Lectura {
        guard let archivo, FileManager.default.fileExists(atPath: archivo.path) else {
            return Lectura(datos: DatosLocalesRecomendados(), aviso: nil)
        }
        let aviso = TextosZona02e.t("core.estado-local-recomendados.no-pudo-leer-uso-guardado-recomendados")
        guard let bytes = try? Data(contentsOf: archivo),
              let datos = try? JSONDecoder().decode(DatosLocalesRecomendados.self, from: bytes),
              datos.version == DatosLocalesRecomendados.versionActual else {
            return Lectura(datos: DatosLocalesRecomendados(), aviso: aviso)
        }
        return Lectura(datos: datos, aviso: nil)
    }

    /// Escritura atómica; sin directorio no hace nada. Crea la carpeta solo al guardar.
    public func guardar(_ datos: DatosLocalesRecomendados) throws {
        guard let archivo else { return }
        try FileManager.default.createDirectory(
            at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys]
        try codificador.encode(datos).write(to: archivo, options: .atomic)
    }
}
