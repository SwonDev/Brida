//
//  ServidorGestor.swift — dónde contesta cada gestor de modelos de Brida
//
//  Cada programa conectado tiene su gestor. Su puerto de fábrica es solo el punto de partida: si otro programa lo
//  ocupa, el gestor se muda y publica el nuevo en `instancias.json`. Es el gemelo de `puertos_gestores.py`.
//

import Foundation

public struct ServidorGestor: Codable, Sendable, Equatable {
    public let instancia: String
    public let puerto: Int

    public init(instancia: String, puerto: Int) {
        self.instancia = instancia
        self.puerto = puerto
    }

    /// El que carga el modelo que se le pide: la conexión vale aunque ahora esté parado.
    public static let comun = "mcode"
    public static let deFabrica: [String: (puerto: Int, motor: Int)] = [
        "mcode": (8790, 8791), "omp": (8792, 8793), "gentle-shell": (8794, 8795),
        "programar": (8796, 8797), "dsh": (8798, 8799), "studio": (8800, 8801),
    ]

    public var url: URL { URL(string: "http://127.0.0.1:\(puerto)/v1")! }

    public static func registro(en hogar: URL) -> URL { hogar.appending(path: ".config/modelos-locales/instancias.json") }

    /// Los puertos que tiene ahora cada gestor, esté o no en marcha.
    public static func vigentes(en registro: URL) -> [String: (puerto: Int, motor: Int)] {
        guard FileManager.default.fileExists(atPath: registro.path) else { return deFabrica }
        let filas: [String: Any]
        do {
            filas = try JSONSerialization.jsonObject(with: Data(contentsOf: registro)) as? [String: Any] ?? [:]
        } catch {
            RegistroHarnesses.anotar("leer los puertos de los gestores", error)
            return deFabrica
        }
        return deFabrica.merging(filas.compactMapValues { valor in
            guard let fila = valor as? [String: Any], let puerto = fila["puerto"] as? Int, let motor = fila["backend"] as? Int,
                  (1024...65535).contains(puerto), (1024...65535).contains(motor) else { return nil }
            return (puerto, motor)
        }) { _, publicado in publicado }
    }

    public static func vigente(
        _ instancia: String = comun, hogar: URL = URL(filePath: CuentaSistema.actual.carpetaPersonal, directoryHint: .isDirectory)
    ) -> ServidorGestor {
        ServidorGestor(instancia: instancia, puerto: vigentes(en: registro(en: hogar))[instancia]?.puerto ?? 8790)
    }

    /// El gestor que contesta en `endpoint`, si es alguno.
    static func en(_ endpoint: URL, hogar: URL) -> ServidorGestor? {
        guard ["127.0.0.1", "localhost"].contains(endpoint.host), let puerto = endpoint.port else { return nil }
        return vigentes(en: registro(en: hogar)).first { $0.value.puerto == puerto }
            .map { ServidorGestor(instancia: $0.key, puerto: puerto) }
    }
}
