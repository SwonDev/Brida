//
//  RecomendadosDobles.swift — dobles para la pantalla de Recomendados
//
//  Ninguna prueba invoca `modelos-control` ni abre red: el lector devuelve la
//  fixture del caché y el ejecutor registra órdenes y stdin de `trabajo` y
//  `planificar`.
//

import Foundation
import GestorModelosCore

/// Registro de órdenes y stdin emitidos por el almacén bajo prueba.
nonisolated final class RegistroRecomendados: @unchecked Sendable {
    private let candado = NSLock()
    private var ordenes: [OrdenBackend] = []
    private var stdin: [Data] = []

    func registrar(_ orden: OrdenBackend, _ datos: Data?) {
        candado.lock()
        defer { candado.unlock() }
        ordenes.append(orden)
        if let datos { stdin.append(datos) }
    }

    func snapshot() -> (ordenes: [OrdenBackend], stdin: [Data]) {
        candado.lock()
        defer { candado.unlock() }
        return (ordenes, stdin)
    }
}

/// Ejecutor doble: devuelve datos de fixture y registra cada orden.
struct EjecutorRecomendados: EjecutorBackend, Sendable {
    let registro: RegistroRecomendados
    let respuesta: @Sendable (OrdenBackend) throws -> RespuestaRunner

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        await MainActor.run { registro.registrar(orden, jsonStdin) }
        return try respuesta(orden)
    }
}

/// Lector de caché con valor fijo o fallo local controlado.
struct LectorRecomendadosDoble: LectorRecomendaciones, Sendable {
    let valor: CacheRecomendaciones?
    let fallo: ErrorLocal?

    func caché() throws -> CacheRecomendaciones {
        if let fallo { throw fallo }
        guard let valor else { throw ErrorLocal.archivoNoLegible("recomendaciones.json") }
        return valor
    }
}

nonisolated enum RecomendadosDoble {
    static func cache() throws -> CacheRecomendaciones {
        try Fixture.decodificar(CacheRecomendaciones.self, "recomendaciones_exito")
    }

    /// Variante de la respuesta `trabajo` con el estado indicado, sobre la fixture
    /// real.
    static func trabajo(estado: String, jobId: String = "ref-7c1e") throws -> Data {
        var objeto = try Fixture.objeto("refresco_aceptado")
        objeto["estado"] = estado
        objeto["job_id"] = jobId
        return try Fixture.datos(objeto)
    }

    static func respuesta(orden: OrdenBackend, datos: Data) -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}
